import Foundation
import Testing

@testable import OpenCampingDBPlaces

private func ownData(_ json: Any) throws -> OwnData {
    try JSONDecoder().decode(OwnData.self, from: JSONSerialization.data(withJSONObject: json))
}

private let route = [Location(lat: -35.5, lon: 149), Location(lat: -34.9, lon: 149)]

/// What each call answers, as the shared cases have it.
private func answers(_ places: Places) throws -> [String: [String]] {
    let counts = try places.counts(of: [.toilets, .showers], groups: [.overnight], where: Where(has: [.toilets]))
    let search = try places.countSearch("wattle", where: Where(cost: .free))
    return [
        "list": try places.list().map(\.id),
        "closed": try places.list(includeClosed: true).map(\.id),
        "near": try places.near(latitude: -35, longitude: 149, radiusKm: 100).map(\.place.id),
        "along": try places.along(route, withinKm: 10).map(\.place.id),
        "search": try places.search("wattle").map(\.place.id),
        "free": try places.list(groups: [.overnight], where: Where(cost: .free)).map(\.id),
        "victoria": try places.list(where: Where(states: ["VIC", "QLD"])).map(\.id),
        "count": [counts.total, counts.unknown, counts.byFact[.toilets]!.yes, counts.byFact[.showers]!.unknown].map(String.init),
        "countSearch": [search.total, search.hidden].map(String.init),
        "size": [String(try places.count())],
    ]
}

/// Lists within one another.
private func nested(_ depth: Int) -> JSONValue { (0..<depth).reduce(.array([])) { value, i in i == 0 ? value : .array([value]) } }

/// A place's record less `updated`, which an own place has from when it was laid.
private func record(_ place: Place?) throws -> [String: JSONValue]? {
    guard let place else { return nil }
    var fields = try JSONDecoder().decode([String: JSONValue].self, from: place.record)
    fields["updated"] = nil
    return fields
}

private func release() throws -> Edits {
    let fixture = try object(fixture("own.json"))
    return Edits(places: fixture["places"] as? [JSONObject], merged: fixture["merged"] as? [JSONObject])
}

