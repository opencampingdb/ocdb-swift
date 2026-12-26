import Foundation
import OpenCampingDBPlaces
import Testing

@testable import OpenCampingDBFeedback

/// What `@opencampingdb/ocdb-js/feedback` answers, written by `scripts/make-feedback-vectors.mjs`.
let vectors: JSON = {
    let file = ProcessInfo.processInfo.environment["OCDB_VECTORS"].map { URL(fileURLWithPath: $0) } ?? Bundle.module.url(forResource: "Fixtures/vectors", withExtension: "json")!
    return JSON(try! Data(contentsOf: file))!
}()
let vectorsNow = Date(timeIntervalSince1970: vectors["now"]!.number! / 1000)

/// Holds `answer` to every case of a table, and shows the first few that differ.
private func hold(_ table: String, _ answer: (JSON) throws -> JSON) rethrows {
    let cases = vectors[table]?.array ?? []
    #expect(!cases.isEmpty)
    var wrong: [String] = []
    for one in cases {
        guard let pair = one.array else { continue }
        let given = try answer(pair[0])
        if given != pair[1] { wrong.append("\(pair[0].text)\n  gives \(given.text)\n  not   \(pair[1].text)") }
    }
    #expect(wrong.isEmpty, "\(wrong.count) of \(cases.count) in \(table) differ:\n\(wrong.prefix(8).joined(separator: "\n"))")
}

private func text(_ value: String?) -> JSON { value.map(JSON.string) ?? .null }
private func strings(_ values: some Sequence<String>) -> JSON { .array(values.map(JSON.string)) }

extension JSON {
    fileprivate func at(_ i: Int) -> JSON { array![i] }
}

@Suite struct Vectors {
    @Test func openingHours() {
        hold("hoursProblem") { text(OpeningHours.problem($0.string!)) }
        hold("openMonths") { text(OpeningHours.openMonths($0.string!)) }
        hold("withoutOpenMonths") { .string(OpeningHours.withoutOpenMonths($0.string!)) }
        hold("withOpenMonths") { text(OpeningHours.withOpenMonths($0.at(0).string!, $0.at(1).string!)) }
        hold("monthsInRange") { .array(OpeningHours.months(in: $0.string!).map { .number(Double($0)) }) }
    }

    @Test func charges() {
        func json(_ charge: Charge) -> JSON {
            .object(JSONObject([("amount", .number(charge.amount)), ("currency", .string(charge.currency)), ("unit", charge.unit.map(JSON.string)), ("per", (charge.per?.rawValue).map(JSON.string))]))
        }
        hold("charge") { Charge($0.string!).map(json) ?? .null }
        hold("chargeConditions") { input in
            ChargeCondition.read(input.string!).map { .array($0.map { .object(["charge": json($0.charge), "condition": .string($0.condition)]) }) } ?? .null
        }
    }

    @Test func texts() {
        // The order the package finds them in.
        func json(_ found: Set<ContactDetail>) -> JSON { strings([ContactDetail.email, .link, .phone].filter(found.contains).map(\.rawValue)) }
        hold("contactDetails") { json(ContactDetail.found(in: $0.string!)) }
        hold("contactDetailsInHours") { json(ContactDetail.found(inHours: $0.string!)) }
        hold("tidyName") { .string(FeedbackText.tidyName($0.string!)) }
        hold("tidyText") { .string(FeedbackText.tidyText($0.string!)) }
        hold("tidyCaption") { .string(FeedbackText.tidyCaption($0.string!)) }
        hold("textProblem") { text(FeedbackText.problem($0.string!)?.rawValue) }
        hold("formatPhone") { .string(FeedbackText.formatPhone($0.string!)) }
    }

    @Test func links() {
        hold("contactProblem") { text(FeedbackLinks.contactProblem($0.at(0).string!, $0.at(1))) }
        hold("sourceProblem") { text(FeedbackLinks.sourceProblem($0.at(0).string!, website: $0.at(1).string)) }
        hold("evidenceProblem") { text(FeedbackLinks.evidenceProblem($0.string!)) }
        hold("endpoint") { .bool(FeedbackOptions.isIntakeEndpoint($0.string!)) }
    }

    @Test func facts() {
        hold("factValue") { input in
            let (name, value) = (input.at(0).string!, input.at(1))
            return .array([
                FactRules.reportable[name].map { .bool($0(value)) } ?? .null, FactRules.owned[name].map { .bool($0(value)) } ?? .null,
                strings(value.string.map { FactRules.freeWords(name, $0) } ?? []),
            ])
        }
        let lists = vectors["factNames"]!
        #expect(strings(FactName.reportable.map(\.rawValue)) == lists.at(0))
        #expect(strings(FactName.ownerSettable.map(\.rawValue)) == lists.at(1))
        #expect(strings(FactName.contacts.map(\.rawValue)) == lists.at(2))
        #expect(strings(FactName.siteFeatures.map(\.rawValue)) == lists.at(3))
        #expect(vectors["consent"] == strings([FeedbackConsent.title, FeedbackConsent.text, FeedbackConsent.learnMoreURL, FeedbackConsent.ownerTermsURL, FeedbackConsent.ownerTermsSummary]))
    }

