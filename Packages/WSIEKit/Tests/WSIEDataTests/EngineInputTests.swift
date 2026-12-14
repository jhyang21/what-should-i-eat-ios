import DishCatalogue
import DishEngine
import Foundation
import Testing
@testable import WSIEData

@Suite("Engine inputs")
struct EngineInputTests {
    @Test("the session context carries the store's restrictions, history, opener and time")
    func sessionContext() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let restrictions = RestrictionSettings(presets: ["vegetarian"], custom: ["coriander"])
        try store.restrictions.save(restrictions)
        try store.events.append(.accepted, dishId: "pho-bo", sessionId: "s1", mode: .guided, slot: "lunch")
        try store.settings.setPreviousOpener("warm-cold")
        clock.advance(days: 1)

        let timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let context = try store.sessionContext(timeZone: timeZone, region: Region(hemisphere: .south), seed: 42)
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

    @Test("a context as of a session's start reads the log as it stood then, by time, age and count")
    func contextAsOfStart() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 3, maxAgeDays: 10))
        let start = Fixture.start.addingTimeInterval(11 * 86_400)
        func event(_ dishId: String, at time: Date) throws {
            clock.advance(seconds: time.timeIntervalSince(clock.now))
            try store.events.append(.accepted, dishId: dishId, sessionId: nil, mode: .guided)
        }
        // Past the window counted from the start.
        try event("too-old", at: Fixture.start)
        // Inside the window from the start, though not from the read's time.
        try event("a", at: start.addingTimeInterval(-9 * 86_400))
        try event("b", at: start.addingTimeInterval(-86_400))
        try event("c", at: start.addingTimeInterval(-3600))
        // The session's own: at and after its start. Read at the clock's
        // time they would fill the three-event limit.
        try event("at-start", at: start)
        try event("after", at: start.addingTimeInterval(3600))
        try event("later", at: start.addingTimeInterval(2 * 86_400))

        let context = try store.sessionContext(startingAt: start, timeZone: .gmt, seed: 1)
        #expect(context.now == start)
        #expect(context.history.map(\.dishId) == ["a", "b", "c"])
        // The clock's own read is unchanged: it holds what the start left out.
        #expect(try store.sessionContext(timeZone: .gmt, seed: 1).history.map(\.dishId) == ["at-start", "after", "later"])
    }

    @Test("after Reset taste the context is a cold start with the restrictions kept")
    func coldStartAfterReset() throws {
        let store = try Fixture.store()
        try store.restrictions.save(RestrictionSettings(presets: ["vegan"]))
        try store.events.append(.confirmedEaten, dishId: "pho-bo", sessionId: nil, mode: .guided)
        try store.resetTaste()
        let context = try store.sessionContext(timeZone: .gmt, seed: 1)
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

        let context = try store.sessionContext(timeZone: .gmt, seed: 7)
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
