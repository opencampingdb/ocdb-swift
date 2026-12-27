import Foundation

/// The words to search places by, held in memory for one release.
///
/// The JavaScript and Kotlin packages rank with the same rules, so an app
/// finds the same places on every platform. Keep the three in step.
struct SearchIndex: Sendable {
    /// One place's words are `words[name..<end]`: its name's, then its Label's
    /// from `label`, then from `other` its kind's label, suburb, nearest town
    /// and state. Each word has a space before it.
    private struct Entry {
        let row: Int64
        let kind: Int32
        let group: Int32
        let lat: Double
        let lon: Double
        let name: Int
        let label: Int
        let other: Int
        let end: Int
    }

    struct Found {
        let row: Int64
        let distanceKm: Double?
        /// Whether it is in the second index searched.
        let isOver: Bool
    }

    /// A second index to search with this one.
    struct Over {
        let index: SearchIndex?
        /// The rows of this one to leave out.
        let without: Set<Int64>
        /// The id of a row of the first or, given true, the second index. Asked for only to order places whose words are all the same.
        let id: (Int64, Bool) -> String
    }

    /// A place all the words lead to.
    private struct Match {
        let rank: Int
        let distance: Double?
        let entry: Entry
        let isOver: Bool
    }

    private var words: [UInt8] = []
    private var entries: [Entry] = []
    private var kinds: [String: Int32] = [:]
    private var groups: [String: Int32] = [:]

    init(reading connection: SQLiteConnection) throws {
        // SQLite finds the few texts wanted in each record: reading every record whole takes many times as long.
        let sql = """
            SELECT rowid, kind, "group", lat, lon, name, json_extract(record, '$.label.text'),
                   json_extract(record, '$.facts.address.suburb'), json_extract(record, '$.facts.locality.name'), json_extract(record, '$.facts.address.state')
            FROM places WHERE CASE typeof(record) WHEN 'text' THEN json_valid(record) ELSE 0 END ORDER BY id
            """
        var kindWords: [String: [UInt8]] = [:]
        _ = try connection.rows(sql) { row in
            guard let id = row.integer(0), let kind = row.text(1), let group = row.text(2), let lat = row.number(3), let lon = row.number(4) else { return }
            let name = words.count
            if let text = row.text(5) { Self.fold(text, into: &words) }
            let label = words.count
            if let text = row.text(6) { Self.fold(text, into: &words) }
            let other = words.count
            if kindWords[kind] == nil {
                var folded: [UInt8] = []
                Self.fold(Kind(rawValue: kind).label, into: &folded)
                kindWords[kind] = folded
            }
            words += kindWords[kind] ?? []
            for column in [7, 8, 9] as [Int32] {
                if let text = row.text(column) { Self.fold(text, into: &words) }
            }
            entries.append(Entry(
                row: Int64(id), kind: Self.number(kind, in: &kinds), group: Self.number(group, in: &groups), lat: lat, lon: lon,
                name: name, label: label, other: other, end: words.count))
        }
    }

    private static func number(_ value: String, in numbers: inout [String: Int32]) -> Int32 {
        if let number = numbers[value] { return number }
        let number = Int32(numbers.count)
        numbers[value] = number
        return number
    }

    /// Every place all the words lead to, best first.
    ///
    /// Each word must start a word of the place. The order is: the whole name,
    /// a name that starts with the text, a name with every word, a Label with
    /// every word, then the rest. Within each, the nearest to `point` comes
    /// first, or without one, by the words of the name.
    func search(_ text: String, near point: Location? = nil, bounds: Bounds? = nil, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, over: Over? = nil) -> [Found] {
        var folded: [UInt8] = []
        Self.fold(text, into: &folded)
        let wanted = Array(Set(folded.split(separator: UInt8(ascii: " ")).map(Array.init)))
        if wanted.isEmpty { return [] }
        func matches(in index: SearchIndex, isOver: Bool) -> [Match] {
            index.matches(wanted, folded, near: point, bounds: bounds, kinds: kinds, groups: groups, without: isOver ? [] : over?.without ?? [], isOver: isOver)
        }
        var found = matches(in: self, isOver: false)
        if let second = over?.index { found += matches(in: second, isOver: true) }

        words.withUnsafeBufferPointer { first in
            (over?.index?.words ?? []).withUnsafeBufferPointer { second in
                found.sort { a, b in
                    if a.rank != b.rank { return a.rank < b.rank }
                    if let near = a.distance, let far = b.distance, near != far { return near < far }
                    let one = (a.isOver ? second : first)[a.entry.name..<a.entry.end]
                    let other = (b.isOver ? second : first)[b.entry.name..<b.entry.end]
                    if !one.elementsEqual(other) { return one.lexicographicallyPrecedes(other) }
                    // Entries are in the order of their ids, so an updated copy answers as a fresh one does.
                    guard let over, a.isOver != b.isOver else { return a.entry.name < b.entry.name }
                    return Laid.isBefore(over.id(a.entry.row, a.isOver), over.id(b.entry.row, b.isOver))
                }
            }
        }
        return found.map { Found(row: $0.entry.row, distanceKm: $0.distance, isOver: $0.isOver) }
    }

