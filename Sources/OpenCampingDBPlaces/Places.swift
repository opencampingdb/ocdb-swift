import Foundation

/// An open Open Camping DB release, kept in a folder on the device.
///
/// ```swift
/// let places = try await Places.open()
/// for near in try places.near(latitude: -33.87, longitude: 151.21, radiusKm: 30, groups: [.overnight]) {
///     print(near.place.displayName.text, near.distanceKm)
/// }
/// print(places.attribution)
/// ```
///
/// `update()` swaps in a newer release in place, so one `Places` serves the
/// life of an app. It may be used from any thread. The calls that read places
/// are synchronous. `get`, `resolveID` and a `near` of a few tens of kilometres
/// are quick enough for the main thread. Call a much wider `near`, or `all`, on another.
public final class Places: Sendable {
    /// The newest `format_version` this package reads. Releases of this format or lower are read, whatever their `format_minor`.
    public static let supportedFormatVersion = 13
    /// The database layouts (`layout_version`) this package reads. A release of any other layout is refused.
    public static let supportedLayoutVersions = [3]
    /// Where the data repository publishes the newest release's manifest.
    public static let defaultManifestURL = URL(string: "https://github.com/opencampingdb/data/releases/latest/download/manifest.json")!
    /// `open` checks for a newer release at most this often: one hour, as the data repository asks. `update()` always checks.
    public static let checkInterval: TimeInterval = 60 * 60

    private let updater: Updater

    private init(updater: Updater) { self.updater = updater }

    /// Stops a check nobody will hear the answer of.
    deinit { Task { [updater] in await updater.stop() } }

    /// Opens the newest release the device has, or downloads the latest one.
    ///
    /// With a copy in the folder or bundled with the app, it opens the newer
    /// of the two at once, and then checks for a newer release without making
    /// you wait. With no copy at all it downloads the latest release, about
    /// 25 MB, and waits for it.
    ///
    /// Keep one `Places` per folder at a time: opening tidies away files another one is still writing.
    ///
    /// - Parameters:
    ///   - folder: Where the release is kept, a folder used for nothing else:
    ///     the package removes files it takes for its own leftovers there, and
    ///     leaves the whole folder out of backups. Defaults to one of its own in Application Support, which the system never clears.
    ///   - bundled: A release shipped inside the app, so the first launch works with no network.
    ///   - checksForUpdates: Whether to check for a newer release when there is
    ///     already a copy, at most once an hour (`checkInterval`). With false,
    ///     nothing is fetched unless there is no copy at all, and you call `update()` when you choose.
    ///   - manifestURL: The manifest to follow. Must be https.
    ///   - downloader: Makes the requests. Defaults to `URLSession.shared`.
    ///   - onUpdate: Called with the result each time a check finishes, the
    ///     one opening starts included, but not the download that opening waits
    ///     for. It is called on no particular thread.
    ///   - rewriteURL: Changes a data file's url before it is fetched, for
    ///     example to go through your own server. The result must be https. The
    ///     manifest's own url for the file is checked first, and what is downloaded is always checked against the manifest.
    /// - Throws: `OpenError` when there is no copy to open and none could be
    ///   downloaded, and `PlacesError.invalidArgument` for a `manifestURL` that is not https.
    public static func open(
        folder: URL? = nil,
        bundled: BundledRelease? = nil,
        checksForUpdates: Bool = true,
        manifestURL: URL = defaultManifestURL,
        downloader: any ReleaseDownloader = URLSessionDownloader(),
        // Before rewriteURL, as Swift gives an unlabelled trailing closure to the first parameter that takes one.
        onUpdate: (@Sendable (UpdateResult) -> Void)? = nil,
        rewriteURL: (@Sendable (URL) -> URL)? = nil
    ) async throws -> Places {
        let store: FileStore
        do {
            store = try FileStore(folder: folder ?? defaultFolder())
        } catch {
            throw OpenError(reason: .failed(.storage), message: "the folder could not be made: \(error.localizedDescription)")
        }
        let settings = Updater.Settings(bundled: bundled, manifestURL: manifestURL, rewriteURL: rewriteURL, downloader: downloader, onUpdate: onUpdate)
        return try await open(store: store, settings: settings, checksForUpdates: checksForUpdates)
    }

