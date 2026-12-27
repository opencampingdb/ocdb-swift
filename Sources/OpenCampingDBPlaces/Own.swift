import Foundation

/// A JSON value, for the fields of a place that an app gives. Write it as a Swift literal: `["fee": nil, "toilets": true]`.
public enum JSONValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(Dictionary(elements, uniquingKeysWith: { $1 })) }
}

/// Any name of a field.
private struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension JSONValue: Codable {
    public init(from decoder: any Decoder) throws {
        // `setOwn` takes none as deep, and a decoder that goes much deeper can run out of stack.
        guard decoder.codingPath.count < 2 * Self.deepest else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "it is nested too deep"))
        }
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else if let bool = try? value.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? value.decode(Double.self) {
            self = .number(number)
        } else if var list = try? decoder.unkeyedContainer() {
            var array: [JSONValue] = []
            while !list.isAtEnd { array.append(try list.decode(JSONValue.self)) }
            self = .array(array)
        } else {
            let fields = try decoder.container(keyedBy: AnyKey.self)
            self = .object(Dictionary(try fields.allKeys.map { ($0.stringValue, try fields.decode(JSONValue.self, forKey: $0)) }, uniquingKeysWith: { $1 }))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let bool): try container.encode(bool)
        case .number(let number): try container.encode(number)
        case .string(let string): try container.encode(string)
        case .array(let array): try container.encode(array)
        case .object(let object): try container.encode(object)
        }
    }
}

extension JSONValue {
    /// Levels of arrays and objects in a field: more than any record has, and few enough for every reader of JSON.
    fileprivate static let deepest = 64

    /// What JSONSerialization read.
    fileprivate init(_ any: Any) {
        switch any {
        case let string as String: self = .string(string)
        // What it read as true or false has the type of a C char, and no number has.
        case let number as NSNumber: self = String(cString: number.objCType) == "c" ? .bool(number.boolValue) : .number(number.doubleValue)
        case let array as [Any]: self = .array(array.map(JSONValue.init))
        case let object as [String: Any]: self = .object(object.mapValues(JSONValue.init))
        default: self = .null
        }
    }

    /// Adds the value as JSON, an object's keys in order. JSONSerialization does the same many times slower on some systems.
    fileprivate func write(to out: inout [UInt8]) {
        switch self {
        case .null: out += "null".utf8
        case .bool(let bool): out += (bool ? "true" : "false").utf8
        // Whole, or SQLite would read it as a decimal number.
        case .number(let number): out += (Int(exactly: number)?.description ?? number.description).utf8
        case .string(let string): Self.write(string, to: &out)
        case .array(let array):
            out.append(UInt8(ascii: "["))
            for (i, value) in array.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                value.write(to: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .object(let object):
            out.append(UInt8(ascii: "{"))
            for (i, (name, value)) in object.sorted(by: { $0.key < $1.key }).enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                Self.write(name, to: &out)
                out.append(UInt8(ascii: ":"))
                value.write(to: &out)
            }
            out.append(UInt8(ascii: "}"))
        }
    }

    private static func write(_ string: String, to out: inout [UInt8]) {
        let hex = Array("0123456789abcdef".utf8)
        out.append(UInt8(ascii: "\""))
        for byte in string.utf8 {
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"): out += [UInt8(ascii: "\\"), byte]
            case 0..<0x20: out += "\\u00".utf8 + [hex[Int(byte >> 4)], hex[Int(byte & 15)]]
            default: out.append(byte)
            }
        }
        out.append(UInt8(ascii: "\""))
    }

    fileprivate var isFinite: Bool {
        switch self {
        case .number(let number): number.isFinite
        case .array(let array): array.allSatisfy(\.isFinite)
        case .object(let object): object.values.allSatisfy(\.isFinite)
        default: true
        }
    }

    fileprivate func isTooDeep(_ left: Int = deepest) -> Bool {
        switch self {
        case .array(let array): left == 0 || array.contains { $0.isTooDeep(left - 1) }
        case .object(let object): left == 0 || object.values.contains { $0.isTooDeep(left - 1) }
        default: false
        }
    }
}

