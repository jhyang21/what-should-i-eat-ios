import Foundation
import WSIEData

/// The app's lookup by ref (app spec 6.3, G3): asks the ref's own provider,
/// keeps every answer in `PlaceCache`, and stops asking after a failure.
/// Its rules hold whatever the caller does: it does not rely on Meals
/// asking one row at a time.
///
/// Each lookup, in order:
/// 1. A synthetic ref (`PlaceRef.isSynthetic`) → nil, nothing asked.
/// 2. A fresh answer in the cache, "gone" included, answers; nothing asked.
/// 3. The ref's source is paused → throws, nothing asked.
/// 4. Joins the ask already running for the same ref, or starts one. One
///    ask per ref at a time (R4).
///
/// Each ask, one at a time (`gate`):
/// 1. Waits while a search runs (`SearchActivity`): a search goes first,
///    and waits behind at most the one ask already at the request gate (R3).
/// 2. Reads the cache and the pause again: what the asks before it learned
///    counts, so asks queued behind a 429 send nothing.
/// 3. Asks the provider for the ref's source, and files the answer, "gone"
///    included, in the cache.
///
/// Pauses, per source (R2), only ever lengthened:
/// - A 429 pauses until the server's `Retry-After` (`RateLimitWait`), on the
///   elapsed clock. Neither `resume()` nor a later failure ends it early.
/// - Any other failure (offline, timeout, 5xx, attest, malformed, refused
///   request, not set up, MapKit's throttle) pauses until `resume()`. Each
///   throw is `ProviderFailure`; the row then shows its saved data
///   (`PlaceLookup`).
/// - Cancellation is no failure and pauses nothing.
///
/// A cancelled lookup stops waiting for its ask's answer only when the ask
/// ends, and then throws `CancellationError`. The ask itself is cancelled
/// once every lookup waiting on it was, so a row the person left spends no
/// request.
///
/// The composition root gives it the same `PlaceCache` and `SearchActivity`
/// as `RestaurantSearchCoordinator`.
public actor LivePlaceLookup: PlaceLookup {
    /// What stops a source's lookups. Both parts can hold at once.
    private struct Pause {
        /// Elapsed time a 429's wait ends at; 0 when none.
        var rateLimitedUntil: TimeInterval = 0
        /// Set by any other failure, cleared by `resume()`.
        var failure: ProviderFailure?
    }

    /// One running ask and the lookups waiting on it.
    private struct Ask {
        let id: Int
        let task: Task<Place?, any Error>
        var waiters: Set<Int>
    }

    private let providers: [PlaceSource: any ProviderPlaceLookup]
    private let cache: PlaceCache
    private let activity: SearchActivity
    private let clock: any ElapsedClock
    /// Asks go out one at a time, so each sees the pauses the ones before
    /// it set.
    private let gate = SerialGate()
    private var pauses: [PlaceSource: Pause] = [:]
    private var asks: [PlaceRef: Ask] = [:]
    private var nextID = 0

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

        let (task, waiter) = join(ref, provider)
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            Task { await self.leave(ref, waiter) }
        }
        leave(ref, waiter)
        try Task.checkCancellation()
        return try result.get()
    }

    /// Ends every pause's failure part; a 429's wait still runs to its
    /// end. Also drops the cache's expired answers, so Yelp content does
    /// not sit in memory past its lifetime while the app was idle. The
    /// caller calls it when Meals opens and when the app comes back to the
    /// foreground (app spec 6.3).
    public func resume() async {
        for source in pauses.keys {
            pauses[source]?.failure = nil
        }
        await cache.dropExpired()
    }

    // MARK: - Pauses

    /// Internal for tests, which set both parts at once.
    func pauseForRateLimit(_ source: PlaceSource, wait: TimeInterval) {
        var pause = pauses[source] ?? Pause()
        pause.rateLimitedUntil = max(pause.rateLimitedUntil, clock.elapsed() + wait)
        pauses[source] = pause
    }

    func pauseUntilResume(_ source: PlaceSource, after failure: ProviderFailure) {
        pauses[source, default: Pause()].failure = failure
    }

    private func checkPause(_ source: PlaceSource) throws {
        guard let pause = pauses[source] else { return }
        if clock.elapsed() < pause.rateLimitedUntil { throw ProviderFailure.rateLimited }
        if let failure = pause.failure { throw failure }
    }

    // MARK: - Asks

    /// The running ask for `ref`, started if there is none, and this
    /// lookup's place among its waiters.
    private func join(_ ref: PlaceRef, _ provider: any ProviderPlaceLookup) -> (Task<Place?, any Error>, Int) {
        let waiter = nextID
        nextID += 1
        if var ask = asks[ref] {
            ask.waiters.insert(waiter)
            asks[ref] = ask
            return (ask.task, waiter)
        }
        let id = nextID
        nextID += 1
        let task = Task { try await self.ask(ref, provider, id: id) }
        asks[ref] = Ask(id: id, task: task, waiters: [waiter])
        return (task, waiter)
    }

    /// Takes `waiter` off the ask for `ref`; cancels the ask when no one
    /// waits on it any more. Safe to call twice.
    private func leave(_ ref: PlaceRef, _ waiter: Int) {
        guard var ask = asks[ref], ask.waiters.remove(waiter) != nil else { return }
        if ask.waiters.isEmpty {
            asks[ref] = nil
            ask.task.cancel()
        } else {
            asks[ref] = ask
        }
    }

    private func ask(_ ref: PlaceRef, _ provider: any ProviderPlaceLookup, id: Int) async throws -> Place? {
        defer { finish(ref, id: id) }
        return try await gate.run {
            try await self.askInTurn(ref, provider)
        }
    }

    private func finish(_ ref: PlaceRef, id: Int) {
        if asks[ref]?.id == id { asks[ref] = nil }
    }

    private func askInTurn(_ ref: PlaceRef, _ provider: any ProviderPlaceLookup) async throws -> Place? {
        await activity.idle()
        try Task.checkCancellation()
        // Asks before this one may have filed this ref or paused the source.
        if let known = await cache.lookedUp(ref) { return known.place }
        try checkPause(ref.source)

        do {
            let place = try await provider.place(ref)?.withoutDistance()
            await cache.storeLookup(place, for: ref)
            return place
        } catch is CancellationError {
            throw CancellationError()
        } catch let limit as LookupRateLimit {
            pauseForRateLimit(ref.source, wait: limit.wait)
            throw ProviderFailure.rateLimited
        } catch let failure as ProviderFailure {
            pauseUntilResume(ref.source, after: failure)
            throw failure
        } catch {
            pauseUntilResume(ref.source, after: .unavailable)
            throw ProviderFailure.unavailable
        }
    }
}
