import Foundation

/// The facts that can be sent, with the check for each value (`FACTS` and
/// `OWNER_FACTS` of `@opencampingdb/ocdb-js/feedback`).
enum FactRules {
    typealias Check = @Sendable (JSON) -> Bool

    static let siteFeatures = [
        "wheelchair", "generators", "motorhomes", "camper_trailers", "motorbikes", "big_rigs", "non_drinking_water", "laundry", "kitchen", "bbq", "drive_through",
        "ensuite_sites", "bins", "picnic_tables", "campfires", "cabins", "pub", "swimming", "fishing", "walking_tracks", "scenery", "wildlife", "playground", "games_room",
        "shade", "cycling_tracks", "offroad_tracks", "boat_ramp_nearby", "near_road", "telstra_signal", "mobile_signal", "wifi", "tv_reception", "pet_sitting", "fuel", "lpg",
        "car_wash", "vehicle_storage", "self_contained_only", "crocodiles", "sharks", "marine_stingers", "seasonal_closure", "dangerous_when_wet", "over_50s", "nudist",
    ]
    static let contacts = ["website", "phone", "phone_2", "email", "facebook", "instagram", "tiktok", "x", "address"]
    static let retired = ["seasonal_closure": "seasonal_closure is retired: send the months in opening_hours with withOpenMonths"]
    static let brands = ["aspen", "big4", "discovery", "family_parks", "gday", "ingenia", "kui", "nrma", "reflections", "tawk", "yha", "acc"]

    private static let isBool: Check = { $0.bool != nil }
    private static func text(_ check: @escaping @Sendable (String) -> Bool) -> Check { { $0.string.map(check) ?? false } }
    private static func one(of values: String...) -> Check { { $0.string.map(values.contains) ?? false } }
    private static func bool(or value: String) -> Check { { $0.bool != nil || $0.string == value } }

    private static let page = Pattern("^https://[^\\s]+$")
    private static func page(_ most: Int) -> Check { text { $0.length <= most && page.matches($0) } }
    private static let phoneText = Pattern("^\\+?[\\d ]{6,20}$")
    private static let phone: Check = text { value in phoneText.matches(value) && value.utf8.filter { (0x30...0x39).contains($0) }.count >= 6 }
    private static let emailCharacter = "[^\\s@\\u001C-\\u001F\\u0085]"
    private static let emailText = Pattern("^\(emailCharacter){1,64}@\(emailCharacter)+\\.\(emailCharacter){2,}$")
    private static let stay = Pattern("^[1-9]\\d{0,2}[hdw]$")

    static func isEmail(_ text: String) -> Bool { text.length <= 254 && emailText.matches(text) }

    private static let list: [(String, Check)] = [
        ("fee", bool(or: "donation")), ("power", isBool), ("tents", isBool), ("caravans", bool(or: "offroad")), ("toilets", isBool), ("showers", isBool),
        ("drinking_water", isBool), ("dump_station", isBool), ("pets", one(of: "yes", "no", "leashed", "seasonal")), ("pets_months", text(OpeningHours.isMonthRange)),
        ("access", one(of: "2wd", "awd", "4wd", "unknown")), ("entry", one(of: "public", "customers", "permit", "private")), ("vehicle_access", one(of: "heavy_vehicles_only")),
        ("max_stay", text(stay.matches)),
        // Its comments must hold no contact details.
        ("opening_hours", text { $0.length <= 100 && OpeningHours.problem($0) == nil && ContactDetail.found(inHours: $0).isEmpty }),
        ("website", page(300)), ("phone", phone), ("water_type", one(of: "tank_fill", "fountain")), ("toilet_type", one(of: "flush", "pit", "chemical", "dry")),
        ("hot_water", isBool), ("air", isBool),
        ("operator", text { !$0.trimmed.isEmpty && $0.trimmed.length <= 200 && ContactDetail.found(in: $0).isEmpty }),
        ("booking_required", isBool), ("charge", text { Charge($0) != nil }),
        ("charge_conditional", text { ChargeCondition.read($0) != nil && ContactDetail.found(in: $0).isEmpty }),
        ("charge_powered", text { Charge($0) != nil }),
    ] + siteFeatures.map { ($0, isBool) } + [
        ("brand", text(brands.contains)), ("address", { Validation.addressProblems($0, "address").isEmpty }), ("email", text(isEmail)), ("phone_2", phone),
        ("facebook", page(500)), ("instagram", page(500)), ("tiktok", page(500)), ("x", page(500)),
    ]

    /// The names of the facts a report may name, in order.
    static let names = list.map(\.0)
    static let reportable = Dictionary(uniqueKeysWithValues: list)

    private static let ownedList = list.filter { $0.0 != "access" && $0.0 != "water_type" } + [("booking_url", page(300))]
    static let ownedNames = ownedList.map(\.0)
    static let owned = Dictionary(uniqueKeysWithValues: ownedList)

    /// For opening hours that are not in OSM's syntax, `is ` and the reason.
    static func hoursProblem(_ name: String, _ value: JSON?) -> String? {
        guard name == "opening_hours", let hours = value?.string, hours.length <= 100 else { return nil }
        return OpeningHours.problem(hours).map { "is \($0)" }
    }

    /// A valid value as it is stored: the operator trimmed, every other value as it is.
    static func stored(_ name: String, _ value: JSON) -> JSON {
        if name == "operator", let text = value.string { .string(text.trimmed) } else { value }
    }

    // MARK: Free words

    private static let comments = Pattern("\"([^\"]*)\"")

    /// The words a traveller chose in a value, tidied: the comments in opening hours, an operator, a charge's conditions and units.
    static func freeWords(_ name: String, _ value: String) -> [String] {
        let words: [String?] = switch name {
        case "opening_hours": comments.all(in: value).map { $0.groups[1] }
        case "operator": [value]
        case "charge", "charge_powered": [Charge(value)?.unit]
        case "charge_conditional": (ChargeCondition.read(value) ?? []).flatMap { [$0.condition, $0.charge.unit] }
        default: []
        }
        return words.compactMap { $0.map(FeedbackText.tidyText) }.filter { !$0.isEmpty }
    }
}
