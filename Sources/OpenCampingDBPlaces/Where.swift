import Foundation

/// Which places to answer with. Every filter given must hold.
///
/// `cost`, `dogs`, `has`, `hasNot`, `vehicle`, `roads`, `minNights` and
/// `nearWater` narrow places to stay (the `.overnight` group) only: any other
/// place, such as a dump point, passes them. Ask for the `.overnight` group to
/// get places to stay alone.
///
/// A fact a place does not have is not known, never "no". `cost`, `dogs` and
/// `has` leave such a place out unless `includeUnknown` names them. `hasNot`,
/// `vehicle`, `roads` and `minNights` keep it, so a place they let through may
/// only not say: never show it as suitable or safe because it passed.
///
/// The JavaScript and Kotlin packages filter by the same rules. Keep the three in step.
public struct Where: Hashable, Sendable {
    public enum Cost: Hashable, Sendable {
        /// Free, or by donation.
        case free
        case paid
    }

    public enum Dogs: Hashable, Sendable {
        /// Yes, on a lead, or seasonal with `month` in its months. A seasonal place whose months are not known does not say.
        case allowed
        /// A plain no.
        case notAllowed
    }

    public enum Vehicle: Hashable, Sendable {
        case tent, camperTrailer, caravan, motorhome, bigRig
    }

    public enum Roads: Hashable, Sendable {
        /// Leaves out places that say they need an AWD or 4WD.
        case twoWheelDrive
    }

    /// Water the release has measured to be near a place.
    public struct NearWater: Hashable, Sendable {
        public enum Kind: Hashable, Sendable {
            /// Any of the others, or a place that says it has swimming.
            case any
            /// A beach or bay.
            case beach
            /// A named river, creek or lake.
            case water
            /// A place that says a boat ramp is nearby counts at any distance, and one that says none is does not count for its nearest ramp.
            case boatRamp
        }

        public var kind: Kind
        /// How near, in metres: up to 5,000, or 300 for `.water`, as far as the release measures. It measures bays and
        /// lakes only to 300 m and rivers to 200 m, so past 300 m `.any` finds only more beaches and boat ramps.
        public var withinM: Int

        public init(_ kind: Kind, withinM: Int) {
            self.kind = kind
            self.withinM = withinM
        }
    }

    /// The filters that leave out a place that does not say, and can let it in: see `includeUnknown`.
    public enum UnknownFilter: Hashable, Sendable, CaseIterable {
        case cost, dogs, has
    }

    public var cost: Cost?
    public var dogs: Dogs?
    /// The month `dogs` asks about, 1 to 12. Nil means the device's month now.
    public var month: Int?
    /// Places that say yes to every one of these facts, such as `[.toilets, .showers]`.
    public var has: Set<YesNoFact>
    /// Leaves out places that say yes to any of these facts, such as `[.crocodiles]`. A place that does not say stays.
    public var hasNot: Set<YesNoFact>
    /// Leaves out places that say they do not take this vehicle. A place that says nothing about a camper trailer,
    /// motorhome or big rig is read by what it says about caravans. With `roads`, one for off-road caravans only is left out too, but not for a tent.
    public var vehicle: Vehicle?
    public var roads: Roads?
    /// Leaves out places whose stay limit is shorter than this many nights. A limit of 12 to 24 hours is one night. One that cannot be read counts as not known.
    public var minNights: Int?
    public var nearWater: NearWater?
    /// Only these states and territories, such as `["NSW", "ACT"]`.
    public var states: Set<String>?
    /// Only the places with these ids. An id a place had before a merge finds nothing: pass saved ids through `resolveID` first.
    public var ids: Set<String>?
    /// Leaves out the places with these ids, passed through `resolveID` first as for `ids`.
    public var notIDs: Set<String>
    /// Leaves out places a traveller added, or another source lists, that nobody has found there yet.
    public var confirmedOnly: Bool
    /// Which of these filters also let in places that do not say.
    public var includeUnknown: Set<UnknownFilter>

