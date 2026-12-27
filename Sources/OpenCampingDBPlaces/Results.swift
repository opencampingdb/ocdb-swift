import Foundation

/// What `Places.update()` did.
public struct UpdateResult: Hashable, Sendable {
    public enum Status: String, Hashable, Sendable {
        /// The latest release is the one already open, so nothing was downloaded.
        case upToDate
        /// A new release was checked, stored and opened. The same `Places` now answers from it: show it again.
        case updated
        /// The same, but with `holdsUpdates` the new release waits for `Places.swapIn()`, and `waitingVersion` names it.
        case ready
        /// The manifest names a release made before the open one (a stale or
        /// re-pointed manifest), so nothing was downloaded and the open copy stays.
        case olderRelease
        /// The release is of a format or database layout this version of the
        /// package does not read, so the last good copy stays open. A newer version of the package may read it.
        case formatUnsupported
        /// See `reason`. The last good copy stays open.
        case failed
    }

    public let status: Status
    /// The release open after the call.
    public let dataVersion: String
    /// The release that waits for `Places.swapIn()`, when one does.
    public let waitingVersion: String?
    /// Set when `status` is `failed`.
    public let reason: UpdateFailure?
    /// Set when `status` is `updated`, or `ready` for a release this check
    /// downloaded: false when the new release is open, or waits, but could not be stored (a full disk, say), so the next launch starts from
    /// the older copy again. `message` says why.
    public let stored: Bool?
    /// What went wrong, for a log rather than a person to read. It also says
    /// when changesets did not apply and the whole database was downloaded instead.
    public let message: String?

    init(_ status: Status, dataVersion: String, waitingVersion: String? = nil, reason: UpdateFailure? = nil, stored: Bool? = nil, message: String? = nil) {
        self.status = status
        self.dataVersion = dataVersion
        self.waitingVersion = waitingVersion
        self.reason = reason
        self.stored = stored
        self.message = message
    }
}

/// Why an update failed.
public enum UpdateFailure: String, Hashable, Sendable {
    /// A request failed or was stopped, or the server answered other than 2xx.
    case network
    /// The manifest could not be read, or names a file outside its own release downloads.
    case manifest
    /// A file's size or SHA-256 is not the manifest's.
    case checksum
    /// A checked file did not unpack.
    case gunzip
    /// A checked file did not read, or does not hold the release the manifest names.
    case parse
    /// A file could not be written, read back or copied.
    case storage
}

/// Thrown by `Places.open` when there is no copy to open and none could be, or was to be, downloaded.
public struct OpenError: LocalizedError, Sendable {
    public enum Reason: Hashable, Sendable {
        case failed(UpdateFailure)
        /// The latest release is of a format or layout this version of the package does not read.
        case formatUnsupported
        /// There is no copy, and `open` was told not to download one.
        case noCopy
    }

    public let reason: Reason
    public let message: String
    public var errorDescription: String? { message }
}

/// Thrown by the calls that read places.
public enum PlacesError: LocalizedError, Sendable {
    /// An argument is out of range. This is a mistake in the calling code.
    case invalidArgument(String)
    /// The database or a record in it could not be read.
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArgument(let message), .unreadable(let message): message
        }
    }
}

/// A release shipped inside the app, so the first launch works with no network.
public struct BundledRelease: Sendable {
    public let manifest: URL
    public let database: URL

    /// - Parameters:
    ///   - manifest: The release's `manifest.json`.
    ///   - database: The same release's `ocdb.sqlite.gz`, as published or already unpacked.
    public init(manifest: URL, database: URL) {
        self.manifest = manifest
        self.database = database
    }
}

/// What the open release is.
public struct ReleaseInfo: Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        case download, storage, bundled
    }

    /// The release's `data_version`, such as `20261201T000000Z-0123abc`.
    public let dataVersion: String
    public let formatVersion: Int
    public let formatMinor: Int
    public let layoutVersion: Int
    /// The release tag, such as `data-20261202T203104Z`.
    public let release: String?
    /// When the release was made, UTC.
    public let generated: String?
    public let licence: String?
    public let attribution: String?
    /// Where the open copy came from.
    public let source: Source

    var id: ReleaseID { ReleaseID(dataVersion: dataVersion, generated: generated) }
}

/// A place and how far it is from the point asked about.
public struct NearbyPlace: Hashable, Sendable {
    public let place: Place
    public let distanceKm: Double
}

/// A place a search found.
public struct FoundPlace: Hashable, Sendable {
    public let place: Place
    /// How far it is from the point the search was given, or nil when it was given none.
    public let distanceKm: Double?
}

/// A place near a route.
public struct RoutePlace: Hashable, Sendable {
    public let place: Place
    /// How far it is from the nearest point of the route, in a straight line.
    public let distanceKm: Double
    /// How far along the route that point is, from the route's start.
    public let alongKm: Double
}
