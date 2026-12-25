import Synchronization
import WSIEData

/// Finds a saved place again by its `PlaceRef` (D9): saved meals and history
/// keep only the ref, and the place's details are looked up when shown.
///
/// Every lookup, fixture or live, answers the same way:
/// - Nil when the provider has no such place now, and, without asking any
///   provider, for a ref `PlaceRef.isSynthetic` marks: its id was
///   made up, `Place.savableRef` never saves it, and no provider can find
///   it again.
/// - An answer carries no `distanceMeters`. A lookup by id has no origin,
///   and neither Apple's place-id request nor Yelp's details call returns a
///   distance.
///
/// A live lookup keeps its answers in `PlaceCache` only, never in the store
/// (Yelp's terms; `PlaceCache.maximumLifetime`).
///
/// The caller's rules (app spec 6.3):
/// - Look up only the rows on screen: each Yelp lookup spends the
///   install's daily Yelp share, the same share a search spends.
/// - Call `resume()` when Meals opens and when the app comes back to the
///   foreground. A live lookup paused by a failure stops asking until
///   then, and drops its expired answers then.
public protocol PlaceLookup: Sendable {
    /// Throws `ProviderFailure`, or `CancellationError` when the task was
    /// cancelled. On nil and on any throw the caller shows a dish-only
    /// row: no place, no Yelp line, no error state and no link made from
    /// the ref's id (app spec 6.3, D9).
    func place(_ ref: PlaceRef) async throws -> Place?

    /// Lets lookups ask again after a failure paused them. A 429's pause
    /// still runs until the server's `Retry-After`, and a live lookup
    /// still does not ask again, for a day, for a ref whose own ask failed.
    func resume() async
}

/// One source's lookup by ref, without cache or pauses: `LivePlaceLookup`
/// adds those. `YelpEdgeProvider` and `ApplePlaceLookup` are the two.
public protocol ProviderPlaceLookup: Sendable {
    var source: PlaceSource { get }
    /// Nil when the source has no such place now. The place carries the
    /// asked ref and no distance. Throws `ProviderFailure`,
    /// `CancellationError`, or, for a 429, `LookupRateLimit`.
    func place(_ ref: PlaceRef) async throws -> Place?
}

/// A lookup that never finds a place, so every saved meal shows a dish-only
/// row (D9's failure path).
///
/// Owner: WSIEServices. For previews and the UI tour only; the app builds
/// `LivePlaceLookup` (app spec 6.3, PR 2b).
public struct NoPlaceLookup: PlaceLookup {
    public init() {}

    public func place(_ ref: PlaceRef) async throws -> Place? { nil }

    /// Nothing to resume: it never pauses.
    public func resume() async {}
}

/// Recorded places by ref, for tests and the UI tour. Never reaches the
/// network.
public final class FixturePlaceLookup: PlaceLookup {
    public enum Outcome: Sendable {
        /// The fixture places in `PlaceFixtures`, by ref.
        case recorded
        /// Every lookup throws this.
        case failure(ProviderFailure)
    }

    /// Shared by the copies `asking(_:)` makes.
    private final class Log: Sendable {
        let refs = Mutex<[PlaceRef]>([])
    }

    private let outcome: Outcome
    /// Nil: every source.
    private let sources: [PlaceSource]?
    private let places: [PlaceRef: Place]
    private let log: Log

    public convenience init(_ outcome: Outcome = .recorded) {
        self.init(outcome, sources: nil, log: Log())
    }

    private init(_ outcome: Outcome, sources: [PlaceSource]?, log: Log) {
        self.outcome = outcome
        self.sources = sources
        self.log = log
        places = Dictionary(uniqueKeysWithValues: (PlaceFixtures.yelp + PlaceFixtures.apple).map {
            ($0.ref, $0.withoutDistance())
        })
    }

    /// This lookup with these sources alone: a ref of another throws
    /// `.notConfigured`, as `LivePlaceLookup` does for a source it has no
    /// provider for. Both write to the same `lookups`.
    public func asking(_ sources: [PlaceSource]) -> FixturePlaceLookup {
        FixturePlaceLookup(outcome, sources: sources, log: log)
    }

    /// Every ref this lookup was asked for, in order.
    public var lookups: [PlaceRef] { log.refs.withLock { $0 } }

    public func place(_ ref: PlaceRef) async throws -> Place? {
        log.refs.withLock { $0.append(ref) }
        try Task.checkCancellation()
        if ref.isSynthetic { return nil }
        if let sources, !sources.contains(ref.source) { throw ProviderFailure.notConfigured }
        switch outcome {
        case .failure(let failure):
            throw failure
        case .recorded:
            return places[ref]
        }
    }

    /// Nothing to resume: it never pauses.
    public func resume() async {}
}
