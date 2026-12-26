import Foundation
import OpenCampingDBFeedback
import OpenCampingDBPlaces
import Testing

#if canImport(DeviceCheck)
import CryptoKit
import DeviceCheck
#endif

/// The README's code, through the public calls alone. Compiling is the test, so nothing here runs.
private enum Readme {
    static func quickstart(place: Place, hasAgreed: Bool) async throws {
        var options = FeedbackOptions(endpoint: "https://ocdb-feedback-intake.scrytch.workers.dev", appKey: "ocdb-test-0000000000000000", appVersion: "1.0.0")
        options.onAnswered = { answer in
            // What became of each item, now or on a later flush. `ref` is your own record's id.
            if case .sent(let id, let decision) = answer.outcome { print(answer.ref ?? "", id, decision) }
        }
        let feedback = try FeedbackClient(options)

        let result = try await feedback.report(.fact(.showers, true, firstHand: .saysSo), about: .id(place.id), consent: hasAgreed, ref: "draft-1")
        switch result {
        case .sent(_, .live): print("Shown to everyone at once")
        case .sent: print("Sent, and checked before it shows")
        case .queued: print("Saved. It goes when there is a connection")
        case .rejected(let status): print("Refused", status)
        }
    }

    @Sendable static func forgetKey() {}
    @Sendable static func savedPhoto(_ key: String) throws -> PhotoFiles? { nil }
    @Sendable static func forgetPhoto(_ key: String) {}

    #if canImport(DeviceCheck)
    static func attest(_ options: inout FeedbackOptions, keyID: String) {
        options.attest = { request in
            let assertion = try await DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: Data(SHA256.hash(data: Data(request.body.utf8))))
            return ["x-attest-platform": "ios", "x-attest-key-id": keyID, "x-attest-assertion": assertion.base64EncodedString()]
        }
        options.onAttestationRejected = { refusal in
            if refusal.isKeyUnusable { forgetKey() } // register a new one before the next try
        }
    }
    #endif

    static func photos(feedback: FeedbackClient, place: Place, full: Data, thumbnail: Data, contributor: String, hasAgreed: Bool) async throws {
        let photos = try PhotoClient(
            FeedbackOptions(endpoint: "https://photos.example.org", appKey: "example-key", appVersion: "1.0.0"),
            newPlaces: .init(status: { try await feedback.newPlace(ref: $0) }, load: { try savedPhoto($0) }, onSettled: { settled in forgetPhoto(settled.key) })
        )
        let sent = try await photos.send(PhotoFiles(full: full, thumbnail: thumbnail), PhotoDetails(caption: "The river sites"), of: .id(place.id), contributor: contributor, consent: hasAgreed)
        print(sent)
    }
}

@Test func theREADMEsCodeCompiles() {
    _ = Readme.quickstart
    _ = Readme.photos
}
