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
        let start = try store.startSession(timeZone: timeZone, region: Region(hemisphere: .south), seed: 42)
        #expect(start.mark.startedAt == start.context.now)
        #expect(start.context.restrictions == restrictions)
        #expect(start.context.history == [
            HistoryEvent(dishId: "pho-bo", type: .accepted, timestamp: Fixture.start, slot: "lunch", mode: .guided),
        ])
        #expect(start.context.previousOpener == "warm-cold")
        #expect(start.context.now == Fixture.start.addingTimeInterval(86_400))
        #expect(start.context.timeZone == timeZone)
        #expect(start.context.region.hemisphere == .south)
        #expect(start.context.seed == 42)
        #expect(start.context.temperatureC == nil)
    }

    /// Appends a signal-carrying event at the clock's time, then moves the
    /// clock one second on.
    static func write(_ store: DataStore, _ clock: TestClock, _ dishId: String) throws {
        try store.events.append(.rejected, dishId: dishId, sessionId: nil, mode: .guided)
        clock.advance(seconds: 1)
    }

    @Test("a rebuild reads, event for event, what the live start read, after the session writes past the cap")
    func rebuildAfterManyWrites() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 3))
        for dish in ["a", "b", "c", "d"] {
            try Self.write(store, clock, dish)
        }
        let live = try store.startSession(timeZone: .gmt, seed: 1)
        // The cap was full: the live start trimmed to the newest three.
        #expect(live.context.history.map(\.dishId) == ["b", "c", "d"])
        #expect(try store.events.count() == 3)
        // The session's own signal-carrying writes, well past the cap.
        // Under a cap on every write they would delete b, c and d.
        for n in 0..<10 {
            try Self.write(store, clock, "in-session-\(n)")
        }
        #expect(try store.events.count() == 13, "writes only append")
        clock.advance(hours: 2)
        let rebuilt = try store.sessionInput(asOf: live.mark, timeZone: .gmt, seed: 1)
        #expect(rebuilt.mark == live.mark)
        #expect(rebuilt.context.history == live.context.history)
        #expect(rebuilt.context.now == live.context.now)
    }

    @Test("an event stamped before the start but written after it stays out of the rebuild")
    func backStampedWritesStayOut() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 2))
        let meal = try store.history.record(dishId: "chosen-earlier", sessionId: "s0", mode: .guided)
        clock.advance(seconds: 1)
        try Self.write(store, clock, "b")
        clock.advance(hours: 1)
        let live = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(live.context.history.map(\.type) == [.accepted, .rejected])
        // "Yes, I ate it" in the session: `confirmedEaten` carries the
        // meal's chosen time, before the start.
        try store.history.confirm(meal.id, ate: true)
        // A clock set back, then put right.
        clock.advance(hours: -2)
        try Self.write(store, clock, "set-back")
        clock.advance(hours: 2)
        // Read by time alone, the newest two before the start would now be
        // the confirmation and b.
        let rebuilt = try store.sessionInput(asOf: live.mark, timeZone: .gmt, seed: 1)
        #expect(rebuilt.context.history == live.context.history)
    }

    @Test("an event written after Forget dish removed the newest row stays out of the rebuild")
    func idsAreNeverReused() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        try Self.write(store, clock, "a")
        try Self.write(store, clock, "b")
        let live = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(live.context.history.map(\.dishId) == ["a", "b"])
        try store.events.forgetDish("b")
        // Stamped before the start, so only the id keeps it out. A reused
        // id (b's) would fall under the mark.
        clock.advance(seconds: -1)
        try Self.write(store, clock, "c")
        #expect(try store.sessionInput(asOf: live.mark, timeZone: .gmt, seed: 1).context.history.map(\.dishId) == ["a"])
    }

    /// The cap does not bind here (ten allowed, three stored), so only the
    /// age window can keep "too-old" out of the read.
    @Test("the read keeps the start's age window, however late a rebuild runs")
    func rebuildKeepsWindow() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 10, maxAgeDays: 10))
        let start = Fixture.start.addingTimeInterval(11 * 86_400)
        func event(_ dishId: String, at time: Date) throws {
            clock.advance(seconds: time.timeIntervalSince(clock.now))
            try store.events.append(.accepted, dishId: dishId, sessionId: nil, mode: .guided)
        }
        // Past the window at the start; too few days of activity to prune.
        try event("too-old", at: Fixture.start)
        try event("a", at: start.addingTimeInterval(-9 * 86_400))
        try event("b", at: start.addingTimeInterval(-86_400))
        clock.advance(seconds: start.timeIntervalSince(clock.now))
        let live = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(try store.events.count() == 3, "too few days of activity after too-old's expiry to prune it")
        #expect(live.context.history.map(\.dishId) == ["a", "b"])
        // Two days on, "a" is past the window counted from the clock, not
        // from the start; the rebuild still reads it.
        try event("next", at: start.addingTimeInterval(86_400))
        try event("later", at: start.addingTimeInterval(2 * 86_400))
        let rebuilt = try store.sessionInput(asOf: live.mark, timeZone: .gmt, seed: 1)
        #expect(rebuilt.context.history == live.context.history)
    }

    /// The live start's cap already leaves at most `maxEvents`; this shows
    /// the read limits on its own, with no trim before it.
    @Test("the read takes at most maxEvents, the newest, even from an untrimmed log")
    func readKeepsLimit() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 3))
        for dish in ["a", "b", "c", "d", "e"] {
            try Self.write(store, clock, dish)
        }
        #expect(try store.events.count() == 5)
        #expect(try store.events.engineHistory().map(\.dishId) == ["c", "d", "e"])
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
        let live = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(try store.events.count() == 3)
        #expect(live.context.history.map(\.dishId) == ["new-1", "new-2", "new-3"])
    }

    @Test("a relaunch days later deletes nothing, so a rebuild still reads an event at the window's edge")
    func relaunchKeepsTheEdge() throws {
        let file = try TemporaryDatabaseFile()
        let clock = TestClock()
        let config = Fixture.config(maxAgeDays: 10)
        let store = try DataStore.onDisk(url: file.url, clock: clock.wall, config: config)
        try Self.write(store, clock, "edge")
        clock.advance(days: 10, hours: -1)
        let live = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(live.context.history.map(\.dishId) == ["edge"])
        // The session runs on through enough days of activity for an age
        // prune at the clock to delete "edge".
        for day in 1...EventRetention.pruneEvidenceDays {
            clock.advance(days: 1)
            try Self.write(store, clock, "in-session-\(day)")
        }
        let relaunched = try DataStore.onDisk(url: file.url, clock: clock.wall, config: config)
        #expect(try relaunched.events.count() == 4)
        let rebuilt = try relaunched.sessionInput(asOf: live.mark, timeZone: .gmt, seed: 1)
        #expect(rebuilt.context.history == live.context.history)
        // The next live start deletes it.
        _ = try relaunched.startSession(timeZone: .gmt, seed: 2)
        #expect(try relaunched.events.count() == 3)
    }

    /// The trims run only at a live start, and the erases are user acts.
    /// The app cannot call the trims itself: `pruneExpired` and `capCount`
    /// are internal to this module. Add each new public write path here.
    @Test("outside a live start and the three erases, no write or read deletes an event")
    func onlyLiveStartsAndErasesDelete() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 1, maxAgeDays: 1))
        // Past the cap, and expired with days of activity enough to prune.
        for day in 0...EventRetention.pruneEvidenceDays + 1 {
            try Self.write(store, clock, "d\(day)")
            clock.advance(days: 1)
        }
        try store.database.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER refuse_event_deletes BEFORE DELETE ON taste_event
                BEGIN SELECT RAISE(ABORT, 'refused'); END
                """)
        }
        let before = try store.events.count()
        let place = Fixture.yelpPlace
        try store.events.record(.impression, dishId: "x", sessionId: "s", mode: .guided)
        let meal = try store.history.record(dishId: "x", sessionId: "s", mode: .guided)
        _ = try store.history.attachPlace(place, to: meal.id)
        _ = try store.history.confirm(meal.id, ate: true)
        _ = try store.history.remove(meal.id)
        let saved = try store.savedMeals.save(dishId: "x", place: place, note: "n", sessionId: "s", mode: .guided).meal
        _ = try store.savedMeals.setNote(nil, for: saved.id)
        _ = try store.savedMeals.remove(saved.id)
        try store.restrictions.save(RestrictionSettings(presets: ["vegan"]))
        try store.settings.setPreviousOpener("warm-cold")
        try store.settings.setIntroDone()
        try store.sessionSnapshot.saveNow(Data("s".utf8))
        try store.sessionSnapshot.clear()
        let mark = HistoryMark(startedAt: clock.now, lastEventId: .max, startSeq: 0,
                               readRule: store.events.retention.readRule)
        _ = try store.sessionInput(asOf: mark, timeZone: .gmt, seed: 1)
        _ = try store.events.engineHistory()
        // Any delete would have thrown; the writes only appended.
        #expect(try store.events.count() > before)
        // The trigger is live: a live start and an erase each hit it.
        #expect(throws: (any Error).self) { try store.startSession(timeZone: .gmt, seed: 1) }
        #expect(throws: (any Error).self) { try store.events.forgetDish("d0") }
    }

    @Test("a live start ends every earlier session: its snapshot goes, its saves are refused, the epoch stays")
    func liveStartEndsEarlierSessions() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 2))
        try Self.write(store, clock, "a")
        try Self.write(store, clock, "b")
        let epoch = try store.sessionSnapshot.epoch()
        let first = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(first.context.history.map(\.dishId) == ["a", "b"])
        // The first session saves (a typed Nearby origin with the rest),
        // then writes past the cap.
        try store.sessionSnapshot.save(Data("first session".utf8), epoch: epoch, mark: first.mark)
        try store.sessionSnapshot.saveNearby(Data("first session, Nearby origin".utf8), epoch: epoch, mark: first.mark)
        try Self.write(store, clock, "c")
        // The second start trims "a", which the first read; so the first
        // can no longer be restored.
        let second = try store.startSession(timeZone: .gmt, seed: 2)
        #expect(second.context.history.map(\.dishId) == ["b", "c"])
        #expect(try store.sessionSnapshot.load() == nil)
        #expect(try store.sessionSnapshot.loadNearby() == nil)
        // A late save from the first session (a debounced one, or an open
        // Nearby cover) writes nothing.
        #expect(throws: SessionSnapshotRepository.SaveError.endedSession) {
            try store.sessionSnapshot.save(Data("first, late".utf8), epoch: epoch, mark: first.mark)
        }
        #expect(throws: SessionSnapshotRepository.SaveError.endedSession) {
            try store.sessionSnapshot.saveNearby(Data("first, late origin".utf8), epoch: epoch, mark: first.mark)
        }
        #expect(try store.database.rowCount("session_snapshot") == 0)
        #expect(try store.database.rowCount("nearby_snapshot") == 0)
        // Not a wipe: the epoch stays, and the new session saves with it.
        #expect(try store.sessionSnapshot.epoch() == epoch)
        try store.sessionSnapshot.save(Data("second session".utf8), epoch: epoch, mark: second.mark)
        #expect(try store.sessionSnapshot.load()?.data == Data("second session".utf8))
    }

    /// `load` holds the rule on its own: a row left by an older start (a
    /// clear that never ran) is not returned.
    @Test("a restore never yields a session older than the newest live start")
    func restoreOnlyTheNewest() throws {
        let store = try Fixture.store()
        let mark = try store.startSession(timeZone: .gmt, seed: 1).mark
        try store.sessionSnapshot.save(Data("first".utf8), epoch: try store.sessionSnapshot.epoch(), mark: mark)
        try store.sessionSnapshot.saveNearby(Data("first origin".utf8), epoch: try store.sessionSnapshot.epoch(),
                                             mark: mark)
        #expect(try store.sessionSnapshot.load() != nil)
        #expect(try store.sessionSnapshot.loadNearby() != nil)
        try store.database.write { db in try SessionSnapshotRepository.bumpLiveStartSeq(db) }
        #expect(try store.database.rowCount("session_snapshot") == 1)
        #expect(try store.database.rowCount("nearby_snapshot") == 1)
        #expect(try store.sessionSnapshot.load() == nil)
        #expect(try store.sessionSnapshot.loadNearby() == nil)
    }

    @Test("an unbound mark can neither save nor rebuild, and touches nothing")
    func unboundMarkIsInert() throws {
        let store = try Fixture.store()
        try store.sessionSnapshot.saveNow(Data("seeded".utf8))
        let mark = HistoryMark.unbound(startedAt: Fixture.start)
        #expect(throws: SessionSnapshotRepository.SaveError.endedSession) {
            try store.sessionSnapshot.save(Data("fixture".utf8), epoch: try store.sessionSnapshot.epoch(), mark: mark)
        }
        #expect(throws: SessionSnapshotRepository.SaveError.endedSession) {
            try store.sessionSnapshot.saveNearby(Data("fixture".utf8), epoch: try store.sessionSnapshot.epoch(),
                                                 mark: mark)
        }
        #expect(throws: HistoryMark.RebuildError.readRuleChanged) {
            try store.sessionInput(asOf: mark, timeZone: .gmt, seed: 1)
        }
        #expect(try store.sessionSnapshot.load()?.data == Data("seeded".utf8))
    }

    /// A new build with another rule refuses the old mark, deletes nothing
    /// in doing so, and the fresh start the caller then makes reads as usual.
    @Test("a rebuild by another read rule than its start's is refused, and a fresh start follows")
    func rebuildAcrossReadRules() throws {
        let file = try TemporaryDatabaseFile()
        let clock = TestClock()
        let store = try DataStore.onDisk(url: file.url, clock: clock.wall, config: Fixture.config(maxEvents: 3))
        try Self.write(store, clock, "a")
        try Self.write(store, clock, "b")
        let mark = try store.startSession(timeZone: .gmt, seed: 1).mark
        #expect(try store.sessionInput(asOf: mark, timeZone: .gmt, seed: 1).context.history.count == 2)
        try store.sessionSnapshot.save(Data("old build".utf8), epoch: try store.sessionSnapshot.epoch(), mark: mark)
        let newBuild = try DataStore.onDisk(url: file.url, clock: clock.wall, config: Fixture.config(maxEvents: 1))
        #expect(throws: HistoryMark.RebuildError.readRuleChanged) {
            try newBuild.sessionInput(asOf: mark, timeZone: .gmt, seed: 1)
        }
        #expect(try newBuild.events.count() == 2, "a refused rebuild deletes nothing")
        #expect(try newBuild.sessionSnapshot.load() != nil, "the caller, not the read, drops the snapshot")
        let fresh = try newBuild.startSession(timeZone: .gmt, seed: 2)
        #expect(fresh.context.history.map(\.dishId) == ["b"])
        let rebuilt = try newBuild.sessionInput(asOf: fresh.mark, timeZone: .gmt, seed: 2)
        #expect(rebuilt.context.history == fresh.context.history)
    }

    @Test("a live start that cannot clear the snapshot trims nothing")
    func liveStartIsOneTransaction() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock, config: Fixture.config(maxEvents: 1))
        try Self.write(store, clock, "a")
        try Self.write(store, clock, "b")
        try store.sessionSnapshot.saveNow(Data("earlier".utf8))
        try store.database.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER refuse BEFORE DELETE ON session_snapshot
                BEGIN SELECT RAISE(ABORT, 'refused'); END
                """)
        }
        #expect(throws: (any Error).self) { try store.startSession(timeZone: .gmt, seed: 1) }
        #expect(try store.events.count() == 2)
        #expect(try store.sessionSnapshot.load() != nil)
    }

    /// The features layer keeps the mark inside its snapshot, so this coding
    /// is part of the snapshot format: a change here breaks every saved
    /// session (app-spec 2.5).
    ///
    /// The coder's date strategy is set to one that drops fractions of a
    /// second, so a mark that went through it would come back moved.
    @Test("a history mark's coding is pinned and ignores the coder's date strategy")
    func historyMarkCoding() throws {
        let mark = HistoryMark(startedAt: Date(timeIntervalSinceReferenceDate: 1000.5), lastEventId: 7,
                               startSeq: 3, readRule: "rule")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .iso8601
        let json = try encoder.encode(mark)
        #expect(String(decoding: json, as: UTF8.self)
            == #"{"lastEventId":7,"readRule":"rule","startSeq":3,"startedAt":1000.5}"#)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(HistoryMark.self, from: json) == mark)
        #expect(try JSONDecoder().decode(HistoryMark.self, from: json) == mark)
    }

    @Test("after Reset taste a rebuild reads no history")
    func rebuildAfterReset() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        try Self.write(store, clock, "a")
        let live = try store.startSession(timeZone: .gmt, seed: 1)
        #expect(live.context.history.count == 1)
        try store.resetTaste()
        #expect(try store.sessionInput(asOf: live.mark, timeZone: .gmt, seed: 1).context.history.isEmpty)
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