@Suite struct OwnTests {
    /// The cases are the same in the JavaScript and Kotlin packages.
    @Test func answersWithTheAppsOwnDataFromEveryCall() async throws {
        let places = try await Opened(release()).places
        let states = Dictionary(uniqueKeysWithValues: try #require(release().places).map { ($0["id"] as! String, $0["state"] as! String) })
        let before = try answers(places)
        let cases = try #require(try object(fixture("own.json"))["cases"] as? [JSONObject])
        #expect(cases.count > 25)
        for one in cases {
            let name = Comment(rawValue: one["name"] as! String)
            let want = one["want"] as! JSONObject
            try places.setOwn(ownData(one["own"]!))
            for (call, answer) in try answers(places) {
                let expected = want[call].map { ($0 as? [Any] ?? [$0]).map { "\($0)" } }
                #expect(answer == expected, "\(name): \(call)")
            }
            for (id, got) in want["got"] as! [String: JSONObject] {
                #expect(try places.resolveID(id) == got["id"] as? String, "\(name): \(id)")
                #expect(try places.released(id)?.id == got["released"] as? String, "\(name): \(id)")
                let expected = (got["record"] as? JSONObject).map { try? JSONDecoder().decode([String: JSONValue].self, from: JSONSerialization.data(withJSONObject: $0)) }
                #expect(try record(places.get(id)) == expected?.map { $0.filter { $0.key != "updated" } }, "\(name): \(id)")
            }

            // As a release that holds the same places answers.
            let all = try places.all()
            #expect(all.map(\.id) == want["closed"] as? [String], "\(name)")
            let same = try await Opened(Edits(places: all.map { try object($0.record).merging(states[$0.id].map { ["state": $0] } ?? [:]) { kept, _ in kept } }, merged: [])).places
            for filters in [Where(), Where(has: [.toilets], includeUnknown: [.has]), Where(notIDs: ["ocdb_1", "local_1"])] {
                for includeClosed in [false, true] {
                    let bounds = Bounds(south: -35.15, west: 148, north: -34, east: 150)
                    #expect(try places.list(bounds: bounds, where: filters, includeClosed: includeClosed) == same.list(bounds: bounds, where: filters, includeClosed: includeClosed), "\(name)")
                    #expect(try places.counts(of: [.toilets], where: filters, includeClosed: includeClosed) == same.counts(of: [.toilets], where: filters, includeClosed: includeClosed), "\(name)")
                    #expect(
                        try places.near(latitude: -35, longitude: 149, where: filters, limit: 2, includeClosed: includeClosed).map(\.place.id)
                            == same.near(latitude: -35, longitude: 149, where: filters, limit: 2, includeClosed: includeClosed).map(\.place.id), "\(name)")
                    #expect(
                        try places.along(route, where: filters, limit: 2, includeClosed: includeClosed).map(\.place.id)
                            == same.along(route, where: filters, limit: 2, includeClosed: includeClosed).map(\.place.id), "\(name)")
                    #expect(
                        try places.search("wattle", bounds: bounds, where: filters, limit: 2, includeClosed: includeClosed).map(\.place.id)
                            == same.search("wattle", bounds: bounds, where: filters, limit: 2, includeClosed: includeClosed).map(\.place.id), "\(name)")
                    #expect(try places.countSearch("wattle", where: filters, includeClosed: includeClosed) == same.countSearch("wattle", where: filters, includeClosed: includeClosed), "\(name)")
                }
            }
        }
        try places.setOwn(OwnData())
        #expect(try answers(places) == before)
    }

    @Test func refusesWhatIsNotRightAndKeepsWhatWasLaidBefore() async throws {
        let first = try await Opened(release())
        try first.places.setOwn(OwnData(edits: [PlaceEdit(id: "ocdb_1", isHidden: true)]))
        for bad in try #require(try object(fixture("own.json"))["bad"] as? [JSONObject]) {
            #expect(throws: (any Error).self, "\(bad)") { try first.places.setOwn(ownData(bad)) }
        }
        for text in [
            #"{"place":[]}"#, #"{"places":[null]}"#, #"{"edits":[{"id":"a","name":"b"}]}"#, #"{"edits":[{"id":"a","isHidden":true}]}"#, #"{"edits":[{"id":"a","hidden":1}]}"#, #"{"links":{"a":1}}"#,
            #"{"edits":[{"id":"a","changes":{"x":"# + String(repeating: "[", count: 400) + String(repeating: "]", count: 400) + "}}]}",
        ] {
            #expect(throws: DecodingError.self, "\(text)") { try JSONDecoder().decode(OwnData.self, from: Data(text.utf8)) }
        }
        let here = Location(lat: 0, lon: 0)
        for bad in [
            OwnData(places: [OwnPlace(id: "a", kind: .freeCamp, location: Location(lat: .nan, lon: 0))]),
            OwnData(places: [OwnPlace(id: "a", kind: .freeCamp, location: here, facts: ["fee": .number(.infinity)])]),
            OwnData(places: [OwnPlace(id: "a", kind: .freeCamp, location: here, fields: ["name": "A"])]),
            OwnData(edits: [PlaceEdit(id: "a", changes: ["facts": nil])]),
            OwnData(edits: [PlaceEdit(id: "a", changes: ["x": nested(5000)])]),
        ] {
            #expect(throws: PlacesError.self, "\(bad)") { try first.places.setOwn(bad) }
            await #expect(throws: PlacesError.self) { try await launch(first.folder, first.server, own: bad) }
        }
        #expect(try first.places.get("ocdb_1") == nil)
    }

    @Test func takesValuesAsDeepAsTheLimitAndAnyText() async throws {
        let places = try await Opened(release()).places
        let odd = "\"\\/\u{0}\u{1f}\n\u{2028}é🏕\u{fffe}"
        let facts: [String: JSONValue] = ["deep": nested(63), odd: .string(odd), "numbers": [1, -2.5, 1e-7, 1e300, 9_007_199_254_740_991], "flags": [true, false, nil, [:]]]
        try places.setOwn(OwnData(edits: [PlaceEdit(id: "ocdb_1", changes: ["facts": .object(facts)])]))
        guard case .object(let got) = try record(places.get("ocdb_1"))?["facts"] else { throw PlacesError.unreadable("no facts") }
        #expect(got.filter { facts[$0.key] != nil } == facts)
    }

    @Test func putsPlacesWithTheSameWordsInTheOrderOfTheirIDs() async throws {
        let camp = try #require(release().places)[0]
        let named = ["b", "d", "f"].map { camp.merging(["id": $0]) { $1 } }
        let places = try await Opened(Edits(places: named, merged: [])).places
        try places.setOwn(OwnData(places: ["a", "c", "e", "g"].map { OwnPlace(id: $0, kind: .freeCamp, location: Location(lat: -35, lon: 149), name: "Wattle Flat") }))
        #expect(try places.search("wattle").map(\.place.id) == ["a", "b", "c", "d", "e", "f", "g"])
        #expect(try places.near(latitude: -35, longitude: 149).map(\.place.id) == ["a", "b", "c", "d", "e", "f", "g"])
    }

    @Test func laysTheSameDataOverEachReleaseSwappedIn() async throws {
        let edits = try release()
        let first = try await Opened(edits)
        let mine = OwnPlace(id: "ocdb_7", kind: .freeCamp, location: Location(lat: -35, lon: 149), name: "Mine")
        try first.places.setOwn(OwnData(places: [mine], edits: [PlaceEdit(id: "ocdb_7", changes: ["facts": ["showers": true]])]))
        #expect(try first.places.get("ocdb_7")?.name == "Mine")
        let taken = try #require(edits.places)[0].merging(["id": "ocdb_7", "name": "Taken in"]) { $1 }
        try first.server.publish(TestRelease(Edits(n: 2, places: edits.places! + [taken], merged: edits.merged)))
        #expect(await first.places.update().status == .updated)
        #expect(try first.places.get("ocdb_7")?.name == "Taken in")
        #expect(try first.places.get("ocdb_7")?.facts.showers == true)
        #expect(try first.places.released("ocdb_7")?.facts.showers == nil)
        #expect(try first.places.count() == 5)
    }

    @Test func survivesBeingWrittenDownByTheApp() throws {
        let own = OwnData(
            places: [OwnPlace(id: "local_1", kind: .freeCamp, location: Location(lat: -35.1, lon: 149.2), name: "Flat", facts: ["fee": 2.5, "toilets": true, "notes": ["a", 1, nil]])],
            edits: [PlaceEdit(id: "ocdb_1", isHidden: false, changes: ["name": nil])], links: ["a": "b"])
        #expect(try JSONDecoder().decode(OwnData.self, from: JSONEncoder().encode(own)) == own)
        #expect(try JSONDecoder().decode(OwnData.self, from: Data("{}".utf8)) == OwnData())
    }

    @Test func isReadAndLaidFromManyThreads() async throws {
        let places = try await Opened(release()).places
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<200 {
                group.addTask {
                    if i % 5 == 0 { try places.setOwn(OwnData(edits: [PlaceEdit(id: i % 2 == 0 ? "ocdb_1" : "ocdb_3", isHidden: true)])) }
                    let ids = try places.search("wattle").map(\.place.id)
                    #expect(ids.count == 3 || ids.count == 2, "\(ids)")
                }
            }
            try await group.waitForAll()
        }
    }
}

