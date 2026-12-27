import Foundation

/// The parts of a place a map or a list shows. Read the rest with `Places.get`.
public struct PlaceSummary: Hashable, Sendable, Identifiable {
    public let id: String
    /// The place's own name, or nil when it has none. See `displayName` for what to show.
    public let name: String?
    /// A description of a place to stay that has no name. Show it as a description, never as the place's name.
    public let label: PlaceLabel?
    public let kind: Kind
    public let group: PlaceGroup
    public let location: Location
    public let status: PlaceStatus
    /// `.shown` for a place a traveller added, or another source lists, that nobody has found there yet: say so.
    public let standing: PlaceStanding?
    /// Who may go in: the `entry` fact.
    public let entry: Facts.Entry?
    /// Where the status came from. `.rule` with a closed status means it is closed going by its name.
    public let statusSource: FactSource?

    /// The place's name, else its Label, else its kind's label.
    public var displayName: DisplayName { DisplayName(name: name, label: label, kind: kind) }
}

/// How many places a call to `Places.counts` found.
public struct PlaceCounts: Hashable, Sendable {
    public struct Answers: Hashable, Sendable {
        public let yes: Int
        public let no: Int
        /// How many places do not say.
        public let unknown: Int
    }

    /// How many places there are, as many as `list` gives.
    public let total: Int
    /// How many more there would be if `includeUnknown` named every filter: places left out only because they do not say.
    public let unknown: Int
    /// How many of `total` there are of each kind. A kind with none is not here.
    public let byKind: [Kind: Int]
    /// The answers of the places in `total` to each fact asked about.
    public let byFact: [YesNoFact: Answers]
}

/// How many places a search matches.
public struct SearchCounts: Hashable, Sendable {
    /// As many as `search` finds with no limit.
    public let total: Int
    /// How many more places in `bounds` match the text, that `kinds`, `groups` or `where` leave out.
    public let hidden: Int
}

extension PlaceLabel {
    init(text: String, from: From) {
        self.text = text
        self.from = from
    }
}

extension PlaceSummary {
    /// A query for the places a condition holds for, for `init(row:)`.
    static func query(_ condition: String) -> String {
        // The offset keeps SQLite from checking each record again for each part that is read from it.
        """
        SELECT id, name, kind, "group", lat, lon, status, standing, json_extract(json, '$.label.text'), json_extract(json, '$.label.from'),
               json_extract(json, '$.facts.entry'), json_extract(json, '$.fact_sources.status')
        FROM (SELECT *, CASE WHEN \(SQL.isJSON) THEN record END AS json FROM places WHERE \(condition) LIMIT -1 OFFSET 0) ORDER BY id
        """
    }

    /// Nil when the row does not hold what it should, as every release's does.
    init?(row: SQLiteRow) {
        guard let id = row.text(0), let kind = row.text(2), let group = row.text(3), let lat = row.number(4), let lon = row.number(5), let status = row.text(6) else { return nil }
        self.id = id
        name = row.text(1)
        self.kind = Kind(rawValue: kind)
        self.group = PlaceGroup(rawValue: group)
        location = Location(lat: lat, lon: lon)
        self.status = PlaceStatus(rawValue: status)
        standing = row.text(7).map(PlaceStanding.init(rawValue:))
        if let text = row.text(8), let from = row.text(9) { label = PlaceLabel(text: text, from: .init(rawValue: from)) } else { label = nil }
        entry = row.text(10).map(Facts.Entry.init(rawValue:))
        statusSource = row.text(11).map(FactSource.init(rawValue:))
    }
}
