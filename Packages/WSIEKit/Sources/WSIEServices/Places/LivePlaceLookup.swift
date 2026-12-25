import Foundation
import WSIEData

/// The app's lookup by ref (app spec 6.3, G3): asks the ref's own provider,
/// keeps every answer in `PlaceCache`, and stops asking after a failure.
/// It does not rely on Meals asking one row at a time. What the caller
/// owes: `resume()` when Meals opens and when the app returns to the
/// foreground. Without it a pause after a failure never ends, and expired
/// answers are dropped only at the next cache use (R1).
///
/// Each lookup, in order:
/// 1. A synthetic ref (`PlaceRef.isSynthetic`) → nil, nothing asked.
/// 2. A fresh answer in the cache, "gone" included, answers; nothing asked.
/// 3. A ref whose ask failed in the last day (`PlaceCache.maximumLifetime`),
///    in a way that may be its own (R2), throws that failure again;
///    nothing asked.
/// 4. The ref's source is paused → throws, nothing asked.
/// 5. A lookup that is already cancelled, or made while the lookup is
///    stopped (`stop()`), throws `CancellationError`.
/// 6. Joins the ask already running for the same ref, or starts one. One
///    ask per ref at a time (R4).
///
/// Each ask, one at a time (`gate`):
/// 1. Waits while a search runs (`SearchActivity`): a search goes first,
///    and waits behind at most the one ask already at the request gate (R3).
/// 2. Reads the cache and the source's pause again: what the asks before
///    it learned counts, so asks queued behind a 429 or a failure that
///    paused the source send nothing.
/// 3. Asks the provider for the ref's source, and files the answer, "gone"
///    included, in the cache.
///
/// Failures and pauses, per source: the rule and its cost bound are app
/// spec 6.3, R2; `record` and `isAboutTheService` hold it. Each throw is
/// `ProviderFailure`; the row then shows its saved data (`PlaceLookup`).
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
        /// Set by a failure that pauses until `resume()`, which clears it.
        var failure: ProviderFailure?
        /// Refs whose ask failed since the last `resume()` in a way that
        /// may be their own. A second ref pauses the source (`failure`),
        /// so it holds at most two. Cleared by `resume()`.
        var failedSinceResume: Set<PlaceRef> = []
    }

    /// A failure that may be the ref's own, and when it came.
    private struct RefFailure {
        let failure: ProviderFailure
        /// Elapsed time it came at.
        let at: TimeInterval
        /// Its place in the order failures came in; the oldest is evicted.
        let order: Int
    }

    /// One running ask and the lookups waiting on it.
    private struct Ask {
        let id: Int
        let task: Task<Place?, any Error>
        var waiters: Set<Int>
    }

    private let providers: [PlaceSource: any ProviderPlaceLookup]
    /// The sources it can ask. Public so the composition root's test can
    /// check that the build's Yelp switch reaches it (app spec 2.1).
    public nonisolated var sources: Set<PlaceSource> { Set(providers.keys) }
    /// Public so the composition root's test can check that its search
    /// coordinator holds the same cache and search mark; `nonisolated` so
    /// that test can read them without `await`.
    public nonisolated let cache: PlaceCache
    public nonisolated let activity: SearchActivity
    private let clock: any ElapsedClock
    /// Asks go out one at a time, so each sees the pauses the ones before
    /// it set.
    private let gate = SerialGate()
    private var pauses: [PlaceSource: Pause] = [:]
    private var asks: [PlaceRef: Ask] = [:]
    /// Every ask that has not ended, by id, including those no lookup waits
    /// on any more: `stop()` waits for all of them.
    private var running: [Int: Task<Place?, any Error>] = [:]
    /// Set by `stop()`, cleared by `restart()`. Public for the composition
    /// root's DEBUG check that a wipe stopped every sender (app spec 2.1).
    public private(set) var isStopped = false
    /// `stop()` calls made in this lookup's life, so `restart()` can tell
    /// that one came while it waited. Internal for tests.
    private(set) var stopsStarted = 0
    /// Refs whose ask failed in a way that may be their own, each kept for
    /// `PlaceCache.maximumLifetime` (R1's owner and removal condition) and
    /// dropped by the first `resume()` after it. At most
    /// `PlaceCache.refCapacity` (its owner applies); the oldest goes first.
    private var refFailures: [PlaceRef: RefFailure] = [:]
    private var nextID = 0
    /// Asks started in this lookup's life; for tests.
    private(set) var asksStarted = 0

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
        try checkKnownFailures(ref)
        guard let provider = providers[ref.source] else { throw ProviderFailure.notConfigured }
        // After the last suspension, so a `stop()` that ran during it counts.
        if isStopped { throw CancellationError() }
        try Task.checkCancellation()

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

    /// Ends every pause's failure part and starts the count of failed refs
    /// again; a 429's wait still runs to its end, and a ref failure stays
    /// remembered until its day ends. Drops the ref failures and the
    /// cache's answers that have expired, so Yelp content does not sit in
    /// memory past its lifetime while the app was idle. The caller calls it when
    /// Meals opens and when the app comes back to the foreground (app spec 6.3).
    public func resume() async {
        for source in pauses.keys {
            pauses[source]?.failure = nil
            pauses[source]?.failedSinceResume = []
        }
        let now = clock.elapsed()
        refFailures = refFailures.filter { !Self.hasExpired($0.value, now: now) }
        await cache.dropExpired()
    }

    /// "Delete everything" (app spec 2.1): cancels every running ask and
    /// returns once each has ended, so no request under this install id
    /// starts after it. Until `restart()`, a lookup starts no ask.
    public func stop() async {
        isStopped = true
        stopsStarted += 1
        let stopping = Array(running.values)
        for task in stopping { task.cancel() }
        for task in stopping { _ = await task.result }
    }

    /// After a wipe that threw: the install id is unchanged, so lookups may
    /// ask again. Waits for every ask a `stop()` cancelled to end (a stopped
    /// lookup starts none, so every running ask is one), so no ask starts
    /// while one runs; a `stop()` called after this one began wins, and the
    /// lookup stays stopped. Does nothing when not stopped.
    public func restart() async {
        guard isStopped else { return }
        let called = stopsStarted
        restartsWaiting += 1
        for task in Array(running.values) { _ = await task.result }
        restartsWaiting -= 1
        if stopsStarted == called { isStopped = false }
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

    /// Whether a failure says nothing about the one ref (the service, the
    /// network or the device), so it pauses the source at once and is not
    /// remembered against the ref. A timeout is no answer at all. No
    /// `default`: a new case must be sorted here before it compiles.
    static func isAboutTheService(_ failure: ProviderFailure) -> Bool {
        switch failure {
        case .offline, .timeout, .attestRejected, .notConfigured, .rateLimited:
            true
        case .server, .malformed, .badRequest, .unavailable:
            false
        }
    }

    private static func hasExpired(_ remembered: RefFailure, now: TimeInterval) -> Bool {
        now - remembered.at >= PlaceCache.maximumLifetime
    }

    /// Files a failure from the ask for `ref` (R2).
    private func record(_ failure: ProviderFailure, for ref: PlaceRef) {
        if Self.isAboutTheService(failure) {
            pauseUntilResume(ref.source, after: failure)
            return
        }
        remember(failure, for: ref)
        var pause = pauses[ref.source] ?? Pause()
        pause.failedSinceResume.insert(ref)
        if pause.failedSinceResume.count > 1 { pause.failure = failure }
        pauses[ref.source] = pause
    }

    private func remember(_ failure: ProviderFailure, for ref: PlaceRef) {
        refFailures[ref] = RefFailure(failure: failure, at: clock.elapsed(), order: nextID)
        nextID += 1
        if refFailures.count > PlaceCache.refCapacity,
           let oldest = refFailures.min(by: { $0.value.order < $1.value.order })?.key {
            refFailures[oldest] = nil
        }
    }

    /// Ref failures remembered now, expired ones included; for tests.
    var rememberedFailureCount: Int { refFailures.count }

    /// Asks that have not ended; for tests.
    var runningAskCount: Int { running.count }

    /// `restart()` calls waiting for stopped asks to end; for tests.
    private(set) var restartsWaiting = 0

    /// Asks waiting for their turn at the request gate; for tests.
    var asksWaitingForTheGate: Int {
        get async { await gate.waitingCount }
    }

    /// Lookups waiting on the ask for `ref`; for tests.
    func lookupsWaiting(on ref: PlaceRef) -> Int {
        asks[ref]?.waiters.count ?? 0
    }

    /// Throws the remembered failure of `ref`, then its source's pause.
    private func checkKnownFailures(_ ref: PlaceRef) throws {
        if let remembered = refFailures[ref], !Self.hasExpired(remembered, now: clock.elapsed()) {
            throw remembered.failure
        }
        guard let pause = pauses[ref.source] else { return }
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
        asksStarted += 1
        let task = Task { try await self.ask(ref, provider, id: id) }
        asks[ref] = Ask(id: id, task: task, waiters: [waiter])
        running[id] = task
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
        running[id] = nil
        if asks[ref]?.id == id { asks[ref] = nil }
    }

    private func askInTurn(_ ref: PlaceRef, _ provider: any ProviderPlaceLookup) async throws -> Place? {
        await activity.idle()
        try Task.checkCancellation()
        // Asks before this one may have filed this ref or paused the
        // source. The ref's own remembered failure never fires today: any
        // ask before this one for the same ref was cancelled (one ask per
        // ref at a time, R4), and a cancelled ask records nothing. Kept so
        // a change to either rule cannot send a known failure again.
        if let known = await cache.lookedUp(ref) { return known.place }
        try checkKnownFailures(ref)

        do {
            let place = try await provider.place(ref)?.withoutDistance()
            await cache.storeLookup(place, for: ref)
            return place
        } catch {
            // A cancelled ask's failure may be the cancellation's own (a
            // transport cut short), so it says nothing about the ref or the
            // service: no ref failure, no pause, and `restart()` has nothing
            // to clear.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            switch error {
            case let limit as LookupRateLimit:
                pauseForRateLimit(ref.source, wait: limit.wait)
                throw ProviderFailure.rateLimited
            case let failure as ProviderFailure:
                record(failure, for: ref)
                throw failure
            default:
                record(.unavailable, for: ref)
                throw ProviderFailure.unavailable
            }
        }
    }
}
