import Foundation

/// A regular expression that reads text as the JavaScript package's does.
///
/// The checks here must answer as `@opencampingdb/ocdb-js/feedback` and the intake do,
/// so the patterns are the same, and `\d`, `\s` and `\b` mean what they mean
/// there: ASCII digits, JavaScript's own list of spaces, and the edges of
/// ASCII words. Foundation's engine reads all three as Unicode does.
struct Pattern: @unchecked Sendable {
    private let expression: NSRegularExpression
    private let ignoresCase: Bool

    /// - Parameter ignoresCase: Matches ASCII letters in either case. Write the pattern's own in lower case.
    init(_ source: String, ignoresCase: Bool = false, unicodeCase: Bool = false) {
        do {
            expression = try NSRegularExpression(pattern: Self.translated(source), options: unicodeCase ? [.caseInsensitive] : [])
        } catch {
            preconditionFailure("a pattern of the package does not compile: \(source)")
        }
        self.ignoresCase = ignoresCase
    }

    static let space = "\\t\\n\\u000B\\f\\r\\u0020\\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF"
    private static let edge = "(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))"

    private static func translated(_ source: String) -> String {
        var out = ""
        var inClass = false
        var characters = source.makeIterator()
        while let c = characters.next() {
            switch c {
            case "\\":
                guard let escaped = characters.next() else { return out }
                switch escaped {
                case "d": out += inClass ? "0-9" : "[0-9]"
                case "D": out += "[^0-9]"
                case "s": out += inClass ? space : "[\(space)]"
                case "S": out += "[^\(space)]"
                case "b": out += edge
                default: out += "\\\(escaped)"
                }
            case "[" where !inClass:
                inClass = true
                out += "["
            case "[", "&", "~": out += inClass ? "\\\(c)" : "\(c)"
            case "]":
                inClass = false
                out += "]"
            // Foundation's `$` also matches before a line break that ends the text.
            case "$" where !inClass: out += "\\z"
            default: out.append(c)
            }
        }
        return out
    }

    struct Match {
        /// The whole match, then each group, nil for a group that took no part.
        let groups: [String?]
        /// Where it is, in UTF-16 units.
        let range: Range<Int>
        var text: String { groups[0]! }
    }

    private func searched(_ text: String) -> String {
        guard ignoresCase else { return text }
        // ASCII alone, so every place in the text stays where it was.
        return String(String.UnicodeScalarView(text.unicodeScalars.map { (65...90).contains($0.value) ? UnicodeScalar($0.value + 32)! : $0 }))
    }

    private func match(_ result: NSTextCheckingResult, in text: NSString) -> Match {
        Match(
            groups: (0..<result.numberOfRanges).map { i in
                let range = result.range(at: i)
                return range.location == NSNotFound ? nil : text.substring(with: range)
            },
            range: result.range.location..<result.range.location + result.range.length
        )
    }

    func matches(_ text: String) -> Bool { first(in: text) != nil }

    func first(in text: String) -> Match? {
        let whole = NSRange(location: 0, length: text.utf16.count)
        return expression.firstMatch(in: searched(text), range: whole).map { match($0, in: text as NSString) }
    }

    func all(in text: String) -> [Match] {
        let whole = NSRange(location: 0, length: text.utf16.count)
        let string = text as NSString
        return expression.matches(in: searched(text), range: whole).map { match($0, in: string) }
    }

    /// `text` with each match replaced by what `replacement` gives for it.
    func replace(in text: String, _ replacement: (Match) -> String) -> String {
        let found = all(in: text)
        if found.isEmpty { return text }
        let string = text as NSString
        var out = ""
        var at = 0
        for match in found {
            out += string.substring(with: NSRange(location: at, length: match.range.lowerBound - at)) + replacement(match)
            at = match.range.upperBound
        }
        return out + string.substring(from: at)
    }

    func replace(in text: String, with replacement: String) -> String { replace(in: text) { _ in replacement } }

    /// The parts of `text` between matches.
    func split(_ text: String) -> [String] {
        let string = text as NSString
        var out: [String] = []
        var at = 0
        for match in all(in: text) {
            out.append(string.substring(with: NSRange(location: at, length: match.range.lowerBound - at)))
            at = match.range.upperBound
        }
        return out + [string.substring(from: at)]
    }
}

extension String {
    /// Without the spaces and line breaks at either end, by JavaScript's list of them.
    var trimmed: String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.isScriptSpace }), let last = scalars.lastIndex(where: { !$0.isScriptSpace }) else { return "" }
        return String(scalars[first...last])
    }

    /// Its length as the limits count it: UTF-16 units, as JavaScript does.
    var length: Int { utf16.count }

    /// The text between each `separator`, by itself or with an accent of its own after it.
    func parts(between separator: UnicodeScalar) -> [String] {
        unicodeScalars.split(separator: separator, omittingEmptySubsequences: false).map { String($0) }
    }

    /// In lower case as JavaScript writes it, with a Greek sigma that ends a word as ς. `lowercased()` leaves that as σ.
    var inLowerCase: String {
        guard unicodeScalars.contains("\u{3a3}") else { return lowercased() }
        let scalars = Array(unicodeScalars)
        var out = String.UnicodeScalarView()
        for (i, scalar) in scalars.enumerated() {
            if scalar == "\u{3a3}" {
                let follows = scalars[..<i].last { !$0.properties.isCaseIgnorable }?.properties.isCased ?? false
                let goesOn = scalars[(i + 1)...].first { !$0.properties.isCaseIgnorable }?.properties.isCased ?? false
                out.append(follows && !goesOn ? "\u{3c2}" : "\u{3c3}")
            } else {
                out.append(contentsOf: scalar.properties.lowercaseMapping.unicodeScalars)
            }
        }
        return String(out)
    }

    /// The same characters in the same form. `==` also takes two ways to write one letter as equal.
    func isExactly(_ other: String) -> Bool { utf8.elementsEqual(other.utf8) }
}

extension UnicodeScalar {
    var isScriptSpace: Bool {
        switch value {
        case 0x09...0x0d, 0x20, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff: true
        default: false
        }
    }
}
