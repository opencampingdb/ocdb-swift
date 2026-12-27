import Foundation

/// Keeps the folder: opens the newest copy it has and moves it to newer releases.
///
/// Every new file is written beside the open one and checked before
/// `database.json` names it, so a run stopped at any point leaves the last good copy.
actor Updater {
    struct Settings: Sendable {
        var bundled: BundledRelease?
        var manifestURL: URL
        var rewriteURL: (@Sendable (URL) -> URL)?
        var downloader: any ReleaseDownloader
        var onUpdate: (@Sendable (UpdateResult) -> Void)?
        /// The database layouts read. A test adds one, as an upgrade of the package would.
        var layouts = Places.supportedLayoutVersions
        /// Whether a newer release waits for `swapIn` rather than being swapped in at once.
        var holdsUpdates = false
        /// The app's own data, laid over a release before it opens, so the first read of it need not wait for that.
        var own = CheckedOwn.none
    }

    /// The releases that are open.
    struct Copies: Sendable {
        /// The one the app reads.
        var read: OpenRelease?
        /// A newer one, while it waits for `swapIn`.
        var waiting: OpenRelease?

        /// The one updates start from.
        var newest: OpenRelease? { waiting ?? read }
    }

    /// The names of the small files kept beside the database. They, and what
    /// they hold, match those of the JavaScript package.
    private enum Key {
        /// Names the open database and its release. Written last.
        static let pointer = "database.json"
        /// When the manifest was last fetched.
        static let checked = "last-check.json"
        /// The manifest whose changesets failed to apply: its whole database is taken without trying them again.
        static let applyFailed = "apply-failed.txt"
        /// The manifest whose whole database, downloaded in full and checked,
        /// did not hold its release or was of a format or layout this package
        /// does not read: not downloaded again until the manifest changes or the package reads more.
        static let databaseFailed = "database-failed.txt"
        /// The database file a read found damaged, for the next launch to replace, with `triedSuffix` once a check could not.
        static let damaged = "damaged.txt"
        static let triedSuffix = " tried"
    }

    private struct Pointer: Codable {
        let file: String
        var data_version: String?
        var generated: String?
    }

    private struct Checked: Codable {
        let checked_at: Double
        /// True when the check found the disk full, or could not store its release.
        var full: Bool?
    }

    /// A file the pointer names, and the release it says the file holds.
    private typealias StoredFile = (file: String, release: ReleaseID?)

    /// A step that failed, ending the run.
    private struct Stop: Error {
        let reason: UpdateFailure
        let message: String
    }

    /// A downloaded database of a format or layout this package does not read.
    private struct Unsupported: Error { let message: String }

    /// The open releases and the last result, which `Places` reads from any thread.
    nonisolated let copies = Locked(Copies())
    nonisolated let lastUpdate = Locked<UpdateResult?>(nil)
    nonisolated let own: Locked<CheckedOwn>

    private let store: FileStore
    private let settings: Settings
    /// The release of a stored file that is there but did not open, for a
    /// reason that may pass. The file stays, and stays named, for the next launch to try again.
    private var unopened: StoredFile?
    /// Failures remembered in memory, for when they cannot be written.
    private var remembered: [String: String?] = [:]
    private var running: (id: Int, task: Task<UpdateResult, Never>, waiting: Int, stopped: Bool)?
    private var runs = 0
    /// Whether the newest release is not the one the pointer names, because the pointer could not be written.
    private var isUnstored = false
    /// Whether the pointer could not be read when opening, so a stored release may be there unseen.
    private var hasUnreadPointer = false
    /// Whether the run under way has fetched the manifest.
    private var hasFetchedManifest = false
    /// Whether the run under way found the disk full, or could not store its release.
    private var hasRunOutOfRoom = false
    /// The files that unstored releases took over from, each with its connection while something still reads it.
    private var replaced: [(file: String, connection: Weak<SQLiteConnection>)] = []

    init(store: FileStore, settings: Settings) {
        self.store = store
        self.settings = settings
        own = Locked(settings.own)
    }

    // MARK: Opening

    /// Opens the stored copy or the bundled one, whichever is newer, or downloads one when there is neither.
    func open(checksForUpdates: Bool, downloadsWhenMissing: Bool = true) async throws {
        var opened = await offload { [store, settings] in Self.openStored(store, settings.layouts) }
        // Replaced without waiting for a check to be due, but only once, or a full disk would mean a download at each launch.
        var isDamageNew = false
        if let release = opened.release, let damaged = recall(Key.damaged), damaged == release.file || damaged == release.file + Key.triedSuffix {
            release.markDamaged()
            isDamageNew = damaged == release.file
        }
        unopened = opened.unopened
        hasUnreadPointer = opened.unread
        var bundleError: String?
        if let bundled = settings.bundled {
            do {
                let stored = opened.release
                let keepsPointer = opened.unopened != nil || opened.unread
                if let copy = try await offload({ [store, settings] in try Self.openBundled(bundled, insteadOf: stored, namesIt: !keepsPointer, store, settings.layouts) }) {
                    opened.release = copy
                    // When the pointer could not be written, the stored copy it still names waits for the next check that can.
                    isUnstored = !keepsPointer && Self.pointer(in: store)?.file != copy.file
                    if isUnstored { replace(stored) }
                }
            } catch {
                bundleError = Self.describe(error)
            }
        }
        await lay(over: opened.release)
        copies.set(Copies(read: opened.release))
        if opened.release == nil {
            // First, as what a stopped download left behind may be what fills the disk.
            tidy()
            let extra = bundleError.map { " (the bundled database could not be read: \($0))" } ?? ""
            guard downloadsWhenMissing else {
                let why = unopened != nil || hasUnreadPointer ? "the stored copy could not be read for now" : "there is no copy to open"
                throw OpenError(reason: .noCopy, message: "\(why), and none is to be downloaded\(extra)")
            }
            let result = await run()
            lastUpdate.set(result)
            if copies.value.read == nil {
                throw OpenError(
                    reason: result.status == .formatUnsupported ? .formatUnsupported : .failed(result.reason ?? .manifest),
                    message: "no copy to open and the download failed: \(result.message ?? "no copy")\(extra)")
            }
        } else if checksForUpdates, (isDamageNew && opened.release?.isDamaged == true) || isCheckDue() {
            // Nobody waits for this one, so nothing stops it.
            _ = share()
        }
        tidy()
    }

    private static func openStored(_ store: FileStore, _ layouts: [Int]) -> (release: OpenRelease?, unopened: StoredFile?, unread: Bool) {
        let pointer: Pointer
        do {
            guard let named = try readPointer(in: store) else { return (nil, nil, false) }
            pointer = named
        } catch {
            // Not the same as no pointer: a phone not yet unlocked after a restart, say, cannot read it for now.
            return (nil, nil, true)
        }
        do {
            return (try open(pointer.file, .storage, store, layouts), nil, false)
        } catch {
            // A format this package does not read, or a file that is no database at all, is let go.
            if error is ReleaseError || (error as? SQLiteError)?.isBroken == true || !store.exists(pointer.file) { return (nil, nil, false) }
            return (nil, storedFile(pointer), false)
        }
    }

    /// Copies the bundled database into the folder and opens it. Nil when it is not known to be newer than the stored one.
    private static func openBundled(_ bundled: BundledRelease, insteadOf stored: OpenRelease?, namesIt: Bool, _ store: FileStore, _ layouts: [Int]) throws -> OpenRelease? {
        let manifest = try Manifest(json: Data(contentsOf: bundled.manifest))
        // One found damaged gives way to the same release too, once that is seen to be whole.
        let isSame = stored?.isDamaged == true && stored?.info.dataVersion == manifest.release.dataVersion
        if let stored, !stored.info.id.isOlder(than: manifest.release), !isSame { return nil }
        let file = newDatabaseName()
        do {
            if try FileStore.isGzip(bundled.database) {
                try store.gunzip(bundled.database, to: file)
            } else {
                try store.copy(bundled.database, to: file)
            }
            let copy = try open(file, .bundled, store, layouts)
            if isSame { try store.checkPages(of: file) }
            // Were they to differ, every launch would copy it again.
            guard copy.info.dataVersion == manifest.release.dataVersion else {
                throw ReleaseError(problem: .parse, message: "the bundled database holds \(copy.info.dataVersion), its manifest names \(manifest.release.dataVersion)")
            }
            // When this fails it is open all the same, and the next launch copies it again.
            if namesIt, (try? writePointer(to: copy, in: store)) != nil { stored?.removeWhenClosed() }
            return copy
        } catch {
            store.remove(file)
            throw error
        }
    }

    /// Opens a database, trying a second time when SQLite fails, as a file that is locked for a moment can make it.
    private static func open(_ file: String, _ source: ReleaseInfo.Source, _ store: FileStore, _ layouts: [Int]) throws -> OpenRelease {
        do {
            return try OpenRelease(file, in: store, source: source, layouts: layouts)
        } catch let error as SQLiteError where !error.isBroken {
            return try OpenRelease(file, in: store, source: source, layouts: layouts)
        }
    }

    /// Whether the last check was an hour ago or more, or a day when it ran out of room. One noted in the future, by a clock since put right, counts as due.
    private func isCheckDue() -> Bool {
        guard let data = try? store.read(Key.checked), let last = try? JSONDecoder().decode(Checked.self, from: data) else { return true }
        let elapsed = Date().timeIntervalSince1970 - last.checked_at / 1000
        return elapsed < 0 || elapsed >= (last.full == true ? Places.checkIntervalWhenFull : Places.checkInterval)
    }

    // MARK: Sharing a run

    /// Checks for a newer release. Calls made while one runs share it, and it stops when all of them are cancelled.
    func update(knownDataVersion: String? = nil) async -> UpdateResult {
        // One that was stopped may take a moment to end, and its answer is not for this call.
        while let now = running, now.stopped { _ = await now.task.value }
        let (id, task) = share(knownDataVersion)
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.leave(id) }
        }
    }

    /// Joins the run under way, or starts one.
    private func share(_ knownDataVersion: String? = nil) -> (id: Int, task: Task<UpdateResult, Never>) {
        if let now = running {
            running?.waiting += 1
            return (now.id, now.task)
        }
        runs += 1
        let id = runs
        let task = Task { [weak self] () -> UpdateResult in
            guard let self else { return UpdateResult(.failed, dataVersion: "", reason: .network, message: "the update was stopped") }
            let result = await self.run(knownDataVersion)
            await self.finish(result)
            return result
        }
        running = (id, task, 1, false)
        return (id, task)
    }

    private func leave(_ id: Int) {
        guard let now = running, now.id == id else { return }
        running?.waiting -= 1
        if now.waiting <= 1 { stop() }
    }

    /// Stops the run under way, if there is one.
    func stop() {
        running?.stopped = true
        running?.task.cancel()
    }

    /// Ends a run. `running` is cleared first, so a handler that calls `update()` starts a new check.
    private func finish(_ result: UpdateResult) {
        running = nil
        lastUpdate.set(result)
        settings.onUpdate?(result)
    }

    // MARK: One run

    /// Fetches the manifest and, when it names a newer release, moves to it: by
    /// changesets when there is a path, else by the whole database.
    private func run(_ knownDataVersion: String? = nil) async -> UpdateResult {
        // A sound copy is here already, so the app need not wait for another to have one it can read.
        let isMended = copies.value.read?.isDamaged == true && swapIn()
        var result: UpdateResult
        do {
            hasFetchedManifest = false
            hasRunOutOfRoom = false
            if let knownDataVersion, let newest = copies.value.newest, newest.info.dataVersion == knownDataVersion, !newest.isDamaged {
                storeAgain()
                result = answer(.upToDate)
            } else {
                result = try await check()
            }
        } catch let stop as Stop {
            result = answer(.failed, reason: stop.reason, message: stop.message)
        } catch let error as Unsupported {
            result = answer(.formatUnsupported, message: error.message)
        } catch {
            result = answer(.failed, reason: .parse, message: Self.describe(error))
        }
        // Until an update moves to a newer release, a stored file that did not
        // open stays named: a manifest that offers nothing newer than the open
        // copy says nothing about that file, which may be newer than both.
        if result.stored == true { unopened = nil }
        // One that was stopped or could not fetch the manifest is not noted, or an app that lets go of its
        // Places early, or was opened with no signal, would not check again for an hour.
        if isMended, result.status == .upToDate { result = answer(.updated, stored: !isUnstored) }
        if hasFetchedManifest, !Task.isCancelled, let data = try? JSONEncoder().encode(Checked(checked_at: (Date().timeIntervalSince1970 * 1000).rounded(), full: hasRunOutOfRoom || isUnstored ? true : nil)) {
            // Without it the next opening checks again, which is harmless.
            try? store.write(data, to: Key.checked)
            if let open = copies.value.newest, open.isDamaged { remember(open.file + Key.triedSuffix, as: Key.damaged) }
        }
        return result
    }

    private func answer(_ status: UpdateResult.Status, reason: UpdateFailure? = nil, stored: Bool? = nil, message: String? = nil) -> UpdateResult {
        let copies = copies.value
        let isReady = copies.waiting != nil && (status == .updated || status == .upToDate)
        return UpdateResult(isReady ? .ready : status, dataVersion: copies.read?.info.dataVersion ?? "", waitingVersion: copies.waiting?.info.dataVersion, reason: reason, stored: stored, message: message)
    }

    private func check() async throws -> UpdateResult {
        let json = try await step(.network) { try await self.settings.downloader.data(from: self.settings.manifestURL) }
        hasFetchedManifest = true
        let manifest: Manifest
        do {
            manifest = try Manifest(json: json)
        } catch let error as ReleaseError where error.problem == .format {
            return answer(.formatUnsupported, message: error.message)
        } catch {
            throw Stop(reason: .manifest, message: Self.describe(error))
        }
        guard let layout = manifest.layoutVersion, settings.layouts.contains(layout) else {
            let found = manifest.layoutVersion.map { "layout_version \($0) is not one" } ?? "the manifest has no layout_version"
            return answer(.formatUnsupported, message: "\(found) this package reads (\(layoutsRead))")
        }
        guard let database = manifest.database else { throw Stop(reason: .manifest, message: "the manifest has no database") }
        guard let home = manifest.home else { throw Stop(reason: .manifest, message: "the manifest's database url is not https, or not one that is safe to fetch") }

        if hasUnreadPointer, let pointer = try? Self.readPointer(in: store) {
            // It can be read by now, and what it names was passed over: treated as a stored file that did not open.
            hasUnreadPointer = false
            unopened = Self.storedFile(pointer)
        }
        let open = copies.value.newest
        if let open {
            if manifest.release.dataVersion == open.info.dataVersion, layout == open.info.layoutVersion, !open.isDamaged {
                storeAgain()
                return answer(.upToDate)
            }
            // An older release marked latest is never taken: it would bring back what later releases changed or took out.
            if manifest.release.isOlder(than: open.info.id) { return answer(.olderRelease) }
            // Nor one no newer than a stored file that did not open: taking it
            // would name it in place of that file. With nothing open, any release beats none.
            if let release = unopened?.release, manifest.release.dataVersion == release.dataVersion || manifest.release.isOlder(than: release) {
                return answer(.olderRelease)
            }
        }

        let attempt = "\(manifest.release.dataVersion) \(database.sha256)"
        var next: OpenRelease?
        var applyError: String?
        if let open, !open.isDamaged, open.info.layoutVersion == layout, recall(Key.applyFailed) != attempt,
            let path = ChangesetPath.shortest(manifest.changesets, from: open.info.dataVersion, to: manifest.release.dataVersion),
            ChangesetPath.isWorthTaking(path, insteadOf: database) {
            (next, applyError) = try await apply(path, home, to: open, reaching: manifest.release, attempt)
        }
        do {
            let release: OpenRelease
            if let next { release = next } else { release = try await downloadWhole(manifest, database, home, attempt) }
            await lay(over: release)
            if Task.isCancelled {
                release.removeWhenClosed()
                throw Stop(reason: .network, message: "the update was stopped")
            }
            return take(release, applyError)
        } catch where applyError != nil {
            let extra = " (after the changesets did not apply: \(applyError!))"
            switch error {
            case let stop as Stop: throw Stop(reason: stop.reason, message: stop.message + extra)
            case let error as Unsupported: throw Unsupported(message: error.message + extra)
            default: throw error
            }
        }
    }

    /// Lays the app's own data over a release nobody reads yet. One that cannot be read says so to the first who reads it.
    private func lay(over release: OpenRelease?) async {
        guard let release, !own.value.isEmpty else { return }
        await offload { [own] in _ = try? release.laid { own.value } }
    }

    /// Swaps in the release that waits, and answers whether one did. The one it takes over from goes with its last reader.
    nonisolated func swapIn() -> Bool {
        copies.withLock { copies in
            guard let waiting = copies.waiting else { return false }
            copies = Copies(read: waiting)
            return true
        }
    }

    /// Makes a release that has been checked the open one, or the one that waits, and the one the next launch opens.
    private func take(_ release: OpenRelease, _ applyError: String?) -> UpdateResult {
        let previous = copies.withLock { copies in
            let previous = copies.newest
            // One found damaged gives way at once, as the app can read nothing from the damaged part of it.
            if settings.holdsUpdates, let read = copies.read, !read.isDamaged { copies.waiting = release } else { copies = Copies(read: release) }
            return previous
        }
        var storageError: String?
        do {
            try Self.writePointer(to: release, in: store)
            hasUnreadPointer = false
            // Kept when the pointer still names it, for the next launch.
            previous?.removeWhenClosed()
        } catch {
            storageError = Self.describe(error)
            // The next launch opens the old copy, and would download the same release again at every check.
            hasRunOutOfRoom = true
            // It would find that copy damaged anew, which skips the wait.
            if let previous, previous.isDamaged { remember(previous.file + Key.triedSuffix, as: Key.damaged) }
            // Only the last stored release may still be named, unless a write that failed took effect all the same.
            if isUnstored, let previous, isUnnamed(previous.file) { previous.removeWhenClosed() } else { replace(previous) }
        }
        if storageError == nil, isUnstored { letGoOfReplaced() }
        if storageError == nil, let unopened { store.remove(unopened.file) }
        isUnstored = storageError != nil
        remember(nil, as: Key.applyFailed)
        remember(nil, as: Key.databaseFailed)
        // A reader may already have found the new one damaged.
        if storageError == nil, recall(Key.damaged) != release.file { remember(nil, as: Key.damaged) }
        let messages = [applyError.map { "the changesets did not apply (\($0)), so the whole database was downloaded" }, storageError].compactMap { $0 }
        return answer(.updated, stored: storageError == nil, message: messages.isEmpty ? nil : messages.joined(separator: "; "))
    }

    /// Names the newest release for the next launch when that failed before, on a full disk say.
    private func storeAgain() {
        guard isUnstored, let open = copies.value.newest, (try? Self.writePointer(to: open, in: store)) != nil else { return }
        isUnstored = false
        hasUnreadPointer = false
        letGoOfReplaced()
        if let unopened { store.remove(unopened.file) }
        unopened = nil
    }

    /// Whether the pointer certainly does not name a file.
    private func isUnnamed(_ file: String) -> Bool {
        do { return try Self.readPointer(in: store)?.file != file } catch { return false }
    }

    private func replace(_ stored: OpenRelease?) {
        if let stored { replaced.append((stored.file, Weak(stored.connection))) }
    }

    /// Removes the files kept for the next launch once a newer one has been named in their
    /// place. Never under a reader: Apple's SQLite fails its next read when its file has gone.
    private func letGoOfReplaced() {
        for (file, connection) in replaced {
            if let connection = connection.value { connection.whenClosed { [store] in store.remove(file) } } else { store.remove(file) }
        }
        replaced = []
    }

    /// Downloads a path of changesets and applies them to a copy of the open
    /// database, which is never written itself. No release when they did not
    /// lead to the manifest's, with an error when one was damaged or they did not apply.
    private func apply(_ path: [ChangesetEntry], _ home: Downloads, to open: OpenRelease, reaching release: ReleaseID, _ attempt: String) async throws -> (OpenRelease?, String?) {
        let file = Self.newDatabaseName()
        let unpacked = path.indices.map { "changeset-\(file)-\($0).bin" }
        defer { unpacked.forEach(store.remove) }
        do {
            for (entry, name) in zip(path, unpacked) { try await fetch(entry.file, home, unpackedTo: name) }
        } catch let stop as Stop where stop.reason == .checksum || stop.reason == .gunzip {
            return (nil, stop.message)
        }
        do {
            try await step(.storage) { [store] in try await offload { try store.copy(store.url(open.file), to: file) } }
            do {
                try await offload { [store] in try store.apply(unpacked, to: file) }
            } catch {
                // A full disk says nothing about the changesets, and the whole database would need more room.
                if (error as? SQLiteError)?.isStorage == true || Self.isDiskFull(error) {
                    hasRunOutOfRoom = Self.isDiskFull(error)
                    throw Stop(reason: .storage, message: Self.describe(error))
                }
                store.remove(file)
                // Changesets that fail to apply once fail the same way again.
                remember(attempt, as: Key.applyFailed)
                return (nil, Self.describe(error))
            }
            let applied = try? await offload { [store, settings] in try Self.open(file, .download, store, settings.layouts) }
            if let applied, applied.info.dataVersion == release.dataVersion { return (applied, nil) }
            // Changesets that led anywhere else: start again from the whole database.
            store.remove(file)
            return (nil, nil)
        } catch {
            store.remove(file)
            throw error
        }
    }

    /// Downloads, checks, unpacks and opens a manifest's whole database.
    private func downloadWhole(_ manifest: Manifest, _ database: ManifestFile, _ home: Downloads, _ attempt: String) async throws -> OpenRelease {
        // What this package reads goes in the remembered failure too, so an upgrade that reads more tries again.
        let key = "\(attempt) \(Places.supportedFormatVersion) \(layoutsRead)"
        let held = recall(Key.databaseFailed)
        if held == "parse \(key)" {
            throw Stop(reason: .parse, message: "an earlier update found this manifest's database does not hold \(manifest.release.dataVersion), so it is not downloaded again until the manifest changes")
        }
        if held == "format \(key)" {
            throw Unsupported(message: "an earlier update found this manifest's database is of a format or layout this package does not read, so it is not downloaded again until the manifest changes")
        }
        let file = Self.newDatabaseName()
        do {
            try await fetch(database, home, unpackedTo: file)
            let next: OpenRelease
            do {
                next = try await offload { [store, settings] in try Self.open(file, .download, store, settings.layouts) }
                guard next.info.dataVersion == manifest.release.dataVersion else {
                    throw ReleaseError(problem: .parse, message: "the downloaded database holds \(next.info.dataVersion), the manifest names \(manifest.release.dataVersion)")
                }
                do {
                    try await offload { [store] in try store.checkPages(of: file) }
                } catch let error as FileStore.Damaged {
                    throw ReleaseError(problem: .parse, message: "the downloaded database is damaged: \(error.description)")
                }
            } catch let error as ReleaseError {
                // The file is what the manifest describes, so downloading it again would end the same way.
                remember("\(error.problem == .format ? "format" : "parse") \(key)", as: Key.databaseFailed)
                if error.problem == .format { throw Unsupported(message: error.message) }
                throw Stop(reason: .parse, message: error.message)
            } catch {
                throw Stop(reason: .parse, message: "the downloaded database could not be read: \(Self.describe(error))")
            }
            return next
        } catch {
            store.remove(file)
            throw error
        }
    }

    /// Downloads a file, checks its size and SHA-256 against the manifest, and unpacks it.
    private func fetch(_ entry: ManifestFile, _ home: Downloads, unpackedTo name: String) async throws {
        // Checked before `rewriteURL` sees it, so a bad entry cannot send the app to another host or repository.
        guard home.contains(entry.url), let listed = URL(string: entry.url) else {
            throw Stop(reason: .manifest, message: "\(entry.file) url is not https under the release downloads the manifest's files are in")
        }
        let url = settings.rewriteURL?(listed) ?? listed
        guard url.isHTTPS else { throw Stop(reason: .manifest, message: "\(entry.file) url is not https") }
        let packed = "download-\(name).gz"
        defer { store.remove(packed) }
        try await step(.network) { [store, settings] in try await settings.downloader.download(from: url, to: store.url(packed)) }
        let found = try await step(.storage) { [store] in try await offload { try store.check(packed) } }
        guard found.bytes == entry.bytes else {
            throw Stop(reason: .checksum, message: "\(entry.file) is \(found.bytes) bytes, the manifest says \(entry.bytes)")
        }
        guard found.sha256 == entry.sha256 else {
            throw Stop(reason: .checksum, message: "\(entry.file) has SHA-256 \(found.sha256), the manifest says \(entry.sha256)")
        }
        try await step(.storage) { [store] in
            do {
                try await offload { try store.gunzip(packed, to: name, limit: entry.unpackedBytes) }
            } catch let error as FileStore.Damaged {
                throw Stop(reason: .gunzip, message: error.description)
            }
        }
    }

    /// Runs a step, answering a failure as `reason`, and stops after it when the run was cancelled.
    private func step<T: Sendable>(_ reason: UpdateFailure, _ body: @Sendable () async throws -> T) async throws -> T {
        do {
            let value = try await body()
            try Task.checkCancellation()
            return value
        } catch {
            if Task.isCancelled { throw Stop(reason: .network, message: "the update was stopped") }
            if Self.isDiskFull(error) { hasRunOutOfRoom = true }
            throw error as? Stop ?? Stop(reason: Self.isDiskFull(error) ? .storage : reason, message: Self.describe(error))
        }
    }

    /// Whether an error, or one it came from, says the disk is full, whatever the step was.
    private static func isDiskFull(_ error: any Error) -> Bool {
        if let error = error as? SQLiteError { return error.isFull }
        var next: NSError? = error as NSError
        for _ in 0..<5 {
            guard let error = next else { return false }
            switch error.domain {
            case NSPOSIXErrorDomain where error.code == Int(ENOSPC) || error.code == Int(EDQUOT): return true
            case NSCocoaErrorDomain where error.code == CocoaError.Code.fileWriteOutOfSpace.rawValue: return true
            default: next = error.userInfo[NSUnderlyingErrorKey] as? NSError
            }
        }
        return false
    }

    /// Remembers that a read found a release's file damaged, so that this launch's next check, and the next launch, replace it.
    /// Written before the read throws, as the app may not outlive the error.
    nonisolated func noteDamage(to release: OpenRelease) {
        release.markDamaged()
        // One a newer copy waits to take over from matters only while the next launch would open it.
        guard copies.value.newest === release || (try? Self.readPointer(in: store))?.file == release.file else { return }
        let noted = (try? store.read(Key.damaged)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) }
        if noted == release.file || noted == release.file + Key.triedSuffix { return }
        try? store.write(Data(release.file.utf8), to: Key.damaged)
    }

    // MARK: The folder

    private var layoutsRead: String { settings.layouts.map(String.init).joined(separator: ",") }

    private static func newDatabaseName() -> String {
        "ocdb-\(UUID().uuidString.lowercased()).db"
    }

    /// Whether a name is a plain one such as `newDatabaseName` or the JavaScript package makes: a pointer never leads out of the folder.
    private static func isDatabase(_ name: String) -> Bool {
        name.hasPrefix("ocdb-") && name.hasSuffix(".db") && name.utf8.count > 8 && name.utf8.dropFirst(5).dropLast(3).allSatisfy(isPlain)
    }

    private static func isPlain(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"): true
        default: false
        }
    }

    /// What the pointer names, or nil when it names nothing. Throws when it is there but cannot be read, tried twice.
    private static func readPointer(in store: FileStore) throws -> Pointer? {
        let data: Data?
        do { data = try store.read(Key.pointer) } catch { data = try store.read(Key.pointer) }
        guard let data, let pointer = try? JSONDecoder().decode(Pointer.self, from: data), isDatabase(pointer.file) else { return nil }
        return pointer
    }

    private static func pointer(in store: FileStore) -> Pointer? { (try? readPointer(in: store)) ?? nil }

    private static func storedFile(_ pointer: Pointer) -> StoredFile {
        (pointer.file, pointer.data_version.map { ReleaseID(dataVersion: $0, generated: pointer.generated) })
    }

    private static func writePointer(to release: OpenRelease, in store: FileStore) throws {
        try store.write(JSONEncoder().encode(Pointer(file: release.file, data_version: release.info.dataVersion, generated: release.info.generated)), to: Key.pointer)
    }

    /// Whether the package made a file: a database, its journals or a temporary download.
    private static func isOwn(_ name: String) -> Bool {
        name.hasPrefix("download-") || name.hasPrefix("changeset-") || ["", "-journal", "-wal", "-shm"].contains { name.hasSuffix($0) && isDatabase(String(name.dropLast($0.count))) }
    }

    /// Removes the package's own files that a stopped run left behind, but
    /// never the open database or the one the pointer names, and nothing while
    /// that cannot be read. Called before a
    /// run started by opening can have made files of its own.
    private func tidy() {
        guard let pointer = try? Self.readPointer(in: store).map(\.file) ?? "" else { return }
        let kept = [copies.value.read?.file, pointer.isEmpty ? nil : pointer].compactMap { $0 }
        for name in store.list() where Self.isOwn(name) && !kept.contains(where: { name == $0 || name.hasPrefix("\($0)-") }) { store.remove(name) }
    }

    private func recall(_ key: String) -> String? {
        // Readers write the note of damage themselves, so it is read each time.
        if key != Key.damaged, let held = remembered[key] { return held }
        let held = (try? store.read(key)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) }
        remembered[key] = .some(held)
        return held
    }

    private func remember(_ value: String?, as key: String) {
        guard recall(key) != value else { return }
        remembered[key] = .some(value)
        // Kept in memory when it cannot be written: at worst the work is tried once more after a restart.
        if let value { try? store.write(Data(value.utf8), to: key) } else { store.remove(key) }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case let error as ReleaseError: error.message
        case let error as SQLiteError: error.message
        case let error as LocalizedError: error.errorDescription ?? "\(error)"
        case let error as CustomStringConvertible: error.description
        default: error.localizedDescription
        }
    }
}

extension URL {
    var isHTTPS: Bool { scheme?.lowercased() == "https" && !(host ?? "").isEmpty }
}

/// Holds something only as long as another does.
private struct Weak<Value: AnyObject> {
    weak var value: Value?
    init(_ value: Value) { self.value = value }
}

/// Runs slow file and database work off Swift's own small pool of threads.
func offload<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result(catching: work)) }
    }
}

/// `offload` for work that cannot fail.
func offload<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
    }
}
