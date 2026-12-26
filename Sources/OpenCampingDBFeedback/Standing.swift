import Foundation
import OpenCampingDBPlaces

extension PlaceStanding {
    /// Taken back by the traveller who added it, and shown to nobody. On the recent list alone: a release never has one.
    public static let withdrawn = Self(rawValue: "withdrawn")
}

/// What is known about a new place, to work out where it stands.
public struct NewPlaceEvidence: Hashable, Sendable {
    /// The install that added the place.
    public struct Adder: Hashable, Sendable {
        public var device: String
        /// The independent source it came from (a client network), when known. Evidence from one source counts once.
        public var source: String?
        public var isBlocked: Bool

        public init(device: String, source: String? = nil, isBlocked: Bool = false) {
            self.device = device
            self.source = source
            self.isBlocked = isBlocked
        }
    }

    /// A "Were you here?" answer.
    public struct Check: Hashable, Sendable {
        public var device: String
        public var source: String?
        /// False for "No, it's not there", which counts as a report.
        public var stillThere: Bool
        public var nearby: Bool
        public var at: Date

        public init(device: String, source: String? = nil, stillThere: Bool, nearby: Bool, at: Date) {
            self.device = device
            self.source = source
            self.stillThere = stillThere
            self.nearby = nearby
            self.at = at
        }
    }

    public struct Report: Hashable, Sendable {
        public var device: String
        public var source: String?
        public var at: Date

        public init(device: String, source: String? = nil, at: Date) {
            self.device = device
            self.source = source
            self.at = at
        }
    }

    /// A person's latest decision.
    public enum Moderation: Hashable, Sendable {
        case restored(at: Date)
        case hidden(at: Date)
    }

    public var added: Date
    public var adder: Adder
    public var checks: [Check]
    public var reports: [Report]
    /// When the adder deleted the place, if they did.
    public var withdrawnAt: Date?
    /// The id of an existing place within 150 m in the same group, if any.
    public var duplicateOf: String?
    public var moderation: Moderation?

    public init(added: Date, adder: Adder, checks: [Check] = [], reports: [Report] = [], withdrawnAt: Date? = nil, duplicateOf: String? = nil, moderation: Moderation? = nil) {
        self.added = added
        self.adder = adder
        self.checks = checks
        self.reports = reports
        self.withdrawnAt = withdrawnAt
        self.duplicateOf = duplicateOf
        self.moderation = moderation
    }

    /// Still-there checks from other sources near the place that confirm it.
    public static let checksToConfirm = 2
    /// Reports from different sources that hide a place, and a confirmed one.
    public static let reportsToHide = 2
    public static let reportsToHideConfirmed = 3

    /// Where the place stands at `now`, by the rule the intake and the data use. Anything dated later has not happened yet.
    public func standing(at now: Date = Date()) -> PlaceStanding {
        let withdrawn = withdrawnAt.flatMap { $0 <= now ? $0 : nil }
        // Within a day the adder can take the place back outright. After that it is one more report.
        if let withdrawn, withdrawn.timeIntervalSince(added) <= 86400 { return .withdrawn }

        var restored: Date?
        switch moderation {
        case .hidden(let at) where at <= now: return .hidden
        case .restored(let at) where at <= now: restored = at
        default: break
        }
        // A restore wipes the slate: only what came after it counts against the place.
        func counts(_ at: Date) -> Bool { at <= now && restored.map { at > $0 } ?? true }

        let checks = checks.filter { $0.at <= now }
        var against = Set(reports.filter { counts($0.at) }.map { $0.source ?? $0.device })
        for check in checks where !check.stillThere && counts(check.at) { against.insert(check.source ?? check.device) }
        let adding = adder.source ?? adder.device
        if let withdrawn, counts(withdrawn) { against.insert(adding) }

        // The adder never confirms their own place, by device or by source.
        let confirming = Set(checks.filter { $0.stillThere && $0.nearby && $0.device != adder.device }.map { $0.source ?? $0.device }).subtracting(against).subtracting([adding])
        let isConfirmed = confirming.count >= Self.checksToConfirm

        if restored == nil, adder.isBlocked { return .hidden }
        if against.count >= (isConfirmed ? Self.reportsToHideConfirmed : Self.reportsToHide) { return .hidden }
        if restored == nil, duplicateOf != nil { return .held }
        return isConfirmed ? .confirmed : .shown
    }
}