/// A place of the app's own, laid beside the release's: see `Places.setOwn`.
public struct OwnPlace: Hashable, Sendable {
    /// 1 to 200 letters, digits or signs, with no spaces, such as `local_1`. Never reuse one.
    public var id: String
    public var kind: Kind
    public var location: Location
    public var name: String?
    /// The facts, by their names in the release, such as `["drinking_water": true]`.
    public var facts: [String: JSONValue]
    /// Any other field of a place's record, by its name in the release, such as `description`, `status` or `state`. A
    /// `kind` this package does not know needs a `group` here.
    public var fields: [String: JSONValue]

    public init(id: String, kind: Kind, location: Location, name: String? = nil, facts: [String: JSONValue] = [:], fields: [String: JSONValue] = [:]) {
        self.id = id
        self.kind = kind
        self.location = location
        self.name = name
        self.facts = facts
        self.fields = fields
    }
}

/// A change of the app's own to one place, of the release or its own: see `Places.setOwn`.
public struct PlaceEdit: Hashable, Sendable {
    /// The place's id. One it had before a merge will do, and so will one that `links` leads to it.
    public var id: String
    /// True leaves the place out of every read, `get` included, as if there were no such place. Nil says nothing.
    public var isHidden: Bool?
    /// The fields of the place's record to change, by their names in the release.
    ///
    /// `facts`, `fact_sources` and `fact_dates` change only the entries they name. Any other field is replaced whole.
    /// `nil` takes a fact or a field off. A changed fact, `name`, `location`, `status` or `description` gets the source
    /// `feedback` and no date, unless `fact_sources` and `fact_dates` say otherwise. A `kind` this package does not know
    /// needs a `group` too.
    public var changes: [String: JSONValue]

    public init(id: String, isHidden: Bool? = nil, changes: [String: JSONValue] = [:]) {
        self.id = id
        self.isHidden = isHidden
        self.changes = changes
    }
}

/// What an app lays over the release. The app keeps it, as the package holds it only in memory: see `Places.setOwn`.
///
/// As JSON it is what the JavaScript and Kotlin packages take: `{"places": [{"id", "kind", "location", ...}],
/// "edits": [{"id", "hidden", "changes"}], "links": {}}`, with any part left out. A name they do not know is an error.
public struct OwnData: Hashable, Sendable {
    /// Places the release does not have. One is left out once the release has its id, or the id `links` gives for it.
    public var places: [OwnPlace]
    /// Changes, in order: of two to the same field the later counts. One to a place there is not is kept, as a later release may have it.
    public var edits: [PlaceEdit]
    /// The ids that other ids now stand for, such as `["local_1": "ocdb_..."]` once a place the app sent has its id.
    public var links: [String: String]

    public init(places: [OwnPlace] = [], edits: [PlaceEdit] = [], links: [String: String] = [:]) {
        self.places = places
        self.edits = edits
        self.links = links
    }
}

extension OwnPlace: Codable {
    public init(from decoder: any Decoder) throws {
        var fields = Parts(try decoder.singleValueContainer().decode([String: JSONValue].self), decoder)
        guard case .object(let at) = fields.take("location"), case .number(let lat) = at["lat"], case .number(let lon) = at["lon"] else { throw fields.wrong("location must have a lat and a lon") }
        (id, kind, location) = (try fields.text("id"), Kind(rawValue: try fields.text("kind")), Location(lat: lat, lon: lon))
        name = fields.has("name") ? try fields.text("name") : nil
        _ = fields.take("name")
        facts = try fields.object("facts")
        self.fields = fields.left
    }

    public func encode(to encoder: any Encoder) throws {
        var all = fields
        (all["id"], all["kind"]) = (.string(id), .string(kind.rawValue))
        all["location"] = .object(["lat": .number(location.lat), "lon": .number(location.lon)])
        all["name"] = name.map(JSONValue.string)
        all["facts"] = facts.isEmpty ? .none as JSONValue? : .object(facts)
        try all.encode(to: encoder)
    }
}

