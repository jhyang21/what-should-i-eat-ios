import Foundation
import GRDB
import Testing
@testable import WSIEData

@Suite("SessionSnapshotRepository")
struct SessionSnapshotRepositoryTests {
    @Test("a new store has no snapshot")
    func emptyByDefault() throws {
        #expect(try Fixture.store().sessionSnapshot.load() == nil)
    }

    @Test("the bytes come back unchanged, stamped with the store clock")
    func roundTripsOpaqueBytes() throws {
        let store = try Fixture.store()
        try store.sessionSnapshot.saveNow(Fixture.everyByte)
        #expect(try store.sessionSnapshot.load() == SessionSnapshot(
            data: Fixture.everyByte, savedAt: Fixture.start, epoch: store.sessionSnapshot.epoch(),
            mark: store.sessionSnapshot.currentMark()))
    }

    @Test("a save replaces the one row")
    func saveReplaces() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        try store.sessionSnapshot.saveNow(Data("first".utf8))
        clock.advance(seconds: 90)
        let mark = try store.sessionSnapshot.currentMark()
        try store.sessionSnapshot.save(Data("second".utf8), epoch: store.sessionSnapshot.epoch(), mark: mark)
        #expect(try store.database.rowCount("session_snapshot") == 1)
        #expect(try store.sessionSnapshot.load() == SessionSnapshot(
            data: Data("second".utf8), savedAt: Fixture.start.addingTimeInterval(90),
            epoch: store.sessionSnapshot.epoch(), mark: mark))
        #expect(throws: (any Error).self) {
            try store.database.write { db in
                try db.execute(sql: """
                    INSERT INTO session_snapshot (id, data, saved_at, start_seq, started_at, last_event_id, read_rule) VALUES (2, X'01', 0, 0, 0, 0, '')
                    """)
            }
        }
    }

    @Test("empty bytes are refused and the snapshot before stays")
    func emptyRefused() throws {
        let store = try Fixture.store()
        try store.sessionSnapshot.saveNow(Data("kept".utf8))
        #expect(throws: (any Error).self) { try store.sessionSnapshot.saveNow(Data()) }
        #expect(try store.sessionSnapshot.load()?.data == Data("kept".utf8))
    }

    /// The CHECK itself, by raw SQL: an empty `Data` argument may bind as
    /// NULL on one platform and as a zero-length BLOB on another (it is the
    /// latter on the Windows stand-in), so only `X''` reaches the CHECK on
    /// every platform. The telemetry queue's table has the same CHECK.
    @Test("a zero-length BLOB is refused by the table itself")
    func zeroLengthBlobRefused() throws {
        let store = try Fixture.store()
        for sql in [
            "INSERT INTO session_snapshot (id, data, saved_at, start_seq, started_at, last_event_id, read_rule) VALUES (1, X'', 0, 0, 0, 0, '')",
            "INSERT INTO nearby_snapshot (id, data, start_seq) VALUES (1, X'', 0)",
            "INSERT INTO telemetry_queue (id, data) VALUES (1, X'')",
        ] {
            #expect(throws: (any Error).self, "\(sql)") {
                try store.database.write { db in try db.execute(sql: sql) }
            }
        }
        #expect(try store.database.rowCount("session_snapshot") == 0)
        #expect(try store.database.rowCount("nearby_snapshot") == 0)
        #expect(try store.database.rowCount("telemetry_queue") == 0)
    }

    // MARK: Nearby's bytes

    @Test("Nearby's bytes come back unchanged, need no snapshot first and replace the one row")
    func nearbyRoundTrips() throws {
        let store = try Fixture.store()
        #expect(try store.sessionSnapshot.loadNearby() == nil)
        let epoch = try store.sessionSnapshot.epoch()
        let mark = try store.sessionSnapshot.currentMark()
        try store.sessionSnapshot.saveNearby(Fixture.everyByte, epoch: epoch, mark: mark)
        #expect(try store.sessionSnapshot.load() == nil)
        #expect(try store.sessionSnapshot.loadNearby() == Fixture.everyByte)
        try store.sessionSnapshot.saveNearby(Data("second".utf8), epoch: epoch, mark: mark)
        #expect(try store.database.rowCount("nearby_snapshot") == 1)
        #expect(try store.sessionSnapshot.loadNearby() == Data("second".utf8))
        #expect(throws: (any Error).self) { try store.sessionSnapshot.saveNearby(Data(), epoch: epoch, mark: mark) }
        #expect(try store.sessionSnapshot.loadNearby() == Data("second".utf8))
        #expect(throws: (any Error).self) {
            try store.database.write { db in
                try db.execute(sql: "INSERT INTO nearby_snapshot (id, data, start_seq) VALUES (2, X'01', 0)")
            }
        }
    }

    @Test("Nearby's bytes from before Delete everything are never saved after it")
    func deleteEverythingFencesNearby() throws {
        let store = try Fixture.store()
        let live = try store.sessionSnapshot.epoch()
        let mark = try store.sessionSnapshot.currentMark()
        try store.sessionSnapshot.saveNearby(Data("before".utf8), epoch: live, mark: mark)
        try store.deleteEverything()
        #expect(try store.sessionSnapshot.loadNearby() == nil)
        #expect(throws: SessionSnapshotRepository.SaveError.staleEpoch) {
            try store.sessionSnapshot.saveNearby(Data("typed origin".utf8), epoch: live, mark: mark)
        }
        #expect(try store.sessionSnapshot.loadNearby() == nil)
    }

    @Test("every path that clears the snapshot clears Nearby's bytes; clearNearby leaves the snapshot")
    func nearbyGoesWithTheSnapshot() throws {
        let paths = Self.erasePaths + [("start over", { @Sendable in try $0.sessionSnapshot.clear() })]
        for (name, path) in paths {
            let store = try Self.storeWithSnapshot()
            try path(store)
            #expect(try store.sessionSnapshot.loadNearby() == nil, "\(name) kept Nearby's bytes")
        }
        let store = try Self.storeWithSnapshot()
        try store.sessionSnapshot.clearNearby()
        #expect(try store.sessionSnapshot.loadNearby() == nil)
        #expect(try store.sessionSnapshot.load()?.data == Data("snapshot".utf8))
    }

    @Test("a session live during Delete everything never saves again; one started after it does")
    func deleteEverythingFencesTheLiveSession() throws {
        let store = try Fixture.store()
        let live = try store.sessionSnapshot.epoch()
        let mark = try store.sessionSnapshot.currentMark()
        try store.sessionSnapshot.save(Data("before".utf8), epoch: live, mark: mark)
        try store.deleteEverything()
        #expect(throws: SessionSnapshotRepository.SaveError.staleEpoch) {
            try store.sessionSnapshot.save(Data("typed origin".utf8), epoch: live, mark: mark)
        }
        // The wipe ends the mark too: a session that read the new epoch
        // still needs a new live start.
        #expect(throws: SessionSnapshotRepository.SaveError.endedSession) {
            try store.sessionSnapshot.save(Data("typed origin".utf8), epoch: try store.sessionSnapshot.epoch(),
                                           mark: mark)
        }
        #expect(try store.sessionSnapshot.load() == nil)
        let next = try store.sessionSnapshot.epoch()
        try store.sessionSnapshot.save(Data("after".utf8), epoch: next, mark: try store.sessionSnapshot.currentMark())
        #expect(try store.sessionSnapshot.load()?.data == Data("after".utf8))
    }

    @Test("Reset taste and Forget dish clear the snapshot but keep the epoch and the mark: the next save succeeds")
    func tasteErasesKeepTheEpoch() throws {
        for (name, path) in Self.tasteErasePaths {
            let store = try Fixture.store()
            let live = try store.sessionSnapshot.epoch()
            let mark = try store.sessionSnapshot.currentMark()
            try store.sessionSnapshot.save(Data("before".utf8), epoch: live, mark: mark)
            try path(store)
            #expect(try store.sessionSnapshot.load() == nil, "\(name) kept the snapshot")
            try store.sessionSnapshot.save(Data("next act".utf8), epoch: live, mark: mark)
            #expect(try store.sessionSnapshot.load()?.data == Data("next act".utf8), "\(name)")
        }
    }

    @Test("a restored snapshot carries the epoch it saves with")
    func loadCarriesTheEpoch() throws {
        let store = try Fixture.store()
        try store.deleteEverything()
        try store.sessionSnapshot.saveNow(Data("s".utf8))
        let restored = try #require(try store.sessionSnapshot.load())
        #expect(restored.epoch == (try store.sessionSnapshot.epoch()))
    }

    @Test("clear removes it")
    func clear() throws {
        let store = try Fixture.store()
        try store.sessionSnapshot.saveNow(Data("s".utf8))
        try store.sessionSnapshot.clear()
        #expect(try store.sessionSnapshot.load() == nil)
    }

    /// The three erase paths. `EraseTests.snapshotLeavesDisk` checks that
    /// each clears the snapshot; the test below, that it does so in one
    /// transaction with its erase.
    /// The erases that keep the epoch: the live session is still the user's.
    static let tasteErasePaths: [(String, @Sendable (DataStore) throws -> Void)] = [
        ("reset taste", { try $0.resetTaste() }),
        // A dish the snapshot need not mention: the data layer cannot read
        // the bytes, so any forget clears them.
        ("forget dish", { try $0.events.forgetDish("ramen") }),
    ]
    static let erasePaths: [(String, @Sendable (DataStore) throws -> Void)] =
        tasteErasePaths + [("delete everything", { @Sendable in try $0.deleteEverything() })]

    static func storeWithSnapshot() throws -> DataStore {
        let store = try Fixture.store()
        try store.events.record(.rejected, dishId: "ramen", sessionId: "s1", mode: .guided)
        try store.sessionSnapshot.saveNow(Data("snapshot".utf8))
        try store.sessionSnapshot.saveNearbyNow(Data("nearby".utf8))
        return store
    }

    /// Both halves fail in turn: if the snapshot cannot go, the events stay,
    /// and if the events cannot go, the snapshot stays. Only one transaction
    /// passes both.
    @Test("each erase path clears the snapshot in the same transaction as its erase")
    func erasePathsAreOneTransaction() throws {
        let refusals = [
            ("snapshot", "session_snapshot"),
            ("Nearby's bytes", "nearby_snapshot"),
            ("events", "taste_event"),
        ]
        for (name, path) in Self.erasePaths {
            for (refused, table) in refusals {
                let store = try Self.storeWithSnapshot()
                try store.database.write { db in
                    try db.execute(sql: """
                        CREATE TEMP TRIGGER refuse BEFORE DELETE ON \(table)
                        BEGIN SELECT RAISE(ABORT, 'refused'); END
                        """)
                }
                #expect(throws: (any Error).self, "\(name) with \(refused) refused") { try path(store) }
                #expect(try store.events.count() == 1, "\(name) removed events when the \(refused) delete failed")
                #expect(try store.sessionSnapshot.load() != nil,
                        "\(name) removed the snapshot when the \(refused) delete failed")
                #expect(try store.sessionSnapshot.loadNearby() != nil,
                        "\(name) removed Nearby's bytes when the \(refused) delete failed")
            }
        }
    }
}
