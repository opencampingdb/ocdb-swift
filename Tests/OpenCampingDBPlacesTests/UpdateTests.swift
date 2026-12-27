import Foundation
import Testing

@testable import OpenCampingDBPlaces

private let manifest = manifestURL.absoluteString

@Suite struct UpdateTests {
    // MARK: Moving to a newer release

    @Test func downloadsNothingButTheManifestWhenUpToDate() async throws {
        let first = try await Opened()
        #expect(await first.places.update() == UpdateResult(.upToDate, dataVersion: dataVersion(1)))
        #expect(first.server.requests == [manifest])
    }

    @Test func appliesAChangesetAndDownloadsNothingElse() async throws {
        let first = try await Opened()
        let next = try first.server.publish(TestRelease(Edits(n: 2, places: release2Places(), from: [first.release])))
        #expect(await first.places.update() == updated2)
        #expect(first.server.requests == [manifest, next.changesetURLs[0]])
        #expect(first.store.applied.value == [1])
        #expect(try first.places.count() == 9)
        #expect(try first.places.get(ID.namedCamp)?.name == "Wattle Flat Camping Area")
        #expect(try first.places.near(latitude: -35, longitude: 149, radiusKm: 1).count == 2)
        #expect(first.places.info.source == .download)
        #expect(try first.folder.files == first.folder.expected())

        first.server.setOffline(true)
        let (reopened, _) = try await launch(first.folder, first.server)
        #expect(reopened.dataVersion == dataVersion(2))
        #expect(try reopened.get(ID.added)?.name == "New Camp")
    }

    @Test func followsAPathOfSeveralChangesetsPreferringADailyOne() async throws {
        let first = try await Opened()
        let two = try TestRelease(Edits(n: 2, places: release2Places(), from: [first.release]))
        let three = try first.server.publish(TestRelease(Edits(n: 3, places: Array(release2Places().dropFirst()), from: [two], daily: [first.release], carry: two)))
        #expect(await first.places.update().status == .updated)
        #expect(first.server.requests == [manifest, three.changesetURLs[1]])
        #expect(try first.places.get(ID.namedCamp) == nil)

        // From a fresh copy of release 1, release 4 is two files away.
        let four = try TestRelease(Edits(n: 4, places: release2Places(), from: [three], carry: three))
        let fresh = try await Opened()
        // The changesets match only the database they were made from.
        for release in [three, four] { try fresh.server.publish(release) }
        #expect(await fresh.places.update().dataVersion == dataVersion(4))
        #expect(fresh.server.requests == [manifest, three.changesetURLs[1], four.changesetURLs[0]])
        #expect(fresh.store.applied.value == [2])
        #expect(try fresh.places.count() == 9)
    }

    @Test func downloadsTheWholeDatabaseWhenThereIsNoPath() async throws {
        let first = try await Opened()
        let next = try first.server.publish(TestRelease(Edits(n: 2, places: release2Places())))
        #expect(await first.places.update() == updated2)
        #expect(first.server.requests == [manifest, next.databaseURL])
        #expect(try first.places.count() == 9)
        #expect(first.folder.databases.count == 1)
    }

    @Test func downloadsTheWholeDatabaseWhenTheChangesetsDoNotApplyAndDoesNotTryThemAgain() async throws {
        let first = try await Opened(faults: { $0.failsApply = true })
        let next = try first.server.publish(TestRelease(Edits(n: 2, places: release2Places(), from: [first.release])))
        first.server.damage(next.databaseURL)
        let failed = await first.places.update()
        #expect(failed.status == .failed)
        #expect(failed.reason == .checksum)
        #expect(failed.message?.contains("the changesets did not apply: the apply failed") == true)
        #expect(first.places.dataVersion == dataVersion(1))
        #expect(first.server.requests == [manifest, next.changesetURLs[0], next.databaseURL])
        #expect(first.folder.databases.count == 1)

        first.server.repair(next.databaseURL)
        first.server.forgetRequests()
        // After a restart too.
        let (places, _) = try await launch(first.folder, first.server)
        #expect(await places.update() == updated2)
        #expect(first.server.requests == [manifest, next.databaseURL])
        #expect(!first.folder.files.contains("apply-failed.txt"))
    }

    @Test func downloadsTheWholeDatabaseWhenAChangesetWasMadeFromOtherData() async throws {
        let first = try await Opened()
        // Made from a release 1 that is not the one the device has.
        let other = try TestRelease(Edits(places: Array(release2Places())))
        let next = try first.server.publish(TestRelease(Edits(n: 2, places: fixturePlaces(), from: [other])))
        let result = await first.places.update()
        #expect(result.status == .updated)
        #expect(result.message?.contains("met a conflict") == true)
        #expect(first.server.requests == [manifest, next.changesetURLs[0], next.databaseURL])
        #expect(try first.places.count() == 8)
    }

