import CoreLocation
import Foundation
import MapKit
import WSIEData

/// One Apple Maps search hit as a plain value. MapKit objects never leave
/// the main actor.
public struct LocalSearchHit: Sendable, Hashable {
    public let name: String
    public let coordinate: GeoPoint
    public let address: String?
    public let website: URL?
    /// `MKMapItem.identifier`, when Apple has one.
    public let placeID: String?

    public init(name: String, coordinate: GeoPoint, address: String?, website: URL?, placeID: String?) {
        self.name = name
        self.coordinate = coordinate
        self.address = address
        self.website = website
        self.placeID = placeID
    }
}

/// One text search near a point. Split out so the ladder and mapping logic
/// is tested without MapKit.
public protocol LocalSearching: Sendable {
    /// Hits for `text` around `center`, or `[]` when Apple found nothing.
    /// Throws what MapKit throws, unchanged; `AppleSearchProvider` maps it
    /// (`MapKitErrors`), so a stub can throw MapKit's own errors.
    func search(_ text: String, near center: GeoPoint, radiusMeters: Double) async throws -> [LocalSearchHit]
}

/// Apple Maps results: the fallback when Yelp is down or not set up.
///
/// Apple has no ratings, price levels or opening-hours filter, so its places
/// carry none, and "cheaper" and "open now" come back in
/// `unappliedRefinements`. The ladder is walked here with the rule
/// `wsie_nearby` uses on the server.
public struct AppleSearchProvider: RestaurantProvider {
    public let source = PlaceSource.apple

    private let local: any LocalSearching

    public init(local: any LocalSearching = MapKitLocalSearch()) {
        self.local = local
    }

    /// Apple treats the region as a hint; hits further out than this many
    /// radii are dropped.
    static let radiusSlack = 1.5

    public func search(_ query: ProviderQuery) async throws -> ProviderResult {
        let filters = query.filters
        let threshold = min(SearchTermRules.enoughPlacesPerRung, filters.limit)
        var best: (rung: Int, places: [Place])?

        ladder: for (rung, text) in query.search.appleQueries.enumerated() {
            let hits: [LocalSearchHit]
            do {
                hits = try await local.search(text, near: query.origin, radiusMeters: Double(filters.radiusMeters))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Nil: MapKit's way of saying this rung found nothing.
                guard let failure = MapKitErrors.failure(for: error) else { continue ladder }
                if failure is CancellationError { throw failure }
                // A later rung failing should not throw away places already
                // found; with nothing found, the failure stands.
                if let best, !best.places.isEmpty { break ladder }
                throw failure
            }
            let places = Self.places(from: hits, query: query)
            if places.count > (best?.places.count ?? -1) { best = (rung, places) }
            if places.count >= threshold { break ladder }
        }

        // Apple has no price or opening-hours filter. Diet words go into the
        // search text, which ranks by them but filters nothing, so none of
        // them counts as applied.
        let unapplied = filters.requestedRefinements
        let diet = query.search.qualifiers

        guard let best, !best.places.isEmpty else {
            return ProviderResult(places: [], matchedTerm: nil, rung: nil, attribution: nil,
                                  unappliedRefinements: unapplied, unappliedQualifiers: diet)
        }
        return ProviderResult(
            places: best.places,
            matchedTerm: query.search.ladder[best.rung],
            rung: best.rung,
            attribution: nil,
            unappliedRefinements: unapplied,
            unappliedQualifiers: diet
        )
    }

    static func places(from hits: [LocalSearchHit], query: ProviderQuery) -> [Place] {
        let maxDistance = Double(query.filters.radiusMeters) * radiusSlack
        var seen = Set<String>()
        var places: [Place] = []
        // A blank name (`TextShape.isBlank`) leaves nothing to show.
        for hit in hits where hit.coordinate.isValid && !TextShape.isBlank(hit.name) {
            let distance = query.origin.distance(to: hit.coordinate)
            guard distance <= maxDistance else { continue }
            let found = Self.ref(placeID: hit.placeID, name: hit.name, at: hit.coordinate)
            guard seen.insert(found.ref.id).inserted else { continue }
            places.append(Place(
                ref: found.ref,
                name: hit.name,
                distanceMeters: distance.rounded(),
                coordinate: hit.coordinate,
                address: hit.address,
                link: hit.website,
                hasStableID: found.stable
            ))
        }
        if query.filters.sort == .distance { places = places.sortedByDistance() }
        return Array(places.prefix(query.filters.limit))
    }

