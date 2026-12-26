import Foundation

/// The queue, and every request to an intake: the part both clients share.
///
/// It follows `client.ts` of `@opencampingdb/feedback` step for step, down to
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
    }

    func address(_ path: String) -> URL { URL(string: base + path)! }
    nonisolated var now: Double { options.now() }
    nonisolated var date: Date { Date(timeIntervalSince1970: options.now() / 1000) }

    // MARK: One at a time

    private var last: Task<Void, Never>?

    /// Runs `work` after every earlier one is done, whatever happens to the task that asked.
    ///
    /// Work that fails may have changed the queue in memory without saving it, so the next reads it from storage again.
    func serial<T: Sendable>(_ work: @escaping @Sendable (isolated Intake) async throws -> T) async throws -> T {
        let before = last
        let running = Task {
            await before?.value
            do {
                return try await work(self)
            } catch {
                self.cachedQueue = nil
                throw error
            }
        }
        last = Task { _ = await running.result }
        return try await running.value
    }

    // MARK: Storage

    /// An item in the queue. A class, so a send can note its next try on the item itself.
    final class Item {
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

        init?(_ json: JSON) {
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
        let queue = list.compactMap(Item.init)
        // Every item needs a key the intake takes. One without gets a new one, kept from now on.
        let unkeyed = queue.filter { !Validation.idempotencyKey.matches($0.key) }
        for item in unkeyed { item.key = newKey() }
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
    private struct Followed {
        /// Its id, or nil when it was dropped.
        var place: String?
        var at: Double
    }

    private var cachedNewPlaces: [String: Followed]?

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
    }

    private var cachedDevice: String?

    /// The install's id, a random UUID made the first time it is needed.
    private func device() async throws -> String {
        if let device = options.deviceID ?? cachedDevice { return device }
        let key = "\(prefix).device"
        if let stored = try await options.storage.value(for: key), !stored.isEmpty {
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

    /// The answer to a request, or nil when there was none in time.
    func reply(to request: FeedbackRequest, isLimited: Bool = true) async -> Reply? {
        let transport = options.transport
        let response = isLimited ? try? await withTimeLimit(options.timeout) { try await transport.send(request) } : try? await transport.send(request)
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

    /// Tells the app of a refused attestation. True when the answer is one.
    @discardableResult
    func tellRefusal(_ reply: Reply) async -> Bool {
        guard let refusal = AttestationRefusal(status: reply.status, reply.answer) else { return false }
        await options.onAttestationRejected?(refusal)
        return true
    }

    // MARK: Settling answers

    private enum Settled {
        case sent(id: String, ItemDecision)
        case refused(Int)
        /// Kept, and the flush stops.
        case kept
    }

    /// What one item's answer means. No answer, 408, 429, 5xx and a refused assertion keep the item. The intake's own refusal drops it.
    private func settle(_ item: Item, _ reply: Reply, tellsRefusal: Bool = true) async -> Settled {
        switch reply.status {
        // A 2xx without a readable body still means the intake has it.
        case 200..<300: return .sent(id: reply.answer?["id"]?.string ?? "", ItemDecision(reply.answer))
        case 429:
            if let seconds = reply.retryAfter, seconds.isFinite, seconds > 0 {
                item.attempts += 1
                item.nextAttemptAt = now + min(seconds * 1000, Self.longestIntakeWait)
                item.intakeWaitUntil = item.nextAttemptAt
            }
            return .kept
        case 408, 500...: return .kept
        default: break
        }
        // The next try brings a fresh assertion or token. Any other 401, such as an unknown app key, drops the item.
        if AttestationRefusal(status: reply.status, reply.answer) != nil {
            if tellsRefusal { await tellRefusal(reply) }
            return .kept
        }
        let error = reply.answer?["error"]?.string
        if reply.status == 401, error == "human_check_required" || error == "human_check_failed" { return .kept }
        // Anything but the intake's own words, such as a firewall's page, says nothing about the item.
        return error == nil ? .kept : .refused(reply.status)
    }

    private func sendOne(_ item: Item) async -> Settled {
        guard let reply = await post("/v1/feedback", JSON.object(item.body).text, key: item.key) else { return .kept }
        return await settle(item, reply)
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
        guard let reply = await post("/v1/feedback/batch", body.text) else { return .settled(items.map { _ in .kept }) }
        if reply.status == 404 || reply.status == 405 { return .noRoute }
        if [400, 403, 413].contains(reply.status) { return reply.answer?["error"]?.string == nil ? .settled(items.map { _ in .kept }) : .refused }
        var out: [Settled] = []
        if reply.status == 200, let answers = reply.answer?["items"]?.array, answers.count == items.count {
            for (item, answer) in zip(items, answers) {
                guard let status = answer["status"]?.number.flatMap({ Int(exactly: $0) }) else {
                    out.append(.kept)
                    continue
                }
                out.append(await settle(item, Reply(status: status, answer: answer, retryAfter: answer["retry_after"]?.number)))
            }
        } else {
            let isTaken = (200..<300).contains(reply.status)
            for (i, item) in items.enumerated() {
                out.append(await settle(item, isTaken ? Reply(status: reply.status, answer: nil, retryAfter: nil) : reply, tellsRefusal: i == 0))
            }
        }
        return .settled(out)
    }

    // MARK: Answers

    /// The keys of the items a call is waiting on, with what became of each.
    private var awaited: Set<String> = []
    private var outcomes: [String: Answer.Outcome] = [:]
    /// Answers for the app, kept until the queue is saved.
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
    func flush(ignoresBackoff: Bool = false) async throws -> FlushResult {
        let result = try await serial { try await $0.flushQueue(ignoresBackoff) }
        await tellAnswers()
        return result
    }

    private func flushQueue(_ ignoresBackoff: Bool) async throws -> FlushResult {
        let queue = try await readQueue()
        _ = try await readNewPlaces()
        let start = now
        mendTimes(queue, start)
        var done: Set<ObjectIdentifier> = []
        var tried: Set<ObjectIdentifier> = []
        var (sent, dropped) = (0, 0)
        var isStopped = false
        while true {
            // Outcomes are recorded in queue order within each round.
            var outcomes: [ObjectIdentifier: Answer.Outcome] = [:]
            var due: [Item] = []
            for item in queue where !done.contains(ObjectIdentifier(item)) && !tried.contains(ObjectIdentifier(item)) {
                var unsent: Answer.Outcome?
                if start - item.queuedAt > options.maxQueueAge * 1000 {
                    unsent = .dropped
                } else if let ref = item.waitsFor {
                    // Still waiting for its new place: kept unsent, and never in the way of the items after it.
                    guard let followed = cachedNewPlaces?[ref] else { continue }
                    if let place = followed.place {
                        item.body["place"] = .string(place)
                        item.waitsFor = nil
                    } else {
                        unsent = .newPlaceDropped
                    }
                }
                if let unsent {
                    outcomes[ObjectIdentifier(item)] = unsent
                    done.insert(ObjectIdentifier(item))
                    dropped += 1
                    continue
                }
                if let until = item.intakeWaitUntil, until <= start { item.intakeWaitUntil = nil }
                let dueAt = ignoresBackoff ? item.intakeWaitUntil ?? 0 : item.nextAttemptAt
                if !isStopped, dueAt <= start, due.count < options.maxBatchSize { due.append(item) }
            }
            let attempts = due.map(\.attempts)
            let results = await send(due)
            for (item, result) in zip(due, results) {
                let id = ObjectIdentifier(item)
                tried.insert(id)
                switch result {
                case .sent(let answered, let decision):
                    outcomes[id] = .sent(id: answered, decision)
                    done.insert(id)
                    sent += 1
                case .refused(let status):
                    outcomes[id] = .refused(httpStatus: status)
                    done.insert(id)
                    dropped += 1
                case .kept: isStopped = true
                }
            }
            for item in queue { if let outcome = outcomes[ObjectIdentifier(item)] { record(item, outcome) } }
            for (i, result) in results.enumerated() {
                // One the intake gave a wait has had its try counted.
                if case .kept = result, due[i].attempts == attempts[i] {
                    due[i].attempts += 1
                    due[i].nextAttemptAt = start + Self.backoff(due[i].attempts, options.random())
                }
            }
            if results.isEmpty { break }
        }
        let kept = queue.filter { !done.contains(ObjectIdentifier($0)) }
        do {
            try await writeQueue(kept)
            try await writeNewPlaces()
        } catch {
            // With nothing settled, the failed save is the answer. Otherwise the outcomes stand, and a later save, or a
            // resend under the same key after a restart, puts the stored queue right.
            if done.isEmpty { throw error }
            cachedQueue = kept
        }
        return FlushResult(sent: sent, dropped: dropped, remaining: kept.count)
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
    private func mendTimes(_ queue: [Item], _ now: Double) {
        for item in queue {
            if item.queuedAt > now {
                item.queuedAt = now
                item.nextAttemptAt = min(item.nextAttemptAt, now)
                item.intakeWaitUntil = item.intakeWaitUntil.map { min($0, now) }
            }
            item.nextAttemptAt = min(item.nextAttemptAt, now + (item.intakeWaitUntil == nil ? Self.longestBackoff : Self.longestIntakeWait))
            item.intakeWaitUntil = item.intakeWaitUntil.map { min($0, now + Self.longestIntakeWait) }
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
    func submit(_ calls: [Call], _ type: String, waits: Bool) async throws -> [SubmitResult] {
        for call in calls {
            if !call.consent { throw FeedbackError.consentRequired }
            if let ref = call.ref, !Self.isRef(ref) { throw FeedbackError.invalid(["ref must be a string of 1 to \(Self.maxRefLength) characters"]) }
        }
        if calls.isEmpty { return [] }
        let keys = try await serial { try await $0.queue(calls, type, waits: waits) }
        // Sending goes on when the caller's task is cancelled, as the items are saved.
        let sending = Task { try await self.flush() }
        if !waits { return keys.map { _ in .queued } }
        let sent = await sending.result
        awaited.subtract(keys)
        let results = keys.map { key -> SubmitResult in
            switch outcomes.removeValue(forKey: key) {
            case .sent(let id, let decision): .sent(id: id, decision)
            case .refused(let status): .rejected(httpStatus: status)
            case .dropped, .newPlaceDropped: .rejected(httpStatus: 0)
            case nil: .queued
            }
        }
        _ = try sent.get()
        return results
    }

    private func queue(_ calls: [Call], _ type: String, waits: Bool) async throws -> [String] {
        var queue = try await readQueue()
        _ = try await readNewPlaces()
        let device = try await device()
        let items = try calls.map { try item(for: $0, type, device, queue) }
        queue += items
        let keys = items.map(\.key)
        if waits { awaited.formUnion(keys) }
        do {
            while queue.count > options.maxQueueLength, let oldest = queue.firstIndex(where: { !Self.erasures.contains($0.type) }) { record(queue.remove(at: oldest), .dropped) }
            try await writeQueue(queue)
            try await writeNewPlaces()
        } catch {
            awaited.subtract(keys)
            throw error
        }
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
                items: queue.count, tried: queue.filter { $0.attempts > 0 }.count, oldestQueuedAt: date(queue.map(\.queuedAt).min()), mostAttempts: Int(queue.map(\.attempts).max() ?? 0),
                types: Set(queue.map(\.type)).sorted(), nextAttemptAt: date(sendable.map(\.nextAttemptAt).filter { $0 > now }.min()),
                intakeWaitUntil: date(sendable.compactMap(\.intakeWaitUntil).filter { $0 > now }.max()), waitingForNewPlace: queue.count - sendable.count)
        }
    }

    // MARK: Waiting photos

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
