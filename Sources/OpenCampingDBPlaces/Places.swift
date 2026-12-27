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
/// are quick enough for the main thread. Call a much wider `near`, `along`,
/// `search` or `all` on another.
public final class Places: Sendable {
    /// The newest `format_version` this package reads. Releases of this format or lower are read, whatever their `format_minor`.
    public static let supportedFormatVersion = 13
    /// The database layouts (`layout_version`) this package reads. A release of any other layout is refused.
    public static let supportedLayoutVersions = [3]
    /// Where the data repository publishes the newest release's manifest.
    public static let defaultManifestURL = URL(string: "https://github.com/opencampingdb/data/releases/latest/download/manifest.json")!
    /// `open` checks for a newer release at most this often: one hour, as the data repository asks. `update()` always checks.
    public static let checkInterval: TimeInterval = 60 * 60
    /// How long `open` waits after a check that ran out of room, which downloads the same files each time.
    static let checkIntervalWhenFull: TimeInterval = 24 * 60 * 60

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
    ///   - downloadsWhenMissing: Whether to download the latest release when there is no copy at all. With
    ///     false, `open` throws an `OpenError` of `.noCopy` instead. With `checksForUpdates` false too, it makes no request.
    ///   - manifestURL: The manifest to follow. Must be https.
    ///   - downloader: Makes the requests. Defaults to `URLSession.shared`.
    ///   - onUpdate: Called with the result each time a check finishes, the
    ///     one opening starts included, but not the download that opening waits
    ///     for. It is called on no particular thread.
    ///   - rewriteURL: Changes a data file's url before it is fetched, for
    ///     example to go through your own server. The result must be https. The
    ///     manifest's own url for the file is checked first, and what is downloaded is always checked against the manifest.
    /// - Throws: `OpenError` when there is no copy to open and none could be, or was to be,
    ///   downloaded, and `PlacesError.invalidArgument` for a `manifestURL` that is not https.
    public static func open(
        folder: URL? = nil,
        bundled: BundledRelease? = nil,
        checksForUpdates: Bool = true,
        downloadsWhenMissing: Bool = true,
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
        return try await open(store: store, settings: settings, checksForUpdates: checksForUpdates, downloadsWhenMissing: downloadsWhenMissing)
    }

    static func open(store: FileStore, settings: Updater.Settings, checksForUpdates: Bool, downloadsWhenMissing: Bool = true) async throws -> Places {
        guard Downloads(containing: settings.manifestURL.absoluteString) != nil else {
            throw PlacesError.invalidArgument("manifestURL must be https, with no user name or relative parts")
        }
        let updater = Updater(store: store, settings: settings)
        try await updater.open(checksForUpdates: checksForUpdates, downloadsWhenMissing: downloadsWhenMissing)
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
    /// When a read has found the open copy damaged, it downloads the whole database, even of the same release.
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
    ///   - where: Only places that pass these filters, such as `Where(cost: .free)`. Nil means no filters.
    ///   - limit: The most places to return.
    ///   - includeClosed: Whether to include places whose `status` is `.closed`.
    /// - Returns: The places found. One whose record cannot be read, which no release should hold, is left out. `get` throws for it.
    /// - Throws: `PlacesError.invalidArgument` when a number is out of range.
    public func near(latitude: Double, longitude: Double, radiusKm: Double = 25, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, where filters: Where? = nil, limit: Int = 50, includeClosed: Bool = false) throws -> [NearbyPlace] {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw PlacesError.invalidArgument("near: latitude must be between -90 and 90 and longitude between -180 and 180")
        }
        guard radiusKm >= 0, radiusKm.isFinite else { throw PlacesError.invalidArgument("near: radiusKm must be a number 0 or more") }
        guard limit >= 0 else { throw PlacesError.invalidArgument("near: limit must be 0 or more") }
        let filter = try Filter("near", where: filters, includeClosed: includeClosed)
        if limit == 0 || kinds?.isEmpty == true || groups?.isEmpty == true { return [] }

        let release = current
        var found: [String: Double] = [:]
        try locate(in: release, latitude: latitude, longitude: longitude, radiusKm: radiusKm, kinds: kinds, groups: groups) { id, location in
            let distance = Geometry.distanceKm(latitude, longitude, location.lat, location.lon)
            if distance <= radiusKm { found[id] = distance }
        }
        // Sorted on distances and ids alone, so few records are read beyond those of the places returned.
        let sorted = found.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        return try readable(sorted, by: "id", { $0.key }, limit, filter, in: release).map { NearbyPlace(place: $1, distanceKm: $0.value) }
    }

