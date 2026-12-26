import Foundation

/// A web address, read as browsers and the intake read it (the WHATWG URL
/// standard), for the checks on a link's host. `URL` reads some addresses
/// another way, and a check that disagrees with the browser is no check.
struct WebAddress {
    let scheme: String
    /// The host, in lower case, with an international name in its `xn--` form. An IPv6 address keeps its brackets.
    let host: String
    let hasUser: Bool
    /// The port, unless it is the scheme's own.
    let port: Int?

    private static let start = Pattern("^([a-z][a-z0-9+.\\-]*):[/\\\\]*([^/\\\\?#]*)", ignoresCase: true)

    /// Reads an http or https address, or nil when it is neither or a browser would refuse it.
    init?(_ text: String) {
        let ends: (UnicodeScalar) -> Bool = { $0.value <= 0x20 }
        var scalars = Array(text.unicodeScalars.drop(while: ends))
        while let last = scalars.last, ends(last) { scalars.removeLast() }
        // Browsers drop tabs and line breaks anywhere in an address.
        scalars.removeAll { $0 == "\t" || $0 == "\n" || $0 == "\r" }
        guard let match = Self.start.first(in: String(String.UnicodeScalarView(scalars))), let scheme = match.groups[1]?.lowercased(), var authority = match.groups[2] else { return nil }
        guard scheme == "https" || scheme == "http" else { return nil }
        self.scheme = scheme

        var hasUser = false
        if let at = authority.lastIndex(of: "@") {
            hasUser = !["", ":"].contains(authority[..<at])
            authority = String(authority[authority.index(after: at)...])
        }
        self.hasUser = hasUser

        var name = authority
        var port: Int?
        if let colon = authority.lastIndex(of: ":"), !authority[colon...].contains("]") {
            let digits = authority[authority.index(after: colon)...]
            guard digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
            if !digits.isEmpty {
                guard let number = Int(digits), number <= 65535 else { return nil }
                port = number == (scheme == "https" ? 443 : 80) ? nil : number
            }
            name = String(authority[..<colon])
        }
        self.port = port
        guard let host = Self.host(name) else { return nil }
        self.host = host
    }

    private static func host(_ name: String) -> String? {
        if name.hasPrefix("[") {
            return name.hasSuffix("]") && name.dropFirst().dropLast().utf8.allSatisfy { $0 == UInt8(ascii: ":") || $0 == UInt8(ascii: ".") || Character(UnicodeScalar($0)).isHexDigit } ? name.lowercased() : nil
        }
        guard let decoded = percentDecoded(name) else { return nil }
        var labels: [String] = []
        for label in mapped(decoded).parts(between: ".") {
            if !label.utf8.allSatisfy({ $0 < 0x80 }) {
                guard !label.hasPrefix("xn--"), isInternational(label), let encoded = Punycode.encode(label) else { return nil }
                labels.append("xn--\(encoded)")
            } else {
                // A name already in its ASCII form must be the form of a real one.
                if label.hasPrefix("xn--") {
                    guard let name = Punycode.decode(label.dropFirst(4)), !name.isEmpty, isInternational(name), mapped(name).isExactly(name) else { return nil }
                }
                labels.append(label)
            }
        }
        let host = labels.joined(separator: ".")
        let refused = Set(" #/:<>?@[\\]^|%".utf8)
        guard !host.isEmpty, host.utf8.allSatisfy({ $0 > 0x20 && $0 != 0x7f && !refused.contains($0) }) else { return nil }
        // A host whose last label is a number is an IPv4 address, in any of the ways to write one.
        let numbered = labels.last == "" ? labels.dropLast() : labels[...]
        if let last = numbered.last, !last.isEmpty, last.utf8.allSatisfy({ (0x30...0x39).contains($0) }) || number(last) != nil { return ipv4(Array(numbered)) }
        return host
    }

    /// The name in lower case, without the characters a host name leaves out and with the other full stops as `.`, as IDNA reads them.
    private static func mapped(_ name: String) -> String {
        let scalars = name.unicodeScalars.filter { !["\u{ad}", "\u{200b}", "\u{2060}", "\u{feff}"].contains($0) }.map { $0 == "\u{3002}" || $0 == "\u{ff0e}" || $0 == "\u{ff61}" ? "." : $0 }
        return String(String.UnicodeScalarView(scalars)).precomposedStringWithCompatibilityMapping.lowercased()
    }

    /// Whether a label may be in an international name: no accent first, and nothing without a meaning of its own.
    private static func isInternational(_ label: String) -> Bool {
        let kinds = label.unicodeScalars.map(\.properties.generalCategory)
        if let first = kinds.first, [.nonspacingMark, .spacingMark, .enclosingMark].contains(first) { return false }
        return kinds.allSatisfy { ![.control, .format, .unassigned, .privateUse, .surrogate, .lineSeparator, .paragraphSeparator, .spaceSeparator].contains($0) }
    }

