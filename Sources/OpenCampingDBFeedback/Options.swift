import Foundation

/// How a `FeedbackClient` or `PhotoClient` reaches its intake.
public struct FeedbackOptions: Sendable {
    /// The intake's base address, such as `https://feedback.example.org`.
    public var endpoint: String
    /// The app key, given by whoever runs the intake.
    public var appKey: String
    /// The version of the app that is sending.
    public var appVersion: String
    /// Where the queue and device id are kept. Files in Application Support by default.
    public var storage: any FeedbackStorage
    public var transport: any FeedbackTransport
    /// The longest wait in seconds for one request, and for one attestation. Past it the item is tried again later. Photo uploads have no such limit.
    public var timeout: TimeInterval = 30
    /// The most items kept. Past it the oldest is dropped, but never a request to erase something.
    public var maxQueueLength = 100
    /// Items older than this, in seconds, are dropped unsent. 30 days by default.
    public var maxQueueAge: TimeInterval = 30 * 86400
    /// The start of each storage key. `ocdb.feedback` or `ocdb.photos` by default.
    public var storagePrefix: String?
    /// The most items sent in one request, from 1 to 50.
    public var maxBatchSize = 50
    /// The device id to send, a UUID, in place of the one kept in storage. For a server that sends for many installs.
    public var deviceID: String?

    /// Proves the install to an intake whose app key needs attestation. Called for each request with the exact body
    /// and its SHA-256. Give back `x-attest-platform: ios`, `x-attest-key-id` and `x-attest-assertion`, an App Attest
    /// assertion over the SHA-256. When it throws, the item stays queued.
    public var attest: (@Sendable (AttestationRequest) async throws -> [String: String])?
    /// Called when the intake refuses an attestation. The item stays queued. Register a new key only when `isKeyUnusable`.
    public var onAttestationRejected: (@Sendable (AttestationRefusal) async -> Void)?
    /// Gives a Cloudflare Turnstile token for an app key that needs a human check, made with the body's SHA-256 as its `cData`. Each token works once.
    public var humanCheck: (@Sendable (AttestationRequest) async throws -> String)?
    /// Called once for each queued item when it is sent or dropped, by the call that queued it or a later `flush`. Match it to the app's own record by `ref`.
    public var onAnswered: (@Sendable (Answer) async -> Void)?
    /// Called when the stored queue cannot be read, with the storage key its text was moved to. The queue starts again empty.
    public var onQueueUnreadable: (@Sendable (String) async -> Void)?

    // Fixed by tests.
    var now: @Sendable () -> Double = { (Date().timeIntervalSince1970 * 1000).rounded(.down) }
    var makeUUID: @Sendable () -> String = { UUID().uuidString.lowercased() }
    var random: @Sendable () -> Double = { Double.random(in: 0..<1) }

    public init(endpoint: String, appKey: String, appVersion: String, storage: any FeedbackStorage = FileFeedbackStorage(), transport: any FeedbackTransport = URLSessionTransport()) {
        self.endpoint = endpoint
        self.appKey = appKey
        self.appVersion = appVersion
        self.storage = storage
        self.transport = transport
    }

    func checked() throws -> Self {
        if !(1...50).contains(maxBatchSize) { throw FeedbackError.options("maxBatchSize must be a whole number from 1 to 50") }
        if !Self.isIntakeEndpoint(endpoint) {
            throw FeedbackError.options("endpoint must be an https URL with no user name, password, query or fragment (http only on localhost, 127.0.0.1 or [::1])")
        }
        if !(timeout > 0) { throw FeedbackError.options("timeout must be above 0") }
        if let deviceID, !Validation.uuid.matches(deviceID) { throw FeedbackError.options("deviceID must be a UUID") }
        if appKey.isEmpty { throw FeedbackError.options("appKey is required") }
        if appVersion.isEmpty { throw FeedbackError.options("appVersion is required") }
        return self
    }

    private static let path = "(?:/[^\\s?#@\\\\\\u0000-\\u001f\\u007f]*)?$"
    private static let label = "[a-z0-9](?:[a-z0-9\\-]{0,61}[a-z0-9])?"
    private static let secure = Pattern("^https://((?:\(label)\\.)*\(label))(?::(\\d{1,5}))?\(path)", ignoresCase: true)
    private static let local = Pattern("^http://(?:localhost|127\\.0\\.0\\.1|\\[::1\\])(?::(\\d{1,5}))?\(path)", ignoresCase: true)
    private static let number = Pattern("^(?:\\d+|0x[0-9a-f]*)$", ignoresCase: true)

    /// Whether requests may be sent to an address: https to a named host, or http to this device.
    static func isIntakeEndpoint(_ endpoint: String) -> Bool {
        guard endpoint.length <= 2048 else { return false }
        let port: String?
        if let found = secure.first(in: endpoint) {
            // A host whose last label is a number is an IP address.
            guard let last = found.groups[1]?.split(separator: ".").last, !number.matches(String(last)) else { return false }
            port = found.groups[2]
        } else if let found = local.first(in: endpoint) {
            port = found.groups[1]
        } else {
            return false
        }
        return port.map { (1...65535).contains(Int($0) ?? 0) } ?? true
    }
}
