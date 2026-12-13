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
