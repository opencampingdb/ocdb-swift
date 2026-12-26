import Foundation
import OpenCampingDBPlaces

/// A photo's two files, both upright JPEGs.
public struct PhotoFiles: Hashable, Sendable {
    /// About 1600 px on the long side, up to 1.5 MB.
    public var full: Data
    /// About 400 px on the long side, up to 200 KB.
    public var thumbnail: Data

    public init(full: Data, thumbnail: Data) {
        self.full = full
        self.thumbnail = thumbnail
    }
}

/// A photo's details.
public struct PhotoDetails: Hashable, Sendable {
    /// The point to keep in view when the photo is shown cropped, each value 0 to 1 from the top left.
    public struct Focus: Hashable, Sendable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }

        /// Rounded to 3 decimal places, as it is sent.
        var json: JSON { .object(["x": .number(Validation.thousandths(x)), "y": .number(Validation.thousandths(y))]) }
        var isValid: Bool { (0...1).contains(x) && (0...1).contains(y) }
    }

    public var focus: Focus?
    /// Up to 200 characters. It is tidied onto one line.
    public var caption: String?
    /// The month it was taken, `YYYY-MM`. See `month(ofExif:)`.
    public var taken: String?

    public init(focus: Focus? = nil, caption: String? = nil, taken: String? = nil) {
        self.focus = focus
        self.caption = caption
        self.taken = taken
    }

    private static let exifMonth = Pattern("^\\s*(\\d{4})[:-](\\d{2})")

    /// The month in the Exif `DateTimeOriginal` of the original file, such as `2026:11:03 14:22:01`, or an ISO date.
    /// Nil when it cannot be read, is before 1990 or is in the future.
    public static func month(ofExif text: String, now: Date = Date()) -> String? {
        guard let found = exifMonth.first(in: text) else { return nil }
        let month = "\(found.groups[1]!)-\(found.groups[2]!)"
        return Validation.takenProblem(month, now) == nil ? month : nil
    }

    /// What is wrong with the details, or empty when they can be sent.
    public var problems: [String] {
        var found: [String] = []
        problems(of: json(&found), Date(), &found)
        return found
    }

    func problems(of checked: JSONObject, _ now: Date, _ problems: inout [String]) {
        if let caption = checked["caption"]?.string, let problem = Validation.captionProblem(caption) { problems.append("caption \(problem)") }
        if let taken = checked["taken"]?.string, let problem = Validation.takenProblem(taken, now) { problems.append("taken \(problem)") }
    }

    /// As it is sent, or what is wrong with it.
    func json(_ problems: inout [String]) -> JSONObject {
        if let focus, !focus.isValid { problems.append("focus must have x and y, each a number from 0 to 1") }
        let caption = caption.map(FeedbackText.tidyCaption) ?? ""
        return JSONObject([("focus", focus.flatMap { $0.isValid ? $0.json : nil }), ("caption", caption.isEmpty ? nil : .string(caption)), ("taken", taken.map(JSON.string))])
    }
}

/// What a photo upload came to.
public enum PhotoResult: Hashable, Sendable {
    /// The photo service has it, under this `pho_` id. It is private until it is accepted.
    case sent(id: String)
    /// Its new place has no id yet, so it goes on a later `flush`. Keep the files until `onSettled`.
    case waiting
    /// With the status 0 and the error `erased`, `erasePhotos` was called for its contributor before it went.
    case rejected(httpStatus: Int, error: String?)
    /// The service takes photos only from a newer version of the app.
    case updateRequired(minimum: String?)
    /// It was not sent. Keep the files and try again later, as photos are never queued.
    /// Also when an earlier request to erase the contributor's photos cannot be sent, as the photo would be erased with
    /// them, and when the task that sends it is cancelled.
    case offline
}

