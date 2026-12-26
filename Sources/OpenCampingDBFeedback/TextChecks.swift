import Foundation

/// The contact details free text must not hold.
public enum ContactDetail: String, Hashable, Sendable, CaseIterable {
    case email, link, phone

    private static let emailText = Pattern("[a-z0-9._%+\\-]+@[a-z0-9\\-]+(?:\\.[a-z0-9\\-]+)*\\.[a-z]{2,}", ignoresCase: true)
    private static let address = Pattern("\\b(?:https?://|ftp://|www\\.)[^\\s<>\"]+", ignoresCase: true)
    // Limited to common top-level domains, so that ordinary text like "Mt.Buller" is left alone.
    private static let bareDomain = Pattern(
        "\\b[a-z0-9](?:[a-z0-9\\-]*[a-z0-9])?(?:\\.[a-z0-9](?:[a-z0-9\\-]*[a-z0-9])?)*\\.(?:com|net|org|info|biz|io|app|au|nz|uk|co|me|ly|site|online|xyz)\\b(?:/[^\\s<>\"]*)?",
        ignoresCase: true)
    // Dates are matched before phone numbers, so that a date, or two side by side, never reads as one.
    private static let dateOrPhone = Pattern(
        "(\\b(?:\\d{4}-(?:0[1-9]|1[0-2])(?:-(?:0[1-9]|[12]\\d|3[01]))?|\\d{1,2}[/.]\\d{1,2}[/.]\\d{2,4})\\b)|\\+?\\(?\\d[\\d\\s().\\-]{6,}\\d")
    // Times written HH:MM or HH.MM, and HHMM-HHMM ranges, as opening hours often are.
    private static let times = Pattern("\\b(?:[01]?\\d|2[0-4])[:.][0-5]\\d\\b|\\b(?:[01]\\d|2[0-4])[0-5]\\d\\s*-\\s*(?:[01]\\d|2[0-4])[0-5]\\d\\b")

    /// The contact details found in a text.
    public static func found(in text: String) -> Set<ContactDetail> {
        var found: Set<ContactDetail> = []
        if emailText.matches(text) { found.insert(.email) }
        let withoutEmails = emailText.replace(in: text, with: " ")
        if address.matches(withoutEmails) || bareDomain.matches(withoutEmails) { found.insert(.link) }
        let withoutLinks = bareDomain.replace(in: address.replace(in: withoutEmails, with: " "), with: " ")
        let hasPhone = dateOrPhone.all(in: withoutLinks).contains { match in
            match.groups[1] == nil && (8...15).contains(match.text.utf8.filter { (0x30...0x39).contains($0) }.count)
        }
        if hasPhone { found.insert(.phone) }
        return found
    }

    /// The contact details found in opening hours, where times such as `0800-1700` are not a phone number.
    public static func found(inHours text: String) -> Set<ContactDetail> {
        var found = found(in: text).subtracting([.phone])
        if Self.found(in: times.replace(in: text, with: " ")).contains(.phone) { found.insert(.phone) }
        return found
    }
}

/// What stops a text being sent.
public enum TextProblem: String, Hashable, Sendable {
    /// A rude word or slur.
    case rude
    /// An email address, link or phone number.
    case contact
    /// An ad's wording, a word said over and over, or letters that are not words.
    case spam
}

/// Tidies what a traveller types and checks it, as the intake does. Run these
/// before sending, so the traveller can put a problem right.
public enum FeedbackText {
    /// Words kept in capitals: states, rig and road terms, and names spelt that way.
    private static let capitals: Set<String> = [
        "NSW", "VIC", "QLD", "SA", "WA", "NT", "ACT", "TAS", "AU", "NZ",
        "RV", "RVS", "BBQ", "BBQS", "2WD", "4WD", "AWD", "4X4", "LPG", "UHF", "CB", "EV", "GPS", "USB", "TV", "WC", "ATM",
        "NP", "NPWS", "SF", "BIG4", "IGA", "RSL", "CWA", "NRMA", "RACV", "RACQ", "RAA", "RAC", "NBN", "CBD", "OK", "BYO", "ID",
    ]
    /// Words a place's name keeps lower case after its first word.
    private static let smallWords: Set<String> = ["a", "an", "and", "at", "by", "for", "in", "of", "on", "the", "to"]

