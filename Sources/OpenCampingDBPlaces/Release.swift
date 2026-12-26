import Foundation

/// A manifest or database that could not be read.
struct ReleaseError: Error {
    enum Problem { case manifest, format, parse }
    let problem: Problem
    let message: String
}

/// One file in a manifest.
struct ManifestFile: Hashable, Sendable {
    let file: String
    let url: String
    let sha256: String
    let bytes: Int
    let unpackedBytes: Int?
}

/// A changeset from one release to another.
struct ChangesetEntry: Hashable, Sendable {
    let file: ManifestFile
    let from: String
    let to: String
    /// Whether it covers a whole day, rather than one release to the next.
    let day: Bool
}

/// A release, by the two things that say when it was made.
struct ReleaseID: Hashable, Sendable {
    let dataVersion: String
    let generated: String?
}

/// The parts of a release's manifest.json the package reads. Unknown fields and entries are ignored.
struct Manifest: Sendable {
    let formatVersion: Int
    let layoutVersion: Int?
    let release: ReleaseID
    let database: ManifestFile?
    /// The release downloads the database is in, or nil when its url is not https.
    let home: Downloads?
    /// Changesets that are well formed and under `home`. Any other is left
    /// out, so a bad entry cannot send the app to another host or repository.
    let changesets: [ChangesetEntry]

    /// Reads a manifest, refusing one of a format newer than this package reads.
    init(json: Data) throws {
        guard let raw = try? JSONDecoder().decode(Raw.self, from: json) else {
            throw ReleaseError(problem: .manifest, message: "the manifest is not a JSON object")
        }
        guard let formatVersion = raw.formatVersion, formatVersion >= 1 else {
            throw ReleaseError(problem: .manifest, message: "the manifest has no format_version")
        }
        guard formatVersion <= Places.supportedFormatVersion else {
            throw ReleaseError(problem: .format, message: "format_version \(formatVersion) is newer than \(Places.supportedFormatVersion), the newest this package reads")
        }
        guard let dataVersion = raw.dataVersion, !dataVersion.isEmpty else {
            throw ReleaseError(problem: .manifest, message: "the manifest has no data_version")
        }
        self.formatVersion = formatVersion
        layoutVersion = raw.layoutVersion
        release = ReleaseID(dataVersion: dataVersion, generated: raw.generated)
        database = raw.database?.file
        let home = database.flatMap { Downloads(containing: $0.url) }
        self.home = home
        changesets = (raw.changesets ?? []).compactMap { entry in
            guard let home, let file = entry.value?.file, home.contains(file.url), let from = entry.value?.from, let to = entry.value?.to else { return nil }
            return ChangesetEntry(file: file, from: from, to: to, day: entry.value?.day ?? false)
        }
    }

    private struct Raw: Decodable {
        let formatVersion: Int?
        let layoutVersion: Int?
        let dataVersion: String?
        let generated: String?
        let database: RawFile?
        let changesets: [Lenient]?

        enum CodingKeys: String, CodingKey {
            case generated, database, changesets
            case formatVersion = "format_version"
            case layoutVersion = "layout_version"
            case dataVersion = "data_version"
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            formatVersion = values.known(.formatVersion)
            layoutVersion = values.known(.layoutVersion)
            dataVersion = values.known(.dataVersion)
            generated = values.known(.generated)
            database = values.known(.database)
            changesets = values.known(.changesets)
        }
    }

    /// An entry that is nil when it is not of the shape expected, so one bad entry does not lose the list.
    private struct Lenient: Decodable {
        let value: RawFile?
        init(from decoder: any Decoder) throws { value = try? RawFile(from: decoder) }
    }

    private struct RawFile: Decodable {
        let file: ManifestFile?
        let from: String?
        let to: String?
        let day: Bool?

        enum CodingKeys: String, CodingKey {
            case file, url, sha256, bytes, from, to, day
            case unpackedBytes = "unpacked_bytes"
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            // No file is near this size, and sums of sizes under it cannot overflow.
            let size = { (value: Int?) in value.flatMap { (0...(1 << 53)).contains($0) ? $0 : nil } }
            if let name: String = values.known(.file), let url: String = values.known(.url),
                let sha256: String = values.known(.sha256), sha256.utf8.count == 64, sha256.utf8.allSatisfy(Self.isLowerHex),
                let bytes = size(values.known(.bytes)) {
                file = ManifestFile(file: name, url: url, sha256: sha256, bytes: bytes, unpackedBytes: size(values.known(.unpackedBytes)))
            } else {
                file = nil
            }
            from = values.known(.from)
            to = values.known(.to)
            day = values.known(.day)
        }

        private static func isLowerHex(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
        }
    }
}

extension ReleaseID {
    /// How far ahead of the clock a release time may be and still be read.
    private static let futureSlack: TimeInterval = 24 * 60 * 60

    /// When the release was made: the commit time its `data_version` starts
    /// with (`<yyyymmdd>T<hhmmss>Z-<short sha>`), else its `generated` time,
    /// else nil. A time more than a day ahead of the clock is nil too, so a
    /// release dated in the future can never hold back every later one.
    var time: Date? {
        guard let time = Self.leadingTime(of: dataVersion) ?? generated.flatMap(Self.timestamp), time <= Date().addingTimeInterval(Self.futureSlack) else { return nil }
        return time
    }

