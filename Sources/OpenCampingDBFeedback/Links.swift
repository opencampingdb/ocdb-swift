import Foundation

/// The checks a link or contact must pass to go live without a person looking
/// at it. Run them before sending, so the traveller can put a problem right.
public enum FeedbackLinks {
    /// Link shorteners, refused because they hide where a link goes.
    static let shorteners = ["bit.ly", "tinyurl.com", "t.co", "goo.gl", "ow.ly", "is.gd", "buff.ly", "cutt.ly", "rebrand.ly", "shorturl.at", "tiny.cc", "rb.gy"]
    static let socialHosts = ["facebook": ["facebook.com", "fb.com"], "instagram": ["instagram.com"], "tiktok": ["tiktok.com"], "x": ["x.com", "twitter.com"]]

    private static func isOn(_ host: String, _ domain: String) -> Bool { host == domain || host.hasSuffix(".\(domain)") }

    /// What is wrong with a contact fact or the address, or nil when it passes. One that fails can still be sent, and goes to a person.
    public static func contactProblem(_ fact: FactName, _ value: FactValue) -> String? { contactProblem(fact.rawValue, value.json) }

    static func contactProblem(_ fact: String, _ value: JSON) -> String? {
        if fact == "address" { return Validation.addressProblems(value, "address").first }
        guard FactRules.contacts.contains(fact), FactRules.reportable[fact]?(value) == true, let text = value.string else { return "not a valid value for \(fact)" }
        if ["phone", "phone_2", "email"].contains(fact) { return nil }
        guard var host = Validation.publicAddress(text)?.host else { return "must be an https address on a public website" }
        // A final dot names the same host.
        if host.hasSuffix(".") { host.removeLast() }
        if shorteners.contains(where: { isOn(host, $0) }) { return "must not be a link shortener" }
        guard let hosts = socialHosts[fact] else { return nil }
        return hosts.contains { isOn(host, $0) } ? nil : "must be on \(hosts.joined(separator: " or "))"
    }

    /// What is wrong with a fact report's source link, or nil when it passes: a public https address on a
    /// `.gov.au` host, or on the host of `website`, the place's own website in the release.
    public static func sourceProblem(_ source: String, website: String?) -> String? {
        guard let address = Validation.publicAddress(source) else { return "must be an https address on a public website" }
        let host = Validation.comparable(address.host)
        if host.hasSuffix(".gov.au") { return nil }
        if let website = website.flatMap(Validation.publicAddress), Validation.comparable(website.host) == host { return nil }
        return "must be on a .gov.au host or the place's own website"
    }

    /// What is wrong with the link on a `closed` or `remove` report, or nil when it passes: a public https address of up to 500 characters.
    public static func evidenceProblem(_ source: String) -> String? {
        if source.length > 500 { return "must be up to 500 characters" }
        return Validation.isPublicAddress(source) ? nil : "must be an https address on a public website"
    }
}