    /// Every place of this index all the words lead to, in no order.
    private func matches(
        _ wanted: [[UInt8]], _ folded: [UInt8], near point: Location?, bounds: Bounds?, kinds: Set<Kind>?, groups: Set<PlaceGroup>?, without: Set<Int64>, isOver: Bool
    ) -> [Match] {
        let kinds = kinds.map { Set($0.compactMap { self.kinds[$0.rawValue] }) }
        let groups = groups.map { Set($0.compactMap { self.groups[$0.rawValue] }) }
        return words.withUnsafeBufferPointer { words in
            entries.compactMap { entry in
                if let kinds, !kinds.contains(entry.kind) { return nil }
                if let groups, !groups.contains(entry.group) { return nil }
                if let bounds, !bounds.contains(lat: entry.lat, lon: entry.lon) { return nil }
                guard let rank = Self.rank(entry, wanted, folded, in: words), !without.contains(entry.row) else { return nil }
                return Match(rank: rank, distance: point.map { Geometry.distanceKm($0.lat, $0.lon, entry.lat, entry.lon) }, entry: entry, isOver: isOver)
            }
        }
    }

    private static func rank(_ entry: Entry, _ wanted: [[UInt8]], _ text: [UInt8], in words: UnsafeBufferPointer<UInt8>) -> Int? {
        func hasAll(_ range: Range<Int>) -> Bool { wanted.allSatisfy { starts($0, aWordIn: range, of: words) } }
        guard hasAll(entry.name..<entry.end) else { return nil }
        let name = entry.name..<entry.label
        if hasAll(name) {
            guard name.count >= text.count, (0..<text.count).allSatisfy({ words[name.lowerBound + $0] == text[$0] }) else { return 2 }
            return name.count == text.count ? 0 : 1
        }
        return hasAll(entry.label..<entry.other) ? 3 : 4
    }

    private static func starts(_ word: [UInt8], aWordIn range: Range<Int>, of words: UnsafeBufferPointer<UInt8>) -> Bool {
        guard range.count > word.count else { return false }
        for start in range.lowerBound..<(range.upperBound - word.count) where words[start] == 0x20 {
            var i = 0
            while i < word.count, words[start + 1 + i] == word[i] { i += 1 }
            if i == word.count { return true }
        }
        return false
    }

    /// What people type and sign writers paint for an apostrophe.
    private static let apostrophes: Set<UnicodeScalar> = ["'", "`", "\u{b4}", "\u{2018}", "\u{2019}", "\u{2bb}", "\u{2bc}", "\u{2032}"]

    /// Adds the words of a text, each after a space: lower case, without
    /// accents or apostrophes, and "Mt" as "mount" and "BIG4" as "big 4", which signs and maps write both ways.
    static func fold(_ text: String, into words: inout [UInt8]) {
        var start: Int?
        func end(_ words: inout [UInt8]) {
            if let from = start, words[from...].elementsEqual("mt".utf8) {
                words.removeLast(2)
                words += "mount".utf8
            } else if let from = start, words[from...].elementsEqual("big4".utf8) {
                words.removeLast()
                words += " 4".utf8
            }
            start = nil
        }
        func add(_ byte: UInt8, _ words: inout [UInt8]) {
            if start == nil {
                words.append(0x20)
                start = words.count
            }
            words.append(byte)
        }
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            for byte in text.utf8 {
                switch byte {
                case 0x30...0x39, 0x61...0x7a: add(byte, &words)
                case 0x41...0x5a: add(byte + 0x20, &words)
                case UInt8(ascii: "'"), UInt8(ascii: "`"): break
                default: end(&words)
                }
            }
        } else {
            let text = String(String.UnicodeScalarView(text.unicodeScalars.filter { !apostrophes.contains($0) }))
            for lower in text.decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
                // Whether a sigma ends its word is read in another way on each platform.
                let scalar = lower == "\u{3c2}" ? "\u{3c3}" : lower
                switch scalar.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber:
                    for byte in String(scalar).utf8 { add(byte, &words) }
                case .nonspacingMark, .spacingMark, .enclosingMark: break
                default: end(&words)
                }
            }
        }
        end(&words)
    }
}