    /// The ref for a hit: Apple's place ID, or, when that is missing,
    /// blank (by `PlaceRef`'s rule) or looks synthetic, a synthetic ID.
    /// `stable` is false exactly when `isSynthetic(ref)` is true.
    static func ref(placeID: String?, name: String, at point: GeoPoint) -> (ref: PlaceRef, stable: Bool) {
        if let ref = placeID.flatMap({ try? PlaceRef(source: .apple, id: $0) }), !isSynthetic(ref) {
            return (ref, true)
        }
        // Cannot throw: a synthetic ID starts with `syntheticPrefix`, so it
        // is never blank. `aSyntheticIDIsNeverBlank` holds that.
        return (try! PlaceRef(source: .apple, id: syntheticID(name: name, at: point)), false)
    }

    static let syntheticPrefix = "local:"

    /// An ID for a hit Apple gave none for. Good for telling places apart in
    /// one result list; never saved (`Place.savableRef` is nil).
    static func syntheticID(name: String, at point: GeoPoint) -> String {
        let p = point.rounded(toPlaces: 5)
        return "\(syntheticPrefix)\(name.lowercased())|\(p.latitude),\(p.longitude)"
    }

    /// Whether `ref` holds an ID `syntheticID` made. The one test for a
    /// made-up ID: a lookup has only the ref, not `Place.hasStableID`, and
    /// answers nil for such a ref without asking any provider (`PlaceLookup`).
    static func isSynthetic(_ ref: PlaceRef) -> Bool {
        ref.source == .apple && ref.id.hasPrefix(syntheticPrefix)
    }
}

/// `MKLocalSearch`, restricted to places that serve food.
public struct MapKitLocalSearch: LocalSearching {
    public init() {}

    public func search(_ text: String, near center: GeoPoint, radiusMeters: Double) async throws -> [LocalSearchHit] {
        try await Self.run(text, center: center, radiusMeters: radiusMeters)
    }

    @MainActor
    private static func run(_ text: String, center: GeoPoint, radiusMeters: Double) async throws -> [LocalSearchHit] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude),
            latitudinalMeters: radiusMeters * 2,
            longitudinalMeters: radiusMeters * 2
        )
        request.resultTypes = .pointOfInterest
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.restaurant, .cafe, .bakery, .foodMarket])

        let response = try await MKLocalSearch(request: request).start()
        return response.mapItems.compactMap { item -> LocalSearchHit? in
            // `places(from:query:)` drops a blank name.
            guard let name = item.name else { return nil }
            let coordinate = item.location.coordinate
            return LocalSearchHit(
                name: name,
                coordinate: GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude),
                address: item.address?.shortAddress ?? item.address?.fullAddress,
                website: item.url,
                placeID: item.identifier?.rawValue
            )
        }
    }
}

enum MapKitErrors {
    /// The failure a MapKit error stands for, or nil for "found nothing"
    /// (MapKit reports an empty search as `placemarkNotFound`).
    ///
    /// MapKit wraps a network failure in an `MKError` with the `URLError`
    /// under `NSUnderlyingErrorKey`; that one decides, so no network means
    /// `.offline`, not an Apple outage.
    static func failure(for error: any Error) -> (any Error)? {
        if let failure = error as? ProviderFailure { return failure }
        if let network = networkFailure(in: error) { return network.providerError }
        if let mapKit = error as? MKError {
            switch mapKit.code {
            case .placemarkNotFound:
                return nil
            case .loadingThrottled:
                return ProviderFailure.rateLimited
            default:
                return ProviderFailure.unavailable
            }
        }
        // `networkFailure(in:)` found no network failure in `error`.
        return ProviderFailure.unavailable
    }

    /// An offline, timeout or cancelled failure in `error` or the error
    /// directly under it.
    private static func networkFailure(in error: any Error) -> NetworkFailureKind? {
        let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? any Error
        return [error, underlying].compactMap { $0 }.map(NetworkFailureKind.init).first { $0 != .other }
    }
}