/// What became of a photo that waited for its new place. The app can delete its files.
public struct PhotoSettled: Hashable, Sendable {
    public enum Outcome: Hashable, Sendable {
        case sent(id: String, place: String)
        /// The new place was dropped or refused.
        case newPlaceDropped
        /// `load` gave nil.
        case filesMissing
        /// The files cannot be sent, such as one that is not a JPEG.
        case invalidFiles
        case rejected(httpStatus: Int, error: String?)
        /// It waited longer than `maxQueueAge`.
        case expired
        /// `erasePhotos` was called for its contributor before it went.
        case erased
    }

    /// The app's own key for the files.
    public let key: String
    /// The ref of the new place it waited for.
    public let newPlace: String
    public let outcome: Outcome
}

/// A pass for the photo server's `x-photo-pass` header, or why there is none.
public enum PhotoPassResult: Hashable, Sendable {
    case pass(String, expires: Date)
    case rejected(httpStatus: Int, error: String?)
    case offline
}

/// What a vote or a hero photo names.
public enum PhotoTarget: Hashable, Sendable {
    /// A published traveller photo, by its `pho_` id.
    case photo(String)
    /// A Wikimedia Commons file matched to the place, its name without `File:`.
    case commons(String)

    var field: (String, JSON?) {
        switch self {
        case .photo(let id): ("photo", .string(id))
        case .commons(let file): ("commons", .string(file))
        }
    }
}

/// A traveller's vote on a photo.
public enum PhotoVote: String, Hashable, Sendable, CaseIterable {
    case helpful
    case notHelpful = "not_helpful"
    /// Takes back an earlier vote.
    case none
}

/// A photo kept until its new place has an id.
struct WaitingPhoto: Sendable, Equatable {
    let key: String
    let newPlace: String
    let contributor: String
    let queuedAt: Double
    let details: JSONObject

    var json: JSON {
        .object(JSONObject(
            [("key", .string(key)), ("newPlace", .string(newPlace)), ("contributor", .string(contributor)), ("queuedAt", .number(queuedAt))] + details.keys.map { ($0, details[$0]) }))
    }
}

extension WaitingPhoto {
    /// As they are stored.
    static func == (one: Self, other: Self) -> Bool { one.json.text == other.json.text }

    init?(_ json: JSON) {
        guard let key = json["key"]?.string, let newPlace = json["newPlace"]?.string, let contributor = json["contributor"]?.string, let queuedAt = json["queuedAt"]?.number else { return nil }
        self.init(key: key, newPlace: newPlace, contributor: contributor, queuedAt: queuedAt, details: JSONObject(["focus", "caption", "taken"].map { ($0, json[$0]) }))
    }
}

/// Sends photos of places to an app's own photo service. Open Camping DB
/// itself holds none: the app's developer runs the service, with Open Camping
/// DB's photo kit (see `docs/photos.md` in opencampingdb/feedback-engine).
///
/// Keep one client for the app. Every call that sends takes `consent`: pass true only once the traveller has agreed to the app's photo terms.
public final class PhotoClient: Sendable {
    /// What photos of a place still waiting for its id need.
    public struct NewPlacePhotos: Sendable {
        /// Where a new place stands: `FeedbackClient.newPlace(ref:)`.
        public var status: @Sendable (String) async throws -> NewPlaceStatus
        /// The files the app kept under a key, or nil when it no longer has them. When it throws, the photo stays for a later `flush`.
        public var load: @Sendable (String) async throws -> PhotoFiles?
        /// Called once for each photo that waited, when it was sent or dropped.
        public var onSettled: @Sendable (PhotoSettled) async -> Void

        public init(
            status: @escaping @Sendable (String) async throws -> NewPlaceStatus, load: @escaping @Sendable (String) async throws -> PhotoFiles?, onSettled: @escaping @Sendable (PhotoSettled) async -> Void
        ) {
            self.status = status
            self.load = load
            self.onSettled = onSettled
        }
    }

    let intake: Intake
    private let newPlaces: NewPlacePhotos?
    private let passes: Passes
    private let waiting = WaitingUploads()

