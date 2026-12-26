import OpenCampingDBPlaces

/// A place's street address. It has a `street` or, for a rural address, a named `place` instead.
public struct PlaceAddress: Hashable, Sendable {
    public var unit: String?
    public var houseNumber: String?
    public var street: String?
    /// A named rural place used instead of a street.
    public var place: String?
    public var suburb: String?
    /// The state or territory's abbreviation, such as `NSW`.
    public var state: String?
    /// Four digits.
    public var postcode: String?

    public init(unit: String? = nil, houseNumber: String? = nil, street: String? = nil, place: String? = nil, suburb: String? = nil, state: String? = nil, postcode: String? = nil) {
        self.unit = unit
        self.houseNumber = houseNumber
        self.street = street
        self.place = place
        self.suburb = suburb
        self.state = state
        self.postcode = postcode
    }

    /// The address a release holds, for a form to start from.
    public init(_ address: Facts.Address) {
        self.init(
            unit: address.unit, houseNumber: address.housenumber, street: address.street, place: address.place, suburb: address.suburb, state: address.state?.rawValue,
            postcode: address.postcode)
    }

    /// What is wrong with the address, or empty when it can be sent.
    public var problems: [String] { Validation.addressProblems(json, "address") }

    private static let fields: [(String, WritableKeyPath<Self, String?> & Sendable)] = [
        ("unit", \.unit), ("housenumber", \.houseNumber), ("street", \.street), ("place", \.place), ("suburb", \.suburb), ("state", \.state), ("postcode", \.postcode),
    ]

    var json: JSON { .object(JSONObject(Self.fields.map { ($0.0, self[keyPath: $0.1].map(JSON.string)) })) }

    init(json: JSONObject) {
        self.init()
        for (key, path) in Self.fields { self[keyPath: path] = json[key]?.string }
    }
}

/// A fact's value. Write `true` or `"leashed"` where one is asked for.
public enum FactValue: Hashable, Sendable, ExpressibleByBooleanLiteral, ExpressibleByStringLiteral {
    case bool(Bool)
    case text(String)
    case address(PlaceAddress)

    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(stringLiteral value: String) { self = .text(value) }

    var json: JSON {
        switch self {
        case .bool(let value): .bool(value)
        case .text(let value): .string(value)
        case .address(let value): value.json
        }
    }

    init?(json: JSON) {
        switch json {
        case .bool(let value): self = .bool(value)
        case .string(let value): self = .text(value)
        case .object(let value): self = .address(PlaceAddress(json: value))
        default: return nil
        }
    }
}

/// One fact and its value.
public struct Fact: Hashable, Sendable {
    public var name: FactName
    public var value: FactValue

    public init(_ name: FactName, _ value: FactValue) {
        self.name = name
        self.value = value
    }
}

/// The place a submission is about.
public enum PlaceTarget: Hashable, Sendable {
    /// A place in the release, by its `ocdb_` id.
    case id(String)
    /// A place the traveller has just added, by the `ref` its `addPlace` was given. The submission waits in the
    /// queue until the new place is sent, then goes with its id. If the new place is dropped, so is this.
    case newPlace(ref: String)

    var json: JSON {
        switch self {
        case .id(let id): .string(id)
        case .newPlace(let ref): .object(["newPlace": .string(ref)])
        }
    }
}

/// How a traveller knows what a report says. Never a location.
public enum FirstHand: String, Hashable, Sendable, CaseIterable {
    /// The app saw the phone near the place in the last 30 days.
    case seenNearby = "seen_nearby"
    /// With location off, the traveller answered yes to "Are you at this place now, or were you here in the last month?".
    case saysSo = "says_so"
}

/// Why a place should come down.
public enum RemovalReason: String, Hashable, Sendable, CaseIterable {
    case notThere = "not_there"
    case fake, offensive
    case privateLand = "private_land"
    case duplicate
}

/// Why a contact on a place is reported: it reaches someone else or nobody, or it is spam.
public enum ContactReportReason: String, Hashable, Sendable, CaseIterable {
    case wrong, spam
}

public enum ReviewReportReason: String, Hashable, Sendable, CaseIterable {
    case spamAd = "spam_ad"
    case offensive
    case offTopic = "off_topic"
    case fake
    case personalDetails = "personal_details"
}

public enum PhotoReportReason: String, Hashable, Sendable, CaseIterable {
    case spamAd = "spam_ad"
    case offensive
    case offTopic = "off_topic"
    case notThisPlace = "not_this_place"
    case personalDetails = "personal_details"
    case copyright
    /// Child sexual abuse material, an intimate image shared without consent, or terrorist or violent
    /// extremist material. The photo stops being served at once, and a person decides.
    case illegal
}

/// What a traveller says about a place in the data. Make one with the calls below, such as `.fact(.showers, true)`.
public struct Report: Hashable, Sendable {
    var body: JSONObject
    var location: Location?

