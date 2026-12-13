import Foundation
import GRDB
import Testing
@testable import WSIEData

@Suite("SessionSnapshotRepository")
struct SessionSnapshotRepositoryTests {
    /// Every byte value, so a text or encoding step on the way would show.
    static let opaque = Data((0...255).map { UInt8($0) } + [0xFF, 0xFE, 0x00, 0xC3])

    @Test("a new store has no snapshot")
    func emptyByDefault() throws {
        #expect(try Fixture.store().sessionSnapshot.load() == nil)
    }

    @Test("the bytes come back unchanged, stamped with the store clock")
    func roundTripsOpaqueBytes() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        try store.sessionSnapshot.save(Self.opaque)
        #expect(try store.sessionSnapshot.load() == SessionSnapshot(data: Self.opaque, savedAt: Fixture.start))
    }

    @Test("a save replaces the one row")
    func saveReplaces() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        try store.sessionSnapshot.save(Data("first".utf8))
        clock.advance(seconds: 90)
        try store.sessionSnapshot.save(Data("second".utf8))
        #expect(try store.database.rowCount("session_snapshot") == 1)
        #expect(try store.sessionSnapshot.load() ==
            SessionSnapshot(data: Data("second".utf8), savedAt: Fixture.start.addingTimeInterval(90)))
        #expect(throws: (any Error).self) {
            try store.database.write { db in
                try db.execute(sql: "INSERT INTO session_snapshot (id, data, saved_at) VALUES (2, X'01', 0)")
            }
        }
    }

    @Test("empty bytes are refused and the snapshot before stays")
    func emptyRefused() throws {
        let store = try Fixture.store()
        try store.sessionSnapshot.save(Data("kept".utf8))
        #expect(throws: (any Error).self) { try store.sessionSnapshot.save(Data()) }
        #expect(try store.sessionSnapshot.load()?.data == Data("kept".utf8))
    }

    @Test("clear removes it")
    func clear() throws {
        let store = try Fixture.store()
        try store.sessionSnapshot.save(Data("s".utf8))
        try store.sessionSnapshot.clear()
        #expect(try store.sessionSnapshot.load() == nil)
    }

    /// The three erase paths, each run on a store holding a snapshot and a
    /// "ramen" event.
    static let erasePaths: [(String, @Sendable (DataStore) throws -> Void)] = [
        ("reset taste", { try $0.resetTaste() }),
        // A dish the snapshot need not mention: the data layer cannot read
        // the bytes, so any forget clears them.
        ("forget dish", { try $0.events.forgetDish("ramen") }),
        ("delete everything", { try $0.deleteEverything() }),
    ]

    static func storeWithSnapshot() throws -> DataStore {
        let store = try Fixture.store()
        try store.events.record(.rejected, dishId: "ramen", sessionId: "s1", mode: .guided)
        try store.sessionSnapshot.save(Data("snapshot".utf8))
        return store
    }

    @Test("each erase path clears the snapshot")
    func erasePathsClear() throws {
        for (name, path) in Self.erasePaths {
            let store = try Self.storeWithSnapshot()
            try path(store)
            #expect(try store.sessionSnapshot.load() == nil, "\(name) kept the snapshot")
        }
    }

    /// Both halves fail in turn: if the snapshot cannot go, the events stay,
    /// and if the events cannot go, the snapshot stays. Only one transaction
    /// passes both.
    @Test("each erase path clears the snapshot in the same transaction as its erase")
    func erasePathsAreOneTransaction() throws {
        let refusals = [
            ("snapshot", "session_snapshot"),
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
            }
        }
    }
}
