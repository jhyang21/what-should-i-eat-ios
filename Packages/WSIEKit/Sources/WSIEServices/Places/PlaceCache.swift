import Foundation
import WSIEData

/// Recent search results, in memory only, so "back" and a repeated search do
/// not cost another Yelp call.
///
/// Yelp's terms forbid keeping its content past 24 hours, so no lifetime can
/// be set above `maximumLifetime`, and nothing here ever touches disk. A
/// relaunch starts empty. Ages are measured on an `ElapsedClock`, so moving
/// the phone's clock back cannot keep an entry alive.
public actor PlaceCache {
    /// Yelp's limit. A hard ceiling, not a default.
    public static let maximumLifetime: TimeInterval = 24 * 60 * 60
    /// Places open and close and people move; a quarter hour keeps a session
    /// snappy without showing stale "open now" answers for long.
    public static let defaultLifetime: TimeInterval = 15 * 60
    /// Searches kept at once; the oldest goes first.
    public static let capacity = 32

    struct Key: Hashable {
        let search: DishSearch
        /// Rounded to 3 places (about 110 m): a step across the room is
        /// the same search.
        let origin: GeoPoint
        let filters: PlaceFilters
        let source: PlaceSource

        init(query: ProviderQuery, source: PlaceSource) {
            search = query.search
            origin = query.origin.rounded(toPlaces: 3)
            filters = query.filters
            self.source = source
        }
    }

    private struct Entry {
        let result: ProviderResult
        /// The exact point the result's distances were measured from.
        let origin: GeoPoint
        let storedAt: TimeInterval
    }

    public nonisolated let lifetime: TimeInterval
    private let clock: any ElapsedClock
    private var entries: [Key: Entry] = [:]

    /// - Parameter lifetime: clamped to 0…`maximumLifetime`.
    public init(lifetime: TimeInterval = PlaceCache.defaultLifetime, clock: any ElapsedClock = SystemElapsedClock()) {
        self.lifetime = min(max(lifetime, 0), Self.maximumLifetime)
        self.clock = clock
    }

    /// The fresh answer `source` gave for this search, with every distance
    /// measured from `query.origin`. Nil when there is none, or when a place
    /// has a distance but no point to measure it again from.
    func result(for query: ProviderQuery, source: PlaceSource) -> ProviderResult? {
        dropExpired(now: clock.elapsed())
        guard let entry = entries[Key(query: query, source: source)] else { return nil }
        guard entry.origin != query.origin else { return entry.result }

        var result = entry.result
        var places: [Place] = []
        for place in result.places {
            guard let moved = place.measured(from: query.origin) else { return nil }
            places.append(moved)
        }
        result.places = query.filters.sort == .distance ? places.sortedByDistance() : places
        return result
    }

    func store(_ result: ProviderResult, for query: ProviderQuery, source: PlaceSource) {
        guard lifetime > 0 else { return }
        let now = clock.elapsed()
        dropExpired(now: now)
        entries[Key(query: query, source: source)] = Entry(result: result, origin: query.origin, storedAt: now)
        while entries.count > Self.capacity,
              let oldest = entries.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            entries.removeValue(forKey: oldest)
        }
    }

    public func removeAll() {
        entries.removeAll()
    }

    public var count: Int { entries.count }

    private func dropExpired(now: TimeInterval) {
        entries = entries.filter { now - $0.value.storedAt < lifetime }
    }
}