    @Test func downloadsTheWholeDatabaseWhenChangesetsLeadElsewhere() async throws {
        let first = try await Opened()
        let two = try TestRelease(Edits(n: 2, from: [first.release]))
        let three = try first.server.publish(TestRelease(Edits(n: 3, places: release2Places(), edit: { manifest in
            var entry = (two.manifest["changesets"] as! [JSONObject])[0]
            entry["to"] = dataVersion(3)
            manifest["changesets"] = [entry]
        })))
        first.server.serve(two.changesetURLs[0], two.files[two.changesetURLs[0]]!)
        #expect(await first.places.update() == UpdateResult(.updated, dataVersion: dataVersion(3), stored: true))
        #expect(first.server.requests == [manifest, two.changesetURLs[0], three.databaseURL])
        #expect(first.folder.databases.count == 1)
    }

    // MARK: Keeping the last good copy

    @Test func refusesALayoutOrFormatItDoesNotRead() async throws {
        let first = try await Opened()
        for edits in [Edits(n: 2, layout: 5), Edits(n: 3, layout: 4), Edits(n: 4, formatVersion: 14)] {
            try first.server.publish(TestRelease(edits))
            #expect(await first.places.update().status == .formatUnsupported)
        }
        #expect(first.server.requests == [manifest, manifest, manifest])
        #expect(try await launch(first.folder, first.server).places.dataVersion == dataVersion(1))
    }

    @Test func refusesADatabaseWhoseOwnFormatOrLayoutItDoesNotReadAndDoesNotDownloadItAgain() async throws {
        for edits in [Edits(n: 2, formatVersion: 14, manifestFormat: 13), Edits(n: 2, layout: 4, manifestLayout: 3)] {
            let first = try await Opened()
            let next = try first.server.publish(TestRelease(edits))
            let result = await first.places.update()
            #expect(result.status == .formatUnsupported)
            #expect(result.dataVersion == dataVersion(1))
            #expect(first.server.requests == [manifest, next.databaseURL])
            first.server.forgetRequests()
            #expect(await first.places.update().status == .formatUnsupported)
            #expect(first.server.requests == [manifest])
            #expect(try first.places.count() == 8)
            #expect(first.folder.databases.count == 1)
        }
    }

    @Test func downloadsADatabaseAgainAfterAnUpgradeThatReadsItsLayout() async throws {
        let first = try await Opened()
        let next = try first.server.publish(TestRelease(Edits(n: 2, layout: 5, manifestLayout: 3)))
        #expect(await first.places.update().status == .formatUnsupported)
        first.server.forgetRequests()
        let (upgraded, _) = try await launch(first.folder, first.server, layouts: [3, 5])
        #expect(await upgraded.update() == updated2)
        #expect(first.server.requests == [manifest, next.databaseURL])
    }

    @Test func doesNotDownloadADatabaseAgainThatDidNotHoldTheManifestsRelease() async throws {
        let first = try await Opened()
        let wrong = try first.server.publish(TestRelease(Edits(n: 2, manifestVersion: dataVersion(3))))
        #expect(await first.places.update().reason == .parse)
        #expect(first.server.requests == [manifest, wrong.databaseURL])
        first.server.forgetRequests()
        let second = await first.places.update()
        #expect(second.reason == .parse)
        #expect(second.message?.contains("not downloaded again until the manifest changes") == true)

        // After a restart too.
        let (restarted, _) = try await launch(first.folder, first.server)
        #expect(await restarted.update().reason == .parse)
        #expect(first.server.requests == [manifest, manifest])

        // A new manifest is tried.
        let fixed = try first.server.publish(TestRelease(Edits(n: 4)))
        first.server.forgetRequests()
        #expect(await restarted.update().status == .updated)
        #expect(first.server.requests == [manifest, fixed.databaseURL])
    }

    @Test func keepsTheOpenCopyWhenADownloadIsDamagedOrStopsShort() async throws {
        let first = try await Opened()
        let next = try first.server.publish(TestRelease(Edits(n: 2, places: release2Places(), from: [first.release])))
        first.server.damage(next.databaseURL)
        first.server.damage(next.changesetURLs[0])
        #expect(await first.places.update().reason == .checksum)
        #expect(try first.places.get(ID.namedCamp)?.name == "Wattle Flat Camp")

        let whole = try first.server.publish(TestRelease(Edits(n: 3, places: release2Places())))
        let full = whole.files[whole.databaseURL]!
        first.server.serve(whole.databaseURL, full.prefix(100))
        #expect(await first.places.update().reason == .checksum)
        #expect(try first.folder.files == first.folder.expected())
        // A download that stopped short is tried again.
        first.server.serve(whole.databaseURL, full)
        #expect(await first.places.update().status == .updated)
    }

    @Test func downloadsTheWholeDatabaseWhenAChangesetIsDamaged() async throws {
        for isGzip in [true, false] {
            let first = try await Opened()
            var next = try TestRelease(Edits(n: 2, places: release2Places(), from: [first.release]))
            if !isGzip {
                var entry = (next.manifest["changesets"] as! [JSONObject])[0]
                entry["bytes"] = 5
                entry["sha256"] = sha256(Data("plain".utf8))
                next.manifest["changesets"] = [entry]
                next.files[next.changesetURLs[0]] = Data("plain".utf8)
            }
            try first.server.publish(next)
            if isGzip { first.server.damage(next.changesetURLs[0]) }
            let result = await first.places.update()
            #expect(result.status == .updated)
            #expect(result.message?.contains("so the whole database was downloaded") == true)
            #expect(first.server.requests == [manifest, next.changesetURLs[0], next.databaseURL])
            #expect(try first.places.count() == 9)
            #expect(try first.folder.files == first.folder.expected())
        }
    }

