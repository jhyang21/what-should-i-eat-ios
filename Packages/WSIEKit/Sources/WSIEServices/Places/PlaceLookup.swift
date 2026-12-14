import Synchronization
import WSIEData

/// Finds a saved place again by its `PlaceRef` (D9): saved meals and history
/// keep only the ref, and the place's details are looked up when shown.
///
/// Every lookup, fixture or live, answers the same way:
/// - Nil when the provider has no such place now, and, without asking any
///   provider, for a ref `AppleSearchProvider.isSynthetic` marks: its id was
///   made up, `Place.savableRef` never saves it, and no provider can find
///   it again.
/// - An answer carries no `distanceMeters`. A lookup by id has no origin,
///   and neither Apple's place-id request nor Yelp's details call returns a
///   distance.
///
/// A live lookup keeps its answers in `PlaceCache` only, never in the store
/// (Yelp's terms; `PlaceCache.maximumLifetime`).
public protocol PlaceLookup: Sendable {
    /// Throws `ProviderFailure`, or `CancellationError` when the task was
    /// cancelled. The caller shows a dish-only row on nil or a throw.
    func place(_ ref: PlaceRef) async throws -> Place?
}

/// A lookup that never finds a place, so every saved meal shows a dish-only
/// row (D9's failure path).
///
/// Owner: WSIEServices. The live app uses it until the live lookups land
/// (app spec 6.3, PR 2b); after that it stays for previews only.
public struct NoPlaceLookup: PlaceLookup {
    public init() {}

    public func place(_ ref: PlaceRef) async throws -> Place? { nil }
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

    private let outcome: Outcome
    private let places: [PlaceRef: Place]
    private let log = Mutex<[PlaceRef]>([])

    public init(_ outcome: Outcome = .recorded) {
        self.outcome = outcome
        let stable = (PlaceFixtures.yelp + PlaceFixtures.apple).filter(\.hasStableID)
        places = Dictionary(uniqueKeysWithValues: stable.map { ($0.ref, $0.withoutDistance()) })
    }

    /// Every ref this lookup was asked for, in order.
    public var lookups: [PlaceRef] { log.withLock { $0 } }

    public func place(_ ref: PlaceRef) async throws -> Place? {
        log.withLock { $0.append(ref) }
        try Task.checkCancellation()
        if AppleSearchProvider.isSynthetic(ref) { return nil }
        switch outcome {
        case .failure(let failure):
            throw failure
        case .recorded:
            return places[ref]
        }
    }
}
