import Foundation
import OpenCampingDBPlaces
import Testing

@testable import OpenCampingDBFeedback

/// What the sessions cannot show: the public calls' own shapes, calls made at once, time limits, and the real storage.
private actor Intakes: FeedbackTransport {
    private(set) var requests: [FeedbackRequest] = []
    private var answers: [FeedbackResponse?]
    private let delay: UInt64
    /// Never answers, whether cancelled or not.
    private let hangs: Bool

    init(_ answers: [FeedbackResponse?] = [], delay: UInt64 = 0, hangs: Bool = false) {
        self.answers = answers
        self.delay = delay
        self.hangs = hangs
    }

    func send(_ request: FeedbackRequest) async throws -> FeedbackResponse {
        requests.append(request)
        if hangs { await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in } }
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        if !answers.isEmpty {
            guard let answer = answers.removeFirst() else { throw URLError(.notConnectedToInternet) }
            return answer
        }
        let items = JSON(request.body ?? Data())?["items"]?.array
        func id(_ i: Int) -> JSON { .object(["status": .number(202), "id": .string("fb_\(String(repeating: "0", count: 24))\(10 + requests.count * 10 % 90 + i)")]) }
        return .json(202 - (items == nil ? 0 : 2), items.map { .object(["items": .array($0.indices.map(id))]) } ?? id(0))
    }

    /// The body of each request, items of a batch one by one.
    var bodies: [JSON] { requests.compactMap { $0.body.flatMap { JSON($0) } }.flatMap { $0["items"]?.array ?? [$0] } }
}

extension FeedbackResponse {
    fileprivate static func json(_ status: Int, _ body: JSON) -> Self { FeedbackResponse(status: status, body: Data(body.text.utf8)) }
}

private actor Memory: FeedbackStorage {
    var values: [String: String] = [:]
    var isFull = false
    func fill(_ isFull: Bool) { self.isFull = isFull }
    func value(for key: String) -> String? { values[key] }
    func set(_ value: String, for key: String) throws {
        if isFull { throw CocoaError(.fileWriteOutOfSpace) }
        values[key] = value
    }
    /// The refs in the stored feedback queue.
    var refs: [String?] { values["ocdb.feedback.queue"].flatMap { JSON($0)?.array }?.map { $0["ref"]?.string } ?? [] }
    var keeps = false
    func keep(_ keeps: Bool) { self.keeps = keeps }
    func remove(_ key: String) throws {
        if keeps, key == "ocdb.feedback.queue" { throw CocoaError(.fileWriteUnknown) }
        values[key] = nil
    }
}

/// An intake whose first request, or another, waits until `release`.
private actor SlowIntake: FeedbackTransport {
    private(set) var count = 0
    private var held: CheckedContinuation<Void, Never>?
    private let holding: Int

    init(holding: Int = 1) { self.holding = holding }

    func send(_ request: FeedbackRequest) async -> FeedbackResponse {
        count += 1
        let id = count
        if id == holding { await withCheckedContinuation { held = $0 } }
        return .json(202, ["id": .string("fb_\(String(repeating: "0", count: 25))\(id)")])
    }

    /// Waits for the request it holds.
    func reached() async throws { while held == nil { try await Task.sleep(nanoseconds: 1_000_000) } }

    func release() {
        held?.resume()
        held = nil
    }
}

private actor Heard<T: Sendable> {
    private(set) var all: [T] = []
    func hear(_ one: T) { all.append(one) }

    /// Waits for `count` of them, up to 5 seconds.
    func first(_ count: Int) async throws -> [T] {
        for _ in 0..<500 where all.count < count { try await Task.sleep(nanoseconds: 10_000_000) }
        return all
    }
}

private let place = "ocdb_01JBXK3M8Q4R5S6T7V8W9X0YZA"
private let contributor = "contributor_0123456789"