    // MARK: A damaged copy

    /// Release 1 with places enough to fill many pages, its stored copy damaged in the middle, where opening does not look.
    private func damaged() async throws -> (folder: TemporaryFolder, server: Server, release: TestRelease, places: [JSONObject]) {
        let places = try (0..<400).map { i in
            var place = try fixturePlaces()[0]
            place["id"] = "ocdb_01J0000000000000000000\(padded(i, 4))"
            return place
        }
        let (folder, server) = (try TemporaryFolder(), Server())
        let release = try server.publish(TestRelease(Edits(places: places)))
        do { _ = try await launch(folder, server) }
        let file = folder.url.appendingPathComponent(try folder.named())
        var bytes = try Data(contentsOf: file)
        let middle = bytes.count / 2 / 4096 * 4096
        bytes.replaceSubrange(middle..<middle + 80 * 1024, with: Data(count: 80 * 1024))
        try bytes.write(to: file)
        server.forgetRequests()
        return (folder, server, release, places)
    }

    @Test func downloadsAgainACopyAReadFoundDamaged() async throws {
        let (folder, server, release, _) = try await damaged()
        let (places, _) = try await launch(folder, server)
        #expect(throws: PlacesError.self) { try places.all() }
        #expect(await places.update() == UpdateResult(.updated, dataVersion: dataVersion(1), stored: true))
        #expect(server.requests == [manifest, release.databaseURL])
        #expect(try places.all().count == 400)
        #expect(await places.update().status == .upToDate)
        #expect(try folder.files == folder.expected())
    }

    @Test func swapsInTheReleaseThatWaitsOnceTheOpenOneIsFoundDamaged() async throws {
        let (folder, server, _, many) = try await damaged()
        let (places, _) = try await launch(folder, server, holds: true)
        try server.publish(TestRelease(Edits(n: 2, places: many)))
        #expect(await places.update().status == .ready)
        #expect(throws: PlacesError.self) { try places.all() }
        #expect(await places.update() == UpdateResult(.updated, dataVersion: dataVersion(2), stored: true))
        #expect(try places.all().count == 400)
        #expect(await places.update().status == .upToDate)
    }

    @Test func swapsInTheReplacementOfADamagedCopyAtOnceThoughUpdatesAreHeld() async throws {
        let (folder, server, _, many) = try await damaged()
        let (places, _) = try await launch(folder, server, holds: true)
        #expect(throws: PlacesError.self) { try places.all() }
        try server.publish(TestRelease(Edits(n: 3, places: many)))
        #expect(await places.update() == UpdateResult(.updated, dataVersion: dataVersion(3), stored: true))
        #expect(places.waitingVersion == nil)
        #expect(try places.all().count == 400)
        try await eventually { folder.databases.count == 1 }
    }

    @Test func notesDamageToTheCopyTheNextLaunchOpensThoughANewerOneWaits() async throws {
        let (folder, server, _, many) = try await damaged()
        let (places, _) = try await launch(folder, server, holds: true, faults: { $0.failsPointer = true })
        try server.publish(TestRelease(Edits(n: 2, places: many)))
        let result = await places.update()
        #expect(result.status == .ready && result.stored == false)
        #expect(throws: PlacesError.self) { try places.all() }
        #expect(folder.files.contains("damaged.txt"))
    }

    @Test func aLaunchAfterACopyWasFoundDamagedReplacesIt() async throws {
        let (folder, server, release, _) = try await damaged()
        do {
            let (places, _) = try await launch(folder, server)
            #expect(throws: PlacesError.self) { try places.search("camp") }
            #expect(folder.files.contains("damaged.txt"))
        }
        // With no signal, from the same release in the app.
        server.setOffline(true)
        do {
            let (places, _) = try await launch(folder, server, bundled: release.bundled())
            #expect(places.info.source == .bundled)
            #expect(try places.all().count == 400)
        }

        // Else by a check, though the last was under an hour ago.
        let second = try await self.damaged()
        do {
            let (places, _) = try await launch(second.folder, second.server)
            #expect(throws: PlacesError.self) { try places.all() }
            #expect(second.folder.files.contains("damaged.txt"))
        }
        let (places, _) = try await launch(second.folder, second.server, checks: true)
        try await eventually { places.lastUpdate != nil }
        #expect(places.lastUpdate?.status == .updated)
        #expect(try places.all().count == 400)
        #expect(!second.folder.files.contains("damaged.txt"))
    }

    @Test func downloadsADamagedCopyOnceWhileItCannotBeStored() async throws {
        let (folder, server, release, _) = try await damaged()
        for launchNumber in 1...4 {
            let (places, _) = try await launch(folder, server, checks: true, faults: { $0.failsPointer = true })
            if launchNumber == 2 {
                try await eventually { places.lastUpdate?.stored == false }
                #expect(try places.all().count == 400)
            } else {
                try await Task.sleep(nanoseconds: 50_000_000)
                #expect(throws: PlacesError.self) { try places.all() }
            }
        }
        #expect(server.requests == [manifest, release.databaseURL])
    }

