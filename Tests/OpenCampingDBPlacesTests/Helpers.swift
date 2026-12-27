import Foundation
import Testing

@testable import OpenCampingDBPlaces

#if canImport(zlib)
import zlib
#else
import CZlib
#endif

let manifestURL = URL(string: "https://example.org/releases/latest/download/manifest.json")!

/// Ids in the fixture, by what the tests use them for.
enum ID {
    static let namedCamp = "ocdb_01J00000000000000000000001"
    static let labelled = "ocdb_01J00000000000000000000002"
    static let toilet = "ocdb_01J00000000000000000000003"
    static let dumpPoint = "ocdb_01J00000000000000000000004"
    static let caravanPark = "ocdb_01J00000000000000000000005"
    static let kept = "ocdb_01J00000000000000000000006"
    static let unknownKind = "ocdb_01J00000000000000000000007"
    static let farAway = "ocdb_01J00000000000000000000008"
    static let added = "ocdb_01J00000000000000000000010"
    static let merged = "ocdb_01J00000000000000000000099"
    static let removed = "ocdb_01J00000000000000000000077"
}

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil))
    return try Data(contentsOf: url)
}

typealias JSONObject = [String: Any]

func object(_ data: Data) throws -> JSONObject { try #require(try JSONSerialization.jsonObject(with: data) as? JSONObject) }

private func ndjson(_ name: String) throws -> [JSONObject] {
    try fixture(name).split(separator: UInt8(ascii: "\n")).map { try object(Data($0)) }
}

func fixturePlaces() throws -> [JSONObject] { try ndjson("places.ndjson") }

/// The fixture's places with the named camp renamed and one place added, as release 2 has them.
func release2Places() throws -> [JSONObject] {
    var places = try fixturePlaces()
    var added = places[0]
    added["id"] = ID.added
    added["name"] = "New Camp"
    places[0]["name"] = "Wattle Flat Camping Area"
    return places + [added]
}

/// Release n is made on the nth of December 2026.
func dataVersion(_ n: Int) -> String { "202612\(padded(n, 2))T000000Z-\(padded(n, 7))" }

func padded(_ n: Int, _ width: Int) -> String {
    let digits = String(n)
    return String(repeating: "0", count: max(0, width - digits.count)) + digits
}

/// A folder that is removed when the test lets go of it.
final class TemporaryFolder: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("ocdb-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
    var databases: [String] { files.filter { $0.hasSuffix(".db") } }

    /// What the package keeps in the folder, and anything else named.
    func expected(_ others: String...) throws -> [String] { (["database.json", "last-check.json", try named()] + others).sorted() }

    /// The file `database.json` names.
    func named() throws -> String {
        try #require(try object(Data(contentsOf: url.appendingPathComponent("database.json")))["file"] as? String)
    }
}

func gzip(_ data: Data) throws -> Data {
    let folder = try TemporaryFolder()
    let file = folder.url.appendingPathComponent("packed.gz")
    let out = try #require(gzopen(file.path, "wb"))
    try data.withUnsafeBytes { bytes in
        if !bytes.isEmpty { try #require(gzwrite(out, bytes.baseAddress, UInt32(bytes.count)) == Int32(bytes.count)) }
    }
    try #require(gzclose(out) == Z_OK)
    return try Data(contentsOf: file)
}

func sha256(_ data: Data) -> String {
    var digest = SHA256Digest()
    digest.update(data)
    return digest.hex()
}

/// Runs SQL, one statement at a time, on a database it makes if need be.
@discardableResult
func makeDatabase(_ url: URL, _ sql: [String], _ body: (SQLiteSession) throws -> Void = { _ in }) throws -> SQLiteConnection {
    if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
    let connection = try SQLiteConnection(path: url.path, readOnly: false)
    try connection.exclusively { session in
        for statement in sql { try session.run(statement) }
        try body(session)
    }
    return connection
}

/// The tables of the data repository's pipeline/database.py that the package reads, at layout 3.
private let schema = [
    """
    CREATE TABLE release (id INTEGER PRIMARY KEY CHECK (id = 1), data_version TEXT NOT NULL, release TEXT NOT NULL, generated TEXT NOT NULL,
    format_version INTEGER NOT NULL, format_minor INTEGER NOT NULL, layout_version INTEGER NOT NULL, licence TEXT NOT NULL, attribution TEXT NOT NULL)
    """,
    """
    CREATE TABLE places (id TEXT PRIMARY KEY NOT NULL, name TEXT, kind TEXT NOT NULL, "group" TEXT NOT NULL, lat REAL NOT NULL, lon REAL NOT NULL,
    status TEXT NOT NULL, state TEXT, standing TEXT, rating_count INTEGER, rating_mean REAL, updated TEXT NOT NULL, record TEXT NOT NULL)
    """,
    "CREATE TABLE merged (id TEXT PRIMARY KEY NOT NULL, merged_into TEXT NOT NULL)",
    "CREATE INDEX places_kind ON places (kind)",
    "CREATE INDEX places_group ON places (\"group\")",
    "CREATE INDEX places_lat_lon ON places (lat, lon)",
]

/// What to change in a release made from the fixture.
struct Edits {
    var n = 1
    var layout = 3
    var formatVersion = 13
    /// The format and layout the manifest gives, when they are to differ from the database's.
    var manifestFormat: Int?
    var manifestLayout: Int?
    var manifestVersion: String?
    var dataVersion: String?
    var generated: String?
    var places: [JSONObject]?
    var merged: [JSONObject]?
    /// Earlier releases to make changesets from.
    var from: [TestRelease] = []
    var daily: [TestRelease] = []
    /// A release whose changesets are listed too, as the data repository does.
    var carry: TestRelease?
    var edit: (inout JSONObject) -> Void = { _ in }
}

/// A release with its SQLite database and changesets.
struct TestRelease {
    let folder: TemporaryFolder
    let dataVersion: String
    var manifest: JSONObject
    var files: [String: Data] = [:]
    let databaseURL: String
    var changesetURLs: [String] = []

    /// The unpacked database.
    var database: URL { folder.url.appendingPathComponent("ocdb.sqlite") }

    init(_ edits: Edits = Edits()) throws {
        folder = try TemporaryFolder()
        let tag = "data-202612\(padded(edits.n, 2))T000000Z"
        dataVersion = edits.dataVersion ?? OpenCampingDBPlacesTests.dataVersion(edits.n)
        databaseURL = "https://example.org/releases/\(tag)/ocdb.sqlite.gz"
        manifest = try object(fixture("manifest.json"))
        manifest["data_version"] = dataVersion
        manifest["release"] = tag
        manifest["generated"] = edits.generated ?? "2026-12-\(padded(edits.n, 2))T00:00:00Z"

        let row: [SQLValue] = [
            .text(dataVersion), .text(tag), .text(manifest["generated"] as! String), .integer(Int64(edits.formatVersion)), .integer(5), .integer(Int64(edits.layout)),
            .text(manifest["licence"] as! String), .text(manifest["attribution"] as! String),
        ]
        let places = try edits.places ?? fixturePlaces()
        let merged = try edits.merged ?? ndjson("merged.ndjson")
        try makeDatabase(database, schema) { session in
            try session.run("BEGIN")
            try session.run("INSERT INTO release VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?)", row)
            for place in places {
                let location = place["location"] as! JSONObject
                try session.run(
                    "INSERT INTO places VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, NULL, ?, ?)",
                    [
                        .text(place["id"] as! String), (place["name"] as? String).map(SQLValue.text) ?? .null, .text(place["kind"] as! String), .text(place["group"] as! String),
                        .real((location["lat"] as! NSNumber).doubleValue), .real((location["lon"] as! NSNumber).doubleValue), .text(place["status"] as! String),
                        (place["state"] as? String).map(SQLValue.text) ?? .null, (place["standing"] as? String).map(SQLValue.text) ?? .null,
                        .text(place["updated"] as! String), .text(Array(try JSONSerialization.data(withJSONObject: place, options: .sortedKeys))),
                    ])
            }
            for line in merged { try session.run("INSERT INTO merged VALUES (?, ?)", [.text(line["id"] as! String), .text(line["merged_into"] as! String)]) }
            try session.run("COMMIT")
        }

        manifest["format_version"] = edits.manifestFormat ?? edits.formatVersion
        manifest["layout_version"] = edits.manifestLayout ?? edits.layout
        manifest["data_version"] = edits.manifestVersion ?? dataVersion
        let unpacked = try Data(contentsOf: database)
        manifest["database"] = try publish(unpacked, as: "ocdb.sqlite.gz", at: databaseURL)
        var changesets = edits.carry?.manifest["changesets"] as? [JSONObject] ?? []
        for (list, day) in [(edits.from, false), (edits.daily, true)] {
            for previous in list {
                let file = "changeset-\(day ? "day-" : "")\(previous.dataVersion).bin.gz"
                let url = "https://example.org/releases/\(tag)/\(file)"
                var entry = try publish(makeChangeset(from: previous.database, to: database), as: file, at: url)
                entry["from"] = previous.dataVersion
                entry["to"] = dataVersion
                entry["day"] = day
                changesets.append(entry)
                changesetURLs.append(url)
            }
        }
        manifest["changesets"] = changesets
        edits.edit(&manifest)
    }

    private mutating func publish(_ data: Data, as file: String, at url: String) throws -> JSONObject {
        let packed = try gzip(data)
        files[url] = packed
        return ["file": file, "url": url, "sha256": sha256(packed), "bytes": packed.count, "unpacked_bytes": data.count]
    }

    /// The release as an app ships it.
    func bundled(gzipped: Bool = false) throws -> BundledRelease {
        let manifestFile = folder.url.appendingPathComponent("manifest.json")
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestFile)
        guard gzipped else { return BundledRelease(manifest: manifestFile, database: database) }
        let packed = folder.url.appendingPathComponent("ocdb.sqlite.gz")
        try files[databaseURL]!.write(to: packed)
        return BundledRelease(manifest: manifestFile, database: packed)
    }
}

/// The changeset that turns one database into another, in the format of
/// SQLite's session extension. `changeset.bin` in the fixtures is one the extension itself made.
private func makeChangeset(from old: URL, to new: URL) throws -> Data {
    var out = Data()
    let from = try SQLiteConnection(path: old.path, readOnly: true)
    let to = try SQLiteConnection(path: new.path, readOnly: true)
    func put(_ value: String) {
        out.append(3)
        var length = value.utf8.count
        var digits = [UInt8(length & 0x7f)]
        while length > 0x7f {
            length >>= 7
            digits.insert(UInt8(length & 0x7f) | 0x80, at: 0)
        }
        out.append(contentsOf: digits)
        out.append(contentsOf: value.utf8)
    }
    func put(_ value: some FixedWidthInteger, type: UInt8) {
        out.append(type)
        withUnsafeBytes(of: value.bigEndian) { out.append(contentsOf: $0) }
    }
    for (table, columns) in [("release", 9), ("places", 13), ("merged", 2)] {
        func rows(_ connection: SQLiteConnection) throws -> [[String]] {
            let list = try connection.rows("SELECT name FROM pragma_table_info('\(table)') ORDER BY cid") { $0.text(0)! }
            // Each value as its type and text, which is enough to compare rows.
            let read = list.map { "typeof(\"\($0)\") || ':' || coalesce(CASE typeof(\"\($0)\") WHEN 'real' THEN printf('%!.17g', \"\($0)\") ELSE \"\($0)\" END, '')" }.joined(separator: ", ")
            return try connection.rows("SELECT \(read) FROM \(table)") { row in (0..<Int32(columns)).map { row.text($0)! } }
        }
        let before = try rows(from)
        let after = try rows(to)
        out.append(UInt8(ascii: "T"))
        out.append(UInt8(columns))
        out.append(contentsOf: [1] + [UInt8](repeating: 0, count: columns - 1))
        out.append(contentsOf: Array(table.utf8) + [0])
        for (operation, changed) in [(UInt8(9), before.filter { !after.contains($0) }), (18, after.filter { !before.contains($0) })] {
            for row in changed {
                out.append(contentsOf: [operation, 0])
                for value in row {
                    let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    switch parts[0] {
                    case "null": out.append(5)
                    case "integer": put(Int64(parts[1])!, type: 1)
                    case "real": put(Double(parts[1])!.bitPattern, type: 2)
                    default: put(parts[1])
                    }
                }
            }
        }
    }
    return out
}

/// A fake server: serves what is published on it and records each request.
final class Server: ReleaseDownloader, @unchecked Sendable {
    private struct State {
        var files: [String: Data] = [:]
        var requests: [String] = []
        var damaged: Set<String> = []
        var offline = false
        var held = false
    }

    private let lock = NSLock()
    private var state = State()

    var requests: [String] { lock.withLock { state.requests } }
    func forgetRequests() { lock.withLock { state.requests = [] } }
    func setOffline(_ offline: Bool) { lock.withLock { state.offline = offline } }
    /// The url answers with its last byte changed, as a damaged download would.
    func damage(_ url: String) { lock.withLock { _ = state.damaged.insert(url) } }
    func repair(_ url: String) { lock.withLock { _ = state.damaged.remove(url) } }
    func serve(_ url: String, _ data: Data) { lock.withLock { state.files[url] = data } }
    /// While held, requests wait.
    func hold(_ held: Bool) { lock.withLock { state.held = held } }

    @discardableResult
    func publish(_ release: TestRelease) throws -> TestRelease {
        for (url, data) in release.files { serve(url, data) }
        serve(manifestURL.absoluteString, try JSONSerialization.data(withJSONObject: release.manifest))
        return release
    }

    func data(from url: URL) async throws -> Data {
        lock.withLock { state.requests.append(url.absoluteString) }
        while lock.withLock({ state.held }) { try await Task.sleep(nanoseconds: 2_000_000) }
        return try lock.withLock {
            if state.offline { throw DownloadError(message: "the network is off") }
            guard var data = state.files[url.absoluteString] else { throw DownloadError(message: "\(url): HTTP 404") }
            if state.damaged.contains(url.absoluteString) { data[data.count - 1] ^= 0xff }
            return data
        }
    }

    func download(from url: URL, to file: URL) async throws { try await data(from: url).write(to: file) }
}

/// A folder where chosen steps fail.
final class FaultyStore: FileStore, @unchecked Sendable {
    /// Kept for as long as anything uses the store: Apple's SQLite fails when its file goes.
    var temporary: TemporaryFolder?
    var failsApply = false
    var applyError: any Error = DownloadError(message: "the apply failed")
    var failsUnpack = false
    var failsPointer = false
    /// The pointer is written, then the write reports a failure.
    var failsPointerAfter = false
    var failsPointerRead = false
    /// Called as each unpacking begins.
    var beforeUnpack: () -> Void = {}
    var failsOpen: (String) -> Bool = { _ in false }
    let applied = Locked<[Int]>([])
    let written = Locked<[String]>([])

    override func write(_ data: Data, to name: String) throws {
        if failsPointer, name == "database.json" { throw DownloadError(message: "disk full") }
        try super.write(data, to: name)
        if failsPointerAfter, name == "database.json" { throw DownloadError(message: "the write failed") }
        written.withLock { $0.append(name) }
    }

    override func read(_ name: String) throws -> Data? {
        if failsPointerRead, name == "database.json" { throw DownloadError(message: "not permitted") }
        return try super.read(name)
    }

    override func gunzip(_ from: String, to name: String, limit: Int?) throws {
        beforeUnpack()
        if failsUnpack { throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) }
        try super.gunzip(from, to: name, limit: limit)
    }

    override func open(_ name: String) throws -> SQLiteConnection {
        if failsOpen(name) { throw SQLiteError(code: 5, message: "database is locked") }
        return try super.open(name)
    }

    override func apply(_ changesets: [String], to name: String) throws {
        if failsApply { throw applyError }
        try super.apply(changesets, to: name)
        applied.withLock { $0.append(changesets.count) }
    }
}