    /// Places within a distance of a route, in the order a traveller passes them.
    ///
    /// The distance is a straight line to the nearest point of the route, not the way there by road.
    ///
    /// - Parameters:
    ///   - route: The points of the line, in order, such as a routing service's geometry. Use its detailed line:
    ///     between two points the route is taken to run straight. One of tens of thousands of points takes a second or more.
    ///   - withinKm: How far from the route to look, in kilometres.
    ///   - fromKm: Look only at the route from this far along it, such as how far the traveller has come.
    ///   - kinds: Only these kinds. Nil means every kind.
    ///   - groups: Only these groups, such as `.overnight` for places to stay. Nil means every group.
    ///   - where: Only places that pass these filters, such as `Where(cost: .free)`. Nil means no filters.
    ///   - limit: The most places to return, the first along the route.
    ///   - includeClosed: Whether to include places whose `status` is `.closed`.
    /// - Returns: The places found, each once, where the route comes nearest to it. One whose record cannot be read, which no release should hold, is left out.
    /// - Throws: `PlacesError.invalidArgument` when the route has no points or a number is out of range.
    public func along(_ route: [Location], withinKm: Double = 5, fromKm: Double = 0, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, where filters: Where? = nil, limit: Int = 100, includeClosed: Bool = false) throws -> [RoutePlace] {
        guard !route.isEmpty else { throw PlacesError.invalidArgument("along: route must have at least one point") }
        guard route.allSatisfy({ (-90...90).contains($0.lat) && (-180...180).contains($0.lon) }) else {
            throw PlacesError.invalidArgument("along: each point's lat must be between -90 and 90 and lon between -180 and 180")
        }
        guard withinKm >= 0, withinKm.isFinite else { throw PlacesError.invalidArgument("along: withinKm must be a number 0 or more") }
        guard fromKm >= 0, fromKm.isFinite else { throw PlacesError.invalidArgument("along: fromKm must be a number 0 or more") }
        guard limit >= 0 else { throw PlacesError.invalidArgument("along: limit must be 0 or more") }
        let filter = try Filter("along", where: filters, includeClosed: includeClosed)
        if limit == 0 || kinds?.isEmpty == true || groups?.isEmpty == true { return [] }

        let release = current
        let line = Route(route, withinKm: withinKm, fromKm: fromKm)
        var found: [String: Route.Nearest] = [:]
        for part in line.parts {
            try locate(in: release, latitude: part.centre.lat, longitude: part.centre.lon, radiusKm: part.radiusKm, kinds: kinds, groups: groups) { id, location in
                let nearest = line.nearest(to: location, in: part)
                if nearest.distanceKm <= withinKm, found[id].map({ Route.isNearer(nearest, than: $0) }) ?? true { found[id] = nearest }
            }
        }
        let sorted = found.sorted { ($0.value.alongKm, $0.value.distanceKm, $0.key) < ($1.value.alongKm, $1.value.distanceKm, $1.key) }
        return try readable(sorted, by: "id", { $0.key }, limit, filter, in: release).map { RoutePlace(place: $1, distanceKm: $0.value.distanceKm, alongKm: $0.value.alongKm) }
    }

