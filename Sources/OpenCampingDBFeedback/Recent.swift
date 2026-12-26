import Foundation
import OpenCampingDBPlaces

/// What an intake's `GET /v1/places/recent` answers: what has changed since the last data release.
public struct RecentList: Sendable {
    /// Places travellers have just added.
    public let places: [RecentPlace]
    /// Changes to released places that are already live. See `Place.withRecentChanges`.
    public let changes: [RecentChange]
    /// Values waiting for a second source. See `Place.unconfirmedValues`.
    public let unconfirmedValues: [UnconfirmedValue]
    /// The newest data release the intake knows of, by its `data_version`.
    public let releaseDataVersion: String?

    /// Reads the answer. An entry this version cannot read is left out.
    public init(_ data: Data) throws {
        guard let list = JSON(data), let places = list["places"]?.array else { throw FeedbackError.invalid(["the recent list could not be read"]) }
        self.places = places.compactMap(RecentPlace.init)
        changes = (list["changes"]?.array ?? []).compactMap(RecentChange.init)
        unconfirmedValues = (list["unconfirmed_values"]?.array ?? []).compactMap(UnconfirmedValue.init)
        releaseDataVersion = list["release"]?["data_version"]?.string
    }
}

/// A new place, shown until a data release has it.
public struct RecentPlace: Hashable, Sendable, Identifiable {
    public let id: String
    public let location: Location
    public let kind: Kind?
    public let name: String?
    public let standing: PlaceStanding
    public let added: Date
    /// The hashed id of who added it, so an app can hide what a hidden contributor added.
    public let contributor: String?
    public let description: String?
    public let fee: FactValue?
    /// The contact facts and the address.
    public let contacts: [FactName: FactValue]
    /// When it went into the data. It is listed for 7 days after that whatever its standing.
    public let inDataAt: Date?

    init?(_ json: JSON) {
        guard let id = json["id"]?.string, let lat = json["location"]?["lat"]?.number, (-90...90).contains(lat), let lon = json["location"]?["lon"]?.number,
            (-180...180).contains(lon), let standing = json["standing"]?.string,
            let added = json["added"]?.string.flatMap(Timestamp.date)
        else { return nil }
        self.id = id
        location = Location(lat: lat, lon: lon)
        kind = json["kind"]?.string.map(Kind.init(rawValue:))
        name = json["name"]?.string
        self.standing = PlaceStanding(rawValue: standing)
        self.added = added
        contributor = json["contributor"]?.string
        description = json["description"]?.string
        fee = json["fee"].flatMap(FactValue.init(json:))
        var contacts: [FactName: FactValue] = [:]
        for key in json["contacts"]?.object?.keys ?? [] { contacts[FactName(rawValue: key)] = json["contacts"]?[key].flatMap(FactValue.init(json:)) }
        self.contacts = contacts
        inDataAt = json["in_data_at"]?.string.flatMap(Timestamp.date)
    }
}

/// A change to a released place that went live when it was sent.
public struct RecentChange: Hashable, Sendable {
    public let place: String
    public let fact: FactName
    /// The new value, or nil when the change takes the fact down.
    public let value: FactValue?
    /// When the intake accepted it, UTC, as the intake wrote it.
    public let accepted: String
    /// When it went into the data, or nil until it has.
    public let inDataAt: Date?

    init?(_ json: JSON) {
        guard let place = json["place"]?.string, let fact = json["fact"]?.string, let given = json["value"], let accepted = json["accepted"]?.string else { return nil }
        let value = FactValue(json: given)
        guard value != nil || given == .null else { return nil }
        self.place = place
        self.fact = FactName(rawValue: fact)
        self.value = value
        self.accepted = accepted
        inDataAt = json["in_data_at"]?.string.flatMap(Timestamp.date)
    }
}

/// A reported value that waits for a second source. Show it as "a traveller reported this, not confirmed yet" and ask the traveller to confirm it.
public struct UnconfirmedValue: Hashable, Sendable {
    public let place: String
    public let fact: FactName
    public let value: FactValue
    /// When the intake received the first report of it.
    public let received: Date?
    /// How many independent sources reported it.
    public let sources: Int

    init?(_ json: JSON) {
        guard let place = json["place"]?.string, let fact = json["fact"]?.string, let value = json["value"].flatMap(FactValue.init(json:)) else { return nil }
        self.place = place
        self.fact = FactName(rawValue: fact)
        self.value = value
        received = json["received"]?.string.flatMap(Timestamp.date)
        sources = json["sources"]?.number.flatMap { Int(exactly: $0) } ?? 1
    }
}

extension Place {
    /// The place with the recent changes to it laid over, in the order they were accepted. Changes to other
    /// places, and changes the release with this `dataVersion` already has, are left out.
    public func withRecentChanges(_ changes: [RecentChange], dataVersion: String) -> Place {
        let release = Timestamp.dataVersion(dataVersion)
        let applying = changes.enumerated().filter { _, change in
            guard change.place == id else { return false }
            guard let release, let inDataAt = change.inDataAt else { return true }
            return inDataAt >= release
        }.sorted { ($0.element.accepted, $0.offset) < ($1.element.accepted, $1.offset) }.map(\.element)
        guard !applying.isEmpty, var record = JSON(record)?.object else { return self }
        var facts = record["facts"]?.object ?? [:]
        var sources = record["fact_sources"]?.object ?? [:]
        var dates = record["fact_dates"]?.object ?? [:]
        for change in applying {
            let name = change.fact.rawValue
            facts[name] = change.value?.json
            sources[name] = change.value == nil ? nil : .string("feedback")
            dates[name] = change.value == nil ? nil : .string(change.accepted)
        }
        record["facts"] = .object(facts)
        record["fact_sources"] = .object(sources)
        record["fact_dates"] = .object(dates)
        return (try? Place(record: Data(JSON.object(record).text.utf8))) ?? self
    }

    /// The unconfirmed values for the place, without any it already has. Ask it of the place with `withRecentChanges` laid over.
    public func unconfirmedValues(in values: [UnconfirmedValue]) -> [UnconfirmedValue] {
        let mine = values.filter { $0.place == id }
        if mine.isEmpty { return [] }
        let facts = JSON(record)?["facts"]
        return mine.filter { facts?[$0.fact.rawValue] != $0.value.json }
    }
}
