/// What to show travellers and owners before anything is sent.
public enum FeedbackConsent {
    /// A short heading for the consent prompt.
    public static let title = "Share with Open Camping DB"

    /// Wording to show, with an agree button, before the first report, review or check is sent. Pass `consent: true` only once the traveller agrees.
    public static let text = """
        What you send becomes part of Open Camping DB, a free and open list of places to camp and stop in Australia. \
        Anyone may use, share and adapt it: the database under the Open Database Licence (ODbL 1.0) and its contents \
        under the Database Contents Licence (DbCL 1.0). Please don't include names, email addresses or phone numbers. \
        We never publish who sent it. Changes we accept may also be offered to OpenStreetMap's volunteer mappers to check \
        and add to the map.
        """

    /// The licence details, for a "Learn more" button.
    public static let learnMoreURL = "https://github.com/opencampingdb/data#licence"

    /// The full owner terms.
    public static let ownerTermsURL = "https://opencampingdb.github.io/owners/terms.html"

    /// A summary of the owner terms, to show beside the tick box on a form that sends an owner's claim, listing or update, with a link to `ownerTermsURL`.
    public static let ownerTermsSummary = """
        You run this place, or are allowed to act for whoever does, and it holds any council or other approvals it needs. \
        What you send about the place (its facts, description, booking details and dates) is published in Open Camping DB \
        under the Open Database Licence (ODbL 1.0), so anyone may use and share it. Your name and email stay private: we use \
        them only to check your claim and contact you about this place. Facts we accept from you may also be offered to \
        OpenStreetMap's volunteer mappers to check, without your name or email.
        """
}
