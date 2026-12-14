import DishCatalogue
import DishEngine
import Foundation
import Testing
@testable import WSIEData

@Suite("Engine inputs")
struct EngineInputTests {
    @Test("a live start's context carries the store's restrictions, history, opener and time")
    func sessionContext() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let restrictions = RestrictionSettings(presets: ["vegetarian"], custom: ["coriander"])
        try store.restrictions.save(restrictions)
        try store.events.append(.accepted, dishId: "pho-bo", sessionId: "s1", mode: .guided, slot: "lunch")
        try store.settings.setPreviousOpener("warm-cold")
        clock.advance(days: 1)

        let timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let (context, mark) = try store.startSession(timeZone: timeZone, region: Region(hemisphere: .south), seed: 42)
        #expect(mark.startedAt == context.now)
        #expect(context.restrictions == restrictions)
        #expect(context.history == [
            HistoryEvent(dishId: "pho-bo", type: .accepted, timestamp: Fixture.start, slot: "lunch", mode: .guided),
        ])
        #expect(context.previousOpener == "warm-cold")
        #expect(context.now == Fixture.start.addingTimeInterval(86_400))
        #expect(context.timeZone == timeZone)
        #expect(context.region.hemisphere == .south)
        #expect(context.seed == 42)
        #expect(context.temperatureC == nil)
    }

    /// Appends a signal-carrying event at the clock's time, then moves the
    /// clock one second on.
    static func write(_ store: DataStore, _ clock: TestClock, _ dishId: String,
                      _ kind: HistoryEvent.Kind = .rejected) throws {
        try store.events.append(kind, dishId: dishId, sessionId: nil, mode: .guided)
        clock.advance(seconds: 1)
    }

    @Test("a rebuild reads, event for event, what the live start read, after the session writes past the cap")
    func rebuildAfterManyWrites() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 3))
        for dish in ["a", "b", "c", "d"] {
            try Self.write(store, clock, dish)
        }
        let (live, mark) = try store.startSession(timeZone: .gmt, seed: 1)
        // The cap was full: the live start trimmed to the newest three.
        #expect(live.history.map(\.dishId) == ["b", "c", "d"])
        #expect(try store.events.count() == 3)
        // The session's own signal-carrying writes, well past the cap.
        // Under a cap on every write they would delete b, c and d.
        for n in 0..<10 {
            try Self.write(store, clock, "in-session-\(n)")
        }
        #expect(try store.events.count() == 13, "writes only append")
        clock.advance(hours: 2)
        let rebuilt = try store.sessionContext(asOf: mark, timeZone: .gmt, seed: 1)
        #expect(rebuilt.history == live.history)
        #expect(rebuilt.now == live.now)
        // The next live start trims again.
        _ = try store.startSession(timeZone: .gmt, seed: 2)
        #expect(try store.events.count() == 3)
    }

    @Test("an event stamped before the start but written after it stays out of the rebuild")
    func backStampedWritesStayOut() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 2))
        let meal = try store.history.record(dishId: "chosen-earlier", sessionId: "s0", mode: .guided)
        clock.advance(seconds: 1)
        try Self.write(store, clock, "b")
        clock.advance(hours: 1)
        let (live, mark) = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(live.history.map(\.type) == [.accepted, .rejected])
        // "Yes, I ate it" in the session: `confirmedEaten` carries the
        // meal's chosen time, before the start.
        try store.history.confirm(meal.id, ate: true)
        // A clock set back, then put right.
        clock.advance(hours: -2)
        try Self.write(store, clock, "set-back")
        clock.advance(hours: 2)
        // Read by time alone, the newest two before the start would now be
        // the confirmation and b.
        let rebuilt = try store.sessionContext(asOf: mark, timeZone: .gmt, seed: 1)
        #expect(rebuilt.history == live.history)
    }

    @Test("an event written after Forget dish removed the newest row stays out of the rebuild")
    func idsAreNeverReused() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        try Self.write(store, clock, "a")
        try Self.write(store, clock, "b")
        let (live, mark) = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(live.history.map(\.dishId) == ["a", "b"])
        try store.events.forgetDish("b")
        // Stamped before the start, so only the id keeps it out. A reused
        // id (b's) would fall under the mark.
        clock.advance(seconds: -1)
        try Self.write(store, clock, "c")
        #expect(try store.sessionContext(asOf: mark, timeZone: .gmt, seed: 1).history.map(\.dishId) == ["a"])
    }

    @Test("the rebuild keeps the start's age window and limit, however late it runs")
    func rebuildKeepsWindowAndLimit() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 3, maxAgeDays: 10))
        let start = Fixture.start.addingTimeInterval(11 * 86_400)
        func event(_ dishId: String, at time: Date) throws {
            clock.advance(seconds: time.timeIntervalSince(clock.now))
            try store.events.append(.accepted, dishId: dishId, sessionId: nil, mode: .guided)
        }
        // Past the window at the start; too few days of activity to prune.
        try event("too-old", at: Fixture.start)
        try event("a", at: start.addingTimeInterval(-9 * 86_400))
        try event("b", at: start.addingTimeInterval(-86_400))
        try event("c", at: start.addingTimeInterval(-3600))
        clock.advance(seconds: start.timeIntervalSince(clock.now))
        let (live, mark) = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(live.history.map(\.dishId) == ["a", "b", "c"])
        #expect(try store.events.count() == 4, "too few days of activity after too-old's expiry to prune it")
        // Two days on, "a" is past the window counted from the clock, not
        // from the start; the rebuild still reads it.
        try event("next", at: start.addingTimeInterval(86_400))
        try event("later", at: start.addingTimeInterval(2 * 86_400))
        #expect(try store.sessionContext(asOf: mark, timeZone: .gmt, seed: 1).history == live.history)
        // The limit holds on the mark's read even with no trim before it.
        let untrimmed = HistoryMark(startedAt: clock.now, lastEventId: .max)
        let read = try store.database.read { db in try store.events.engineHistory(db, through: untrimmed) }
        #expect(read.map(\.dishId) == ["c", "next", "later"])
    }

    @Test("a live start prunes expired events once the days of activity allow it")
    func liveStartPrunes() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxAgeDays: 10))
        try Self.write(store, clock, "old")
        clock.advance(days: 10)
        for day in 1...EventRetention.pruneEvidenceDays {
            clock.advance(days: 1)
            try Self.write(store, clock, "new-\(day)")
        }
        #expect(try store.events.count() == 4, "a write deletes nothing")
        let (live, _) = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(try store.events.count() == 3)
        #expect(live.history.map(\.dishId) == ["new-1", "new-2", "new-3"])
    }

    @Test("a live start ends any earlier session: its snapshot goes")
    func liveStartClearsSnapshot() throws {
        let store = try Fixture.store()
        try store.sessionSnapshot.save(Data("earlier".utf8), epoch: try store.sessionSnapshot.epoch())
        _ = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(try store.sessionSnapshot.load() == nil)
    }

    @Test("after Reset taste a rebuild reads no history")
    func rebuildAfterReset() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        try Self.write(store, clock, "a")
        let (live, mark) = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(live.history.count == 1)
        try store.resetTaste()
        #expect(try store.sessionContext(asOf: mark, timeZone: .gmt, seed: 1).history.isEmpty)
    }

    @Test("after Reset taste the context is a cold start with the restrictions kept")
    func coldStartAfterReset() throws {
        let store = try Fixture.store()
        try store.restrictions.save(RestrictionSettings(presets: ["vegan"]))
        try store.events.append(.confirmedEaten, dishId: "pho-bo", sessionId: nil, mode: .guided)
        try store.resetTaste()
        let context = try store.startSession(timeZone: .gmt, seed: 1).context
        #expect(context.history.isEmpty)
        #expect(context.restrictions.presets == ["vegan"])
    }

    @Test("the bundled engine starts a session from a stored context")
    func engineAcceptsContext() throws {
        // Works at any catalogue size: the log may name dishes the catalogue
        // no longer has, and the engine must still accept it.
        let catalogue = try Catalogue.bundled()
        let dishId = catalogue.dishes.first?.id ?? "dish-not-in-catalogue"
        let store = try Fixture.store()
        try store.events.record(.impression, dishId: dishId, sessionId: "s1", mode: .guided)
        try store.events.append(.accepted, dishId: dishId, sessionId: "s1", mode: .guided)

        let context = try store.startSession(timeZone: .gmt, seed: 7).context
        let session = Engine(catalogue: catalogue).startSession(context: context)
        #expect(session.context.history.count == 2)
        if !catalogue.dishes.isEmpty, case .noDishes = session.nextStep {
            Issue.record("no restrictions are set, so some dish must be left")
        }
    }

    @Test("a store refuses an engine config the engine refuses")
    func invalidConfigRefused() throws {
        var config = EngineConfig.default
        config.historyMax = -1
        #expect(throws: EngineConfigError.self) { try Fixture.store(config: config) }
    }
}
