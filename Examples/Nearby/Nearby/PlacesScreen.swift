import OpenCampingDBPlaces
import SwiftUI

struct PlacesScreen: View {
    @EnvironmentObject private var model: Model

    var body: some View {
        NavigationStack {
            List(model.found, id: \.place.id) { near in
                NavigationLink(value: near.place) {
                    VStack(alignment: .leading) {
                        PlaceTitle(place: near.place)
                        Text("\(near.place.kind.label), \(near.distanceKm.formatted(.number.precision(.fractionLength(1)))) km")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .overlay { if let message = model.message { Text(message).padding() } else if model.found.isEmpty { ProgressView() } }
            .refreshable { await model.refresh() }
            .navigationTitle("Near Canberra")
            .navigationDestination(for: Place.self) { PlaceScreen(place: $0) }
            .toolbar { Toggle("Places to stay", isOn: $model.overnightOnly) }
            .safeAreaInset(edge: .bottom) { AttributionLine() }
        }
    }
}

/// A place's name, or a description in italics for one that has no name.
struct PlaceTitle: View {
    let place: Place

    var body: some View {
        let name = place.displayName
        Text(name.text).italic(name.source != .name)
    }
}

struct PlaceScreen: View {
    let place: Place

    var body: some View {
        List {
            Section { PlaceTitle(place: place).font(.title2) }
            // A fact that is missing is not known, so it is left out rather than shown as "no".
            Section("Facts") {
                fact("Toilets", place.facts.toilets, "toilets")
                fact("Showers", place.facts.showers, "showers")
                fact("Drinking water", place.facts.drinkingWater, "drinking_water")
                fact("Power", place.facts.power, "power")
            }
        }
        .safeAreaInset(edge: .bottom) { AttributionLine() }
    }

    @ViewBuilder private func fact(_ title: String, _ value: Bool?, _ key: String) -> some View {
        if let value {
            // A fact set by a rule is what is usual for the kind of place, not something anyone reported.
            LabeledContent(title, value: place.factSources[key] == .rule ? (value ? "Usually" : "Usually not") : (value ? "Yes" : "No"))
        }
    }
}

/// The line every screen that shows the data must show. In a phone app, a map or a list may show a shorter line where
/// space is tight, if tapping it opens a credits screen: see Attribution in the package's README.
struct AttributionLine: View {
    @EnvironmentObject private var model: Model

    var body: some View {
        VStack(spacing: 2) {
            Text(model.attribution)
            HStack {
                Link("OpenStreetMap", destination: Attribution.links[0])
                Link("Open Camping DB", destination: Attribution.links[1])
            }
        }
            .font(.caption2)
            .padding(6)
            .frame(maxWidth: .infinity)
            .background(.bar)
    }
}
