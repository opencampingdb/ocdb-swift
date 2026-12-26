import Foundation

#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// An error from SQLite, with its result code.
struct SQLiteError: Error, CustomStringConvertible {
    let code: Int32
    let message: String
    var description: String { message }

    /// Whether the disk is full, or could not be read or written.
    var isStorage: Bool { [SQLITE_FULL, SQLITE_IOERR].contains(code & 0xff) }

    /// Whether the disk is full.
    var isFull: Bool { code & 0xff == SQLITE_FULL }

    /// Whether the file is not a database SQLite can read at all, or lacks a table, as against failing for a moment, as "database is locked".
    var isBroken: Bool { isDamage || message.contains("no such table") }

    /// Whether the file is not what SQLite wrote, which trying again does not mend.
    var isDamage: Bool { [SQLITE_NOTADB, SQLITE_CORRUPT].contains(code & 0xff) }
}

/// A value bound to a statement.
enum SQLValue {
    case null
    case integer(Int64)
    case real(Double)
    case text([UInt8])
    case blob([UInt8])

    static func text(_ string: String) -> SQLValue { .text(Array(string.utf8)) }
}

/// Tells SQLite to copy what it is bound, as the bytes do not outlive the call.
private let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A connection to one database file. Calls may come from any thread: they take turns.
final class SQLiteConnection: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: OpaquePointer
    private var closed: (@Sendable () -> Void)?
    private var foundDamage = false

    /// Whether a read has found the file itself damaged.
    var isDamaged: Bool { lock.withLock { foundDamage } }

    /// Opens a file that exists.
    init(path: String, readOnly: Bool) throws {
        var opened: OpaquePointer?
        let code = sqlite3_open_v2(path, &opened, (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK, let opened else {
            let error = SQLiteError(code: code, message: opened.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite could not open the file")
            sqlite3_close_v2(opened)
            throw error
        }
        handle = opened
        sqlite3_extended_result_codes(handle, 1)
        sqlite3_busy_timeout(handle, 2000)
        // The schema comes from a download, so nothing in it may call functions with side effects.
        sqlite3_exec(handle, "PRAGMA trusted_schema = OFF", nil, nil, nil)
    }

    deinit {
        sqlite3_close_v2(handle)
        closed?()
    }

    /// Runs `action` once the connection has closed, when nothing uses it any more.
    func whenClosed(_ action: @escaping @Sendable () -> Void) { lock.withLock { closed = action } }

    /// Every row a query answers, each read by `read`.
    func rows<T>(_ sql: String, _ values: [SQLValue] = [], _ read: (SQLiteRow) throws -> T) throws -> [T] {
        try lock.withLock {
            let statement = try prepareLocked(sql)
            defer { statement.finalize() }
            return try statement.rows(values, read)
        }
    }

    /// Runs `body` with this thread alone on the connection, for a transaction.
    func exclusively<T>(_ body: (SQLiteSession) throws -> T) throws -> T {
        try lock.withLock { try body(SQLiteSession(connection: self)) }
    }

    fileprivate func prepareLocked(_ sql: String) throws -> SQLiteStatement {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else { throw error(code) }
        return SQLiteStatement(pointer: statement, connection: self)
    }

    /// Called with the lock held.
    fileprivate func error(_ code: Int32) -> SQLiteError {
        let error = SQLiteError(code: code, message: String(cString: sqlite3_errmsg(handle)))
        if error.isDamage { foundDamage = true }
        return error
    }

    fileprivate var changedRows: Int32 { sqlite3_changes(handle) }
}

/// What a body passed to `SQLiteConnection.exclusively` may do.
struct SQLiteSession {
    fileprivate let connection: SQLiteConnection

    func prepare(_ sql: String) throws -> SQLiteStatement { try connection.prepareLocked(sql) }

    /// Runs a statement once and answers how many rows it changed.
    @discardableResult
    func run(_ sql: String, _ values: [SQLValue] = []) throws -> Int {
        let statement = try prepare(sql)
        defer { statement.finalize() }
        return try statement.run(values)
    }
}

/// A prepared statement, which its maker finalises.
struct SQLiteStatement {
    fileprivate let pointer: OpaquePointer
    fileprivate let connection: SQLiteConnection

    func finalize() { sqlite3_finalize(pointer) }

    func rows<T>(_ values: [SQLValue] = [], _ read: (SQLiteRow) throws -> T) throws -> [T] {
        defer { sqlite3_reset(pointer) }
        try bind(values)
        var out: [T] = []
        while true {
            let code = sqlite3_step(pointer)
            if code == SQLITE_DONE { return out }
            guard code == SQLITE_ROW else { throw connection.error(code) }
            out.append(try read(SQLiteRow(pointer: pointer)))
        }
    }

    /// Runs a statement that answers no rows, and answers how many it changed.
    func run(_ values: [SQLValue]) throws -> Int {
        _ = try rows(values) { _ in }
        return Int(connection.changedRows)
    }

    private func bind(_ values: [SQLValue]) throws {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch value {
            case .null: code = sqlite3_bind_null(pointer, index)
            case .integer(let number): code = sqlite3_bind_int64(pointer, index, number)
            case .real(let number): code = sqlite3_bind_double(pointer, index, number)
            case .text(let bytes):
                // An empty array may have no address, and SQLite reads that as null.
                code = bytes.isEmpty
                    ? sqlite3_bind_text(pointer, index, "", 0, copied)
                    : bytes.withUnsafeBufferPointer { buffer in
                        buffer.withMemoryRebound(to: CChar.self) { sqlite3_bind_text(pointer, index, $0.baseAddress, Int32($0.count), copied) }
                    }
            case .blob(let bytes):
                code = bytes.isEmpty
                    ? sqlite3_bind_zeroblob(pointer, index, 0)
                    : bytes.withUnsafeBytes { sqlite3_bind_blob(pointer, index, $0.baseAddress, Int32($0.count), copied) }
            }
            guard code == SQLITE_OK else { throw connection.error(code) }
        }
    }
}

/// The row a statement is on. A column of another type, or null, reads as nil.
struct SQLiteRow {
    fileprivate let pointer: OpaquePointer

    func text(_ column: Int32) -> String? { data(column).map { String(decoding: $0, as: UTF8.self) } }

    /// The UTF-8 bytes of a text column.
    func data(_ column: Int32) -> Data? {
        guard sqlite3_column_type(pointer, column) == SQLITE_TEXT else { return nil }
        guard let bytes = sqlite3_column_text(pointer, column) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(pointer, column)))
    }

    func integer(_ column: Int32) -> Int? {
        sqlite3_column_type(pointer, column) == SQLITE_INTEGER ? Int(sqlite3_column_int64(pointer, column)) : nil
    }

    func number(_ column: Int32) -> Double? {
        let type = sqlite3_column_type(pointer, column)
        return type == SQLITE_FLOAT || type == SQLITE_INTEGER ? sqlite3_column_double(pointer, column) : nil
    }
}