    private init(_ kind: String, _ fields: [(String, JSON?)] = [], location: Location? = nil) {
        body = JSONObject([("kind", .string(kind))] + fields)
        self.location = location
    }

    private static func text(_ value: String?) -> JSON? { value.map(JSON.string) }

    /// A fact's value. `source` is a page that shows it, on a `.gov.au` host or the place's own website (`FeedbackLinks.sourceProblem`).
    public static func fact(_ name: FactName, _ value: FactValue, firstHand: FirstHand? = nil, source: String? = nil, note: String? = nil) -> Self {
        Self("fact", [("fact", .string(name.rawValue)), ("value", value.json), ("first_hand", text(firstHand?.rawValue)), ("source", text(source)), ("note", text(note))])
    }

    /// A fact is wrong, and the traveller does not know the right value. For a contact or the address, send `contact` instead.
    public static func doubt(_ name: FactName, firstHand: FirstHand? = nil, note: String? = nil) -> Self {
        Self("doubt", [("fact", .string(name.rawValue)), ("first_hand", text(firstHand?.rawValue)), ("note", text(note))])
    }

    /// Takes a value this install set off the place. A person decides any other. To say someone else's value is wrong, send a `doubt` or `contact`.
    public static func clear(_ name: FactName, note: String? = nil) -> Self { Self("clear", [("fact", .string(name.rawValue)), ("note", text(note))]) }

    /// A contact or the address is wrong or spam.
    public static func contact(_ name: FactName, _ reason: ContactReportReason, note: String? = nil) -> Self {
        Self("contact", [("fact", .string(name.rawValue)), ("reason", .string(reason.rawValue)), ("note", text(note))])
    }

    /// The place has closed. `source` is a public https page that shows it.
    public static func closed(firstHand: FirstHand? = nil, source: String? = nil, note: String? = nil) -> Self {
        Self("closed", [("first_hand", text(firstHand?.rawValue)), ("source", text(source)), ("note", text(note))])
    }

    /// A place the data has as closed is open.
    public static func reopened(firstHand: FirstHand? = nil, note: String? = nil) -> Self {
        Self("reopened", [("first_hand", text(firstHand?.rawValue)), ("note", text(note))])
    }

    /// The place is somewhere else.
    public static func wrongLocation(_ location: Location? = nil, firstHand: FirstHand? = nil, note: String? = nil) -> Self {
        Self("wrong_location", [("first_hand", text(firstHand?.rawValue)), ("note", text(note))], location: location)
    }

    /// A better name. A person checks it.
    public static func name(_ name: String, firstHand: FirstHand? = nil, note: String? = nil) -> Self {
        Self("name", [("value", .string(name)), ("first_hand", text(firstHand?.rawValue)), ("note", text(note))])
    }

    /// A short description, up to 500 characters. A person checks it.
    public static func description(_ description: String, note: String? = nil) -> Self {
        Self("description", [("value", .string(description)), ("note", text(note))])
    }

    /// What the place is. A person checks it.
    public static func kind(_ kind: Kind, firstHand: FirstHand? = nil, note: String? = nil) -> Self {
        Self("kind", [("place_kind", .string(kind.rawValue)), ("first_hand", text(firstHand?.rawValue)), ("note", text(note))])
    }

    /// The place should come down. `source` is a public https page that shows why.
    public static func remove(_ reason: RemovalReason, firstHand: FirstHand? = nil, source: String? = nil, note: String? = nil) -> Self {
        Self("remove", [("reason", .string(reason.rawValue)), ("first_hand", text(firstHand?.rawValue)), ("source", text(source)), ("note", text(note))])
    }

    /// A Wikimedia Commons photo shown for the place is not of it. Hide it for this traveller at once. `file` is as the release's `commons.ndjson.gz` names it.
    public static func commonsMismatch(file: String, note: String? = nil) -> Self {
        Self("commons_mismatch", [("file", .string(file)), ("note", text(note))])
    }

    /// Anything else, up to 2,000 characters.
    public static func other(note: String) -> Self { Self("other", [("note", .string(note))]) }
}

/// A place that is not in the data yet.
public struct NewPlace: Hashable, Sendable {
    public var location: Location
    public var name: String?
    public var kind: Kind?
    public var phone: String?
    public var website: String?
    public var email: String?
    public var address: PlaceAddress?
    /// Up to 500 characters.
    public var description: String?
    /// True when there is a charge, false when free, `"donation"` when payment is by donation.
    public var fee: FactValue?
    /// The traveller's other words, up to 2,000 characters. Never published.
    public var note: String?

    public init(
        at location: Location, name: String? = nil, kind: Kind? = nil, phone: String? = nil, website: String? = nil, email: String? = nil, address: PlaceAddress? = nil,
        description: String? = nil, fee: FactValue? = nil, note: String? = nil
    ) {
        self.location = location
        self.name = name
        self.kind = kind
        self.phone = phone
        self.website = website
        self.email = email
        self.address = address
        self.description = description
        self.fee = fee
        self.note = note
    }