extension PlaceEdit: Codable {
    public init(from decoder: any Decoder) throws {
        var fields = Parts(try decoder.singleValueContainer().decode([String: JSONValue].self), decoder)
        id = try fields.text("id")
        switch fields.take("hidden") {
        case nil: isHidden = nil
        case .bool(let bool): isHidden = bool
        default: throw fields.wrong("hidden must be true or false")
        }
        changes = try fields.object("changes")
        try fields.end()
    }

    public func encode(to encoder: any Encoder) throws {
        var all: [String: JSONValue] = ["id": .string(id)]
        all["hidden"] = isHidden.map(JSONValue.bool)
        all["changes"] = changes.isEmpty ? .none as JSONValue? : .object(changes)
        try all.encode(to: encoder)
    }
}

extension OwnData: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable { case places, edits, links }

    public init(from decoder: any Decoder) throws {
        for key in try decoder.container(keyedBy: AnyKey.self).allKeys where CodingKeys(stringValue: key.stringValue) == nil {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "\(key.stringValue) is not a part of own data"))
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        places = try values.decodeIfPresent([OwnPlace].self, forKey: .places) ?? []
        edits = try values.decodeIfPresent([PlaceEdit].self, forKey: .edits) ?? []
        links = try values.decodeIfPresent([String: String].self, forKey: .links) ?? [:]
    }
}

/// The fields of an object while they are read, each taken once.
private struct Parts {
    private(set) var left: [String: JSONValue]
    private let path: [any CodingKey]

    init(_ fields: [String: JSONValue], _ decoder: any Decoder) { (left, path) = (fields, decoder.codingPath) }

    func has(_ name: String) -> Bool { left[name] != nil && left[name] != .null }

    mutating func take(_ name: String) -> JSONValue? { left.removeValue(forKey: name) }

    mutating func text(_ name: String) throws -> String {
        guard case .string(let text) = take(name) else { throw wrong("\(name) must be a text") }
        return text
    }

    mutating func object(_ name: String) throws -> [String: JSONValue] {
        switch take(name) {
        case nil: return [:]
        case .object(let object): return object
        default: throw wrong("\(name) must be an object")
        }
    }

    func end() throws {
        if let name = left.keys.min() { throw wrong("\(name) is not a part of this") }
    }

    func wrong(_ what: String) -> DecodingError { .dataCorrupted(.init(codingPath: path, debugDescription: what)) }
}

/// Own data once checked.
///
/// The JavaScript and Kotlin packages lay it by the same rules. Keep the three in step.
final class CheckedOwn: Sendable {
    /// By id, as the changes that make each from a blank record.
    let places: [String: [String: JSONValue]]
    let edits: [PlaceEdit]
    let links: [String: String]
    /// When it was laid, for the `updated` of places given without one.
    let at: String

    static let none = CheckedOwn()
    private init() { (places, edits, links, at) = ([:], [], [:], "") }

    var isEmpty: Bool { places.isEmpty && edits.isEmpty && links.isEmpty }
    /// The ids of a release this may touch.
    var ids: Set<String> { Set(places.keys).union(edits.map(\.id)).union(links.keys).union(links.values) }

    init(_ own: OwnData) throws {
        var places: [String: [String: JSONValue]] = [:]
        for (i, place) in own.places.enumerated() {
            let at = "places[\(i)]"
            guard (1...200).contains(place.id.utf8.count), place.id.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else {
                throw Self.bad("\(at).id must be 1 to 200 letters, digits or signs with no spaces")
            }
            for field in ["id", "kind", "location", "name", "facts"] where place.fields[field] != nil { throw Self.bad("\(at).fields must not hold \(field), which has a place of its own") }
            var changes = place.fields
            changes["kind"] = .string(place.kind.rawValue)
            changes["location"] = .object(["lat": .number(place.location.lat), "lon": .number(place.location.lon)])
            if let name = place.name { changes["name"] = .string(name) }
            changes["facts"] = .object(place.facts)
            places[place.id] = try Self.check(changes, at)
        }
        self.places = places
        edits = try own.edits.enumerated().map { i, edit in
            var edit = edit
            edit.changes = try Self.check(edit.changes, "edits[\(i)].changes")
            return edit
        }
        links = own.links
        at = ISO8601DateFormatter().string(from: Date())
    }

