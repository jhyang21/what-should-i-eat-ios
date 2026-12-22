import Foundation
import MapKit
import Synchronization
import Testing
import WSIEData
@testable import WSIEServices

/// One source's lookup with a scripted answer per call. Records every ref
/// asked for.
final class StubRefLookup: ProviderPlaceLookup {
    typealias Answer = @Sendable (PlaceRef) async throws -> Place?

    let source: PlaceSource
    private let answer: Answer
    private let log = Mutex<[PlaceRef]>([])

    init(_ source: PlaceSource = .yelp, answer: @escaping Answer) {
        self.source = source
        self.answer = answer
    }

    /// Answers with the fixture place for the ref, nil for any other.
    static func fixtures(_ source: PlaceSource = .yelp) -> StubRefLookup {
        StubRefLookup(source) { ref in
            (PlaceFixtures.yelp + PlaceFixtures.apple).first { $0.ref == ref }
        }
    }

    var asked: [PlaceRef] { log.withLock { $0 } }

    func place(_ ref: PlaceRef) async throws -> Place? {
        log.withLock { $0.append(ref) }
        return try await answer(ref)
    }
}

/// A value a test changes while a stub reads it.
final class Shared<Value: Sendable>: Sendable {
    private let value: Mutex<Value>

    init(_ value: Value) {
        self.value = Mutex(value)
    }

    var current: Value { value.withLock { $0 } }

    func set(_ new: Value) {
        value.withLock { $0 = new }
    }

    func update(_ change: (inout Value) -> Void) {
        value.withLock { change(&$0) }
    }
}

/// `LivePlaceLookup`'s steps and rules (app spec 6.3, section 5 R1-R4).
/// The time limit turns a missing wake-up into a failure, not a stalled run.
@Suite(.timeLimit(.minutes(1)))
struct LivePlaceLookupTests {
    private static let first = PlaceFixtures.yelp[0]
    private static let second = PlaceFixtures.yelp[1]
    private static let third = PlaceFixtures.yelp[2]

    private static func lookup(
        _ providers: [any ProviderPlaceLookup],
        cache: PlaceCache = PlaceCache(clock: FixedElapsedClock()),
        activity: SearchActivity = SearchActivity(),
        clock: FixedElapsedClock = FixedElapsedClock()
    ) -> LivePlaceLookup {
        LivePlaceLookup(providers: providers, cache: cache, activity: activity, clock: clock)
    }

    // MARK: Steps 1, 2, 5, 6

    @Test func aSyntheticRefAsksNoProvider() async throws {
        let madeUp = try #require(PlaceFixtures.apple.first { !$0.hasStableID })
        let apple = StubRefLookup.fixtures(.apple)
        #expect(try await Self.lookup([apple]).place(madeUp.ref) == nil)
        #expect(apple.asked.isEmpty)
    }

    @Test func aFoundPlaceComesBackWithoutDistance() async throws {
        let found = try #require(try await Self.lookup([StubRefLookup.fixtures()]).place(Self.first.ref))
        #expect(found == Self.first.withoutDistance())
    }

    /// R4: one ask per ref per cache lifetime, found or gone.
    @Test(arguments: [true, false])
    func aRefIsAskedOnceWithinTheLifetime(found: Bool) async throws {
        let yelp = StubRefLookup { _ in found ? Self.first : nil }
        let lookup = Self.lookup([yelp])
        let once = try await lookup.place(Self.first.ref)
        let twice = try await lookup.place(Self.first.ref)
        #expect(once == twice)
        #expect((once != nil) == found)
        #expect(yelp.asked == [Self.first.ref])
    }

    /// A ref the source has no place for (the function's `place: null`,
    /// whatever its reason) is kept like "gone" and pauses no other ref.
    @Test func aGoneRefPausesNothing() async throws {
        let yelp = StubRefLookup { ref in ref == Self.first.ref ? nil : Self.second }
        let lookup = Self.lookup([yelp])
        #expect(try await lookup.place(Self.first.ref) == nil)
        #expect(try await lookup.place(Self.second.ref) == Self.second.withoutDistance())
        #expect(try await lookup.place(Self.first.ref) == nil)
        #expect(yelp.asked == [Self.first.ref, Self.second.ref])
    }

    /// R1: no answer outlives `PlaceCache.maximumLifetime`, whatever
    /// lifetime the cache was given; past it the next lookup asks again.
    @Test(arguments: [true, false])
    func anAnswerIsAskedAgainPastADay(found: Bool) async throws {
        let clock = FixedElapsedClock()
        let cache = PlaceCache(lifetime: 10 * 86_400, clock: clock)
        let yelp = StubRefLookup { _ in found ? Self.first : nil }
        let lookup = Self.lookup([yelp], cache: cache)

        _ = try await lookup.place(Self.first.ref)
        clock.advance(by: PlaceCache.maximumLifetime - 1)
        _ = try await lookup.place(Self.first.ref)
        #expect(yelp.asked.count == 1)
        clock.advance(by: 1)
        _ = try await lookup.place(Self.first.ref)
        #expect(yelp.asked.count == 2)
    }

    @Test func aPlaceASearchShowedNeedsNoLookup() async throws {
        let cache = PlaceCache(clock: FixedElapsedClock())
        let query = ProviderQuery(search: TestValues.pho, origin: TestValues.origin, filters: .default)
        await cache.store(ProviderResult(places: PlaceFixtures.apple, matchedTerm: "pho", rung: 0, attribution: nil),
                          for: query, source: .apple)
        // Only the places with a stable id are filed by ref.
        #expect(await cache.refCount == PlaceFixtures.apple.filter(\.hasStableID).count)

        let apple = StubRefLookup.fixtures(.apple)
        let lookup = Self.lookup([apple], cache: cache)
        for fixture in PlaceFixtures.apple where fixture.hasStableID {
            #expect(try await lookup.place(fixture.ref) == fixture.withoutDistance())
        }
        #expect(apple.asked.isEmpty)
    }

    /// The by-ref store holds `PlaceCache.refCapacity` refs; past it the
    /// oldest leaves first.
    @Test func theOldestRefLeavesFirst() async throws {
        let clock = FixedElapsedClock()
        let cache = PlaceCache(clock: clock)
        let refs = try (0...PlaceCache.refCapacity).map { try PlaceRef(source: .yelp, id: "ref\($0)") }
        for ref in refs {
            await cache.storeLookup(nil, for: ref)
            clock.advance(by: 1)
        }
        #expect(await cache.refCount == PlaceCache.refCapacity)
        #expect(await cache.lookedUp(refs[0]) == nil)
        #expect(await cache.lookedUp(refs[1]) == .gone)
        #expect(await cache.lookedUp(refs[refs.count - 1]) == .gone)
    }

    @Test func aCacheWithNoLifetimeKeepsNoLookup() async {
        let cache = PlaceCache(lifetime: 0, clock: FixedElapsedClock())
        await cache.storeLookup(Self.first, for: Self.first.ref)
        #expect(await cache.refCount == 0)
    }

