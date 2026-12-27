import Foundation
import Testing

@testable import OpenCampingDBPlaces

@Suite struct RouteTests {
    /// The cases are the same in the JavaScript and Kotlin packages. Their answers were found by trying points all along each route.
    @Test func findsPlacesInTheOrderARoutePassesThem() async throws {
        let fixture = try object(fixture("along.json"))
        let places = try await Opened(Edits(places: fixture["places"] as? [JSONObject])).places
        func location(_ json: JSONObject) -> Location { Location(lat: (json["lat"] as! NSNumber).doubleValue, lon: (json["lon"] as! NSNumber).doubleValue) }
        func number(_ json: JSONObject, _ key: String) -> Double? { (json[key] as? NSNumber)?.doubleValue }
        let routes = try #require(fixture["routes"] as? [String: [JSONObject]]).mapValues { $0.map(location) }
        let cases = try #require(fixture["cases"] as? [JSONObject])
        #expect(cases.count > 20)
        for one in cases {
            let name = try #require(one["route"] as? String)
            let found = try places.along(
                routes[name]!, withinKm: number(one, "withinKm") ?? 5, fromKm: number(one, "fromKm") ?? 0,
                kinds: (one["kinds"] as? [String]).map { Set($0.map(Kind.init(rawValue:))) },
                groups: (one["groups"] as? [String]).map { Set($0.map(PlaceGroup.init(rawValue:))) },
                limit: one["limit"] as? Int ?? 100, includeClosed: one["includeClosed"] as? Bool ?? false)
            let wanted = try #require(one["found"] as? [JSONObject])
            #expect(found.map(\.place.id) == wanted.map { $0["id"] as! String }, "\(name) \(one["withinKm"] ?? 5)")
            for (place, wanted) in zip(found, wanted) {
                #expect(abs(place.distanceKm - number(wanted, "distanceKm")!) < 0.002, "\(name) \(place.place.id)")
                // Past a place nearest to a long straight, the point beside it is known less closely than the distance.
                #expect(abs(place.alongKm - number(wanted, "alongKm")!) < 0.02, "\(name) \(place.place.id)")
            }
        }
    }

    @Test func passesOverRecordsThatCannotBeRead() async throws {
        let opened = try await Opened()
        let here = try #require(try opened.places.get(ID.namedCamp)).location
        #expect(try opened.places.along([here], withinKm: 0.001).map(\.place.id) == [ID.namedCamp])
        try makeDatabase(opened.folder.url.appendingPathComponent(try opened.folder.named()), ["UPDATE places SET record = '{' WHERE id = '\(ID.namedCamp)'"])
        #expect(try opened.places.along([here], withinKm: 0.001).isEmpty)
    }

    @Test func refusesWhatIsNotARoute() async throws {
        let places = try await Opened().places
        let here = Location(lat: -30, lon: 150)
        #expect(try places.along([here], fromKm: 1).isEmpty)
        #expect(throws: PlacesError.self) { try places.along([]) }
        #expect(throws: PlacesError.self) { try places.along([here, Location(lat: -30, lon: 181)]) }
        #expect(throws: PlacesError.self) { try places.along([here, Location(lat: .nan, lon: 150)]) }
        #expect(throws: PlacesError.self) { try places.along([here], withinKm: -1) }
        #expect(throws: PlacesError.self) { try places.along([here], withinKm: .infinity) }
        #expect(throws: PlacesError.self) { try places.along([here], fromKm: .nan) }
        #expect(throws: PlacesError.self) { try places.along([here], limit: -1) }
    }
}
