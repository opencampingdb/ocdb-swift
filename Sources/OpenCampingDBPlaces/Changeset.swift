import Foundation

/// Applies the changesets a release publishes, which are in the format of
/// SQLite's session extension (https://www.sqlite.org/sessionintro.html).
///
/// The SQLite in iOS and macOS does not offer that extension to apps, so this
/// reads the format and makes each change with a plain statement. It is as
/// strict as the extension with every conflict aborting: each change must find
/// the row it was made from, exactly as it was.
enum Changeset {
    struct Malformed: Error, CustomStringConvertible {
        let description: String
    }

    /// Applies changesets in order, in one transaction. When it throws, nothing was changed.
    static func apply(_ files: [URL], to connection: SQLiteConnection) throws {
        try connection.exclusively { session in
            try session.run("BEGIN IMMEDIATE")
            do {
                for file in files {
                    var applier = Applier(session: session, reader: Reader(bytes: [UInt8](try Data(contentsOf: file, options: .mappedIfSafe))))
                    defer { applier.finish() }
                    try applier.run()
                }
                try session.run("COMMIT")
            } catch {
                _ = try? session.run("ROLLBACK")
                throw error
            }
        }
    }

    private static func quoted(_ name: String) -> String { "\"\(name.replacingOccurrences(of: "\"", with: "\"\""))\"" }

    /// A table a changeset changes.
    private struct Table {
        let name: String
        let columns: [String]
        let isKey: [Bool]

        /// The condition that finds the one row a change was made from, over the columns it gives.
        func matching(_ given: [Int]) -> String {
            given.map { "\(quoted(columns[$0])) \(isKey[$0] ? "=" : "IS") ?" }.joined(separator: " AND ")
        }
    }

    private struct Applier {
        let session: SQLiteSession
        var reader: Reader
        private var table: Table?
        /// Statements by their SQL, as a changeset makes few kinds of change many times.
        private var statements: [String: SQLiteStatement] = [:]

        init(session: SQLiteSession, reader: Reader) {
            self.session = session
            self.reader = reader
        }

        func finish() { statements.values.forEach { $0.finalize() } }

        mutating func run() throws {
            while !reader.isAtEnd {
                let operation = try reader.byte()
                if operation == UInt8(ascii: "T") {
                    table = try readTable()
                    continue
                }
                guard let table else { throw Malformed(description: "the changeset starts with no table") }
                _ = try reader.byte() // Whether a trigger or foreign key made the change, which does not matter here.
                switch operation {
                case 18: try insert(into: table)
                case 9: try delete(from: table)
                case 23: try update(table)
                default: throw Malformed(description: "the changeset has an unknown operation \(operation)")
                }
            }
        }

        private mutating func readTable() throws -> Table {
            let count = try reader.length()
            let keys = try reader.bytes(count).map { $0 != 0 }
            let name = try reader.name()
            let info = try session.prepare("SELECT name, pk FROM pragma_table_info(?) ORDER BY cid")
            defer { info.finalize() }
            let columns = try info.rows([.text(name)]) { (name: $0.text(0) ?? "", isKey: ($0.integer(1) ?? 0) > 0) }
            guard !columns.isEmpty, !name.lowercased().hasPrefix("sqlite_") else { throw Malformed(description: "the changeset changes a table the database does not have") }
            guard columns.map(\.isKey) == keys, keys.contains(true) else { throw Malformed(description: "the changeset's table \(name) has other columns") }
            return Table(name: name, columns: columns.map(\.name), isKey: keys)
        }

        private mutating func insert(into table: Table) throws {
            let values = try reader.values(table.columns.count).map { value in
                guard let value else { throw Malformed(description: "an insert into \(table.name) lacks a value") }
                return value
            }
            // SQLite would make up a number for a null INTEGER PRIMARY KEY.
            for (value, isKey) in zip(values, table.isKey) where isKey {
                if case .null = value { throw Malformed(description: "an insert into \(table.name) has a null key") }
            }
            let places = Array(repeating: "?", count: values.count).joined(separator: ", ")
            try change("INSERT INTO \(quoted(table.name)) (\(table.columns.map(quoted).joined(separator: ", "))) VALUES (\(places))", values, in: table)
        }

        private mutating func delete(from table: Table) throws {
            let old = try reader.values(table.columns.count)
            guard old.allSatisfy({ $0 != nil }) else { throw Malformed(description: "a delete from \(table.name) lacks a value") }
            try change("DELETE FROM \(quoted(table.name)) WHERE \(table.matching(Array(old.indices)))", old.compactMap { $0 }, in: table)
        }

        private mutating func update(_ table: Table) throws {
            let old = try reader.values(table.columns.count)
            let new = try reader.values(table.columns.count)
            let given = old.indices.filter { old[$0] != nil }
            let set = new.indices.filter { new[$0] != nil }
            guard !set.isEmpty, table.isKey.indices.allSatisfy({ !table.isKey[$0] || old[$0] != nil }) else {
                throw Malformed(description: "an update of \(table.name) lacks a value")
            }
            let assignments = set.map { "\(quoted(table.columns[$0])) = ?" }.joined(separator: ", ")
            try change("UPDATE \(quoted(table.name)) SET \(assignments) WHERE \(table.matching(given))", set.compactMap { new[$0] } + given.compactMap { old[$0] }, in: table)
        }

        private mutating func change(_ sql: String, _ values: [SQLValue], in table: Table) throws {
            let statement: SQLiteStatement
            if let made = statements[sql] {
                statement = made
            } else {
                statement = try session.prepare(sql)
                statements[sql] = statement
            }
            let changed = try statement.run(values)
            guard changed == 1 else { throw Malformed(description: "a change to \(table.name) met a conflict") }
        }
    }

    /// Reads a changeset's bytes, checking every length against what is left.
    private struct Reader {
        let bytes: [UInt8]
        private var position = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        var isAtEnd: Bool { position == bytes.count }

        mutating func byte() throws -> UInt8 {
            guard position < bytes.count else { throw Malformed(description: "the changeset stops short") }
            defer { position += 1 }
            return bytes[position]
        }

        mutating func bytes(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count <= bytes.count - position else { throw Malformed(description: "the changeset stops short") }
            defer { position += count }
            return bytes[position..<(position + count)]
        }

        /// A length, as one of SQLite's variable-length integers: seven bits a byte, most significant first.
        mutating func length() throws -> Int {
            var value = 0
            // Five bytes hold any length SQLite allows, which is under 2^31.
            for _ in 0..<5 {
                let next = try byte()
                value = value << 7 | Int(next & 0x7f)
                if next < 0x80 {
                    guard value <= Int32.max else { break }
                    return value
                }
            }
            throw Malformed(description: "the changeset has a length out of range")
        }

        /// A name ending in a zero byte.
        mutating func name() throws -> String {
            guard let end = bytes[position...].firstIndex(of: 0) else { throw Malformed(description: "the changeset stops short") }
            defer { position = end + 1 }
            return String(decoding: bytes[position..<end], as: UTF8.self)
        }

        /// A row of values, nil where the changeset leaves one out as unchanged.
        mutating func values(_ count: Int) throws -> [SQLValue?] {
            var out: [SQLValue?] = []
            out.reserveCapacity(count)
            for _ in 0..<count { out.append(try value()) }
            return out
        }

        private mutating func value() throws -> SQLValue? {
            switch try byte() {
            case 0: return nil
            case 1: return .integer(Int64(bitPattern: try eightBytes()))
            case 2: return .real(Double(bitPattern: try eightBytes()))
            case 3: return .text(Array(try bytes(try length())))
            case 4: return .blob(Array(try bytes(try length())))
            case 5: return .some(.null)
            case let type: throw Malformed(description: "the changeset has a value of unknown type \(type)")
            }
        }

        private mutating func eightBytes() throws -> UInt64 {
            try bytes(8).reduce(0) { $0 << 8 | UInt64($1) }
        }
    }
}
