/// Reads one value by the OSM opening_hours grammar, specification 0.7.4, as
/// opening_hours.js 3.15 reads it.
///
/// This follows `hours.ts` of `@opencampingdb/ocdb-js/feedback` step for step, so both
/// take and refuse the same values. A change to one goes in the other, and the
/// comments there say why each rule is as it is.
struct OpeningHoursParser {
    private static let weekdays = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    /// The last day of each month, with Feb 29 allowed.
    static let monthDays = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    private static let events = ["sunrise", "sunset", "dawn", "dusk"]
    /// The minutes after midnight opening_hours.js takes for each event when it checks an open end.
    private static let eventMinutes = [6 * 60, 18 * 60, 5 * 60 + 30, 18 * 60 + 30]
    /// The most days before easter a date in a date range may be.
    private static let maxEasterBack = 80
    private static let day = 24 * 60

    /// The value in UTF-16 units, which places are counted in.
    private let text: [UInt16]
    private(set) var position = 0
    /// The furthest character any attempt reached, for the reason given back.
    private(set) var furthest = 0
    /// The month of the last date read as a day or same month day range, which a following `,DD` continues.
    private var dayListMonth: Int?
    /// The day of the last plain date read, where a bare end day such as the `26` of `Dec 25-26` starts.
    private var lastDay = 1
    private var lastHadYear = false
    private var lastEasterBack = 0
    private var lastNthWeekday = false
    /// Whether the last date range read was one nth weekday date, which ends a list.
    private var endsList = false
    private var lastYear = 0
    /// Whether the rule just read ends in times, a modifier or a comment, which a `,` can follow as a rule separator.
    private var commaMayFollow = false
    private var endsInTimes = false

    init(_ value: String) { text = Array(value.utf16) }

    /// True when the whole text is one opening_hours value.
    mutating func readsWhole() -> Bool {
        guard ruleSequence() else { return false }
        while attempt({ p in (p.literal(";") || p.literal("||") || (p.commaMayFollow && p.literal(","))) && p.ruleSequence() }) {}
        skipSpaces()
        return position == text.count
    }

    // MARK: Parts

    private func unit(_ at: Int) -> UInt16? { at < text.count ? text[at] : nil }
    private static func isLetter(_ unit: UInt16?) -> Bool { unit.map { (65...90).contains($0) || (97...122).contains($0) } ?? false }
    private static func isDigit(_ unit: UInt16?) -> Bool { unit.map { (48...57).contains($0) } ?? false }

    private mutating func mark() { furthest = max(furthest, position) }

    /// Runs `body`, and puts the position back when it fails.
    private mutating func attempt(_ body: (inout Self) -> Bool) -> Bool {
        mark()
        let start = position
        let month = dayListMonth
        if body(&self) {
            mark()
            return true
        }
        mark()
        position = start
        dayListMonth = month
        return false
    }

    private mutating func skipSpaces() { while unit(position) == 0x20 { position += 1 } }

    /// The next part, after any spaces. A word does not match the start of a longer word.
    private mutating func literal(_ word: String) -> Bool {
        let start = position
        skipSpaces()
        let units = Array(word.utf16)
        if text[position...].starts(with: units) {
            let end = position + units.count
            if !(Self.isLetter(units.last) && Self.isLetter(unit(end))) {
                position = end
                mark()
                return true
            }
        }
        position = start
        return false
    }

    /// Which of `words` is the next part.
    private mutating func index(_ words: [String]) -> Int? {
        for (i, word) in words.enumerated() where literal(word) { return i }
        return nil
    }

    /// A run of digits that is not followed by another digit, after any spaces.
    private mutating func number(_ digits: ClosedRange<Int>) -> Int? {
        let start = position
        skipSpaces()
        var end = position
        while Self.isDigit(unit(end)) { end += 1 }
        guard digits.contains(end - position) else {
            position = start
            return nil
        }
        // At most nine digits are ever asked for, so this fits.
        let value = text[position..<end].reduce(0) { $0 * 10 + Int($1 - 48) }
        position = end
        mark()
        return value
    }

    /// A whole number from 1, not zero padded.
    private mutating func positive(_ most: Int = .max) -> Bool {
        attempt { p in
            p.skipSpaces()
            if p.unit(p.position) == 48 { return false }
            guard let value = p.number(1...9) else { return false }
            return value <= most
        }
    }

    private mutating func comment() -> Bool {
        attempt { p in
            guard p.literal("\""), let end = p.text[p.position...].firstIndex(of: 0x22), end > p.position else { return false }
            p.position = end + 1
            return true
        }
    }

