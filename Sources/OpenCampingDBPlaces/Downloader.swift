import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Makes the package's requests. `URLSessionDownloader` is the one it uses
/// unless given another, for example to go through an app's own networking.
///
/// Both calls follow redirects, throw when the request fails or the server
/// answers other than 2xx, and stop when their task is cancelled. The package
/// checks every file it downloads against the manifest's size and SHA-256
/// itself.
public protocol ReleaseDownloader: Sendable {
    /// Fetches the manifest. It must not come from a cache.
    func data(from url: URL) async throws -> Data
    /// Downloads a file to `file`, in a folder that exists.
    func download(from url: URL, to file: URL) async throws
}

/// Downloads with a `URLSession`.
public struct URLSessionDownloader: ReleaseDownloader {
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func data(from url: URL) async throws -> Data {
        let (data, response) = try await session.data(for: request(url))
        try check(response, url)
        return data
    }

    public func download(from url: URL, to file: URL) async throws {
        let (temporary, response) = try await session.download(for: request(url))
        defer { try? FileManager.default.removeItem(at: temporary) }
        try check(response, url)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: temporary, to: file)
    }

    private func request(_ url: URL) -> URLRequest {
        // A cached manifest would hide a new release.
        URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    }

    private func check(_ response: URLResponse, _ url: URL) throws {
        guard let response = response as? HTTPURLResponse else { throw DownloadError(message: "\(url): no HTTP answer") }
        guard (200...299).contains(response.statusCode) else { throw DownloadError(message: "\(url): HTTP \(response.statusCode)") }
        guard response.url?.scheme?.lowercased() == "https" else { throw DownloadError(message: "\(url): redirected to an address that is not https") }
    }
}

/// A request that got no usable answer.
public struct DownloadError: LocalizedError, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}
