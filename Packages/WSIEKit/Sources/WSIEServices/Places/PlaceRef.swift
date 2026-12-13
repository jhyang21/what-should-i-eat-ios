import Foundation

// Owner: the data layer (`WSIEData`, branch `data-layer`). Its `PlaceRef`
// is becoming `PlaceRef {source: PlaceSource, id}` with this same open
// `PlaceSource`. When that lands, delete this file and add `WSIEData` to the
// `WSIEServices` dependencies; nothing else changes. Keep the two shapes
// identical until then.

/// Who a place came from. Every result set has exactly one, and the UI picks
/// its badge, rating display and link from it.
///
/// An open set: a new provider declares its own value next to its
/// `RestaurantProvider`, with no edit here, in the coordinator or in the UI
/// states.
public struct PlaceSource: RawRepresentable, Sendable, Hashable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }

    /// Yelp, through the `wsie_nearby` edge function.
    public static let yelp = PlaceSource("yelp")
    /// Apple Maps, through MapKit.
    public static let apple = PlaceSource("apple")
}

/// The only part of a place the app may keep: who it came from and their ID
/// for it (a Yelp business ID or an Apple Maps place ID). Yelp's terms allow
/// storing business IDs; everything else is refetched when needed.
public struct PlaceRef: Sendable, Hashable, Codable {
    public let source: PlaceSource
    public let id: String

    public init(source: PlaceSource, id: String) {
        self.source = source
        self.id = id
    }
}
