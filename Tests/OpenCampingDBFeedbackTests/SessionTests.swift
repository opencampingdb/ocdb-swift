import Foundation
import Testing

@testable import OpenCampingDBFeedback

/// Plays the sessions in the vectors: the same calls, clock and answers must
/// give the same requests, results, news to the app and stored queue as the JavaScript package.
@Suite struct Sessions {
    @Test func answerAsTheJavaScriptPackage() async throws {
        let sessions = vectors["sessions"]!.array!
        #expect(!sessions.isEmpty)
        var wrong: [String] = []
        for (number, script) in sessions.enumerated() {
            if let difference = try await Player(script).play() { wrong.append("session \(number), \(difference)") }
        }
        #expect(wrong.isEmpty, "\(wrong.count) of \(sessions.count) differ:\n\(wrong.prefix(4).joined(separator: "\n"))")
    }
}

/// What a session changes as it goes.
private final class World: @unchecked Sendable {
    private let lock = NSLock()
    var stored: [String: String] = [:]
    var failures = 0
    var uuids = 0
    var answers: [JSON] = []
    var requests: [JSON] = []
    var told: [JSON] = []
    var clock = vectors["now"]!.number!
    var status: JSON?

    func with<T>(_ work: (World) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work(self)
    }
}

private struct Full: Error {}
private struct Offline: Error {}

private struct Store: FeedbackStorage {
    let world: World

    func value(for key: String) -> String? { world.with { $0.stored[key] } }
    func set(_ value: String, for key: String) throws {
        try world.with {
            if $0.failures > 0 {
                $0.failures -= 1
                throw Full()
            }
            $0.stored[key] = value
        }
    }
    func remove(_ key: String) { world.with { _ = $0.stored.removeValue(forKey: key) } }
}

private struct Script: FeedbackTransport {
    let world: World

    func send(_ request: FeedbackRequest) throws -> FeedbackResponse {
        let isUpload = request.headers["content-type"] == "application/octet-stream"
        let body = request.body.map { isUpload ? .object(["sha256": .string(Hash.sha256($0))]) : JSON($0) ?? .null } ?? .null
        let headers = JSON.object(JSONObject(request.headers.map { ($0, .string($1)) }))
        let answer = world.with { world in
            world.requests.append(.object(["url": .string(request.url.absoluteString), "method": .string(request.method), "headers": headers, "body": body]))
            return world.answers.isEmpty ? .null : world.answers.removeFirst()
        }
        guard let status = answer["status"]?.number else { throw Offline() }
        let text = answer["body"]?.string ?? answer["body"]?.text ?? ""
        return FeedbackResponse(status: Int(status), retryAfter: answer["retryAfter"]?.string, body: Data(text.utf8))
    }
}

private struct Player {
    let script: JSON
    let world = World()
    var isPhotos: Bool { script["photos"]!.bool! }

    init(_ script: JSON) { self.script = script }

    private var options: FeedbackOptions {
        let world = world
        var options = FeedbackOptions(endpoint: "https://intake.example.org/base/", appKey: "example-key", appVersion: "1.2.3", storage: Store(world: world), transport: Script(world: world))
        options.maxQueueLength = Int(script["maxQueueLength"]!.number!)
        options.maxBatchSize = Int(script["maxBatchSize"]!.number!)
        options.now = { world.with { $0.clock } }
        options.makeUUID = {
            world.with {
                $0.uuids += 1
                let digits = String($0.uuids)
                return "00000000-0000-4000-8000-\(String(repeating: "0", count: 12 - digits.count))\(digits)"
            }
        }
        options.random = { 0.25 }
        if script["attests"] == .bool(true) { options.attest = { ["x-attest-assertion": $0.sha256] } }
        if script["humanCheck"] == .bool(true) { options.humanCheck = { "human \($0.sha256)" } }
        options.onAnswered = { answer in world.with { $0.told.append(json(answer)) } }
        options.onAttestationRejected = { refusal in
            world.with {
                $0.told.append(
                    .object(JSONObject([
                        ("error", .string(refusal.problem.rawValue)), ("reason", (refusal.reason?.rawValue).map(JSON.string)), ("details", refusal.details.isEmpty ? nil : .array(refusal.details.map(JSON.string))),
                    ])))
            }
        }
        options.onQueueUnreadable = { kept in world.with { $0.told.append(.object(["keptAt": .string(kept)])) } }
        return options
    }

