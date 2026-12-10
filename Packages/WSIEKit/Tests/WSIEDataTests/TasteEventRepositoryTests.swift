import DishEngine
import Foundation
import Testing
@testable import WSIEData

@Suite("TasteEventRepository")
struct TasteEventRepositoryTests {
    @Test("events come back as HistoryEvent, oldest first, stamped by the clock")
    func recordsInOrder() throws {
        let clock = TestClock()
        let events = try Fixture.store(clock: clock).events
        try events.record(.impression, dishId: "pho-bo", sessionId: "s1", mode: .guided, slot: "lunch")
        clock.advance(seconds: 30)
        try events.record(.accepted, dishId: "pho-bo", sessionId: "s1", mode: .guided, slot: "lunch")
        clock.advance(hours: 1)
        try events.record(.rejected, dishId: "ramen", sessionId: nil, mode: .instant)

        let history = try events.engineHistory()
        #expect(history == [
            HistoryEvent(dishId: "pho-bo", type: .impression, timestamp: Fixture.start, slot: "lunch", mode: .guided),
            HistoryEvent(dishId: "pho-bo", type: .accepted, timestamp: Fixture.start.addingTimeInterval(30),
                         slot: "lunch", mode: .guided),
            HistoryEvent(dishId: "ramen", type: .rejected, timestamp: Fixture.start.addingTimeInterval(3630),
                         slot: nil, mode: .instant),
        ])
    }

    @Test("events with the same timestamp keep insertion order")
    func sameTimestampOrder() throws {
        let events = try Fixture.store().events
        for dish in ["a", "b", "c"] {
            try events.record(.impression, dishId: dish, sessionId: nil, mode: .guided)
        }
        #expect(try events.engineHistory().map(\.dishId) == ["a", "b", "c"])
    }

    @Test("events older than the retention window are dropped on read and pruned on write")
    func ageRetention() throws {
        let clock = TestClock()
        let events = try Fixture.store(clock: clock, retention: EventRetention(maxEvents: 1000, maxAgeDays: 10)).events
        try events.record(.accepted, dishId: "old", sessionId: nil, mode: .guided)
        clock.advance(days: 11)
        #expect(try events.engineHistory().isEmpty)
        #expect(try events.count() == 1)
        try events.record(.accepted, dishId: "new", sessionId: nil, mode: .guided)
        #expect(try events.count() == 1)
        #expect(try events.engineHistory().map(\.dishId) == ["new"])
    }

    @Test("the log keeps at most maxEvents, newest first")
    func countRetention() throws {
        let clock = TestClock()
        let events = try Fixture.store(clock: clock, retention: EventRetention(maxEvents: 3, maxAgeDays: 365)).events
        for dish in ["a", "b", "c", "d", "e"] {
            try events.record(.impression, dishId: dish, sessionId: nil, mode: .guided)
            clock.advance(seconds: 1)
        }
        #expect(try events.count() == 3)
        #expect(try events.engineHistory().map(\.dishId) == ["c", "d", "e"])
    }

    @Test("events stamped after the clock's time are not handed to the engine")
    func futureEventsSkipped() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        try store.events.record(.accepted, dishId: "a", sessionId: nil, mode: .guided)
        let earlier = TasteEventRepository(database: store.database, clock: .fixed(Fixture.start.addingTimeInterval(-60)))
        #expect(try earlier.engineHistory().isEmpty)
        #expect(try store.events.engineHistory().count == 1)
    }

    @Test("forget dish deletes only that dish's events")
    func forgetDish() throws {
        let events = try Fixture.store().events
        try events.record(.accepted, dishId: "a", sessionId: nil, mode: .guided)
        try events.record(.saved, dishId: "a", sessionId: nil, mode: .guided)
        try events.record(.accepted, dishId: "b", sessionId: nil, mode: .guided)
        try events.forgetDish("a")
        #expect(try events.engineHistory().map(\.dishId) == ["b"])
    }

    @Test("default retention matches the engine's config")
    func defaultRetention() {
        let config = EngineConfig.default
        #expect(EventRetention() == EventRetention(maxEvents: config.historyMax, maxAgeDays: config.historyDays))
    }
}