    /// - Parameters:
    ///   - options: The photo service's own endpoint and app key.
    ///   - newPlaces: Needed to send photos of a place the traveller has just added.
    /// - Throws: `FeedbackError.options` when an option cannot be used.
    public init(_ options: FeedbackOptions, newPlaces: NewPlacePhotos? = nil) throws {
        intake = try Intake(options, prefix: "ocdb.photos")
        self.newPlaces = newPlaces
        passes = Passes(intake)
    }

    // MARK: Uploads

    /// Uploads a photo at once. Its metadata, such as where it was taken, is removed first (`JPEG.withoutMetadata`).
    ///
    /// - Parameter key: The app's own key for the files, up to 200 characters. Needed for a place with no id yet, whose photo goes on a later `flush`.
    public func send(_ files: PhotoFiles, _ details: PhotoDetails = PhotoDetails(), of place: PlaceTarget, key: String? = nil, contributor: String, consent: Bool) async throws -> PhotoResult {
        guard consent else { throw FeedbackError.consentRequired }
        var problems: [String] = []
        let checked = details.json(&problems)
        let erasures = await intake.photoErasures(by: contributor)
        let ref: String
        switch place {
        case .id(let id): return try await upload(files, checked, problems, id, contributor, erasures)
        case .newPlace(let given): ref = given
        }
        var first: [String] = []
        if !(1...Intake.maxRefLength).contains(ref.length) { first.append("place.newPlace must be the ref of a new_place report, 1 to \(Intake.maxRefLength) characters") }
        if !(1...200).contains(key?.length ?? 0) { first.append("key must be the app's own key for the files, 1 to 200 characters, for a new place") }
        problems = first + problems
        if contributor.isEmpty {
            problems.append("contributor is required for photos")
        } else if !Validation.isContributor(contributor) {
            problems.append("contributor must be 16 to 128 characters of letters, digits, _ and -")
        }
        details.problems(of: checked, intake.date, &problems)
        guard problems.isEmpty, let key else { throw FeedbackError.invalid(problems) }
        guard let newPlaces else { throw FeedbackError.options("photos of a new place need the photo client's newPlaces") }
        switch try await newPlaces.status(ref) {
        case .sent(let id): return try await upload(files, checked, [], id, contributor, erasures)
        case .dropped: throw FeedbackError.invalid(["the new place \(ref) was dropped, so its photo can't be sent"])
        case .unknown: throw FeedbackError.invalid(["no new_place report with the ref \(ref) is queued or was sent"])
        case .waiting: break
        }
        // Said now, while the app still has the picture, not once the place has its id.
        let found = Self.clean(files).problems
        guard found.isEmpty else { throw FeedbackError.invalid(found) }
        let photo = WaitingPhoto(key: key, newPlace: ref, contributor: contributor, queuedAt: intake.now, details: checked)
        return try await intake.serial { intake in
            if intake.photoErasures(by: contributor) != erasures { return Self.erased }
            let photos = try await intake.waitingPhotos()
            if !photos.contains(where: { $0.key == key }) { try await intake.writeWaitingPhotos(photos + [photo]) }
            return .waiting
        }
    }

    /// The answer for a photo whose contributor asked for their photos to be erased before it went.
    private static let erased = PhotoResult.rejected(httpStatus: 0, error: "erased")
    /// For a photo that goes no further, such as when the signal is gone: an upload holds back a request to erase.
    private static let longestUpload: TimeInterval = 30 * 60