    /// Places by name, best match first.
    ///
    /// Every word of `text` must start a word of the place's name, Label, kind,
    /// suburb, nearest town or state, in any order: "lake epp", "dump point
    /// broome". Capitals, accents and punctuation do not matter, and "Mt"
    /// finds "Mount" and "BIG4" finds "Big 4". A match on the name comes before the others, and one
    /// that starts with the text before that.
    ///
    /// The first search of each release reads the words of every place, which
    /// takes a second or so on a phone and some 20 MB of memory. So call
    /// it on another thread than the main one, and only once: other searches wait for it, each holding
    /// its thread. Searching for "" when the app has opened the release gets it done. Later searches take a few milliseconds.
    ///
    /// - Parameters:
    ///   - text: What the person typed. With no letters or digits in it, nothing is found.
    ///   - near: Of matches as good as each other, the nearest to this point comes first. Nil sorts them by name.
    ///   - bounds: Only places in this box, such as the map on screen. Nil means places anywhere.
    ///   - kinds: Only these kinds. Nil means every kind.
    ///   - groups: Only these groups. Nil means every group.
    ///   - where: Only places that pass these filters, such as `Where(cost: .free)`. Nil means no filters.
    ///   - limit: The most places to return.
    ///   - includeClosed: Whether to include places whose `status` is `.closed`.
    /// - Throws: `PlacesError.invalidArgument` when a number is out of range.
    public func search(_ text: String, near: Location? = nil, bounds: Bounds? = nil, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, where filters: Where? = nil, limit: Int = 20, includeClosed: Bool = false) throws -> [FoundPlace] {
        if let near { guard (-90...90).contains(near.lat), (-180...180).contains(near.lon) else {
            throw PlacesError.invalidArgument("search: lat must be between -90 and 90 and lon between -180 and 180")
        } }
        guard limit >= 0 else { throw PlacesError.invalidArgument("search: limit must be 0 or more") }
        let filter = try Filter("search", bounds: bounds, where: filters, includeClosed: includeClosed)
        if limit == 0 || kinds?.isEmpty == true || groups?.isEmpty == true { return [] }

        let release = current
        let found = try read(release) { try release.searchIndex() }.search(text, near: near, bounds: bounds, kinds: kinds, groups: groups)
        return try readable(found, by: "rowid", { String($0.row) }, limit, filter, in: release).map { FoundPlace(place: $1, distanceKm: $0.distanceKm) }
    }

    /// How many places a search matches, and how many more its filters hide.
    ///
    /// The parameters are as for `search`, and it is as slow the first time.
    public func countSearch(_ text: String, bounds: Bounds? = nil, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, where filters: Where? = nil, includeClosed: Bool = false) throws -> SearchCounts {
        let filter = try Filter("countSearch", kinds: kinds, groups: groups, where: filters, includeClosed: includeClosed)
        let everything = try Filter("countSearch", includeClosed: includeClosed)
        try bounds?.check("countSearch")
        let release = current
        let rows = try read(release) { try release.searchIndex() }.search(text, bounds: bounds).map { String($0.row) }
        if rows.isEmpty { return SearchCounts(total: 0, hidden: 0) }
        let matched = "rowid IN (SELECT value FROM json_each(?)) AND "
        let list = SQLValue.text("[\(rows.joined(separator: ","))]")
        let total = try howMany(matched + filter.sql, [list] + filter.values, in: release)
        return SearchCounts(total: total, hidden: try howMany(matched + everything.sql, [list] + everything.values, in: release) - total)
    }

    // MARK: Maps and counts

    /// Every place the filters let through, in brief and by id, for a map or a list.
    ///
    /// Without `bounds` it covers the whole release, up to 100,000 places, which takes a second or more on a phone. So call it off the main thread.
    ///
    /// - Parameters:
    ///   - bounds: Only places in this box. Nil means places anywhere.
    ///   - kinds: Only these kinds. Nil means every kind.
    ///   - groups: Only these groups, such as `.overnight` for places to stay. Nil means every group.
    ///   - where: Only places that pass these filters, such as `Where(cost: .free)`. Nil means no filters.
    ///   - includeClosed: Whether to include places whose `status` is `.closed`.
    /// - Throws: `PlacesError.invalidArgument` when a number is out of range.
    public func list(bounds: Bounds? = nil, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, where filters: Where? = nil, includeClosed: Bool = false) throws -> [PlaceSummary] {
        let filter = try Filter("list", bounds: bounds, kinds: kinds, groups: groups, where: filters, includeClosed: includeClosed)
        let release = current
        return try read(release) { try release.apart { try $0.rows(PlaceSummary.query(filter), filter.values) { PlaceSummary(row: $0) } } }.compactMap { $0 }
    }

