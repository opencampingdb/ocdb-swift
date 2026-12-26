import Foundation
import OpenCampingDBPlaces

/// Sends what travellers and owners say about places to an Open Camping DB intake.
///
/// Reports, reviews and checks are saved before they are sent, so nothing is
/// lost offline: call `flush` when the app comes to the foreground or gets a
/// connection. Keep one client for the app, as two over the same storage would each save over the other's queue.
///
/// Every call that sends takes `consent`: pass true only once the traveller has agreed to `FeedbackConsent.text`.
public final class FeedbackClient: Sendable {
    let intake: Intake

    /// - Throws: `FeedbackError.options` when an option cannot be used.
    public init(_ options: FeedbackOptions) throws { intake = try Intake(options, prefix: "ocdb.feedback") }

    // MARK: Travellers

    /// Reports something about a place.
    ///
    /// - Parameters:
    ///   - contributor: The signed-in traveller's account as a keyed hash, 16 to 128 letters, digits, `_` and `-`. Never a name or email.
    ///   - ref: The app's own id for this, up to 100 characters. It comes back in `onAnswered` and is never sent.
    ///   - wait: False to answer `queued` as soon as it is saved, and send it without waiting.
    /// - Throws: `FeedbackError` when it cannot be sent as it is, and the storage's error when it cannot be saved. Nothing is queued then.
    @discardableResult
    public func report(_ report: Report, about place: PlaceTarget, contributor: String? = nil, consent: Bool, ref: String? = nil, wait: Bool = true) async throws -> SubmitResult {
        try await submit("report", [("place", place.json), ("location", report.location?.json), ("report", .object(report.body))], contributor, consent, ref, wait)
    }

    /// Adds a place that is not in the data. Its id is `PlaceID.of(newPlace:)` of the id it is sent under. Give it a
    /// `ref` to send reports, checks and photos of it before then, with `PlaceTarget.newPlace(ref:)`.
    @discardableResult
    public func addPlace(_ place: NewPlace, contributor: String? = nil, consent: Bool, ref: String? = nil, wait: Bool = true) async throws -> SubmitResult {
        try await submit("report", [("place", .null), ("location", place.location.json), ("report", place.json)], contributor, consent, ref, wait)
    }

    /// Sends a traveller's edit of one place: every fact they set, in one request. Nothing is queued when any fact is
    /// refused. Each fact's ref is `<ref>:<fact>`, so `ref` is up to 90 characters.
    @discardableResult
    public func reportFacts(_ facts: [Fact], about place: PlaceTarget, firstHand: FirstHand? = nil, source: String? = nil, contributor: String? = nil, consent: Bool, ref: String? = nil, wait: Bool = true) async throws
        -> [FactResult]
    {
        if let ref, !(1...90).contains(ref.length) { throw FeedbackError.invalid(["ref must be 1 to 90 characters"]) }
        if let twice = facts.map(\.name).enumerated().first(where: { i, name in facts[..<i].contains { $0.name == name } }) {
            throw FeedbackError.invalid(["\(twice.element) is given twice"])
        }
        let calls = facts.map { fact in
            Intake.Call(
                input: JSONObject([
                    ("place", place.json), ("report", .object(Report.fact(fact.name, fact.value, firstHand: firstHand, source: source).body)), ("contributor", contributor.map(JSON.string)),
                ]),
                ref: ref.map { "\($0):\(fact.name)" }, consent: consent)
        }
        return zip(facts, try await intake.submit(calls, "report", waits: wait)).map { FactResult(name: $0.name, result: $1) }
    }

    /// Sends a review.
    ///
    /// - Parameter contributorProof: A proof from the app's server that the account is this contributor, with which a review replaces their earlier one without a person.
    @discardableResult
    public func review(_ review: Review, of place: PlaceTarget, contributor: String? = nil, contributorProof: String? = nil, consent: Bool, ref: String? = nil, wait: Bool = true) async throws -> SubmitResult {
        try await submit("review", [("place", place.json), ("review", review.json), ("contributor_proof", contributorProof.map(JSON.string))], contributor, consent, ref, wait)
    }

    /// Says whether a place is still there.
    @discardableResult
    public func check(_ check: PlaceCheck, of place: PlaceTarget, contributor: String? = nil, consent: Bool, ref: String? = nil, wait: Bool = true) async throws -> SubmitResult {
        try await submit("check", [("place", place.json), ("check", check.json)], contributor, consent, ref, wait)
    }

    /// Reports a published review, by its `rev_` id.
    @discardableResult
    public func reportReview(_ review: String, _ reason: ReviewReportReason, of place: String, contributor: String? = nil, consent: Bool, ref: String? = nil) async throws -> SubmitResult {
        let report = JSON.object(["review": .string(review), "reason": .string(reason.rawValue)])
        return try await submit("review_report", [("place", .string(place)), ("review_report", report)], contributor, consent, ref, true)
    }

