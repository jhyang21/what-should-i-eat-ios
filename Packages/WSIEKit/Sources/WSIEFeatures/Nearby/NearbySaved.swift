import WSIEServices

/// What Nearby hands the shell to keep across a relaunch (docs/app-spec.md,
/// 2.5, "Nearby's slot"): its filters and the origin the person chose.
///
/// Never a `Place`, coordinates or any provider content: Yelp content may
/// not be stored. The typed origin is the person's own text; it stays on
/// the phone and never goes into telemetry. `NearbySavedTests` pins the
/// encoded form.
nonisolated struct NearbySaved: Codable, Equatable, Sendable {
    /// Bump on any change to the coded fields, so a slot saved by another
    /// build is dropped, not misread (`NearbySlot`).
    static let version = 1

    /// nil: the current location. Else the place text the person typed.
    var typedOrigin: String?
    var radiusMeters: Int
    /// `PlaceSort.rawValue`.
    var sort: String
    var priceMax: Int?
    var openNow: Bool
    var limit: Int

    init(typedOrigin: String?, filters: PlaceFilters = .default) {
        self.typedOrigin = typedOrigin
        radiusMeters = filters.radiusMeters
        sort = filters.sort.rawValue
        priceMax = filters.priceMax
        openNow = filters.openNow
        limit = filters.limit
    }

    /// Where to search from: the typed place, or the current location.
    var origin: OriginRequest {
        typedOrigin.map { .typed($0) } ?? .currentLocation
    }

    /// The filters, back in range (`PlaceFilters.init` clamps them). A sort
    /// this build does not know is the default sort.
    var filters: PlaceFilters {
        PlaceFilters(
            radiusMeters: radiusMeters, sort: PlaceSort(rawValue: sort) ?? PlaceFilters.default.sort,
            priceMax: priceMax, openNow: openNow, limit: limit)
    }
}
