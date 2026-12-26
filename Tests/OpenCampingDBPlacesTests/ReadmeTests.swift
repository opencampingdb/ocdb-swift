import Foundation
import OpenCampingDBPlaces
import Testing

/// The README's code, through the public calls alone. Compiling is the test, so nothing here runs.
private enum Readme {
    static func quickstart() async throws {
        let places = try await Places.open()
        for near in try places.near(latitude: -33.87, longitude: 151.21, radiusKm: 30, groups: [.overnight], limit: 5) {
            print(near.place.displayName.text, near.distanceKm)
        }
        print(places.attribution)
    }

    static func search(_ places: Places) throws {
        let found = try places.search("lake epp", near: Location(lat: -36.9, lon: 144.6))
        print(found)
    }

    @MainActor static func showPlacesAgain() {}

    static func bundled(_ bundled: BundledRelease) async throws {
        _ = try await Places.open(bundled: bundled) { result in
            if result.status == .updated { Task { @MainActor in showPlacesAgain() } }
        }
    }
}

@Test func theREADMEsCodeCompiles() {
    _ = Readme.quickstart
    _ = Readme.search
    _ = Readme.bundled
}