    @Test func removeAllForgetsLookups() async {
        let cache = PlaceCache(clock: FixedElapsedClock())
        await cache.storeLookup(nil, for: Self.first.ref)
        await cache.removeAll()
        #expect(await cache.lookedUp(Self.first.ref) == nil)
    }

    @Test func aRefWithNoProviderIsNotConfigured() async throws {
        let apple = try #require(PlaceFixtures.apple.first { $0.hasStableID })
        await #expect(throws: ProviderFailure.notConfigured) {
            try await Self.lookup([StubRefLookup.fixtures()]).place(apple.ref)
        }
    }

    @Test func eachRefGoesToItsOwnSource() async throws {
        let yelp = StubRefLookup.fixtures(.yelp)
        let apple = StubRefLookup.fixtures(.apple)
        let appleFixture = try #require(PlaceFixtures.apple.first { $0.hasStableID })
        let lookup = Self.lookup([yelp, apple])
        _ = try await lookup.place(Self.first.ref)
        _ = try await lookup.place(appleFixture.ref)
        #expect(yelp.asked == [Self.first.ref])
        #expect(apple.asked == [appleFixture.ref])
    }

    // MARK: R2: pauses

    /// Failures only the service or the device can cause. `.rateLimited`
    /// thrown as a failure is MapKit's throttle, which gives no wait (a 429
    /// comes as `LookupRateLimit` instead).
    static let serviceFailures: [ProviderFailure] = [.rateLimited, .offline, .timeout, .attestRejected, .notConfigured]
    /// Failures that came back and may be about the one ref asked.
    static let refFailures: [ProviderFailure] = [.server(status: 502), .malformed, .badRequest, .unavailable]

    /// A failure that says nothing about the one ref (service, network or
    /// device) stops every lookup of that source, without asking, until
    /// `resume()`.
    @Test(arguments: serviceFailures)
    func aServiceFailurePausesLookupsUntilResume(_ failure: ProviderFailure) async throws {
        let failing = Shared(true)
        let yelp = StubRefLookup { ref in
            if failing.current { throw failure }
            return Self.first.ref == ref ? Self.first : Self.second
        }
        let lookup = Self.lookup([yelp])

        await #expect(throws: failure) { try await lookup.place(Self.first.ref) }
        await #expect(throws: failure) { try await lookup.place(Self.second.ref) }
        #expect(yelp.asked == [Self.first.ref])
        // The pause stops the lookup before it starts an ask (step 4), not
        // only in the ask's turn.
        #expect(await lookup.asksStarted == 1)

        failing.set(false)
        await lookup.resume()
        #expect(try await lookup.place(Self.second.ref) == Self.second.withoutDistance())
        #expect(yelp.asked == [Self.first.ref, Self.second.ref])
    }

    /// The app holds `any PlaceLookup`: `resume()` through it is the
    /// live lookup's, lifting the pause and dropping expired answers.
    @Test func resumeThroughThePlaceLookupProtocolIsTheLiveOne() async throws {
        let clock = FixedElapsedClock()
        let cache = PlaceCache(clock: clock)
        let failing = Shared(true)
        let yelp = StubRefLookup { _ in
            if failing.current { throw ProviderFailure.offline }
            return Self.first
        }
        let lookup: any PlaceLookup = Self.lookup([yelp], cache: cache, clock: clock)

        await cache.storeLookup(nil, for: Self.second.ref)
        await #expect(throws: ProviderFailure.offline) { try await lookup.place(Self.first.ref) }
        clock.advance(by: cache.lifetime)
        #expect(await cache.refCount == 1)

        failing.set(false)
        await lookup.resume()
        #expect(await cache.refCount == 0)
        #expect(try await lookup.place(Self.first.ref) != nil)
    }

    /// A failure that may be the ref's own stops only that ref: the others
    /// are still asked, and on later Meals visits (each after `resume()`)
    /// within the day the ref is not asked again.
    @Test(arguments: refFailures)
    func aFailureOfOneRefStopsOnlyThatRef(_ failure: ProviderFailure) async throws {
        let yelp = StubRefLookup { ref in
            if ref == Self.first.ref { throw failure }
            return PlaceFixtures.yelp.first { $0.ref == ref }
        }
        let lookup = Self.lookup([yelp])
        for _ in 0..<3 {
            await lookup.resume()
            await #expect(throws: failure) { try await lookup.place(Self.first.ref) }
            #expect(try await lookup.place(Self.second.ref) == Self.second.withoutDistance())
        }
        #expect(yelp.asked == [Self.first.ref, Self.second.ref])
        // The remembered ref is refused before an ask starts (step 3).
        #expect(await lookup.asksStarted == 2)
    }

    /// A remembered ref failure lasts `PlaceCache.maximumLifetime`: past
    /// it the ref is asked again, so a bad ref costs one ask a day, and
    /// the first `resume()` after it drops the entry.
    @Test func aFailedRefIsAskedAgainAfterADay() async throws {
        let clock = FixedElapsedClock()
        let yelp = StubRefLookup { _ in throw ProviderFailure.malformed }
        let lookup = Self.lookup([yelp], clock: clock)
        await #expect(throws: ProviderFailure.malformed) { try await lookup.place(Self.first.ref) }

        clock.advance(by: PlaceCache.maximumLifetime - 1)
        await lookup.resume()
        await #expect(throws: ProviderFailure.malformed) { try await lookup.place(Self.first.ref) }
        #expect(yelp.asked.count == 1)
        #expect(await lookup.rememberedFailureCount == 1)

        clock.advance(by: 1)
        await #expect(throws: ProviderFailure.malformed) { try await lookup.place(Self.first.ref) }
        #expect(yelp.asked.count == 2)

        clock.advance(by: PlaceCache.maximumLifetime)
        await lookup.resume()
        #expect(await lookup.rememberedFailureCount == 0)
    }

    /// A timeout is no answer at all, so it is not held against the ref:
    /// it pauses until `resume()` like offline, and one that repeats costs
    /// one ask per visit and leaves nothing remembered.
    @Test func aRepeatingTimeoutCostsOneAskPerVisitAndIsNotRemembered() async throws {
        let yelp = StubRefLookup { _ in throw ProviderFailure.timeout }
        let lookup = Self.lookup([yelp])
        for visit in 1...3 {
            await lookup.resume()
            await #expect(throws: ProviderFailure.timeout) { try await lookup.place(Self.first.ref) }
            await #expect(throws: ProviderFailure.timeout) { try await lookup.place(Self.second.ref) }
            #expect(yelp.asked == Array(repeating: Self.first.ref, count: visit))
        }
        #expect(await lookup.rememberedFailureCount == 0)
    }

    /// A second, different ref failing so speaks for the service: the
    /// source pauses until `resume()`, and both refs stay remembered.
    @Test(arguments: refFailures)
    func aSecondRefFailingPausesTheSource(_ failure: ProviderFailure) async throws {
        let failing = Shared(true)
        let yelp = StubRefLookup { ref in
            if failing.current { throw failure }
            return PlaceFixtures.yelp.first { $0.ref == ref }
        }
        let lookup = Self.lookup([yelp])
        await #expect(throws: failure) { try await lookup.place(Self.first.ref) }
        await #expect(throws: failure) { try await lookup.place(Self.second.ref) }
        await #expect(throws: failure) { try await lookup.place(Self.third.ref) }
        #expect(yelp.asked == [Self.first.ref, Self.second.ref])
        #expect(await lookup.asksStarted == 2)

        failing.set(false)
        await lookup.resume()
        #expect(try await lookup.place(Self.third.ref) == Self.third.withoutDistance())
        await #expect(throws: failure) { try await lookup.place(Self.first.ref) }
        await #expect(throws: failure) { try await lookup.place(Self.second.ref) }
        #expect(yelp.asked == [Self.first.ref, Self.second.ref, Self.third.ref])
        #expect(await lookup.asksStarted == 3)
    }

    /// Step 3 comes before step 4: a remembered ref throws its own failure,
    /// not the pause a second ref set.
    @Test func aRememberedRefThrowsItsOwnFailureWhilePaused() async throws {
        let yelp = StubRefLookup { ref in
            throw ref == Self.first.ref ? ProviderFailure.malformed : ProviderFailure.server(status: 502)
        }
        let lookup = Self.lookup([yelp])
        await #expect(throws: ProviderFailure.malformed) { try await lookup.place(Self.first.ref) }
        await #expect(throws: ProviderFailure.server(status: 502)) { try await lookup.place(Self.second.ref) }
        await #expect(throws: ProviderFailure.server(status: 502)) { try await lookup.place(Self.third.ref) }
        await #expect(throws: ProviderFailure.malformed) { try await lookup.place(Self.first.ref) }
        #expect(yelp.asked == [Self.first.ref, Self.second.ref])
    }

    /// `resume()` starts the count of failed refs again: one failure before
    /// it and one after do not pause.
    @Test func resumeStartsTheCountOfFailedRefsAgain() async throws {
        let yelp = StubRefLookup { ref in
            if ref != Self.third.ref { throw ProviderFailure.malformed }
            return Self.third
        }
        let lookup = Self.lookup([yelp])
        await #expect(throws: ProviderFailure.malformed) { try await lookup.place(Self.first.ref) }
        await lookup.resume()
        await #expect(throws: ProviderFailure.malformed) { try await lookup.place(Self.second.ref) }
        #expect(try await lookup.place(Self.third.ref) != nil)
    }

    /// The cost bound in app spec 6.3 (R2): a service fault that looks like
    /// a ref fault spends two asks per Meals visit, however many rows ask.
    @Test(arguments: refFailures)
    func aFaultThatLooksLikeARefFaultCostsTwoAsksPerVisit(_ failure: ProviderFailure) async throws {
        let yelp = StubRefLookup { _ in throw failure }
        let lookup = Self.lookup([yelp])
        let refs = try (0..<6).map { try PlaceRef(source: .yelp, id: "failingRef\($0)") }
        for visit in 1...3 {
            await lookup.resume()
            for ref in refs {
                await #expect(throws: failure) { try await lookup.place(ref) }
            }
            #expect(yelp.asked.count == 2 * visit)
        }
    }

    /// Failed refs are kept up to `PlaceCache.refCapacity`; the oldest is
    /// forgotten first and then asked again.
    @Test func theOldestFailedRefIsForgottenFirst() async throws {
        let yelp = StubRefLookup { _ in throw ProviderFailure.malformed }
        let lookup = Self.lookup([yelp])
        let refs = try (0...PlaceCache.refCapacity).map { try PlaceRef(source: .yelp, id: "failedRef\($0)") }
        for ref in refs {
            await #expect(throws: ProviderFailure.malformed) { try await lookup.place(ref) }
            await lookup.resume()
        }
        #expect(await lookup.rememberedFailureCount == PlaceCache.refCapacity)
        await #expect(throws: ProviderFailure.malformed) { try await lookup.place(refs[1]) }
        #expect(yelp.asked.count == refs.count)
        await #expect(throws: ProviderFailure.malformed) { try await lookup.place(refs[0]) }
        #expect(yelp.asked.count == refs.count + 1)
    }

    /// No failure is filed in the cache, as "gone" or otherwise.
    @Test(arguments: serviceFailures + refFailures)
    func aFailureIsNotFiledAsGone(_ failure: ProviderFailure) async throws {
        let cache = PlaceCache(clock: FixedElapsedClock())
        let yelp = StubRefLookup { _ in throw failure }
        let lookup = Self.lookup([yelp], cache: cache)
        await #expect(throws: failure) { try await lookup.place(Self.first.ref) }
        #expect(await cache.refCount == 0)
    }

    @Test func aPauseStopsOnlyItsOwnSource() async throws {
        let yelp = StubRefLookup { _ in throw ProviderFailure.offline }
        let apple = StubRefLookup.fixtures(.apple)
        let appleFixture = try #require(PlaceFixtures.apple.first { $0.hasStableID })
        let lookup = Self.lookup([yelp, apple])
        await #expect(throws: ProviderFailure.offline) { try await lookup.place(Self.first.ref) }
        #expect(try await lookup.place(appleFixture.ref) != nil)
    }

    /// A 429 pauses until its `Retry-After` on the elapsed clock;
    /// `resume()` does not end it early.
    @Test func a429PausesUntilItsRetryAfter() async throws {
        let limited = Shared(true)
        let yelp = StubRefLookup { _ in
            if limited.current { throw LookupRateLimit(wait: 120) }
            return Self.second
        }
        let clock = FixedElapsedClock()
        let lookup = Self.lookup([yelp], clock: clock)

        await #expect(throws: ProviderFailure.rateLimited) { try await lookup.place(Self.first.ref) }
        limited.set(false)
        await lookup.resume()
        clock.advance(by: 119)
        await #expect(throws: ProviderFailure.rateLimited) { try await lookup.place(Self.second.ref) }
        #expect(yelp.asked == [Self.first.ref])

        clock.advance(by: 1)
        #expect(try await lookup.place(Self.second.ref) != nil)
        #expect(yelp.asked == [Self.first.ref, Self.second.ref])
    }

    /// A caller cancelled before its lookup starts no ask, so it spends no
    /// request.
    @Test func anAlreadyCancelledLookupStartsNoAsk() async throws {
        let yelp = StubRefLookup.fixtures()
        let lookup = Self.lookup([yelp])
        let start = Latch()
        let task = Task {
            await start.wait()
            return try await lookup.place(Self.first.ref)
        }
        task.cancel()
        start.open()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await lookup.asksStarted == 0)
        #expect(yelp.asked.isEmpty)
    }

    // MARK: Delete everything (app spec 2.1)

    /// `stop()` cancels a running ask and returns only once it has ended.
    @Test func stopCancelsARunningAskAndWaitsForIt() async throws {
        let sawCancel = Shared(false)
        let finish = Latch()
        let yelp = StubRefLookup { _ in
            await withTaskCancellationHandler {
                await finish.wait()
            } onCancel: {
                sawCancel.set(true)
            }
            throw CancellationError()
        }
        let lookup = Self.lookup([yelp])
        let asking = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("Yelp asked once") { yelp.asked.count == 1 }

        let stopped = Shared(false)
        let stopping = Task {
            await lookup.stop()
            stopped.set(true)
        }
        try await Wait.until("the provider saw the cancel") { sawCancel.current }
        #expect(!stopped.current)
        finish.open()
        await stopping.value
        #expect(stopped.current)
        await #expect(throws: CancellationError.self) { try await asking.value }
    }

    /// A stopped lookup starts no ask; after `restart()` it asks again.
    @Test func aStoppedLookupAsksNothingUntilRestart() async throws {
        let yelp = StubRefLookup.fixtures()
        let lookup = Self.lookup([yelp])
        await lookup.stop()
        await #expect(throws: CancellationError.self) { try await lookup.place(Self.first.ref) }
        #expect(yelp.asked.isEmpty)
        #expect(await lookup.isStopped)

        await lookup.restart()
        #expect(try await lookup.place(Self.first.ref) != nil)
        #expect(yelp.asked == [Self.first.ref])
        // An ask that ended leaves nothing for a later `stop()` to wait on.
        #expect(await lookup.runningAskCount == 0)
    }

    /// Being stopped bars asks, not answers already in the cache.
    @Test func aStoppedLookupStillAnswersFromTheCache() async throws {
        let cache = PlaceCache(clock: FixedElapsedClock())
        let yelp = StubRefLookup.fixtures()
        let lookup = Self.lookup([yelp], cache: cache)
        await cache.storeLookup(Self.first.withoutDistance(), for: Self.first.ref)
        await lookup.stop()
        #expect(try await lookup.place(Self.first.ref) == Self.first.withoutDistance())
        await #expect(throws: CancellationError.self) { try await lookup.place(Self.second.ref) }
        #expect(yelp.asked.isEmpty)
    }

    /// `stop()` waits for every ask that has not ended, also one no lookup
    /// waits on any more (its lookups left, so it is no longer shared).
    @Test func stopWaitsForAnAskNoLookupWaitsOn() async throws {
        let finish = Latch()
        let yelp = StubRefLookup { _ in
            await finish.wait()
            throw CancellationError()
        }
        let lookup = Self.lookup([yelp])
        let leaving = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("Yelp asked once") { yelp.asked.count == 1 }
        leaving.cancel()
        try await Wait.until("no lookup waiting on the first place") { await lookup.lookupsWaiting(on: Self.first.ref) == 0 }

        let stopping = Task {
            await lookup.stop()
            return await lookup.runningAskCount
        }
        try await Wait.until("the first stop started") { await lookup.stopsStarted == 1 }
        finish.open()
        #expect(await stopping.value == 0)
    }

    /// An ask that ends because `stop()` cancelled it records nothing,
    /// whatever the provider throws on cancel (`cancelledAskErrors`): after
    /// `restart()` the same ref is asked again.
    @Test(arguments: cancelledAskErrors.indices)
    func aStoppedAskRecordsNothing(_ index: Int) async throws {
        let thrown = Self.cancelledAskErrors[index]
        let failing = Shared(true)
        let cancelled = Latch()
        let yelp = StubRefLookup { _ in
            guard failing.current else { return Self.first }
            await withTaskCancellationHandler {
                await cancelled.wait()
            } onCancel: {
                cancelled.open()
            }
            throw thrown
        }
        let lookup = Self.lookup([yelp])
        let asking = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("Yelp asked once") { yelp.asked.count == 1 }
        await lookup.stop()
        await #expect(throws: CancellationError.self) { try await asking.value }
        #expect(await lookup.rememberedFailureCount == 0)

        failing.set(false)
        await lookup.restart()
        #expect(try await lookup.place(Self.first.ref) == Self.first.withoutDistance())
        #expect(yelp.asked == [Self.first.ref, Self.first.ref])
    }

    /// A `restart()` while a `stop()` still waits on its asks waits for
    /// those asks too, so no ask starts before every stopped one has ended.
    @Test func restartWaitsForARunningStop() async throws {
        let finish = Latch()
        let yelp = StubRefLookup { _ in
            await finish.wait()
            throw CancellationError()
        }
        let lookup = Self.lookup([yelp])
        let asking = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("Yelp asked once") { yelp.asked.count == 1 }
        let stopping = Task { await lookup.stop() }
        try await Wait.until("the first stop started") { await lookup.stopsStarted == 1 }
        let restarting = Task { await lookup.restart() }
        try await Wait.until("a restart waiting") { await lookup.restartsWaiting == 1 }
        #expect(await lookup.isStopped)

        finish.open()
        await stopping.value
        await restarting.value
        #expect(!(await lookup.isStopped))
        await #expect(throws: CancellationError.self) { try await asking.value }
    }

    /// A `stop()` called while a `restart()` waits wins: the lookup stays
    /// stopped.
    @Test func aStopCalledDuringARestartWins() async throws {
        let finish = Latch()
        let yelp = StubRefLookup { _ in
            await finish.wait()
            throw CancellationError()
        }
        let lookup = Self.lookup([yelp])
        let asking = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("Yelp asked once") { yelp.asked.count == 1 }
        let firstStop = Task { await lookup.stop() }
        try await Wait.until("the first stop started") { await lookup.stopsStarted == 1 }
        let restarting = Task { await lookup.restart() }
        try await Wait.until("a restart waiting") { await lookup.restartsWaiting == 1 }
        let secondStop = Task { await lookup.stop() }
        try await Wait.until("the second stop started") { await lookup.stopsStarted == 2 }

        finish.open()
        await firstStop.value
        await restarting.value
        await secondStop.value
        #expect(await lookup.isStopped)
        await #expect(throws: CancellationError.self) { try await asking.value }
    }

    @Test func cancellationIsNoFailureAndPausesNothing() async throws {
        let cancelling = Shared(true)
        let yelp = StubRefLookup { _ in
            if cancelling.current { throw CancellationError() }
            return Self.first
        }
        let lookup = Self.lookup([yelp])
        await #expect(throws: CancellationError.self) { try await lookup.place(Self.first.ref) }
        cancelling.set(false)
        #expect(try await lookup.place(Self.first.ref) != nil)
        #expect(yelp.asked.count == 2)
    }

    /// Asks wait their turn one at a time and read the pause again in
    /// their turn, so lookups queued behind a 429 send nothing.
    @Test func lookupsQueuedBehindA429SendNothing() async throws {
        let (released, release) = AsyncStream<Void>.makeStream()
        let yelp = StubRefLookup { ref in
            guard ref == Self.first.ref else { return Self.second }
            for await _ in released { break }
            throw LookupRateLimit(wait: 120)
        }
        let lookup = Self.lookup([yelp])

        let limited = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("Yelp asked once") { yelp.asked.count == 1 }
        let queued = Task { try await lookup.place(Self.second.ref) }
        try await Wait.until("an ask waiting for the gate") { await lookup.asksWaitingForTheGate == 1 }
        release.yield()

        await #expect(throws: ProviderFailure.rateLimited) { try await limited.value }
        await #expect(throws: ProviderFailure.rateLimited) { try await queued.value }
        #expect(yelp.asked == [Self.first.ref])
    }

    /// A pause only grows: a failure during a 429 does not replace its
    /// wait, a shorter 429 does not cut it, and the failure still holds
    /// after the wait until `resume()`.
    @Test func aPauseIsOnlyLengthened() async throws {
        let clock = FixedElapsedClock()
        let yelp = StubRefLookup.fixtures()
        let lookup = Self.lookup([yelp], clock: clock)

        await lookup.pauseForRateLimit(.yelp, wait: 120)
        await lookup.pauseUntilResume(.yelp, after: .offline)
        await #expect(throws: ProviderFailure.rateLimited) { try await lookup.place(Self.first.ref) }
        await lookup.pauseForRateLimit(.yelp, wait: 10)
        clock.advance(by: 119)
        await #expect(throws: ProviderFailure.rateLimited) { try await lookup.place(Self.first.ref) }

        clock.advance(by: 1)
        await #expect(throws: ProviderFailure.offline) { try await lookup.place(Self.first.ref) }
        #expect(yelp.asked.isEmpty)
        await lookup.resume()
        #expect(try await lookup.place(Self.first.ref) != nil)
        #expect(yelp.asked == [Self.first.ref])
    }

    // MARK: R4: one ask per ref at a time

    /// Lookups of a ref while its ask runs share that ask. The cache keeps
    /// nothing here, so only the sharing stops a second ask.
    @Test func lookupsOfOneRefShareOneAsk() async throws {
        let (released, release) = AsyncStream<Void>.makeStream()
        let yelp = StubRefLookup { _ in
            for await _ in released { break }
            try Task.checkCancellation()
            return Self.first
        }
        let lookup = Self.lookup([yelp], cache: PlaceCache(lifetime: 0, clock: FixedElapsedClock()))

        let one = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("Yelp asked once") { yelp.asked.count == 1 }
        let two = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("two lookups waiting on the first place") { await lookup.lookupsWaiting(on: Self.first.ref) == 2 }
        release.yield()

        #expect(try await one.value == Self.first.withoutDistance())
        #expect(try await two.value == Self.first.withoutDistance())
        #expect(yelp.asked == [Self.first.ref])
    }

    /// A lookup cancelled while others wait on the same ask leaves the ask
    /// running for them.
    @Test func aCancelledLookupLeavesTheSharedAskToTheOthers() async throws {
        let (released, release) = AsyncStream<Void>.makeStream()
        let yelp = StubRefLookup { _ in
            for await _ in released { break }
            try Task.checkCancellation()
            return Self.first
        }
        let lookup = Self.lookup([yelp], cache: PlaceCache(lifetime: 0, clock: FixedElapsedClock()))

        let left = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("Yelp asked once") { yelp.asked.count == 1 }
        let stayed = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("two lookups waiting on the first place") { await lookup.lookupsWaiting(on: Self.first.ref) == 2 }
        left.cancel()
        try await Wait.until("one lookup waiting on the first place") { await lookup.lookupsWaiting(on: Self.first.ref) == 1 }
        release.yield()

        await #expect(throws: CancellationError.self) { try await left.value }
        #expect(try await stayed.value == Self.first.withoutDistance())
        #expect(yelp.asked == [Self.first.ref])
    }

    // MARK: R3: a search goes first

    /// A search held open until `ends` opens, and once it has begun.
    private static func runningSearch(_ activity: SearchActivity, until ends: Latch) async throws -> Task<Void, Never> {
        let search = Task { await activity.marking { await ends.wait() } }
        try await Wait.until("a search running") { await activity.searchesRunning > 0 }
        return search
    }

    /// The mark ends whether the search returns or throws.
    @Test func aMarkEndsWhetherTheSearchReturnsOrThrows() async {
        let activity = SearchActivity()
        let value = await activity.marking { 7 }
        #expect(value == 7)
        #expect(await activity.searchesRunning == 0)
        await #expect(throws: CancellationError.self) {
            try await activity.marking { () async throws -> Int in throw CancellationError() }
        }
        #expect(await activity.searchesRunning == 0)
    }

    /// Waiters wake only when every overlapping search has ended.
    @Test func waitersWakeOnlyWhenEverySearchHasEnded() async throws {
        let activity = SearchActivity()
        let firstEnds = Latch()
        let secondEnds = Latch()
        let one = try await Self.runningSearch(activity, until: firstEnds)
        let two = Task { await activity.marking { await secondEnds.wait() } }
        try await Wait.until("two searches running") { await activity.searchesRunning == 2 }
        let woke = Shared(false)
        let waiter = Task {
            await activity.idle()
            woke.set(true)
        }
        try await Wait.until("one lookup waiting for the search") { await activity.waiterCount == 1 }

        firstEnds.open()
        await one.value
        #expect(await activity.waiterCount == 1)
        #expect(!woke.current)

        secondEnds.open()
        await two.value
        await waiter.value
        #expect(woke.current)
        #expect(await activity.searchesRunning == 0)
    }

    @Test func aLookupWaitsForARunningSearch() async throws {
        let activity = SearchActivity()
        let yelp = StubRefLookup.fixtures()
        let lookup = Self.lookup([yelp], activity: activity)
        let searchEnds = Latch()
        let search = try await Self.runningSearch(activity, until: searchEnds)

        let task = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("one lookup waiting for the search") { await activity.waiterCount == 1 }
        #expect(yelp.asked.isEmpty)

        searchEnds.open()
        await search.value
        #expect(try await task.value != nil)
        #expect(yelp.asked == [Self.first.ref])
    }

    /// An ask reads the cache again in its turn: a place filed while it
    /// waited (as a search's answer would) answers, and the provider is
    /// not asked.
    @Test func anAskReadsTheCacheAgainInItsTurn() async throws {
        let activity = SearchActivity()
        let cache = PlaceCache(clock: FixedElapsedClock())
        let yelp = StubRefLookup.fixtures()
        let lookup = Self.lookup([yelp], cache: cache, activity: activity)
        let searchEnds = Latch()
        let search = try await Self.runningSearch(activity, until: searchEnds)

        let task = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("one lookup waiting for the search") { await activity.waiterCount == 1 }
        await cache.storeLookup(Self.first.withoutDistance(), for: Self.first.ref)
        searchEnds.open()
        await search.value

        #expect(try await task.value == Self.first.withoutDistance())
        #expect(yelp.asked.isEmpty)
    }

    /// What a provider may throw as its ask is cancelled: a ref failure, a
    /// service failure, a 429 and an error of no known kind. Each would be
    /// recorded a different way if the ask had not been cancelled.
    static let cancelledAskErrors: [any Error] = [
        ProviderFailure.malformed, ProviderFailure.timeout, LookupRateLimit(wait: 120), URLError(.badServerResponse),
    ]

    /// An ask that ends cancelled because every lookup on it left records
    /// nothing, whatever the provider throws: no ref failure and no pause.
    /// A lookup of the same ref queued behind it asks for itself.
    @Test(arguments: cancelledAskErrors.indices)
    func anAskThatEndsCancelledRecordsNothing(_ index: Int) async throws {
        let thrown = Self.cancelledAskErrors[index]
        let release = Latch()
        let calls = Shared(0)
        let yelp = StubRefLookup { ref in
            calls.update { $0 += 1 }
            guard calls.current == 1 else { return PlaceFixtures.yelp.first { $0.ref == ref } }
            await release.wait()
            throw thrown
        }
        let lookup = Self.lookup([yelp])
        let leaving = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("Yelp asked once") { yelp.asked.count == 1 }
        leaving.cancel()
        try await Wait.until("no lookup waiting on the first place") { await lookup.lookupsWaiting(on: Self.first.ref) == 0 }

        let queued = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("an ask waiting for the gate") { await lookup.asksWaitingForTheGate == 1 }
        release.open()
        await #expect(throws: CancellationError.self) { try await leaving.value }
        #expect(try await queued.value == Self.first.withoutDistance())
        #expect(await lookup.rememberedFailureCount == 0)
        #expect(yelp.asked == [Self.first.ref, Self.first.ref])
    }

    @Test func aLookupCancelledWhileWaitingAsksNothing() async throws {
        let activity = SearchActivity()
        let yelp = StubRefLookup.fixtures()
        let lookup = Self.lookup([yelp], activity: activity)
        let searchEnds = Latch()
        let search = try await Self.runningSearch(activity, until: searchEnds)

        let task = Task { try await lookup.place(Self.first.ref) }
        try await Wait.until("one lookup waiting for the search") { await activity.waiterCount == 1 }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(yelp.asked.isEmpty)
        // The cancel did not pause anything.
        searchEnds.open()
        await search.value
        #expect(try await lookup.place(Self.first.ref) != nil)
    }

    /// A search that ends normally ends its mark, so later lookups do not
    /// wait for ever.
    @Test func aSearchThatEndsNormallyEndsItsMark() async throws {
        let activity = SearchActivity()
        let coordinator = RestaurantSearchCoordinator(
            providers: [FixtureProvider.yelp()],
            location: FixedLocationService(authorization: .authorized),
            geocoder: FixedGeocoder(),
            reachability: FixedReachability(online: true),
            cache: nil,
            activity: activity
        )
        // `search` throws only on cancellation, so a return is the normal end.
        _ = try await coordinator.search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        #expect(await activity.searchesRunning == 0)
    }

    @Test func theCoordinatorMarksEverySearch() async throws {
        let activity = SearchActivity()
        let yelp = FixtureProvider.yelp(.waitsUntilCancelled)
        let coordinator = RestaurantSearchCoordinator(
            providers: [yelp],
            location: FixedLocationService(authorization: .authorized),
            geocoder: FixedGeocoder(),
            reachability: FixedReachability(online: true),
            cache: nil,
            activity: activity
        )
        let task = Task {
            try await coordinator.search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        }
        try await Wait.until("Yelp queried") { !yelp.queries.isEmpty }
        try #require(yelp.queries.count == 1)
        #expect(await activity.searchesRunning == 1)

        task.cancel()
        _ = try? await task.value
        #expect(await activity.searchesRunning == 0)
    }
}

