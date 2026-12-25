import Foundation
import WSIEData

/// Recent search results and lookups by ref, in memory only, so "back", a
/// repeated search and a saved place shown again do not cost another Yelp
/// call.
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
    /// Places kept by ref at once (lookup answers, "gone" marks and the
    /// stable places of search answers); the oldest goes first. A few
    /// hundred small values. Sized for a Meals visit plus the searches
    /// around it: past it, an evicted ref may be looked up again within
    /// the lifetime. Owner: services; change it when Meals fixtures show
    /// more distinct places per visit (app spec 6.3, open item on lookups
    /// and the Yelp share).
    public static let refCapacity = 256

    /// What is known about one ref.
    enum LookupAnswer: Equatable {
        /// The place, with no distance.
        case found(Place)
        /// The provider has no such place now.
        case gone

        var place: Place? {
            if case .found(let place) = self { return place }
            return nil
        }
    }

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
    private var byRef: [PlaceRef: (answer: LookupAnswer, storedAt: TimeInterval)] = [:]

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

    /// Keeps a search answer, and files each of its places with a stable id
    /// by ref, without distance, so a saved place a search just showed needs
    /// no lookup.
    func store(_ result: ProviderResult, for query: ProviderQuery, source: PlaceSource) {
        guard lifetime > 0 else { return }
        let now = clock.elapsed()
        dropExpired(now: now)
        entries[Key(query: query, source: source)] = Entry(result: result, origin: query.origin, storedAt: now)
        while entries.count > Self.capacity,
              let oldest = entries.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            entries.removeValue(forKey: oldest)
        }
        for place in result.places where place.hasStableID {
            file(.found(place.withoutDistance()), for: place.ref, now: now)
        }
    }

    /// The fresh answer for `ref`: a place, "gone", or nil when nothing
    /// fresh is known.
    func lookedUp(_ ref: PlaceRef) -> LookupAnswer? {
        dropExpired(now: clock.elapsed())
        return byRef[ref]?.answer
    }

    /// Keeps a lookup's answer for `ref`: the place (the caller strips its
    /// distance), or nil for "gone".
    func storeLookup(_ place: Place?, for ref: PlaceRef) {
        guard lifetime > 0 else { return }
        let now = clock.elapsed()
        dropExpired(now: now)
        file(place.map { .found($0) } ?? .gone, for: ref, now: now)
    }

    public func removeAll() {
        entries.removeAll()
        byRef.removeAll()
    }

    /// Search answers held.
    public var count: Int { entries.count }
    /// Refs held.
    public var refCount: Int { byRef.count }

    private func file(_ answer: LookupAnswer, for ref: PlaceRef, now: TimeInterval) {
        byRef[ref] = (answer, now)
        while byRef.count > Self.refCapacity,
              let oldest = byRef.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            byRef.removeValue(forKey: oldest)
        }
    }

    /// Drops every answer past its lifetime now, not at the next read or
    /// write (`LivePlaceLookup.resume()`).
    func dropExpired() {
        dropExpired(now: clock.elapsed())
    }

    private func dropExpired(now: TimeInterval) {
        entries = entries.filter { now - $0.value.storedAt < lifetime }
        byRef = byRef.filter { now - $0.value.storedAt < lifetime }
    }
}
