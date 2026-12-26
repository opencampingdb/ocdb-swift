import Foundation

/// Reads and writes `opening_hours` in OpenStreetMap's syntax, which the fact holds.
public enum OpeningHours {
    /// Why this value is not OSM opening_hours syntax, or nil when it is.
    ///
    /// The reason names the first character that did not fit and, for common mistakes, how to write it, so it can be shown to the traveller.
    public static func problem(_ value: String) -> String? {
        if value.isEmpty { return "empty" }
        var parser = OpeningHoursParser(value)
        if parser.readsWhole() { return nil }
        let units = Array(value.utf16)
        var at = min(parser.furthest, units.count)
        while at < units.count, units[at] == 0x20 { at += 1 }
        let place = at >= units.count ? "at the end" : "at character \(at + 1) (\"\(String(decoding: units[at..<min(at + 12, units.count)], as: UTF16.self))\")"
        return "not OSM opening_hours syntax \(place)" + (hint(value).map { ": \($0)" } ?? "")
    }

    private static let longWeekday = Pattern("\\b(mon|tue|tues|wed|thu|thur|thurs|fri|sat|sun)(day)?\\b", ignoresCase: true)
    private static let twelveHour = Pattern("\\d\\s*(am|pm)\\b", ignoresCase: true)
    private static let otherTimes = Pattern("\\b\\d{1,2}\\.\\d{2}\\b|\\b\\d{4}\\s*-\\s*\\d{4}\\b|\\b\\d:\\d{2}\\b")

    /// A hint for a mistake travellers often make.
    private static func hint(_ text: String) -> String? {
        if longWeekday.matches(text) { return "write weekdays as two letters: Mo Tu We Th Fr Sa Su" }
        if twelveHour.matches(text) { return "write times in 24 hour form, such as 08:00-17:00" }
        if otherTimes.matches(text) { return "write times as HH:MM, such as 08:00-17:00" }
        return nil
    }

    // MARK: Open months

    private static let month = "(\(OpeningHoursParser.months.joined(separator: "|")))"
    private static let weekday = "(?:Mo|Tu|We|Th|Fr|Sa|Su)"
    private static let weekdays = "\(weekday)(?:-\(weekday))?(?:,\(weekday)(?:-\(weekday))?)*"
    private static let timespan = "\\d{2}:\\d{2}-\\d{2}:\\d{2}"
    private static let times = "\(timespan)(?:,\(timespan))*"
    /// A month range (`Apr-Oct`) or a date range (`Apr 01-Oct 31`), with its months and days.
    private static let monthsPart = "(?:\(month)-\(month)|\(month) (\\d{1,2})-\(month) (\\d{1,2}))"
    private static let openMonthsText = Pattern("^\(monthsPart)(?::? (?:\(weekdays)(?: \(times))?|\(times)))?$")
    private static let closedMonthsText = Pattern("^\(monthsPart) (?:closed|off)$")
    private static let leadingMonths = Pattern("^\(monthsPart):? ?")
    private static let weekly = Pattern("^(?:\(weekdays)(?: \(times))?|\(times))$")
    private static let monthRange = Pattern("^\(month)-\(month)$")

    /// The first and last month (0 for January) of a month range or a date range of whole months.
    private static func wholeMonths(_ match: Pattern.Match) -> (Int, Int)? {
        func index(_ name: String?) -> Int { name.flatMap(OpeningHoursParser.months.firstIndex(of:)) ?? -1 }
        var range = (index(match.groups[1]), index(match.groups[2]))
        if match.groups[1] == nil {
            range = (index(match.groups[3]), index(match.groups[5]))
            let last = Int(match.groups[6] ?? "") ?? 0
            // Feb 28 and Feb 29 are both the last of February.
            guard Int(match.groups[4] ?? "") == 1, last == OpeningHoursParser.monthDays[range.1] || (range.1 == 1 && last == 28) else { return nil }
        }
        return range.0 == range.1 ? nil : range
    }

    /// The months a value says the place is open, as one month range such as
    /// `Apr-Oct` or `Dec-Feb`, or nil when it does not say so with certainty.
    ///
    /// It reads one rule: a range of two different months, alone or followed by
    /// weekdays and clock times that apply in it. A date range of whole months
    /// counts, and a month range on its own that is `closed` or `off` gives the
    /// months around it: `Feb-Apr closed` is `May-Jan`. Anything else is nil. `months(in:)` reads the range.
    public static func openMonths(_ openingHours: String) -> String? {
        guard problem(openingHours) == nil else { return nil }
        let names = OpeningHoursParser.months
        if let open = openMonthsText.first(in: openingHours) { return wholeMonths(open).map { "\(names[$0.0])-\(names[$0.1])" } }
        guard let closed = closedMonthsText.first(in: openingHours).flatMap(wholeMonths) else { return nil }
        let first = (closed.1 + 1) % 12
        let last = (closed.0 + 11) % 12
        // Closed all year but one month, or all year.
        if first == last || (closed.0 - closed.1 + 12) % 12 == 1 { return nil }
        return "\(names[first])-\(names[last])"
    }

    /// The value with one month range, such as `Apr-Oct`, in front of its weekly
    /// hours, replacing any month range already there, so `openMonths` reads it
    /// back. Write a place's open months from a From and a To month with it.
    ///
    /// Nil when `range` is not a range of two different months, or the value is
    /// more than weekdays, clock times and one month range, such as one with
    /// holidays, sunset or a comment: ask the traveller to edit that by hand.
    public static func withOpenMonths(_ openingHours: String, _ range: String) -> String? {
        guard isMonthRange(range) else { return nil }
        let hours = withoutOpenMonths(openingHours)
        if hours.isEmpty { return range }
        guard weekly.matches(hours), problem(hours) == nil else { return nil }
        return "\(range) \(hours)"
    }

    /// The value without the month range `openMonths` reads at its start: the
    /// weekly hours, or an empty string when it was the range alone. A value `openMonths` answers nil for comes back unchanged.
    public static func withoutOpenMonths(_ openingHours: String) -> String {
        if openMonths(openingHours) == nil { return openingHours }
        if closedMonthsText.matches(openingHours) { return "" }
        return leadingMonths.replace(in: openingHours, with: "")
    }

    // MARK: Month ranges

    /// Month names as OSM writes them.
    public static let monthNames = OpeningHoursParser.months

    /// Whether a value is one range of two different months, such as `May-Sep` or `Dec-Feb`, as `pets_months` holds it.
    public static func isMonthRange(_ value: String) -> Bool {
        monthRange.first(in: value).map { $0.groups[1] != $0.groups[2] } ?? false
    }

    /// The months (1 to 12) a month range covers, from its first, wrapping the year end. Empty when it is not one.
    public static func months(in range: String) -> [Int] {
        guard isMonthRange(range) else { return [] }
        let ends = range.split(separator: "-").compactMap { monthNames.firstIndex(of: String($0)) }
        return (0...((ends[1] - ends[0] + 12) % 12)).map { (ends[0] + $0) % 12 + 1 }
    }
}
