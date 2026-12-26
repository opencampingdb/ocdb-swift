import Foundation

/// Where a client keeps its queue and device id between launches. Each value is a short text under a key.
public protocol FeedbackStorage: Sendable {
    func value(for key: String) async throws -> String?
    /// Saves a value, whole or not at all.
    func set(_ value: String, for key: String) async throws
    func remove(_ key: String) async throws
}

/// Keeps each value in a file of its own, left out of device backups, so a
/// restored phone does not send another's queue or share its device id.
public struct FileFeedbackStorage: FeedbackStorage {
    private let folder: URL

    /// - Parameter folder: Where to keep the files. An `OpenCampingDBFeedback` folder in the app's own folder in Application Support by default.
    public init(folder: URL? = nil) { self.folder = folder ?? Self.standard }

    private static var standard: URL {
        // A Mac app outside the sandbox shares Application Support with every other, so the folder is under the app's own name.
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName, isDirectory: true)
            .appendingPathComponent("OpenCampingDBFeedback", isDirectory: true)
    }

    private func file(_ key: String) -> URL {
        // Letters, digits, dots, dashes and underscores stay; anything else in a prefix must not name another folder.
        let name = key.utf8.map { byte in
            Character(UnicodeScalar(byte)).isLetter && byte < 0x80 || (0x30...0x39).contains(byte) || [0x2d, 0x2e, 0x5f].contains(byte) ? String(UnicodeScalar(byte)) : "%\(byte)"
        }.joined()
        return folder.appendingPathComponent("\(name).txt", isDirectory: false)
    }

    public func value(for key: String) throws -> String? {
        do {
            return String(decoding: try Data(contentsOf: file(key)), as: UTF8.self)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    public func set(_ value: String, for key: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if canImport(Darwin)
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        #endif
        try Data(value.utf8).write(to: file(key), options: .atomic)
    }

    public func remove(_ key: String) throws {
        do {
            try FileManager.default.removeItem(at: file(key))
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {}
    }
}