    private static func bad(_ what: String) -> PlacesError { .invalidArgument("setOwn: \(what)") }

    /// Checks what every record must hold, and fills in the group of a new kind.
    private static func check(_ changes: [String: JSONValue], _ at: String) throws -> [String: JSONValue] {
        if changes["id"] != nil { throw bad("\(at).id cannot be changed") }
        // Before anything else goes through them, as going too deep would run out of stack.
        guard !changes.values.contains(where: { $0.isTooDeep() }) else { throw bad("\(at) holds arrays or objects more than \(JSONValue.deepest) deep") }
        for name in ["kind", "group", "status", "updated"] {
            guard let value = changes[name] else { continue }
            guard case .string(let text) = value, !text.isEmpty else { throw bad("\(at).\(name) must be a text") }
        }
        for name in ["name", "state", "standing"] {
            switch changes[name] {
            case nil, .null, .string: break
            default: throw bad("\(at).\(name) must be a text or null")
            }
        }
        for name in ["facts", "fact_sources", "fact_dates"] {
            guard let value = changes[name] else { continue }
            guard case .object(let entries) = value else { throw bad("\(at).\(name) must be an object") }
            if name == "facts" { continue }
            for case let entry in entries.values {
                switch entry {
                case .null, .string: break
                default: throw bad("\(at).\(name) must hold texts")
                }
            }
        }
        if let location = changes["location"] {
            guard case .object(let point) = location, case .number(let lat) = point["lat"], case .number(let lon) = point["lon"], (-90...90).contains(lat), (-180...180).contains(lon) else {
                throw bad("\(at).location must have a lat between -90 and 90 and a lon between -180 and 180")
            }
        }
        guard changes.values.allSatisfy(\.isFinite) else { throw bad("\(at) holds a number JSON cannot") }
        guard case .string(let kind) = changes["kind"], changes["group"] == nil else { return changes }
        guard let group = Kind(rawValue: kind).group else { throw bad("\(at) must have a group, as this package does not know the kind \(kind)") }
        return changes.merging(["group": .string(group.rawValue)]) { $1 }
    }
}

/// A database of places to read, less those a condition leaves out.
struct Shelf {
    let connection: SQLiteConnection
    /// Goes before a filter's own condition.
    var without = ""
    var values: [SQLValue] = []
}

/// Own data laid over one release: the release's places to leave out, and the places to read beside the others.
///
/// Those are in a small database of their own, laid out as the release's, so each query reads both alike.
final class Laid: Sendable {
    let own: CheckedOwn
    /// The places of the release that are hidden or changed, by id, and by their rows.
    let replaced: Set<String>
    let replacedRows: Set<Int64>
    /// The ids of the app's own places and the changed ones.
    let ids: Set<String>
    /// The database of those places, nil when there are none.
    let connection: SQLiteConnection?
    private let hidden: Set<String>
    /// Where ids lead that the release does not know.
    private let leads: [String: String]
    private let index = Locked<SearchIndex?>(nil)

