import Foundation
import MapKit

/// `PlaceGeocoding` on `MKGeocodingRequest` (iOS 26; `CLGeocoder` is
/// deprecated there).
public struct MapKitGeocoder: PlaceGeocoding {
    /// Matches kept; the UI shows at most this many to pick from.
    public static let maxMatches = 5

    public init() {}

    public func resolve(_ text: String) async throws -> [ResolvedOrigin] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return try await Self.run(trimmed)
    }

    @MainActor
    private static func run(_ text: String) async throws -> [ResolvedOrigin] {
        guard let request = MKGeocodingRequest(addressString: text) else { return [] }
        let items: [MKMapItem]
        do {
            items = try await request.mapItems
        } catch {
            if let failure = MapKitErrors.failure(for: error) { throw failure }
            return []
        }
        var seen = Set<GeoPoint>()
        var origins: [ResolvedOrigin] = []
        for item in items {
            let coordinate = item.location.coordinate
            let point = GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude)
            guard point.isValid, seen.insert(point.rounded(toPlaces: 4)).inserted else { continue }
            let label = item.address?.shortAddress ?? item.name ?? item.address?.fullAddress ?? text
            origins.append(ResolvedOrigin(point: point, kind: .typed, label: label))
            if origins.count == maxMatches { break }
        }
        return origins
    }
}
