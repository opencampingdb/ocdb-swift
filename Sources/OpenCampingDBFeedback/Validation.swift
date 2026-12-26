import Foundation

/// The checks on what is sent, the same as the intake's own (`validate.ts` of
/// `@opencampingdb/ocdb-js/feedback`), so a refusal is known before anything is
/// queued. A change to one goes in the other.
enum Validation {
    static let placeID = Pattern("^ocdb_[0-9A-HJKMNP-TV-Z]{26}$")
    static let reviewID = Pattern("^rev_[0-9A-HJKMNP-TV-Z]{26}$")
    static let photoID = Pattern("^pho_[0-9A-HJKMNP-TV-Z]{26}$")
    static let feedbackID = Pattern("^fb_[0-9A-HJKMNP-TV-Z]{26}$")
    static let uuid = Pattern("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", ignoresCase: true)
    static let idempotencyKey = Pattern("^[A-Za-z0-9_\\-]{16,128}$")
    private static let sha256 = Pattern("^[0-9a-f]{64}$")
    private static let token = Pattern("^[A-Za-z0-9_\\-]{43}$")
    private static let proof = Pattern("^[A-Za-z0-9_\\-]+\\.[A-Za-z0-9_\\-]+$")
    private static let yearMonth = Pattern("^(\\d{4})-(0[1-9]|1[0-2])$")
    private static let date = Pattern("^(\\d{4})-(0[1-9]|1[0-2])-(0[1-9]|[12]\\d|3[01])$")
    private static let kindCode = Pattern("^[a-z][a-z_]{1,39}$")
    private static let maxProofLength = 2048

    static let feedbackTypes = ["report", "review", "check", "review_report", "photo", "photo_report", "photo_erasure", "photo_removal", "photo_vote", "photo_hero", "review_erasure", "withdraw"]
    static let ownerTypes = ["owner_claim", "owner_listing", "owner_update"]
    static let reportKinds = ["closed", "reopened", "fact", "wrong_location", "new_place", "other", "name", "description", "kind", "remove", "contact", "doubt", "clear", "commons_mismatch"]
    private static let firstHandKinds = ["fact", "doubt", "name", "closed", "reopened", "kind", "wrong_location", "remove"]

    /// Problems found so far.
    private struct Problems {
        var list: [String] = []
        mutating func add(_ problem: String) { list.append(problem) }
        mutating func need(_ condition: Bool, _ problem: String) { if !condition { list.append(problem) } }
    }

    enum Result {
        /// The submission with only the fields the intake knows, as it is sent.
        case valid(JSONObject)
        case refused([String])
    }

    // MARK: Submissions