private func options(_ transport: any FeedbackTransport, _ storage: any FeedbackStorage = Memory()) -> FeedbackOptions {
    var options = FeedbackOptions(endpoint: "https://intake.example.org", appKey: "example-key", appVersion: "1.0", storage: storage, transport: transport)
    options.now = { vectors["now"]!.number! }
    return options
}

@Suite struct Clients {
    @Test func eachReportIsSentAsItsFactorySays() async throws {
        let here = Location(lat: -30.12345678, lon: 150)
        let reports: [(Report, JSON)] = [
            (.fact(.showers, true, firstHand: .saysSo, note: "Hot"), ["kind": "fact", "fact": "showers", "value": true, "first_hand": "says_so", "note": "Hot"]),
            (.fact(.website, "https://park.nsw.gov.au", source: "https://park.nsw.gov.au/x"), ["kind": "fact", "fact": "website", "value": "https://park.nsw.gov.au", "source": "https://park.nsw.gov.au/x"]),
            (.fact(.address, .address(PlaceAddress(street: "Main Street", state: "NSW"))), ["kind": "fact", "fact": "address", "value": ["street": "Main Street", "state": "NSW"]]),
            (.doubt(.pets, firstHand: .seenNearby), ["kind": "doubt", "fact": "pets", "first_hand": "seen_nearby"]),
            (.clear(.showers), ["kind": "clear", "fact": "showers"]),
            (.contact(.phone, .wrong), ["kind": "contact", "fact": "phone", "reason": "wrong"]),
            (.closed(firstHand: .saysSo, source: "https://example.com/news"), ["kind": "closed", "first_hand": "says_so", "source": "https://example.com/news"]),
            (.reopened(), ["kind": "reopened"]),
            (.wrongLocation(here), ["kind": "wrong_location"]),
            (.name("River Bend"), ["kind": "name", "value": "River Bend"]),
            (.description("Quiet sites."), ["kind": "description", "value": "Quiet sites."]),
            (.kind(.campground), ["kind": "kind", "place_kind": "campground"]),
            (.remove(.privateLand), ["kind": "remove", "reason": "private_land"]),
            (.commonsMismatch(file: "Camp.jpg"), ["kind": "commons_mismatch", "file": "Camp.jpg"]),
            (.other(note: "The gate is stiff"), ["kind": "other", "note": "The gate is stiff"]),
        ]
        let intake = Intakes()
        let client = try FeedbackClient(options(intake))
        for (report, _) in reports {
            guard case .sent = try await client.report(report, about: .id(place), contributor: contributor, consent: true) else {
                Issue.record("not sent: \(report)")
                continue
            }
        }
        let bodies = await intake.bodies
        #expect(bodies.map { $0["report"] } == reports.map(\.1))
        #expect(bodies.compactMap { $0["location"] } == [["lat": -30.123457, "lon": 150]])
        #expect(here.asSent == Location(lat: -30.123457, lon: 150))
        for body in bodies {
            #expect(body["place"] == .string(place) && body["contributor"] == .string(contributor) && body["consent"] == true && body["app_version"] == "1.0" && body["type"] == "report")
        }
    }