    @Test func submissions() {
        hold("submission") { input in
            switch Validation.submission(input, now: vectorsNow) {
            case .valid(let value): .object(["value": .object(value)])
            case .refused(let errors): .object(["errors": strings(errors)])
            }
        }
        hold("addressProblems") { strings(Validation.addressProblems($0, "address")) }
        hold("takenMonth") { text(PhotoDetails.month(ofExif: $0.string!, now: vectorsNow)) }
    }

    @Test func times() {
        func json(_ date: Date?) -> JSON { date.map { .number(($0.timeIntervalSince1970 * 1000 + 1e-4).rounded(.down)) } ?? .null }
        hold("dataVersionTime") { json(Timestamp.dataVersion($0.string!)) }
        hold("time") { json(Timestamp.date($0.string!)) }
        hold("timeText") { .string(Timestamp.text(Date(timeIntervalSince1970: $0.number! / 1000))) }
    }

    @Test func standings() {
        func time(_ json: JSON?) -> Date? { json?.string.flatMap(Timestamp.date) }
        hold("standing") { input in
            let adder = input["contributor"]!
            let evidence = NewPlaceEvidence(
                added: time(input["added"])!, adder: .init(device: adder["device"]!.string!, source: adder["source"]?.string, isBlocked: adder["blocked"]!.bool!),
                checks: input["checks"]!.array!.map {
                    .init(device: $0["device"]!.string!, source: $0["source"]?.string, stillThere: $0["stillThere"]!.bool!, nearby: $0["nearby"]!.bool!, at: time($0["day"])!)
                },
                reports: input["reports"]!.array!.map { .init(device: $0["device"]!.string!, source: $0["source"]?.string, at: time($0["day"])!) }, withdrawnAt: time(input["withdrawnAt"]),
                duplicateOf: input["duplicateOf"]?.string,
                moderation: time(input["moderator"]?["at"]).map { input["moderator"]!["action"] == .string("hide") ? .hidden(at: $0) : .restored(at: $0) })
            return .string(evidence.standing(at: time(input["now"])!).rawValue)
        }
    }

    @Test func aHostWithAFinalDotIsTheSameHost() {
        #expect(FeedbackLinks.contactProblem(.website, "https://bit.ly./abc") == "must not be a link shortener")
        #expect(FeedbackLinks.contactProblem(.facebook, "https://www.facebook.com./camp") == nil)
    }

    /// As browsers read them.
    @Test func hostsWithCharactersThatDoNotShow() {
        for host in ["bit\u{fe0f}.ly", "bit\u{34f}.ly", "bit\u{2064}.ly", "bit.ly\u{e0101}"] {
            #expect(FeedbackLinks.contactProblem(.website, .text("https://\(host)/x")) == "must not be a link shortener", "\(host)")
        }
        for host in ["bit\u{3164}.ly", "bit\u{ffa0}.ly", "\u{2ff0}.com", "\u{2024}com.x", "bit\u{fe12}ly.com", "\u{5d0}bit.ly", "bit\u{fffd}.ly", "a\u{200d}b.com"] {
            #expect(FeedbackLinks.contactProblem(.website, .text("https://\(host)/x")) == "must be an https address on a public website", "\(host)")
        }
        for host in ["\u{915}\u{94d}\u{200d}\u{937}.com", "\u{5d0}\u{5d1}1.com"] {
            #expect(FeedbackLinks.contactProblem(.website, .text("https://\(host)")) == nil, "\(host)")
        }
    }

    @Test func aRecentPlaceOffTheMapIsPassedOver() {
        func place(_ lat: Double, _ lon: Double) -> RecentPlace? {
            RecentPlace(["id": "ocdb_1", "location": ["lat": .number(lat), "lon": .number(lon)], "standing": "in_data", "added": "2026-01-01T00:00:00Z"])
        }
        #expect(place(-35, 149) != nil)
        #expect(place(-91, 149) == nil && place(-35, 181) == nil)
    }

    @Test func recentChanges() throws {
        let place = try Place(record: Data(vectors["recentPlace"]!.text.utf8))
        try hold("recentChanges") { input in
            let list = try RecentList(Data(JSON.object(["places": .array([]), "changes": input.at(0), "unconfirmed_values": input.at(2)]).text.utf8))
            let changed = place.withRecentChanges(list.changes, dataVersion: input.at(1).string!)
            return .object(["place": JSON(changed.record)!, "unconfirmed": strings(changed.unconfirmedValues(in: list.unconfirmedValues).map(\.fact.rawValue))])
        }
    }

    @Test func jpegs() {
        hold("jpeg") { input in
            let data = Data(base64Encoded: input.string!)!
            return .object([
                "size": JPEG.size(data).map { .array([.number(Double($0.width)), .number(Double($0.height))]) } ?? .null, "metadata": strings(JPEG.metadata(data).map(\.rawValue)),
                "stripped": .string(JPEG.withoutMetadata(data).base64EncodedString()),
            ])
        }
    }
}