    static func submission(_ input: JSON, now: Date) -> Result {
        guard let input = input.object else { return .refused(["body must be a JSON object"]) }
        var problems = Problems()
        let known: Set<String> = [
            "type", "place", "location", "device", "contributor", "app_version", "consent", "report", "review", "check", "review_report", "photo", "photo_report", "photo_removal",
            "photo_vote", "photo_hero", "contributor_proof", "terms_accepted", "token", "owner", "claim", "listing", "update",
        ]
        for key in input.keys where !known.contains(key) { problems.add("unknown field \(key)") }
        let type = input["type"]?.string
        if type == "fee" { return .refused(["fee reports are no longer collected: send the price the place publishes as a charge fact report"]) }
        guard let type, (feedbackTypes + ownerTypes).contains(type) else {
            problems.add("type must be one of \((feedbackTypes + ownerTypes).joined(separator: ", "))")
            return .refused(problems.list)
        }
        if ownerTypes.contains(type) { return owner(input, type) }
        for other in ["report", "review", "check", "review_report", "photo", "photo_report", "photo_removal", "photo_vote", "photo_hero", "terms_accepted", "token", "owner", "claim", "listing", "update"] {
            if other != type, !(other == "token" && type == "photo_hero"), input[other] != nil { problems.add("\(other) is not allowed when type is \(type)") }
        }
        problems.need(input["consent"] == .bool(true), "consent must be true")
        checkSender(input, &problems)
        let contributor = input["contributor"]
        if let contributor { problems.need(contributor.string.map(isContributor) ?? false, "contributor must be 16 to 128 characters of letters, digits, _ and -") }
        let place = input["place"]
        problems.need(place == .null || isPlaceID(place), "place must be an Open Camping DB id (ocdb_<ulid>) or null")
        let location = input["location"].flatMap { checkLocation($0, &problems) }

        var value = JSONObject()
        value["place"] = place
        value["device"] = input["device"]
        value["contributor"] = contributor
        value["app_version"] = input["app_version"]
        value["consent"] = .bool(true)
        value["location"] = location
        value["type"] = .string(type)

        if ["photo", "photo_erasure", "photo_removal", "photo_vote", "review_erasure"].contains(type) { problems.need(contributor != nil, "contributor is required for a \(type)") }
        var contributorProof: JSON?
        if let given = input["contributor_proof"] {
            if !["photo_erasure", "photo_removal", "review_erasure", "review"].contains(type) {
                problems.add("contributor_proof is not allowed when type is \(type)")
            } else if let text = given.string, text.length <= maxProofLength, proof.matches(text) {
                contributorProof = given
            } else {
                problems.add("contributor_proof must be a proof token from the app's server (<payload>.<signature>, base64url)")
            }
        }

        var body: JSON?
        switch type {
        case "photo_erasure", "review_erasure":
            problems.need(place == .null, "place must be null for a \(type)")
            problems.need(input["location"] == nil, "location is not allowed on a \(type)")
        case "report":
            let report = checkReport(input["report"], &problems)
            body = report.map(JSON.object)
            if let kind = report?["kind"]?.string {
                let isNew = kind == "new_place"
                problems.need(!isNew || place == .null, "place must be null for a new_place report")
                problems.need(!isNew || input["location"] != nil, "location is required for a new_place report")
                problems.need(isNew || place != .null, "place is required unless report.kind is new_place")
                problems.need(input["location"] == nil || isNew || kind == "wrong_location", "location is only allowed on new_place and wrong_location reports")
            }
        default:
            problems.need(place != .null, "place is required for a \(type)")
            problems.need(input["location"] == nil, "location is not allowed on a \(type)")
            switch type {
            case "review": body = checkReview(input["review"], &problems, now)
            case "review_report": body = checkContentReport(input["review_report"], "review_report", item: "review", id: "rev", isID: { reviewID.matches($0) }, reasons: ReviewReportReason.allCases.map(\.rawValue), &problems)
            case "photo": body = checkPhoto(input["photo"], &problems, now)
            case "photo_report": body = checkContentReport(input["photo_report"], "photo_report", item: "photo", id: "pho", isID: { photoID.matches($0) }, reasons: PhotoReportReason.allCases.map(\.rawValue), &problems)
            case "photo_removal": body = checkRemoval(input["photo_removal"], &problems)
            case "photo_vote": body = checkVote(input["photo_vote"], &problems)
            case "photo_hero":
                problems.need(input["token"]?.string.map(token.matches) ?? false, "token must be the 43 character token from the claim")
                value["token"] = input["token"]
                body = checkHero(input["photo_hero"], &problems)
            case "check": body = checkCheck(input["check"], &problems, now)
            default: break
            }
        }
        value[type] = body
        value["contributor_proof"] = contributorProof
        return finished(value, problems)
    }

    private static func finished(_ value: JSONObject, _ problems: Problems) -> Result {
        var problems = problems
        lineProblems(.object(value), "", &problems)
        return problems.list.isEmpty ? .valid(value) : .refused(problems.list)
    }

    private static func checkSender(_ input: JSONObject, _ problems: inout Problems) {
        problems.need(input["device"]?.string.map(uuid.matches) ?? false, "device must be a UUID")
        problems.need(input["app_version"]?.string.map { !$0.isEmpty && $0.length <= 32 } ?? false, "app_version must be a string of 1 to 32 characters")
    }

    private static let lineBreaks = Pattern("[\\u0085\\u2028\\u2029]")

    /// Everything but notes, review text and descriptions must be on one line.
    private static func lineProblems(_ value: JSON, _ path: String, isLong: Bool = false, _ problems: inout Problems) {
        switch value {
        case .string(let text): problems.need(isLong || !lineBreaks.matches(text), "\(path) must be on one line")
        case .array(let values): for (i, value) in values.enumerated() { lineProblems(value, "\(path)[\(i)]", &problems) }
        case .object(let object):
            let isDescription = path == "report" && object["kind"]?.string == "description"
            for key in object.keys {
                let isLong = ["note", "text", "description"].contains(key) || (isDescription && key == "value")
                if let value = object[key] { lineProblems(value, path.isEmpty ? key : "\(path).\(key)", isLong: isLong, &problems) }
            }
        default: break
        }
    }

    // MARK: Ids, dates and places

    static func isPlaceID(_ value: JSON?) -> Bool { value?.string.map(placeID.matches) ?? false }
    static func isContributor(_ text: String) -> Bool { idempotencyKey.matches(text) }

    static func isDate(_ text: String) -> Bool {
        guard let match = date.first(in: text), let year = Int(match.groups[1]!), let month = Int(match.groups[2]!), let day = Int(match.groups[3]!) else { return false }
        let isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        return day <= (month == 2 && !isLeap ? 28 : OpeningHoursParser.monthDays[month - 1])
    }

    static func isYearMonth(_ text: String) -> Bool { yearMonth.matches(text) }