    @Test func theOtherCallsAreSentAsTheirTypesSay() async throws {
        let intake = Intakes()
        let client = try FeedbackClient(options(intake))
        let new = NewPlace(
            at: Location(lat: -30, lon: 150), name: "River Bend", kind: .campground, phone: "0412 345 678", website: "https://example.com", email: "camp@example.com", address: PlaceAddress(street: "Main Street"),
            description: "Quiet.", fee: "donation", note: "Small")
        try await client.addPlace(new, contributor: contributor, consent: true)
        try await client.review(Review(stars: 5, text: "Shady", visited: "2026-10", visitedNearby: true), of: .id(place), contributor: contributor, contributorProof: "a.b", consent: true)
        try await client.check(PlaceCheck(visited: "2026-11-14", stillThere: false, nearby: true), of: .id(place), consent: true)
        try await client.reportReview("rev_\(String(repeating: "0", count: 26))", .offTopic, of: place, consent: true)
        try await client.eraseReviews(by: contributor, contributorProof: "a.b", consent: true)
        try await client.withdraw(place, consent: true)
        let facts = try await client.reportFacts([Fact(.showers, true), Fact(.pets, "leashed")], about: .id(place), firstHand: .saysSo, consent: true, ref: "edit")
        #expect(facts.map(\.name) == [.showers, .pets])
        let fields = await intake.bodies.map { body in
            JSON.object(JSONObject(["type", "place", "location", "report", "review", "check", "review_report", "contributor_proof"].map { ($0, body[$0]) }))
        }
        #expect(
            fields == [
                [
                    "type": "report", "place": .null, "location": ["lat": -30, "lon": 150],
                    "report": [
                        "kind": "new_place", "name": "River Bend", "place_kind": "campground", "contacts": ["phone": "0412 345 678", "website": "https://example.com", "email": "camp@example.com"],
                        "address": ["street": "Main Street"], "description": "Quiet.", "fee": "donation", "note": "Small",
                    ],
                ],
                ["type": "review", "place": .string(place), "review": ["stars": 5, "text": "Shady", "visited": "2026-10", "visited_nearby": true], "contributor_proof": "a.b"],
                ["type": "check", "place": .string(place), "check": ["visited": "2026-11-14", "still_there": false, "nearby": true]],
                ["type": "review_report", "place": .string(place), "review_report": ["review": .string("rev_\(String(repeating: "0", count: 26))"), "reason": "off_topic"]],
                ["type": "review_erasure", "place": .null, "contributor_proof": "a.b"],
                ["type": "withdraw", "place": .string(place)],
                ["type": "report", "place": .string(place), "report": ["kind": "fact", "fact": "showers", "value": true, "first_hand": "says_so"]],
                ["type": "report", "place": .string(place), "report": ["kind": "fact", "fact": "pets", "value": "leashed", "first_hand": "says_so"]],
            ])
    }

    @Test func ownersRequestsAreSentAtOnce() async throws {
        let answer = FeedbackResponse.json(202, ["id": "fb_1", "code": "OCDB-7KQ2", "token": "secret"])
        let intake = Intakes([answer, answer, answer, answer, nil])
        let client = try FeedbackClient(options(intake))
        let owner = OwnerContact(name: "Bo", email: "bo@example.com")
        let claim = try await client.claimPlace(place, owner: owner, proofURL: "https://example.com", termsAccepted: true)
        #expect(claim == OwnerClaim(id: "fb_1", code: "OCDB-7KQ2", token: "secret"))
        _ = try await client.listPlace(
            OwnerListing(at: Location(lat: -30, lon: 150), name: "Farm", description: "Quiet.", facts: [Fact(.phone, "0412 345 678")]), owner: owner, proofURL: "https://example.com", termsAccepted: true)
        let token = String(repeating: "t", count: 43)
        try await client.updatePlace(place, OwnerUpdate(facts: [Fact(.showers, false)], description: "", status: .temporarilyClosed(reopens: "2027-01-01"), name: "Farm", location: Location(lat: -30, lon: 150)), token: token, termsAccepted: true)
        try await client.updatePlace(place, OwnerUpdate(status: .open), token: token, termsAccepted: true)
        let bodies = await intake.bodies
        #expect(bodies[0]["claim"] == ["proof_url": "https://example.com"] && bodies[0]["owner"] == ["name": "Bo", "email": "bo@example.com"])
        #expect(bodies[1]["listing"] == ["name": "Farm", "description": "Quiet.", "facts": ["phone": "0412 345 678"]] && bodies[1]["place"] == .null)
        #expect(bodies[2]["update"] == ["facts": ["showers": false], "description": "", "status": "temporarily_closed", "reopens": "2027-01-01", "name": "Farm", "location": ["lat": -30, "lon": 150]])
        #expect(bodies[3]["update"] == ["status": "open"])
        await #expect(throws: FeedbackError.unreachable) { try await client.updatePlace(place, OwnerUpdate(status: .open), token: token, termsAccepted: true) }
        await #expect(throws: FeedbackError.ownerTermsRequired) { try await client.updatePlace(place, OwnerUpdate(status: .open), token: token, termsAccepted: false) }
        #expect(try await client.pending() == 0)
    }

    @Test func notWaitingAnswersQueuedAndTellsLater() async throws {
        let heard = Heard<Answer>()
        var options = options(Intakes(delay: 50_000_000))
        options.onAnswered = { await heard.hear($0) }
        let client = try FeedbackClient(options)
        #expect(try await client.report(.closed(), about: .id(place), consent: true, ref: "a", wait: false) == .queued)
        let answers = try await heard.first(1)
        #expect(answers.map(\.ref) == ["a"])
        #expect(try await client.pending() == 0)
        await #expect(throws: FeedbackError.self) { try await client.report(.fact(.showers, "x"), about: .id(place), consent: true, wait: false) }
    }

    @Test func callsMadeTogetherLoseNothing() async throws {
        let intake = Intakes(delay: 1_000_000)
        let heard = Heard<Answer>()
        var options = options(intake)
        options.onAnswered = { await heard.hear($0) }
        let client = try FeedbackClient(options)
        let results = try await withThrowingTaskGroup(of: SubmitResult.self) { group in
            for i in 0..<40 { group.addTask { try await client.report(.other(note: "Note \(i) here"), about: .id(place), consent: true, ref: "r\(i)") } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(results.allSatisfy { if case .sent = $0 { true } else { false } })
        #expect(await Set(intake.bodies.map { $0["report"]!["note"]! }).count == 40)
        #expect(await intake.bodies.count == 40)
        #expect(Set(try await heard.first(40).map(\.ref)).count == 40)
        #expect(try await client.queuedRefs().isEmpty)
    }

    @Test func aCancelledCallStillSendsWhatItSaved() async throws {
        let intake = Intakes(delay: 100_000_000)
        let client = try FeedbackClient(options(intake))
        let call = Task { try await client.report(.closed(), about: .id(place), consent: true) }
        while await intake.requests.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        call.cancel()
        _ = try? await call.value
        #expect(try await client.pending() == 0)
    }

    @Test func givesUpOnARequestOrProofThatNeverAnswers() async throws {
        var hung = options(Intakes(hangs: true))
        hung.timeout = 0.05
        #expect(try await FeedbackClient(hung).report(.closed(), about: .id(place), consent: true) == .queued)
        await #expect(throws: FeedbackError.unreachable) { try await FeedbackClient(hung).progress(["fb_\(String(repeating: "0", count: 26))"]) }

        let intake = Intakes()
        var unproven = options(intake)
        unproven.timeout = 0.05
        unproven.attest = { _ in
            await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
            return [:]
        }
        #expect(try await FeedbackClient(unproven).report(.closed(), about: .id(place), consent: true) == .queued)
        #expect(await intake.requests.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func savesANewItemWhileAFlushWaitsForTheIntake() async throws {
        let (intake, storage, heard) = (SlowIntake(), Memory(), Heard<Answer>())
        var options = options(intake, storage)
        options.maxQueueLength = 1
        options.onAnswered = { await heard.hear($0) }
        let client = try FeedbackClient(options)
        async let first = client.report(.closed(), about: .id(place), consent: true, ref: "a")
        try await intake.reached()
        #expect(try await client.report(.closed(), about: .id(place), consent: true, ref: "b", wait: false) == .queued)
        #expect(await storage.refs == ["a", "b"])
        // A failed save meanwhile takes nothing from the flush. The item being sent is not dropped to make room.
        await storage.fill(true)
        await #expect(throws: CocoaError.self) { try await client.report(.closed(), about: .id(place), consent: true, ref: "x", wait: false) }
        await storage.fill(false)
        #expect(try await client.report(.closed(), about: .id(place), consent: true, ref: "c", wait: false) == .queued)
        #expect(await storage.refs == ["a", "c"])
        #expect(try await client.pending() == 2)
        await intake.release()
        guard case .sent = try await first else {
            Issue.record("not sent")
            return
        }
        let answers = try await heard.first(3)
        #expect(answers.map(\.ref) == ["b", "a", "c"])
        #expect(answers.first?.outcome == .dropped)
        #expect(await intake.count == 2)
        #expect(await storage.refs == [])
    }

    @Test func aFailedSaveNeitherLosesNorTellsWrongly() async throws {
        let (storage, heard) = (Memory(), Heard<Answer>())
        var options = options(Intakes([nil, nil, nil]), storage)
        options.maxQueueLength = 1
        options.onAnswered = { await heard.hear($0) }
        // The save after the send fails. The item was saved before it, so it is queued.
        options.attest = { _ in
            await storage.fill(true)
            return [:]
        }
        let client = try FeedbackClient(options)
        #expect(try await client.report(.closed(), about: .id(place), consent: true, ref: "a") == .queued)
        #expect(await storage.refs == ["a"])
        await #expect(throws: CocoaError.self) { try await client.report(.closed(), about: .id(place), consent: true, ref: "b") }
        await storage.fill(false)
        #expect(try await client.queuedRefs() == ["a"])
        await #expect(throws: CocoaError.self) { try await client.flush(ignoringBackoff: true) }
        #expect(await heard.all.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func theAppsHooksMaySendAndFlush() async throws {
        let (told, box) = (Heard<String>(), Heard<FeedbackClient>())
        var options = options(Intakes([.json(401, ["error": "attestation_invalid"])]))
        options.onAttestationRejected = { _ in
            await told.hear("refused")
            _ = try? await box.all[0].flush(ignoringBackoff: true)
            _ = try? await box.all[0].report(.closed(), about: .id(place), consent: true, ref: "again")
        }
        options.onAnswered = {
            await told.hear($0.ref ?? "")
            if $0.ref == "a" { _ = try? await box.all[0].report(.closed(), about: .id(place), consent: true, ref: "after") }
        }
        let client = try FeedbackClient(options)
        await box.hear(client)
        guard case .sent = try await client.report(.closed(), about: .id(place), consent: true, ref: "a") else {
            Issue.record("not sent")
            return
        }
        #expect(await told.all == ["refused", "a", "after", "again"])
    }

    @Test(.timeLimit(.minutes(1))) func aSentPlaceIsKnownAfterTheAppClosesMidFlush() async throws {
        let (intake, storage) = (SlowIntake(holding: 2), Memory())
        var options = options(intake, storage)
        options.maxBatchSize = 1
        let client = try FeedbackClient(options)
        try await client.addPlace(NewPlace(at: Location(lat: -30, lon: 150), name: "River Bend"), consent: true, ref: "np", wait: false)
        async let second = client.report(.closed(), about: .newPlace(ref: "np"), consent: true, ref: "a")
        try await intake.reached()
        try await client.report(.closed(), about: .id(place), consent: true, ref: "b", wait: false)
        #expect(await storage.refs == ["a", "b"])
        #expect(try await FeedbackClient(options).newPlace(ref: "np") == .sent(place: "ocdb_\(String(repeating: "0", count: 25))1"))
        await intake.release()
        _ = try await second
    }

    @Test func anItemSentBeforeAFailedSaveIsNotSentAgain() async throws {
        let (intake, storage, heard) = (Intakes(), Memory(), Heard<Answer>())
        var options = options(intake, storage)
        options.onAnswered = { await heard.hear($0) }
        let client = try FeedbackClient(options)
        await storage.keep(true)
        try await client.report(.closed(), about: .id(place), consent: true, ref: "a")
        await #expect(throws: FeedbackError.self) { try await client.report(.closed(), about: .id("nowhere"), consent: true) }
        await storage.keep(false)
        try await client.flush()
        #expect(await heard.all.map(\.ref) == ["a"])
        #expect(await intake.requests.count == 1)
        #expect(await storage.refs == [])
    }

    @Test func aFactGivenTwiceIsRefused() async throws {
        let client = try FeedbackClient(options(Intakes()))
        await #expect(throws: FeedbackError.invalid(["showers is given twice"])) {
            try await client.reportFacts([Fact(.showers, true), Fact(.showers, false)], about: .id(place), consent: true)
        }
    }

    @Test func aStoredCountPastAnIntegerIsRead() async throws {
        let storage = Memory()
        try await storage.set("[{\"localId\":\"x\",\"body\":{\"type\":\"check\"},\"attempts\":1e300}]", for: "ocdb.feedback.queue")
        #expect(try await FeedbackClient(options(Intakes(), storage)).queueSummary().mostAttempts == 1_000_000)
    }

    @Test func theAppsHooksMayCallTheClient() async throws {
        let heard = Heard<Int>()
        let box = Heard<FeedbackClient>()
        var options = options(Intakes())
        options.onAnswered = { _ in
            if let client = await box.all.first, let pending = try? await client.pending() { await heard.hear(pending) }
        }
        let client = try FeedbackClient(options)
        await box.hear(client)
        try await client.report(.closed(), about: .id(place), consent: true)
        #expect(await heard.all == [0])
    }

    @Test func aRefusalSaysWhetherTheKeyIsDone() async throws {
        let heard = Heard<AttestationRefusal>()
        var options = options(Intakes([.json(401, ["error": "attestation_invalid", "reason": "bad_signature"]), .json(401, ["error": "attestation_invalid", "reason": "new_reason"])]))
        options.attest = { _ in ["x-attest-platform": "ios"] }
        options.onAttestationRejected = { await heard.hear($0) }
        let client = try FeedbackClient(options)
        #expect(try await client.report(.closed(), about: .id(place), consent: true) == .queued)
        try await client.flush(ignoringBackoff: true)
        #expect(await heard.all.map(\.isKeyUnusable) == [true, false])
        #expect(await heard.all.last?.reason?.rawValue == "new_reason")
    }

    @Test func optionsThatCannotBeUsedAreRefused() {
        let good = options(Intakes())
        func refused(_ change: (inout FeedbackOptions) -> Void) {
            var changed = good
            change(&changed)
            #expect(throws: FeedbackError.self) { try FeedbackClient(changed) }
        }
        refused { $0.endpoint = "http://intake.example.org" }
        refused { $0.appKey = "" }
        refused { $0.appVersion = "" }
        refused { $0.maxBatchSize = 51 }
        refused { $0.timeout = 0 }
        refused { $0.timeout = .nan }
        refused { $0.deviceID = "me" }
    }

    @Test func helpersForAForm() {
        #expect(FeedbackText.firstProblem(nil, "Quiet spot", "Call 0412 345 678") == .contact)
        #expect(FeedbackText.firstProblem(nil, "Quiet spot") == nil)
        #expect(FactName.pets.accepts("leashed") && !FactName.pets.accepts("cats"))
        #expect(PhotoDetails(focus: .init(x: 0.5, y: 1), caption: "Dusk", taken: "2020-01").problems.isEmpty)
        #expect(PhotoDetails(focus: .init(x: 2, y: 1), caption: String(repeating: "xy ", count: 70), taken: "1980-01").problems.count == 3)
    }
}

