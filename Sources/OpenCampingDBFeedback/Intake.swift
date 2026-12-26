import Foundation

/// The queue, and every request to an intake: the part both clients share.
///
/// It follows `client.ts` of `@opencampingdb/ocdb-js/feedback` step for step, down to
/// the stored queue's fields, so both settle every answer the same way. A
/// change to one goes in the other.
actor Intake {
    let options: FeedbackOptions
    private let prefix: String
    private let base: String
    /// Cleared once the intake turns out to have no batch route.
    private var hasBatchRoute = true

    /// The longest wait an intake's `Retry-After` sets: a day.
    private static let longestIntakeWait: Double = 86_400_000
    private static let longestBackoff: Double = 6 * 3_600_000
    static let maxRefLength = 100
    static let maxProgressIDs = 100
    /// What takes back each kind of contribution.
    private static let erasure = ["review": "review_erasure", "photo_vote": "photo_erasure"]
    /// Kept when the queue is full: requests to erase or remove what a contributor sent.
    private static let erasures: Set<String> = ["review_erasure", "photo_erasure", "photo_removal"]
    /// Stands in for a new place's id in a waiting item, so the item validates. Never sent.
    private static let pendingPlace = "ocdb_00000000000000000000000000"

    init(_ options: FeedbackOptions, prefix: String) throws {
        self.options = try options.checked()
        self.prefix = options.storagePrefix ?? prefix
        var base = options.endpoint[...]
        while base.hasSuffix("/") { base = base.dropLast() }
        self.base = String(base)
        guard URL(string: "\(base)/v1/feedback") != nil else { throw FeedbackError.options("endpoint is not a URL") }
    }

    func address(_ path: String) -> URL { URL(string: base + path)! }
    nonisolated var now: Double { options.now() }
    nonisolated var date: Date { Date(timeIntervalSince1970: options.now() / 1000) }

    // MARK: One at a time

    private var last: Task<Void, Never>?

    /// Flushes run one at a time too, and use `serial` only to read and save the queue, never during a request, so a
    /// new item is saved at once while a flush is under way.
    private var lastFlush: Task<Void, Never>?

    private func oneFlush<T: Sendable>(_ work: @escaping @Sendable (isolated Intake) async throws -> T) async throws -> T {
        let before = lastFlush
        let running = Task {
            await before?.value
            return try await work(self)
        }
        lastFlush = Task { _ = await running.result }
        return try await running.value
    }

    /// Runs `work` after every earlier one is done, whatever happens to the task that asked.
    ///
    /// The queue in memory changes only once a save has gone through, or in a step that cannot fail, so work that fails leaves it right.
    func serial<T: Sendable>(_ work: @escaping @Sendable (isolated Intake) async throws -> T) async throws -> T {
        let before = last
        let running = Task {
            await before?.value
            return try await work(self)
        }
        last = Task { _ = await running.result }
        return try await running.value
    }

    // MARK: Storage

    struct Item: Sendable {
        /// Kept across restarts and sent as the idempotency key, so an item the intake already took is not stored again.
        var key: String
        let ref: String?
        var body: JSONObject
        var queuedAt: Double
        var attempts: Double
        var nextAttemptAt: Double
        /// The end of a wait the intake asked for.
        var intakeWaitUntil: Double?
        /// The ref of the new place this waits for. While set, the body's place is a placeholder.
        var waitsFor: String?

        init(key: String, ref: String?, body: JSONObject, queuedAt: Double, waitsFor: String?) {
            self.key = key
            self.ref = ref
            self.body = body
            self.queuedAt = queuedAt
            attempts = 0
            nextAttemptAt = 0
            self.waitsFor = waitsFor
        }

        init?(stored json: JSON) {
            guard let body = json["body"]?.object, body["type"]?.string != nil else { return nil }
            key = json["localId"]?.string ?? ""
            ref = json["ref"]?.string
            self.body = body
            queuedAt = json["queuedAt"]?.number ?? 0
            attempts = json["attempts"]?.number ?? 0
            nextAttemptAt = json["nextAttemptAt"]?.number ?? 0
            intakeWaitUntil = json["intakeWaitUntil"]?.number
            waitsFor = json["waitsFor"]?.string
        }

        var type: String { body["type"]?.string ?? "" }
        var contributor: String? { body["contributor"]?.string }
        /// When its next try is due. `ignoresBackoff` leaves only a wait the intake asked for, if it has not ended.
        func dueAt(_ ignoresBackoff: Bool, _ now: Double) -> Double {
            if ignoresBackoff { return intakeWaitUntil ?? 0 }
            return nextAttemptAt
        }

        /// The place it is about, once that has an id.
        fileprivate func placeID(_ places: [String: Followed]) -> String? {
            if let waitsFor { return places[waitsFor]?.place }
            return body["place"]?.string
        }

        var isNewPlace: Bool { ref != nil && type == "report" && body["report"]?["kind"]?.string == "new_place" }

        var json: JSON {
            .object(JSONObject([
                ("localId", .string(key)), ("ref", ref.map(JSON.string)), ("body", .object(body)), ("queuedAt", .number(queuedAt)), ("attempts", .number(attempts)),
                ("nextAttemptAt", .number(nextAttemptAt)), ("intakeWaitUntil", intakeWaitUntil.map(JSON.number)), ("waitsFor", waitsFor.map(JSON.string)),
            ]))
        }
    }

    private var cachedQueue: [Item]?

    private func readQueue() async throws -> [Item] {
        if let cachedQueue { return cachedQueue }
        let queue = try await storedQueue()
        cachedQueue = queue
        return queue
    }

    private func storedQueue() async throws -> [Item] {
        let key = "\(prefix).queue"
        guard let text = try await options.storage.value(for: key), !text.isEmpty else { return [] }
        guard let list = JSON(text)?.array else {
            // Moved aside before anything is saved over it, so the text is not lost.
            let kept = "\(key).corrupt"
            try await options.storage.set(text, for: kept)
            try await options.storage.remove(key)
            if let tell = options.onQueueUnreadable { Task.detached { await tell(kept) } }
            return []
        }
        var queue = list.compactMap(Item.init(stored:))
        // Every item needs a key the intake takes. One without gets a new one, kept from now on.
        let unkeyed = queue.indices.filter { !Validation.idempotencyKey.matches(queue[$0].key) }
        for i in unkeyed { queue[i].key = newKey() }
        if !unkeyed.isEmpty { try await writeQueue(queue) }
        return queue
    }

    private func writeQueue(_ queue: [Item]) async throws {
        try await write(queue.isEmpty ? nil : JSON.array(queue.map(\.json)), "queue")
        cachedQueue = queue
    }

    private func write(_ value: JSON?, _ name: String) async throws {
        if let value { try await options.storage.set(value.text, for: "\(prefix).\(name)") } else { try await options.storage.remove("\(prefix).\(name)") }
    }

    /// What became of a new place a ref names, kept so items queued later or after a restart can follow it.
    fileprivate struct Followed {
        /// Its id, or nil when it was dropped.
        var place: String?
        var at: Double
    }

    private var cachedNewPlaces: [String: Followed]?
    /// Whether `cachedNewPlaces` holds something storage does not. It is saved before the queue, so a sent place's id is never lost with its item.
    private var hasUnsavedPlaces = false

    private func readNewPlaces() async throws -> [String: Followed] {
        if let cachedNewPlaces { return cachedNewPlaces }
        var places: [String: Followed] = [:]
        // A record that cannot be read is treated as empty.
        if let stored = try await options.storage.value(for: "\(prefix).newplaces").flatMap({ JSON($0) })?.object {
            for ref in stored.keys {
                let place = stored[ref]?["place"]?.string
                if place != nil || stored[ref]?["dropped"]?.bool == true { places[ref] = Followed(place: place, at: stored[ref]?["at"]?.number ?? 0) }
            }
        }
        cachedNewPlaces = places
        return places
    }

    private func writeNewPlaces() async throws {
        guard var places = cachedNewPlaces else { return }
        let now = now
        places = places.filter { now - $0.value.at <= options.maxQueueAge * 1000 }
        cachedNewPlaces = places
        let stored = JSONObject(places.sorted { $0.key < $1.key }.map { ref, followed in
            (ref, .object(JSONObject([("place", followed.place.map(JSON.string)), ("dropped", followed.place == nil ? .bool(true) : nil), ("at", .number(followed.at))])))
        })
        try await write(places.isEmpty ? nil : .object(stored), "newplaces")
        hasUnsavedPlaces = false
    }

    private var cachedDevice: String?

    /// The install's id, a random UUID made the first time it is needed.
    private func device() async throws -> String {
        if let device = options.deviceID ?? cachedDevice { return device }
        let key = "\(prefix).device"
        // The intake refuses everything from an id that is not a UUID, so a damaged one is made again.
        if let stored = try await options.storage.value(for: key), Validation.uuid.matches(stored) {
            cachedDevice = stored
            return stored
        }
        let made = options.makeUUID()
        try await options.storage.set(made, for: key)
        cachedDevice = made
        return made
    }

    func deviceID() async throws -> String { try await serial { try await $0.device() } }

    private func newKey() -> String {
        let made = options.makeUUID()
        return Validation.idempotencyKey.matches(made) ? made : UUID().uuidString.lowercased()
    }

    // MARK: Requests

    struct Reply: Sendable {
        let status: Int
        let answer: JSON?
        /// The wait the intake asked for, in seconds.
        let retryAfter: Double?
    }

    func attestation(for body: String) async -> [String: String]? {
        guard let attest = options.attest else { return [:] }
        return try? await withTimeLimit(options.timeout) { try await attest(AttestationRequest(body)) }
    }

    /// The answer to a request, or nil when there was none in time. One with a limit of its own, an upload, stops when the caller's task is cancelled.
    func reply(to request: FeedbackRequest, within limit: TimeInterval? = nil) async -> Reply? {
        let transport = options.transport
        let response = try? await withTimeLimit(limit ?? options.timeout, stopsWhenCancelled: limit != nil) { try await transport.send(request) }
        return response.map { response in
            Reply(status: response.status, answer: JSON(response.body), retryAfter: response.retryAfter.flatMap { Double($0.trimmed) })
        }
    }

    func jsonHeaders(_ more: [String: String] = [:]) -> [String: String] {
        more.merging(["content-type": "application/json", "x-app-key": options.appKey]) { _, own in own }
    }

    /// Posts a body with its attestation or human check. Nil when it could not be proven or sent: try again later.
    private func post(_ path: String, _ body: String, key: String? = nil) async -> Reply? {
        guard var headers = await attestation(for: body) else { return nil }
        if let check = options.humanCheck {
            guard let token = try? await withTimeLimit(options.timeout, { try await check(AttestationRequest(body)) }), !token.isEmpty else { return nil }
            headers["x-human-check"] = token
        }
        headers = jsonHeaders(headers)
        if let key { headers["idempotency-key"] = key }
        return await reply(to: FeedbackRequest(url: address(path), method: "POST", headers: headers, body: Data(body.utf8)))
    }

    private var refusals: [AttestationRefusal] = []

    /// Keeps a refused attestation for `tellRefusals`. True when the answer is one.
    @discardableResult
    func noteRefusal(_ reply: Reply) -> Bool {
        guard let refusal = AttestationRefusal(status: reply.status, reply.answer) else { return false }
        if options.onAttestationRejected != nil { refusals.append(refusal) }
        return true
    }

    /// Tells the app of refused attestations, once the send that met them is over, so the app may call the client.
    /// One call at a time, so two refusals do not both register a new key. A call made meanwhile leaves its refusal to the one telling.
    func tellRefusals() async {
        if isTellingRefusals { return }
        isTellingRefusals = true
        while !refusals.isEmpty { await options.onAttestationRejected?(refusals.removeFirst()) }
        isTellingRefusals = false
    }
    private var isTellingRefusals = false

    // MARK: Settling answers

    private enum Settled {
        case sent(id: String, ItemDecision)
        case refused(Int)
        /// Kept, and the flush stops. With the wait the intake asked for, in milliseconds.
        case kept(wait: Double?)
    }

    /// What one item's answer means. No answer, 408, 429, 5xx and a refused assertion keep the item. The intake's own refusal drops it.
    private func settle(_ reply: Reply, notesRefusal: Bool = true) -> Settled {
        switch reply.status {
        // A 2xx without a readable body still means the intake has it.
        case 200..<300: return .sent(id: reply.answer?["id"]?.string ?? "", ItemDecision(reply.answer))
        case 429: return .kept(wait: reply.retryAfter.flatMap { $0.isFinite && $0 > 0 ? min($0 * 1000, Self.longestIntakeWait) : nil })
        case 408, 500...: return .kept(wait: nil)
        default: break
        }
        // The next try brings a fresh assertion or token. Any other 401, such as an unknown app key, drops the item.
        if AttestationRefusal(status: reply.status, reply.answer) != nil {
            if notesRefusal { noteRefusal(reply) }
            return .kept(wait: nil)
        }
        let error = reply.answer?["error"]?.string
        if reply.status == 401, error == "human_check_required" || error == "human_check_failed" { return .kept(wait: nil) }
        // Anything but the intake's own words, such as a firewall's page, says nothing about the item.
        return error == nil ? .kept(wait: nil) : .refused(reply.status)
    }

    private func sendOne(_ item: Item) async -> Settled {
        guard let reply = await post("/v1/feedback", JSON.object(item.body).text, key: item.key) else { return .kept(wait: nil) }
        return settle(reply)
    }

    private enum Batch {
        case settled([Settled])
        /// The intake has no batch route.
        case noRoute
        /// The batch itself was refused, which says nothing of each item.
        case refused
    }

    private func sendBatch(_ items: [Item]) async -> Batch {
        let body = JSON.object(["items": .array(items.map { .object($0.body) }), "keys": .array(items.map { .string($0.key) })])
        guard let reply = await post("/v1/feedback/batch", body.text) else { return .settled(items.map { _ in .kept(wait: nil) }) }
        if reply.status == 404 || reply.status == 405 { return .noRoute }
        if [400, 403, 413].contains(reply.status) { return reply.answer?["error"]?.string == nil ? .settled(items.map { _ in .kept(wait: nil) }) : .refused }
        if reply.status == 200, let answers = reply.answer?["items"]?.array, answers.count == items.count {
            return .settled(answers.map { answer in
                guard let status = answer["status"]?.number.flatMap({ Int(exactly: $0) }) else { return .kept(wait: nil) }
                return settle(Reply(status: status, answer: answer, retryAfter: answer["retry_after"]?.number))
            })
        }
        let isTaken = (200..<300).contains(reply.status)
        return .settled(items.indices.map { settle(isTaken ? Reply(status: reply.status, answer: nil, retryAfter: nil) : reply, notesRefusal: $0 == 0) })
    }

    // MARK: Answers

    /// The keys of the items a call is waiting on, with what became of each.
    private var awaited: Set<String> = []
    private var outcomes: [String: Answer.Outcome] = [:]
    /// Answers for the app, told in order once the flush or save that settled them is over.
    private var answers: [Answer] = []
    /// Answers the app has been given and has not finished with.
    private var telling: [Int: Answer] = [:]
    private var told = 0

    private func record(_ item: Item, _ outcome: Answer.Outcome) {
        if awaited.contains(item.key) { outcomes[item.key] = outcome }
        // A new place's answer settles the items waiting for it.
        if item.isNewPlace, let ref = item.ref, cachedNewPlaces != nil {
            var place: String?
            if case .sent(let id, _) = outcome { place = PlaceID.of(newPlace: id) }
            // One sent without a readable id cannot be followed, so its items are dropped too.
            cachedNewPlaces?[ref] = Followed(place: place.flatMap { Validation.placeID.matches($0) ? $0 : nil }, at: now)
            hasUnsavedPlaces = true
        }
        if options.onAnswered != nil { answers.append(Answer(ref: item.ref, type: item.type, outcome: outcome)) }
    }

    private func tellAnswers() async {
        guard let tell = options.onAnswered else { return }
        while !answers.isEmpty {
            let answer = answers.removeFirst()
            told += 1
            let number = told
            telling[number] = answer
            await tell(answer)
            telling[number] = nil
        }
    }

    // MARK: Sending the queue

    static func backoff(_ attempts: Double, _ random: Double) -> Double {
        let ceiling = min(longestBackoff, 30_000 * pow(2, max(0, attempts - 1)))
        return (ceiling * (0.5 + random * 0.5) + 0.5).rounded(.down)
    }

    /// Sends the due items in order, in batches, until one has to be tried again.
    /// With `onlyErasureOf`, it sends that contributor's request to erase their photos and nothing else, so no other item is in its way.
    func flush(ignoresBackoff: Bool = false, onlyErasureOf contributor: String? = nil) async throws -> FlushResult {
        let result: Result<FlushResult, any Error>
        do {
            result = .success(try await oneFlush { try await $0.flushQueue(ignoresBackoff, onlyErasureOf: contributor) })
        } catch {
            result = .failure(error)
        }
        await tellRefusals()
        await tellAnswers()
        return try result.get()
    }

    /// The items a flush is sending or has settled, which a full queue does not drop.
    private var sending: Set<String> = []

    /// A flush as it goes, by the items' keys, as other calls change the queue while a request is under way.
    private struct Flush: Sendable {
        let start: Double
        let ignoresBackoff: Bool
        var onlyErasureOf: String?
        var done: Set<String> = []
        var tried: Set<String> = []
        /// What became of each item in this round.
        var outcomes: [String: Answer.Outcome] = [:]
        var sent = 0
        var dropped = 0
        var isStopped = false
        /// The requests to erase it has met, each as its type and contributor.
        var erasing: Set<[String]> = []
    }

    private func flushQueue(_ ignoresBackoff: Bool, onlyErasureOf contributor: String?) async throws -> FlushResult {
        defer { sending = [] }
        var flush = Flush(start: now, ignoresBackoff: ignoresBackoff, onlyErasureOf: contributor)
        try await serial { [start = flush.start] in try await $0.mendTimes(start) }
        while true {
            let due: [Item]
            (due, flush) = try await serial { [flush] in try await $0.nextDue(flush) }
            let results = await send(due)
            flush = try await serial { [flush] in try await $0.settle(zip(due, results).map { ($0.key, $1) }, flush) }
            if results.isEmpty { break }
        }
        return try await serial { [flush] in try await $0.save(flush) }
    }

    /// The items to send in this round. Those too old, or whose new place was dropped, are settled unsent.
    private func nextDue(_ given: Flush) async throws -> ([Item], Flush) {
        var flush = given
        var queue = try await readQueue()
        let places = try await readNewPlaces()
        flush.outcomes = [:]
        var due: [Item] = []
        // The places with an item kept back for a wait the intake asked for: those after it wait too, or an older report would follow its correction.
        var held: Set<String> = []
        // The last item due by its own time, for each place.
        var lastDue: [String: Int] = [:]
        for i in queue.indices where queue[i].dueAt(flush.ignoresBackoff, flush.start) <= flush.start {
            if let place = queue[i].placeID(places) { lastDue[place] = i }
        }
        for i in queue.indices where !flush.done.contains(queue[i].key) && !flush.tried.contains(queue[i].key) {
            if Self.erasure.values.contains(queue[i].type), let contributor = queue[i].contributor { flush.erasing.insert([queue[i].type, contributor]) }
            var unsent: Answer.Outcome?
            if flush.start - queue[i].queuedAt > options.maxQueueAge * 1000 {
                unsent = .dropped
            } else if let erasure = Self.erasure[queue[i].type], let contributor = queue[i].contributor,
                queue[(i + 1)...].contains(where: { $0.type == erasure && $0.contributor == contributor }) {
                // Sent after the request to erase them, it would be a new review or vote.
                unsent = .dropped
            } else if let only = flush.onlyErasureOf, queue[i].type != "photo_erasure" || queue[i].contributor != only {
                continue
            } else if let erasure = Self.erasure[queue[i].type], let contributor = queue[i].contributor, flush.erasing.contains([erasure, contributor]) {
                // The intake erases what it receives in the same second as the request, so this goes in a later flush than the one that sends it.
                if let place = queue[i].placeID(places) { held.insert(place) }
                continue
            } else if queue[i].type == "photo_erasure", let contributor = queue[i].contributor, uploads[contributor] != nil {
                // A photo on its way would arrive after the request, and stay. The end of the upload sends it.
                hasHeldErasure = true
                continue
            } else if let ref = queue[i].waitsFor {
                // Still waiting for its new place: kept unsent, and never in the way of the items after it.
                guard let followed = places[ref] else { continue }
                if let place = followed.place {
                    queue[i].body["place"] = .string(place)
                    queue[i].waitsFor = nil
                } else {
                    unsent = .newPlaceDropped
                }
            }
            if let unsent {
                flush.outcomes[queue[i].key] = unsent
                flush.done.insert(queue[i].key)
                flush.dropped += 1
                continue
            }
            if let until = queue[i].intakeWaitUntil, until <= flush.start { queue[i].intakeWaitUntil = nil }
            let place = queue[i].placeID(places)
            // One held back by the client's own backoff goes with a later one about its place, and before it.
            let goesAlong = queue[i].intakeWaitUntil == nil && place.flatMap { lastDue[$0] }.map { $0 > i } == true
            guard goesAlong || queue[i].dueAt(flush.ignoresBackoff, flush.start) <= flush.start, place.map(held.contains) != true else {
                if let place { held.insert(place) }
                continue
            }
            if !flush.isStopped, due.count < options.maxBatchSize { due.append(queue[i]) }
        }
        cachedQueue = queue
        sending.formUnion(due.map(\.key))
        return (due, flush)
    }

    /// Records what became of a round's items, in queue order, and takes those that are settled out of the queue.
    private func settle(_ results: [(key: String, Settled)], _ given: Flush) async throws -> Flush {
        var flush = given
        var kept: [String: Double?] = [:]
        for (key, result) in results {
            flush.tried.insert(key)
            switch result {
            case .sent(let id, let decision):
                flush.outcomes[key] = .sent(id: id, decision)
                flush.sent += 1
            case .refused(let status):
                flush.outcomes[key] = .refused(httpStatus: status)
                flush.dropped += 1
            case .kept(let wait):
                kept.updateValue(wait, forKey: key)
                flush.isStopped = true
                sending.remove(key)
                continue
            }
            flush.done.insert(key)
        }
        var queue = try await readQueue()
        for i in queue.indices {
            if let outcome = flush.outcomes[queue[i].key] { record(queue[i], outcome) }
            guard let wait = kept[queue[i].key] else { continue }
            queue[i].attempts += 1
            if let wait {
                queue[i].nextAttemptAt = now + wait
                queue[i].intakeWaitUntil = queue[i].nextAttemptAt
            } else {
                queue[i].nextAttemptAt = flush.start + Self.backoff(queue[i].attempts, options.random())
            }
        }
        // Later ones about a kept one's place wait with it. One due sooner would take it along, and one that always fails would then stop every flush.
        for i in queue.indices where kept[queue[i].key] != nil {
            guard let place = queue[i].placeID(cachedNewPlaces ?? [:]) else { continue }
            for j in queue.indices[(i + 1)...] where kept[queue[j].key] == nil && queue[j].placeID(cachedNewPlaces ?? [:]) == place {
                queue[j].nextAttemptAt = max(queue[j].nextAttemptAt, queue[i].nextAttemptAt)
            }
        }
        cachedQueue = queue.filter { !flush.done.contains($0.key) }
        return flush
    }

    private func save(_ flush: Flush) async throws -> FlushResult {
        let kept = try await readQueue().filter { !flush.done.contains($0.key) }
        do {
            try await writeNewPlaces()
            try await writeQueue(kept)
        } catch {
            // With nothing settled, the failed save is the answer. Otherwise the outcomes stand, and a later save, or a
            // resend under the same key after a restart, puts the stored queue right.
            if flush.done.isEmpty { throw error }
            cachedQueue = kept
        }
        return FlushResult(sent: flush.sent, dropped: flush.dropped, remaining: kept.count)
    }

    /// Sends items together, or one at a time up to the first that is kept.
    private func send(_ due: [Item]) async -> [Settled] {
        if due.isEmpty { return [] }
        if due.count > 1, hasBatchRoute {
            switch await sendBatch(due) {
            case .settled(let results): return results
            case .noRoute: hasBatchRoute = false
            case .refused: break
            }
        }
        var results: [Settled] = []
        for item in due {
            let result = await sendOne(item)
            results.append(result)
            if case .kept = result { break }
        }
        return results
    }

    /// Mends times saved under a wrong clock, which would hold an item back for longer than any wait lasts.
    private func mendTimes(_ now: Double) async throws {
        cachedQueue = try await readQueue().map { item in
            var item = item
            if item.queuedAt > now {
                item.queuedAt = now
                item.nextAttemptAt = min(item.nextAttemptAt, now)
                item.intakeWaitUntil = item.intakeWaitUntil.map { min($0, now) }
            }
            item.nextAttemptAt = min(item.nextAttemptAt, now + (item.intakeWaitUntil == nil ? Self.longestBackoff : Self.longestIntakeWait))
            item.intakeWaitUntil = item.intakeWaitUntil.map { min($0, now + Self.longestIntakeWait) }
            return item
        }
    }

    // MARK: Queueing

    /// One submission, as the JavaScript package takes it: every field but those the client adds.
    struct Call: Sendable {
        var input: JSONObject
        var ref: String?
        var consent: Bool
    }

    private static func isRef(_ text: String) -> Bool { (1...maxRefLength).contains(text.length) }

    private func item(for call: Call, _ type: String, _ device: String, _ queue: [Item]) throws -> Item {
        var body = call.input
        var waitsFor: String?
        if let target = body["place"]?.object {
            guard let ref = target["newPlace"]?.string, Self.isRef(ref) else { throw FeedbackError.invalid(["place.newPlace must be the ref of a new_place report, 1 to \(Self.maxRefLength) characters"]) }
            if let followed = cachedNewPlaces?[ref] {
                guard let place = followed.place else { throw FeedbackError.invalid(["the new place \(ref) was dropped, so nothing can be sent about it"]) }
                body["place"] = .string(place)
            } else if queue.contains(where: { $0.ref == ref && $0.isNewPlace }) {
                waitsFor = ref
                body["place"] = .string(Self.pendingPlace)
            } else {
                throw FeedbackError.invalid(["no new_place report with the ref \(ref) is queued or was sent"])
            }
        }
        let checked = try valid(body, type, device)
        return Item(key: newKey(), ref: call.ref, body: checked, queuedAt: now, waitsFor: waitsFor)
    }

    /// The submission as it is sent, once the intake's own checks pass.
    private func valid(_ body: JSONObject, _ type: String, _ device: String, consent: Bool = true) throws -> JSONObject {
        var body = body
        body["type"] = .string(type)
        body["device"] = .string(device)
        body["app_version"] = .string(options.appVersion)
        if consent { body["consent"] = .bool(true) }
        switch Validation.submission(.object(body), now: date) {
        case .valid(let checked): return checked
        case .refused(let problems): throw FeedbackError.invalid(problems)
        }
    }

    /// Checks every call, queues them all with one save, and sends them in one flush. Nothing is queued when any is refused.
    /// `alongside` runs once they are checked and before they are saved, with nothing else reading or saving meanwhile.
    func submit(_ calls: [Call], _ type: String, waits: Bool, alongside: (@Sendable (isolated Intake) async throws -> Void)? = nil) async throws -> [SubmitResult] {
        for call in calls {
            if !call.consent { throw FeedbackError.consentRequired }
            if let ref = call.ref, !Self.isRef(ref) { throw FeedbackError.invalid(["ref must be a string of 1 to \(Self.maxRefLength) characters"]) }
        }
        if calls.isEmpty { return [] }
        let keys = try await serial { try await $0.queue(calls, type, waits: waits, alongside) }
        // Sending goes on when the caller's task is cancelled, as the items are saved.
        let flushing = Task { try await self.flush() }
        if !waits { return keys.map { _ in .queued } }
        // The items are saved, so a failed flush leaves them queued: an error here would have the app send them twice.
        _ = await flushing.result
        awaited.subtract(keys)
        return keys.map { key -> SubmitResult in
            switch outcomes.removeValue(forKey: key) {
            case .sent(let id, let decision): .sent(id: id, decision)
            case .refused(let status): .rejected(httpStatus: status)
            case .dropped, .newPlaceDropped: .rejected(httpStatus: 0)
            case nil: .queued
            }
        }
    }

    private func queue(_ calls: [Call], _ type: String, waits: Bool, _ alongside: (@Sendable (isolated Intake) async throws -> Void)?) async throws -> [String] {
        var queue = try await readQueue()
        _ = try await readNewPlaces()
        let device = try await device()
        let items = try calls.map { try item(for: $0, type, device, queue) }
        try await alongside?(self)
        queue += items
        let keys = items.map(\.key)
        // Past the limit the oldest item goes, but never an erasure: when only erasures are left, they all stay.
        // Items being sent are not counted, as they are on their way out.
        var pushedOut: [Item] = []
        while queue.filter({ !sending.contains($0.key) }).count > options.maxQueueLength,
            let oldest = queue.firstIndex(where: { !Self.erasures.contains($0.type) && !sending.contains($0.key) })
        { pushedOut.append(queue.remove(at: oldest)) }
        if hasUnsavedPlaces { try await writeNewPlaces() }
        try await writeQueue(queue)
        if waits { awaited.formUnion(keys) }
        // Only once the save has gone through, as a failed one leaves these items in the queue.
        for item in pushedOut { record(item, .dropped) }
        // The items are saved, so a failure here is left to the next flush, which saves this again.
        if !pushedOut.isEmpty { try? await writeNewPlaces() }
        return keys
    }

    // MARK: Sent at once

    /// Checks and sends one submission that is never queued, and gives the intake's answer.
    func sendNow(_ body: JSONObject, _ type: String) async throws -> JSON {
        let checked = try valid(body, type, try await deviceID(), consent: false)
        let request = FeedbackRequest(url: address("/v1/feedback"), method: "POST", headers: jsonHeaders(), body: Data(JSON.object(checked).text.utf8))
        guard let reply = await reply(to: request) else { throw FeedbackError.unreachable }
        guard (200..<300).contains(reply.status) else {
            throw FeedbackError.refused(httpStatus: reply.status, details: reply.answer?["details"]?.array?.compactMap(\.string) ?? [])
        }
        return reply.answer ?? .null
    }

    /// Where each contribution is, in the order asked. An id that is not one the intake knows is `unknown` without asking.
    func progress(_ path: String, _ ids: [String], _ isID: Pattern) async throws -> [ContributionProgress] {
        var seen: Set<String> = []
        let asked = ids.filter { isID.matches($0) && seen.insert($0).inserted }
        var found: [String: JSON] = [:]
        for start in stride(from: 0, to: asked.count, by: Self.maxProgressIDs) {
            let part = asked[start..<min(start + Self.maxProgressIDs, asked.count)]
            let request = FeedbackRequest(url: address("\(path)?ids=\(part.joined(separator: ","))"), method: "GET", headers: ["accept": "application/json"], body: nil)
            guard let reply = await reply(to: request) else { throw FeedbackError.unreachable }
            guard (200..<300).contains(reply.status), let items = reply.answer?["items"]?.array else { throw FeedbackError.refused(httpStatus: reply.status, details: []) }
            for item in items { if let id = item["id"]?.string, part.contains(id) { found[id] = item } }
        }
        return ids.map { ContributionProgress(id: $0, found[$0]) }
    }

    // MARK: How things stand

    func pending() async throws -> Int { try await serial { try await $0.readQueue().count } }

    func newPlace(_ ref: String) async throws -> NewPlaceStatus {
        try await serial { intake in
            if let followed = try await intake.readNewPlaces()[ref] { return followed.place.map(NewPlaceStatus.sent) ?? .dropped }
            return try await intake.readQueue().contains { $0.ref == ref && $0.isNewPlace } ? .waiting : .unknown
        }
    }

    func queuedRefs() async throws -> [String] {
        try await serial { intake in
            let told = intake.telling.sorted { $0.key < $1.key }.map(\.value.ref) + intake.answers.map(\.ref)
            var seen: Set<String> = []
            return (try await intake.readQueue().map(\.ref) + told).compactMap { $0 }.filter { seen.insert($0).inserted }
        }
    }

    func summary() async throws -> QueueSummary {
        try await serial { intake in
            let queue = try await intake.readQueue()
            let now = intake.now
            func date(_ milliseconds: Double?) -> Date? { milliseconds.map { Date(timeIntervalSince1970: $0 / 1000) } }
            let sendable = queue.filter { $0.waitsFor == nil }
            return QueueSummary(
                items: queue.count, tried: queue.filter { $0.attempts > 0 }.count, oldestQueuedAt: date(queue.map(\.queuedAt).min()), mostAttempts: Int(min(max(queue.map(\.attempts).max() ?? 0, 0), 1_000_000)),
                types: Set(queue.map(\.type)).sorted(), nextAttemptAt: date(sendable.map(\.nextAttemptAt).filter { $0 > now }.min()),
                intakeWaitUntil: date(sendable.compactMap(\.intakeWaitUntil).filter { $0 > now }.max()), waitingForNewPlace: queue.count - sendable.count)
        }
    }

    // MARK: Photos

    /// How many uploads are under way for each contributor. A request to erase their photos waits for them.
    private var uploads: [String: Int] = [:]
    private var hasHeldErasure = false

    /// How many times each contributor asked for their photos to be erased, to tell whether it was while one was on its way.
    private var photoErasures: [String: Int] = [:]
    func photoErasures(by contributor: String) -> Int { photoErasures[contributor] ?? 0 }
    func notePhotoErasure(by contributor: String) { photoErasures[contributor, default: 0] += 1 }

    /// Whether a request to erase the contributor's photos is still queued. A photo sent before it would go with the others.
    func isPhotoErasureQueued(by contributor: String) async throws -> Bool {
        try await serial { try await $0.readQueue().contains { $0.type == "photo_erasure" && $0.contributor == contributor } }
    }

    /// Runs an upload. A request to erase the contributor's photos that was held back for it goes once it is over.
    func uploading<T: Sendable>(for contributor: String, _ work: @Sendable () async throws -> T) async rethrows -> T {
        uploads[contributor, default: 0] += 1
        defer {
            uploads[contributor] = uploads[contributor].flatMap { $0 > 1 ? $0 - 1 : nil }
            if hasHeldErasure, uploads[contributor] == nil {
                hasHeldErasure = false
                Task { try? await self.flush() }
            }
        }
        return try await work()
    }

    /// The photos waiting for a new place's id. The app keeps the files.
    func waitingPhotos() async throws -> [WaitingPhoto] {
        let text = try await options.storage.value(for: "\(prefix).waitingphotos")
        return (text.flatMap { JSON($0) }?.array ?? []).compactMap(WaitingPhoto.init)
    }

    func writeWaitingPhotos(_ photos: [WaitingPhoto]) async throws { try await write(photos.isEmpty ? nil : .array(photos.map(\.json)), "waitingphotos") }
}

/// Ids as Open Camping DB makes them.
public enum PlaceID {
    /// The id a new place has, from the id the intake answered its report with.
    public static func of(newPlace feedbackID: String) -> String { "ocdb_\(feedbackID.hasPrefix("fb_") ? String(feedbackID.dropFirst(3)) : feedbackID)" }
}
