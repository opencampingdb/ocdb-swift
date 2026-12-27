import Foundation
import Testing

@testable import OpenCampingDBPlaces

@Suite struct PlacesTests {
    @Test func followsAMergedID() async throws {
        let places = try await Opened().places
        #expect(try places.resolveID(ID.merged) == ID.kept)
        #expect(try places.get(ID.merged)?.id == ID.kept)
        #expect(try places.resolveID(ID.kept) == ID.kept)
        #expect(try places.get(ID.removed) == nil)
        #expect(try places.resolveID(ID.removed) == nil)
        #expect(try places.get("' OR 1=1 --") == nil)
    }

    @Test func findsPlacesNearestFirst() async throws {
        let places = try await Opened().places
        func ids(_ radiusKm: Double = 25, kinds: Set<Kind>? = nil, groups: Set<PlaceGroup>? = nil, limit: Int = 50) throws -> [String] {
            try places.near(latitude: -35, longitude: 149, radiusKm: radiusKm, kinds: kinds, groups: groups, limit: limit).map(\.place.id)
        }
        let found = try places.near(latitude: -35, longitude: 149, radiusKm: 5)
        #expect(found.map(\.place.id) == [ID.namedCamp, ID.labelled, ID.toilet, ID.unknownKind])
        #expect(found[0].distanceKm == 0)
        #expect(abs(found[1].distanceKm - 1.43) < 0.02)
        #expect(try ids(30, kinds: [.dumpPoint, .restArea]) == [ID.kept, ID.dumpPoint])
        #expect(try ids(100, groups: [.overnight]) == [ID.namedCamp, ID.labelled, ID.unknownKind, ID.caravanPark])
        #expect(try ids(100, kinds: ["hilltop_hut", .publicToilet], groups: [.overnight]) == [ID.unknownKind])
        #expect(try ids(100, limit: 2).count == 2)
        #expect(try ids(limit: 0).isEmpty)
        #expect(try ids(kinds: []).isEmpty)
        #expect(try ids(groups: []).isEmpty)
        // 25 km unless told otherwise.
        #expect(try ids().contains(ID.dumpPoint))
        #expect(try !ids().contains(ID.caravanPark))
        #expect(try places.near(latitude: -25, longitude: 140, radiusKm: 3000).count == 8)
        #expect(try places.near(latitude: -35, longitude: 149, radiusKm: 1e9).count == 8)
    }

    @Test func leavesOutClosedPlacesUnlessAskedForThem() async throws {
        let status = [ID.namedCamp: "closed", ID.labelled: "reported_closed", ID.toilet: "temporarily_closed"]
        var records = try fixturePlaces()
        for i in records.indices { if let status = status[records[i]["id"] as! String] { records[i]["status"] = status } }
        let places = try await Opened(Edits(places: records)).places
        let shown = [ID.labelled, ID.toilet, ID.unknownKind]
        func near(limit: Int = 50, includeClosed: Bool) throws -> [String] {
            try places.near(latitude: -35, longitude: 149, radiusKm: 5, limit: limit, includeClosed: includeClosed).map(\.place.id)
        }
        #expect(try places.near(latitude: -35, longitude: 149, radiusKm: 5).map(\.place.id) == shown)
        #expect(try near(limit: 1, includeClosed: false) == [ID.labelled])
        #expect(try near(includeClosed: true) == [ID.namedCamp] + shown)
        #expect(try near(limit: 1, includeClosed: true) == [ID.namedCamp])
        #expect(try places.get(ID.namedCamp)?.status == .closed)
        #expect(try places.resolveID(ID.namedCamp) == ID.namedCamp)
        #expect(try places.count() == 8)
        #expect(try places.all().count == 8)
    }

    @Test func leavesOutAPlaceWhoseRecordCannotBeRead() async throws {
        var records = try fixturePlaces()
        records[0]["facts"] = nil
        let places = try await Opened(Edits(places: records)).places
        #expect(try places.near(latitude: -35, longitude: 149, radiusKm: 5, limit: 1).map(\.place.id) == [ID.labelled])
        #expect(try places.all().count == 7)
        #expect(throws: PlacesError.self) { try places.get(ID.namedCamp) }
    }

    @Test func readsPastRowsThatAreDamaged() async throws {
        let first = try await Opened()
        let file = first.folder.url.appendingPathComponent(try first.folder.named())
        try makeDatabase(file, ["UPDATE places SET id = CAST(x'6fff' AS TEXT) WHERE id = '\(ID.farAway)'", "UPDATE places SET record = CAST(record AS BLOB) WHERE id = '\(ID.toilet)'"])
        #expect(try first.places.all().count == 7)
        #expect(try first.places.near(latitude: -35, longitude: 149, radiusKm: 5000).count == 6)
        // The place is there, so nil, which says it was removed, would be wrong.
        #expect(throws: PlacesError.self) { try first.places.get(ID.toilet) }
        #expect(try first.places.resolveID(ID.toilet) == ID.toilet)
    }

    @Test func refusesAPointThatIsNotOnTheEarth() async throws {
        let places = try await Opened().places
        #expect(throws: PlacesError.self) { try places.near(latitude: 91, longitude: 0) }
        #expect(throws: PlacesError.self) { try places.near(latitude: 0, longitude: .nan) }
        #expect(throws: PlacesError.self) { try places.near(latitude: 0, longitude: 0, radiusKm: -1) }
        #expect(throws: PlacesError.self) { try places.near(latitude: 0, longitude: 0, radiusKm: .infinity) }
        #expect(throws: PlacesError.self) { try places.near(latitude: 0, longitude: 0, limit: -1) }
    }

