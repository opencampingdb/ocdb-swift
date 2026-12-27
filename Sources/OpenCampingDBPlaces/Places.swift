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
    ///   - holdsUpdates: Whether a newer release that has been downloaded, checked and stored waits for `swapIn()`
    ///     rather than being swapped in at once, unless a read has found the open one damaged. The next launch opens the newer one either way. While one waits, a second
    ///     database of about 150 MB is on disk.
    ///   - own: The app's own places and edits, laid over the release from the start: see `setOwn`.
    ///   - manifestURL: The manifest to follow. Must be https.
    ///   - downloader: Makes the requests. Defaults to `URLSession.shared`.
    ///   - onUpdate: Called with the result each time a check finishes, the
    ///     one opening starts included, but not the download that opening waits
    ///     for. It is called on no particular thread.
    ///   - rewriteURL: Changes a data file's url before it is fetched, for
    ///     example to go through your own server. The result must be https. The
    ///     manifest's own url for the file is checked first, and what is downloaded is always checked against the manifest.
    /// - Throws: `OpenError` when there is no copy to open and none could be, or was to be,
    ///   downloaded, and `PlacesError.invalidArgument` for a `manifestURL` that is not https or `own` data that is not right.
    public static func open(
        folder: URL? = nil,
        bundled: BundledRelease? = nil,
        checksForUpdates: Bool = true,
        downloadsWhenMissing: Bool = true,
        holdsUpdates: Bool = false,
        own: OwnData = OwnData(),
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
        var settings = Updater.Settings(bundled: bundled, manifestURL: manifestURL, rewriteURL: rewriteURL, downloader: downloader, onUpdate: onUpdate)
        settings.holdsUpdates = holdsUpdates
        return try await open(store: store, settings: settings, checksForUpdates: checksForUpdates, downloadsWhenMissing: downloadsWhenMissing, own: own)
    }

    static func open(store: FileStore, settings: Updater.Settings, checksForUpdates: Bool, downloadsWhenMissing: Bool = true, own: OwnData = OwnData()) async throws -> Places {
        var settings = settings
        settings.own = try CheckedOwn(own)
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
    private var current: OpenRelease { updater.copies.value.read! }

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
    /// With `holdsUpdates`, a newer release waits for `swapIn()` and the result is `ready`.
    ///
    /// Once a day is plenty. Calls made while one runs share it, whatever version they name. Cancelling
    /// the calling task stops the run, unless another call, or the check `open` started, is also waiting for it.
    ///
    /// - Parameter knownDataVersion: The newest release the app has heard of, such as the recent list names. When it is
    ///   the newest one here, open or waiting for `swapIn()`, no request is made, unless a read has found that copy damaged.
    @discardableResult
    public func update(knownDataVersion: String? = nil) async -> UpdateResult { await updater.update(knownDataVersion: knownDataVersion) }

    /// The release that waits for `swapIn()`, or nil when none does. Only `holdsUpdates` makes one wait.
    public var waitingVersion: String? { updater.copies.value.waiting?.info.dataVersion }

    /// Swaps in the release that waits, so that every read after it answers from that one.
    ///
    /// - Returns: False when none waits. A read already running finishes on the old one.
    @discardableResult
    public func swapIn() -> Bool { updater.swapIn() }

    // MARK: The app's own data

    /// Lays the app's own places, edits and links over the release, in place of those laid before.
    ///
    /// Every read then answers with them, and so it does from each release swapped in later. `OwnData()` takes them all
    /// off. The package keeps them in memory only, so give them to `open` as `own` at each launch.
    ///
    /// ```swift
    /// try places.setOwn(OwnData(
    ///     places: [OwnPlace(id: "local_1", kind: .freeCamp, location: Location(lat: -35.1, lon: 149.2), name: "Creek Flat", facts: ["toilets": true])],
    ///     edits: [PlaceEdit(id: "ocdb_01J00000000000000000000001", changes: ["name": "New name", "facts": ["showers": true, "fee": nil]])],
    ///     links: ["local_2": "ocdb_01J00000000000000000000008"]))
    /// ```
    ///
    /// The first read after this lays the data, and other reads wait for it. With thousands of edits that can take a
    /// second or more on a phone, so make it off the main thread. `open` and updates lay it over a release before anything reads that.
    ///
    /// - Throws: `PlacesError.invalidArgument`, changing nothing, when something in it is not right.
    public func setOwn(_ data: OwnData) throws { updater.own.set(try CheckedOwn(data)) }

    /// The place as the release has it, without the app's own data, following merges and the app's links. Nil for a
    /// place of the app's own. For telling when the release has caught up with an edit.
    public func released(_ id: String) throws -> Place? {
        let (release, laid) = try open()
        guard let id = try inRelease(laid.follow(id), release) else { return nil }
        return try record(id, on: release.connection, of: release)
    }

    /// The open release and the app's own data over it.
    private func open() throws -> (OpenRelease, Laid) {
        let release = current
        let own = updater.own.value
        return (release, try read(release) { try release.laid(own) })
    }

    /// The databases to read: the release's, on `connection`, and the app's own.
    private static func shelves(_ connection: SQLiteConnection, _ laid: Laid) -> [Shelf] {
        let released = laid.replaced.isEmpty
            ? Shelf(connection: connection)
            : Shelf(connection: connection, without: "id NOT IN (SELECT value FROM json_each(?)) AND ", values: [.text(SQL.json(Array(laid.replaced)))])
        return [released] + (laid.connection.map { [Shelf(connection: $0)] } ?? [])
    }

    // MARK: Places

    /// The place with this id, following a merged id to the place it became. Nil when the id was removed.
    public func get(_ id: String) throws -> Place? {
        let (release, laid) = try open()
        guard let id = try resolve(id, release, laid) else { return nil }
        let connection = laid.connection.flatMap { laid.ids.contains(id) ? $0 : nil } ?? release.connection
        return try record(id, on: connection, of: release)
    }

    /// The id a stored id points at now: itself, the place it was merged
    /// into, or where the app's own links lead. Nil when it was removed or the app hides it. Use it to move a saved favourite or note.
    public func resolveID(_ id: String) throws -> String? {
        let (release, laid) = try open()
        return try resolve(id, release, laid)
    }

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

        let (release, laid) = try open()
        var found: [String: Double] = [:]
        try locate(in: release, laid, latitude: latitude, longitude: longitude, radiusKm: radiusKm, kinds: kinds, groups: groups) { id, location in
            let distance = Geometry.distanceKm(latitude, longitude, location.lat, location.lon)
            if distance <= radiusKm { found[id] = distance }
        }
        // Sorted on distances and ids alone, so few records are read beyond those of the places returned.
        let sorted = found.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        return try readable(sorted, by: "id", { $0.key }, isOwn: { laid.ids.contains($0.key) }, limit, filter, in: release, laid).map { NearbyPlace(place: $1, distanceKm: $0.value) }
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

        let (release, laid) = try open()
        let line = Route(route, withinKm: withinKm, fromKm: fromKm)
        var found: [String: Route.Nearest] = [:]
        for part in line.parts {
            try locate(in: release, laid, latitude: part.centre.lat, longitude: part.centre.lon, radiusKm: part.radiusKm, kinds: kinds, groups: groups) { id, location in
                let nearest = line.nearest(to: location, in: part)
                if nearest.distanceKm <= withinKm, found[id].map({ Route.isNearer(nearest, than: $0) }) ?? true { found[id] = nearest }
            }
        }
        let sorted = found.sorted { ($0.value.alongKm, $0.value.distanceKm, $0.key) < ($1.value.alongKm, $1.value.distanceKm, $1.key) }
        return try readable(sorted, by: "id", { $0.key }, isOwn: { laid.ids.contains($0.key) }, limit, filter, in: release, laid).map { RoutePlace(place: $1, distanceKm: $0.value.distanceKm, alongKm: $0.value.alongKm) }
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

        let (release, laid) = try open()
        let found = try matches(text, near: near, bounds: bounds, kinds: kinds, groups: groups, release, laid)
        return try readable(found, by: "rowid", { String($0.row) }, isOwn: \.isOver, limit, filter, in: release, laid).map { FoundPlace(place: $1, distanceKm: $0.distanceKm) }
    }

    /// How many places a search matches, and how many more its filters hide.
    ///
    /// The parameters are as for `search`, and it is as slow the first time.
    public func countSearch(_ text: String, bounds: Bounds? = nil, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, where filters: Where? = nil, includeClosed: Bool = false) throws -> SearchCounts {
        let filter = try Filter("countSearch", kinds: kinds, groups: groups, where: filters, includeClosed: includeClosed)
        let everything = try Filter("countSearch", includeClosed: includeClosed)
        try bounds?.check("countSearch")
        let (release, laid) = try open()
        let found = try matches(text, bounds: bounds, release, laid)
        var total = 0
        var all = 0
        for (connection, isOwn) in [(release.connection, false)] + (laid.connection.map { [($0, true)] } ?? []) {
            let rows = found.filter { $0.isOver == isOwn }.map { String($0.row) }
            if rows.isEmpty { continue }
            let shelf = Shelf(connection: connection, without: "rowid IN (SELECT value FROM json_each(?)) AND ", values: [.text("[\(rows.joined(separator: ","))]")])
            total += try read(release) { try Self.howMany(filter, on: shelf) }
            all += try read(release) { try Self.howMany(everything, on: shelf) }
        }
        return SearchCounts(total: total, hidden: all - total)
    }

    /// The places the words lead to, best first.
    private func matches(
        _ text: String, near: Location? = nil, bounds: Bounds?, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, _ release: OpenRelease, _ laid: Laid
    ) throws -> [SearchIndex.Found] {
        try read(release) {
            var ids: [Int64: String] = [:]
            let over = SearchIndex.Over(index: try laid.searchIndex(), without: laid.replacedRows) { row, isOwn in
                guard let connection = isOwn ? laid.connection : release.connection else { return "" }
                let key = isOwn ? -row : row
                if let id = ids[key] { return id }
                let id = (try? connection.rows("SELECT id FROM places WHERE rowid = ?", [.integer(row)]) { $0.text(0) })?.first ?? nil
                ids[key] = id ?? ""
                return id ?? ""
            }
            return try release.searchIndex().search(text, near: near, bounds: bounds, kinds: kinds, groups: groups, over: over)
        }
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
        let (release, laid) = try open()
        var isOwn = false
        var found: [PlaceSummary] = []
        try read(release) {
            try release.apart { connection in
                for shelf in Self.shelves(connection, laid) {
                    let some = try shelf.connection.rows(PlaceSummary.query(shelf.without + filter.sql), shelf.values + filter.values) { PlaceSummary(row: $0) }.compactMap { $0 }
                    isOwn = !found.isEmpty && !some.isEmpty
                    found += some
                }
            }
        }
        return isOwn ? found.sorted { Laid.isBefore($0.id, $1.id) } : found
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
        func source(_ condition: String) -> String {
            facts.isEmpty ? "places WHERE \(condition)" : """
                (SELECT kind\(types) FROM (SELECT kind, CASE WHEN \(SQL.isJSON) THEN record END AS record FROM places WHERE \(condition) LIMIT -1 OFFSET 0) LIMIT -1 OFFSET 0)
                """
        }
        var lenient: Filter?
        if var filters, filters.leavesOutUnknown {
            filters.includeUnknown = Set(Where.UnknownFilter.allCases)
            lenient = try Filter("counts", bounds: bounds, kinds: kinds, groups: groups, where: filters, includeClosed: includeClosed)
        }
        let (release, laid) = try open()
        var byKind: [Kind: Int] = [:]
        var answers = [(yes: Int, no: Int)](repeating: (0, 0), count: facts.count)
        var unknown = 0
        try read(release) {
            try release.apart { connection in
                for shelf in Self.shelves(connection, laid) {
                    _ = try shelf.connection.rows("SELECT kind, count(*)\(columns) FROM \(source(shelf.without + filter.sql)) GROUP BY kind", shelf.values + filter.values) { row in
                        // Two damaged kinds can read as the same text.
                        byKind[Kind(rawValue: row.text(0) ?? ""), default: 0] += row.integer(1) ?? 0
                        for i in facts.indices {
                            answers[i].yes += row.integer(Int32(2 + 2 * i)) ?? 0
                            answers[i].no += row.integer(Int32(3 + 2 * i)) ?? 0
                        }
                    }
                    if let lenient { unknown += try Self.howMany(lenient, on: shelf) }
                }
            }
        }
        let total = byKind.values.reduce(0, +)
        if lenient != nil { unknown -= total }
        let byFact = zip(facts, answers).map { ($0, PlaceCounts.Answers(yes: $1.yes, no: $1.no, unknown: total - $1.yes - $1.no)) }
        return PlaceCounts(total: total, unknown: unknown, byKind: byKind, byFact: Dictionary(uniqueKeysWithValues: byFact))
    }

    /// How many places there are: the release's, with the app's own data over them.
    public func count() throws -> Int {
        let (release, laid) = try open()
        return try read(release) { try release.connection.rows("SELECT count(*) FROM places") { $0.integer(0) ?? 0 }.first ?? 0 } - laid.replaced.count + laid.ids.count
    }

    /// Every place, by id.
    ///
    /// This reads every record, around 100,000 of them, which takes seconds
    /// and a lot of memory on a phone. Use `near` and `get` where you can, and
    /// never call it on the main thread. A place whose record cannot be read is left out, as from `near`.
    public func all() throws -> [Place] {
        let (release, laid) = try open()
        var places: [Place] = []
        if let own = laid.connection { places = try read(release) { try own.rows("SELECT record FROM places") { $0.data(0) } }.compactMap { $0.flatMap { try? Place(record: $0) } } }
        // By rowid, which always moves on, whatever a damaged id holds.
        var last = Int.min
        while true {
            // A few at a time, and read into places afterwards, so other threads' calls get their turn on the connection.
            let rows = try read(release) {
                try release.connection.rows("SELECT rowid, record FROM places WHERE rowid > ? ORDER BY rowid LIMIT 500", [.integer(Int64(last))]) { ($0.integer(0) ?? .max, $0.data(1)) }
            }
            guard let next = rows.last?.0 else { return places.sorted { Laid.isBefore($0.id, $1.id) } }
            // A damaged file can answer rows out of order, which would never end.
            guard next > last else {
                updater.noteDamage(to: release)
                throw PlacesError.unreadable("the database could not be read: its rows are out of order")
            }
            last = next
            places += rows.lazy.filter { !laid.replacedRows.contains(Int64($0.0)) }.compactMap { $0.1.flatMap { try? Place(record: $0) } }
        }
    }

    /// Calls `use` with each place in the boxes around a circle: every one in the circle, and some that are not. A place
    /// on longitude 180 can come twice.
    private func locate(
        in release: OpenRelease, _ laid: Laid, latitude: Double, longitude: Double, radiusKm: Double, kinds: Set<Kind>?, groups: Set<PlaceGroup>?,
        _ use: (String, Location) -> Void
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
            for (connection, without) in [(release.connection, laid.replaced)] + (laid.connection.map { [($0, Set<String>())] } ?? []) {
                _ = try read(release) { () throws -> [Void] in
                    try connection.rows(sql, bounds + wanted) { row in
                        guard let id = row.text(0), let lat = row.number(1), let lon = row.number(2), !without.contains(id) else { return }
                        use(id, Location(lat: lat, lon: lon))
                    }
                }
            }
        }
    }

    /// The id a stored id points at now, with the app's own data over the release.
    private func resolve(_ id: String, _ release: OpenRelease, _ laid: Laid) throws -> String? {
        let id = laid.follow(id)
        guard let now = try laid.ids.contains(id) ? id : inRelease(id, release) else { return nil }
        return laid.isHidden(now) ? nil : now
    }

    /// The id a place of the release has now.
    private func inRelease(_ id: String, _ release: OpenRelease) throws -> String? {
        try read(release) {
            if try !release.connection.rows("SELECT 1 FROM places WHERE id = ?", [.text(id)], { _ in }).isEmpty { return id }
            return try release.connection.rows("SELECT p.id FROM merged m JOIN places p ON p.id = m.merged_into WHERE m.id = ?", [.text(id)]) { $0.text(0) }.first ?? nil
        }
    }

    /// How many places of a database a filter lets through.
    private static func howMany(_ filter: Filter, on shelf: Shelf) throws -> Int {
        try shelf.connection.rows("SELECT count(*) FROM places WHERE \(shelf.without)\(filter.sql)", shelf.values + filter.values) { $0.integer(0) ?? 0 }.first ?? 0
    }

    /// The first `limit` of the places found that pass the filter, each found by its `column`, `id` or `rowid`, in the release or the app's own. One whose
    /// record cannot be read is passed over. An error of the database itself still throws.
    private func readable<Found>(
        _ found: [Found], by column: String, _ key: (Found) -> String, isOwn: (Found) -> Bool, _ limit: Int, _ filter: Filter, in release: OpenRelease, _ laid: Laid
    ) throws -> [(Found, Place)] {
        let sql = "SELECT CAST(\(column) AS TEXT), record FROM places WHERE \(column) IN (SELECT value FROM json_each(?)) AND \(filter.sql)"
        var places: [(Found, Place)] = []
        var at = 0
        var size = min(limit, 1000)
        while at < found.count, places.count < limit {
            let some = found[at..<min(at + size, found.count)]
            var records: [Bool: [String: Data?]] = [:]
            for (isOurs, some) in Dictionary(grouping: some, by: isOwn) {
                guard let connection = isOurs ? laid.connection : release.connection else { continue }
                let list = column == "rowid" ? "[\(some.map(key).joined(separator: ","))]" : SQL.json(some.map(key))
                let rows = try read(release) { try connection.rows(sql, [.text(list)] + filter.values) { ($0.text(0) ?? "", $0.data(1)) } }
                records[isOurs] = Dictionary(rows, uniquingKeysWith: { first, _ in first })
            }
            for one in some {
                if places.count == limit { break }
                guard let record = records[isOwn(one)]?[key(one)] ?? nil, let place = try? Place(record: record) else { continue }
                places.append((one, place))
            }
            at += size
            // More at a time where few pass, so a filter that leaves out most places takes few queries.
            size = min(size * 2, 1000)
        }
        return places
    }

    /// The place with an id in a database. Nil when it has none, and it throws when its record cannot be read.
    private func record(_ id: String, on connection: SQLiteConnection, of release: OpenRelease) throws -> Place? {
        guard let row = try read(release, { try connection.rows("SELECT record FROM places WHERE id = ?", [.text(id)]) { $0.data(0) } }).first else { return nil }
        // Not nil, which says the place was removed.
        guard let record = row else { throw PlacesError.unreadable("the record of \(id) is not text") }
        return try Place(record: record)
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
