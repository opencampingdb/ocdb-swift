import Foundation
import Testing

@testable import OpenCampingDBPlaces

#if canImport(Darwin)
/// Temporary: what only an Apple system can show, against the real releases. Not for merging.
@Suite(.serialized) struct LiveCheck {
    private func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Int(info.phys_footprint) >> 20
    }

    @Test func live() async throws {
        var lines: [String] = []
        func timed<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
            let start = Date()
            let value = try await body()
            lines.append("\(name): \(Int(Date().timeIntervalSince(start) * 1000)) ms, footprint \(footprint()) MB")
            return value
        }
        func cookies() -> [String] { (HTTPCookieStorage.shared.cookies ?? []).filter { $0.domain.contains("github") }.map(\.name).sorted() }
        for cookie in HTTPCookieStorage.shared.cookies ?? [] { HTTPCookieStorage.shared.deleteCookie(cookie) }

        let folder = try TemporaryFolder()
        let base = "https://github.com/opencampingdb/data/releases/download/"
        // An older release, then the move to the latest over the real network.
        let first = try await timed("first download") { try await Places.open(folder: folder.url, manifestURL: URL(string: base + "data-20261222T023249Z/manifest.json")!) }
        let before = first.dataVersion
        lines.append("cookies after the package's requests: \(cookies())")
        #expect(cookies().isEmpty)
        let latest = try await timed("open again") { try await Places.open(folder: folder.url, checksForUpdates: false, downloadsWhenMissing: false) }
        let held = try latest.near(latitude: -33.87, longitude: 151.21, limit: 3)
        #expect(held.count == 3)
        let result = await timed("update") { await latest.update() }
        lines.append("\(before) -> \(result)")
        #expect(result.status == .updated && result.stored == true && result.message == nil)
        #expect(cookies().isEmpty)
        lines.append("files: \(folder.files)")
        try await timed("first search") { _ = try latest.search("") }
        for text in ["lake", "big4", "dump point broome", "c"] { try await timed("search \(text)") { _ = try latest.search(text, near: Location(lat: -33.87, lon: 151.21)) } }
        try await timed("near 25 km") { _ = try latest.near(latitude: -33.87, longitude: 151.21) }
        var route: [Location] = []
        for i in 0..<30000 {
            let part: Double = Double(i) / 30000
            let wiggle: Double = 0.01 * Double(i % 7)
            let lat: Double = -33.87 + 21.4 * part + wiggle
            let lon: Double = 151.21 - 20.0 * part
            route.append(Location(lat: lat, lon: lon))
        }
        try await timed("along 30,000 points") { _ = try latest.along(route) }
        lines.append("count \(try latest.count())")

        // What the same request leaves without the package's setting, to show the check can fail.
        _ = try await URLSession.shared.data(from: Places.defaultManifestURL)
        lines.append("cookies after a plain request: \(cookies())")
        let values = try folder.url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        lines.append("left out of backups: \(values.isExcludedFromBackup == true)")
        lines.append("sqlite: \(try SQLiteConnection(path: ":memory:", readOnly: false).rows("SELECT sqlite_version()") { $0.text(0) ?? "" })")
        for line in lines { print("LIVE \(line)") }
        // Seen in xcodebuild's quiet output too.
        FileHandle.standardError.write(Data(lines.map { "LIVE \($0)\n" }.joined().utf8))
    }
}
#endif