    static func open(store: FileStore, settings: Updater.Settings, checksForUpdates: Bool) async throws -> Places {
        guard Downloads(containing: settings.manifestURL.absoluteString) != nil else {
            throw PlacesError.invalidArgument("manifestURL must be https, with no user name or relative parts")
        }
        let updater = Updater(store: store, settings: settings)
        try await updater.open(checksForUpdates: checksForUpdates)
        return Places(updater: updater)
    }

    private static func defaultFolder() throws -> URL {
        // A Mac app outside the sandbox shares Application Support with every other, so the folder is under the app's own name.
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName, isDirectory: true)
            .appendingPathComponent("OpenCampingDB", isDirectory: true)
    }

    /// The open release. `open` answers only once there is one.
    private var current: OpenRelease { updater.current.value! }

    // MARK: The release

    /// What the open release is, and where the copy came from.
    public var info: ReleaseInfo { current.info }

    /// The open release's `data_version`. Reports sent about a place should name it.
    public var dataVersion: String { current.info.dataVersion }

    /// The attribution line to show wherever the data appears. Link it to `Attribution.links`.
    public var attribution: String { current.info.attribution ?? Attribution.text }

    /// The result of the last check to finish, the download `open` waited for included, or nil before one has.
    public var lastUpdate: UpdateResult? { updater.lastUpdate.value }

    /// Checks for a newer release and, when there is one, downloads, checks,
    /// stores and opens it. Never throws: the last good copy stays open when it fails.
    ///
    /// Once a day is plenty. Calls made while one runs share it. Cancelling
    /// the calling task stops the run, unless another call, or the check `open` started, is also waiting for it.
    @discardableResult
    public func update() async -> UpdateResult { await updater.update() }

    // MARK: Places

    /// The place with this id, following a merged id to the place it became. Nil when the id was removed.
    public func get(_ id: String) throws -> Place? {
        let release = current
        guard let id = try resolve(id, in: release) else { return nil }
        return try record(id, in: release)
    }

    /// The id a stored id points at now: itself, or the place it was merged
    /// into. Nil when it was removed. Use it to move a saved favourite or note.
    public func resolveID(_ id: String) throws -> String? { try resolve(id, in: current) }

    /// Places within a distance of a point, nearest first.
    ///
    /// - Parameters:
    ///   - radiusKm: How far to look, in kilometres.
    ///   - kinds: Only these kinds. Nil means every kind.
    ///   - groups: Only these groups, such as `.overnight` for places to stay. Nil means every group.
    ///   - limit: The most places to return.
    /// - Returns: The places found. One whose record cannot be read, which no release should hold, is left out. `get` throws for it.
    /// - Throws: `PlacesError.invalidArgument` when a number is out of range.
    public func near(latitude: Double, longitude: Double, radiusKm: Double = 25, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, limit: Int = 50) throws -> [NearbyPlace] {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw PlacesError.invalidArgument("near: latitude must be between -90 and 90 and longitude between -180 and 180")
        }
        guard radiusKm >= 0, radiusKm.isFinite else { throw PlacesError.invalidArgument("near: radiusKm must be a number 0 or more") }
        guard limit >= 0 else { throw PlacesError.invalidArgument("near: limit must be 0 or more") }
        if limit == 0 || kinds?.isEmpty == true || groups?.isEmpty == true { return [] }

        let release = current
        var sql = "SELECT id, lat, lon FROM places WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?"
        var wanted: [SQLValue] = []
        for (column, values) in [("kind", kinds?.map(\.rawValue)), ("\"group\"", groups?.map(\.rawValue))] {
            guard let values else { continue }
            sql += " AND \(column) IN (\(values.map { _ in "?" }.joined(separator: ", ")))"
            wanted += values.map(SQLValue.text)
        }
        // By id, as a place on longitude 180 can be in both boxes.
        var found: [String: Double] = [:]
        for box in Geometry.boxes(latitude: latitude, longitude: longitude, radiusKm: radiusKm) {
            let bounds = [box.south, box.north, box.west, box.east].map(SQLValue.real)
            _ = try read { () throws -> [Void] in
                try release.connection.rows(sql, bounds + wanted) { row in
                    guard let id = row.text(0), let lat = row.number(1), let lon = row.number(2) else { return }
                    let distance = Geometry.distanceKm(latitude, longitude, lat, lon)
                    if distance <= radiusKm { found[id] = distance }
                }
            }
        }
        // Sorted on distances and ids alone, so only the records of the places returned are read.
        var near: [NearbyPlace] = []
        for (id, distance) in found.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
            if near.count == limit { break }
            guard let place = try readable(id, in: release) else { continue }
            near.append(NearbyPlace(place: place, distanceKm: distance))
        }
        return near
    }

    /// How many places the release holds.
    public func count() throws -> Int {
        let release = current
        return try read { try release.connection.rows("SELECT count(*) FROM places") { $0.integer(0) ?? 0 } }.first ?? 0
    }

    /// Every place, by id.
    ///
    /// This reads every record, around 100,000 of them, which takes seconds
    /// and a lot of memory on a phone. Use `near` and `get` where you can, and
    /// never call it on the main thread. A place whose record cannot be read is left out, as from `near`.
    public func all() throws -> [Place] {
        let release = current
        var places: [Place] = []
        // By rowid, which always moves on, whatever a damaged id holds.
        var last = Int.min
        while true {
            // A few at a time, and read into places afterwards, so other threads' calls get their turn on the connection.
            let rows = try read {
                try release.connection.rows("SELECT rowid, record FROM places WHERE rowid > ? ORDER BY rowid LIMIT 500", [.integer(Int64(last))]) { ($0.integer(0) ?? .max, $0.data(1)) }
            }
            guard let next = rows.last?.0 else { return places.sorted { $0.id < $1.id } }
            last = next
            places += rows.compactMap { $0.1.flatMap { try? Place(record: $0) } }
        }
    }

    private func resolve(_ id: String, in release: OpenRelease) throws -> String? {
        try read {
            if try !release.connection.rows("SELECT 1 FROM places WHERE id = ?", [.text(id)], { _ in }).isEmpty { return id }
            return try release.connection.rows("SELECT p.id FROM merged m JOIN places p ON p.id = m.merged_into WHERE m.id = ?", [.text(id)]) { $0.text(0) }.first ?? nil
        }
    }

    private func record(_ id: String, in release: OpenRelease) throws -> Place? {
        try data(id, in: release).map(Place.init(record:))
    }

    /// The place, or nil when its record is not one that can be read. An error of the database itself still throws.
    private func readable(_ id: String, in release: OpenRelease) throws -> Place? {
        (try row(id, in: release) ?? nil).flatMap { try? Place(record: $0) }
    }

    /// A place's row, nil when there is none, holding its record, nil when that is not text.
    private func row(_ id: String, in release: OpenRelease) throws -> Data?? {
        try read { try release.connection.rows("SELECT record FROM places WHERE id = ?", [.text(id)]) { $0.data(0) } }.first
    }

    private func data(_ id: String, in release: OpenRelease) throws -> Data? {
        guard let row = try row(id, in: release) else { return nil }
        // Not nil, which says the place was removed.
        guard let record = row else { throw PlacesError.unreadable("the record of \(id) is not text") }
        return record
    }

    /// Runs a query, answering SQLite's errors as this package's own.
    private func read<T>(_ query: () throws -> T) throws -> T {
        do {
            return try query()
        } catch let error as SQLiteError {
            throw PlacesError.unreadable("the database could not be read: \(error.message)")
        }
    }
}
