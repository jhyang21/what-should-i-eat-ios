import DishEngine
import Foundation
import GRDB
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
        try events.append(.accepted, dishId: "pho-bo", sessionId: "s1", mode: .guided, slot: "lunch")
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

    @Test("record takes only the kinds with no row of their own")
    func standaloneKinds() throws {
        // A saved meal logs `saved`, "I'm having this" logs `accepted` and
        // "Yes, I ate it" logs `confirmedEaten` (after `mayLearn`), each in
        // the transaction that writes its row. `record` cannot log them.
        let paired: Set<HistoryEvent.Kind> = [.saved, .accepted, .confirmedEaten]
        let standalone = TasteEventRepository.StandaloneKind.allCases.map(\.kind)
        #expect(Set(standalone).count == standalone.count)
        #expect(Set(standalone) == Set(HistoryEvent.Kind.allCases).subtracting(paired))
        let events = try Fixture.store().events
        for kind in TasteEventRepository.StandaloneKind.allCases {
            try events.record(kind, dishId: "pho-bo", sessionId: nil, mode: .guided)
        }
        #expect(try events.engineHistory().map(\.type) == standalone)
    }

    @Test("events with the same timestamp keep insertion order")
    func sameTimestampOrder() throws {
        let events = try Fixture.store().events
        for dish in ["a", "b", "c"] {
            try events.record(.impression, dishId: dish, sessionId: nil, mode: .guided)
        }
        #expect(try events.engineHistory().map(\.dishId) == ["a", "b", "c"])
    }

    @Test("events past the retention window are hidden on read and kept by writes")
    func ageWindowOnRead() throws {
        let clock = TestClock()
        let events = try Fixture.store(clock: clock, config: Fixture.config(maxAgeDays: 10)).events
        try events.append(.accepted, dishId: "old", sessionId: nil, mode: .guided)
        clock.advance(days: 11)
        #expect(try events.engineHistory().isEmpty)
        try events.append(.accepted, dishId: "new", sessionId: nil, mode: .guided)
        #expect(try events.count() == 2)
        #expect(try events.engineHistory().map(\.dishId) == ["new"])
    }

    @Test("a clock that jumps a year ahead and back does not cost the history")
    func clockJumpKeepsHistory() throws {
        let clock = TestClock()
        let events = try Fixture.store(clock: clock).events
        try events.append(.confirmedEaten, dishId: "pho-bo", sessionId: nil, mode: .guided)
        clock.advance(days: 400)
        try events.append(.accepted, dishId: "ramen", sessionId: nil, mode: .guided)
        clock.advance(days: -400, seconds: 60)
        #expect(try events.engineHistory().map(\.dishId) == ["pho-bo"])
        #expect(try events.count() == 2)
    }

    @Test("pruneExpired deletes an expired event once enough days of activity follow its expiry")
    func pruneExpired() throws {
        let clock = TestClock()
        let events = try Fixture.store(clock: clock, config: Fixture.config(maxAgeDays: 10)).events
        #expect(try events.pruneExpired() == 0)
        try events.append(.accepted, dishId: "old", sessionId: nil, mode: .guided)
        clock.advance(days: 10)
        for day in 1...EventRetention.pruneEvidenceDays {
            #expect(try events.pruneExpired() == 0, "pruned with \(day - 1) days of evidence")
            clock.advance(days: 1)
            try events.append(.accepted, dishId: "new-\(day)", sessionId: nil, mode: .guided)
        }
        #expect(try events.pruneExpired() == 1)
        #expect(try events.engineHistory().map(\.dishId) == ["new-1", "new-2", "new-3"])
    }

    /// Five accepted events, then one impression under a clock 400 days
    /// ahead: the setup for the evidence tests.
    static func jumpedClock() throws -> (TasteEventRepository, TestClock) {
        let clock = TestClock()
        let events = try Fixture.store(clock: clock).events
        for dish in ["a", "b", "c", "d", "e"] {
            try events.append(.accepted, dishId: dish, sessionId: nil, mode: .guided)
        }
        clock.advance(days: 400)
        try events.record(.impression, dishId: "f", sessionId: nil, mode: .guided)
        return (events, clock)
    }

    @Test("one session under a clock set far ahead prunes nothing; days of activity after it do")
    func pruneNeedsSustainedEvidence() throws {
        let (events, clock) = try Self.jumpedClock()
        #expect(try events.pruneExpired() == 0)
        #expect(try events.count() == 6)

        for day in 1...3 {
            clock.advance(days: 1)
            try events.record(.impression, dishId: "later-\(day)", sessionId: nil, mode: .guided)
        }
        #expect(try events.pruneExpired() == 5)
        #expect(try events.count() == 4)
        let kept = try events.database.read { db in try TasteEventRepository.activityDays(db) }
        #expect(kept.count == EventRetention.pruneEvidenceDays)
        #expect(kept == kept.sorted(by: >))
    }

    @Test("a clock set back never prunes")
    func clockSetBackNeverPrunes() throws {
        let (events, clock) = try Self.jumpedClock()
        for _ in 1...3 {
            clock.advance(days: 1)
            try events.record(.impression, dishId: "later", sessionId: nil, mode: .guided)
        }
        // Back to the first day: the days on record would allow the prune,
        // but at the clock's time the old events are inside the window.
        clock.advance(days: -403)
        #expect(try events.pruneExpired() == 0)
        #expect(try events.count() == 9)
        clock.advance(days: 403)
        #expect(try events.pruneExpired() == 5)
    }

    @Test("a day recorded under a clock set ahead never stands in for a real day")
    func aheadDayIsNotEvidence() throws {
        let (events, clock) = try Self.jumpedClock()
        // The clock is put right: one day past the old events' expiry.
        clock.advance(days: -34)
        for day in 1...3 {
            try events.record(.impression, dishId: "real-\(day)", sessionId: nil, mode: .guided)
            #expect(try events.pruneExpired() == (day < 3 ? 0 : 5), "after \(day) real days")
            clock.advance(days: 1)
        }
        #expect(try events.database.read { db in try TasteEventRepository.activityDays(db) }.count == 3)
    }

    /// A live start's history, the way the app starts a session.
    static func liveStart(_ store: DataStore) throws -> [String] {
        try store.startSession(timeZone: .gmt, seed: 1).context.history.map(\.dishId)
    }

    @Test("writes only append; a live start keeps at most maxEvents, most recently recorded first")
    func countRetention() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 3))
        for dish in ["a", "b", "c", "d", "e"] {
            try store.events.append(.accepted, dishId: dish, sessionId: nil, mode: .guided)
            clock.advance(seconds: 1)
        }
        #expect(try store.events.count() == 5)
        #expect(try Self.liveStart(store) == ["c", "d", "e"])
        #expect(try store.events.count() == 3)
    }

    @Test("the count cap does not keep an event stamped ahead over ones recorded after it")
    func countCapIgnoresFutureStamps() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 3))
        clock.advance(days: 400)
        try store.events.append(.accepted, dishId: "ahead", sessionId: nil, mode: .guided)
        clock.advance(days: -400)
        for dish in ["a", "b", "c"] {
            clock.advance(seconds: 1)
            try store.events.append(.accepted, dishId: dish, sessionId: nil, mode: .guided)
        }
        #expect(try Self.liveStart(store) == ["a", "b", "c"])
        #expect(try store.events.count() == 3)
    }

    @Test("the count cap drops impressions before any event that carries a signal")
    func impressionsGoFirst() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 4))
        try store.events.record(.rejected, dishId: "oldest-signal", sessionId: nil, mode: .guided)
        for dish in ["i1", "i2", "i3", "i4"] {
            clock.advance(seconds: 1)
            try store.events.record(.impression, dishId: dish, sessionId: nil, mode: .guided)
        }
        clock.advance(seconds: 1)
        try store.events.append(.saved, dishId: "saved", sessionId: nil, mode: .guided)
        #expect(try Self.liveStart(store) == ["oldest-signal", "i3", "i4", "saved"])
    }

    @Test("a heavy user's eaten and saved events survive hundreds of sessions")
    func heavyUserKeepsSignals() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        var eaten = 0
        var saved = 0
        for session in 0..<300 {
            _ = try store.startSession(timeZone: .gmt, seed: UInt64(session))
            let sessionId = "s\(session)"
            for shown in 0..<8 {
                try store.events.record(.impression, dishId: "d\(shown)", sessionId: sessionId, mode: .guided)
            }
            let meal = try store.history.record(dishId: "d0", sessionId: sessionId, mode: .guided)
            try store.history.confirm(meal.id, ate: true)
            eaten += 1
            if session.isMultiple(of: 10) {
                try store.savedMeals.save(dishId: "d\(session)", sessionId: sessionId, mode: .guided)
                saved += 1
            }
            clock.advance(hours: 20)
        }
        let history = try store.startSession(timeZone: .gmt, seed: 300).context.history
        #expect(try store.events.count() == EngineConfig.default.historyMax)
        #expect(history.count(where: { $0.type == .confirmedEaten }) == eaten)
        #expect(history.count(where: { $0.type == .saved }) == saved)
        #expect(history.count(where: { $0.type == .accepted }) == eaten)
        // The newest session's impressions are still there.
        #expect(history.suffix(10).count(where: { $0.type == .impression }) == 8)
    }

    @Test("events stamped after the clock's time are not handed to the engine")
    func futureEventsSkipped() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        try store.events.append(.accepted, dishId: "a", sessionId: nil, mode: .guided)
        let earlier = TasteEventRepository(
            database: store.database, clock: .fixed(Fixture.start.addingTimeInterval(-60)),
            retention: EventRetention(config: .default))
        #expect(try earlier.engineHistory().isEmpty)
        #expect(try store.events.engineHistory().count == 1)
    }

    @Test("kinds and modes this build does not know never crowd out known events")
    func unknownValuesFilteredBeforeLimit() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 2))
        try store.events.append(.accepted, dishId: "known", sessionId: nil, mode: .guided)
        let time = Fixture.start.timeIntervalSince1970 + 1
        try store.database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO taste_event (uid, dish_id, kind, occurred_at, mode)
                    VALUES ('new-1', 'x', 'liked', ?, 'guided'), ('new-2', 'x', 'accepted', ?, 'later')
                    """,
                arguments: [time, time])
        }
        clock.advance(seconds: 2)
        #expect(try store.events.engineHistory().map(\.dishId) == ["known"])
    }

    @Test("forget dish deletes only that dish's events")
    func forgetDish() throws {
        let events = try Fixture.store().events
        try events.append(.accepted, dishId: "a", sessionId: nil, mode: .guided)
        try events.append(.saved, dishId: "a", sessionId: nil, mode: .guided)
        try events.append(.accepted, dishId: "b", sessionId: nil, mode: .guided)
        try events.forgetDish("a")
        #expect(try events.engineHistory().map(\.dishId) == ["b"])
    }

    @Test("the kinds dropped first are those the engine's signals weigh at zero")
    func zeroSignalKindsFromConfig() {
        #expect(EventRetention(config: .default).zeroSignalKinds == ["impression"])
        var config = EngineConfig.default
        config.signals["directions"] = 0
        #expect(EventRetention(config: config).zeroSignalKinds == ["directions", "impression"])
    }

    @Test("a store on disk keeps and reads what a non-default engine config says")
    func onDiskStoreUsesConfig() throws {
        let file = try TemporaryDatabaseFile()
        let clock = TestClock()
        let config = Fixture.config(maxEvents: 2, maxAgeDays: 10)
        let store = try DataStore.onDisk(url: file.url, clock: clock.wall, config: config)
        for dish in ["a", "b", "c"] {
            try store.events.append(.accepted, dishId: dish, sessionId: nil, mode: .guided)
            clock.advance(days: 4)
        }
        #expect(try store.events.count() == 3, "writes only append")
        _ = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(try store.events.count() == 2)
        // Now 12 days after "a", 8 after "b", 4 after "c": "b" is in the
        // 10-day window, "a" would not be.
        #expect(try store.events.engineHistory().map(\.dishId) == ["b", "c"])
        clock.advance(days: 3)
        #expect(try store.events.engineHistory().map(\.dishId) == ["c"])
    }
}