    /// One or more items separated by commas.
    private mutating func list(_ item: (inout Self) -> Bool) -> Bool {
        guard item(&self) else { return false }
        while attempt({ p in p.literal(",") && item(&p) }) {}
        return true
    }

    // MARK: Times

    /// `HH:MM` as minutes after midnight, up to `most`.
    private mutating func hourMinutes(_ most: Int) -> Int? {
        var minutes: Int?
        _ = attempt { p in
            guard let h = p.number(2...2), p.literal(":"), let m = p.number(2...2), m <= 59, h * 60 + m <= most else { return false }
            minutes = h * 60 + m
            return true
        }
        return minutes
    }

    /// `sunrise`, `(sunset-01:00)` and the like, as minutes after midnight.
    private mutating func variableTime() -> Int? {
        if let event = index(Self.events) { return Self.eventMinutes[event] }
        var at: Int?
        _ = attempt { p in
            guard p.literal("("), let event = p.index(Self.events) else { return false }
            let sign = p.literal("+") ? 1 : p.literal("-") ? -1 : 0
            guard sign != 0, let offset = p.hourMinutes(Self.day), p.literal(")") else { return false }
            at = Self.eventMinutes[event] + sign * offset
            return true
        }
        return at
    }

    private mutating func time(_ most: Int) -> Int? { hourMinutes(most) ?? variableTime() }

    private mutating func timespan() -> Bool {
        attempt { p in
            guard let from = p.time(Self.day - 1) else { return false }
            if p.literal("+") { return true }
            guard p.literal("-"), let to = p.time(2 * Self.day) else { return false }
            if p.literal("+") {
                if from < 0 || from >= Self.day { return false }
                if to < from ? to >= 17 * 60 : to > 40 * 60 { return false }
            }
            return true
        }
    }

    // MARK: Weekdays and holidays

    /// An nth from 1 to 5.
    private mutating func nth() -> Int? { index(["1", "2", "3", "4", "5"]).map { $0 + 1 } }

    /// `-1`, `2`, or a range such as `2-4` that does not run backwards.
    private mutating func nthEntry() -> Bool {
        if attempt({ p in p.literal("-") && p.nth() != nil }) { return true }
        return attempt { p in
            guard let from = p.nth() else { return false }
            var backwards = false
            _ = p.attempt { p in
                guard p.literal("-"), let to = p.nth() else { return false }
                backwards = to < from
                return true
            }
            return !backwards
        }
    }

    /// `+2 days`, `-1 day` and the like, of at most `most` days.
    @discardableResult
    private mutating func dayOffset(_ most: Int) -> Bool {
        attempt { p in (p.literal("+") || p.literal("-")) && p.positive(most) && (p.literal("days") || p.literal("day")) }
    }

    private mutating func weekdayRange() -> Bool {
        attempt { p in
            guard p.index(Self.weekdays) != nil else { return false }
            if p.attempt({ p in p.literal("-") && p.index(Self.weekdays) != nil }) { return true }
            if p.attempt({ p in p.literal("[") && p.list { $0.nthEntry() } && p.literal("]") }) { p.dayOffset(6) }
            return true
        }
    }

    private mutating func holiday() -> Bool {
        let isPublic = attempt { p in
            guard p.literal("PH") else { return false }
            p.dayOffset(1)
            return true
        }
        return isPublic || literal("SH")
    }

    /// Weekdays, holidays, or both: `Mo-Fr`, `PH`, `PH,Sa,Su`, `Sa,Su,PH` or `PH Mo`.
    private mutating func weekdaySelector() -> Bool {
        attempt { p in
            if p.list({ $0.holiday() }) {
                if !p.attempt({ p in p.literal(",") && p.list { $0.weekdayRange() } }) { _ = p.list { $0.weekdayRange() } }
                return true
            }
            guard p.list({ $0.weekdayRange() }) else { return false }
            _ = p.attempt { p in p.literal(",") && p.list { $0.holiday() } }
            return true
        }
    }

    // MARK: Years, dates and weeks

    private mutating func year() -> Bool {
        attempt { p in
            // A year is never followed by `:`, which would make it a time, or straight by a letter.
            guard let year = p.number(4...4), year > 1900, !Self.isLetter(p.unit(p.position)), !p.literal(":") else { return false }
            p.lastYear = year
            return true
        }
    }

    /// `/2`, a step, when there is one.
    private mutating func step() { _ = attempt { p in p.literal("/") && p.positive() } }

