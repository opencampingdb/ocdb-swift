import Foundation

/// Times as JavaScript and the intake write them, read and written without a
/// formatter, whose answer depends on the phone's settings.
enum Timestamp {
    /// Days from 1970-01-01 to a date.
    private static func days(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    /// The time as `2026-11-01T00:00:00.000Z`.
    static func text(_ date: Date) -> String {
        // Outside the years 1 to 9999 the text has another form, and no phone's clock is there.
        // To the microsecond first: a date holds 0.678 seconds as a little less.
        let milliseconds = Int(min(max(((date.timeIntervalSince1970 * 1_000_000).rounded() / 1000).rounded(.down), -62_135_596_800_000), 253_402_300_799_999))
        let day = Int((Double(milliseconds) / 86_400_000).rounded(.down))
        let rest = milliseconds - day * 86_400_000
        let shifted = day + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let m = (5 * dayOfYear + 2) / 153
        let month = m < 10 ? m + 3 : m - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        func pad(_ n: Int, _ width: Int = 2) -> String { String(repeating: "0", count: max(0, width - String(n).count)) + String(n) }
        return "\(pad(year, 4))-\(pad(month))-\(pad(dayOfYear - (153 * m + 2) / 5 + 1))T\(pad(rest / 3_600_000)):\(pad(rest / 60000 % 60)):\(pad(rest / 1000 % 60)).\(pad(rest % 1000, 3))Z"
    }

    private static let iso = Pattern("^(\\d{4})-(\\d{2})-(\\d{2})(?:T(\\d{2}):(\\d{2})(?::(\\d{2})(?:\\.(\\d{1,9}))?)?(Z|[+\\-]\\d{2}:\\d{2}))?$")

    /// Reads an ISO 8601 date, or date and time with its zone. A date alone is its start in UTC.
    static func date(_ text: String) -> Date? {
        guard let found = iso.first(in: text) else { return nil }
        func part(_ i: Int) -> Int { found.groups[i].flatMap { Int($0) } ?? 0 }
        let (year, month, day, hour, minute, second) = (part(1), part(2), part(3), part(4), part(5), part(6))
        guard let days = whole(year, month, day, hour, minute, second) else { return nil }
        var seconds = Double(days)
        if let fraction = found.groups[7] { seconds += Double("0.\(fraction)") ?? 0 }
        if let zone = found.groups[8], zone != "Z" {
            let (hours, minutes) = (Int(zone.dropFirst().prefix(2)) ?? 0, Int(zone.suffix(2)) ?? 0)
            guard hours < 24, minutes < 60 else { return nil }
            seconds -= Double((zone.hasPrefix("-") ? -1 : 1) * (hours * 3600 + minutes * 60))
        }
        return Date(timeIntervalSince1970: seconds)
    }

    private static let version = Pattern("^(\\d{4})(\\d{2})(\\d{2})T(\\d{2})(\\d{2})(\\d{2})Z(?:-|$)")

    /// The commit time a release's `data_version` starts with, such as `20261030T160000Z-abc1234`.
    static func dataVersion(_ text: String) -> Date? {
        guard let found = version.first(in: text) else { return nil }
        let parts = found.groups.dropFirst().map { Int($0 ?? "") ?? 0 }
        return whole(parts[0], parts[1], parts[2], parts[3], parts[4], parts[5]).map { Date(timeIntervalSince1970: Double($0)) }
    }

    /// Seconds since 1970, or nil when it is no real date and time.
    private static func whole(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Int? {
        guard (1...12).contains(month), day >= 1, hour < 24, minute < 60, second < 60 else { return nil }
        let next = month == 12 ? days(year + 1, 1, 1) : days(year, month + 1, 1)
        guard day <= next - days(year, month, 1) else { return nil }
        return (days(year, month, day)) * 86400 + hour * 3600 + minute * 60 + second
    }
}
