import Foundation

/// A point, in degrees (WGS 84).
public struct Location: Hashable, Sendable, Decodable {
    public let lat: Double
    public let lon: Double

    public init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }
}

/// An OpenStreetMap object of a record that was merged into a place.
public struct MergedOSMObject: Hashable, Sendable, Decodable {
    public let type: OSMElementType
    public let id: Int
    /// True when OSM draws this object as a separate part of the same place.
    public let part: Bool?
}

/// A place in an Open Camping DB release.
///
/// Fields and facts this version of the package does not know are not lost:
/// `record` holds the whole record as the release has it.
public struct Place: Hashable, Sendable, Identifiable {
    /// `ocdb_` followed by a ULID. Assigned once and never reused, so it is safe to store.
    public let id: String
    /// The place's own name, or nil when it has none. See `displayName` for what to show.
    public let name: String?
    public let kind: Kind
    public let group: PlaceGroup
    public let location: Location
    public let status: PlaceStatus
    /// When the record's content last changed, UTC, such as `2026-11-01T00:00:00Z`.
    public let updated: String
    /// Every fact is optional: a missing fact means not known, never no and never safe.
    public let facts: Facts
    /// Where each value came from, by the fact's name in the release, such as `drinking_water`.
    public let factSources: [String: FactSource]
    /// When each value was accepted, UTC, by the fact's name in the release.
    public let factDates: [String: String]
    /// For each fact set by a rule, the rule's name. Show such a fact as what is usual for that kind of place, not as something anyone reported.
    public let factRules: [String: String]
    /// The rating from travellers' reviews, or nil when there are none.
    public let rating: PlaceRating?
    /// A description of a place to stay that has no name. Show it as a description, never as the place's name.
    public let label: PlaceLabel?
    /// The OpenStreetMap object the place comes from, or nil when it is not from OpenStreetMap.
    public let osm: OSMObject?
    /// OpenStreetMap objects of records merged into this one.
    public let mergedOSM: [MergedOSMObject]
    /// Text from the place's verified owner.
    public let description: String?
    /// True when a person has approved the place's owner.
    public let ownerVerified: Bool?
    /// For a place that is temporarily closed, the date it reopens, `YYYY-MM-DD`.
    public let reopens: String?
    /// When a traveller last checked the place and found it there, UTC.
    public let lastConfirmed: String?
    /// Where a place that a traveller added stands. Nil on every other place.
    public let standing: PlaceStanding?
    /// The whole record as the release has it, as JSON.
    public let record: Data

    /// Reads a place from its record in a release, one JSON object.
    public init(record: Data) throws {
        do {
            let fields = try JSONDecoder().decode(Fields.self, from: record)
            self.init(fields: fields, record: record)
        } catch {
            throw PlacesError.unreadable("a place's record could not be read: \(error)")
        }
    }

    private init(fields: Fields, record: Data) {
        id = fields.id
        name = fields.name
        kind = fields.kind
        group = fields.group
        location = fields.location
        status = fields.status
        updated = fields.updated
        facts = fields.facts
        factSources = fields.factSources
        factDates = fields.factDates
        factRules = fields.factRules
        rating = fields.rating
        label = fields.label
        osm = fields.osm
        mergedOSM = fields.mergedOSM
        description = fields.description
        ownerVerified = fields.ownerVerified
        reopens = fields.reopens
        lastConfirmed = fields.lastConfirmed
        standing = fields.standing
        self.record = record
    }
}

/// The parts of a record the package reads.
private struct Fields: Decodable {
    let id: String
    let name: String?
    let kind: Kind
    let group: PlaceGroup
    let location: Location
    let status: PlaceStatus
    let updated: String
    let facts: Facts
    let factSources: [String: FactSource]
    let factDates: [String: String]
    let factRules: [String: String]
    let rating: PlaceRating?
    let label: PlaceLabel?
    let osm: OSMObject?
    let mergedOSM: [MergedOSMObject]
    let description: String?
    let ownerVerified: Bool?
    let reopens: String?
    let lastConfirmed: String?
    let standing: PlaceStanding?

    enum CodingKeys: String, CodingKey {
        case id, name, kind, group, location, status, updated, facts, rating, label, osm, description, reopens, standing
        case factSources = "fact_sources"
        case factDates = "fact_dates"
        case factRules = "fact_rules"
        case mergedOSM = "merged_osm"
        case ownerVerified = "owner_verified"
        case lastConfirmed = "last_confirmed"
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        kind = try values.decode(Kind.self, forKey: .kind)
        group = try values.decode(PlaceGroup.self, forKey: .group)
        location = try values.decode(Location.self, forKey: .location)
        status = try values.decode(PlaceStatus.self, forKey: .status)
        updated = try values.decode(String.self, forKey: .updated)
        facts = try values.decode(Facts.self, forKey: .facts)
        name = values.known(.name)
        factSources = values.known(.factSources) ?? [:]
        factDates = values.known(.factDates) ?? [:]
        factRules = values.known(.factRules) ?? [:]
        rating = values.known(.rating)
        label = values.known(.label)
        osm = values.known(.osm)
        mergedOSM = values.known(.mergedOSM) ?? []
        description = values.known(.description)
        ownerVerified = values.known(.ownerVerified)
        reopens = values.known(.reopens)
        lastConfirmed = values.known(.lastConfirmed)
        standing = values.known(.standing)
    }
}