    /// Whether a filter leaves out places only because they do not say.
    var leavesOutUnknown: Bool {
        (cost != nil && !includeUnknown.contains(.cost)) || (dogs != nil && !includeUnknown.contains(.dogs)) || (!has.isEmpty && !includeUnknown.contains(.has))
    }

    public init(
        cost: Cost? = nil, dogs: Dogs? = nil, month: Int? = nil, has: Set<YesNoFact> = [], hasNot: Set<YesNoFact> = [], vehicle: Vehicle? = nil, roads: Roads? = nil,
        minNights: Int? = nil, nearWater: NearWater? = nil, states: Set<String>? = nil, ids: Set<String>? = nil, notIDs: Set<String> = [], confirmedOnly: Bool = false,
        includeUnknown: Set<UnknownFilter> = []
    ) {
        self.cost = cost
        self.dogs = dogs
        self.month = month
        self.has = has
        self.hasNot = hasNot
        self.vehicle = vehicle
        self.roads = roads
        self.minNights = minNights
        self.nearWater = nearWater
        self.states = states
        self.ids = ids
        self.notIDs = notIDs
        self.confirmedOnly = confirmedOnly
        self.includeUnknown = includeUnknown
    }
}

/// A box on the map, in degrees. When `west` is more than `east`, it crosses longitude 180.
public struct Bounds: Hashable, Sendable {
    public var south: Double
    public var west: Double
    public var north: Double
    public var east: Double

    public init(south: Double, west: Double, north: Double, east: Double) {
        self.south = south
        self.west = west
        self.north = north
        self.east = east
    }

    func contains(lat: Double, lon: Double) -> Bool {
        lat >= south && lat <= north && (west <= east ? lon >= west && lon <= east : lon >= west || lon <= east)
    }

    func check(_ call: String) throws {
        guard (-90...90).contains(south), (-90...90).contains(north), south <= north, (-180...180).contains(west), (-180...180).contains(east) else {
            throw PlacesError.invalidArgument("\(call): bounds must have south and north between -90 and 90, south no more than north, and west and east between -180 and 180")
        }
    }
}

/// A condition on the database's `places` table that holds for the places to answer with, and the values for its `?`.
struct Filter {
    private(set) var conditions: [String] = []
    private(set) var values: [SQLValue] = []

    var sql: String { (conditions + ["1"]).joined(separator: " AND ") }

    /// `call` names the call in the error thrown for a filter that makes no sense.
    init(_ call: String, bounds: Bounds? = nil, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, where filters: Where? = nil, includeClosed: Bool) throws {
        try bounds?.check(call)
        let filters = filters ?? Where()
        let stays = try StayFilter(filters, call).conditions
        if !includeClosed { conditions.append("status <> 'closed'") }
        // With `+`, SQLite looks by position. It would otherwise read every place of the kind, which is quicker only for a tall box.
        let byPosition = bounds.map { $0.north - $0.south < 1 } ?? false ? "+" : ""
        if let kinds { add("\(byPosition)kind IN", kinds.map(\.rawValue)) }
        if let groups { add("\(byPosition)\"group\" IN", groups.map(\.rawValue)) }
        if let bounds {
            conditions.append("lat BETWEEN ? AND ? AND (lon >= ? \(bounds.west <= bounds.east ? "AND" : "OR") lon <= ?)")
            values += [bounds.south, bounds.north, bounds.west, bounds.east].map(SQLValue.real)
        }
        if let ids = filters.ids { add("id IN", Array(ids)) }
        if !filters.notIDs.isEmpty { add("id NOT IN", Array(filters.notIDs)) }
        if let states = filters.states { add("\(byPosition)state IN", Array(states)) }
        if filters.confirmedOnly { conditions.append("coalesce(standing, 'confirmed') = 'confirmed'") }
        // Last, as they are the ones that read the record.
        if !stays.isEmpty { conditions.append("(\"group\" <> 'overnight' OR \(SQL.ifJSON(stays.joined(separator: " AND "))))") }
    }

    /// One JSON value however many there are: SQLite takes only so many `?`.
    private mutating func add(_ condition: String, _ list: [String]) {
        conditions.append("\(condition) (SELECT value FROM json_each(?))")
        values.append(.text(SQL.json(list)))
    }
}