    /// The latest day a traveller can have reached, `YYYY-MM-DD`: the day
    /// already started somewhere (UTC+14), as a visit is the traveller's own date.
    static func latestDate(_ now: Date) -> String { String(Timestamp.text(now.addingTimeInterval(14 * 3600)).prefix(10)) }

    /// A latitude or longitude as it is sent: rounded to 6 decimal places, about 11 cm.
    static func coordinate(_ value: Double) -> Double { (value * 1e6 + 0.5).rounded(.down) / 1e6 }

    private static func checkLocation(_ value: JSON, _ problems: inout Problems) -> JSON? {
        guard case .object(let object) = value else {
            problems.add("location must be an object with lat and lon")
            return nil
        }
        let (lat, lon) = (object["lat"]?.number, object["lon"]?.number)
        problems.need(lat.map { (-90...90).contains($0) } ?? false, "location.lat must be a number from -90 to 90")
        problems.need(lon.map { (-180...180).contains($0) } ?? false, "location.lon must be a number from -180 to 180")
        guard let lat, let lon else { return nil }
        return .object(["lat": .number(coordinate(lat)), "lon": .number(coordinate(lon))])
    }

    // MARK: Reports

    private static func checkText(_ value: JSON?, _ field: String, _ problems: inout Problems) -> JSON? {
        guard let value else { return nil }
        guard let text = value.string else {
            problems.add("\(field) must be a string")
            return nil
        }
        problems.need(text.length <= 2000, "\(field) must be at most 2000 characters")
        return value
    }

