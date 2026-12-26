import OpenCampingDBPlaces

/// The name of a fact about a place, as a release has it, such as `drinking_water`.
public struct FactName: OpenValue {
    /// True when there is a charge, false when free, `donation` when payment is by donation.
    public static let fee = Self(rawValue: "fee")
    public static let power = Self(rawValue: "power")
    public static let tents = Self(rawValue: "tents")
    /// True, false, or `offroad` when only off-road caravans get in.
    public static let caravans = Self(rawValue: "caravans")
    public static let toilets = Self(rawValue: "toilets")
    public static let showers = Self(rawValue: "showers")
    public static let drinkingWater = Self(rawValue: "drinking_water")
    public static let dumpStation = Self(rawValue: "dump_station")
    /// `yes`, `no`, `leashed` or `seasonal`.
    public static let pets = Self(rawValue: "pets")
    /// The months dogs are allowed when `pets` is `seasonal`, such as `May-Sep`.
    public static let petsMonths = Self(rawValue: "pets_months")
    /// Road access: `2wd`, `awd`, `4wd` or `unknown`.
    public static let access = Self(rawValue: "access")
    /// Who may stay: `public`, `customers`, `permit` or `private`.
    public static let entry = Self(rawValue: "entry")
    /// `heavy_vehicles_only`.
    public static let vehicleAccess = Self(rawValue: "vehicle_access")
    /// The longest stay in hours, days or weeks, such as `20h`, `3d` or `2w`.
    public static let maxStay = Self(rawValue: "max_stay")
    /// OpenStreetMap's syntax. See `OpeningHours`.
    public static let openingHours = Self(rawValue: "opening_hours")
    public static let website = Self(rawValue: "website")
    public static let phone = Self(rawValue: "phone")
    /// For a drinking water point: `tank_fill` or `fountain`.
    public static let waterType = Self(rawValue: "water_type")
    /// `flush`, `pit`, `chemical` or `dry`.
    public static let toiletType = Self(rawValue: "toilet_type")
    public static let hotWater = Self(rawValue: "hot_water")
    public static let air = Self(rawValue: "air")
    /// Who runs the place, up to 200 characters.
    public static let `operator` = Self(rawValue: "operator")
    public static let bookingRequired = Self(rawValue: "booking_required")
    /// What a standard site costs, as the place publishes it, such as `57 AUD/night`. See `Charge`.
    public static let charge = Self(rawValue: "charge")
    /// Exceptions to `charge`, such as `75 AUD/night @ (Dec-Jan)`. See `ChargeCondition`.
    public static let chargeConditional = Self(rawValue: "charge_conditional")
    /// What a powered site costs, in the same syntax as `charge`.
    public static let chargePowered = Self(rawValue: "charge_powered")
    public static let wheelchair = Self(rawValue: "wheelchair")
    public static let generators = Self(rawValue: "generators")
    public static let motorhomes = Self(rawValue: "motorhomes")
    public static let camperTrailers = Self(rawValue: "camper_trailers")
    public static let motorbikes = Self(rawValue: "motorbikes")
    public static let bigRigs = Self(rawValue: "big_rigs")
    public static let nonDrinkingWater = Self(rawValue: "non_drinking_water")
    public static let laundry = Self(rawValue: "laundry")
    public static let kitchen = Self(rawValue: "kitchen")
    public static let bbq = Self(rawValue: "bbq")
    public static let driveThrough = Self(rawValue: "drive_through")
    public static let ensuiteSites = Self(rawValue: "ensuite_sites")
    public static let bins = Self(rawValue: "bins")
    public static let picnicTables = Self(rawValue: "picnic_tables")
    public static let campfires = Self(rawValue: "campfires")
    public static let cabins = Self(rawValue: "cabins")
    public static let pub = Self(rawValue: "pub")
    public static let swimming = Self(rawValue: "swimming")
    public static let fishing = Self(rawValue: "fishing")
    public static let walkingTracks = Self(rawValue: "walking_tracks")
    public static let scenery = Self(rawValue: "scenery")
    public static let wildlife = Self(rawValue: "wildlife")
    public static let playground = Self(rawValue: "playground")
    public static let gamesRoom = Self(rawValue: "games_room")
    public static let shade = Self(rawValue: "shade")
    public static let cyclingTracks = Self(rawValue: "cycling_tracks")
    public static let offroadTracks = Self(rawValue: "offroad_tracks")
    public static let boatRampNearby = Self(rawValue: "boat_ramp_nearby")
    public static let nearRoad = Self(rawValue: "near_road")
    public static let telstraSignal = Self(rawValue: "telstra_signal")
    public static let mobileSignal = Self(rawValue: "mobile_signal")
    public static let wifi = Self(rawValue: "wifi")
    public static let tvReception = Self(rawValue: "tv_reception")
    public static let petSitting = Self(rawValue: "pet_sitting")
    public static let fuel = Self(rawValue: "fuel")
    public static let lpg = Self(rawValue: "lpg")
    public static let carWash = Self(rawValue: "car_wash")
    public static let vehicleStorage = Self(rawValue: "vehicle_storage")
    public static let selfContainedOnly = Self(rawValue: "self_contained_only")
    public static let crocodiles = Self(rawValue: "crocodiles")
    public static let sharks = Self(rawValue: "sharks")
    public static let marineStingers = Self(rawValue: "marine_stingers")
    /// Retired: send the open months in `openingHours` with `OpeningHours.withOpenMonths`. A report naming it is refused.
    public static let seasonalClosure = Self(rawValue: "seasonal_closure")
    public static let dangerousWhenWet = Self(rawValue: "dangerous_when_wet")
    public static let over50s = Self(rawValue: "over_50s")
    public static let nudist = Self(rawValue: "nudist")
    /// The park chain or club, such as `big4`.
    public static let brand = Self(rawValue: "brand")
    /// The one fact whose value is a `PlaceAddress`.
    public static let address = Self(rawValue: "address")
    public static let email = Self(rawValue: "email")
    public static let phone2 = Self(rawValue: "phone_2")
    public static let facebook = Self(rawValue: "facebook")
    public static let instagram = Self(rawValue: "instagram")
    public static let tiktok = Self(rawValue: "tiktok")
    public static let x = Self(rawValue: "x")
    /// Where to book. Only the place's owner can set it.
    public static let bookingUrl = Self(rawValue: "booking_url")

    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Every fact a traveller may report, in the order the JavaScript package lists them.
    public static let reportable = FactRules.names.map(Self.init(rawValue:))
    /// Every fact a verified owner may set.
    public static let ownerSettable = FactRules.ownedNames.map(Self.init(rawValue:))
    /// The contact facts and the address, which a `contact` report names instead of a doubt.
    public static let contacts = FactRules.contacts.map(Self.init(rawValue:))
    /// Facts that are plainly true or false, such as `showers` and `wifi`.
    public static let siteFeatures = FactRules.siteFeatures.map(Self.init(rawValue:))

    /// Why the fact can no longer be sent, or nil for one that can. Leave a retired fact out of a report screen.
    public var retired: String? { FactRules.retired[rawValue] }

    /// Whether a traveller may report `value` for the fact.
    public func accepts(_ value: FactValue) -> Bool { retired == nil && FactRules.reportable[rawValue]?(value.json) == true }
}