    /// Reads what own data touches of a release, and lays it.
    init(_ own: CheckedOwn, over release: SQLiteConnection) throws {
        self.own = own
        let touched = try own.isEmpty ? Touched() : Touched(own.ids, in: release)

        /// The id of the place an id leads to, hidden or not. A place of the release comes first, then what a link leads
        /// to, then an own place: the last on the way, or the first by id of a ring.
        func lead(_ id: String, throughMerges: Bool = true) -> String? {
            var way: [String] = []
            var seen: Set<String> = []
            var next: String? = id
            while let at = next, seen.insert(at).inserted {
                if touched.places[at] != nil { return at }
                if let into = touched.merged[at] { return throughMerges ? into : nil }
                way.append(at)
                next = own.links[at]
            }
            if let next, let start = way.firstIndex(of: next), let first = way[start...].filter({ own.places[$0] != nil }).min(by: Self.isBefore) { return first }
            return way.last { own.places[$0] != nil }
        }

        // Records are slow to read, so only those that change are.
        let released = try Touched.records(Set(own.edits.compactMap { $0.changes.isEmpty ? nil : lead($0.id) }.filter { touched.places[$0] != nil }), in: release)
        var records: [String: Record] = [:]
        var hidden: Set<String> = []
        for (id, changes) in own.places where touched.places[id] == nil && lead(id) == id {
            let blank: JSONFields = ["id": .string(id), "name": .null, "osm": .null, "status": "open", "rating": .null, "updated": .string(own.at)]
            records[id] = Record(fields: blank).changed(by: changes)
        }
        for edit in own.edits {
            // Hiding a place says nothing about the one it was merged into.
            if let isHidden = edit.isHidden, let id = lead(edit.id, throughMerges: false) {
                if isHidden { hidden.insert(id) } else { hidden.remove(id) }
            }
            guard !edit.changes.isEmpty, let id = lead(edit.id), let record = records[id] ?? released[id] else { continue }
            records[id] = record.changed(by: edit.changes)
        }
        for id in hidden { records[id] = nil }
        replaced = hidden.union(records.keys).filter { touched.places[$0] != nil }
        replacedRows = Set(replaced.compactMap { touched.places[$0] })
        ids = Set(records.keys)
        self.hidden = hidden
        var leads: [String: String] = [:]
        for id in Set(own.links.keys).union(own.places.keys) where touched.places[id] == nil && touched.merged[id] == nil { leads[id] = lead(id) }
        self.leads = leads
        connection = try records.isEmpty ? nil : Self.database(of: records)
    }