@Suite struct HoldTests {
    /// Release n has n places more than release 1 less one.
    private static func edits(_ n: Int) throws -> Edits {
        let camp = try fixturePlaces()[0]
        return Edits(n: n, places: try fixturePlaces() + (0..<(n - 1)).map { i in camp.merging(["id": "ocdb_extra\(i)"]) { $1 } })
    }
    private static let size = 8

    @Test func keepsANewReleaseWaitingUntilItIsSwappedIn() async throws {
        let first = try await Opened(Self.edits(1), holds: true)
        let places = first.places
        #expect(places.waitingVersion == nil)
        #expect(!places.swapIn())
        #expect(await places.update() == UpdateResult(.upToDate, dataVersion: dataVersion(1)))
        try first.server.publish(TestRelease(Self.edits(2)))
        #expect(await places.update() == UpdateResult(.ready, dataVersion: dataVersion(1), waitingVersion: dataVersion(2), stored: true))
        #expect(try places.count() == Self.size)
        #expect(places.waitingVersion == dataVersion(2))
        first.server.forgetRequests()
        #expect(await places.update() == UpdateResult(.ready, dataVersion: dataVersion(1), waitingVersion: dataVersion(2)))
        #expect(first.server.requests == [manifestURL.absoluteString])
        #expect(first.folder.databases.count == 2)
        #expect(places.swapIn())
        #expect(!places.swapIn())
        #expect(try places.count() == Self.size + 1)
        #expect(places.dataVersion == dataVersion(2))
        try await eventually { first.folder.databases.count == 1 }
        #expect(await places.update() == UpdateResult(.upToDate, dataVersion: dataVersion(2)))
    }