@Suite struct Photos {
    private let files = PhotoFiles(full: Data(base64Encoded: vectors["files"]!["full"]!.string!)!, thumbnail: Data(base64Encoded: vectors["files"]!["thumb"]!.string!)!)

    @Test func aPhotoOfANewPlaceGoesOnceItHasAnID() async throws {
        let feedbackIntake = Intakes([nil])
        let feedback = try FeedbackClient(options(feedbackIntake))
        try await feedback.addPlace(NewPlace(at: Location(lat: -30, lon: 150), name: "River Bend"), contributor: contributor, consent: true, ref: "draft")
        let intake = Intakes([.json(202, ["id": "pho_1"])], delay: 20_000_000)
        let settled = Heard<PhotoSettled>()
        let photos = try PhotoClient(options(intake), newPlaces: .init(status: { try await feedback.newPlace(ref: $0) }, load: { [files] _ in files }, onSettled: { await settled.hear($0) }))
        #expect(try await photos.send(files, of: .newPlace(ref: "draft"), key: "one", contributor: contributor, consent: true) == .waiting)
        try await photos.flush()
        #expect(try await photos.waitingPhotoKeys() == ["one"])

        try await feedback.flush(ignoringBackoff: true)
        guard case .sent(let id) = try await feedback.newPlace(ref: "draft") else {
            Issue.record("the new place was not sent")
            return
        }
        // Flushes at the same time upload it once.
        async let first = photos.flush()
        async let second = photos.flush()
        _ = try await (first, second)
        #expect(await settled.all == [PhotoSettled(key: "one", newPlace: "draft", outcome: .sent(id: "pho_1", place: id))])
        #expect(await intake.requests.count == 1)
        #expect(try await photos.waitingPhotoKeys().isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func theAppsHooksMayFlushAndAskAgain() async throws {
        let (settled, refused, box) = (Heard<PhotoSettled>(), Heard<AttestationRefusal>(), Heard<PhotoClient>())
        let refusal = FeedbackResponse.json(401, ["error": "attestation_invalid"])
        let pass = FeedbackResponse.json(200, ["pass": "p", "expires": .string(Timestamp.text(Date(timeIntervalSince1970: vectorsNow.timeIntervalSince1970 + 3600)))])
        // The upload is refused, then the pass the hook asks for. The second refusal waits for the hook to end.
        let intake = Intakes([refusal, refusal, .json(202, ["id": "pho_1"]), pass])
        let isSent = Heard<Bool>()
        var options = options(intake)
        options.onAttestationRejected = {
            await refused.hear($0)
            _ = try? await box.all[0].photoPass()
            _ = try? await box.all[0].flush()
        }
        let photos = try PhotoClient(
            options,
            newPlaces: .init(
                status: { _ in await isSent.all.isEmpty ? .waiting : .sent(place: place) }, load: { [files] _ in files },
                onSettled: {
                    await settled.hear($0)
                    _ = try? await box.all[0].flush()
                }))
        await box.hear(photos)
        _ = try await photos.send(files, of: .newPlace(ref: "draft"), key: "one", contributor: contributor, consent: true)
        await isSent.hear(true)
        try await photos.flush()
        #expect(await refused.all.count == 2)
        #expect(await intake.requests.count == 4)
        #expect(await settled.all.map(\.outcome) == [.sent(id: "pho_1", place: place)])
    }

