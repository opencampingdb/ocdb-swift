// Downloads the latest Open Camping DB release for an app to ship, so its
// first launch works with no network:
//
//   swift run ocdb-bundle <folder> [manifest url]
//
// It writes manifest.json and ocdb.sqlite.gz, checked against the manifest's
// size and SHA-256. Run it before building a new version of the app.

import Foundation
import OpenCampingDBPlaces

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments.dropFirst()
guard let folder = arguments.first, arguments.count <= 2, !folder.hasPrefix("-") else {
    fail("usage: swift run ocdb-bundle <folder> [manifest url]")
}
var manifestURL = Places.defaultManifestURL
if arguments.count == 2 {
    guard let url = URL(string: arguments.last!) else { fail("not a url: \(arguments.last!)") }
    manifestURL = url
}
do {
    let release = try await BundledRelease.download(to: URL(fileURLWithPath: folder, isDirectory: true), manifestURL: manifestURL)
    print("Bundled \(release) in \(folder)")
} catch {
    fail(error.localizedDescription)
}