    var json: JSON {
        let contacts = JSONObject([("phone", phone.map(JSON.string)), ("website", website.map(JSON.string)), ("email", email.map(JSON.string))])
        return .object(JSONObject([
            ("kind", .string("new_place")), ("name", name.map(JSON.string)), ("place_kind", kind.map { .string($0.rawValue) }), ("contacts", contacts.isEmpty ? nil : .object(contacts)),
            ("address", address?.json), ("description", description.map(JSON.string)), ("fee", fee?.json), ("note", note.map(JSON.string)),
        ]))
    }
}

/// A traveller's review.
public struct Review: Hashable, Sendable {
    /// 1 to 5.
    public var stars: Int
    /// Up to 2,000 characters. May be empty.
    public var text: String
    /// The month of the visit, `YYYY-MM`.
    public var visited: String
    /// The app saw the phone near the place in the 60 days before. The location itself is never sent.
    public var visitedNearby: Bool

    public init(stars: Int, text: String = "", visited: String, visitedNearby: Bool = false) {
        self.stars = stars
        self.text = text
        self.visited = visited
        self.visitedNearby = visitedNearby
    }

    var json: JSON {
        .object(JSONObject([
            ("stars", .number(Double(stars))), ("text", .string(text)), ("visited", .string(visited)), ("visited_nearby", visitedNearby ? .bool(true) : nil),
        ]))
    }
}

/// Whether a place was still there when the traveller visited.
public struct PlaceCheck: Hashable, Sendable {
    /// The day of the visit in the traveller's own time, `YYYY-MM-DD`.
    public var visited: String
    public var stillThere: Bool
    /// The app saw the phone near the place at the time. The location itself is never sent.
    public var nearby: Bool

    public init(visited: String, stillThere: Bool, nearby: Bool = false) {
        self.visited = visited
        self.stillThere = stillThere
        self.nearby = nearby
    }

    var json: JSON {
        .object(JSONObject([("visited", .string(visited)), ("still_there", .bool(stillThere)), ("nearby", nearby ? .bool(true) : nil)]))
    }
}

// MARK: Owners

/// An owner's contact details. They stay in the private inbox and are never published.
public struct OwnerContact: Hashable, Sendable {
    public var name: String
    public var email: String

    public init(name: String, email: String) {
        self.name = name
        self.email = email
    }

    var json: JSON { .object(["name": .string(name), "email": .string(email)]) }
}

/// A private property, such as a farm stay, as its owner lists it.
public struct OwnerListing: Hashable, Sendable {
    public var location: Location
    public var name: String
    /// Up to 500 characters.
    public var description: String?
    /// Must have a `bookingUrl` or a `phone`.
    public var facts: [Fact]

    public init(at location: Location, name: String, description: String? = nil, facts: [Fact]) {
        self.location = location
        self.name = name
        self.description = description
        self.facts = facts
    }
}

/// What a verified owner changes about their place. Leave out what stays.
public struct OwnerUpdate: Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        /// Ends a temporary closure early.
        case open
        /// Closed until a day, `YYYY-MM-DD`.
        case temporarilyClosed(reopens: String)
    }

    public var facts: [Fact]
    /// Up to 500 characters. An empty one removes it.
    public var description: String?
    public var status: Status?
    /// A person checks a new name.
    public var name: String?
    /// A person checks a new location.
    public var location: Location?

    public init(facts: [Fact] = [], description: String? = nil, status: Status? = nil, name: String? = nil, location: Location? = nil) {
        self.facts = facts
        self.description = description
        self.status = status
        self.name = name
        self.location = location
    }

    var json: JSON {
        var out = JSONObject([("facts", facts.isEmpty ? nil : facts.json), ("description", description.map(JSON.string))])
        switch status {
        case .open: out["status"] = .string("open")
        case .temporarilyClosed(let reopens):
            out["status"] = .string("temporarily_closed")
            out["reopens"] = .string(reopens)
        case nil: break
        }
        out["name"] = name.map(JSON.string)
        out["location"] = location?.json
        return .object(out)
    }
}

/// The answer to an owner's claim or listing.
public struct OwnerClaim: Hashable, Sendable {
    public let id: String
    /// The short code to show on the page at the proof address, such as `OCDB-7KQ2`.
    public let code: String
    /// Proves later changes come from the owner. It is given once, so keep it safe and show it to the owner straight away.
    public let token: String
}

// MARK: JSON

extension JSONObject {
    /// The fields that have a value, in order.
    init(_ fields: [(String, JSON?)]) {
        self.init()
        for (key, value) in fields { if let value { self[key] = value } }
    }
}

extension [Fact] {
    var json: JSON { .object(JSONObject(map { ($0.name.rawValue, $0.value.json) })) }
}

extension Location {
    /// The location as it is sent, to 6 decimal places. Keep this one to match what was sent.
    public var asSent: Location { Location(lat: Validation.coordinate(lat), lon: Validation.coordinate(lon)) }

    var json: JSON { .object(["lat": .number(lat), "lon": .number(lon)]) }
}