/// Opens the folder as a new launch of an app would.
func launch(
    _ folder: TemporaryFolder, _ server: Server, bundled: BundledRelease? = nil, checks: Bool = false, layouts: [Int] = [3], holds: Bool = false, own: OwnData = OwnData(),
    rewrite: (@Sendable (URL) -> URL)? = nil, onUpdate: (@Sendable (UpdateResult) -> Void)? = nil, faults: (FaultyStore) -> Void = { _ in }
) async throws -> (places: Places, store: FaultyStore) {
    let store = try FaultyStore(folder: folder.url)
    store.temporary = folder
    faults(store)
    let settings = Updater.Settings(bundled: bundled, manifestURL: manifestURL, rewriteURL: rewrite, downloader: server, onUpdate: onUpdate, layouts: layouts, holdsUpdates: holds)
    return (try await Places.open(store: store, settings: settings, checksForUpdates: checks, own: own), store)
}

/// A folder and server with release 1 downloaded and open.
struct Opened {
    let server = Server()
    let folder: TemporaryFolder
    let release: TestRelease
    let places: Places
    let store: FaultyStore

    init(_ edits: Edits = Edits(), holds: Bool = false, faults: (FaultyStore) -> Void = { _ in }) async throws {
        folder = try TemporaryFolder()
        release = try server.publish(TestRelease(edits))
        (places, store) = try await launch(folder, server, holds: holds, faults: faults)
        server.forgetRequests()
    }
}

/// Waits for something that happens on another task.
func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(nanoseconds: 5_000_000) }
    #expect(condition())
}

let updated2 = UpdateResult(.updated, dataVersion: dataVersion(2), stored: true)
