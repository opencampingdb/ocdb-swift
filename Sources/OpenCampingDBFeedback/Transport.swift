import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A request to an intake.
public struct FeedbackRequest: Hashable, Sendable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data?
}

/// An intake's answer, whatever its status.
public struct FeedbackResponse: Hashable, Sendable {
    public let status: Int
    /// The `Retry-After` header.
    public let retryAfter: String?
    public let body: Data

    public init(status: Int, retryAfter: String? = nil, body: Data) {
        self.status = status
        self.retryAfter = retryAfter
        self.body = body
    }
}

/// Makes the package's requests. `URLSessionTransport` is the one it uses unless given another.
public protocol FeedbackTransport: Sendable {
    /// Sends a request once and gives the answer, whatever its status. Throws when there is none. It must not
    /// follow a redirect to another host, which would get the app key and what the traveller wrote.
    func send(_ request: FeedbackRequest) async throws -> FeedbackResponse
}

/// Sends with a `URLSession`.
public struct URLSessionTransport: FeedbackTransport {
    private let session: URLSession

    /// - Parameter session: One that keeps no cookies or cache by default.
    public init(session: URLSession? = nil) {
        let plain = URLSessionConfiguration.ephemeral
        plain.httpShouldSetCookies = false
        plain.httpCookieStorage = nil
        plain.urlCache = nil
        self.session = session ?? URLSession(configuration: plain)
    }

    public func send(_ request: FeedbackRequest) async throws -> FeedbackResponse {
        var sent = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData)
        sent.httpMethod = request.method
        sent.httpBody = request.body
        for (name, value) in request.headers { sent.setValue(value, forHTTPHeaderField: name) }
        let (body, response) = try await session.data(for: sent, delegate: RefusesRedirects())
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        #if canImport(FoundationNetworking)
        // Linux's URLSession does not ask RefusesRedirects, so check where the answer came from.
        if response.url?.absoluteString.lowercased() != request.url.absoluteString.lowercased() { throw URLError(.badServerResponse) }
        #endif
        return FeedbackResponse(status: response.statusCode, retryAfter: response.value(forHTTPHeaderField: "Retry-After"), body: body)
    }
}

/// Follows no redirect. An intake sends none, and followed, a POST can become a GET whose answer looks like
/// success. The redirect is then the answer, which keeps the item to try again.
private final class RefusesRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// MARK: Time limits

/// The work took longer than it may.
struct TimedOut: Error {}

/// Runs `work`, giving up on it after `seconds` whether or not it stops when cancelled.
/// It goes on when the caller's task is cancelled, unless `stopsWhenCancelled`.
func withTimeLimit<T: Sendable>(_ seconds: TimeInterval, stopsWhenCancelled: Bool = false, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let race = Race<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { race.start($0, seconds, work) }
    } onCancel: {
        if stopsWhenCancelled { race.cancel() }
    }
}

/// Answers with whichever comes first, the work or its time limit.
private final class Race<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?
    private var timer: Task<Void, Never>?
    private var working: Task<Void, Never>?
    private var isCancelled = false

    func cancel() {
        lock.lock()
        isCancelled = true
        let task = working
        lock.unlock()
        task?.cancel()
    }

    func start(_ continuation: CheckedContinuation<T, any Error>, _ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) {
        lock.lock()
        defer { lock.unlock() }
        self.continuation = continuation
        let working = Task {
            do { self.finish(.success(try await work())) } catch { self.finish(.failure(error)) }
        }
        self.working = working
        if isCancelled { working.cancel() }
        timer = Task {
            do { try await Task.sleep(nanoseconds: UInt64(min(seconds, 86400) * 1e9)) } catch { return }
            working.cancel()
            self.finish(.failure(TimedOut()))
        }
    }

    private func finish(_ result: Result<T, any Error>) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        timer?.cancel()
        lock.unlock()
        waiting?.resume(with: result)
    }
}