    private enum Client {
        case feedback(FeedbackClient)
        case photos(PhotoClient)
    }

    private func client() throws -> Client {
        guard isPhotos else { return .feedback(try FeedbackClient(options)) }
        let world = world
        let files = PhotoFiles(full: Data(base64Encoded: vectors["files"]!["full"]!.string!)!, thumbnail: Data(base64Encoded: vectors["files"]!["thumb"]!.string!)!)
        let newPlaces = PhotoClient.NewPlacePhotos(
            status: { ref in
                switch ref {
                case "gone": .dropped
                case "lost": .unknown
                default: world.with { $0.status?["place"]?.string.map(NewPlaceStatus.sent) ?? .waiting }
                }
            },
            load: { key in
                switch key {
                case "missing": return nil
                case "broken": throw Offline()
                case "bad": return PhotoFiles(full: files.thumbnail, thumbnail: Data("no".utf8))
                default: return files
                }
            },
            onSettled: { settled in
                let outcome: JSONObject =
                    switch settled.outcome {
                    case .sent(let id, let place): ["status": .string("sent"), "id": .string(id), "place": .string(place)]
                    case .newPlaceDropped: ["status": .string("dropped"), "reason": .string("new_place_dropped")]
                    case .filesMissing: ["status": .string("dropped"), "reason": .string("photo_missing")]
                    case .expired: ["status": .string("dropped"), "reason": .string("expired")]
                    case .erased: ["status": .string("dropped"), "reason": .string("erased")]
                    case .invalidFiles: ["status": .string("dropped"), "reason": .string("rejected"), "httpStatus": .number(0), "error": .string("invalid_files")]
                    case .rejected(let status, let error):
                        JSONObject([("status", .string("dropped")), ("reason", .string("rejected")), ("httpStatus", .number(Double(status))), ("error", error.map(JSON.string))])
                    }
                world.with { $0.told.append(.object(["key": .string(settled.key), "newPlace": .string(settled.newPlace), "outcome": .object(outcome)])) }
            })
        return .photos(try PhotoClient(options, newPlaces: newPlaces))
    }

    /// Plays every step. Gives the first difference, or nil.
    func play() async throws -> String? {
        var client = try client()
        for (number, step) in script["steps"]!.array!.enumerated() {
            let queue = isPhotos ? "ocdb.photos.queue" : "ocdb.feedback.queue"
            world.with {
                $0.clock += step["advance"]!.number!
                if let text = step["store"]?.string { $0.stored[queue] = text }
                $0.failures = step["failures"] == nil ? 0 : 1
                $0.answers = step["answers"]!.array!
                ($0.requests, $0.told) = ([], [])
                $0.status = step["status"]
            }
            if step["restart"] != nil { client = try self.client() }
            let call = step["call"]!.string!
            var given = JSONObject()
            do {
                given["result"] = try await result(client, call, step["args"]!.array!)
            } catch let error as FeedbackError {
                given["thrown"] = json(error, call)
            } catch {
                given["thrown"] = .object(["name": .string("Error")])
            }
            // The app is told of an unreadable queue in its own time.
            let expected = step["told"]!.array!
            for _ in 0..<200 where world.with({ $0.told.count }) < expected.count { try await Task.sleep(nanoseconds: 1_000_000) }
            func sorted(_ told: [JSON]) -> JSON { .array(told.filter { $0["keptAt"] == nil } + told.filter { $0["keptAt"] != nil }) }
            world.with {
                given["requests"] = .array($0.requests)
                given["told"] = sorted($0.told)
                given["stored"] = .object(JSONObject($0.stored.map { ($0, JSON($1) ?? .string($1)) }))
            }
            for part in ["requests", "result", "thrown", "told", "stored"] {
                let wanted = part == "told" ? sorted(expected) : step[part]
                if given[part] != wanted { return "step \(number), \(call) \(step["args"]!.text), \(part):\n  gives \(given[part]?.text ?? "none")\n  not   \(wanted?.text ?? "none")" }
            }
        }
        return nil
    }