    @Test func findsWhatABruteForceSearchFindsNearThePolesAndAcrossLongitude180() async throws {
        var seed = 7
        func random() -> Double {
            seed = (seed * 1_103_515_245 + 12345) % 2_147_483_648
            return Double(seed) / 2_147_483_648
        }
        let template = try fixturePlaces()[0]
        func place(_ id: String, _ lat: Double, _ lon: Double) -> JSONObject {
            template.merging(["id": id, "location": ["lat": lat, "lon": lon]]) { $1 }
        }
        var records = (0..<400).map { i in
            let lat = i % 4 == 0 ? 85 + random() * 5 : i % 4 == 1 ? -90 + random() * 5 : -90 + random() * 180
            let lon = i % 3 == 0 ? 179 + random() * 2 - (random() < 0.5 ? 360 : 0) : -180 + random() * 360
            return place("ocdb_01J\(padded(i, 23))", lat, max(-180, min(180, lon)))
        }
        records += [place("east", -16.5, 180), place("west", -16.5, -180), place("pole", 90, 0)]
        let places = try await Opened(Edits(places: records)).places
        let all = try places.all()
        #expect(all.count == 403)
        var points: [(Double, Double, Double)] = [(-16.5, 179.99, 5), (-16.5, -179.99, 5), (90, 0, 300), (-90, 45, 500), (89.9, 179.9, 50), (0, 0, 20000), (0, 180, 2000), (0, -180, 2000), (0, 0, 0)]
        for i in 0..<200 { points.append((-90 + random() * 180, -180 + random() * 360, [10, 200, 1500, 6000][i % 4])) }
        for (lat, lon, radius) in points {
            let expected = all.filter { Geometry.distanceKm(lat, lon, $0.location.lat, $0.location.lon) <= radius }.map(\.id).sorted()
            let found = try places.near(latitude: lat, longitude: lon, radiusKm: radius, limit: 1000)
            #expect(found.map(\.place.id).sorted() == expected, "\(radius) km of \(lat), \(lon)")
            #expect(found.map(\.distanceKm) == found.map(\.distanceKm).sorted())
        }
        #expect(try places.near(latitude: -16.5, longitude: 179.99, radiusKm: 5).map(\.place.id) == ["east", "west"])
    }

    @Test func showsTheNameElseTheLabelElseTheKind() async throws {
        let places = try await Opened().places
        func name(_ id: String) throws -> DisplayName? { try places.get(id)?.displayName }
        #expect(try name(ID.namedCamp) == DisplayName(text: "Wattle Flat Camp", source: .name))
        #expect(try name(ID.labelled) == DisplayName(text: "Campground by Example Creek", source: .label))
        #expect(try name(ID.toilet) == DisplayName(text: "Public toilet", source: .kind))
        #expect(try name(ID.unknownKind) == DisplayName(text: "Hilltop hut", source: .kind))
        #expect(Kind.freeCamp.label == "Free camp")
        #expect(Kind.freeCamp.group == .overnight)
        #expect(Kind("hilltop_hut").group == nil)
        #expect(Kind.all.contains(.dumpPoint))
    }

    @Test func readsThePartsOfARecord() async throws {
        let places = try await Opened().places
        let camp = try #require(try places.get(ID.namedCamp))
        #expect(camp.facts.toilets == true)
        #expect(camp.facts.pets == .yes)
        #expect(camp.facts.showers == nil)
        #expect(camp.factSources["toilets"] == .osm)
        #expect(camp.osm?.type == .node)
        #expect(camp.osm?.id == 1001)
        #expect(try places.get(ID.labelled)?.facts.nearestWaterway?.distanceM == 40)
        #expect(try places.get(ID.toilet)?.factRules["toilets"] == "kind:public_toilet")
        #expect(try places.get(ID.caravanPark)?.rating?.mean == 4.5)
        #expect(try places.get(ID.kept)?.mergedOSM.first?.id == 2000)
    }

    @Test func keepsWhatItDoesNotKnow() async throws {
        let place = try #require(try await Opened().places.get(ID.unknownKind))
        #expect(place.kind == "hilltop_hut")
        #expect(place.factSources["future_fact"] == "a_new_source")
        #expect(place.osm == nil)
        #expect(place.standing == .shown)
        let record = try object(place.record)
        #expect((record["future_field"] as? JSONObject)?["anything"] as? Int == 1)
        #expect((record["facts"] as? JSONObject)?["future_fact"] as? String == "yes")
    }

    @Test func readsAPlaceWithOddFactsLosingOnlyThose() throws {
        func place(_ facts: String) throws -> Place {
            try Place(record: Data(#"{"id":"x","kind":"free_camp","group":"overnight","location":{"lat":1,"lon":2},"status":"open","updated":"2026-11-01T00:00:00Z","rating":"odd","facts":\#(facts)}"#.utf8))
        }
        let odd = try place(#"{"toilets":"sometimes","fee":"donation","caravans":"on_tuesdays","pets":7,"showers":true,"fuels":["diesel","hydrogen"],"nearest_beach":{"name":"no distance"}}"#)
        #expect(odd.facts.toilets == nil)
        #expect(odd.facts.fee == .donation)
        #expect(odd.facts.caravans == .other("on_tuesdays"))
        #expect(odd.facts.pets == nil)
        #expect(odd.facts.showers == true)
        #expect(odd.facts.fuels == [.diesel, "hydrogen"])
        #expect(odd.facts.nearestBeach == nil)
        #expect(odd.rating == nil)
        #expect(try place(#"{"fee":false}"#).facts.fee == .no)
        #expect(throws: PlacesError.self) { try Place(record: Data(#"{"id":"x"}"#.utf8)) }
    }
}
