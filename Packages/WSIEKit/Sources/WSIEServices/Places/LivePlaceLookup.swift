import Foundation
import WSIEData

/// The app's lookup by ref (app spec 6.3, G3): asks the ref's own provider,
/// keeps every answer in `PlaceCache`, and stops asking after a failure.
///
/// Each lookup, in order:
/// 1. A synthetic ref (`PlaceRef.isSynthetic`) → nil, nothing asked.
/// 2. A fresh answer in the cache, "gone" included, answers; nothing asked.
///    So a ref is asked at most once per cache lifetime.
/// 3. The ref's source is paused → throws, nothing asked.
/// 4. Waits while a search runs (`SearchActivity`): a search goes first.
/// 5. Asks the provider for the ref's source.
/// 6. Files the answer, "gone" included, in the cache.
///
/// Pauses, per source:
/// - A 429 pauses until the server's `Retry-After` (`RateLimitWait`), on the
///   elapsed clock; `resume()` does not end it.
/// - Any other failure (offline, timeout, 5xx, attest, malformed, refused
///   request, not set up) pauses until `resume()`. Each throw is
///   `ProviderFailure`; the row then shows its saved data (`PlaceLookup`).
/// - Cancellation is no failure and pauses nothing.
///
/// The composition root gives it the same `PlaceCache` and `SearchActivity`
/// as `RestaurantSearchCoordinator`.
public actor LivePlaceLookup: PlaceLookup {
    private enum Pause {
        /// Until `resume()`, after this failure.
        case untilResume(ProviderFailure)
        /// Until this elapsed time (a 429).
        case until(TimeInterval)
    }

    private let providers: [PlaceSource: any ProviderPlaceLookup]
    private let cache: PlaceCache
    private let activity: SearchActivity
    private let clock: any ElapsedClock
    private var pauses: [PlaceSource: Pause] = [:]

    /// - Parameter providers: one per source; the first wins if two share
    ///   one. A ref whose source has none throws `.notConfigured`.
    public init(
        providers: [any ProviderPlaceLookup],
        cache: PlaceCache,
        activity: SearchActivity,
        clock: any ElapsedClock = SystemElapsedClock()
    ) {
        self.providers = Dictionary(providers.map { ($0.source, $0) }, uniquingKeysWith: { first, _ in first })
        self.cache = cache
        self.activity = activity
        self.clock = clock
    }

    public func place(_ ref: PlaceRef) async throws -> Place? {
        if ref.isSynthetic { return nil }
        if let known = await cache.lookedUp(ref) { return known.place }
        try checkPause(ref.source)
        guard let provider = providers[ref.source] else { throw ProviderFailure.notConfigured }

        await activity.idle()
        try Task.checkCancellation()
        // While it waited, a search may have filed this ref, or another
        // lookup may have paused the source.
        if let known = await cache.lookedUp(ref) { return known.place }
        try checkPause(ref.source)

        do {
            let place = try await provider.place(ref)?.withoutDistance()
            await cache.storeLookup(place, for: ref)
            return place
        } catch is CancellationError {
            throw CancellationError()
        } catch let limit as LookupRateLimit {
            pauses[ref.source] = .until(clock.elapsed() + limit.wait)
            throw ProviderFailure.rateLimited
        } catch let failure as ProviderFailure {
            pauses[ref.source] = .untilResume(failure)
            throw failure
        } catch {
            pauses[ref.source] = .untilResume(.unavailable)
            throw ProviderFailure.unavailable
        }
    }

    /// Ends every pause but a 429's. The caller calls it when Meals opens
    /// and when the app comes back to the foreground (app spec 6.3).
    public func resume() {
        pauses = pauses.filter { _, pause in
            if case .until = pause { return true }
            return false
        }
    }

    private func checkPause(_ source: PlaceSource) throws {
        switch pauses[source] {
        case .untilResume(let failure):
            throw failure
        case .until(let end):
            guard clock.elapsed() >= end else { throw ProviderFailure.rateLimited }
            pauses[source] = nil
        case nil:
            break
        }
    }
}