    private static let letter = Pattern("\\p{L}")
    private static let upper = Pattern("\\p{Lu}")
    private static let digit = Pattern("\\d")
    private static let edges = Pattern("^[^\\p{L}\\p{N}]+|[^\\p{L}\\p{N}]+$")
    private static let allUpper = Pattern("^\\p{Lu}+$")
    private static let word = Pattern("\\S+")
    private static let anySpaces = Pattern("\\s+")

    private static func bare(_ word: String) -> String { edges.replace(in: word, with: "") }
    private static func isKept(_ word: String) -> Bool { capitals.contains(bare(word).uppercased()) }

    /// Whether most of the letters are capitals. A short text of initials is not shouting.
    private static func isShouting(_ text: String) -> Bool {
        let letters = letter.all(in: text).count
        return letters >= 6 && Double(upper.all(in: text).count) / Double(letters) >= 0.7
    }

    /// A shouted word in otherwise ordinary text: four or more capitals and nothing else.
    private static func isShouted(_ word: String) -> Bool {
        let bare = bare(word)
        return bare.length >= 4 && allUpper.matches(bare) && !isKept(word)
    }

    /// With the first letter in capitals.
    private static func capitalised(_ word: String) -> String {
        guard let first = letter.first(in: word) else { return word }
        // By UTF-16 units, as an accent of its own would otherwise go with the letter before it.
        let units = Array(word.utf16)
        return String(decoding: units[..<first.range.lowerBound] + Array(first.text.uppercased().utf16) + units[first.range.upperBound...], as: UTF16.self)
    }

    private static let returns = Pattern("\\r\\n?")
    private static let invisible = Pattern("[\\u0000-\\u0009\\u000B-\\u001F\\u007F\\u200B-\\u200D\\u2060\\uFEFF]")
    private static let blanks = Pattern("[ \\u00A0]+")
    private static let aroundBreaks = Pattern(" *\\n *")
    private static let manyBreaks = Pattern("\\n{3,}")
    private static let manyMarks = Pattern("[!?]{2,}")
    private static let manyDots = Pattern("\\.{4,}")
    private static let repeated = Pattern("([,;:*~_=#+\\-])\\1{2,}")
    private static let repeatedPicture = Pattern("(\\p{Extended_Pictographic})\\1{2,}")
    private static let spaceBeforeMark = Pattern(" +([,.!?;:])")
    private static let heldLetter = Pattern("(\\p{Ll})\\1{2,}")

    /// Spacing, invisible characters and repeated punctuation.
    private static func tidySpacing(_ text: String, oneLine: Bool) -> String {
        var out = returns.replace(in: text.precomposedStringWithCanonicalMapping, with: "\n")
        out = invisible.replace(in: String(String.UnicodeScalarView(out.unicodeScalars.map { $0 == "\t" ? " " : $0 })), with: "")
        if oneLine {
            out = anySpaces.replace(in: out, with: " ")
        } else {
            out = manyBreaks.replace(in: aroundBreaks.replace(in: blanks.replace(in: out, with: " "), with: "\n"), with: "\n\n")
        }
        out = manyMarks.replace(in: out) { String($0.text.prefix(1)) }
        out = manyDots.replace(in: out, with: "...")
        for pattern in [repeated, repeatedPicture, spaceBeforeMark] { out = pattern.replace(in: out) { $0.groups[1]! } }
        return out.trimmed
    }

    /// Letters held too long, as in "sooooo", come back to two. Capitals are left, for numerals like III.
    private static func shortened(_ text: String) -> String { heldLetter.replace(in: text) { $0.groups[1]! + $0.groups[1]! } }

