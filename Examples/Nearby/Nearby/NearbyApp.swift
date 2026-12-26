import OpenCampingDBPlaces
import SwiftUI

@main
struct NearbyApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        WindowGroup {
            PlacesScreen()
                .environmentObject(model)
                .task { await model.open() }
        }
    }
}

/// Holds the one `Places` the app keeps open.
@MainActor
final class Model: ObservableObject {
    @Published private(set) var found: [NearbyPlace] = []
    @Published private(set) var attribution = Attribution.text
    @Published private(set) var message: String?
    @Published var overnightOnly = true { didSet { search() } }

    /// Canberra. A real app would ask Core Location.
    private let here = (latitude: -35.28, longitude: 149.13)
    private var places: Places?

    func open() async {
        guard places == nil else { return }
        do {
            places = try await Places.open(bundled: Self.bundled) { [weak self] result in
                // Called on no particular thread each time a check finishes.
                guard result.status == .updated else { return }
                Task { @MainActor in self?.search() }
            }
            search()
        } catch {
            message = error.localizedDescription
        }
    }

    func refresh() async {
        await places?.update()
    }

    private func search() {
        guard let places else { return }
        do {
            found = try places.near(latitude: here.latitude, longitude: here.longitude, radiusKm: 50, groups: overnightOnly ? [.overnight] : nil)
            attribution = places.attribution
        } catch {
            message = error.localizedDescription
        }
    }

    /// The release `swift run ocdb-bundle Examples/Nearby/Nearby/Release` downloaded, when it was run before the build.
    private static var bundled: BundledRelease? {
        guard let manifest = Bundle.main.url(forResource: "manifest", withExtension: "json"),
            let database = Bundle.main.url(forResource: "ocdb.sqlite", withExtension: "gz")
        else { return nil }
        return BundledRelease(manifest: manifest, database: database)
    }
}