    private func result(_ client: Client, _ call: String, _ args: [JSON]) async throws -> JSON {
        let input = args.first?.object ?? JSONObject()
        let intake =
            switch client {
            case .feedback(let client): client.intake
            case .photos(let client): client.intake
            }
        func submit(_ type: String, _ fields: [(String, JSON?)]) async throws -> JSON {
            let body = JSONObject([("place", input["place"] ?? .null)] + fields + [("contributor", input["contributor"]), ("contributor_proof", input["contributorProof"])])
            return json(try await intake.submit([Intake.Call(input: body, ref: input["ref"]?.string, consent: input["consent"] == .bool(true))], type, waits: true)[0])
        }
        func only(_ keys: String...) -> JSON { .object(JSONObject(keys.map { ($0, input[$0]) })) }
        func id(_ answer: JSON) -> JSON { .object(["id": answer["id"] ?? .string("")]) }
        switch call {
        case "report": return try await submit("report", [("location", input["location"]), ("report", input["report"])])
        case "review": return try await submit("review", [("review", input["review"])])
        case "check": return try await submit("check", [("check", input["check"])])
        case "reportReview": return try await submit("review_report", [("review_report", only("review", "reason"))])
        case "withdraw": return try await submit("withdraw", [])
        case "eraseReviews": return try await submit("review_erasure", [])
        case "reportFacts":
            let facts = input["facts"]!.object!
            let calls = facts.keys.map { name in
                Intake.Call(
                    input: JSONObject([
                        ("place", input["place"]), ("contributor", input["contributor"]),
                        ("report", .object(JSONObject([("kind", .string("fact")), ("fact", .string(name)), ("value", facts[name]), ("first_hand", input["first_hand"])]))),
                    ]), ref: input["ref"]?.string.map { "\($0):\(name)" }, consent: input["consent"] == .bool(true))
            }
            return .array(zip(facts.keys, try await intake.submit(calls, "report", waits: true)).map { .object(["fact": .string($0), "result": json($1)]) })
        case "ownerClaim":
            guard case .feedback(let client) = client else { return .null }
            let owner = OwnerContact(name: input["owner"]!["name"]!.string!, email: input["owner"]!["email"]!.string!)
            let claim = try await client.claimPlace(input["place"]!.string!, owner: owner, proofURL: input["proofUrl"]!.string!, termsAccepted: input["termsAccepted"] == .bool(true))
            return .object(["id": .string(claim.id), "code": .string(claim.code), "token": .string(claim.token)])
        case "ownerListing":
            let body: JSONObject = ["place": .null, "location": input["location"]!, "owner": input["owner"]!, "claim": .object(["proof_url": input["proofUrl"]!]), "listing": input["listing"]!, "terms_accepted": .bool(true)]
            let answer = try await intake.sendNow(body, "owner_listing")
            return .object(JSONObject(["id", "code", "token"].map { ($0, answer[$0] ?? .string("")) }))
        case "ownerUpdate":
            return id(try await intake.sendNow(["place": args[1]["place"]!, "token": args[0], "update": args[1]["update"]!, "terms_accepted": .bool(true)], "owner_update"))
        case "reportPhoto": return try await submit("photo_report", [("photo_report", only("photo", "reason"))])
        case "votePhoto": return try await submit("photo_vote", [("photo_vote", only("photo", "commons", "vote"))])
        case "removePhoto": return try await submit("photo_removal", [("photo_removal", only("photo"))])
        case "newPlace":
            switch try await intake.newPlace(args[0].string!) {
            case .waiting: return .object(["status": .string("waiting")])
            case .sent(let place): return .object(["status": .string("sent"), "place": .string(place)])
            case .dropped: return .object(["status": .string("dropped")])
            case .unknown: return .object(["status": .string("unknown")])
            }
        case "pending": return .number(Double(try await intake.pending()))
        case "queueSummary":
            let summary = try await intake.summary()
            func time(_ date: Date?) -> JSON { date.map { .number(($0.timeIntervalSince1970 * 1000).rounded()) } ?? .null }
            return .object([
                "items": .number(Double(summary.items)), "tried": .number(Double(summary.tried)), "oldestQueuedAt": time(summary.oldestQueuedAt), "mostAttempts": .number(Double(summary.mostAttempts)),
                "types": .array(summary.types.map(JSON.string)), "nextAttemptAt": time(summary.nextAttemptAt), "intakeWaitUntil": time(summary.intakeWaitUntil), "waitingForNewPlace": .number(Double(summary.waitingForNewPlace)),
            ])
        default: break
        }
        // Calls whose public form does the same as the JavaScript one.
        switch client {
        case .feedback(let client):
            switch call {
            case "flush": return json(try await client.flush(ignoringBackoff: input["ignoreBackoff"] == .bool(true)))
            case "queuedRefs": return .object(["refs": .array(try await client.queuedRefs().map(JSON.string))])
            default: return json(try await client.progress(args[0].array!.map { $0.string! }))
            }
        case .photos(let client):
            switch call {
            case "flush": return json(try await client.flush(ignoringBackoff: input["ignoreBackoff"] == .bool(true)))
            case "queuedRefs":
                return .object(["refs": .array(try await client.queuedRefs().map(JSON.string)), "waitingPhotoKeys": .array(try await client.waitingPhotoKeys().map(JSON.string))])
            case "erasePhotos":
                return json(try await client.erasePhotos(by: input["contributor"]?.string ?? "", contributorProof: input["contributorProof"]?.string, consent: input["consent"] == .bool(true), ref: input["ref"]?.string))
            case "progress": return json(try await client.progress(args[0].array!.map { $0.string! }))
            case "photoPass": return json(try await client.photoPass(renewing: input["renew"] == .bool(true)))
            case "setHeroPhoto":
                let target = args[1]["photo"]?.string.map(PhotoTarget.photo) ?? args[1]["commons"]?.string.map(PhotoTarget.commons)
                return .object(["id": .string(try await client.setHeroPhoto(target, of: args[1]["place"]!.string!, token: args[0].string!, consent: true))])
            default:
                let files = PhotoFiles(full: Data(base64Encoded: vectors["files"]!["full"]!.string!)!, thumbnail: Data(base64Encoded: vectors["files"]!["thumb"]!.string!)!)
                let details = PhotoDetails(focus: input["focus"].map { .init(x: $0["x"]!.number!, y: $0["y"]!.number!) }, caption: input["caption"]?.string, taken: input["taken"]?.string)
                let place = input["place"]?.string.map(PlaceTarget.id) ?? .newPlace(ref: input["place"]!["newPlace"]!.string!)
                return json(try await client.send(files, details, of: place, key: input["key"]?.string, contributor: input["contributor"]!.string!, consent: input["consent"] == .bool(true)))
            }
        }
    }
}