    /// A place's name as it should read. A shouted or all lower case name
    /// becomes title case, so "lake eppalock rest area" reads "Lake Eppalock Rest Area". A name in mixed case keeps it, but for a single shouted word.
    public static func tidyName(_ name: String) -> String {
        let text = tidySpacing(name, oneLine: true)
        let words = text.parts(between: " ")
        guard isShouting(text) || !upper.matches(text) else {
            return shortened(words.map { isShouted($0) ? capitalised($0.inLowerCase) : $0 }.joined(separator: " "))
        }
        let titled = words.enumerated().map { i, word in
            if isKept(word) || digit.matches(word) { return word.uppercased() }
            let low = word.inLowerCase
            if i > 0, smallWords.contains(bare(low)) { return low }
            return low.parts(between: "-").map(capitalised).joined(separator: "-")
        }
        return shortened(titled.joined(separator: " "))
    }

    private static let sentenceStart = Pattern("(^|[.!?]\\s+|\\n)(\\P{L}*)(\\p{Ll})")
    private static let loneI = Pattern("\\bi\\b(?=$|[\\s'\\u2019.,!?;:])")

    /// A note, description or review as it should read. Shouted text becomes sentences, and a shouted word in ordinary text comes down to lower case.
    public static func tidyText(_ text: String) -> String {
        let tidy = tidySpacing(text, oneLine: false)
        guard isShouting(tidy) else { return shortened(word.replace(in: tidy) { isShouted($0.text) ? $0.text.inLowerCase : $0.text }) }
        let quiet = word.replace(in: tidy) { isKept($0.text) || digit.matches($0.text) ? $0.text.uppercased() : $0.text.inLowerCase }
        let sentences = sentenceStart.replace(in: quiet) { $0.groups[1]! + $0.groups[2]! + $0.groups[3]!.uppercased() }
        return shortened(loneI.replace(in: sentences, with: "I"))
    }

    /// A photo caption as it should read: `tidyText` on one line. Empty when nothing is left.
    public static func tidyCaption(_ caption: String) -> String { tidyText(anySpaces.replace(in: caption, with: " ")) }

    // MARK: Checks

    // Matched as whole words in folded text. Each letter may repeat, so "fuuuck" matches. An entry ending in * also matches longer words that start with it.
    private static let rudeWords: Pattern = {
        let entries = [
            "fuck*", "fuk*", "fck*", "fcuk*", "motherfuck*", "cunt", "cunts", "cunty",
            "shit", "shits", "shitty", "shitting", "shite", "shithead", "shitheads", "shithole", "shitholes", "shitbox",
            "bullshit", "horseshit", "dipshit", "bitch", "bitches", "bitchy", "bitching", "bastard", "bastards",
            "arsehole", "arseholes", "asshole", "assholes", "dickhead", "dickheads", "prick", "pricks", "cocksucker",
            "wank", "wanker", "wankers", "wanking", "twat", "twats", "tosser", "tossers", "bollocks",
            "piss", "pissing", "slut", "sluts", "whore", "whores", "dildo",
            "nigger*", "nigga*", "faggot*", "fag", "fags", "retard", "retards", "retarded", "spastic", "spaz",
            "tranny", "trannies", "chink", "chinks", "gook", "gooks", "abo", "abos", "boong*", "coon", "coons", "kike", "paki",
            "poofter", "poofters", "gyppo", "kys", "kill yourself",
        ]
        let words = entries.map { $0.map { $0 == "*" ? "[a-z]*" : $0 == " " ? " +" : "\($0)+" }.joined() }
        return Pattern("\\b(?:\(words.joined(separator: "|")))\\b")
    }()

