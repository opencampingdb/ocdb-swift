import Foundation
import Testing

@testable import OpenCampingDBPlaces

@Suite struct SearchTests {
    /// The cases are the same in the JavaScript and Kotlin packages.
    @Test func findsAndRanksPlaces() async throws {
        let fixture = try object(fixture("search.json"))
        let places = try await Opened(Edits(places: fixture["places"] as? [JSONObject])).places
        let cases = try #require(fixture["cases"] as? [JSONObject])
        #expect(cases.count > 30)
        for one in cases {
            let text = try #require(one["text"] as? String)
            let near = (one["near"] as? JSONObject).map { Location(lat: ($0["lat"] as! NSNumber).doubleValue, lon: ($0["lon"] as! NSNumber).doubleValue) }
            let found = try places.search(
                text, near: near,
                kinds: (one["kinds"] as? [String]).map { Set($0.map(Kind.init(rawValue:))) },
                groups: (one["groups"] as? [String]).map { Set($0.map(PlaceGroup.init(rawValue:))) },
                limit: one["limit"] as? Int ?? 20, includeClosed: one["includeClosed"] as? Bool ?? false)
            #expect(found.map(\.place.id) == one["ids"] as? [String], "\(text)")
            #expect(found.allSatisfy { ($0.distanceKm == nil) == (near == nil) })
        }
    }

    @Test func searchesTheReleaseThatIsOpen() async throws {
        let opened = try await Opened()
        #expect(try opened.places.search("wattle").map(\.place.id) == [ID.namedCamp])
        var records = try fixturePlaces()
        records[0]["name"] = "Banksia Flat Camp"
        _ = try opened.server.publish(TestRelease(Edits(n: 2, places: records)))
        #expect(await opened.places.update().status == .updated)
        #expect(try opened.places.search("wattle").isEmpty)
        #expect(try opened.places.search("banksia").map(\.place.id) == [ID.namedCamp])
    }

    @Test func aFinalSigmaIsASigma() async throws {
        var records = try fixturePlaces()
        records[0]["name"] = "ΦΩΣ Camp"
        let places = try await Opened(Edits(places: records)).places
        for text in ["φως", "φωσ", "ΦΩΣ", "ΦΩΣ camp"] { #expect(try places.search(text).map(\.place.id) == [ID.namedCamp], "\(text)") }
    }

    @Test func passesOverRecordsThatCannotBeRead() async throws {
        let first = try await Opened()
        let file = first.folder.url.appendingPathComponent(try first.folder.named())
        try makeDatabase(file, [
            "UPDATE places SET record = CAST(record AS BLOB) WHERE id = '\(ID.namedCamp)'",
            "UPDATE places SET record = '{' WHERE id = '\(ID.dumpPoint)'",
            "UPDATE places SET record = '{}' WHERE id = '\(ID.farAway)'",
            "UPDATE places SET record = json_set(record, '$.label', 5, '$.facts.locality', json('[1]')) WHERE id = '\(ID.caravanPark)'",
        ])
        #expect(try first.places.search("camp").map(\.place.id) == [ID.labelled])
        #expect(try first.places.search("riverside").map(\.place.id) == [ID.caravanPark])
    }

    @Test func refusesAPointThatIsNotOnTheEarth() async throws {
        let places = try await Opened().places
        #expect(throws: PlacesError.self) { try places.search("camp", near: Location(lat: 91, lon: 0)) }
        #expect(throws: PlacesError.self) { try places.search("camp", near: Location(lat: 0, lon: .nan)) }
        #expect(throws: PlacesError.self) { try places.search("camp", limit: -1) }
    }

    @Test func manySearchesAtOnceShareOneIndex() async throws {
        let places = try await Opened().places
        try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<20 { group.addTask { try places.search("camp").count } }
            for try await count in group { #expect(count == 3) }
        }
    }
}