    /// A year selector. A single year in front of a month or `easter` belongs to the date or month range instead.
    private mutating func yearRange() -> Bool {
        attempt { p in
            guard p.year() else { return false }
            let first = p.lastYear
            if p.literal("+") { return true }
            let isRange = p.attempt { p in
                guard p.literal("-"), p.year(), p.lastYear > first else { return false }
                p.step()
                return true
            }
            if isRange { return true }
            let at = p.position
            let isDate = p.index(Self.months) != nil || p.literal("easter")
            p.position = at
            return !isDate
        }
    }

    /// Whether a `:` and minutes follow, which make a number the hour of a time. A `:` and a time end a date.
    private func isHour() -> Bool {
        var at = position
        while unit(at) == 0x20 { at += 1 }
        guard unit(at) == 0x3a else { return false }
        at += 1
        while unit(at) == 0x20 { at += 1 }
        guard Self.isDigit(unit(at)), Self.isDigit(unit(at + 1)) else { return false }
        at += 2
        while unit(at) == 0x20 { at += 1 }
        return unit(at) != 0x3a
    }

    /// A day of `month` (0 for January), one or two digits, from `from` on.
    private mutating func dayNumber(_ month: Int, from: Int = 1) -> Int? {
        var day: Int?
        _ = attempt { p in
            guard let d = p.number(1...2), d >= from, d <= Self.monthDays[month], !p.isHour() else { return false }
            day = d
            return true
        }
        return day
    }

    private enum DateStart {
        case day(month: Int)
        case other
    }

    /// A date: `Dec 25`, `Apr Su[1]` (which may take a day offset) or `easter` (which may take one too).
    private mutating func date() -> DateStart? {
        var found: DateStart?
        _ = attempt { p in
            p.lastHadYear = p.year()
            p.lastNthWeekday = false
            p.lastEasterBack = 0
            if p.literal("easter") {
                let at = p.position
                if p.attempt({ p in p.literal("-") && p.positive(199) && (p.literal("days") || p.literal("day")) }) {
                    p.lastEasterBack = p.text[at...].drop { !Self.isDigit($0) }.prefix { Self.isDigit($0) }.reduce(0) { $0 * 10 + Int($1 - 48) }
                } else {
                    p.dayOffset(199)
                }
                found = .other
                return true
            }
            guard let month = p.index(Self.months) else { return false }
            if let day = p.dayNumber(month) {
                p.lastDay = day
                found = .day(month: month)
                return true
            }
            let isNth = p.attempt { p in
                guard p.index(Self.weekdays) != nil, p.literal("[") else { return false }
                _ = p.literal("-")
                return p.nth() != nil && p.literal("]")
            }
            guard isNth else { return false }
            p.dayOffset(6)
            p.lastNthWeekday = true
            found = .other
            return true
        }
        return found
    }

    /// A date range, or a month range such as `Apr-Oct` or `Jan`.
    private mutating func monthdayRange() -> Bool {
        let isDates = attempt { p in
            guard let from = p.date() else { return false }
            let hadYear = p.lastHadYear
            let startBack = p.lastEasterBack
            p.endsList = p.lastNthWeekday
            if case .day(let month) = from { p.dayListMonth = month } else { p.dayListMonth = nil }
            _ = p.attempt { p in
                guard p.literal("-") else { return false }
                let hasEnd = p.attempt { p in
                    p.date() != nil && p.lastHadYear == hadYear && startBack <= Self.maxEasterBack && p.lastEasterBack <= Self.maxEasterBack
                }
                if hasEnd {
                    p.dayListMonth = nil
                    p.endsList = false
                    return true
                }
                guard case .day(let month) = from else { return false }
                return p.dayNumber(month, from: p.lastDay) != nil
            }
            return true
        }
        if isDates { return true }
        return attempt { p in
            let hasYear = p.year()
            guard p.index(Self.months) != nil else { return false }
            let isRange = p.attempt { p in p.literal("-") && p.index(Self.months) != nil }
            // Digits after a year and one month are read as the month's day, so times are refused there: `2027 Feb 08:00-17:00`.
            if hasYear, !isRange, Self.isDigit(p.text[p.position...].first { $0 != 0x20 }) { return false }
            p.dayListMonth = nil
            p.endsList = false
            return true
        }
    }

    /// Days that carry on a date's month in a list, such as the `26` and `28-30` of `Dec 25,26,28-30`.
    private mutating func dayListItem() -> Bool {
        attempt { p in
            guard let month = p.dayListMonth, let from = p.dayNumber(month) else { return false }
            _ = p.attempt { p in p.literal("-") && p.dayNumber(month, from: from) != nil }
            return true
        }
    }