    private static func percentDecoded(_ text: String) -> String? {
        guard text.contains("%") else { return text }
        let bytes = Array(text.utf8)
        var out: [UInt8] = []
        var i = 0
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "%"), i + 2 < bytes.count, let value = UInt8(String(decoding: bytes[i + 1...i + 2], as: UTF8.self), radix: 16), bytes[i + 1] != UInt8(ascii: "+"), bytes[i + 1] != UInt8(ascii: "-") {
                out.append(value)
                i += 3
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        let text = String(decoding: out, as: UTF8.self)
        return text.utf8.elementsEqual(out) ? text : nil
    }

    private static func number(_ part: String) -> UInt64? {
        if part.hasPrefix("0x") {
            let digits = part.dropFirst(2)
            return digits.isEmpty ? 0 : digits.allSatisfy(\.isHexDigit) ? UInt64(digits, radix: 16) ?? .max : nil
        }
        guard !part.isEmpty, part.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        if part.hasPrefix("0"), part.count > 1 { return part.utf8.allSatisfy { $0 < 0x38 } ? UInt64(part, radix: 8) ?? .max : nil }
        return UInt64(part) ?? .max
    }

    private static func ipv4(_ parts: [String]) -> String? {
        let numbers = parts.compactMap(number)
        guard numbers.count == parts.count, (1...4).contains(numbers.count), numbers.dropLast().allSatisfy({ $0 < 256 }) else { return nil }
        guard numbers.last! < 1 << UInt64(8 * (5 - numbers.count)) else { return nil }
        var address = numbers.last!
        for (i, value) in numbers.dropLast().enumerated() { address += value << UInt64(8 * (3 - i)) }
        return stride(from: 24, through: 0, by: -8).map { String(address >> UInt64($0) & 255) }.joined(separator: ".")
    }
}

/// Punycode (RFC 3492), the ASCII form of an international host name.
enum Punycode {
    static func encode(_ label: String) -> String? {
        let input = label.unicodeScalars.map(\.value)
        // Longer than any host name's label, and the sums below stay small.
        guard input.count <= 63 else { return nil }
        var out = input.filter { $0 < 0x80 }.map { UInt8($0) }
        var handled = out.count
        let basic = handled
        if basic > 0 { out.append(UInt8(ascii: "-")) }
        var (n, delta, bias) = (UInt32(128), 0, 72)
        while handled < input.count {
            let next = input.filter { $0 >= n }.min()!
            delta += Int(next - n) * (handled + 1)
            n = next
            for c in input {
                if c < n { delta += 1 }
                guard c == n else { continue }
                var q = delta
                var k = 36
                while true {
                    let t = min(max(k - bias, 1), 26)
                    if q < t { break }
                    out.append(digit(t + (q - t) % (36 - t)))
                    q = (q - t) / (36 - t)
                    k += 36
                }
                out.append(digit(q))
                var d = handled == basic ? delta / 700 : delta / 2
                d += d / (handled + 1)
                var steps = 0
                while d > 455 {
                    d /= 35
                    steps += 36
                }
                bias = steps + 36 * d / (d + 38)
                delta = 0
                handled += 1
            }
            delta += 1
            n += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func decode(_ label: Substring) -> String? {
        let bytes = Array(label.utf8)
        guard bytes.count <= 63 else { return nil }
        let basic = bytes.lastIndex(of: UInt8(ascii: "-")) ?? 0
        var out = bytes[..<basic].map { UInt32($0) }
        var (n, i, bias) = (128, 0, 72)
        var at = basic > 0 ? basic + 1 : 0
        while at < bytes.count {
            let old = i
            var (weight, k) = (1, 36)
            while true {
                guard at < bytes.count, let value = value(bytes[at]) else { return nil }
                at += 1
                i += value * weight
                // Past any character there is. This also keeps the sums small.
                guard i < 0x110000 * 64 else { return nil }
                let t = min(max(k - bias, 1), 26)
                if value < t { break }
                weight *= 36 - t
                guard weight < 0x110000 * 64 else { return nil }
                k += 36
            }
            var d = old == 0 ? i / 700 : (i - old) / 2
            d += d / (out.count + 1)
            var steps = 0
            while d > 455 {
                d /= 35
                steps += 36
            }
            bias = steps + 36 * d / (d + 38)
            n += i / (out.count + 1)
            i %= out.count + 1
            guard n < 0x110000 else { return nil }
            out.insert(UInt32(n), at: i)
            i += 1
        }
        var text = String.UnicodeScalarView()
        for value in out {
            guard let scalar = UnicodeScalar(value) else { return nil }
            text.append(scalar)
        }
        return String(text)
    }

    private static func value(_ digit: UInt8) -> Int? {
        switch digit {
        case 0x61...0x7a: Int(digit) - 0x61
        case 0x30...0x39: Int(digit) - 0x30 + 26
        default: nil
        }
    }

    private static func digit(_ value: Int) -> UInt8 { UInt8(value < 26 ? value + 97 : value + 22) }
}
