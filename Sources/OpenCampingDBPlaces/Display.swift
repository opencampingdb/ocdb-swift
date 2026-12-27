import Foundation

/// The attribution every screen that shows Open Camping DB data must show. A phone app may show a shorter line where
/// space is tight: see Attribution in the README.
public enum Attribution {
    /// The line to show. Prefer `Places.attribution`, which is the open release's own.
    public static let text = "© OpenStreetMap contributors, Open Camping DB. Addresses: G-NAF and suburb boundaries © Geoscape Australia"
    /// The pages the line should link to.
    public static let links = [
        URL(string: "https://www.openstreetmap.org/copyright")!,
        URL(string: "https://github.com/opencampingdb/data")!,
    ]
}

/// What to show for a place, and where the text came from.
public struct DisplayName: Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        /// The place's own name.
        case name
        /// A description of a place to stay with no name, such as "Campground
        /// by Black Bobs Creek". Show it as a description, never as the
        /// place's name, and never send it in a report as a name.
        case label
        /// The kind's label, for a place with neither.
        case kind
    }

    public let text: String
    public let source: Source
}

extension Place {
    /// The place's name, else its Label, else its kind's label.
    public var displayName: DisplayName { DisplayName(name: name, label: label, kind: kind) }
}

extension DisplayName {
    init(name: String?, label: PlaceLabel?, kind: Kind) {
        if let name, !name.isBlank {
            self.init(text: name, source: .name)
        } else if let label, !label.text.isBlank {
            self.init(text: label.text, source: .label)
        } else {
            self.init(text: kind.label, source: .kind)
        }
    }
}

extension Kind {
    /// Every kind this version of the package knows.
    public static var all: [Kind] { known.keys.sorted().map(Kind.init(rawValue:)) }

    /// The kind's label, such as "Free camp". A kind this package does not know is spelt out from its code.
    public var label: String {
        if let known = Self.known[rawValue] { return known.label }
        let words = rawValue.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// The group a kind is in, or nil for a kind this package does not know. A place's own `group` is always set.
    public var group: PlaceGroup? { Self.known[rawValue]?.group }
}

extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