    @Test func triesOnceAtLaunchToReplaceADamagedCopy() async throws {
        let (folder, server, release, _) = try await damaged()
        for launchNumber in 1...4 {
            let (places, _) = try await launch(folder, server, checks: true, faults: { $0.failsUnpack = true })
            if launchNumber == 2 { try await eventually { places.lastUpdate?.reason == .storage } } else { try await Task.sleep(nanoseconds: 50_000_000) }
            #expect(throws: PlacesError.self) { try places.all() }
            #expect(folder.files.contains("damaged.txt"))
        }
        #expect(server.requests == [manifest, release.databaseURL])
        // The same release in the app still replaces it, unless it is damaged too.
        let bad = BundledRelease(manifest: try release.bundled().manifest, database: folder.url.appendingPathComponent(try folder.named()))
        #expect(try await launch(folder, server, bundled: bad).places.info.source == .storage)
        let copy = try TemporaryFolder()
        for file in folder.files { try FileManager.default.copyItem(at: folder.url.appendingPathComponent(file), to: copy.url.appendingPathComponent(file)) }
        #expect(try await launch(copy, server, bundled: release.bundled()).places.all().count == 400)

        // Asked to, it tries again.
        let (places, _) = try await launch(folder, server)
        #expect(await places.update().status == .updated)
        #expect(try places.all().count == 400)
    }

    @Test func refusesAPublishedDatabaseThatIsDamaged() async throws {
        let (folder, _, _, _) = try await damaged()
        let first = try await Opened()
        var next = try TestRelease(Edits(n: 1, places: release2Places()))
        // Its own release row and manifest agree, and so do its size and SHA-256.
        let packed = try gzip(Data(contentsOf: folder.url.appendingPathComponent(folder.named())))
        var entry = next.manifest["database"] as! JSONObject
        (entry["bytes"], entry["sha256"], entry["unpacked_bytes"]) = (packed.count, sha256(packed), nil)
        next.manifest["database"] = entry
        next.files[next.databaseURL] = packed
        try first.server.publish(next)
        let empty = try TemporaryFolder()
        #expect(await openFailure { _ = try await launch(empty, first.server) } == .failed(.parse))
        // Not downloaded again until the manifest changes.
        first.server.forgetRequests()
        #expect(await openFailure { _ = try await launch(empty, first.server) } == .failed(.parse))
        #expect(first.server.requests == [manifest])
        #expect(empty.databases.isEmpty)
    }

    @Test func neverCarriesDamageNoReadHasFoundIntoTheNextRelease() async throws {
        let (folder, server, release, records) = try await damaged()
        let next = try server.publish(TestRelease(Edits(n: 2, places: records, from: [release])))
        let (places, _) = try await launch(folder, server)
        let result = await places.update()
        #expect(result.status == .updated)
        #expect(server.requests == [manifest, next.changesetURLs[0], next.databaseURL])
        #expect(try places.all().count == 400)
    }

    // MARK: A full disk

    /// Fails downloads of data files as a system with no room does.
    private struct NoRoom: ReleaseDownloader {
        let server: Server
        let error: any Error
        func data(from url: URL) async throws -> Data { try await server.data(from: url) }
        func download(from url: URL, to file: URL) async throws { throw error }
    }