    /// Ids in the order SQLite has them.
    static func isBefore(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

    private static func database(of records: [String: Record]) throws -> SQLiteConnection {
        let connection = try SQLiteConnection(path: ":memory:", readOnly: false)
        try connection.exclusively { session in
            // As much of the release's table as the queries read.
            try session.run("""
                CREATE TABLE places (id TEXT PRIMARY KEY NOT NULL, name TEXT, kind TEXT NOT NULL, "group" TEXT NOT NULL, lat REAL NOT NULL, lon REAL NOT NULL,
                status TEXT NOT NULL, state TEXT, standing TEXT, record TEXT NOT NULL)
                """)
            try session.run("CREATE INDEX places_lat_lon ON places (lat, lon)")
            try session.run("BEGIN")
            let insert = try session.prepare("INSERT INTO places VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
            defer { insert.finalize() }
            for (id, record) in records {
                func text(_ name: String) -> SQLValue { if case .string(let text) = record.fields[name] { .text(text) } else { .null } }
                let location = record.part("location")
                func degrees(_ name: String) -> SQLValue { if case .number(let number) = location[name] { .real(number) } else { .null } }
                var json: [UInt8] = []
                JSONValue.object(record.fields).write(to: &json)
                _ = try insert.run([
                    .text(id), text("name"), text("kind"), text("group"), degrees("lat"), degrees("lon"), text("status"), record.state.map(SQLValue.text) ?? .null, text("standing"), .text(json),
                ])
            }
            try session.run("COMMIT")
        }
        return connection
    }

    /// Where an id leads that the release does not know, or the id itself.
    func follow(_ id: String) -> String { leads[id] ?? id }

    func isHidden(_ id: String) -> Bool { hidden.contains(id) }

    /// The words of the places. A second caller waits for the first.
    func searchIndex() throws -> SearchIndex? {
        guard let connection else { return nil }
        return try index.withLock { index in
            if let index { return index }
            let read = try SearchIndex(reading: connection)
            index = read
            return read
        }
    }
}

private typealias JSONFields = [String: JSONValue]

/// What of a release own data touches.
private struct Touched {
    /// The rows of the release's places with the ids asked for or merged into.
    var places: [String: Int64] = [:]
    /// For each id asked for that was merged, the id of the place it became.
    var merged: [String: String] = [:]

    init() {}

    init(_ ids: Set<String>, in release: SQLiteConnection) throws {
        _ = try release.rows("SELECT m.id, m.merged_into FROM merged m JOIN places p ON p.id = m.merged_into WHERE m.id IN (SELECT value FROM json_each(?))", [.text(SQL.json(Array(ids)))]) {
            if let id = $0.text(0), let into = $0.text(1) { merged[id] = into }
        }
        _ = try release.rows("SELECT id, rowid FROM places WHERE id IN (SELECT value FROM json_each(?))", [.text(SQL.json(Array(ids.union(merged.values))))]) { row in
            if let id = row.text(0), let number = row.integer(1) { places[id] = Int64(number) }
        }
    }

    /// The records of places of a release by id, less any the package cannot read, which is left as it is.
    static func records(_ ids: Set<String>, in release: SQLiteConnection) throws -> [String: Record] {
        if ids.isEmpty { return [:] }
        var records: [String: Record] = [:]
        _ = try release.rows("SELECT id, state, record FROM places WHERE id IN (SELECT value FROM json_each(?))", [.text(SQL.json(Array(ids)))]) { row in
            guard let id = row.text(0), let json = row.data(2).flatMap({ try? JSONSerialization.jsonObject(with: $0) }), case .object(let fields) = JSONValue(json) else { return }
            let record = Record(fields: fields, state: fields["state"].flatMap { if case .string(let state) = $0 { state } else { nil } } ?? row.text(1))
            if record.isPlace { records[id] = record }
        }
        return records
    }
}

/// A place's record while changes are laid over it.
private struct Record {
    var fields: JSONFields
    /// The state the filters read, which most releases have beside the record and not in it.
    var state: String?

    /// The fields outside `facts` that `fact_sources` can name.
    private static let sourced: Set<String> = ["name", "location", "status", "description"]
    /// The fields every record has, null where there is nothing.
    private static let nullable: Set<String> = ["name", "osm", "rating"]

    /// The entries of a field that holds an object.
    func part(_ name: String) -> JSONFields { if case .object(let part) = fields[name] { part } else { [:] } }

    /// Whether it has what `Place` cannot do without, which is far quicker to tell than by reading one.
    var isPlace: Bool {
        let location = part("location")
        guard case .object = fields["facts"], case .number = location["lat"], case .number = location["lon"] else { return false }
        return ["id", "kind", "group", "status", "updated"].allSatisfy { if case .string = fields[$0] { true } else { false } }
    }

    func changed(by changes: [String: JSONValue]) -> Record {
        var out = self
        var (facts, sources, dates, rules) = (part("facts"), part("fact_sources"), part("fact_dates"), part("fact_rules"))
        /// What said where the old value came from does not hold for the new one.
        func from(_ name: String, _ value: JSONValue) {
            sources[name] = value == .null ? .none as JSONValue? : "feedback"
            dates[name] = nil
            rules[name] = nil
        }
        func lay(_ entries: JSONValue?, over part: inout JSONFields) {
            guard case .object(let entries) = entries else { return }
            for (name, value) in entries { part[name] = value == .null ? .none as JSONValue? : value }
        }
        for (name, value) in changes where !["facts", "fact_sources", "fact_dates"].contains(name) {
            out.fields[name] = value == .null && !Self.nullable.contains(name) ? .none as JSONValue? : value
            if name == "state" { if case .string(let state) = value { out.state = state } else { out.state = nil } }
            if Self.sourced.contains(name) { from(name, value) }
        }
        lay(changes["facts"], over: &facts)
        if case .object(let entries) = changes["facts"] { for (name, value) in entries { from(name, value) } }
        lay(changes["fact_sources"], over: &sources)
        lay(changes["fact_dates"], over: &dates)
        out.fields["facts"] = .object(facts)
        out.fields["fact_sources"] = .object(sources)
        if fields["fact_dates"] != nil || !dates.isEmpty { out.fields["fact_dates"] = .object(dates) }
        if changes["fact_rules"] == nil, fields["fact_rules"] != nil || !rules.isEmpty { out.fields["fact_rules"] = .object(rules) }
        return out
    }
}
