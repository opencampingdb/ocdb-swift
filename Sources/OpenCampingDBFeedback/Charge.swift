import Foundation

/// A charge as OpenStreetMap writes it: `57 AUD/night`, `15 AUD/person/night` or `5 AUD/vehicle`.
///
/// Values from OSM are kept as OSM has them, so a place may hold a charge this cannot read: show it as it is.
public struct Charge: Hashable, Sendable {
    /// The time units a charge may end with.
    public enum TimeUnit: String, Hashable, Sendable, CaseIterable {
        case minute, hour, day, night, week, month, year
    }

    /// The amount, such as 57 or 2.95.
    public let amount: Double
    /// The ISO 4217 currency code, such as `AUD`.
    public let currency: String
    /// What the charge is for, such as `person` or `vehicle`, when it says.
    public let unit: String?
    /// How long the charge covers, such as a night, when it says.
    public let per: TimeUnit?

    /// The longest value OSM allows for a tag.
    public static let maxLength = 255

    private static let slash = Pattern(" ?/ ?")
    private static let amountText = Pattern("^(?:0|[1-9]\\d{0,6})(?:\\.\\d{1,2})?$")
    private static let currencyText = Pattern("^[A-Z]{3}$")
    // A unit is a word, or a quantity and a word (`1.5 litre`).
    private static let unitText = Pattern("^(?:\\d+(?:\\.\\d+)? )?[A-Za-z][A-Za-z0-9_]*$")

    /// Reads a charge, or nil when the text is not in OSM's syntax.
    public init?(_ text: String) {
        guard !text.isEmpty, text.length <= Self.maxLength, text.isExactly(text.trimmed) else { return nil }
        var parts = Self.slash.split(text)
        guard parts.count <= 3 else { return nil }
        let head = parts.removeFirst().split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard head.count == 2, Self.amountText.matches(head[0]), Self.currencyText.matches(head[1]), let amount = Double(head[0]) else { return nil }
        guard !parts.contains(where: \.isEmpty) else { return nil }
        self.amount = amount
        currency = head[1]
        per = parts.last.flatMap(TimeUnit.init(rawValue:))
        if per != nil { parts.removeLast() }
        guard parts.count <= 1 else { return nil }
        if let unit = parts.first { guard Self.unitText.matches(unit), TimeUnit(rawValue: unit) == nil else { return nil } }
        unit = parts.first
    }
}

/// One exception of a `charge_conditional` value, such as `75 AUD/night @ (Dec-Jan)`.
public struct ChargeCondition: Hashable, Sendable {
    public let charge: Charge
    /// The condition, without the parentheses around it, such as `Dec-Jan`.
    public let condition: String

    /// The exceptions a `charge_conditional` value states, in order, or nil when it is not in OSM's syntax. When several match, the last one wins.
    public static func read(_ text: String) -> [ChargeCondition]? {
        guard !text.isEmpty, text.length <= Charge.maxLength, text.isExactly(text.trimmed), let pairs = splitOutsideParentheses(text) else { return nil }
        var out: [ChargeCondition] = []
        for pair in pairs {
            let sides = pair.split(separator: "@", omittingEmptySubsequences: false).map { String($0).trimmed }
            guard sides.count == 2, let charge = Charge(sides[0]) else { return nil }
            var condition = sides[1]
            let isWrapped = condition.length >= 2 && condition.hasPrefix("(") && condition.hasSuffix(")") && splitOutsideParentheses(String(condition.dropFirst().dropLast())) != nil
            if isWrapped {
                condition = String(condition.dropFirst().dropLast()).trimmed
            } else if condition.contains("(") || condition.contains(")") || condition.contains(";") {
                return nil
            }
            if condition.isEmpty { return nil }
            out.append(ChargeCondition(charge: charge, condition: condition))
        }
        return out
    }

    /// Splits at the semicolons outside parentheses, or nil when the parentheses do not balance.
    private static func splitOutsideParentheses(_ text: String) -> [String]? {
        var parts = [String.UnicodeScalarView()]
        var depth = 0
        for c in text.unicodeScalars {
            if c == ";", depth == 0 {
                parts.append(String.UnicodeScalarView())
                continue
            }
            if c == "(" { depth += 1 }
            if c == ")" { depth -= 1 }
            if depth < 0 { return nil }
            parts[parts.count - 1].append(c)
        }
        return depth == 0 ? parts.map(String.init) : nil
    }
}
