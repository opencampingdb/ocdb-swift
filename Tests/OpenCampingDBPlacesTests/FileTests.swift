import Foundation
import Testing

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@testable import OpenCampingDBPlaces

@Suite struct FileTests {
    // MARK: SHA-256 and gzip

    @Test func digestsAsTheStandardSays() {
        #expect(sha256(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(sha256(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(sha256(Data(repeating: UInt8(ascii: "a"), count: 1_000_000)) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
        // In pieces, across every block boundary.
        let data = Data((0..<300).map { UInt8($0 % 251) })
        for size in [1, 55, 56, 63, 64, 65, 119, 128] {
            var digest = SHA256Digest()
            for start in stride(from: 0, to: data.count, by: size) { digest.update(data[start..<min(data.count, start + size)]) }
            #expect(digest.hex() == sha256(data))
        }
    }

    @Test func unpacksGzipAndRefusesADamagedFile() throws {
        let folder = try TemporaryFolder()
        let packed = folder.url.appendingPathComponent("a.gz")
        let target = folder.url.appendingPathComponent("a")
        var data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 13) })
        data.append(Data(repeating: 0, count: 5_000_000))
        for contents in [data, Data(), data.prefix(1 << 20), Data(repeating: 1, count: 1 << 20)] {
            try gzip(contents).write(to: packed)
            try FileStore.gunzip(packed, to: target)
            #expect(try Data(contentsOf: target) == contents)
        }
        // Two members one after another.
        try (gzip(Data("one".utf8)) + gzip(Data("two".utf8))).write(to: packed)
        try FileStore.gunzip(packed, to: target)
        #expect(try Data(contentsOf: target) == Data("onetwo".utf8))

        #expect(throws: (any Error).self) { try FileStore.gunzip(packed, to: target, limit: 5) }
        try FileStore.gunzip(packed, to: target, limit: 6)

        let whole = try gzip(data)
        var damaged = whole
        damaged[damaged.count / 2] ^= 0xff
        for bad in [damaged, whole.dropLast(9), Data(), Data("plain text".utf8), whole + Data("rubbish".utf8)] {
            try bad.write(to: packed)
            #expect(throws: (any Error).self) { try FileStore.gunzip(packed, to: target) }
        }
    }

    @Test func followsRedirectsOnlyToHTTPS() {
        let url = URL(string: "https://example.org/a")!
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!
        for (target, follows) in [("https://example.net/b", true), ("http://example.net/b", false), ("file:///b", false)] {
            let followed = Locked<Bool?>(nil)
            StaysOnHTTPS().urlSession(.shared, task: URLSession.shared.dataTask(with: url), willPerformHTTPRedirection: response, newRequest: URLRequest(url: URL(string: target)!)) { followed.set($0 != nil) }
            #expect(followed.value == follows)
        }
    }

    // MARK: Changesets

    private func contents(_ connection: SQLiteConnection) throws -> [String] {
        try ["SELECT id, quote(\"a \"\"quoted\"\" name\"), quote(whole), quote(real), quote(bytes), quote(\"group\") FROM \"values\"", "SELECT quote(note), b, a, '', '', '' FROM pairs", "SELECT id, quote(name), '', '', '', '' FROM numbered"].flatMap { sql in
            try connection.rows("SELECT * FROM (\(sql)) ORDER BY 1, 2, 3") { row in (0..<6).map { row.text($0) ?? row.integer($0).map(String.init) ?? "null" }.joined(separator: "|") }
        }
    }

    private func statements(_ name: String) throws -> [String] {
        String(decoding: try fixture(name), as: UTF8.self).components(separatedBy: ";\n").filter { !$0.isBlank }
    }

    @Test func appliesAChangesetSQLiteItselfMade() throws {
        let folder = try TemporaryFolder()
        let changeset = folder.url.appendingPathComponent("changeset.bin")
        try fixture("changeset.bin").write(to: changeset)
        let applied = try makeDatabase(folder.url.appendingPathComponent("applied.db"), statements("before.sql"))
        let expected = try makeDatabase(folder.url.appendingPathComponent("expected.db"), statements("before.sql") + statements("changes.sql"))
        try Changeset.apply([changeset], to: applied)
        let result = try contents(applied)
        #expect(result.count == 10)
        #expect(try result == contents(expected))

        // A second time it conflicts, and changes nothing.
        #expect(throws: (any Error).self) { try Changeset.apply([changeset], to: applied) }
        #expect(try contents(applied) == result)
    }

    @Test func changesNothingWhenAChangesetIsDamaged() throws {
        let folder = try TemporaryFolder()
        let url = folder.url.appendingPathComponent("changeset.bin")
        let sql = try statements("before.sql")
        let before = try contents(memory(sql))
        let whole = [UInt8](try fixture("changeset.bin"))
        var refused = 0
        // Cut short everywhere near either end, where every kind of field is.
        for length in Array(1..<400) + Array((whole.count - 400)..<whole.count) {
            try Data(whole[..<length]).write(to: url)
            let connection = try memory(sql)
            do {
                // Cut between two changes, it is a shorter changeset and applies.
                try Changeset.apply([url], to: connection)
            } catch {
                refused += 1
                #expect(try contents(connection) == before)
            }
        }
        #expect(refused > 700)

        let table = { (count: UInt8, name: String) in [UInt8(ascii: "T"), count, 1] + [UInt8](repeating: 0, count: Int(count) - 1) + Array(name.utf8) + [0] }
        for bad in [
            [UInt8(ascii: "P"), 1, 1, 65, 0], // a patchset
            [18, 0, 1], // no table
            [UInt8(ascii: "T"), 0xff, 0xff, 0xff, 0xff, 0xff, 0xff], // a length out of range
            table(2, "missing"), table(3, "numbered"), table(5, "sqlite_master"),
            table(2, "numbered") + [99, 0], // an unknown operation
            table(2, "numbered") + [18, 0, 5, 5], // a null key
            table(2, "numbered") + [23, 0, 0, 5, 0, 5], // an update that names no row
            table(2, "numbered") + [18, 0, 3, 0x87, 0xff, 0xff, 0xff, 0x7f], // text longer than the file
        ] {
            try Data(bad).write(to: url)
            let connection = try memory(sql)
            #expect(throws: (any Error).self, "\(bad)") { try Changeset.apply([url], to: connection) }
            #expect(try contents(connection) == before)
        }
    }

    private func memory(_ sql: [String]) throws -> SQLiteConnection {
        let connection = try SQLiteConnection(path: ":memory:", readOnly: false)
        try connection.exclusively { session in for statement in sql { try session.run(statement) } }
        return connection
    }

    // MARK: Paths and times

    private func entry(_ from: String, _ to: String, day: Bool = false, bytes: Int = 10, unpacked: Int? = 20) -> ChangesetEntry {
        ChangesetEntry(file: ManifestFile(file: "\(from)-\(to)-\(day)", url: "", sha256: "", bytes: bytes, unpackedBytes: unpacked), from: from, to: to, day: day)
    }

    @Test func findsTheFewestChangesetsPreferringDailyOnes() {
        let list = [entry("a", "b"), entry("b", "c"), entry("c", "d"), entry("a", "c", day: true), entry("a", "x"), entry("x", "d", day: true), entry("d", "a"), entry("a", "a")]
        #expect(ChangesetPath.shortest(list, from: "a", to: "a") == [])
        #expect(ChangesetPath.shortest(list, from: "a", to: "c")?.map(\.to) == ["c"])
        #expect(ChangesetPath.shortest(list, from: "a", to: "d")?.count == 2)
        #expect(ChangesetPath.shortest(list + [entry("c", "d", day: true)], from: "a", to: "d")?.map(\.day) == [true, true])
        #expect(ChangesetPath.shortest(list, from: "z", to: "d") == nil)
        #expect(ChangesetPath.shortest(list, from: "a", to: "z") == nil)
    }

    @Test func takesAPathOnlyWhenItIsSmaller() {
        let database = ManifestFile(file: "", url: "", sha256: "", bytes: 100, unpackedBytes: 1000)
        func worth(_ path: [ChangesetEntry]) -> Bool { ChangesetPath.isWorthTaking(path, insteadOf: database) }
        #expect(!worth([]))
        #expect(worth([entry("a", "b", bytes: 99)]))
        #expect(!worth([entry("a", "b", bytes: 100)]))
        #expect(!worth([entry("a", "b", unpacked: 1000)]))
        // One whose size is not given could be of any, and is read whole into memory.
        #expect(!worth([entry("a", "b"), entry("b", "c", unpacked: nil)]))
        let large = ManifestFile(file: "", url: "", sha256: "", bytes: 100, unpackedBytes: 1 << 30)
        #expect(ChangesetPath.isWorthTaking([entry("a", "b", unpacked: 32 << 20), entry("b", "c", unpacked: 32 << 20)], insteadOf: large))
        #expect(!ChangesetPath.isWorthTaking([entry("a", "b", unpacked: 32 << 20), entry("b", "c", unpacked: 32 << 20 + 1)], insteadOf: large))
        #expect(worth(Array(repeating: entry("a", "b", bytes: 1, unpacked: 1), count: 50)))
        #expect(!worth(Array(repeating: entry("a", "b", bytes: 1, unpacked: 1), count: 51)))
    }

    @Test func readsReleaseTimes() {
        func time(_ version: String, _ generated: String? = nil) -> TimeInterval? { ReleaseID(dataVersion: version, generated: generated).time?.timeIntervalSince1970 }
        #expect(time("20261201T000000Z-0000001") == 1_796_083_200)
        #expect(time("20261201T000000Z-0000001", "2020-01-01T00:00:00Z") == 1_796_083_200)
        #expect(time("20261301T000000Z-0000001") == nil)
        #expect(time("20260230T000000Z-0000001") == nil)
        #expect(time("20261201T250000Z-0000001", "2026-12-01T00:00:00Z") == 1_796_083_200)
        #expect(time("other", "2026-12-01T00:00:00.000Z") == 1_796_083_200)
        #expect(time("other", "2026-12-01T11:00:00+11:00") == 1_796_083_200)
        #expect(time("other") == nil)
        #expect(time("20991201T000000Z-0000001") == nil)
    }
}