    @Test func putsANewerReleaseInThePlaceOfTheOneThatWaits() async throws {
        let first = try await Opened(Self.edits(1), holds: true)
        for n in [2, 3] {
            try first.server.publish(TestRelease(Self.edits(n)))
            #expect(await first.places.update().waitingVersion == dataVersion(n))
            #expect(try first.places.count() == Self.size)
        }
        try await eventually { first.folder.databases.count == 2 }
        // One older than the one that waits is not taken, though newer than the one open.
        try first.server.publish(TestRelease(Self.edits(2)))
        #expect(await first.places.update() == UpdateResult(.olderRelease, dataVersion: dataVersion(1), waitingVersion: dataVersion(3)))
        first.server.setOffline(true)
        #expect(await first.places.update().waitingVersion == dataVersion(3))
        // The next launch opens the newest, swapped in or not.
        #expect(try await launch(first.folder, first.server, holds: true).places.dataVersion == dataVersion(3))
        #expect(first.places.swapIn())
        #expect(try first.places.count() == Self.size + 2)
    }

    @Test func appliesChangesetsToTheReleaseThatWaits() async throws {
        let first = try await Opened(Self.edits(1), holds: true)
        var previous = first.release
        for n in [2, 3] {
            var edits = try Self.edits(n)
            edits.from = [previous]
            previous = try first.server.publish(TestRelease(edits))
            #expect(await first.places.update().status == .ready)
        }
        #expect(first.store.applied.value == [1, 1])
        #expect(first.places.swapIn())
        #expect(try first.places.count() == Self.size + 2)
    }

    @Test func storesOneThatWaitsOnALaterCheck() async throws {
        let first = try await Opened(Self.edits(1), holds: true)
        first.store.failsPointer = true
        for n in [2, 3] {
            try first.server.publish(TestRelease(Self.edits(n)))
            let result = await first.places.update()
            #expect(result.status == .ready && result.stored == false && result.waitingVersion == dataVersion(n))
        }
        #expect(first.places.swapIn())
        // The one the pointer names, though nothing reads it, and the open one.
        try await eventually { first.folder.databases.count == 2 }
        first.server.setOffline(true)
        first.server.forgetRequests()
        first.store.failsPointer = false
        #expect(await first.places.update(knownDataVersion: dataVersion(3)).status == .upToDate)
        #expect(first.server.requests.isEmpty)
        try await eventually { first.folder.databases.count == 1 }
        #expect(try await launch(first.folder, first.server).places.dataVersion == dataVersion(3))
    }

    @Test func removesEveryFileItKeptWhileThePointerCouldNotBeWrittenOrRead() async throws {
        let first = try await Opened()
        first.store.failsPointer = true
        first.store.failsPointerRead = true
        for n in [2, 3, 4] {
            try first.server.publish(TestRelease(Edits(n: n)))
            #expect(await first.places.update().stored == false)
        }
        first.store.failsPointer = false
        first.store.failsPointerRead = false
        try first.server.publish(TestRelease(Edits(n: 5)))
        #expect(await first.places.update().stored == true)
        try await eventually { first.folder.databases.count == 1 }
    }

    @Test func asksForNothingWhenTheAppNamesTheNewestReleaseItHas() async throws {
        let first = try await Opened(Self.edits(1), holds: true)
        #expect(await first.places.update(knownDataVersion: dataVersion(1)) == UpdateResult(.upToDate, dataVersion: dataVersion(1)))
        #expect(first.server.requests.isEmpty)
        try first.server.publish(TestRelease(Self.edits(2)))
        #expect(await first.places.update(knownDataVersion: dataVersion(2)).status == .ready)
        first.server.forgetRequests()
        #expect(await first.places.update(knownDataVersion: dataVersion(2)).status == .ready)
        #expect(first.server.requests.isEmpty)
        // The open one is no longer the newest there is.
        #expect(await first.places.update(knownDataVersion: dataVersion(1)).status == .ready)
        #expect(first.server.requests == [manifestURL.absoluteString])
    }

    @Test func opensTheFirstDownloadAtOnce() async throws {
        let server = Server()
        try server.publish(TestRelease())
        let places = try await launch(TemporaryFolder(), server, holds: true).places
        #expect(places.lastUpdate?.status == .updated)
        #expect(places.waitingVersion == nil)
    }
}