// MARK: As the JavaScript package writes them

private func json(_ id: String, _ decision: ItemDecision) -> [(String, JSON?)] {
    switch decision {
    case .live: [("id", .string(id)), ("state", .string("live"))]
    case .held(let reason): [("id", .string(id)), ("state", .string("held")), ("heldReason", (reason?.rawValue).map(JSON.string))]
    case .later: [("id", .string(id))]
    }
}

private func json(_ result: SubmitResult) -> JSON {
    switch result {
    case .sent(let id, let decision): .object(JSONObject([("status", .string("sent"))] + json(id, decision)))
    case .queued: .object(["status": .string("queued")])
    case .rejected(let status): .object(["status": .string("rejected"), "httpStatus": .number(Double(status))])
    }
}

private func json(_ answer: Answer) -> JSON {
    let outcome: [(String, JSON?)] =
        switch answer.outcome {
        case .sent(let id, let decision): [("kind", .string("sent"))] + json(id, decision)
        case .refused(let status): [("kind", .string("dropped")), ("httpStatus", .number(Double(status)))]
        case .dropped: [("kind", .string("dropped")), ("httpStatus", .number(0))]
        case .newPlaceDropped: [("kind", .string("dropped")), ("httpStatus", .number(0)), ("reason", .string("new_place_dropped"))]
        }
    return .object(JSONObject([("ref", answer.ref.map(JSON.string)), ("type", .string(answer.type)), ("outcome", .object(JSONObject(outcome)))]))
}