    private static let monthOnlyText = Pattern("^ *(\\d{4} +)?[A-Z][a-z]{2}( *- *[A-Z][a-z]{2})?$")
    private static let oneMonthText = Pattern("^ *(\\d{4} +)?[A-Z][a-z]{2}$")
    private static let singleDayText = Pattern("^ *(\\d{4} +)?[A-Z][a-z]{2} *\\d{1,2}$")
    private static let startsWithYear = Pattern("^ *\\d{4}")
    private static let nthWeekdayNext = Pattern("^ *(Mo|Tu|We|Th|Fr|Sa|Su) *\\[")
    private static let easterNext = Pattern("^ *(\\d{4} *)?easter")
    private static let timeNext = Pattern("^ *: *\\d")

    private func string(_ range: Range<Int>) -> String { String(decoding: text[range], as: UTF16.self) }
    private var rest: String { string(position..<text.count) }

    /// Dates and month ranges in a list. `easter` does not follow a month range in it, and nothing follows a lone nth weekday date.
    private mutating func monthdaySelector() -> Bool {
        dayListMonth = nil
        var isFirst = true
        var monthOnly = false
        var sawMonthOnly = false
        var singleDay = false
        func item(_ p: inout Self) -> Bool {
            p.attempt { p in
                let start = p.position
                guard p.monthdayRange() else { return false }
                let read = p.string(start..<p.position)
                let isMonthOnly = Self.monthOnlyText.matches(read)
                // A month with a year in front of it does not follow another item, and a list does not start with one month that nth weekdays follow.
                if !isFirst, isMonthOnly, Self.startsWithYear.matches(read) { return false }
                if isFirst, Self.oneMonthText.matches(read), Self.nthWeekdayNext.matches(p.rest) { return false }
                monthOnly = isMonthOnly
                sawMonthOnly = sawMonthOnly || isMonthOnly
                singleDay = Self.singleDayText.matches(read)
                isFirst = false
                return true
            }
        }
        let start = position
        guard item(&self) else { return false }
        while attempt({ p in
            guard !p.endsList, p.literal(",") else { return false }
            if p.dayListItem() {
                singleDay = true
                return true
            }
            return !(monthOnly && Self.easterNext.matches(p.rest)) && item(&p)
        }) {}
        // A single day after a month in a list is refused when a `:` and a time follow: `Dec,Feb 28: 10:00-12:00`.
        if sawMonthOnly, singleDay, Self.timeNext.matches(rest) {
            position = start
            dayListMonth = nil
            return false
        }
        return true
    }

    private mutating func weekNumber() -> Int? {
        var week: Int?
        _ = attempt { p in
            guard let w = p.number(2...2), (1...53).contains(w) else { return false }
            week = w
            return true
        }
        return week
    }

    private mutating func weekSelector() -> Bool {
        attempt { p in
            p.literal("week") && p.list { p in
                p.attempt { p in
                    guard let from = p.weekNumber() else { return false }
                    // A range of weeks does not run over the end of the year.
                    _ = p.attempt { p in
                        guard p.literal("-"), let to = p.weekNumber(), to >= from else { return false }
                        p.step()
                        return true
                    }
                    return true
                }
            }
        }
    }

    // MARK: Rules

    /// Selectors in the grammar's order, at least one of them. After a wide
    /// selector's `:`, a weekday or time selector or a rule modifier must follow.
    private mutating func selectorSequence() -> Bool {
        if literal("24/7") { return true }
        return attempt { p in
            var isWide = false
            var hasColon = false
            if p.attempt({ p in p.comment() && p.literal(":") }) {
                isWide = true
                hasColon = true
            } else {
                if p.list({ $0.yearRange() }) { isWide = true }
                if p.monthdaySelector() { isWide = true }
                if p.weekSelector() { isWide = true }
                if isWide, p.literal(":") { hasColon = true }
            }
            var isSmall = p.weekdaySelector()
            p.endsInTimes = p.list { $0.timespan() }
            if p.endsInTimes { isSmall = true }
            if hasColon, !isSmall {
                let at = p.position
                let isModifier = p.ruleModifier()
                p.position = at
                return isModifier
            }
            return isWide || isSmall
        }
    }

    private mutating func ruleModifier() -> Bool {
        let isState = attempt { p in
            guard p.index(["open", "closed", "off", "unknown"]) != nil else { return false }
            _ = p.comment()
            return true
        }
        return isState || comment()
    }

    private mutating func ruleSequence() -> Bool {
        attempt { p in
            p.endsInTimes = false
            if p.selectorSequence() {
                let times = p.endsInTimes
                p.commaMayFollow = p.ruleModifier() || times
                return true
            }
            p.commaMayFollow = true
            return p.ruleModifier()
        }
    }
}
