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
        let (data, response) = try await session.data(for: request(url), delegate: StaysOnHTTPS())
        try check(response, url)
        return data
    }

    public func download(from url: URL, to file: URL) async throws {
        let (temporary, response) = try await session.download(for: request(url), delegate: StaysOnHTTPS())
        defer { try? FileManager.default.removeItem(at: temporary) }
        try check(response, url)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: temporary, to: file)
    }

    private func request(_ url: URL) -> URLRequest {
        // A cached manifest would hide a new release.
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        // The host's cookies would tell one device's requests from another's.
        request.httpShouldHandleCookies = false
        return request
    }

    private func check(_ response: URLResponse, _ url: URL) throws {
        guard let response = response as? HTTPURLResponse else { throw DownloadError(message: "\(url): no HTTP answer") }
        guard (200...299).contains(response.statusCode) else { throw DownloadError(message: "\(url): HTTP \(response.statusCode)") }
        // Linux's URLSession does not ask StaysOnHTTPS, so check where the answer came from too.
        guard response.url?.isHTTPS == true else { throw DownloadError(message: "\(url): redirected to an address that is not https") }
    }
}

/// Follows redirects from https to https alone. Refused, a redirect is itself the answer, which is not 2xx.
final class StaysOnHTTPS: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard request.url?.isHTTPS == true else { return completionHandler(nil) }
        var request = request
        request.httpShouldHandleCookies = false
        completionHandler(request)
    }
}

/// A request that got no usable answer.
public struct DownloadError: LocalizedError, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}