    private static func checkReport(_ value: JSON?, _ problems: inout Problems) -> JSONObject? {
        guard let value = value?.object else {
            problems.add("report must be an object")
            return nil
        }
        guard let kind = value["kind"]?.string, reportKinds.contains(kind) else {
            problems.add("report.kind must be one of \(reportKinds.joined(separator: ", "))")
            return nil
        }
        var out: JSONObject = ["kind": .string(kind)]
        checkFact(value, kind, &out, &problems)
        if kind == "commons_mismatch" {
            let file = value["file"]?.string
            if let file, !file.trimmed.isEmpty, file.unicodeScalars.count <= 255, !file.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) {
                if isCommonsFileName(file.trimmed) {
                    out["file"] = .string(file.trimmed)
                } else {
                    problems.add("report.file must be a Commons file name with its extension, without a File: prefix, markup, a link or an email address")
                }
            } else {
                problems.add("report.file must be the Commons file name, 1 to 255 characters on one line")
            }
        } else {
            problems.need(value["file"] == nil, "report.file is only allowed when report.kind is commons_mismatch")
        }
        if let firstHand = value["first_hand"] {
            if !firstHandKinds.contains(kind) {
                problems.add("report.first_hand is only allowed when report.kind is \(firstHandKinds.dropLast().joined(separator: ", ")) or \(firstHandKinds.last!)")
            } else if firstHand.string.flatMap(FirstHand.init(rawValue:)) == nil {
                problems.add("report.first_hand must be seen_nearby or says_so, or left out")
            } else {
                out["first_hand"] = firstHand
            }
        }
        if let source = value["source"] {
            if !["fact", "closed", "remove"].contains(kind) {
                problems.add("report.source is only allowed when report.kind is fact, closed or remove")
            } else if !(source.string.map(isPublicAddress) ?? false) {
                problems.add("report.source must be an https address on a public website, up to 500 characters")
            } else {
                out["source"] = source
            }
        }
        if let note = checkText(value["note"], "report.note", &problems) { out["note"] = note }
        checkNewPlace(value, kind, &out, &problems)
        return out
    }

    /// The part of a report that names a fact and its value, or a name or description.
    private static func checkFact(_ value: JSONObject, _ kind: String, _ out: inout JSONObject, _ problems: inout Problems) {
        let name = value["fact"]?.string
        let isKnown = name.map { FactRules.reportable[$0] != nil } ?? false
        let names = FactRules.names.joined(separator: ", ")
        switch kind {
        case "fact":
            guard let name, let isValid = FactRules.reportable[name] else { return problems.add("report.fact must be one of \(names)") }
            if let retired = FactRules.retired[name] { return problems.add("report.fact \(retired)") }
            if name == "address" {
                let found = addressProblems(value["value"], "report.value")
                problems.list += found
                if found.isEmpty, let address = value["value"]?.object {
                    out["fact"] = .string(name)
                    out["value"] = trimmedAddress(address)
                }
            } else if let given = value["value"], isValid(given) {
                out["fact"] = .string(name)
                out["value"] = FactRules.stored(name, given)
            } else {
                problems.add("report.value \(FactRules.hoursProblem(name, value["value"]) ?? "is not a valid value for \(name)")")
            }
        case "contact":
            if let name, FactRules.contacts.contains(name) { out["fact"] = .string(name) } else { problems.add("report.fact must be one of \(FactRules.contacts.joined(separator: ", "))") }
            problems.need(value["value"] == nil, "report.value is not allowed when report.kind is contact")
        case "doubt", "clear":
            if kind == "doubt" ? !isKnown || FactRules.contacts.contains(name!) : !isKnown {
                problems.add(kind == "doubt" ? "report.fact must be a fact other than a contact or the address (use the contact kind for those)" : "report.fact must be one of \(names)")
            } else if let retired = name.flatMap({ FactRules.retired[$0] }) {
                problems.add("report.fact \(retired)")
            } else {
                out["fact"] = value["fact"]
            }
            problems.need(value["value"] == nil, "report.value is not allowed when report.kind is \(kind)")
        case "name", "description":
            let most = kind == "name" ? 300 : 500
            problems.need(value["fact"] == nil, "report.fact is only allowed when report.kind is fact, contact, doubt or clear")
            guard let text = value["value"]?.string, !text.trimmed.isEmpty, text.length <= most else { return problems.add("report.value must be the \(kind), 1 to \(most) characters") }
            guard ContactDetail.found(in: text).isEmpty else { return problems.add("report.value must not hold an email address, phone number or link") }
            out["value"] = .string(text.trimmed)
        default:
            problems.need(
                value["fact"] == nil && value["value"] == nil,
                "report.fact and report.value are only allowed when report.kind is fact, name or description, and report.fact on contact, doubt or clear")
        }
    }

    /// The parts of a report that say why, and those that only a new place has.
    private static func checkNewPlace(_ value: JSONObject, _ kind: String, _ out: inout JSONObject, _ problems: inout Problems) {
        let isNew = kind == "new_place"
        if let name = value["name"] {
            if isNew {
                if let name = checkNewPlaceName(name, &problems) { out["name"] = .string(name) }
            } else {
                problems.add("report.name is only allowed when report.kind is new_place")
            }
        }
        problems.need(kind != "kind" || value["place_kind"] != nil, "report.place_kind is required when report.kind is kind")
        if let placeKind = value["place_kind"] {
            if !isNew, kind != "kind" {
                problems.add("report.place_kind is only allowed when report.kind is new_place or kind")
            } else if !(placeKind.string.map(kindCode.matches) ?? false) {
                problems.add("report.place_kind must be a kind code from data/schema/kinds.json")
            } else {
                out["place_kind"] = placeKind
            }
        }
        if kind == "remove" || kind == "contact" {
            let reasons = kind == "remove" ? RemovalReason.allCases.map(\.rawValue) : ContactReportReason.allCases.map(\.rawValue)
            if let reason = value["reason"], reason.string.map(reasons.contains) ?? false { out["reason"] = reason } else { problems.add("report.reason must be one of \(reasons.joined(separator: ", "))") }
        } else {
            problems.need(value["reason"] == nil, "report.reason is only allowed when report.kind is remove or contact")
        }
        for field in ["contacts", "address", "description", "fee"] {
            guard let given = value[field] else { continue }
            guard isNew else {
                problems.add("report.\(field) is only allowed when report.kind is new_place")
                continue
            }
            switch field {
            case "contacts": if let contacts = checkContacts(given, &problems) { out["contacts"] = contacts }
            case "address":
                let found = addressProblems(given, "report.address")
                problems.list += found
                if found.isEmpty, let address = given.object { out["address"] = trimmedAddress(address) }
            case "description":
                if let text = given.string, !text.trimmed.isEmpty, text.length <= 500 {
                    if ContactDetail.found(in: text).isEmpty { out["description"] = .string(text.trimmed) } else { problems.add("report.description must not hold an email address, phone number or link") }
                } else {
                    problems.add("report.description must be the description, 1 to 500 characters")
                }
            default: if FactRules.reportable["fee"]!(given) { out["fee"] = given } else { problems.add("report.fee is not a valid value for fee") }
            }
        }
    }

    private static func checkNewPlaceName(_ value: JSON, _ problems: inout Problems) -> String? {
        guard let name = value.string, !name.trimmed.isEmpty, name.length <= 300 else {
            problems.add("report.name must be the name, 1 to 300 characters")
            return nil
        }
        guard ContactDetail.found(in: name).isEmpty else {
            problems.add("report.name must not hold an email address, phone number or link")
            return nil
        }
        if let problem = FeedbackText.problem(FeedbackText.tidyName(name)) {
            problems.add("report.name must pass the text checks (\(problem.rawValue))")
            return nil
        }
        return name.trimmed
    }

    private static func checkContacts(_ value: JSON, _ problems: inout Problems) -> JSON? {
        let names = ["phone", "website", "email"]
        guard let value = value.object, value.keys.allSatisfy(names.contains) else {
            problems.add("report.contacts may hold only phone, website and email")
            return nil
        }
        guard !value.isEmpty else {
            problems.add("report.contacts must hold at least one of phone, website and email")
            return nil
        }
        var out = JSONObject()
        for name in names {
            guard let given = value[name] else { continue }
            if FactRules.reportable[name]!(given) { out[name] = given } else { problems.add("report.contacts.\(name) is not a valid value for \(name)") }
        }
        return .object(out)
    }

    // MARK: Addresses, links and files

    private static let addressTexts = ["unit", "housenumber", "street", "place", "suburb"]
    static let states = ["NSW", "VIC", "QLD", "SA", "WA", "TAS", "NT", "ACT"]
    private static let anyLetter = Pattern("\\p{L}")
    private static let fourDigits = Pattern("^\\d{4}$")

    static func addressProblems(_ value: JSON?, _ field: String) -> [String] {
        guard let value = value?.object else { return ["\(field) must be an object"] }
        var problems = Problems()
        for key in value.keys where !(addressTexts + ["state", "postcode"]).contains(key) { problems.add("unknown field \(field).\(key)") }
        problems.need(value["street"] != nil || value["place"] != nil, "\(field) must have a street or a place")
        for name in addressTexts {
            guard let given = value[name] else { continue }
            guard let text = given.string, !text.trimmed.isEmpty, text.length <= 100 else {
                problems.add("\(field).\(name) must be 1 to 100 characters")
                continue
            }
            if !ContactDetail.found(in: text).isEmpty {
                problems.add("\(field).\(name) must not hold an email address, phone number or link")
            } else if anyLetter.matches(text), let problem = FeedbackText.problem(FeedbackText.tidyName(text)) {
                // A house number of digits alone is not text to check: it would read as keyboard mashing.
                problems.add("\(field).\(name) must pass the text checks (\(problem.rawValue))")
            }
        }
        if let state = value["state"] { problems.need(state.string.map(states.contains) ?? false, "\(field).state must be one of \(states.joined(separator: ", "))") }
        if let postcode = value["postcode"] { problems.need(postcode.string.map(fourDigits.matches) ?? false, "\(field).postcode must be four digits") }
        return problems.list
    }

    private static func trimmedAddress(_ value: JSONObject) -> JSON {
        var out = JSONObject()
        for name in addressTexts { out[name] = (value[name]?.string?.trimmed).map(JSON.string) }
        out["state"] = value["state"]
        out["postcode"] = value["postcode"]
        return .object(out)
    }

    private static let localName = Pattern("\\.(local|localhost|internal|home|lan)$")
    private static let numbers = Pattern("^[\\d.]+$")

    /// The address when it is https on a public host name. IP addresses and local names are refused.
    static func publicAddress(_ text: String) -> WebAddress? {
        guard text.length <= 500, let address = WebAddress(text), address.scheme == "https", !address.hasUser, address.port == nil else { return nil }
        // A name may end in one dot, which means the same name.
        let host = address.host.hasSuffix(".") ? String(address.host.dropLast()) : address.host
        guard host.contains("."), !localName.matches(host), !numbers.matches(host), !host.hasPrefix("[") else { return nil }
        return address
    }

    static func isPublicAddress(_ text: String) -> Bool { publicAddress(text) != nil }

    /// A host as Open Camping DB compares hosts: without final dots or a leading `www.`.
    static func comparable(_ host: String) -> String {
        var host = host[...]
        while host.hasSuffix(".") { host = host.dropLast() }
        return String(host.hasPrefix("www.") ? host.dropFirst(4) : host)
    }

    private static let filePrefix = Pattern("^(?:file|image)\\s*:", ignoresCase: true)
    private static let fileMarkup = Pattern("[\\u0000-\\u001f\\u007f-\\u009f\\u2028\\u2029#<>\\[\\]{}|`]")
    private static let fileExtension = Pattern("\\.[A-Za-z0-9]{2,5}$")

    static func isCommonsFileName(_ file: String) -> Bool {
        !file.isEmpty && file.unicodeScalars.count <= 255 && file.isExactly(file.trimmed) && !filePrefix.matches(file) && !fileMarkup.matches(file)
            && fileExtension.matches(file) && ContactDetail.found(in: file).isDisjoint(with: [.link, .email])
    }

    // MARK: Reviews, checks and photos

    private static func checkReview(_ value: JSON?, _ problems: inout Problems, _ now: Date) -> JSON? {
        guard let value = value?.object else {
            problems.add("review must be an object")
            return nil
        }
        problems.need(value["stars"]?.number.map { [1, 2, 3, 4, 5].contains($0) } ?? false, "review.stars must be a whole number from 1 to 5")
        let given = value["text"] == .null ? nil : value["text"]
        let text = checkText(given ?? .string(""), "review.text", &problems)
        if let visited = value["visited"]?.string, isYearMonth(visited) {
            problems.need(visited <= latestDate(now).prefix(7), "review.visited must not be in the future")
        } else {
            problems.add("review.visited must be YYYY-MM")
        }
        let nearby = value["visited_nearby"]
        problems.need(nearby == nil || nearby == .bool(true), "review.visited_nearby must be true, or left out")
        return .object(JSONObject([("stars", value["stars"]), ("text", text ?? .string("")), ("visited", value["visited"]), ("visited_nearby", nearby)]))
    }

    private static func checkCheck(_ value: JSON?, _ problems: inout Problems, _ now: Date) -> JSON? {
        guard let value = value?.object else {
            problems.add("check must be an object")
            return nil
        }
        if let visited = value["visited"]?.string, isDate(visited) {
            problems.need(visited <= latestDate(now), "check.visited must not be in the future")
        } else {
            problems.add("check.visited must be YYYY-MM-DD")
        }
        problems.need(value["still_there"]?.bool != nil, "check.still_there must be true or false")
        let nearby = value["nearby"]
        problems.need(nearby == nil || nearby == .bool(true), "check.nearby must be true, or left out")
        var out = JSONObject()
        for key in ["visited", "still_there", "nearby"] { out[key] = value[key] }
        return .object(out)
    }

    /// A report of a published review or photo.
    private static func checkContentReport(_ value: JSON?, _ field: String, item: String, id: String, isID: (String) -> Bool, reasons: [String], _ problems: inout Problems) -> JSON? {
        guard let value = value?.object else {
            problems.add("\(field) must be an object")
            return nil
        }
        problems.need(value[item]?.string.map(isID) ?? false, "\(field).\(item) must be a \(item) id (\(id)_<ulid>)")
        problems.need(value["reason"]?.string.map(reasons.contains) ?? false, "\(field).reason must be one of \(reasons.joined(separator: ", "))")
        var out = JSONObject()
        for key in [item, "reason"] { out[key] = value[key] }
        return .object(out)
    }

    private static func checkRemoval(_ value: JSON?, _ problems: inout Problems) -> JSON? {
        guard let value = value?.object else {
            problems.add("photo_removal must be an object")
            return nil
        }
        for key in value.keys where key != "photo" { problems.add("unknown field photo_removal.\(key)") }
        problems.need(value["photo"]?.string.map(photoID.matches) ?? false, "photo_removal.photo must be a photo id (pho_<ulid>)")
        var out = JSONObject()
        out["photo"] = value["photo"]
        return .object(out)
    }

    /// The photo or Commons file a vote or a hero choice names.
    private static func checkPhotoTarget(_ value: JSONObject, _ field: String, _ problems: inout Problems) {
        if let photo = value["photo"] {
            problems.need(photo.string.map(photoID.matches) ?? false, "\(field).photo must be a photo id (pho_<ulid>)")
        } else if let commons = value["commons"] {
            problems.need(commons.string.map(isCommonsFileName) ?? false, "\(field).commons must be a Commons file name, without File:")
        }
    }

    private static func checkVote(_ value: JSON?, _ problems: inout Problems) -> JSON? {
        guard let value = value?.object else {
            problems.add("photo_vote must be an object")
            return nil
        }
        for key in value.keys where !["photo", "commons", "vote", "helpful"].contains(key) { problems.add("unknown field photo_vote.\(key)") }
        switch (value["photo"], value["commons"]) {
        case (.some, .some): problems.add("photo_vote takes photo or commons, not both")
        case (nil, nil): problems.add("photo_vote needs photo or commons")
        default: checkPhotoTarget(value, "photo_vote", &problems)
        }
        var vote = value["vote"]
        // An older SDK sends helpful: true or false, read as helpful or none.
        if let helpful = value["helpful"] {
            if vote != nil {
                problems.add("photo_vote takes vote or helpful, not both")
            } else if let isHelpful = helpful.bool {
                vote = .string(isHelpful ? "helpful" : "none")
            } else {
                problems.add("photo_vote.helpful must be true or false")
            }
        } else {
            problems.need(vote?.string.flatMap(PhotoVote.init(rawValue:)) != nil, "photo_vote.vote must be helpful, not_helpful or none")
        }
        var out = JSONObject()
        for key in ["photo", "commons"] { out[key] = value[key] }
        out["vote"] = vote
        return .object(out)
    }

    private static func checkHero(_ value: JSON?, _ problems: inout Problems) -> JSON? {
        guard let value = value?.object else {
            problems.add("photo_hero must be an object")
            return nil
        }
        let choices = ["photo", "commons", "none"]
        for key in value.keys where !choices.contains(key) { problems.add("unknown field photo_hero.\(key)") }
        let given = choices.filter { value[$0] != nil }
        if given.isEmpty {
            problems.add("photo_hero needs one of photo, commons or none")
        } else if given.count > 1 {
            problems.add("photo_hero takes one of photo, commons or none")
        } else if given == ["none"] {
            problems.need(value["none"] == .bool(true), "photo_hero.none must be true")
        } else {
            checkPhotoTarget(value, "photo_hero", &problems)
        }
        var out = JSONObject()
        for key in given { out[key] = value[key] }
        return .object(out)
    }

    static func captionProblem(_ caption: String) -> String? {
        if caption.trimmed.isEmpty { return "must not be empty" }
        if caption.length > 200 { return "must be at most 200 characters" }
        if caption.unicodeScalars.contains(where: { ["\r", "\n", "\u{2028}", "\u{2029}"].contains($0) }) { return "must be one line" }
        return nil
    }

    static func takenProblem(_ taken: String, _ now: Date) -> String? {
        if !isYearMonth(taken) { return "must be YYYY-MM" }
        if taken > latestDate(now).prefix(7) { return "must not be in the future" }
        if taken < "1990-01" { return "must not be before 1990-01" }
        return nil
    }

    static let maxPhotoBytes = 1_500_000
    static let maxThumbnailBytes = 200_000

    private static func isFocus(_ value: JSON) -> Bool {
        guard let value = value.object, value.keys.count == 2 else { return false }
        return ["x", "y"].allSatisfy { key in
            guard let n = value[key]?.number, (0...1).contains(n) else { return false }
            return thousandths(n) == n
        }
    }

    static func thousandths(_ value: Double) -> Double { (value * 1000 + 0.5).rounded(.down) / 1000 }

    private static func checkPhoto(_ value: JSON?, _ problems: inout Problems, _ now: Date) -> JSON? {
        guard let value = value?.object else {
            problems.add("photo must be an object")
            return nil
        }
        let fields = ["full_sha256", "full_bytes", "thumb_sha256", "thumb_bytes", "focus", "caption", "taken"]
        for key in value.keys where !fields.contains(key) { problems.add("unknown field photo.\(key)") }
        if let focus = value["focus"] { problems.need(isFocus(focus), "photo.focus must be an object with only x and y, each a number from 0 to 1 with at most 3 decimal places") }
        if let caption = value["caption"], let problem = caption.string.map(captionProblem) ?? "must be a string" { problems.add("photo.caption \(problem)") }
        if let taken = value["taken"], let problem = taken.string.map({ takenProblem($0, now) }) ?? "must be YYYY-MM" { problems.add("photo.taken \(problem)") }
        for name in ["full", "thumb"] { problems.need(value["\(name)_sha256"]?.string.map(sha256.matches) ?? false, "photo.\(name)_sha256 must be a lower case hex SHA-256") }
        for (name, most) in [("full", maxPhotoBytes), ("thumb", maxThumbnailBytes)] {
            let isCount = value["\(name)_bytes"]?.number.map { $0 == $0.rounded() && $0 >= 1 && $0 <= Double(most) } ?? false
            problems.need(isCount, "photo.\(name)_bytes must be a whole number from 1 to \(most)")
        }
        var out = JSONObject()
        for key in fields { out[key] = value[key] }
        return .object(out)
    }

    // MARK: Owners

    private static func owner(_ input: JSONObject, _ type: String) -> Result {
        var problems = Problems()
        let allowed = type == "owner_claim" ? ["owner", "claim"] : type == "owner_listing" ? ["owner", "claim", "listing", "location"] : ["token", "update"]
        for key in ["report", "review", "check", "review_report", "photo", "photo_report", "photo_removal", "photo_vote", "photo_hero", "contributor", "contributor_proof", "token", "owner", "claim", "listing", "update", "location"] {
            if input[key] != nil, !allowed.contains(key) { problems.add("\(key) is not allowed when type is \(type)") }
        }
        problems.need(input["terms_accepted"] == .bool(true), "terms_accepted must be true")
        checkSender(input, &problems)
        var value = JSONObject()
        for key in ["device", "app_version", "terms_accepted", "type", "place"] { value[key] = input[key] }
        let needsPlace = "place is required: an Open Camping DB id (ocdb_<ulid>)"
        if type == "owner_update" {
            problems.need(isPlaceID(input["place"]), needsPlace)
            problems.need(input["token"]?.string.map(token.matches) ?? false, "token must be the 43 character token from the claim")
            value["token"] = input["token"]
            value["update"] = checkUpdate(input["update"], &problems)
            return finished(value, problems)
        }
        let owner = checkOwner(input["owner"], &problems)
        value["owner"] = owner
        let proofURL = input["claim"]?["proof_url"]
        problems.need(proofURL?.string.map(isPublicAddress) ?? false, "claim.proof_url must be an https address on a public website, up to 500 characters")
        value["claim"] = proofURL.map { .object(["proof_url": $0]) }
        if type == "owner_listing" {
            problems.need(input["place"] == .null, "place must be null for an owner_listing")
            problems.need(input["location"] != nil, "location is required for an owner_listing")
            value["location"] = input["location"].flatMap { checkLocation($0, &problems) }
            let listing = input["listing"]?.object
            problems.need(listing != nil, "listing must be an object")
            var out = JSONObject()
            out["name"] = checkName(listing?["name"], "listing.name", &problems)
            out["description"] = checkDescription(listing?["description"], "listing.description", &problems)
            let facts = checkOwnerFacts(listing?["facts"] ?? .object([:]), "listing.facts", &problems)
            problems.need(facts["booking_url"] != nil || facts["phone"] != nil, "listing.facts needs a booking_url or phone so guests can book with the owner")
            out["facts"] = .object(facts)
            value["listing"] = .object(out)
            if value["location"] == nil || out["name"] == nil { return .refused(problems.list) }
        } else {
            problems.need(isPlaceID(input["place"]), needsPlace)
        }
        return owner == nil ? .refused(problems.list) : finished(value, problems)
    }

    private static func checkOwner(_ value: JSON?, _ problems: inout Problems) -> JSON? {
        guard let value = value?.object else {
            problems.add("owner must be an object with name and email")
            return nil
        }
        let (name, email) = (value["name"]?.string, value["email"]?.string)
        problems.need(name.map { !$0.trimmed.isEmpty && $0.length <= 100 } ?? false, "owner.name must be 1 to 100 characters")
        problems.need(email.map(FactRules.isEmail) ?? false, "owner.email must be an email address")
        return .object(JSONObject([("name", name.map { .string($0.trimmed) }), ("email", email.map { .string($0.trimmed) })]))
    }

    private static func checkOwnerFacts(_ value: JSON, _ field: String, _ problems: inout Problems) -> JSONObject {
        var out = JSONObject()
        guard let value = value.object else {
            problems.add("\(field) must be an object")
            return out
        }
        for name in value.keys {
            guard let given = value[name] else { continue }
            if let retired = FactRules.retired[name] {
                problems.add("\(field).\(retired)")
            } else if let isValid = FactRules.owned[name] {
                if isValid(given) { out[name] = FactRules.stored(name, given) } else { problems.add("\(field).\(name) \(FactRules.hoursProblem(name, given) ?? "is not a valid value")") }
            } else {
                problems.add("\(field).\(name) is not a fact an owner can set")
            }
        }
        return out
    }

    private static func checkDescription(_ value: JSON?, _ field: String, _ problems: inout Problems) -> JSON? {
        guard let value else { return nil }
        guard let text = value.string, text.length <= 500 else {
            problems.add("\(field) must be text of at most 500 characters")
            return nil
        }
        problems.need(ContactDetail.found(in: text).isEmpty, "\(field) must not hold an email address, phone number or link: use the phone, website and booking_url fields")
        return value
    }

    private static func checkName(_ value: JSON?, _ field: String, _ problems: inout Problems) -> JSON? {
        guard let name = value?.string, !name.trimmed.isEmpty, name.length <= 100 else {
            problems.add("\(field) must be 1 to 100 characters")
            return nil
        }
        return .string(name.trimmed)
    }

    private static func checkUpdate(_ value: JSON?, _ problems: inout Problems) -> JSON? {
        guard let value = value?.object else {
            problems.add("update must be an object")
            return nil
        }
        for key in value.keys where !["facts", "description", "status", "reopens", "name", "location"].contains(key) { problems.add("unknown field update.\(key)") }
        problems.need(!value.isEmpty, "update must change something")
        var out = JSONObject()
        if let facts = value["facts"] { out["facts"] = .object(checkOwnerFacts(facts, "update.facts", &problems)) }
        out["description"] = checkDescription(value["description"], "update.description", &problems)
        let status = value["status"]?.string
        let isClosing = status == "temporarily_closed"
        if value["status"] != nil {
            problems.need(status == "open" || isClosing, "update.status must be open or temporarily_closed")
            out["status"] = value["status"]
        }
        problems.need(!isClosing || value["reopens"] != nil, "update.reopens is required when status is temporarily_closed")
        if let reopens = value["reopens"] {
            if !isClosing {
                problems.add("update.reopens is only allowed with status temporarily_closed")
            } else {
                problems.need(reopens.string.map(isDate) ?? false, "update.reopens must be YYYY-MM-DD")
                out["reopens"] = reopens
            }
        }
        if let name = value["name"] { out["name"] = checkName(name, "update.name", &problems) }
        if let location = value["location"] { out["location"] = checkLocation(location, &problems) }
        return .object(out)
    }
}
