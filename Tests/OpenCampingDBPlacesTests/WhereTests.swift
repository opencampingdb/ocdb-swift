import Foundation
import Testing

@testable import OpenCampingDBPlaces

/// The filters of a shared case.
private func filters(_ json: JSONObject) throws -> Where {
    func set(_ key: String) -> Set<String>? { (json[key] as? [String]).map(Set.init) }
    var filters = Where()
    let known: Set<String> = ["cost", "dogs", "month", "has", "hasNot", "vehicle", "roads", "minNights", "nearWater", "states", "ids", "notIds", "confirmedOnly", "includeUnknown"]
    try #require(known.isSuperset(of: json.keys))
    if let cost = json["cost"] as? String { filters.cost = try #require(["free": .free, "paid": .paid][cost]) }
    if let dogs = json["dogs"] as? String { filters.dogs = try #require(["allowed": .allowed, "not_allowed": .notAllowed][dogs]) }
    filters.month = json["month"] as? Int
    filters.has = Set((set("has") ?? []).map(YesNoFact.init(rawValue:)))
    filters.hasNot = Set((set("hasNot") ?? []).map(YesNoFact.init(rawValue:)))
    if let vehicle = json["vehicle"] as? String {
        filters.vehicle = try #require(["tent": .tent, "camper_trailer": .camperTrailer, "caravan": .caravan, "motorhome": .motorhome, "big_rig": .bigRig][vehicle])
    }
    if json["roads"] as? String == "2wd" { filters.roads = .twoWheelDrive }
    filters.minNights = json["minNights"] as? Int
    if let water = json["nearWater"] as? JSONObject {
        filters.nearWater = .init(try #require(["any": .any, "beach": .beach, "water": .water, "boat_ramp": .boatRamp][water["kind"] as! String]), withinM: water["withinM"] as! Int)
    }
    filters.states = set("states")
    filters.ids = set("ids")
    filters.notIDs = set("notIds") ?? []
    filters.confirmedOnly = json["confirmedOnly"] as? Bool ?? false
    filters.includeUnknown = Set(try (set("includeUnknown") ?? []).map { try #require(["cost": .cost, "dogs": .dogs, "has": .has][$0]) })
    return filters
}

/// The places of the shared cases as whole records, a kilometre apart to the north, every other one called Wattle.
private func whole(_ places: [JSONObject]) throws -> [JSONObject] {
    let template = try fixturePlaces()[0]
    return places.enumerated().map { i, place in
        var base = template
        base["kind"] = place["group"] as? String != "overnight" ? "dump_point" : i % 3 == 0 ? "free_camp" : "campground"
        base["name"] = i % 2 == 1 ? "Wattle \(i)" : NSNull()
        base["location"] = ["lat": -35 + Double(i) / 111, "lon": 149.0]
        base["state"] = i % 2 == 1 ? "NSW" : "QLD"
        return base.merging(place) { $1 }
    }
}

@Suite struct WhereTests {
    private static let route = [Location(lat: -35.1, lon: 149), Location(lat: -34, lon: 149)]

    /// The cases are the same in the JavaScript and Kotlin packages.
    @Test func givesTheSamePlacesFromEveryCall() async throws {
        let fixture = try object(fixture("where.json"))
        let records = try #require(fixture["places"] as? [JSONObject])
        let order = records.map { $0["id"] as! String }
        let places = try await Opened(Edits(places: whole(records))).places
        let cases = try #require(fixture["cases"] as? [JSONObject])
        #expect(cases.count > 40)
        for one in cases {
            let name = one["name"] as! String
            let filters = try filters(one["where"] as! JSONObject)
            let ids = Set(try #require(one["ids"] as? [String]))
            let inOrder = order.filter(ids.contains)
            #expect(try places.list(where: filters).map(\.id) == ids.sorted(), "\(name), list")
            #expect(try places.counts(where: filters).total == ids.count, "\(name), counts")
            #expect(try places.near(latitude: -35, longitude: 149, radiusKm: 500, where: filters, limit: 1000).map(\.place.id) == inOrder, "\(name), near")
            #expect(try places.near(latitude: -35, longitude: 149, radiusKm: 500, where: filters, limit: 3).map(\.place.id) == Array(inOrder.prefix(3)), "\(name), near, 3")
            #expect(try places.along(Self.route, where: filters, limit: 1000).map(\.place.id) == inOrder, "\(name), along")
            let named = order.enumerated().filter { $0.offset % 2 == 1 && ids.contains($0.element) }.map(\.element)
            #expect(try places.search("wattle", where: filters, limit: 1000).map(\.place.id).sorted() == named.sorted(), "\(name), search")
            #expect(try places.countSearch("wattle", where: filters) == SearchCounts(total: named.count, hidden: order.count / 2 - named.count), "\(name), countSearch")
        }
    }

    @Test func readsTheMonthNowWhenGivenNone() async throws {
        var records = try [fixturePlaces()[0], fixturePlaces()[0]]
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let now = Calendar(identifier: .gregorian).component(.month, from: Date())
        records[0]["facts"] = ["pets": "seasonal", "pets_months": months[now - 1]]
        records[1]["facts"] = ["pets": "seasonal", "pets_months": months[now % 12]]
        records[1]["id"] = ID.added
        let places = try await Opened(Edits(places: records)).places
        #expect(try places.list(where: Where(dogs: .allowed)).map(\.id) == [ID.namedCamp])
    }

    @Test func refusesFiltersThatMakeNoSense() async throws {
        let places = try await Opened().places
        for bad in [
            Where(month: 0), Where(month: 13), Where(has: ["toilets') = 1 OR ('1"]), Where(hasNot: [""]), Where(minNights: -1), Where(nearWater: .init(.water, withinM: 301)),
            Where(nearWater: .init(.any, withinM: 5001)), Where(nearWater: .init(.beach, withinM: -1)),
        ] {
            #expect(throws: PlacesError.self) { try places.near(latitude: 0, longitude: 0, where: bad) }
            #expect(throws: PlacesError.self) { try places.along(Self.route, where: bad) }
            #expect(throws: PlacesError.self) { try places.search("a", where: bad) }
            #expect(throws: PlacesError.self) { try places.countSearch("a", where: bad) }
            #expect(throws: PlacesError.self) { try places.list(where: bad) }
            #expect(throws: PlacesError.self) { try places.counts(where: bad) }
        }
        #expect(throws: PlacesError.self) { try places.counts(of: ["toilets') --"]) }
        for bounds in [Bounds(south: 1, west: 0, north: 0, east: 1), Bounds(south: 0, west: 0, north: 1, east: 181), Bounds(south: .nan, west: 0, north: 1, east: 1)] {
            #expect(throws: PlacesError.self) { try places.list(bounds: bounds) }
            #expect(throws: PlacesError.self) { try places.countSearch("a", bounds: bounds) }
        }
    }
}

@Suite struct SummaryTests {
    private static func records() throws -> [JSONObject] {
        let camp = try fixturePlaces()[0]
        func place(_ id: String, _ lon: Double, _ rest: JSONObject = [:]) -> JSONObject {
            camp.merging(["id": id, "name": "Wattle \(id)", "facts": JSONObject(), "fact_sources": JSONObject(), "location": ["lat": 0.0, "lon": lon]]) { $1 }.merging(rest) { $1 }
        }
        return [
            place("d", 179, ["status": "closed"]),
            place("a", 179, ["facts": ["toilets": true, "fee": false, "entry": "permit"], "standing": "shown", "fact_sources": ["status": "rule"]]),
            place("c", -179, ["facts": ["toilets": false]]),
            place("b", 0, ["name": NSNull(), "label": ["text": "Campground by Black Bobs Creek", "from": "nearest_waterway"]]),
        ]
    }

    @Test func givesWhatAMapShows() async throws {
        let places = try await Opened(Edits(places: Self.records())).places
        let list = try places.list()
        #expect(list.map(\.id) == ["a", "b", "c"])
        #expect(list[0].standing == .shown)
        #expect(list[0].entry == .permit)
        #expect(list[0].statusSource == .rule)
        #expect(list[0].location == Location(lat: 0, lon: 179))
        #expect(list[0].kind == .freeCamp)
        #expect(list[0].displayName == DisplayName(text: "Wattle a", source: .name))
        #expect(list[1].displayName == DisplayName(text: "Campground by Black Bobs Creek", source: .label))
        #expect(list[1].label?.from == .nearestWaterway)
        #expect(list[2].standing == nil && list[2].entry == nil && list[2].statusSource == nil && list[2].label == nil)
        #expect(try places.list(includeClosed: true).map(\.id) == ["a", "b", "c", "d"])
        #expect(try places.list(kinds: []).isEmpty)
        #expect(try places.list(groups: [.utility]).isEmpty)
    }

    @Test func takesABoxAcrossLongitude180() async throws {
        let places = try await Opened(Edits(places: Self.records())).places
        let bounds = Bounds(south: -1, west: 178, north: 1, east: -178)
        #expect(try places.list(bounds: bounds).map(\.id) == ["a", "c"])
        #expect(try places.list(bounds: bounds, groups: [.overnight]).map(\.id) == ["a", "c"])
        #expect(try places.search("wattle", bounds: bounds).map(\.place.id) == ["a", "c"])
        #expect(try places.list(bounds: Bounds(south: -0.1, west: -1, north: 0.1, east: 1), kinds: [.freeCamp]).map(\.id) == ["b"])
    }

    @Test func countsAnswersKindsAndPlacesThatOnlyDoNotSay() async throws {
        let places = try await Opened(Edits(places: Self.records())).places
        #expect(try places.counts(of: [.toilets]) == PlaceCounts(total: 3, unknown: 0, byKind: [.freeCamp: 3], byFact: [.toilets: .init(yes: 1, no: 1, unknown: 1)]))
        #expect(try places.counts(where: Where(cost: .free)) == PlaceCounts(total: 1, unknown: 2, byKind: [.freeCamp: 1], byFact: [:]))
        #expect(try places.counts(where: Where(cost: .free, includeUnknown: [.cost])).total == 3)
    }

    @Test func countsWhatASearchHides() async throws {
        let places = try await Opened(Edits(places: Self.records())).places
        #expect(try places.countSearch("wattle", where: Where(cost: .free)) == SearchCounts(total: 1, hidden: 1))
        #expect(try places.countSearch("wattle", kinds: [.dumpPoint]) == SearchCounts(total: 0, hidden: 2))
        #expect(try places.countSearch("wattle", bounds: Bounds(south: -1, west: -180, north: 1, east: -170), where: Where(cost: .free)) == SearchCounts(total: 0, hidden: 1))
        #expect(try places.countSearch("") == SearchCounts(total: 0, hidden: 0))
    }

    @Test func doesNotStopAtARecordThatIsNotJSON() async throws {
        let opened = try await Opened(Edits(places: Self.records()))
        let file = opened.folder.url.appendingPathComponent(try opened.folder.named())
        try makeDatabase(file, ["UPDATE places SET record = '{bad' WHERE id = 'c'", "UPDATE places SET record = CAST(record AS BLOB) WHERE id = 'b'"])
        let filters = Where(cost: .free, includeUnknown: [.cost])
        #expect(try opened.places.list(where: filters).map(\.id) == ["a"])
        #expect(try opened.places.list().map(\.id) == ["a", "b", "c"])
        #expect(try opened.places.counts(of: [.toilets]).byFact == [.toilets: .init(yes: 1, no: 0, unknown: 2)])
        #expect(try opened.places.near(latitude: 0, longitude: 179, where: filters).map(\.place.id) == ["a"])
    }

    @Test func countsPlacesOfDamagedKinds() async throws {
        let opened = try await Opened(Edits(places: Self.records()))
        let file = opened.folder.url.appendingPathComponent(try opened.folder.named())
        try makeDatabase(file, ["UPDATE places SET kind = CAST(x'ff' AS TEXT) WHERE id = 'a'", "UPDATE places SET kind = CAST(x'fe' AS TEXT) WHERE id = 'b'"])
        #expect(try opened.places.counts().total == 3)
    }

    @Test func findsAFewPlacesAmongMany() async throws {
        let camp = try fixturePlaces()[0]
        let records = (0..<2500).map { i -> JSONObject in
            var record = camp
            record["id"] = "p\(padded(i, 5))"
            record["location"] = ["lat": Double(i) / 1000, "lon": 0.0]
            record["facts"] = i % 900 == 899 ? ["fee": true] : JSONObject()
            return record
        }
        let places = try await Opened(Edits(places: records)).places
        for limit in [2, 9] {
            #expect(try places.near(latitude: 0, longitude: 0, radiusKm: 1000, where: Where(cost: .paid), limit: limit).map(\.place.id) == ["p00899", "p01799"])
        }
        #expect(try places.near(latitude: 0, longitude: 0, radiusKm: 1000, limit: 5000).count == 2500)
    }
}
