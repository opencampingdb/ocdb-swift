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
        guard let decoded = percentDecoded(name), let mapped = mapped(decoded) else { return nil }
        var labels: [String] = []
        for label in mapped.parts(between: ".") {
            if !label.utf8.allSatisfy({ $0 < 0x80 }) {
                guard !label.hasPrefix("xn--"), isInternational(label), let encoded = Punycode.encode(label) else { return nil }
                labels.append("xn--\(encoded)")
            } else {
                // A name already in its ASCII form must be the form of a real one.
                if label.hasPrefix("xn--") {
                    guard let name = Punycode.decode(label.dropFirst(4)), !name.isEmpty, isInternational(name), let again = Self.mapped(name), again.isExactly(name) else { return nil }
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

    /// What a host name leaves out: soft hyphens, joiners of no width and the characters that only choose how another looks.
    private static func isIgnored(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0xad, 0x34f, 0x180b...0x180d, 0x180f, 0x200b, 0x2060, 0x2064, 0xfe00...0xfe0f, 0xfeff, 0xe0100...0xe01ef: true
        default: false
        }
    }

    /// The name in lower case, without the characters a host name leaves out and with the other full stops as `.`, as IDNA reads them.
    /// Nil when it holds a character that would only read as one with a full stop, such as U+2024.
    private static func mapped(_ name: String) -> String? {
        var kept = String.UnicodeScalarView()
        for scalar in name.unicodeScalars where !isIgnored(scalar) {
            if scalar == "\u{3002}" || scalar == "\u{ff0e}" || scalar == "\u{ff61}" {
                kept.append(".")
            } else if scalar.value >= 0x2000, String(scalar).precomposedStringWithCompatibilityMapping.unicodeScalars.contains(where: { $0 == "." || $0 == "\u{3002}" }) {
                return nil
            } else {
                kept.append(scalar)
            }
        }
        return String(kept).precomposedStringWithCompatibilityMapping.lowercased()
    }

    /// The signs that take a letter's vowel away, in the scripts of India and Sri Lanka.
    private static let viramas: Set<UInt32> = [0x94d, 0x9cd, 0xa4d, 0xacd, 0xb4d, 0xbcd, 0xc4d, 0xccd, 0xd4d, 0xdca]

    /// Characters that show as nothing, after `mapped`, and the one that stands for text that could not be read.
    private static let blanks: Set<UInt32> = [0x115f, 0x1160, 0x17b4, 0x17b5, 0xfffd]

    /// Whether a character is in one of the blocks of scripts written from right to left.
    private static func isRightToLeft(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x590...0x8ff, 0xfb1d...0xfdff, 0xfe70...0xfefe, 0x10800...0x10fff, 0x1e800...0x1efff: true
        default: false
        }
    }

    /// Whether a label may be in an international name: no accent first, and nothing without a meaning of its own.
    private static func isInternational(_ label: String) -> Bool {
        let scalars = Array(label.unicodeScalars)
        let kinds = scalars.map(\.properties.generalCategory)
        if let first = kinds.first, [.nonspacingMark, .spacingMark, .enclosingMark].contains(first) { return false }
        // One label is not written in both directions.
        let letters: Set<Unicode.GeneralCategory> = [.uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter]
        let directions = zip(scalars, kinds).filter { letters.contains($1) || $1 == .decimalNumber && isRightToLeft($0) }.map { isRightToLeft($0.0) }
        if Set(directions).count > 1 { return false }
        return scalars.indices.allSatisfy { i in
            // Joins the letters of some Indian scripts, after the sign that takes a letter's vowel away.
            if scalars[i] == "\u{200c}" || scalars[i] == "\u{200d}" { return i > 0 && viramas.contains(scalars[i - 1].value) }
            if blanks.contains(scalars[i].value) || (0x2ff0...0x2fff).contains(scalars[i].value) { return false }
            return ![.control, .format, .unassigned, .privateUse, .surrogate, .lineSeparator, .paragraphSeparator, .spaceSeparator].contains(kinds[i])
        }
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