    /// How many places the filters let through, by kind and by their answers to `facts`, and how many more only do not say.
    ///
    /// The other parameters are as for `list`. Call it off the main thread, as it reads the record of each place it counts when it is given `facts` or filters.
    public func counts(
        of facts: Set<YesNoFact> = [], bounds: Bounds? = nil, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, where filters: Where? = nil, includeClosed: Bool = false
    ) throws -> PlaceCounts {
        let filter = try Filter("counts", bounds: bounds, kinds: kinds, groups: groups, where: filters, includeClosed: includeClosed)
        try SQL.check(facts, "counts: facts")
        let facts = facts.sorted { $0.rawValue < $1.rawValue }
        let columns = facts.indices.map { ", sum(type\($0) IS 'true'), sum(type\($0) IS 'false')" }.joined()
        let types = facts.enumerated().map { ", \(SQL.type($1.rawValue)) AS type\($0)" }.joined()
        // The first offset keeps SQLite from checking each record again for each fact, and the second from sorting whole records by kind.
        let source = facts.isEmpty ? "places WHERE \(filter.sql)" : """
            (SELECT kind\(types) FROM (SELECT kind, CASE WHEN \(SQL.isJSON) THEN record END AS record FROM places WHERE \(filter.sql) LIMIT -1 OFFSET 0) LIMIT -1 OFFSET 0)
            """
        var lenient: Filter?
        if var filters, filters.leavesOutUnknown {
            filters.includeUnknown = Set(Where.UnknownFilter.allCases)
            lenient = try Filter("counts", bounds: bounds, kinds: kinds, groups: groups, where: filters, includeClosed: includeClosed)
        }
        let release = current
        var byKind: [Kind: Int] = [:]
        var answers = [(yes: Int, no: Int)](repeating: (0, 0), count: facts.count)
        var unknown = 0
        try read(release) {
            try release.apart { connection in
                _ = try connection.rows("SELECT kind, count(*)\(columns) FROM \(source) GROUP BY kind", filter.values) { row in
                    // Two damaged kinds can read as the same text.
                    byKind[Kind(rawValue: row.text(0) ?? ""), default: 0] += row.integer(1) ?? 0
                    for i in facts.indices {
                        answers[i].yes += row.integer(Int32(2 + 2 * i)) ?? 0
                        answers[i].no += row.integer(Int32(3 + 2 * i)) ?? 0
                    }
                }
                if let lenient { unknown = try Self.howMany(lenient.sql, lenient.values, on: connection) }
            }
        }
        let total = byKind.values.reduce(0, +)
        if lenient != nil { unknown -= total }
        let byFact = zip(facts, answers).map { ($0, PlaceCounts.Answers(yes: $1.yes, no: $1.no, unknown: total - $1.yes - $1.no)) }
        return PlaceCounts(total: total, unknown: unknown, byKind: byKind, byFact: Dictionary(uniqueKeysWithValues: byFact))
    }