private func json(_ result: FlushResult) -> JSON {
    .object(["sent": .number(Double(result.sent)), "dropped": .number(Double(result.dropped)), "remaining": .number(Double(result.remaining))])
}

private func json(_ result: PhotoPassResult) -> JSON {
    switch result {
    case .pass(let pass, let expires): .object(["status": .string("ok"), "pass": .string(pass), "expires": .string(Timestamp.text(expires))])
    case .rejected(let status, let error): .object(JSONObject([("status", .string("rejected")), ("httpStatus", .number(Double(status))), ("error", error.map(JSON.string))]))
    case .offline: .object(["status": .string("offline")])
    }
}

private func json(_ result: PhotoResult) -> JSON {
    switch result {
    case .sent(let id): .object(["status": .string("sent"), "id": .string(id)])
    case .waiting: .object(["status": .string("waiting")])
    case .rejected(let status, let error): .object(JSONObject([("status", .string("rejected")), ("httpStatus", .number(Double(status))), ("error", error.map(JSON.string))]))
    case .updateRequired(let minimum): .object(JSONObject([("status", .string("update_required")), ("minimum", minimum.map(JSON.string))]))
    case .offline: .object(["status": .string("offline")])
    }
}

private func json(_ progress: [ContributionProgress]) -> JSON {
    // The times as the sessions' intake writes them.
    func time(_ date: Date?) -> JSON? { date.map { .string(Timestamp.text($0).replacingOccurrences(of: ".000Z", with: "Z").replacingOccurrences(of: ".500Z", with: ".5Z")) } }
    return .array(progress.map { one in
        .object(JSONObject([
            ("id", .string(one.id)), ("state", .string(one.state.rawValue)), ("reason", one.reason.map(JSON.string)), ("held_reason", (one.heldReason?.rawValue).map(JSON.string)),
            ("by", (one.refusedBy?.rawValue).map(JSON.string)), ("place", one.place.map(JSON.string)), ("received", time(one.received)), ("decided_at", time(one.decidedAt)), ("in_data_at", time(one.inDataAt)),
        ]))
    })
}

private func json(_ error: FeedbackError, _ call: String) -> JSON {
    let name = call == "progress" ? "ProgressRequestError" : "OwnerRequestError"
    return switch error {
    case .consentRequired: .object(["name": .string("ConsentRequiredError")])
    case .ownerTermsRequired: .object(["name": .string("OwnerTermsRequiredError")])
    case .invalid(let problems): .object(["name": .string("FeedbackValidationError"), "errors": .array(problems.map(JSON.string))])
    case .options(let problem): .object(["name": .string("Error"), "message": .string(problem)])
    case .unreachable: .object(JSONObject([("name", .string(name)), ("httpStatus", .number(0)), ("details", call == "progress" ? nil : .array([]))]))
    case .refused(let status, let details):
        .object(JSONObject([("name", .string(name)), ("httpStatus", .number(Double(status))), ("details", call == "progress" ? nil : .array(details.map(JSON.string)))]))
    }
}
