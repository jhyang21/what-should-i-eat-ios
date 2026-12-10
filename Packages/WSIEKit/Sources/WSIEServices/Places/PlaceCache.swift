import Foundation

/// Recent search results, in memory only, so "back" and a repeated search do
/// not cost another Yelp call.
///
/// Yelp's terms forbid keeping its content past 24 hours, so no lifetime can
/// be set above `maximumLifetime`, and nothing here ever touches disk. A
/// relaunch starts empty.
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
        let storedAt: Date
    }

    public nonisolated let lifetime: TimeInterval
    private let clock: any ServiceClock
    private var entries: [Key: Entry] = [:]

    /// - Parameter lifetime: clamped to 0…`maximumLifetime`.
    public init(lifetime: TimeInterval = PlaceCache.defaultLifetime, clock: any ServiceClock = SystemClock()) {
        self.lifetime = min(max(lifetime, 0), Self.maximumLifetime)
        self.clock = clock
    }

    func result(for key: Key) -> ProviderResult? {
        let now = clock.now()
        dropExpired(now: now)
        return entries[key]?.result
    }

    func store(_ result: ProviderResult, for key: Key) {
        guard lifetime > 0 else { return }
        let now = clock.now()
        dropExpired(now: now)
        entries[key] = Entry(result: result, storedAt: now)
        while entries.count > Self.capacity,
              let oldest = entries.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            entries.removeValue(forKey: oldest)
        }
    }

    public func removeAll() {
        entries.removeAll()
    }

    public var count: Int { entries.count }

    private func dropExpired(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.storedAt) < lifetime }
    }
}
