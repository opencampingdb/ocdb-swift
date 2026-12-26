import Foundation

extension BundledRelease {
    /// Downloads the latest release for an app to ship: `manifest.json` and
    /// `ocdb.sqlite.gz`, checked and opened once as an update is, into a folder that is made
    /// if need be. Answers the release's `data_version`. Used by `ocdb-bundle`.
    package static func download(to folder: URL, manifestURL: URL = Places.defaultManifestURL, downloader: any ReleaseDownloader = URLSessionDownloader()) async throws -> String {
        guard Downloads(containing: manifestURL.absoluteString) != nil else { throw PlacesError.invalidArgument("the manifest url must be https") }
        let json = try await downloader.data(from: manifestURL)
        let manifest: Manifest
        do { manifest = try Manifest(json: json) } catch let error as ReleaseError { throw PlacesError.unreadable(error.message) }
        guard let layout = manifest.layoutVersion, Places.supportedLayoutVersions.contains(layout) else { throw PlacesError.unreadable("the release's database is of a layout this package does not read") }
        guard let database = manifest.database, manifest.home != nil, let url = URL(string: database.url) else { throw PlacesError.unreadable("the manifest has no database on https") }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent("ocdb.sqlite.gz.download")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await downloader.download(from: url, to: temporary)
        let found = try FileStore.check(temporary)
        guard found.bytes == database.bytes, found.sha256 == database.sha256 else { throw PlacesError.unreadable("\(database.file) does not match the manifest") }
        // Opened as an app would open it, so one it would refuse is never shipped.
        let trial = FileManager.default.temporaryDirectory.appendingPathComponent("ocdb-bundle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: trial) }
        let store = try FileStore(folder: trial)
        do {
            try FileStore.gunzip(temporary, to: store.url("ocdb-trial.db"), limit: database.unpackedBytes)
            let release = try OpenRelease("ocdb-trial.db", in: store, source: .download, layouts: Places.supportedLayoutVersions)
            guard release.info.dataVersion == manifest.release.dataVersion else { throw ReleaseError(problem: .parse, message: "it holds \(release.info.dataVersion)") }
        } catch let error as ReleaseError {
            throw PlacesError.unreadable("the database of \(manifest.release.dataVersion) cannot be used: \(error.message)")
        }
        // The manifest goes first and comes back last, so a run that stops half way never leaves two that do not match.
        let target = folder.appendingPathComponent("ocdb.sqlite.gz")
        let targetManifest = folder.appendingPathComponent("manifest.json")
        for old in [targetManifest, target] where FileManager.default.fileExists(atPath: old.path) { try FileManager.default.removeItem(at: old) }
        try FileManager.default.moveItem(at: temporary, to: target)
        try json.write(to: targetManifest, options: .atomic)
        return manifest.release.dataVersion
    }
}