    @Test func aDownloadWithNoRoomIsAStorageFailure() async throws {
        let first = try await Opened()
        try first.server.publish(TestRelease(Edits(n: 2)))
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        for error in [CocoaError(.fileWriteOutOfSpace), full, NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotWriteToFile, userInfo: [NSUnderlyingErrorKey: full])] as [any Error] {
            let places = try await Places.open(folder: first.folder.url, checksForUpdates: false, manifestURL: manifestURL, downloader: NoRoom(server: first.server, error: error))
            #expect(await places.update().reason == .storage)
        }
        let places = try await Places.open(folder: first.folder.url, checksForUpdates: false, manifestURL: manifestURL, downloader: NoRoom(server: first.server, error: URLError(.timedOut)))
        #expect(await places.update().reason == .network)
    }

    @Test func waitsADayAfterRunningOutOfRoom() async throws {
        let first = try await Opened()
        first.store.failsUnpack = true
        try first.server.publish(TestRelease(Edits(n: 2)))
        #expect(await first.places.update().reason == .storage)
        let checked = first.folder.url.appendingPathComponent("last-check.json")
        #expect(try object(Data(contentsOf: checked))["full"] as? Bool == true)
        let now = Date().timeIntervalSince1970 * 1000
        for (hours, checks) in [(23.0, false), (25.0, true)] {
            try Data(#"{"checked_at":\#(now - hours * 3_600_000),"full":true}"#.utf8).write(to: checked)
            first.server.forgetRequests()
            let (places, _) = try await launch(first.folder, first.server, checks: true)
            if checks { try await eventually { places.lastUpdate?.status == .updated } } else {
                try await Task.sleep(nanoseconds: 100_000_000)
                #expect(first.server.requests.isEmpty)
            }
        }
        #expect(try object(Data(contentsOf: checked))["full"] == nil)
    }

    @Test func answersAFileThatChecksOutButIsNotGzip() async throws {
        let first = try await Opened()
        let next = try TestRelease(Edits(n: 2, edit: { manifest in
            var entry = manifest["database"] as! JSONObject
            entry["bytes"] = 5
            entry["sha256"] = sha256(Data("plain".utf8))
            manifest["database"] = entry
        }))
        try first.server.publish(next)
        first.server.serve(next.databaseURL, Data("plain".utf8))
        #expect(await first.places.update().reason == .gunzip)
    }

    @Test func keepsTheOpenCopyWhenTheManifestCannotBeRead() async throws {
        let first = try await Opened()
        for bad in ["", "[]", "{", "null", #"{"format_version": 13}"#, #"{"format_version": true, "data_version": "x"}"#, #"{"format_version": 13, "data_version": "x", "layout_version": 3}"#] {
            first.server.serve(manifest, Data(bad.utf8))
            #expect(await first.places.update().reason == .manifest, "\(bad)")
        }
        #expect(first.places.dataVersion == dataVersion(1))
    }

    @Test func answersA404AsNetworkNamingTheStatus() async throws {
        let first = try await Opened()
        let empty = Server()
        let (places, _) = try await launch(first.folder, empty)
        let result = await places.update()
        #expect(result.reason == .network)
        #expect(result.message?.contains("HTTP 404") == true)
    }

    @Test func neverMovesBackToAnOlderRelease() async throws {
        let first = try await Opened(Edits(n: 2, places: release2Places()))
        // A stale, replayed or re-pointed manifest names release 1, with a changeset back to it.
        try first.server.publish(TestRelease(Edits(n: 1, from: [first.release])))
        #expect(await first.places.update() == UpdateResult(.olderRelease, dataVersion: dataVersion(2)))
        #expect(first.server.requests == [manifest])
        #expect(try first.places.count() == 9)

        // Nor from a bundled copy newer than the latest release.
        let folder = try TemporaryFolder()
        let three = try TestRelease(Edits(n: 3))
        let (bundled, _) = try await launch(folder, first.server, bundled: three.bundled())
        #expect(await bundled.update() == UpdateResult(.olderRelease, dataVersion: dataVersion(3)))
        #expect(try await launch(folder, first.server).places.dataVersion == dataVersion(3))
    }

    @Test func answersAFullDiskAsStorageAndTriesTheChangesetsAgain() async throws {
        let first = try await Opened()
        let next = try first.server.publish(TestRelease(Edits(n: 2, places: release2Places(), from: [first.release])))
        first.store.failsUnpack = true
        #expect(await first.places.update().reason == .storage)
        first.store.failsUnpack = false

        first.store.failsApply = true
        first.store.applyError = SQLiteError(code: 13, message: "database or disk is full")
        #expect(await first.places.update().reason == .storage)
        first.store.failsApply = false
        first.server.forgetRequests()
        #expect(await first.places.update() == updated2)
        #expect(first.server.requests == [manifest, next.changesetURLs[0]])
        #expect(try first.folder.files == first.folder.expected())
    }

    @Test func ignoresAReleaseTimeMoreThanADayAhead() async throws {
        let first = try await Opened(Edits(n: 9, dataVersion: "20991201T000000Z-0000009", generated: "2099-12-01T00:00:00Z"))
        try first.server.publish(TestRelease(Edits(n: 2, places: release2Places())))
        #expect(await first.places.update() == updated2)
    }

    // MARK: A stored file that does not open

    @Test func keepsANewerStoredFileNamedWhenAnUpdateOffersNothingNewer() async throws {
        for (bundledN, manifestN, status) in [(1, 1, UpdateResult.Status.upToDate), (3, 1, .olderRelease), (1, 2, .olderRelease)] {
            let first = try await Opened(Edits(n: 4, places: release2Places()))
            let stored = try first.folder.named()
            try first.server.publish(TestRelease(Edits(n: manifestN)))
            let release = try TestRelease(Edits(n: bundledN))
            let (locked, _) = try await launch(first.folder, first.server, bundled: release.bundled(), faults: { $0.failsOpen = { $0 == stored } })
            #expect(locked.info.source == .bundled)
            #expect(await locked.update().status == status)
            #expect(try first.folder.named() == stored)

            first.server.setOffline(true)
            let (later, _) = try await launch(first.folder, first.server, bundled: release.bundled())
            #expect(later.info.source == .storage)
            #expect(later.dataVersion == dataVersion(4))
        }
    }

    @Test func letsAStoredFileThatDoesNotOpenGoOnceAnUpdateMovesOn() async throws {
        let first = try await Opened(Edits(n: 2, places: release2Places()))
        let stored = try first.folder.named()
        try first.server.publish(TestRelease(Edits(n: 3)))
        let one = try TestRelease()
        let (locked, _) = try await launch(first.folder, first.server, bundled: one.bundled(), faults: { $0.failsOpen = { $0 == stored } })
        #expect(await locked.update().status == .updated)
        #expect(try first.folder.named() != stored)
        #expect(!first.folder.files.contains(stored))
        #expect(first.folder.databases.count == 1)
        first.server.setOffline(true)
        #expect(try await launch(first.folder, first.server, bundled: one.bundled()).places.dataVersion == dataVersion(3))
    }

    @Test func letsItGoOnlyOnceTheNewerReleaseIsStored() async throws {
        let first = try await Opened(Edits(n: 2))
        let stored = try first.folder.named()
        try first.server.publish(TestRelease(Edits(n: 3)))
        let one = try TestRelease()
        let (locked, store) = try await launch(first.folder, first.server, bundled: one.bundled(), faults: { $0.failsOpen = { $0 == stored }; $0.failsPointer = true })
        #expect(await locked.update().stored == false)
        #expect(try first.folder.named() == stored)
        #expect(first.folder.files.contains(stored))
        store.failsPointer = false
        #expect(await locked.update().status == .upToDate)
        #expect(try first.folder.databases == [first.folder.named()])
        #expect(try first.folder.named() != stored)
    }

    // MARK: Storing

    @Test func opensANewReleaseThatCannotBeStoredAndSaysSo() async throws {
        let first = try await Opened()
        try first.server.publish(TestRelease(Edits(n: 2, places: release2Places())))
        let (places, _) = try await launch(first.folder, first.server, faults: { $0.failsPointer = true })
        #expect(await places.update() == UpdateResult(.updated, dataVersion: dataVersion(2), stored: false, message: "disk full"))
        #expect(try places.count() == 9)
        #expect(try await launch(first.folder, first.server).places.dataVersion == dataVersion(1))
    }

    @Test func storesAReleaseOnTheNextCheckOnceItCan() async throws {
        let first = try await Opened()
        try first.server.publish(TestRelease(Edits(n: 2, places: release2Places())))
        let (places, store) = try await launch(first.folder, first.server, faults: { $0.failsPointer = true })
        #expect(await places.update().stored == false)
        // Launches wait a day, not an hour, as each would download it again.
        let checked = first.folder.url.appendingPathComponent("last-check.json")
        #expect(try object(Data(contentsOf: checked))["full"] as? Bool == true)
        #expect(await places.update().status == .upToDate)
        #expect(try object(Data(contentsOf: checked))["full"] as? Bool == true)
        // Something still reads the release that was stored: its file stays until that is done.
        store.failsPointer = false
        let stored = try first.folder.named()
        #expect(first.places.dataVersion == dataVersion(1))
        #expect(await places.update().status == .upToDate)
        #expect(try object(Data(contentsOf: checked))["full"] == nil)
        #expect(try first.folder.named() != stored)
        #expect(try first.folder.databases == [first.folder.named()])
        #expect(try places.count() == 9)
        #expect(try await launch(first.folder, first.server).places.dataVersion == dataVersion(2))
    }

    @Test func removesUnstoredReleasesOnceALaterOneIsStored() async throws {
        let first = try await Opened()
        let (places, store) = try await launch(first.folder, first.server, faults: { $0.failsPointer = true })
        for n in 2...3 {
            try first.server.publish(TestRelease(Edits(n: n)))
            #expect(await places.update().stored == false)
        }
        // Release 2 was never named, so only the stored release 1 and the open release 3 are kept.
        #expect(first.folder.databases.count == 2)
        store.failsPointer = false
        try first.server.publish(TestRelease(Edits(n: 4)))
        #expect(await places.update().stored == true)
        #expect(try first.folder.databases == [first.folder.named()])
    }

    @Test func neverRemovesAFileUnderAReader() async throws {
        let folder = try TemporaryFolder()
        let store = try FileStore(folder: folder.url)
        let release = try TestRelease()
        try FileManager.default.copyItem(at: release.database, to: store.url("ocdb-a.db"))
        var open: OpenRelease? = try OpenRelease("ocdb-a.db", in: store, source: .storage, layouts: [3])
        open?.removeWhenClosed()
        #expect(store.exists("ocdb-a.db"))
        _ = open
        open = nil
        #expect(!store.exists("ocdb-a.db"))
    }

    // MARK: Changesets that are not taken

    @Test(arguments: [
        "https://elsewhere.example.net/releases/data-20261202T000000Z/changeset.bin.gz",
        "https://example.org/other/data-20261202T000000Z/changeset.bin.gz",
        "https://example.org/releases/data-20261202T000000Z/../../other/changeset.bin.gz",
        "https://example.org/releases/%2E%2E/other/changeset.bin.gz",
        "https://example.org/releases/./x/changeset.bin.gz",
        "https://example.org/releases/a\\b/changeset.bin.gz",
        "https://user@example.org/releases/data-20261202T000000Z/changeset.bin.gz",
        "http://example.org/releases/data-20261202T000000Z/changeset.bin.gz",
    ]) func neverFetchesAChangesetFromOutsideTheReleaseDownloads(_ url: String) async throws {
        let first = try await Opened()
        let next = try first.server.publish(TestRelease(Edits(n: 2, places: release2Places(), from: [first.release], edit: { manifest in
            var entry = (manifest["changesets"] as! [JSONObject])[0]
            entry["url"] = url
            manifest["changesets"] = [entry, "not an entry", 7] as [Any]
        })))
        #expect(await first.places.update().status == .updated)
        #expect(first.server.requests == [manifest, next.databaseURL])
    }

    @Test func takesAChangesetPastEntriesItCannotRead() async throws {
        let first = try await Opened()
        let next = try first.server.publish(TestRelease(Edits(n: 2, places: release2Places(), from: [first.release], edit: { manifest in
            manifest["changesets"] = [7, "text", [:] as JSONObject] + (manifest["changesets"] as! [Any])
        })))
        #expect(await first.places.update() == updated2)
        #expect(first.server.requests == [manifest, next.changesetURLs[0]])
    }

    // MARK: A pointer that fails

    @Test func keepsTheFileThePointerNamesWhenItsWriteFailedAfterTakingEffect() async throws {
        let first = try await Opened()
        let (places, store) = try await launch(first.folder, first.server, faults: { $0.failsPointerAfter = true })
        try first.server.publish(TestRelease(Edits(n: 2)))
        #expect(await places.update().stored == false)
        store.failsPointer = true
        for n in 3...4 {
            try first.server.publish(TestRelease(Edits(n: n)))
            #expect(await places.update().stored == false)
        }
        first.server.setOffline(true)
        #expect(try await launch(first.folder, first.server).places.dataVersion == dataVersion(2))
    }

    @Test func keepsOnlyTheOpenDatabaseWhileNoneCanBeNamed() async throws {
        let folder = try TemporaryFolder(), server = Server()
        try server.publish(TestRelease())
        let (places, _) = try await launch(folder, server, faults: { $0.failsPointer = true })
        for n in 2...4 {
            try server.publish(TestRelease(Edits(n: n)))
            #expect(await places.update().stored == false)
        }
        #expect(folder.databases.count == 1)
    }

    @Test(arguments: [true, false]) func keepsAStoredReleaseWhosePointerCannotBeReadForNow(writes: Bool) async throws {
        let first = try await Opened(Edits(n: 3))
        let one = try TestRelease(), two = try TestRelease(Edits(n: 2))
        let bundled = try one.bundled()
        let (places, store) = try await launch(first.folder, first.server, bundled: bundled, faults: {
            $0.failsPointerRead = true
            $0.failsPointer = !writes
        })
        #expect(places.dataVersion == dataVersion(1))
        // Readable again: a stale manifest does not take the stored release's place either.
        store.failsPointerRead = false
        try first.server.publish(two)
        #expect(await places.update().status == .olderRelease)
        first.server.setOffline(true)
        #expect(try await launch(first.folder, first.server, bundled: bundled).places.dataVersion == dataVersion(3))
    }

    @Test func neverTakesItsOwnNewPointerForAStoredReleaseItPassedOver() async throws {
        let first = try await Opened()
        let one = try TestRelease()
        let store = try FaultyStore(folder: first.folder.url)
        store.failsPointerRead = true
        let updater = try Updater(store: store, settings: Updater.Settings(bundled: one.bundled(), manifestURL: manifestURL, rewriteURL: nil, downloader: first.server, onUpdate: nil))
        try await updater.open(checksForUpdates: false)
        try first.server.publish(TestRelease(Edits(n: 2)))
        #expect(await updater.update().stored == true)
        store.failsPointerRead = false
        // What a query under way holds: its file goes only after it.
        let reader = try #require(updater.copies.value.read)
        try first.server.publish(TestRelease(Edits(n: 3)))
        #expect(await updater.update().stored == true)
        #expect(store.exists(reader.file))
        withExtendedLifetime(reader) {}
    }

    // MARK: When it checks

    @Test func checksOnOpeningAtMostOnceAnHour() async throws {
        let first = try await Opened()
        let results = Locked<[UpdateResult]>([])
        // The first launch has just checked.
        _ = try await launch(first.folder, first.server, checks: true, onUpdate: { result in results.withLock { $0.append(result) } })
        #expect(first.server.requests.isEmpty)

        try first.server.publish(TestRelease(Edits(n: 2, places: release2Places())))
        let hour = Date().timeIntervalSince1970 * 1000
        // Over an hour ago, and in a future a clock since put right was in.
        for at in [hour - 3_600_001, hour + 86_400_000] {
            try Data(#"{"checked_at":\#(at)}"#.utf8).write(to: first.folder.url.appendingPathComponent("last-check.json"))
            let (places, _) = try await launch(first.folder, first.server, checks: true, onUpdate: { result in results.withLock { $0.append(result) } })
            let before = results.value.count
            try await eventually { results.value.count > before || places.lastUpdate != nil }
            #expect(places.dataVersion == dataVersion(2))
        }
        #expect(first.server.requests.filter { $0 == manifest }.count == 2)
    }

    @Test func doesNotNoteACheckThatCouldNotFetchTheManifest() async throws {
        let first = try await Opened()
        let checked = first.folder.url.appendingPathComponent("last-check.json")
        try FileManager.default.removeItem(at: checked)
        first.server.setOffline(true)
        #expect(await first.places.update().reason == .network)
        #expect(!FileManager.default.fileExists(atPath: checked.path))
        first.server.setOffline(false)
        #expect(await first.places.update().status == .upToDate)
        #expect(FileManager.default.fileExists(atPath: checked.path))
    }

    @Test func opensAtOnceAndUpdatesAfterwards() async throws {
        let first = try await Opened()
        try FileManager.default.removeItem(at: first.folder.url.appendingPathComponent("last-check.json"))
        try first.server.publish(TestRelease(Edits(n: 2, places: release2Places(), from: [first.release])))
        first.server.hold(true)
        let results = Locked<[UpdateResult]>([])
        let (places, _) = try await launch(first.folder, first.server, checks: true, onUpdate: { result in results.withLock { $0.append(result) } })
        #expect(places.dataVersion == dataVersion(1))
        #expect(try places.count() == 8)
        #expect(places.lastUpdate == nil)
        first.server.hold(false)
        try await eventually { !results.value.isEmpty }
        #expect(results.value == [updated2])
        #expect(places.lastUpdate == updated2)
        #expect(try places.count() == 9)
    }

    @Test func sharesOneRunBetweenCallsMadeAtOnce() async throws {
        let first = try await Opened()
        try first.server.publish(TestRelease(Edits(n: 2, places: release2Places())))
        first.server.hold(true)
        let places = first.places
        let calls = (0..<3).map { _ in Task { await places.update() } }
        // Long enough for every call to have joined.
        try await Task.sleep(nanoseconds: 100_000_000)
        first.server.hold(false)
        for call in calls { #expect(await call.value == updated2) }
        #expect(first.server.requests.filter { $0 == manifest }.count == 1)
    }

    @Test func stopsWhenEveryCallIsCancelledButNotBefore() async throws {
        let first = try await Opened()
        try first.server.publish(TestRelease(Edits(n: 2, places: release2Places())))
        first.server.hold(true)
        let places = first.places
        let one = Task { await places.update() }
        try await eventually { first.server.requests.count == 1 }
        let two = Task { await places.update() }
        try await Task.sleep(nanoseconds: 50_000_000)
        one.cancel()
        try await Task.sleep(nanoseconds: 50_000_000)
        first.server.hold(false)
        #expect(await two.value == updated2)
        #expect(await one.value == updated2)

        try first.server.publish(TestRelease(Edits(n: 3)))
        first.server.hold(true)
        let alone = Task { await places.update() }
        try await eventually { first.server.requests.last == manifest && first.server.requests.count == 3 }
        alone.cancel()
        let stopped = await alone.value
        #expect(stopped.reason == .network)
        #expect(stopped.message == "the update was stopped")
        #expect(places.dataVersion == dataVersion(2))
        first.server.hold(false)
        #expect(await places.update().dataVersion == dataVersion(3))
    }

    @Test func startsANewRunForACallMadeWhileAStoppedOneEnds() async throws {
        // The first run stops at its unpacking until the test lets it go on. Opening unpacks too, before that.
        let (reached, goOn) = (Locked(false), Locked(true))
        let first = try await Opened(faults: {
            $0.beforeUnpack = {
                reached.set(true)
                while !goOn.value { Thread.sleep(forTimeInterval: 0.005) }
            }
        })
        reached.set(false)
        goOn.set(false)
        try first.server.publish(TestRelease(Edits(n: 2, places: release2Places())))
        let places = first.places
        let one = Task { await places.update() }
        try await eventually { reached.value }
        one.cancel()
        // Time for the updater to hear of it.
        try await Task.sleep(nanoseconds: 500_000_000)
        let two = Task { await places.update() }
        try await Task.sleep(nanoseconds: 50_000_000)
        goOn.set(true)
        #expect(await two.value == updated2)
        #expect(await one.value.message == "the update was stopped")
        #expect(first.folder.databases.count == 1)
    }

    @Test func stopsACheckWhenThePlacesIsLetGo() async throws {
        let first = try await Opened()
        try FileManager.default.removeItem(at: first.folder.url.appendingPathComponent("last-check.json"))
        try first.server.publish(TestRelease(Edits(n: 2)))
        first.server.hold(true)
        let results = Locked<[UpdateResult]>([])
        do { _ = try await launch(first.folder, first.server, checks: true, onUpdate: { result in results.withLock { $0.append(result) } }) }
        try await eventually { !results.value.isEmpty }
        #expect(results.value.first?.message == "the update was stopped")
        first.server.hold(false)
        // A check that was stopped does not count, so the next opening makes one.
        first.server.forgetRequests()
        let (again, _) = try await launch(first.folder, first.server, checks: true)
        try await eventually { again.lastUpdate != nil }
        #expect(again.dataVersion == dataVersion(2))
    }

    @Test func letsOnUpdateStartANewCheck() async throws {
        let first = try await Opened()
        let holder = Locked<Places?>(nil)
        let results = Locked<[UpdateResult.Status]>([])
        let (places, _) = try await launch(first.folder, first.server, onUpdate: { result in
            let count = results.withLock { $0.append(result.status); return $0.count }
            if count == 1, let places = holder.value { Task { await places.update() } }
        })
        holder.set(places)
        await places.update()
        try await eventually { results.value.count == 2 }
        #expect(first.server.requests == [manifest, manifest])
        holder.set(nil)
    }

    @Test func readersKeepTheReleaseTheyStartedWithWhileItIsReplaced() async throws {
        let first = try await Opened()
        let places = first.places
        try first.server.publish(TestRelease(Edits(n: 2, places: release2Places(), from: [first.release])))
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<200 {
                        do {
                            let near = try places.near(latitude: -35, longitude: 149, radiusKm: 5000)
                            #expect(near.count == 8 || near.count == 9)
                            #expect(try places.get(ID.merged)?.id == ID.kept)
                        } catch { Issue.record(error) }
                    }
                }
            }
            group.addTask { #expect(await places.update() == updated2) }
        }
        #expect(first.folder.databases.count == 1)
    }
}