    /// - Parameter erasures: How many times the contributor had asked for their photos to be erased when the photo was sent.
    private func upload(_ files: PhotoFiles, _ details: JSONObject, _ problems: [String], _ place: String, _ contributor: String, _ erasures: Int) async throws -> PhotoResult {
        // First, as an app sends one answered `offline` again, and that one would follow the request.
        if await intake.photoErasures(by: contributor) != erasures { return Self.erased }
        if try await intake.isPhotoErasureQueued(by: contributor) {
            _ = try? await intake.flush(ignoresBackoff: true, onlyErasureOf: contributor)
            if try await intake.isPhotoErasureQueued(by: contributor) { return .offline }
        }
        let result = try await intake.uploading(for: contributor) {
            // Asked once the upload counts as under way, so a later request to erase it follows it.
            if await self.intake.photoErasures(by: contributor) != erasures { return Self.erased }
            return try await self.answer(files, details, problems, place, contributor)
        }
        await intake.tellRefusals()
        return result
    }

    /// The files without their metadata, and why they cannot be sent.
    private static func clean(_ files: PhotoFiles) -> (full: Data, thumbnail: Data, problems: [String]) {
        let full = JPEG.withoutMetadata(files.full)
        let thumbnail = JPEG.withoutMetadata(files.thumbnail)
        var problems: [String] = []
        for (name, file) in [("full", full), ("thumb", thumbnail)] {
            if !JPEG.isJPEG(file) {
                problems.append("\(name) is not a JPEG")
            } else if !JPEG.metadata(file).isEmpty {
                // What is left of a damaged file can still say where it was taken.
                problems.append("\(name) is damaged: decode it and encode it again")
            }
        }
        if full.count > Validation.maxPhotoBytes { problems.append("full is over \(Validation.maxPhotoBytes) bytes") }
        if thumbnail.count > Validation.maxThumbnailBytes { problems.append("thumb is over \(Validation.maxThumbnailBytes) bytes") }
        return (full, thumbnail, problems)
    }

