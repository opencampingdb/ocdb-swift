import Foundation
import OpenCampingDBPlaces

/// Why something was not sent. Nothing was queued.
public enum FeedbackError: LocalizedError, Hashable, Sendable {
    /// `consent` was false. Show `FeedbackConsent.text`, or the app's own photo terms, and ask first.
    case consentRequired
    /// `termsAccepted` was false.
    case ownerTermsRequired
    /// The submission would be refused, for these reasons.
    case invalid([String])
    /// The options a client was made with cannot be used.
    case options(String)
    /// The intake could not be reached. Try again when online.
    case unreachable
    /// The intake refused a request that is never queued: an owner's, a hero photo or `progress`.
    case refused(httpStatus: Int, details: [String])

    public var errorDescription: String? {
        switch self {
        case .consentRequired: "Sending needs consent, given after the traveller agreed to it."
        case .ownerTermsRequired: "The owner must accept the owner terms first."
        case .invalid(let problems): "It is not valid: \(problems.joined(separator: "; "))"
        case .options(let problem): problem
        case .unreachable: "The intake could not be reached. Nothing was sent. Try again when online."
        case .refused(let status, let details): "The intake refused it with \(status)\(details.isEmpty ? "" : ": \(details.joined(separator: "; "))")"
        }
    }
}

/// Why an item is held. More may come.
public struct HeldReason: OpenValue {
    /// Not from an attested install, so a person reads it, or another source has to agree.
    public static let notAttested = Self(rawValue: "not_attested")
    /// The place's owner set the value.
    public static let ownerValue = Self(rawValue: "owner_value")
    /// Another source sent a different value within 90 days.
    public static let disagreement = Self(rawValue: "disagreement")
    public static let linkCheck = Self(rawValue: "link_check")
    public static let textCheck = Self(rawValue: "text_check")
    /// A contact report from one source, or with none attested.
    public static let unconfirmed = Self(rawValue: "unconfirmed")
    /// A new place sent without a contributor.
    public static let noContributor = Self(rawValue: "no_contributor")
    /// The contributor has had 50 live changes this UTC day.
    public static let dailyCap = Self(rawValue: "daily_cap")
    /// The AI check flagged free text.
    public static let aiCheck = Self(rawValue: "ai_check")
    /// A check could not run, so the item waits.
    public static let checkUnavailable = Self(rawValue: "check_unavailable")
    /// The intake does not have the place yet.
    public static let unknownPlace = Self(rawValue: "unknown_place")
    public static let blocked = Self(rawValue: "blocked")
    /// A contact report or doubt about a fact the place does not have.
    public static let noValue = Self(rawValue: "no_value")
    public static let invalidValue = Self(rawValue: "invalid_value")
    /// One traveller doubts the fact, so a reviewer reads it. The fact stays.
    public static let singleDoubt = Self(rawValue: "single_doubt")
    /// A doubt about a fact from OpenStreetMap or the owner, which doubts never take down.
    public static let protectedSource = Self(rawValue: "protected_source")
    /// A value doubts took down, which returns when two new travellers confirm it.
    public static let takenDown = Self(rawValue: "taken_down")
    /// `pets_months` for a place whose `pets` is not `seasonal`.
    public static let notSeasonal = Self(rawValue: "not_seasonal")
    /// A charge that is unusually high, or far from the place's current one.
    public static let unlikelyCharge = Self(rawValue: "unlikely_charge")
    /// A Commons photo that is not of the place. Hide it for this traveller at once.
    public static let commonsReport = Self(rawValue: "commons_report")
    /// A `clear` of a value the intake cannot tie to this install.
    public static let notOwnValue = Self(rawValue: "not_own_value")
    /// Given on progress alone: the AI reviewer was unsure and its budget is spent, so a person decides.
    public static let aiCap = Self(rawValue: "ai_cap")
    /// Nearly the same text as three other sources sent in the last 30 days.
    public static let repeatedText = Self(rawValue: "repeated_text")
    /// A contact the automatic checks have not passed yet.
    public static let contactCheck = Self(rawValue: "contact_check")
    /// From a network on the intake's blocklist.
    public static let networkReputation = Self(rawValue: "network_reputation")
    /// Not attested, with a source link the next run reads.
    public static let sourceLink = Self(rawValue: "source_link")
    /// Sources disagree about the place, so no fact on it changes for now.
    public static let disputed = Self(rawValue: "disputed")
    /// A new place in water, on a major road or in a building.
    public static let implausibleLocation = Self(rawValue: "implausible_location")
    /// A doubt about a fact while a new value for it waits for a second source.
    public static let waitingValue = Self(rawValue: "waiting_value")
    /// Past the contributor's first 50 new places this UTC day.
    public static let newPlaceCap = Self(rawValue: "new_place_cap")