enum SQL {
    /// Whether a record is JSON, which every release's is. Any other would stop the query.
    static let isJSON = "CASE typeof(record) WHEN 'text' THEN json_valid(record) ELSE 0 END"

    /// An expression over a place's record, or 0 for one that is not JSON.
    static func ifJSON(_ expression: String) -> String { "CASE WHEN \(isJSON) THEN (\(expression)) ELSE 0 END" }

    static func fact(_ path: String) -> String { "json_extract(record, '$.facts.\(path)')" }
    static func type(_ path: String) -> String { "json_type(record, '$.facts.\(path)')" }

    static func json(_ list: [String]) -> String {
        // A list of strings can always be encoded.
        String(decoding: (try? JSONEncoder().encode(list)) ?? Data("[]".utf8), as: UTF8.self)
    }

    /// The names of facts go in the SQL, and a later release may have facts this package does not know.
    static func check(_ facts: Set<YesNoFact>, _ call: String) throws {
        guard facts.allSatisfy({ (1...64).contains($0.rawValue.utf8.count) && $0.rawValue.utf8.allSatisfy { (0x61...0x7a).contains($0) || (0x30...0x39).contains($0) || $0 == 0x5f } }) else {
            throw PlacesError.invalidArgument("\(call) must hold names of facts")
        }
    }
}

/// The filters that narrow places to stay, as conditions on a record that is JSON.
private struct StayFilter {
    private(set) var conditions: [String] = []

    init(_ filters: Where, _ call: String) throws {
        try SQL.check(filters.has, "\(call): has")
        try SQL.check(filters.hasNot, "\(call): hasNot")
        let month = filters.month ?? Calendar(identifier: .gregorian).component(.month, from: Date())
        guard (1...12).contains(month) else { throw PlacesError.invalidArgument("\(call): month must be from 1 to 12") }
        if let nights = filters.minNights, nights < 0 { throw PlacesError.invalidArgument("\(call): minNights must be 0 or more") }
        if let water = filters.nearWater {
            let most = water.kind == .water ? 300 : 5000
            guard (0...most).contains(water.withinM) else {
                throw PlacesError.invalidArgument("\(call): nearWater.withinM must be from 0 to \(most), as far as the release measures")
            }
        }

        /// A condition that is NULL when the place does not say.
        func add(_ answer: String, _ filter: Where.UnknownFilter) {
            conditions.append("coalesce(\(answer), \(filters.includeUnknown.contains(filter) ? 1 : 0))")
        }
        switch filters.cost {
        case .free: add("(\(SQL.type("fee")) = 'false' OR \(SQL.fact("fee")) = 'donation')", .cost)
        case .paid: add(Self.isTrue("fee"), .cost)
        case nil: break
        }
        if let dogs = filters.dogs {
            let inMonth = Self.inMonths(month)
            let pets = SQL.fact("pets")
            add(
                dogs == .allowed
                    ? "CASE \(pets) WHEN 'seasonal' THEN \(inMonth) ELSE \(pets) IN ('yes', 'leashed') END"
                    : "CASE \(pets) WHEN 'seasonal' THEN (\(inMonth)) * 0 ELSE \(pets) IN ('no') END", .dogs)
        }
        for fact in filters.has.map(\.rawValue).sorted() { add(Self.isTrue(fact), .has) }
        for fact in filters.hasNot.map(\.rawValue).sorted() { conditions.append("\(SQL.type(fact)) IS NOT 'true'") }
        let easyRoads = filters.roads == .twoWheelDrive
        if let vehicle = filters.vehicle {
            // A value of its own for false, which json_extract gives as the number 0: a blob, which no JSON holds.
            let takes = Self.facts(for: vehicle).map { "CASE \(SQL.type($0)) WHEN 'false' THEN x'00' ELSE \(SQL.fact($0)) END" }
            conditions.append("coalesce(\(takes.joined(separator: ", ")), '') NOT IN (\(easyRoads ? "x'00', 'offroad'" : "x'00'"))")
        }
        if easyRoads { conditions.append("coalesce(\(SQL.fact("access")), '') NOT IN ('4wd', 'awd')") }
        if let nights = filters.minNights { conditions.append("coalesce(\(Self.nights), 9e999) >= \(nights)") }
        if let water = filters.nearWater { conditions.append(Self.near(water)) }
    }