    /// How many places the release holds.
    public func count() throws -> Int {
        try howMany("1", [], in: current)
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
            let rows = try read(release) {
                try release.connection.rows("SELECT rowid, record FROM places WHERE rowid > ? ORDER BY rowid LIMIT 500", [.integer(Int64(last))]) { ($0.integer(0) ?? .max, $0.data(1)) }
            }
            guard let next = rows.last?.0 else { return places.sorted { $0.id < $1.id } }
            // A damaged file can answer rows out of order, which would never end.
            guard next > last else {
                updater.noteDamage(to: release)
                throw PlacesError.unreadable("the database could not be read: its rows are out of order")
            }
            last = next
            places += rows.compactMap { $0.1.flatMap { try? Place(record: $0) } }
        }
    }

    /// Calls `use` with each place in the boxes around a circle: every one in the circle, and some that are not. A place
    /// on longitude 180 can come twice.
    private func locate(
        in release: OpenRelease, latitude: Double, longitude: Double, radiusKm: Double, kinds: Set<Kind>?, groups: Set<PlaceGroup>?, _ use: (String, Location) -> Void
    ) throws {
        var sql = "SELECT id, lat, lon FROM places WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?"
        var wanted: [SQLValue] = []
        for (column, values) in [("kind", kinds?.map(\.rawValue)), ("\"group\"", groups?.map(\.rawValue))] {
            guard let values else { continue }
            // With `+`, SQLite looks by position. It would otherwise read every place of the kind, which is quicker only for a wide circle.
            sql += " AND \(radiusKm < 300 ? "+" : "")\(column) IN (\(values.map { _ in "?" }.joined(separator: ", ")))"
            wanted += values.map(SQLValue.text)
        }
        for box in Geometry.boxes(latitude: latitude, longitude: longitude, radiusKm: radiusKm) {
            let bounds = [box.south, box.north, box.west, box.east].map(SQLValue.real)
            _ = try read(release) { () throws -> [Void] in
                try release.connection.rows(sql, bounds + wanted) { row in
                    guard let id = row.text(0), let lat = row.number(1), let lon = row.number(2) else { return }
                    use(id, Location(lat: lat, lon: lon))
                }
            }
        }
    }

    private func resolve(_ id: String, in release: OpenRelease) throws -> String? {
        try read(release) {
            if try !release.connection.rows("SELECT 1 FROM places WHERE id = ?", [.text(id)], { _ in }).isEmpty { return id }
            return try release.connection.rows("SELECT p.id FROM merged m JOIN places p ON p.id = m.merged_into WHERE m.id = ?", [.text(id)]) { $0.text(0) }.first ?? nil
        }
    }

    private func record(_ id: String, in release: OpenRelease) throws -> Place? {
        try data(id, in: release).map(Place.init(record:))
    }

    /// How many places a condition holds for.
    private func howMany(_ condition: String, _ values: [SQLValue], in release: OpenRelease) throws -> Int {
        try read(release) { try Self.howMany(condition, values, on: release.connection) }
    }

    private static func howMany(_ condition: String, _ values: [SQLValue], on connection: SQLiteConnection) throws -> Int {
        try connection.rows("SELECT count(*) FROM places WHERE \(condition)", values) { $0.integer(0) ?? 0 }.first ?? 0
    }

    /// The first `limit` of the places found that pass the filter, each found by its `column`, `id` or `rowid`. One whose
    /// record cannot be read is passed over. An error of the database itself still throws.
    private func readable<Found>(
        _ found: [Found], by column: String, _ key: (Found) -> String, _ limit: Int, _ filter: Filter, in release: OpenRelease
    ) throws -> [(Found, Place)] {
        let sql = "SELECT CAST(\(column) AS TEXT), record FROM places WHERE \(column) IN (SELECT value FROM json_each(?)) AND \(filter.sql)"
        var places: [(Found, Place)] = []
        var at = 0
        var size = min(limit, 1000)
        while at < found.count, places.count < limit {
            let some = found[at..<min(at + size, found.count)]
            let keys = some.map(key)
            let list = column == "rowid" ? "[\(keys.joined(separator: ","))]" : SQL.json(keys)
            let rows = try read(release) { try release.connection.rows(sql, [.text(list)] + filter.values) { ($0.text(0) ?? "", $0.data(1)) } }
            let records = Dictionary(rows, uniquingKeysWith: { first, _ in first })
            for (one, key) in zip(some, keys) {
                if places.count == limit { break }
                guard let record = records[key] ?? nil, let place = try? Place(record: record) else { continue }
                places.append((one, place))
            }
            at += size
            // More at a time where few pass, so a filter that leaves out most places takes few queries.
            size = min(size * 2, 1000)
        }
        return places
    }

    /// A place's row, nil when there is none, holding its record, nil when that is not text.
    private func row(_ id: String, in release: OpenRelease) throws -> Data?? {
        try read(release) { try release.connection.rows("SELECT record FROM places WHERE id = ?", [.text(id)]) { $0.data(0) } }.first
    }

    private func data(_ id: String, in release: OpenRelease) throws -> Data? {
        guard let row = try row(id, in: release) else { return nil }
        // Not nil, which says the place was removed.
        guard let record = row else { throw PlacesError.unreadable("the record of \(id) is not text") }
        return record
    }

    /// Runs a query, answering SQLite's errors as this package's own.
    private func read<T>(_ release: OpenRelease, _ query: () throws -> T) throws -> T {
        do {
            return try query()
        } catch let error as SQLiteError {
            if error.isDamage { updater.noteDamage(to: release) }
            throw PlacesError.unreadable("the database could not be read: \(error.message)")
        }
    }
}