    /// A photo: the contributor's first, which a person looks at.
    public static let firstPhoto = Self(rawValue: "first_photo")
    /// A photo: the same file was sent for another place.
    public static let sameFile = Self(rawValue: "same_file")
    /// A photo: rated likely adult or violent, or very likely racy.
    public static let safeSearch = Self(rawValue: "safesearch")
    /// A photo: hidden after reports until a person decides.
    public static let reported = Self(rawValue: "reported")

    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// What the intake decided about an item when it was sent.
public enum ItemDecision: Hashable, Sendable {
    /// It shows at once, on the recent list.
    case live
    /// It waits, for the reason when the intake gave one.
    case held(HeldReason?)
    /// It is decided later.
    case later

    init(_ answer: JSON?) {
        self = switch answer?["state"]?.string {
        case "live": .live
        case "held": .held(answer?["held_reason"]?.string.map(HeldReason.init(rawValue:)))
        default: .later
        }
    }
}

/// What a report, review, check or other queued submission came to.
public enum SubmitResult: Hashable, Sendable {
    /// The intake has it, under this id.
    case sent(id: String, ItemDecision)
    /// It is saved, and goes on a later `flush`.
    case queued
    /// The intake refused it, or with 0 it was dropped unsent, as `Answer` says.
    case rejected(httpStatus: Int)
}

/// What one fact of an edit came to.
public struct FactResult: Hashable, Sendable {
    public let name: FactName
    public let result: SubmitResult
}

/// What became of a queued item, as `onAnswered` is told.
public struct Answer: Hashable, Sendable {
    public enum Outcome: Hashable, Sendable {
        case sent(id: String, ItemDecision)
        /// The intake refused it.
        case refused(httpStatus: Int)
        /// Dropped unsent: it grew too old, or the queue was full.
        case dropped
        /// Dropped unsent: the new place it waited for was dropped or refused.
        case newPlaceDropped
    }

    /// The `ref` the submission was given, when it had one.
    public let ref: String?
    /// The submission's type, such as `report` or `check`.
    public let type: String
    public let outcome: Outcome
}

public struct FlushResult: Hashable, Sendable {
    public let sent: Int
    public let dropped: Int
    public let remaining: Int
}

/// How the queue stands, in counts and times only, so it can go to an error tracker.
public struct QueueSummary: Hashable, Sendable {
    public internal(set) var items = 0
    /// Items tried at least once.
    public internal(set) var tried = 0
    public internal(set) var oldestQueuedAt: Date?
    public internal(set) var mostAttempts = 0
    /// The submission types in the queue, sorted.
    public internal(set) var types: [String] = []
    /// When the next item is due, or nil when none is waiting for a time.
    public internal(set) var nextAttemptAt: Date?
    /// The end of the longest wait the intake asked for, when one is not over.
    public internal(set) var intakeWaitUntil: Date?
    public internal(set) var waitingForNewPlace = 0
}

/// Where a new place stands.
public enum NewPlaceStatus: Hashable, Sendable {
    /// Still to be sent.
    case waiting
    /// Sent, with its `ocdb_` id.
    case sent(place: String)
    case dropped
    /// No new place with that `ref` is known.
    case unknown
}

/// Where a contribution is.
public struct ContributionProgress: Hashable, Sendable {
    public enum State: String, Hashable, Sendable, CaseIterable {
        /// The intake has it, and nothing is decided yet.
        case received
        /// Live since it was sent, and not in the data yet.
        case live
        /// It needs more reports, or its place is not in the data yet.
        case waiting
        /// Accepted, and on its way into the data.
        case accepted
        /// A reviewer decides it.
        case held
        case refused
        case inData = "in_data"
        /// The intake has no record of it.
        case unknown
    }

