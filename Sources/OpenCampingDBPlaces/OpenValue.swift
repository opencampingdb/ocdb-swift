/// A list of known strings that later releases may add to, such as a kind or a
/// fact's source.
///
/// A value this version of the package does not know is kept as it came, in
/// `rawValue`, and never stops a place from being read. So a `switch` over one
/// needs a `default`.
public protocol OpenValue: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible where RawValue == String {
    init(rawValue: String)
}

extension OpenValue {
    public init(stringLiteral value: String) { self.init(rawValue: value) }
    public var description: String { rawValue }
}

extension KeyedDecodingContainer {
    /// The value for a key, or nil when it is missing, null or not of the type
    /// this version expects: one odd fact must not lose the whole place. The
    /// place's `record` still holds it.
    func known<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }
}