    private func answer(_ files: PhotoFiles, _ details: JSONObject, _ problems: [String], _ place: String, _ contributor: String) async throws -> PhotoResult {
        let (full, thumbnail, found) = Self.clean(files)
        if !(found + problems).isEmpty { throw FeedbackError.invalid(found + problems) }

        let (fullHash, thumbnailHash) = (Hash.sha256(full), Hash.sha256(thumbnail))
        let device = try await intake.deviceID()
        var photo: JSONObject = [
            "full_sha256": .string(fullHash), "full_bytes": .number(Double(full.count)), "thumb_sha256": .string(thumbnailHash), "thumb_bytes": .number(Double(thumbnail.count)),
        ]
        for key in details.keys { photo[key] = details[key] }
        let meta: JSONObject = [
            "type": .string("photo"), "place": .string(place), "contributor": .string(contributor), "device": .string(device), "app_version": .string(intake.options.appVersion), "consent": .bool(true),
            "photo": .object(photo),
        ]
        let text: String
        switch Validation.submission(.object(meta), now: intake.date) {
        case .valid(let checked): text = JSON.object(checked).text
        case .refused(let problems): throw FeedbackError.invalid(problems)
        }
        guard var headers = await intake.attestation(for: text) else { return .offline }
        headers = await intake.jsonHeaders(headers)
        headers["content-type"] = "application/octet-stream"
        headers["x-photo-meta"] = Data(text.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        // The same for the same photo of the same place, so one sent again after a lost answer is not stored again.
        headers["idempotency-key"] = Hash.sha256(Data("photo:\(place):\(contributor):\(device):\(fullHash):\(thumbnailHash)".utf8))
        let request = FeedbackRequest(url: await intake.address("/v1/photos"), method: "POST", headers: headers, body: full + thumbnail)
        guard let reply = await intake.reply(to: request, within: Self.longestUpload) else { return .offline }
        if (200..<300).contains(reply.status) { return .sent(id: reply.answer?["id"]?.string ?? "") }
        let error = reply.answer?["error"]?.string
        if reply.status == 403, error == "app_update_required" { return .updateRequired(minimum: reply.answer?["minimum"]?.string) }
        await intake.noteRefusal(reply)
        return .rejected(httpStatus: reply.status, error: error)
    }

    /// Uploads the waiting photos whose new place now has an id. One that cannot go now stays, without holding up the rest.
    private func uploadWaiting() async throws {
        let photos = try await intake.serial { try await $0.waitingPhotos() }
        // The photos, not their keys, as the app can use an erased one's key again meanwhile.
        var settled: [WaitingPhoto] = []
        // What is settled is taken off even when a later photo throws, so the app is told of each once.
        var failure: (any Error)?
        do {
            for photo in photos {
                // Told before, when the list could not be saved.
                if await waiting.isTold(photo.key) {
                    settled.append(photo)
                    continue
                }
                guard let outcome = try await outcome(of: photo) else { continue }
                // One erased meanwhile has been told as such, and its key can name another photo by now.
                let isListed = try await intake.serial { [waiting] intake in
                    guard try await intake.waitingPhotos().contains(photo) else { return false }
                    await waiting.settle(PhotoSettled(key: photo.key, newPlace: photo.newPlace, outcome: outcome))
                    return true
                }
                if isListed { settled.append(photo) }
            }
        } catch {
            failure = error
        }
        if !settled.isEmpty {
            try await intake.serial { [settled] intake in try await intake.writeWaitingPhotos(try await intake.waitingPhotos().filter { !settled.contains($0) }) }
            await waiting.forget(Set(settled.map(\.key)))
        }
        if let failure { throw failure }
    }

    /// What became of a waiting photo, or nil when it stays.
    private func outcome(of photo: WaitingPhoto) async throws -> PhotoSettled.Outcome? {
        if intake.now - photo.queuedAt > intake.options.maxQueueAge * 1000 { return .expired }
        guard let newPlaces else { return nil }
        let place: String
        let status: NewPlaceStatus
        // One the app cannot look up now stays for the next flush, as does one whose files it cannot read.
        do { status = try await newPlaces.status(photo.newPlace) } catch { return nil }
        switch status {
        case .waiting: return nil
        case .dropped, .unknown: return .newPlaceDropped
        case .sent(let id): place = id
        }
        if try await intake.isPhotoErasureQueued(by: photo.contributor) { return nil }
        let files: PhotoFiles
        do {
            guard let loaded = try await newPlaces.load(photo.key) else { return .filesMissing }
            files = loaded
        } catch {
            return nil
        }
        let sent: PhotoResult?
        do {
            sent = try await intake.uploading(for: photo.contributor) {
                // Asked once the upload counts as under way, so a request to erase it either takes it off first or follows it.
                guard try await self.intake.serial({ try await $0.waitingPhotos().contains(photo) }) else { return nil }
                return try await self.answer(files, photo.details, [], place, photo.contributor)
            }
        } catch FeedbackError.invalid {
            return .invalidFiles
        }
        guard let result = sent else { return nil }
        switch result {
        case .sent(let id): return .sent(id: id, place: place)
        case .rejected(let status, let error):
            let isPassing = status == 429 || status == 408 || status >= 500 || error?.hasPrefix("attestation") == true
                // A page that is not the service's own, such as a firewall's or a redirect, says nothing about the photo.
                || error == nil
            return isPassing ? nil : .rejected(httpStatus: status, error: error)
        case .offline, .updateRequired, .waiting: return nil
        }
    }

    // MARK: Passes

    /// A pass to send in `x-photo-pass` with every photo request. It is kept until five minutes before it ends, so ask before each request.
    ///
    /// - Parameter renewing: Drops the kept pass, after the photo server answers `401 invalid_pass`.
    public func photoPass(renewing: Bool = false) async throws -> PhotoPassResult { try await passes.pass(renewing: renewing) }

    // MARK: Votes, reports and removals

    /// Reports a published photo. Queued and tried again, like feedback.
    @discardableResult
    public func reportPhoto(_ photo: String, _ reason: PhotoReportReason, of place: String, contributor: String? = nil, consent: Bool, ref: String? = nil) async throws -> SubmitResult {
        try await submit("photo_report", place, .object(["photo": .string(photo), "reason": .string(reason.rawValue)]), contributor, nil, consent, ref)
    }

    /// Votes on a photo. The traveller's latest vote counts. Keep their votes on the phone to show them.
    @discardableResult
    public func vote(_ vote: PhotoVote, for target: PhotoTarget, of place: String, contributor: String, consent: Bool, ref: String? = nil) async throws -> SubmitResult {
        try await submit("photo_vote", place, .object(JSONObject([target.field, ("vote", .string(vote.rawValue))])), contributor, nil, consent, ref)
    }

    /// Asks for one of the contributor's own photos to be removed.
    ///
    /// - Parameter contributorProof: Needed when the app key has a proof key. It lives at most an hour, so make it right before the call.
    @discardableResult
    public func removePhoto(_ photo: String, of place: String, contributor: String, contributorProof: String? = nil, consent: Bool, ref: String? = nil) async throws -> SubmitResult {
        try await submit("photo_removal", place, .object(["photo": .string(photo)]), contributor, contributorProof, consent, ref)
    }

    /// Asks for every photo from the contributor to be removed. Call it before deleting their account.
    /// Their photos still waiting for a new place are never sent: `onSettled` hears of each as `erased`.
    /// While one of their photos is uploading, the request is saved and goes once that is over: the answer is then `queued`.
    @discardableResult
    public func erasePhotos(by contributor: String, contributorProof: String? = nil, consent: Bool, ref: String? = nil) async throws -> SubmitResult {
        let result: Result<SubmitResult, any Error>
        do {
            result = .success(try await submit("photo_erasure", nil, nil, contributor, contributorProof, consent, ref) { [waiting] in try await Self.eraseWaiting(contributor, $0, waiting) })
        } catch {
            result = .failure(error)
        }
        // Also when the request could not be saved, as the photos are off the list by then.
        await tellSettled()
        return try result.get()
    }

    /// Takes the contributor's waiting photos off the list, so none is sent after the request to erase them.
    private static func eraseWaiting(_ contributor: String, _ intake: isolated Intake, _ waiting: WaitingUploads) async throws {
        intake.notePhotoErasure(by: contributor)
        let photos = try await intake.waitingPhotos()
        let dropped = photos.filter { $0.contributor == contributor }
        if dropped.isEmpty { return }
        try await intake.writeWaitingPhotos(photos.filter { $0.contributor != contributor })
        for photo in dropped { await waiting.settle(PhotoSettled(key: photo.key, newPlace: photo.newPlace, outcome: .erased)) }
        await waiting.forget(Set(dropped.map(\.key)))
    }

    /// Sets the place's hero photo for its verified owner, with the token from their approved claim, or clears it with nil. Sent at once.
    @discardableResult
    public func setHeroPhoto(_ target: PhotoTarget?, of place: String, token: String, consent: Bool) async throws -> String {
        guard consent else { throw FeedbackError.consentRequired }
        let hero = JSONObject([target?.field ?? ("none", .bool(true))])
        return try await intake.sendNow(["place": .string(place), "token": .string(token), "photo_hero": .object(hero), "consent": .bool(true)], "photo_hero")["id"]?.string ?? ""
    }

    private func submit(
        _ type: String, _ place: String?, _ body: JSON?, _ contributor: String?, _ proof: String?, _ consent: Bool, _ ref: String?,
        alongside: (@Sendable (isolated Intake) async throws -> Void)? = nil
    ) async throws -> SubmitResult {
        let input = JSONObject([("place", place.map(JSON.string) ?? .null), (type, body), ("contributor", contributor.map(JSON.string)), ("contributor_proof", proof.map(JSON.string))])
        return try await intake.submit([Intake.Call(input: input, ref: ref, consent: consent)], type, waits: true, alongside: alongside)[0]
    }

    // MARK: The queue

    /// Sends the queued items that are due, then the photos whose new place now has an id.
    @discardableResult
    public func flush(ignoringBackoff: Bool = false) async throws -> FlushResult {
        let result = try await intake.flush(ignoresBackoff: ignoringBackoff)
        let uploads = await waiting.run { try await self.uploadWaiting() }
        // Told once the uploads are over, so the app may flush again.
        await intake.tellRefusals()
        await tellSettled()
        try uploads.get()
        return result
    }

    private func tellSettled() async {
        while let settled = await waiting.nextSettled() { await newPlaces?.onSettled(settled) }
    }

    /// The number of items waiting to be sent, without waiting photos.
    public func pending() async throws -> Int { try await intake.pending() }

    /// How the queue stands. Photos waiting for a new place are in `waitingPhotoKeys` instead.
    public func queueSummary() async throws -> QueueSummary { try await intake.summary() }

    /// The `ref` of each item that is queued, or settled with `onAnswered` not finished yet.
    public func queuedRefs() async throws -> [String] { try await intake.queuedRefs() }

    /// The `key` of each photo still waiting for its new place. Keep those files.
    public func waitingPhotoKeys() async throws -> [String] { try await intake.serial { try await $0.waitingPhotos().map(\.key) } }

    /// Where each photo is, by the `pho_` ids they were sent under. A photo can leave `inData`: hidden after reports it is `held`, removed it is `refused`.
    public func progress(_ ids: [String]) async throws -> [ContributionProgress] { try await intake.progress("/v1/photos/progress", ids, Validation.photoID) }
}

/// Runs one upload of the waiting photos at a time. A flush during one waits for it, so each photo is settled once.
private actor WaitingUploads {
    private var running: Task<Void, any Error>?

    /// What the app has still to be told.
    private var settled: [PhotoSettled] = []

    /// The keys told, or about to be, whose photos are still in the stored list.
    private var told: Set<String> = []

    func settle(_ photo: PhotoSettled) {
        if told.insert(photo.key).inserted { settled.append(photo) }
    }
    func isTold(_ key: String) -> Bool { told.contains(key) }
    func forget(_ keys: Set<String>) { told.subtract(keys) }

    func nextSettled() -> PhotoSettled? { settled.isEmpty ? nil : settled.removeFirst() }

    func run(_ work: @escaping @Sendable () async throws -> Void) async -> Result<Void, any Error> {
        if let running { return await running.result }
        let task = Task {
            defer { running = nil }
            try await work()
        }
        running = task
        return await task.result
    }
}

/// The current photo pass, and the request for a new one.
private actor Passes {
    private let intake: Intake
    private var current: (pass: String, expires: Date)?
    private var request: Task<PhotoPassResult, any Error>?

    init(_ intake: Intake) { self.intake = intake }

    func pass(renewing: Bool) async throws -> PhotoPassResult {
        if renewing { current = nil }
        if let current, current.expires.timeIntervalSince(intake.date) > 300 { return .pass(current.pass, expires: current.expires) }
        let task =
            request
            ?? Task {
                defer { request = nil }
                return try await fetch()
            }
        request = task
        let result = try await task.value
        await intake.tellRefusals()
        return result
    }

    private func fetch() async throws -> PhotoPassResult {
        let body = JSON.object([
            "type": .string("photo_pass"), "device": .string(try await intake.deviceID()), "app_version": .string(intake.options.appVersion), "time": .string(Timestamp.text(intake.date)),
        ]).text
        guard let attestation = await intake.attestation(for: body) else { return .offline }
        let request = FeedbackRequest(url: await intake.address("/v1/photos/pass"), method: "POST", headers: await intake.jsonHeaders(attestation), body: Data(body.utf8))
        guard let reply = await intake.reply(to: request) else { return .offline }
        if reply.status == 200, let pass = reply.answer?["pass"]?.string, let expires = reply.answer?["expires"]?.string.flatMap(Timestamp.date) {
            current = (pass, expires)
            return .pass(pass, expires: expires)
        }
        await intake.noteRefusal(reply)
        return .rejected(httpStatus: reply.status, error: reply.answer?["error"]?.string)
    }
}