    /// Asks for every review the contributor sent to be removed, as when they delete their account. Kept however full the queue gets.
    ///
    /// - Parameter contributorProof: Needed when the app key has a proof key. It lives at most an hour, so make it right before the call.
    @discardableResult
    public func eraseReviews(by contributor: String, contributorProof: String? = nil, consent: Bool, ref: String? = nil) async throws -> SubmitResult {
        try await submit("review_erasure", [("place", .null), ("contributor_proof", contributorProof.map(JSON.string))], contributor, consent, ref, true)
    }

    /// Takes back a new place this install sent. After 24 hours it counts as one report instead.
    @discardableResult
    public func withdraw(_ place: String, contributor: String? = nil, consent: Bool, ref: String? = nil) async throws -> SubmitResult {
        try await submit("withdraw", [("place", .string(place))], contributor, consent, ref, true)
    }

    private func submit(_ type: String, _ fields: [(String, JSON?)], _ contributor: String?, _ consent: Bool, _ ref: String?, _ waits: Bool) async throws -> SubmitResult {
        try await intake.submit([Intake.Call(input: JSONObject(fields + [("contributor", contributor.map(JSON.string))]), ref: ref, consent: consent)], type, waits: waits)[0]
    }

    // MARK: Owners

    /// Claims a place for its owner. Sent at once and never queued, as the token in the answer is given once.
    ///
    /// - Parameter proofURL: An https page on the owner's own website or Facebook page where they will show the code.
    public func claimPlace(_ place: String, owner: OwnerContact, proofURL: String, termsAccepted: Bool) async throws -> OwnerClaim {
        try await claim("owner_claim", [("place", .string(place)), ("owner", owner.json), ("claim", .object(["proof_url": .string(proofURL)]))], termsAccepted)
    }

    /// Lists a private property that is not in the data. Sent at once.
    public func listPlace(_ listing: OwnerListing, owner: OwnerContact, proofURL: String, termsAccepted: Bool) async throws -> OwnerClaim {
        let details = JSONObject([("name", .string(listing.name)), ("description", listing.description.map(JSON.string)), ("facts", listing.facts.json)])
        return try await claim(
            "owner_listing",
            [("place", .null), ("location", listing.location.json), ("owner", owner.json), ("claim", .object(["proof_url": .string(proofURL)])), ("listing", .object(details))], termsAccepted)
    }

    /// Sends an owner's change, with the token from their approved claim. Sent at once. Gives the intake's id for it.
    @discardableResult
    public func updatePlace(_ place: String, _ update: OwnerUpdate, token: String, termsAccepted: Bool) async throws -> String {
        try await sendOwner("owner_update", [("place", .string(place)), ("token", .string(token)), ("update", update.json)], termsAccepted)["id"]?.string ?? ""
    }

    private func claim(_ type: String, _ fields: [(String, JSON?)], _ termsAccepted: Bool) async throws -> OwnerClaim {
        let answer = try await sendOwner(type, fields, termsAccepted)
        return OwnerClaim(id: answer["id"]?.string ?? "", code: answer["code"]?.string ?? "", token: answer["token"]?.string ?? "")
    }

    private func sendOwner(_ type: String, _ fields: [(String, JSON?)], _ termsAccepted: Bool) async throws -> JSON {
        guard termsAccepted else { throw FeedbackError.ownerTermsRequired }
        return try await intake.sendNow(JSONObject(fields + [("terms_accepted", .bool(true))]), type)
    }

    // MARK: The queue

    /// Sends the queued items that are due.
    ///
    /// - Parameter ignoringBackoff: Tries every item now, but for a wait the intake itself asked for.
    @discardableResult
    public func flush(ignoringBackoff: Bool = false) async throws -> FlushResult { try await intake.flush(ignoresBackoff: ignoringBackoff) }

    /// The number of items waiting to be sent.
    public func pending() async throws -> Int { try await intake.pending() }

    /// How the queue stands, with nothing a traveller wrote.
    public func queueSummary() async throws -> QueueSummary { try await intake.summary() }

    /// The `ref` of each item that is queued, or settled with `onAnswered` not finished yet.
    public func queuedRefs() async throws -> [String] { try await intake.queuedRefs() }

    /// Where the new place sent with this `ref` stands. Give it to a `PhotoClient` as `newPlace`.
    public func newPlace(ref: String) async throws -> NewPlaceStatus { try await intake.newPlace(ref) }

    /// Where each contribution is, by the ids they were sent under. Asked at once and never queued.
    ///
    /// - Throws: `FeedbackError.unreachable` or `.refused`.
    public func progress(_ ids: [String]) async throws -> [ContributionProgress] { try await intake.progress("/v1/feedback/progress", ids, Validation.feedbackID) }
}