    public enum RefusedBy: String, Hashable, Sendable, CaseIterable {
        case rules, reviewer
    }

    public let id: String
    public let state: State
    /// The engine's own words for the decision.
    public let reason: String?
    public let heldReason: HeldReason?
    public let refusedBy: RefusedBy?
    /// The place it is about. For a new place merged into another, the other.
    public let place: String?
    public let received: Date?
    public let decidedAt: Date?
    /// When its change reached the data. Only when `inData`.
    public let inDataAt: Date?

    init(id: String, _ answer: JSON?) {
        let state = answer?["state"]?.string.flatMap(State.init(rawValue:)) ?? .unknown
        // Nothing else is read beside a state this version does not know.
        let answer = state == .unknown ? nil : answer
        func time(_ key: String) -> Date? { answer?[key]?.string.flatMap(Timestamp.date) }
        self.id = id
        self.state = state
        reason = answer?["reason"]?.string
        heldReason = answer?["held_reason"]?.string.map(HeldReason.init(rawValue:))
        refusedBy = state == .refused ? answer?["by"]?.string.flatMap(RefusedBy.init(rawValue:)) : nil
        place = answer?["place"]?.string
        received = time("received")
        decidedAt = time("decided_at")
        inDataAt = time("in_data_at")
    }

    /// Whether the release with this `dataVersion` already has the contribution's change.
    public func isIn(dataVersion: String) -> Bool {
        guard state == .inData, let inDataAt, let release = Timestamp.dataVersion(dataVersion) else { return false }
        return inDataAt <= release
    }
}

// MARK: Attestation

/// The body an `attest` or `humanCheck` closure proves.
public struct AttestationRequest: Hashable, Sendable {
    /// The exact text that is sent.
    public let body: String
    /// Its SHA-256, in lower case hex.
    public let sha256: String

    init(_ body: String) {
        self.body = body
        sha256 = Hash.sha256(Data(body.utf8))
    }
}

/// The intake refused an item's attestation. The item stays queued and is tried again.
public struct AttestationRefusal: Hashable, Sendable {
    public enum Problem: String, Hashable, Sendable {
        case required = "attestation_required"
        case invalid = "attestation_invalid"
    }

    /// Why. More may come.
    public struct Reason: OpenValue {
        public static let unknownKey = Self(rawValue: "unknown_key")
        public static let wrongApp = Self(rawValue: "wrong_app")
        public static let badSignature = Self(rawValue: "bad_signature")
        public static let counterNotIncreased = Self(rawValue: "counter_not_increased")
        public static let categoryNotAccepted = Self(rawValue: "category_not_accepted")
        public static let malformed = Self(rawValue: "malformed")
        public static let integrityNotMet = Self(rawValue: "integrity_not_met")

        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
    }

    public let problem: Problem
    public let reason: Reason?
    /// Readable text about what failed.
    public let details: [String]

    /// Whether the app's key can no longer be used. Drop it and register a new one only then.
    public var isKeyUnusable: Bool { reason == .unknownKey || reason == .wrongApp || reason == .badSignature }

    init?(status: Int, _ answer: JSON?) {
        guard status == 401, let problem = answer?["error"]?.string.flatMap(Problem.init(rawValue:)) else { return nil }
        self.problem = problem
        reason = answer?["reason"]?.string.map(Reason.init(rawValue:))
        details = answer?["details"]?.array?.compactMap(\.string) ?? []
    }
}

enum Hash {
    /// The SHA-256 of bytes, as lower case hex.
    static func sha256(_ data: Data) -> String {
        var digest = SHA256Digest()
        digest.update(data)
        return digest.hex()
    }
}
