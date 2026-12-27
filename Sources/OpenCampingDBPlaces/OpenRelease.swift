import Foundation

/// One open database file.
///
/// Whoever is reading holds it, so an update can swap in another without
/// closing this one under them: the connection closes, and a file that has been
/// replaced goes, when the last reader lets go.
final class OpenRelease: Sendable {
    let file: String
    let info: ReleaseInfo
    let connection: SQLiteConnection
    private let store: FileStore
    private let index = Locked<SearchIndex?>(nil)
    private let laid = Locked<Laid?>(nil)
    private let foundDamage = Locked(false)

    /// Whether a read has found the file damaged, now or before the app was last closed.
    var isDamaged: Bool { foundDamage.value || connection.isDamaged }
    func markDamaged() { foundDamage.set(true) }

    /// Opens a database and reads its release row, refusing a format or layout this package does not read.
    init(_ file: String, in store: FileStore, source: ReleaseInfo.Source, layouts: [Int]) throws {
        self.file = file
        self.store = store
        connection = try store.open(file)
        info = try Self.info(connection, source, layouts)
    }

    /// The words to search by, read the first time they are asked for. A second caller waits for the first.
    func searchIndex() throws -> SearchIndex {
        try index.withLock { index in
            if let index { return index }
            // On a connection of its own, so other reads need not wait for it.
            do {
                let read = try SearchIndex(reading: store.open(file))
                index = read
                return read
            } catch {
                if (error as? SQLiteError)?.isDamage == true { markDamaged() }
                throw error
            }
        }
    }

    /// The app's own data over this release, laid the first time it is asked for. A second caller waits for the first, and
    /// only then asks `newest` for what to lay.
    func laid(_ newest: () -> CheckedOwn) throws -> Laid {
        try laid.withLock { laid in
            let own = newest()
            if let laid, laid.own === own { return laid }
            let new = try Laid(own, over: connection)
            laid = new
            return new
        }
    }

    /// Runs a long read on a connection of its own, so other reads need not wait for it.
    func apart<T>(_ read: (SQLiteConnection) throws -> T) throws -> T {
        // The file goes with the last user of the release.
        try withExtendedLifetime(self) { try read(store.open(file)) }
    }

    /// Marks the file to be removed once nothing reads it.
    func removeWhenClosed() {
        connection.whenClosed { [store, file] in store.remove(file) }
    }

    private static func info(_ connection: SQLiteConnection, _ source: ReleaseInfo.Source, _ layouts: [Int]) throws -> ReleaseInfo {
        let rows = try connection.rows("SELECT data_version, format_version, layout_version, format_minor, release, generated, licence, attribution FROM release WHERE id = 1") { row -> ReleaseInfo? in
            guard let dataVersion = row.text(0), let format = row.integer(1), let layout = row.integer(2) else { return nil }
            return ReleaseInfo(
                dataVersion: dataVersion, formatVersion: format, formatMinor: row.integer(3) ?? 0, layoutVersion: layout,
                release: row.text(4), generated: row.text(5), licence: row.text(6), attribution: row.text(7), source: source)
        }
        guard let info = rows.first ?? nil else { throw ReleaseError(problem: .parse, message: "the database has no release row") }
        guard info.formatVersion <= Places.supportedFormatVersion else {
            throw ReleaseError(problem: .format, message: "the database's format_version \(info.formatVersion) is newer than \(Places.supportedFormatVersion)")
        }
        guard layouts.contains(info.layoutVersion) else {
            throw ReleaseError(problem: .format, message: "the database's layout_version \(info.layoutVersion) is not one this package reads")
        }
        return info
    }
}

/// A value several threads share.
final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value { lock.withLock { stored } }
    func set(_ value: Value) { withLock { $0 = value } }
    func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T { try lock.withLock { try body(&stored) } }
}