/// `YelpEdgeProvider.place(_:)` against the `op: "place"` contract
/// (supabase/README.md, "place lookup").
@Suite(.timeLimit(.minutes(1)))
struct YelpPlaceLookupTests {
    private static let ref = PlaceFixtures.yelp[0].ref

    private static let foundJSON = #"""
    {
      "source": "yelp",
      "place": {
        "id": "synthPho0000000000001a",
        "name": "Pho Synthetic One",
        "rating": 4.5,
        "reviewCount": 812,
        "price": "$$",
        "distanceM": null,
        "lat": 37.78412,
        "lng": -122.41893,
        "address": "100 Example St, San Francisco, CA 94102",
        "categories": ["Vietnamese", "Noodles"],
        "url": "https://www.yelp.com/biz/synthPho0000000000001a",
        "isClosedNow": false
      },
      "attribution": { "text": "Results from Yelp", "url": "https://www.yelp.com" }
    }
    """#

    private static func provider(
        _ transport: StubTransport,
        attestor: any AppAttesting = NoAppAttest(),
        clock: any ServiceClock = SystemClock()
    ) -> YelpEdgeProvider {
        YelpEdgeProvider(
            config: TestValues.config, installID: TestValues.installID, transport: transport,
            attestor: attestor, clock: clock
        )
    }

    @Test func aFoundPlaceDecodesWithoutDistance() async throws {
        let transport = StubTransport(always: StubTransport.status(200, json: Self.foundJSON))
        let found = try #require(try await Self.provider(transport).place(Self.ref))
        #expect(found == PlaceFixtures.yelp[0].withoutDistance())
        #expect(transport.callCount == 1)
    }

    @Test func aNullPlaceIsNil() async throws {
        let transport = StubTransport(always: StubTransport.status(200, json: #"{"source":"yelp","place":null}"#))
        #expect(try await Self.provider(transport).place(Self.ref) == nil)
    }

    /// A place under another id is never filed under the asked ref.
    @Test func aPlaceUnderAnotherIdIsMalformed() async throws {
        let other = Self.foundJSON.replacingOccurrences(of: #""id": "synthPho0000000000001a""#, with: #""id": "otherId""#)
        let transport = StubTransport(always: StubTransport.status(200, json: other))
        await #expect(throws: ProviderFailure.malformed) { try await Self.provider(transport).place(Self.ref) }

        let cache = PlaceCache(clock: FixedElapsedClock())
        let lookup = LivePlaceLookup(providers: [Self.provider(transport)], cache: cache, activity: SearchActivity())
        await #expect(throws: ProviderFailure.malformed) { try await lookup.place(Self.ref) }
        #expect(await cache.refCount == 0)
    }

    static let malformed = [
        "not json",
        #"{"source":"apple","place":null}"#,
        #"{"source":"yelp","place":{"id":"otherId","name":"  "}}"#,
    ]

    /// The asked business in a row no view may draw (a blank id aside, which
    /// is another business) is an answer about it: nil, filed like "gone".
    /// The function sends `null` for each.
    @Test(arguments: YelpEdgeProviderTests.unshowableRows.keys.sorted().filter({ $0 != "blank id" }))
    func theAskedBusinessThatCannotBeShownIsGone(_ label: String) async throws {
        let changes = try #require(YelpEdgeProviderTests.unshowableRows[label])
        let json = #"{"source":"yelp","place":"# + YelpEdgeProviderTests.yelpRow(id: Self.ref.id, changes) + "}"
        let transport = StubTransport(always: StubTransport.status(200, json: json))
        #expect(try await Self.provider(transport).place(Self.ref) == nil)

        let cache = PlaceCache(clock: FixedElapsedClock())
        let lookup = LivePlaceLookup(providers: [Self.provider(transport)], cache: cache, activity: SearchActivity())
        #expect(try await lookup.place(Self.ref) == nil)
        #expect(await cache.lookedUp(Self.ref) == .gone)
    }

    @Test(arguments: malformed)
    func aBrokenAnswerIsMalformed(_ json: String) async {
        let transport = StubTransport(always: StubTransport.status(200, json: json))
        await #expect(throws: ProviderFailure.malformed) { try await Self.provider(transport).place(Self.ref) }
    }

    @Test func anIdTheFunctionWouldRefuseIsNeverSent() async throws {
        let transport = StubTransport()
        let odd = try PlaceRef(source: .yelp, id: "a/b")
        #expect(try await Self.provider(transport).place(odd) == nil)
        #expect(transport.callCount == 0)
    }

    @Test func aRefOfAnotherSourceIsRefusedWithoutAnyRequest() async throws {
        let transport = StubTransport()
        let apple = try #require(PlaceFixtures.apple.first { $0.hasStableID })
        await #expect(throws: ProviderFailure.badRequest) { try await Self.provider(transport).place(apple.ref) }
        #expect(transport.callCount == 0)
    }

    @Test func noConfigFailsWithoutAnyRequest() async {
        let transport = StubTransport()
        let yelp = YelpEdgeProvider(config: nil, installID: TestValues.installID, transport: transport)
        await #expect(throws: ProviderFailure.notConfigured) { try await yelp.place(Self.ref) }
        #expect(transport.callCount == 0)
    }

    /// A lookup is signed and retried like a search: it shares the one
    /// send path and gate.
    @Test func aLookupIsSignedAndRetriedLikeASearch() async throws {
        let transport = StubTransport([TestValues.attestFailed], fallback: StubTransport.status(200, json: Self.foundJSON))
        let headers = ["x-wsie-key-id": "key-1", "x-wsie-assertion": "c2lnbmF0dXJl"]
        let attestor = StubAttestor(headers: headers)
        #expect(try await Self.provider(transport, attestor: attestor).place(Self.ref) != nil)
        #expect(transport.callCount == 2)
        #expect(attestor.bodies.first == transport.requests.first?.httpBody)
        #expect(transport.requests.first?.value(forHTTPHeaderField: "x-wsie-key-id") == "key-1")
        #expect(transport.requests.last?.value(forHTTPHeaderField: "x-wsie-key-id") == nil)
        #expect(attestor.invalidated == [TestValues.installID])
    }

    /// Statuses map as for a search (`YelpEdgeProviderTests.failures`), but
    /// a 429 carries its wait.
    @Test(arguments: YelpEdgeProviderTests.failures.indices)
    func eachFailureMapsAsForASearch(_ index: Int) async {
        let (responder, expected) = YelpEdgeProviderTests.failures[index]
        guard expected != .rateLimited else { return }
        let transport = StubTransport(always: responder)
        await #expect(throws: expected) { try await Self.provider(transport).place(Self.ref) }
    }

    @Test func a429CarriesItsRetryAfter() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cases: [([String: String], TimeInterval)] = [
            (["Retry-After": "120"], 120),
            ([:], RateLimitWait.defaultRetryAfter),
            // Past the server's day end: cut to it plus the margin.
            (["Retry-After": "\(3 * 86_400)"], RateLimitWait.secondsUntilUTCDayEnds(now) + RateLimitWait.dayEndMargin),
        ]
        for (headers, wait) in cases {
            let transport = StubTransport(always: StubTransport.status(429, json: #"{"error":"rate_limited"}"#, headers: headers))
            do {
                _ = try await Self.provider(transport, clock: FixedClock(now)).place(Self.ref)
                Issue.record("no throw for \(headers)")
            } catch let limit as LookupRateLimit {
                #expect(limit.wait == wait, "\(headers)")
            } catch {
                Issue.record("\(error) for \(headers)")
            }
        }
    }

    /// Each reason's failure, written out (app spec 6.3, R2), so a change to
    /// `UpstreamReason.failure` fails here. A reason missing from it fails
    /// `anUpstreamReasonPausesLookupsAndRemembersNoRef`.
    static let reasonFailures: [UpstreamReason: ProviderFailure] = [
        .yelpRateLimited: .rateLimited,
        .yelpKeyRefused: .notConfigured,
        .yelpUnreachable: .timeout,
    ]

    /// An `upstream` with a reason is about the service: it throws that
    /// reason's failure. Without one, with one this build does not know, or
    /// on another status or code, the reason is not read.
    @Test func anUpstreamReasonMapsToItsServiceFailure() async {
        var cases: [(Int, String, ProviderFailure)] = Self.reasonFailures.map {
            (502, #"{"error":"upstream","reason":"\#($0.key.rawValue)"}"#, $0.value)
        }
        cases += [
            (502, #"{"error":"upstream"}"#, .server(status: 502)),
            (502, #"{"error":"upstream","reason":"yelp_something_new"}"#, .server(status: 502)),
            (502, #"{"error":"upstream","reason":5}"#, .server(status: 502)),
            // A reason on another code or another status is not read.
            (502, #"{"error":"not_configured","reason":"yelp_rate_limited"}"#, .server(status: 502)),
            (500, #"{"error":"upstream","reason":"yelp_rate_limited"}"#, .server(status: 500)),
            // A reason that is not text still leaves the code readable.
            (503, #"{"error":"not_configured","reason":5}"#, .notConfigured),
        ]
        for (status, json, expected) in cases {
            let transport = StubTransport(always: StubTransport.status(status, json: json))
            await #expect(throws: expected, "\(status) \(json)") { try await Self.provider(transport).place(Self.ref) }
        }
    }

    /// Every reason pauses Yelp lookups until `resume()` and is held against
    /// no ref: after `resume()` the same ref is asked again.
    @Test(arguments: UpstreamReason.allCases)
    func anUpstreamReasonPausesLookupsAndRemembersNoRef(_ reason: UpstreamReason) async throws {
        let failure = try #require(Self.reasonFailures[reason])
        let transport = StubTransport(
            [StubTransport.status(502, json: #"{"error":"upstream","reason":"\#(reason.rawValue)"}"#)],
            fallback: StubTransport.status(200, json: Self.foundJSON)
        )
        let lookup = LivePlaceLookup(
            providers: [Self.provider(transport)], cache: PlaceCache(clock: FixedElapsedClock()), activity: SearchActivity()
        )
        await #expect(throws: failure) { try await lookup.place(Self.ref) }
        await #expect(throws: failure) { try await lookup.place(PlaceFixtures.yelp[1].ref) }
        #expect(transport.callCount == 1)
        #expect(await lookup.rememberedFailureCount == 0)
        await lookup.resume()
        #expect(try await lookup.place(Self.ref) != nil)
        #expect(transport.callCount == 2)
    }

    /// The function deployed before the lookup refuses `op: "place"` with
    /// 400. A refused ref is remembered; the second refused ref pauses
    /// lookups until `resume()`, and refused refs are not asked again
    /// that day.
    @Test func aFunctionWithoutTheLookupPausesLookups() async throws {
        let transport = StubTransport(always: StubTransport.status(400, json: #"{"error":"bad_request"}"#))
        let lookup = LivePlaceLookup(
            providers: [Self.provider(transport)], cache: PlaceCache(clock: FixedElapsedClock()), activity: SearchActivity()
        )
        // Two refs refused: the second pauses the source.
        await #expect(throws: ProviderFailure.badRequest) { try await lookup.place(Self.ref) }
        await #expect(throws: ProviderFailure.badRequest) { try await lookup.place(PlaceFixtures.yelp[1].ref) }
        await #expect(throws: ProviderFailure.badRequest) { try await lookup.place(PlaceFixtures.yelp[2].ref) }
        #expect(transport.callCount == 2)
        // After `resume()` the refused refs are not asked again; a new one is.
        await lookup.resume()
        await #expect(throws: ProviderFailure.badRequest) { try await lookup.place(Self.ref) }
        #expect(transport.callCount == 2)
        await #expect(throws: ProviderFailure.badRequest) { try await lookup.place(PlaceFixtures.yelp[2].ref) }
        #expect(transport.callCount == 3)
    }

    @Test func a429FromTheFunctionPausesUntilItsRetryAfter() async throws {
        let transport = StubTransport(
            [StubTransport.status(429, json: #"{"error":"rate_limited"}"#, headers: ["Retry-After": "90"])],
            fallback: StubTransport.status(200, json: Self.foundJSON)
        )
        let clock = FixedElapsedClock()
        let lookup = LivePlaceLookup(
            providers: [Self.provider(transport)], cache: PlaceCache(clock: clock), activity: SearchActivity(), clock: clock
        )
        await #expect(throws: ProviderFailure.rateLimited) { try await lookup.place(Self.ref) }
        clock.advance(by: 89)
        await #expect(throws: ProviderFailure.rateLimited) { try await lookup.place(Self.ref) }
        #expect(transport.callCount == 1)
        clock.advance(by: 1)
        #expect(try await lookup.place(Self.ref) != nil)
        #expect(transport.callCount == 2)
    }

    @Test func theBusinessPageIsBuiltFromTheIdAlone() throws {
        #expect(YelpLinks.businessPage(for: Self.ref)?.absoluteString == "https://www.yelp.com/biz/synthPho0000000000001a")
        #expect(YelpLinks.businessPage(for: try PlaceRef(source: .yelp, id: "a/b")) == nil)
        #expect(YelpLinks.businessPage(for: try PlaceRef(source: .yelp, id: "a?b")) == nil)
        let apple = try #require(PlaceFixtures.apple.first { $0.hasStableID })
        #expect(YelpLinks.businessPage(for: apple.ref) == nil)
    }
}

/// `ApplePlaceLookup` with MapKit stubbed out.
@Suite(.timeLimit(.minutes(1)))
struct ApplePlaceLookupTests {
    struct StubMapItems: MapItemLookingUp {
        let answer: @Sendable (String) throws -> LocalSearchHit?

        func mapItem(id: String) async throws -> LocalSearchHit? {
            try answer(id)
        }
    }

    private static let saved = PlaceFixtures.apple[0]

    private static func hit(name: String = "Sample Noodle House", placeID: String? = "I0000000000000A01") -> LocalSearchHit {
        LocalSearchHit(
            name: name,
            coordinate: GeoPoint(latitude: 37.78440, longitude: -122.41580),
            address: "10 Example St",
            website: URL(string: "https://example.com"),
            placeID: placeID
        )
    }

    @Test func aFoundItemIsThePlaceUnderTheAskedRef() async throws {
        let asked = Shared<[String]>([])
        let lookup = ApplePlaceLookup(local: StubMapItems { id in
            asked.update { $0.append(id) }
            // Apple may answer under a newer id; the asked ref stands.
            return Self.hit(placeID: "I0000000000000NEW")
        })
        let found = try #require(try await lookup.place(Self.saved.ref))
        #expect(asked.current == [Self.saved.ref.id])
        #expect(found.ref == Self.saved.ref)
        #expect(found.name == "Sample Noodle House")
        #expect(found.distanceMeters == nil)
        #expect(found.coordinate == GeoPoint(latitude: 37.78440, longitude: -122.41580))
        #expect(found.address == "10 Example St")
        #expect(found.link == URL(string: "https://example.com"))
        #expect(found.rating == nil)
    }

    @Test func noItemOrABlankNameIsNil() async throws {
        #expect(try await ApplePlaceLookup(local: StubMapItems { _ in nil }).place(Self.saved.ref) == nil)
        #expect(try await ApplePlaceLookup(local: StubMapItems { _ in Self.hit(name: " ") }).place(Self.saved.ref) == nil)
    }

    @Test func notFoundIsNil() async throws {
        let lookup = ApplePlaceLookup(local: StubMapItems { _ in throw MKError(.placemarkNotFound) })
        #expect(try await lookup.place(Self.saved.ref) == nil)
    }

    static let failures: [(@Sendable () -> any Error, ProviderFailure)] = [
        ({ MKError(.serverFailure) }, .unavailable),
        ({ MKError(.loadingThrottled) }, .rateLimited),
        ({ MKError(.serverFailure, userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet)]) }, .offline),
        ({ URLError(.timedOut) }, .timeout),
    ]

    @Test(arguments: failures.indices)
    func mapKitErrorsMapAsForASearch(_ index: Int) async {
        let (error, expected) = Self.failures[index]
        let lookup = ApplePlaceLookup(local: StubMapItems { _ in throw error() })
        await #expect(throws: expected) { try await lookup.place(Self.saved.ref) }
    }

    @Test func cancellationStaysCancellation() async {
        let lookup = ApplePlaceLookup(local: StubMapItems { _ in throw CancellationError() })
        await #expect(throws: CancellationError.self) { try await lookup.place(Self.saved.ref) }
    }

    @Test func aRefOfAnotherSourceIsRefusedWithoutAsking() async {
        let lookup = ApplePlaceLookup(local: StubMapItems { _ in
            Issue.record("asked MapKit for a Yelp ref")
            return nil
        })
        await #expect(throws: ProviderFailure.badRequest) { try await lookup.place(PlaceFixtures.yelp[0].ref) }
    }

    @Test func aSyntheticRefAsksNothing() async throws {
        let madeUp = try #require(PlaceFixtures.apple.first { !$0.hasStableID })
        let lookup = ApplePlaceLookup(local: StubMapItems { _ in
            Issue.record("asked MapKit for a synthetic ref")
            return nil
        })
        #expect(try await lookup.place(madeUp.ref) == nil)
    }
}
