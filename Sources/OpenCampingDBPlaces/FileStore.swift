import Foundation

#if canImport(zlib)
import zlib
#else
import CZlib
#endif

/// A folder of files the package keeps, each named by a plain file name.
///
/// A class rather than a struct so tests can make one step fail.
class FileStore: @unchecked Sendable {
    let folder: URL
    /// Bytes read or written at a time, so a database is never held whole in memory.
    private static let chunk = 1 << 20
    /// The most a file may unpack to, whatever the manifest says: over six times a release's database.
    private static let largest = 1 << 30

    /// Makes the folder if it is not there. It is left out of device backups, as its files can be downloaded again.
    init(folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        #if canImport(Darwin)
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        #endif
    }

    func url(_ name: String) -> URL { folder.appendingPathComponent(name, isDirectory: false) }

    func read(_ name: String) throws -> Data? {
        guard exists(name) else { return nil }
        return try Data(contentsOf: url(name))
    }

    /// Writes a small file, whole or not at all.
    func write(_ data: Data, to name: String) throws { try data.write(to: url(name), options: .atomic) }

    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(name).path) }

    /// Removes a file, and its journals when it is a database. A file left behind takes space, and the next opening tidies it.
    func remove(_ name: String) {
        for file in [name, "\(name)-journal", "\(name)-wal", "\(name)-shm"] where exists(file) {
            try? FileManager.default.removeItem(at: url(file))
        }
    }

    func copy(_ from: URL, to name: String) throws {
        remove(name)
        try FileManager.default.copyItem(at: from, to: url(name))
    }

    func list() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }

    /// Opens a database for reading.
    func open(_ name: String) throws -> SQLiteConnection { try SQLiteConnection(path: url(name).path, readOnly: true) }

    /// Applies changesets in order to a database, on a connection of its own, and checks the whole file, as one
    /// damaged where no change was made would otherwise be copied from release to release.
    func apply(_ changesets: [String], to name: String) throws {
        try Changeset.apply(changesets.map(url), to: SQLiteConnection(path: url(name).path, readOnly: false))
        try checkPages(of: name)
    }

    /// Reads a whole database and throws `Damaged` when its pages do not hold together.
    func checkPages(of name: String) throws {
        do {
            let found = try open(name).rows("PRAGMA quick_check(1)") { $0.text(0) }.first ?? nil
            guard found == "ok" else { throw Damaged(description: found ?? "it could not be checked") }
        } catch let error as SQLiteError where error.isDamage {
            throw Damaged(description: error.message)
        }
    }

    /// The size in bytes and the SHA-256, as lower case hex, of a file.
    func check(_ name: String) throws -> (bytes: Int, sha256: String) { try Self.check(url(name)) }

    static func check(_ file: URL) throws -> (bytes: Int, sha256: String) {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var digest = SHA256Digest()
        var bytes = 0
        while let data = try next(of: input) {
            digest.update(data)
            bytes += data.count
        }
        return (bytes, digest.hex())
    }

    /// Whether a file starts as a gzip file does.
    static func isGzip(_ file: URL) throws -> Bool {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        return try input.read(upToCount: 2) == Data([0x1f, 0x8b])
    }

    func gunzip(_ from: String, to name: String, limit: Int? = nil) throws { try Self.gunzip(url(from), to: url(name), limit: limit) }

    func gunzip(_ from: URL, to name: String) throws { try Self.gunzip(from, to: url(name)) }

    /// A gzip file that does not unpack, as against one there is no room to unpack, or a database whose pages do not hold together.
    struct Damaged: Error, CustomStringConvertible { let description: String }

    /// Unpacks a gzip file, a piece at a time. Stops once it is larger than
    /// `limit`, the size the manifest gives, or than 1 GB, so a file cannot fill the disk.
    static func gunzip(_ from: URL, to target: URL, limit: Int? = nil) throws {
        let input = try FileHandle(forReadingFrom: from)
        defer { try? input.close() }
        try Data().write(to: target)
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }

        var stream = z_stream()
        // 15 bits of window, and 16 more for a gzip header.
        guard inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Damaged(description: "zlib could not start") }
        defer { inflateEnd(&stream) }
        var buffer = [UInt8](repeating: 0, count: chunk)
        var ended = false
        var left = min(limit ?? largest, largest)
        while var data = try next(of: input) {
            let packed = data.count
            try data.withUnsafeMutableBytes { source in
                stream.next_in = source.bindMemory(to: UInt8.self).baseAddress
                stream.avail_in = UInt32(packed)
                repeat {
                    // A gzip file may hold several members one after another.
                    if ended {
                        guard inflateReset(&stream) == Z_OK else { throw Damaged(description: "zlib could not start again") }
                        ended = false
                    }
                    let code = buffer.withUnsafeMutableBufferPointer { target in
                        stream.next_out = target.baseAddress
                        stream.avail_out = UInt32(target.count)
                        return inflate(&stream, Z_NO_FLUSH)
                    }
                    guard code == Z_OK || code == Z_STREAM_END || code == Z_BUF_ERROR else { throw Damaged(description: "the file is not gzip or is damaged") }
                    ended = code == Z_STREAM_END
                    let written = buffer.count - Int(stream.avail_out)
                    left -= written
                    guard left >= 0 else { throw Damaged(description: "the file unpacks to more than it should") }
                    if written > 0 { try output.write(contentsOf: buffer[..<written]) }
                } while stream.avail_in > 0 || (stream.avail_out == 0 && !ended)
            }
        }
        guard ended else { throw Damaged(description: "the file stops short") }
        // On the disk before anything names the file, so a power cut cannot leave a named file half written.
        try output.synchronize()
    }

    private static func next(of input: FileHandle) throws -> Data? {
        #if canImport(ObjectiveC)
        let data = try autoreleasepool { try input.read(upToCount: chunk) }
        #else
        let data = try input.read(upToCount: chunk)
        #endif
        guard let data, !data.isEmpty else { return nil }
        return data
    }
}