    private static let lookalikes: [Character: Character] = ["0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "@": "a", "$": "s", "!": "i"]
    private static let mark = Pattern("\\p{M}")
    private static let foldedEdges = Pattern("^[^a-z0-9@$!]+|[^a-z0-9@$!]+$")
    private static let latin = Pattern("[a-z]")
    private static let spacedLetters = Pattern("\\b(?:[a-z][ .\\-_*]){2,}[a-z]\\b")
    private static let betweenLetters = Pattern("[ .\\-_*]")

    /// Folded for matching: lower case without accents, look-alike digits and symbols inside a word read as letters ("sh1t"), and spaced-out letters joined.
    private static func folded(_ text: String) -> String {
        let plain = mark.replace(in: text.decomposedStringWithCompatibilityMapping, with: "").inLowerCase
        let words = anySpaces.split(plain).map { token in
            let core = foldedEdges.replace(in: token, with: "")
            return latin.matches(core) ? String(core.map { lookalikes[$0] ?? $0 }) : token
        }
        return spacedLetters.replace(in: words.joined(separator: " ")) { betweenLetters.replace(in: $0.text, with: "") }
    }

    private static let spamPhrases = Pattern(
        "\\b(?:buy now|click here|order now|limited offer|free money|make money|earn \\$|work from home|crypto|bitcoin|forex|casino|viagra|cialis|payday loans?|promo code|discount code|coupon code|follow me|subscribe|dm me|whatsapp|telegram|onlyfans)\\b",
        ignoresCase: true)
    private static let repeatedWord = Pattern("\\b(\\p{L}{2,})\\b(?:\\P{L}+\\1\\b){3,}", unicodeCase: true)
    private static let noVowels = Pattern("[bcdfghjklmnpqrstvwxz]{7,}", ignoresCase: true)

    private static func isSpam(_ text: String) -> Bool {
        if spamPhrases.matches(text) || repeatedWord.matches(text) || noVowels.matches(text) { return true }
        let letters = letter.all(in: text.inLowerCase).map(\.text)
        if letters.count >= 20, Set(letters.map { Array($0.utf8) }).count <= 4 { return true }
        return !text.trimmed.isEmpty && letters.isEmpty
    }

    /// What stops a text being sent, or nil. Check it after tidying.
    public static func problem(_ text: String) -> TextProblem? {
        if text.trimmed.isEmpty { return nil }
        if rudeWords.matches(folded(text)) { return .rude }
        // Opening hours such as 0800-1700 are not phone numbers.
        if !ContactDetail.found(inHours: text).isEmpty { return .contact }
        return isSpam(text) ? .spam : nil
    }

    /// The first problem in any of these texts, or nil. A text that is nil is passed over.
    public static func firstProblem(_ texts: String?...) -> TextProblem? { texts.lazy.compactMap { $0 }.compactMap(problem).first }

    // MARK: Phone numbers

    private static let phoneCharacters = Pattern("^\\+?[\\d\\s\\-.()]+$")

    /// The nine digits after the trunk 0 or +61 of a landline or mobile, in groups.
    private static func national(_ digits: Substring) -> String? {
        guard digits.count == 9, let first = digits.first else { return nil }
        if "2378".contains(first) { return grouped(digits, [1, 4, 4]) }
        if "45".contains(first) { return grouped(digits, [3, 3, 3]) }
        return nil
    }

    private static func grouped(_ digits: Substring, _ sizes: [Int]) -> String {
        var rest = digits
        return sizes.map { size in
            defer { rest = rest.dropFirst(size) }
            return String(rest.prefix(size))
        }.joined(separator: " ")
    }

    /// A phone number written the standard Australian way: "02 6123 4567",
    /// "+61 412 345 678", "1300 123 456" or "13 12 34". Run it on a phone field when it loses focus and before sending.
    ///
    /// No country code is added or taken away. Anything else, such as an overseas number, comes back with its spacing tidied and nothing more.
    public static func formatPhone(_ text: String) -> String {
        let tidied = anySpaces.replace(in: text, with: " ").trimmed
        guard phoneCharacters.matches(tidied) else { return tidied }
        let digits = tidied.filter { $0.isASCII && $0.isNumber }[...]
        if tidied.hasPrefix("+") {
            guard digits.hasPrefix("61") else { return tidied }
            let rest = digits.dropFirst(2)
            return national(rest.hasPrefix("0") ? rest.dropFirst() : rest).map { "+61 \($0)" } ?? tidied
        }
        if digits.count == 10, digits.hasPrefix("0") { return national(digits.dropFirst()).map { "0\($0)" } ?? tidied }
        if digits.count == 10, digits.hasPrefix("1300") || digits.hasPrefix("1800") { return grouped(digits, [4, 3, 3]) }
        if digits.count == 6, digits.hasPrefix("13") { return grouped(digits, [2, 2, 2]) }
        return tidied
    }
}
