import Foundation

/// How to order places.
public enum PlaceSort: String, Sendable, Hashable, CaseIterable {
    case bestMatch = "best_match"
    case distance
}

/// The place refinements that change the search. "Another place" does not:
/// it moves through results already fetched (see `PlaceResults.place(after:)`).
public enum PlaceRefinement: Sendable, Hashable, CaseIterable {
    case closer
    case cheaper
    case openNow
}

/// The search filters, as a value the UI keeps and can step back through
/// for undo. Only `init`, `refined` and `without` set them, so every value is in range.
public struct PlaceFilters: Sendable, Hashable {
    /// Search radius in metres, 1–40,000 (the edge function's range).
    public private(set) var radiusMeters: Int
    public private(set) var sort: PlaceSort
    /// 1–4 ($ to $$$$), nil for any price.
    public private(set) var priceMax: Int?
    public private(set) var openNow: Bool
    /// Places to fetch, 1–`maximumLimit`.
    public private(set) var limit: Int

    public static let defaultRadiusMeters = 3_000
    public static let minimumRadiusMeters = 500
    public static let maximumRadiusMeters = 40_000
    public static let defaultLimit = 10
    /// The edge function's `limit` range ends here.
    public static let maximumLimit = 20
    /// `priceMax` runs 1 ($) to this ($$$$).
    public static let maximumPriceLevel = 4

    public static let `default` = PlaceFilters(
        radiusMeters: defaultRadiusMeters, sort: .bestMatch, priceMax: nil, openNow: false, limit: defaultLimit
    )

    public init(radiusMeters: Int, sort: PlaceSort, priceMax: Int?, openNow: Bool, limit: Int) {
        self.radiusMeters = min(max(radiusMeters, 1), Self.maximumRadiusMeters)
        self.sort = sort
        self.priceMax = priceMax.map { min(max($0, 1), Self.maximumPriceLevel) }
        self.openNow = openNow
        self.limit = min(max(limit, 1), Self.maximumLimit)
    }

    /// The refinements these filters ask for: `.cheaper` when there is a
    /// price cap, `.openNow` when set. Not `.closer`, which leaves no mark a
    /// provider could fail to apply: a sort and a radius.
    public var requestedRefinements: Set<PlaceRefinement> {
        var asked = Set<PlaceRefinement>()
        if priceMax != nil { asked.insert(.cheaper) }
        if openNow { asked.insert(.openNow) }
        return asked
    }

    /// One refinement applied.
    ///
    /// - closer: sort by distance and halve the radius, not below
    ///   `minimumRadiusMeters` (and never wider than it was).
    /// - cheaper: one price level under `current`'s price when it has one,
    ///   else one under the present cap; "$$" with no cap and no price.
    /// - openNow: only places open now.
    public func refined(_ refinement: PlaceRefinement, current: Place? = nil) -> PlaceFilters {
        var next = self
        switch refinement {
        case .closer:
            next.sort = .distance
            next.radiusMeters = min(radiusMeters, max(Self.minimumRadiusMeters, radiusMeters / 2))
        case .cheaper:
            let base = current?.priceLevel ?? priceMax ?? (Self.maximumPriceLevel - 1)
            next.priceMax = max(1, min(base - 1, priceMax ?? Self.maximumPriceLevel))
        case .openNow:
            next.openNow = true
        }
        return next
    }

    /// The same filters with one refinement taken off, as if never asked
    /// for: its fields go back to `default`, the rest stay.
    public func without(_ refinement: PlaceRefinement) -> PlaceFilters {
        var next = self
        switch refinement {
        case .closer:
            next.sort = Self.default.sort
            next.radiusMeters = Self.default.radiusMeters
        case .cheaper:
            next.priceMax = Self.default.priceMax
        case .openNow:
            next.openNow = Self.default.openNow
        }
        return next
    }
}