    /// Whether this release was made before another. False when either's time cannot be read.
    func isOlder(than other: ReleaseID) -> Bool {
        guard let time, let otherTime = other.time else { return false }
        return time < otherTime
    }

    private static func leadingTime(of text: String) -> Date? {
        let bytes = Array(text.utf8.prefix(17))
        guard bytes.count == 17, bytes[8] == UInt8(ascii: "T"), bytes[15] == UInt8(ascii: "Z"), bytes[16] == UInt8(ascii: "-") else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for byte in bytes[range] {
                guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
                value = value * 10 + Int(byte - UInt8(ascii: "0"))
            }
            return value
        }
        guard let year = number(0..<4), let month = number(4..<6), let day = number(6..<8), let hour = number(9..<11), let minute = number(11..<13), let second = number(13..<15) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        // A calendar rolls over parts out of range (month 13, 25 o'clock), so read them back to refuse those.
        guard let date = calendar.date(from: parts) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard back.year == year, back.month == month, back.day == day, back.hour == hour, back.minute == minute, back.second == second else { return nil }
        return date
    }

    private static func timestamp(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}

/// Where a release's files are downloaded from: a host and a path ending in "/".
struct Downloads: Hashable, Sendable {
    let host: String
    let path: String

    /// The release downloads a file url sits in: its host and its path without
    /// the last two parts (the release tag and the file). For GitHub that is
    /// `https://github.com/<owner>/<repo>/releases/download/`. A shorter path,
    /// as a mirror serving every file from one folder has, gives "/". Nil when
    /// the url is not https, names a user, or has a path a request could
    /// resolve to another folder.
    init?(containing url: String) {
        guard let parts = Self.split(url) else { return nil }
        host = parts.host
        let folders = parts.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().dropLast(2)
        path = "/" + folders.map { "\($0)/" }.joined()
    }

    /// Whether a file url is https and in these downloads, with no part that could take a request outside them.
    func contains(_ url: String) -> Bool {
        guard let parts = Self.split(url) else { return false }
        return parts.host == host && parts.path.hasPrefix(path)
    }

    /// The host and path of a url that is safe to fetch, checked as text so no parser's own reading of it matters.
    private static func split(_ url: String) -> (host: String, path: String)? {
        // Printable ASCII only, with no space or backslash.
        guard url.utf8.allSatisfy({ (0x21...0x7e).contains($0) && $0 != UInt8(ascii: "\\") }) else { return nil }
        let scheme = "https://"
        guard url.lowercased().hasPrefix(scheme) else { return nil }
        let rest = url.dropFirst(scheme.count)
        let end = rest.firstIndex { $0 == "?" || $0 == "#" } ?? rest.endIndex
        let slash = rest[..<end].firstIndex(of: "/") ?? end
        let host = rest[..<slash].lowercased()
        guard !host.isEmpty, !host.contains("@") else { return nil }
        let path = slash == end ? "/" : String(rest[slash..<end])
        // Parts of a path that a request could resolve or decode to somewhere else.
        let lower = path.lowercased()
        guard !["..", "%2e", "%2f", "%5c"].contains(where: lower.contains), !path.split(separator: "/").contains(".") else { return nil }
        return (host, path)
    }
}

/// The changesets that lead from one release to another.
enum ChangesetPath {
    /// The most changesets one update applies. A longer path downloads the whole database instead.
    static let longest = 50

    /// The most bytes the changesets of one update may unpack to, as each is held in memory. They usually come to a few MB.
    static let largest = 64 << 20

    /// The fewest changesets that lead from `from` to `to`, or nil when none
    /// do. Of two paths with as few files, the one with more daily changesets wins.
    static func shortest(_ changesets: [ChangesetEntry], from: String, to: String) -> [ChangesetEntry]? {
        if from == to { return [] }
        let leaving = Dictionary(grouping: changesets, by: \.from)
        var best: [String: (via: ChangesetEntry?, notDaily: Int)] = [from: (nil, 0)]
        var frontier = [from]
        while !frontier.isEmpty, best[to] == nil {
            var level: [String: (via: ChangesetEntry?, notDaily: Int)] = [:]
            for at in frontier {
                let here = best[at]!.notDaily
                for edge in leaving[at] ?? [] where best[edge.to] == nil {
                    let notDaily = here + (edge.day ? 0 : 1)
                    if let known = level[edge.to], known.notDaily <= notDaily { continue }
                    level[edge.to] = (edge, notDaily)
                }
            }
            best.merge(level) { old, _ in old }
            frontier = Array(level.keys)
        }
        guard best[to] != nil else { return nil }
        var path: [ChangesetEntry] = []
        var at = to
        while let via = best[at]?.via {
            path.append(via)
            at = via.from
        }
        return path.reversed()
    }

    /// Whether a path is worth applying rather than downloading the whole
    /// database: 1 to `longest` files, fewer bytes to download than the
    /// database, and, by the sizes the manifest must give, fewer bytes unpacked and at most `largest`.
    static func isWorthTaking(_ path: [ChangesetEntry], insteadOf database: ManifestFile) -> Bool {
        guard (1...longest).contains(path.count) else { return false }
        guard path.reduce(0, { $0 + $1.file.bytes }) < database.bytes else { return false }
        let sizes = path.compactMap(\.file.unpackedBytes)
        let unpacked = sizes.reduce(0, +)
        return sizes.count == path.count && unpacked <= largest && unpacked < database.unpackedBytes ?? .max
    }
}