    @Test func uploadsHoldNoMetadataAndWaitAsLongAsTheyNeed() async throws {
        let intake = Intakes([.json(202, ["id": "pho_1"])], delay: 150_000_000)
        var options = options(intake)
        options.timeout = 0.05
        #expect(try await PhotoClient(options).send(files, of: .id(place), contributor: contributor, consent: true) == .sent(id: "pho_1"))
        let body = await intake.requests[0].body!
        #expect(body == JPEG.withoutMetadata(files.full) + JPEG.withoutMetadata(files.thumbnail))
        #expect(body.range(of: Data("GPS".utf8)) == nil)
    }

    /// What is left in one can still say where it was taken.
    @Test func aDamagedPhotoIsNotSent() async throws {
        let intake = Intakes([])
        let photos = try PhotoClient(options(intake), newPlaces: .init(status: { _ in .waiting }, load: { _ in nil }, onSettled: { _ in }))
        let damaged = Data([0xff, 0xd8, 0xff, 0xdb, 0xff, 0xf0, 1])
        for target in [PlaceTarget.id(place), .newPlace(ref: "draft")] {
            await #expect(throws: FeedbackError.invalid(["full is damaged: decode it and encode it again"])) {
                try await photos.send(PhotoFiles(full: damaged, thumbnail: files.thumbnail), of: target, key: "one", contributor: contributor, consent: true)
            }
            await #expect(throws: FeedbackError.invalid(["thumb is damaged: decode it and encode it again"])) {
                try await photos.send(PhotoFiles(full: files.full, thumbnail: damaged), of: target, key: "one", contributor: contributor, consent: true)
            }
        }
        #expect(await intake.requests.isEmpty)
        #expect(try await photos.waitingPhotoKeys().isEmpty)
    }

    @Test func aPhotoWhosePlaceCannotBeLookedUpDoesNotHoldUpTheNext() async throws {
        let intake = Intakes([.json(202, ["id": "pho_1"])])
        let (settled, isSent) = (Heard<PhotoSettled>(), Heard<Bool>())
        let photos = try PhotoClient(
            options(intake),
            newPlaces: .init(
                status: { [place] ref in
                    guard await !isSent.all.isEmpty else { return .waiting }
                    if ref == "a" { throw FeedbackError.consentRequired }
                    return .sent(place: place)
                }, load: { [files] _ in files }, onSettled: { await settled.hear($0) }))
        for ref in ["a", "b"] { _ = try await photos.send(files, of: .newPlace(ref: ref), key: ref, contributor: contributor, consent: true) }
        await isSent.hear(true)
        try await photos.flush()
        #expect(try await photos.waitingPhotoKeys() == ["a"])
        #expect(await settled.all == [PhotoSettled(key: "b", newPlace: "b", outcome: .sent(id: "pho_1", place: place))])
    }

    @Test func callsForAPassShareOneRequest() async throws {
        let expires = Date(timeIntervalSince1970: vectorsNow.timeIntervalSince1970 + 3600)
        let intake = Intakes([.json(200, ["pass": "abc", "expires": .string(Timestamp.text(expires))])], delay: 20_000_000)
        let photos = try PhotoClient(options(intake))
        async let first = photos.photoPass()
        async let second = photos.photoPass()
        let passes = try await [first, second, photos.photoPass()]
        #expect(passes.allSatisfy { if case .pass("abc", _) = $0 { true } else { false } })
        #expect(await intake.requests.count == 1)
    }
}

@Suite struct FileStorage {
    @Test func keepsValuesAcrossLaunches() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = FileFeedbackStorage(folder: folder)
        #expect(try storage.value(for: "ocdb.feedback.queue") == nil)
        try storage.remove("ocdb.feedback.queue")
        try storage.set("[1]", for: "ocdb.feedback.queue")
        try storage.set("[2] é", for: "ocdb.feedback.queue")
        try storage.set("x", for: "../a/b")
        #expect(try FileFeedbackStorage(folder: folder).value(for: "ocdb.feedback.queue") == "[2] é")
        #expect(try storage.value(for: "../a/b") == "x")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
        try storage.remove("ocdb.feedback.queue")
        #expect(try storage.value(for: "ocdb.feedback.queue") == nil)
    }

    @Test func aFolderThatCannotBeReadIsAnError() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("x".utf8).write(to: file)
        #expect(throws: (any Error).self) { try FileFeedbackStorage(folder: file).set("a", for: "b") }
    }
}

// The tests write JSON as Swift literals.
extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(arrayLiteral elements: JSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSON)...) { self = .object(JSONObject(elements.map { ($0, $1) })) }
}