    /// Whether a fact is JSON true, or NULL when it has no value.
    private static func isTrue(_ fact: String) -> String { "nullif(\(SQL.type(fact)), 'null') = 'true'" }

    /// The facts that say whether a place takes a vehicle, the first with a value counting.
    private static func facts(for vehicle: Where.Vehicle) -> [String] {
        switch vehicle {
        // coalesce takes two values or more.
        case .tent: ["tents", "tents"]
        case .camperTrailer: ["camper_trailers", "caravans"]
        case .caravan: ["caravans", "caravans"]
        case .motorhome: ["motorhomes", "caravans"]
        case .bigRig: ["big_rigs", "caravans"]
        }
    }

    /// 1 or 0 for whether `month` is in the place's dog months, or NULL when they cannot be read.
    private static func inMonths(_ month: Int) -> String {
        let text = "lower(replace(\(SQL.fact("pets_months")), ' ', ''))"
        // The full stop keeps letters of two months from reading as one.
        func number(at start: Int) -> String {
            "((nullif(instr('jan.feb.mar.apr.may.jun.jul.aug.sep.oct.nov.dec.', substr(\(text), \(start), 3) || '.'), 0) + 3) / 4)"
        }
        let (first, last) = (number(at: 1), number(at: 5))
        return """
            CASE WHEN \(text) GLOB '[a-z][a-z][a-z]' THEN \(first) = \(month)
            WHEN \(text) GLOB '[a-z][a-z][a-z]-[a-z][a-z][a-z]' THEN
              CASE WHEN \(first) <= \(last) THEN \(month) BETWEEN \(first) AND \(last)
                   WHEN \(first) > \(last) THEN \(month) >= \(first) OR \(month) <= \(last) END
            END
            """
    }

    /// The stay limit in nights, or NULL when there is none that can be read.
    private static let nights: String = {
        let text = SQL.fact("max_stay")
        let count = "CAST(\(text) AS INTEGER)"
        let unit = "ltrim(\(text), '0123456789')"
        return """
            CASE WHEN \(SQL.type("max_stay")) IS NOT 'text' THEN NULL
            WHEN \(text) = 'overnight' THEN 1
            WHEN length(\(text)) NOT BETWEEN 2 AND 7 OR \(count) = 0 THEN NULL
            WHEN \(unit) = 'h' THEN CASE WHEN \(count) BETWEEN 12 AND 23 THEN 1 ELSE \(count) / 24.0 END
            WHEN \(unit) = 'd' THEN \(count)
            WHEN \(unit) = 'w' THEN \(count) * 7 END
            """
    }()

    private static func near(_ water: Where.NearWater) -> String {
        func within(_ fact: String, types: String? = nil) -> String {
            let distance = "\(fact).distance_m"
            let ofType = types.map { " AND \(SQL.fact("\(fact).type")) IN (\($0))" } ?? ""
            return "coalesce(\(SQL.type(distance)) IN ('integer', 'real') AND \(SQL.fact(distance)) <= \(water.withinM)\(ofType), 0)"
        }
        let beach = "(\(within("nearest_beach")) OR \(within("nearest_feature", types: "'beach', 'bay'")))"
        let named = "(\(within("nearest_waterway")) OR \(within("nearest_feature", types: "'water'")))"
        let stated = SQL.type("boat_ramp_nearby")
        let ramp = "(\(stated) IS 'true' OR (\(stated) IS NOT 'false' AND \(within("nearest_boat_ramp"))))"
        return switch water.kind {
        case .beach: beach
        case .water: named
        case .boatRamp: ramp
        case .any: "(\(SQL.type("swimming")) IS 'true' OR \(beach) OR \(named) OR \(ramp))"
        }
    }
}
