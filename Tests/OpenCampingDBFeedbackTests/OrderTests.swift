import Foundation
import OpenCampingDBPlaces
import Testing

@testable import OpenCampingDBFeedback

private actor Storage: FeedbackStorage {
    var values: [String: String] = [:]
    var failing: String?
    func fail(_ key: String?) { failing = key }
    func put(_ value: String, _ key: String) { values[key] = value }
    private var unreadable: String?
    func failReading(_ key: String?) { unreadable = key }
    func value(for key: String) throws -> String? {
        if key == unreadable { throw CocoaError(.fileReadUnknown) }
        return values[key]
    }
    func set(_ value: String, for key: String) throws {
        if key == failing { throw CocoaError(.fileWriteOutOfSpace) }
        values[key] = value
    }
    func remove(_ key: String) throws {
        if key == failing { throw CocoaError(.fileWriteOutOfSpace) }
        values[key] = nil
    }
}

/// An intake that takes everything, or answers as told, and remembers what came in which order.
private actor Service: FeedbackTransport {
    enum Mode { case takes, offline, answers(Int, String) }
    var arrived: [String] = []
    private var mode = Mode.takes
    /// What the intake always fails on.
    var fails: String?
    var tries = 0
    private var holdsPhotos = false
    private var held: [CheckedContinuation<Void, Never>] = []
    var isHolding: Bool { !held.isEmpty }
    func set(_ mode: Mode) { self.mode = mode }
    func fail(_ item: String?) { fails = item }
    func holdPhotos() { holdsPhotos = true }
    func releasePhotos() {
        holdsPhotos = false
        for one in held { one.resume() }
        held = []
    }

    func send(_ request: FeedbackRequest) async throws -> FeedbackResponse {
        switch mode {
        case .offline: throw URLError(.notConnectedToInternet)
        case .answers(let status, let body): return FeedbackResponse(status: status, body: Data(body.utf8))
        case .takes: break
        }
        func take(_ item: JSON) -> JSON {
            let value = item["review"]?["stars"] ?? item["report"]?["value"] ?? item["photo_vote"]?["vote"]
            let name = [item["type"]?.string, value?.text].compactMap { $0 }.joined(separator: " ").replacingOccurrences(of: "\"", with: "")
            if name == fails {
                tries += 1
                return .object(["status": .number(500)])
            }
            arrived.append(name)
            return .object(["status": .number(202), "id": .string("fb_01JBXK3M8Q4R5S6T7V8W9X0Y\(10 + arrived.count)")])
        }
        if request.url.path.hasSuffix("/v1/photos") {
            if holdsPhotos { await withCheckedContinuation { held.append($0) } }
            arrived.append("photo")
            return FeedbackResponse(status: 202, body: Data(#"{"id":"pho_01JBXK3M8Q4R5S6T7V8W9X0YZA"}"#.utf8))
        }
        let body = JSON(request.body ?? Data())!
        if let items = body["items"]?.array { return FeedbackResponse(status: 200, body: Data(JSON.object(["items": .array(items.map(take))]).text.utf8)) }
        let answer = take(body)
        return FeedbackResponse(status: Int(answer["status"]!.number!), body: Data(answer.text.utf8))
    }
}

private final class Clock: @unchecked Sendable { var now: Double = 1_794_700_000_000 }
private actor Heard<Value: Sendable> {
    var all: [Value] = []
    func hear(_ value: Value) { all.append(value) }
}

private let place = "ocdb_01JBXK3M8Q4R5S6T7V8W9X0YZA"
private let someone = "contributor_0123456789"
private let jpeg = Data([0xff, 0xd8, 0xff, 0xda, 0, 2, 1, 2, 3, 0xff, 0xd9])

/// What must hold when things sent at different times meet on the way.
@Suite struct OrderTests {
    private let service = Service()
    private let storage = Storage()
    private let clock = Clock()

    private func options() -> FeedbackOptions {
        var options = FeedbackOptions(endpoint: "https://intake.example.org", appKey: "example-key", appVersion: "1.0.0", storage: storage, transport: service)
        options.now = { [clock] in clock.now }
        return options
    }

    private func review(_ stars: Int) -> Review { Review(stars: stars, visited: "2026-10") }

    @Test func aReviewIsNotSentAfterTheRequestToEraseIt() async throws {
        let answers = Heard<Answer>()
        var options = options()
        options.onAnswered = { await answers.hear($0) }
        let feedback = try FeedbackClient(options)
        await service.set(.offline)
        _ = try await feedback.addPlace(NewPlace(at: Location(lat: -30, lon: 150)), consent: true, ref: "new")
        _ = try await feedback.review(review(1), of: .id(place), contributor: someone, consent: true, ref: "one")
        _ = try await feedback.review(review(2), of: .newPlace(ref: "new"), contributor: someone, consent: true, ref: "two")
        _ = try await feedback.review(review(3), of: .id(place), contributor: "another_0123456789", consent: true)
        _ = try await feedback.eraseReviews(by: someone, consent: true)
        clock.now += 5000
        // One written after the request stays.
        _ = try await feedback.review(review(4), of: .id(place), contributor: someone, consent: true)
        await service.set(.takes)
        clock.now += 86_400_000
        try await feedback.flush()
        try await feedback.flush()
        #expect(await service.arrived == ["report", "review 3", "review_erasure", "review 4"])
        #expect(try await feedback.pending() == 0)
        #expect(await answers.all.filter { $0.outcome == .dropped }.compactMap(\.ref) == ["one", "two"])
    }

    @Test func whatIsWrittenAfterARequestToEraseGoesInALaterFlush() async throws {
        let feedback = try FeedbackClient(options())
        await service.set(.offline)
        _ = try await feedback.eraseReviews(by: someone, consent: true)
        clock.now += 3_600_000
        _ = try await feedback.review(review(4), of: .id(place), contributor: someone, consent: true)
        // A correction to the same place waits with it, and others do not.
        _ = try await feedback.report(.fact(.showers, true), about: .id(place), consent: true)
        _ = try await feedback.report(.fact(.showers, false), about: .id("ocdb_01JBXK3M8Q4R5S6T7V8W9X0YZB"), consent: true)
        await service.set(.takes)
        await service.fail("review_erasure")
        clock.now += 86_400_000
        try await feedback.flush()
        #expect(await service.arrived == ["report false"])
        await service.fail(nil)
        clock.now += 86_400_000
        try await feedback.flush()
        #expect(await service.arrived == ["report false", "review_erasure"])
        try await feedback.flush()
        #expect(await service.arrived == ["report false", "review_erasure", "review 4", "report true"])
    }

    @Test func aCorrectionFollowsWhatItCorrects() async throws {
        let feedback = try FeedbackClient(options())
        await service.set(.offline)
        _ = try await feedback.report(.fact(.showers, true), about: .id(place), consent: true)
        _ = try await feedback.report(.fact(.showers, true), about: .id("ocdb_01JBXK3M8Q4R5S6T7V8W9X0YZB"), consent: true)
        clock.now += 5000
        await service.set(.takes)
        _ = try await feedback.report(.fact(.showers, false), about: .id(place), consent: true)
        // The other place's waits for its own time.
        #expect(await service.arrived == ["report true", "report false"])
        #expect(try await feedback.pending() == 1)
    }

    @Test func oneThatAlwaysFailsDoesNotHoldUpOtherPlaces() async throws {
        var options = options()
        options.maxBatchSize = 1
        let feedback = try FeedbackClient(options)
        await service.fail("report true")
        _ = try await feedback.report(.fact(.showers, true), about: .id(place), consent: true)
        _ = try await feedback.report(.fact(.showers, false), about: .id(place), consent: true)
        for stars in 1...3 { _ = try await feedback.review(review(stars), of: .id("ocdb_01JBXK3M8Q4R5S6T7V8W9X0YZB"), contributor: someone, consent: true) }
        for _ in 0..<20 {
            clock.now += 3 * 3_600_000
            try await feedback.flush()
        }
        #expect(await service.arrived == ["review 1", "review 2", "review 3"])
        #expect(try await feedback.pending() == 2)
        #expect(await service.tries < 20)
    }

    @Test func aCorrectionWaitsWithWhatTheIntakeAskedToWait() async throws {
        let feedback = try FeedbackClient(options())
        await service.set(.answers(429, "{}"))
        // As an intake that asked for a minute left it.
        _ = try await feedback.report(.fact(.showers, true), about: .id(place), consent: true)
        var stored = JSON(await storage.values["ocdb.feedback.queue"]!)!.array![0].object!
        stored["nextAttemptAt"] = .number(clock.now + 60_000)
        stored["intakeWaitUntil"] = .number(clock.now + 60_000)
        await storage.put(JSON.array([.object(stored)]).text, "ocdb.feedback.queue")
        await service.set(.takes)
        let again = try FeedbackClient(options())
        #expect(try await again.report(.fact(.showers, false), about: .id(place), consent: true) == .queued)
        #expect(await service.arrived.isEmpty)
        clock.now += 61_000
        try await again.flush()
        #expect(await service.arrived == ["report true", "report false"])
    }

    @Test func aStoredDeviceIDThatIsNotOneIsMadeAgain() async throws {
        await storage.put("damaged", "ocdb.feedback.device")
        let feedback = try FeedbackClient(options())
        _ = try await feedback.report(.fact(.showers, true), about: .id(place), consent: true)
        #expect(await service.arrived.count == 1)
        #expect(UUID(uuidString: await storage.values["ocdb.feedback.device"] ?? "") != nil)
    }

    // MARK: Photos of a new place

    private func photos(_ status: Heard<NewPlaceStatus>, _ settled: Heard<PhotoSettled>) throws -> PhotoClient {
        try PhotoClient(
            options(), newPlaces: .init(status: { _ in await status.all.last ?? .waiting }, load: { _ in PhotoFiles(full: jpeg, thumbnail: jpeg) }, onSettled: { await settled.hear($0) }))
    }

    private func wait(_ photos: PhotoClient, _ key: String, _ contributor: String = someone) async throws {
        #expect(try await photos.send(PhotoFiles(full: jpeg, thumbnail: jpeg), of: .newPlace(ref: "new"), key: key, contributor: contributor, consent: true) == .waiting)
    }

    @Test func aWaitingPhotoIsNotSentAfterTheRequestToEraseIt() async throws {
        let (status, settled) = (Heard<NewPlaceStatus>(), Heard<PhotoSettled>())
        let photos = try photos(status, settled)
        try await wait(photos, "one")
        try await wait(photos, "two", "another_0123456789")
        _ = try await photos.erasePhotos(by: someone, consent: true)
        #expect(await settled.all == [PhotoSettled(key: "one", newPlace: "new", outcome: .erased)])
        #expect(try await photos.waitingPhotoKeys() == ["two"])
        await status.hear(.sent(place: place))
        try await photos.flush()
        #expect(await service.arrived == ["photo_erasure", "photo"])
    }

    @Test func aRequestToEraseIsSavedWhileAPhotoUploads() async throws {
        let (status, settled) = (Heard<NewPlaceStatus>(), Heard<PhotoSettled>())
        let photos = try photos(status, settled)
        for key in ["one", "two"] { try await wait(photos, key) }
        await status.hear(.sent(place: place))
        await service.holdPhotos()
        let uploading = Task { try await photos.flush() }
        while await !service.isHolding { await Task.yield() }
        #expect(try await photos.erasePhotos(by: someone, consent: true) == .queued)
        #expect(await storage.values["ocdb.photos.queue"]?.contains("photo_erasure") == true)
        #expect(await settled.all.map(\.outcome) == [.erased, .erased])
        // Neither does another flush send it before the photo.
        let flushing = Task { try await photos.flush() }
        await service.releasePhotos()
        _ = try await (uploading.value, flushing.value)
        try await photos.flush()
        #expect(await service.arrived == ["photo", "photo_erasure"])
        #expect(await settled.all.count == 2)
        #expect(try await photos.waitingPhotoKeys().isEmpty)
    }

    @Test func aPhotoUnderTheKeyOfAnErasedOneIsSentToo() async throws {
        let (status, settled) = (Heard<NewPlaceStatus>(), Heard<PhotoSettled>())
        let photos = try photos(status, settled)
        try await wait(photos, "one")
        await status.hear(.sent(place: place))
        await service.holdPhotos()
        let uploading = Task { try await photos.flush() }
        while await !service.isHolding { await Task.yield() }
        _ = try await photos.erasePhotos(by: someone, consent: true)
        clock.now += 5000
        await status.hear(.waiting)
        try await wait(photos, "one")
        await service.releasePhotos()
        _ = try await uploading.value
        #expect(try await photos.waitingPhotoKeys() == ["one"])
        #expect(await settled.all.map(\.outcome) == [.erased])
        await status.hear(.sent(place: place))
        try await photos.flush()
        #expect(await service.arrived.filter { $0 == "photo" }.count == 2)
        #expect(await settled.all.count == 2)
    }

    @Test func aPhotoUnderTheKeyOfOneAlreadySentIsSentToo() async throws {
        let (status, settled) = (Heard<NewPlaceStatus>(), Heard<PhotoSettled>())
        let photos = try photos(status, settled)
        for key in ["one", "two"] { try await wait(photos, key) }
        await status.hear(.sent(place: place))
        await service.holdPhotos()
        let uploading = Task { try await photos.flush() }
        while await !service.isHolding { await Task.yield() }
        // The first arrives, and the second is on its way.
        await service.releasePhotos()
        await service.holdPhotos()
        while await !service.isHolding { await Task.yield() }
        _ = try await photos.erasePhotos(by: someone, consent: true)
        clock.now += 5000
        await status.hear(.waiting)
        try await wait(photos, "one")
        await service.releasePhotos()
        _ = try await uploading.value
        #expect(try await photos.waitingPhotoKeys() == ["one"])
        await status.hear(.sent(place: place))
        try await photos.flush()
        #expect(await service.arrived.filter { $0 == "photo" }.count == 3)
        #expect(await settled.all.map(\.key) == ["one", "two", "one"])
    }

    @Test func aPhotoIsToldThoughTheListCouldNotBeReadOnce() async throws {
        let (status, settled) = (Heard<NewPlaceStatus>(), Heard<PhotoSettled>())
        let photos = try photos(status, settled)
        try await wait(photos, "one")
        await status.hear(.sent(place: place))
        await service.holdPhotos()
        let uploading = Task { try await photos.flush() }
        while await !service.isHolding { await Task.yield() }
        await storage.failReading("ocdb.photos.waitingphotos")
        await service.releasePhotos()
        await #expect(throws: (any Error).self) { try await uploading.value }
        await storage.failReading(nil)
        try await photos.flush()
        #expect(await settled.all.count == 1)
        #expect(try await photos.waitingPhotoKeys().isEmpty)
    }

    @Test func aRequestToEraseFollowsAPhotoSentAtOnce() async throws {
        let photos = try photos(Heard(), Heard())
        await service.holdPhotos()
        let sending = Task { try await photos.send(PhotoFiles(full: jpeg, thumbnail: jpeg), of: .id(place), contributor: someone, consent: true) }
        while await !service.isHolding { await Task.yield() }
        #expect(try await photos.erasePhotos(by: someone, consent: true) == .queued)
        await service.releasePhotos()
        _ = try await sending.value
        // The end of the upload sends it, with no flush of the app's own.
        for _ in 0..<500 where try await photos.pending() > 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(await service.arrived == ["photo", "photo_erasure"])
    }

    @Test func noPhotoGoesBeforeARequestToEraseStillQueued() async throws {
        let (status, settled) = (Heard<NewPlaceStatus>(), Heard<PhotoSettled>())
        let photos = try photos(status, settled)
        func send() async throws -> PhotoResult { try await photos.send(PhotoFiles(full: jpeg, thumbnail: jpeg), of: .id(place), contributor: someone, consent: true) }
        await service.fail("photo_erasure")
        #expect(try await photos.erasePhotos(by: someone, consent: true) == .queued)
        clock.now += 3_600_000
        #expect(try await send() == .offline)
        try await wait(photos, "one")
        await status.hear(.sent(place: place))
        try await photos.flush()
        #expect(await settled.all.isEmpty)
        #expect(await service.arrived.isEmpty)
        await service.fail(nil)
        #expect(try await send() == .sent(id: "pho_01JBXK3M8Q4R5S6T7V8W9X0YZA"))
        try await photos.flush()
        #expect(await service.arrived == ["photo_erasure", "photo", "photo"])
        #expect(await settled.all.count == 1)
    }

    @Test func onlyTheRequestToEraseGoesBeforeAPhoto() async throws {
        let photos = try photos(Heard(), Heard())
        await service.set(.offline)
        _ = try await photos.vote(.helpful, for: .photo("pho_01JBXK3M8Q4R5S6T7V8W9X0YZA"), of: place, contributor: "another_0123456789", consent: true)
        _ = try await photos.erasePhotos(by: someone, consent: true)
        await service.set(.takes)
        // One that always fails is not in the way.
        await service.fail("photo_vote helpful")
        _ = try await photos.send(PhotoFiles(full: jpeg, thumbnail: jpeg), of: .id(place), contributor: someone, consent: true)
        #expect(await service.arrived == ["photo_erasure", "photo"])
        #expect(await service.tries == 0)
        #expect(try await photos.pending() == 1)
    }

    @Test(arguments: [NewPlaceStatus.waiting, .sent(place: id)]) func aPhotoWhosePlaceWasLookedUpDuringTheRequestToEraseIsNotSent(_ status: NewPlaceStatus) async throws {
        let (asked, answer) = (Heard<Bool>(), Heard<Bool>())
        let photos = try PhotoClient(
            options(),
            newPlaces: .init(
                status: { _ in
                    await asked.hear(true)
                    while await answer.all.isEmpty { await Task.yield() }
                    return status
                }, load: { _ in PhotoFiles(full: jpeg, thumbnail: jpeg) }, onSettled: { _ in }))
        let sending = Task { try await photos.send(PhotoFiles(full: jpeg, thumbnail: jpeg), of: .newPlace(ref: "new"), key: "one", contributor: someone, consent: true) }
        while await asked.all.isEmpty { await Task.yield() }
        _ = try await photos.erasePhotos(by: someone, consent: true)
        await answer.hear(true)
        #expect(try await sending.value == .rejected(httpStatus: 0, error: "erased"))
        #expect(await service.arrived == ["photo_erasure"])
        #expect(try await photos.waitingPhotoKeys().isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingStopsAnUpload() async throws {
        struct Stuck: FeedbackTransport {
            let started: Heard<Bool>
            func send(_ request: FeedbackRequest) async throws -> FeedbackResponse {
                await started.hear(true)
                try await Task.sleep(nanoseconds: 600_000_000_000)
                return FeedbackResponse(status: 500, body: Data())
            }
        }
        let started = Heard<Bool>()
        var options = options()
        options.transport = Stuck(started: started)
        let photos = try PhotoClient(options)
        let sending = Task { try await photos.send(PhotoFiles(full: jpeg, thumbnail: jpeg), of: .id(place), contributor: someone, consent: true) }
        while await started.all.isEmpty { await Task.yield() }
        sending.cancel()
        #expect(try await sending.value == .offline)
    }

    @Test func tellsOfTheErasedPhotosWhenTheRequestCannotBeSaved() async throws {
        let settled = Heard<PhotoSettled>()
        let photos = try photos(Heard(), settled)
        try await wait(photos, "one")
        await storage.fail("ocdb.photos.queue")
        await #expect(throws: (any Error).self) { try await photos.erasePhotos(by: someone, consent: true) }
        #expect(await settled.all.map(\.outcome) == [.erased])
    }

    @Test func aRefusedRequestToEraseLeavesTheWaitingPhotos() async throws {
        let settled = Heard<PhotoSettled>()
        let photos = try photos(Heard(), settled)
        try await wait(photos, "one")
        await #expect(throws: FeedbackError.self) { try await photos.erasePhotos(by: someone, contributorProof: "damaged", consent: true) }
        #expect(try await photos.waitingPhotoKeys() == ["one"])
        #expect(await settled.all.isEmpty)
    }

    @Test func aVoteIsNotSentAfterTheRequestToEraseIt() async throws {
        let photos = try photos(Heard(), Heard())
        await service.set(.offline)
        _ = try await photos.vote(.helpful, for: .photo("pho_01JBXK3M8Q4R5S6T7V8W9X0YZA"), of: place, contributor: someone, consent: true)
        await service.set(.takes)
        clock.now += 5000
        _ = try await photos.erasePhotos(by: someone, consent: true)
        clock.now += 86_400_000
        try await photos.flush()
        #expect(await service.arrived == ["photo_erasure"])
    }

    @Test(arguments: [(403, "<html>blocked</html>"), (302, "")]) func aWaitingPhotoOutlivesAnAnswerThatIsNotTheServices(_ status: Int, _ body: String) async throws {
        let (place, settled) = (Heard<NewPlaceStatus>(), Heard<PhotoSettled>())
        let photos = try photos(place, settled)
        try await wait(photos, "one")
        await place.hear(.sent(place: Self.id))
        await service.set(.answers(status, body))
        try await photos.flush()
        #expect(try await photos.waitingPhotoKeys() == ["one"])
        await service.set(.answers(403, #"{"error":"blocked"}"#))
        try await photos.flush()
        #expect(await settled.all.map(\.outcome) == [.rejected(httpStatus: 403, error: "blocked")])
    }
    private static let id = place

    @Test func aSettledPhotoIsToldOnceWhenTheListCannotBeSaved() async throws {
        let (status, settled) = (Heard<NewPlaceStatus>(), Heard<PhotoSettled>())
        let photos = try photos(status, settled)
        try await wait(photos, "one")
        await status.hear(.sent(place: place))
        await storage.fail("ocdb.photos.waitingphotos")
        await #expect(throws: (any Error).self) { try await photos.flush() }
        await storage.fail(nil)
        try await photos.flush()
        #expect(await settled.all.count == 1)
        #expect(await service.arrived == ["photo"])
        #expect(try await photos.waitingPhotoKeys().isEmpty)
    }

    @Test func aWaitingPhotoNeedsAContributorTheServiceTakes() async throws {
        let photos = try photos(Heard(), Heard())
        await #expect(throws: FeedbackError.invalid(["contributor must be 16 to 128 characters of letters, digits, _ and -"])) {
            try await photos.send(PhotoFiles(full: jpeg, thumbnail: jpeg), of: .newPlace(ref: "new"), key: "one", contributor: "me@example.com", consent: true)
        }
        #expect(await storage.values["ocdb.photos.waitingphotos"] == nil)
    }

    @Test func metadataInAnOddSegmentIsRemoved() {
        let picture: [UInt8] = [0xff, 0xda, 0, 2, 1, 2, 3, 0xff, 0xd9]
        let hidden = Array("Exif\0\0GPSxxx".utf8)
        for marker in [0xf0, 0x02, 0xbf] as [UInt8] {
            #expect(JPEG.withoutMetadata(Data([0xff, 0xd8, 0xff, marker, 0, 14] + hidden + picture)) == Data([0xff, 0xd8] + picture), "\(marker)")
        }
        #expect(JPEG.withoutMetadata(Data([0xff, 0xd8, 0xff, 0xee, 0, 17] + Array("Adobe GPS -33.8".utf8) + picture)) == Data([0xff, 0xd8] + picture))
        let transform: [UInt8] = [0xff, 0xd8, 0xff, 0xee, 0, 14] + Array("Adobe".utf8) + [0, 100, 0, 0, 0, 0, 1] + picture
        #expect(JPEG.withoutMetadata(Data(transform)) == Data(transform))
        // Those no decoder reads, and those of the wrong length.
        for marker in [0xc8, 0xde, 0xdf, 0xdc, 0xdd] as [UInt8] {
            #expect(JPEG.withoutMetadata(Data([0xff, 0xd8, 0xff, marker, 0, 14] + hidden + picture)) == Data([0xff, 0xd8] + picture), "\(marker)")
        }
        let restarts = Data([0xff, 0xd8, 0xff, 0xdd, 0, 4, 0, 8] + picture)
        #expect(JPEG.withoutMetadata(restarts) == restarts)
        // A second picture inside the first is not one that can be cleaned.
        #expect(JPEG.metadata(Data([0xff, 0xd8, 0xff, 0xd8] + picture)) == [.unreadable])
    }
}
