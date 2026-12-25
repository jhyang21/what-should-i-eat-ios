import DishEngine
import Foundation
import GRDB
import Testing
@testable import WSIEData

@Suite("Reset paths")
struct ResetTests {
    /// A store with a row in every table, and data sharing as `sharing`.
    static func filledStore(ids: InstallIds = InstallIds(), sharing: Bool = true) throws -> DataStore {
        let store = try Fixture.store(ids: ids)
        try store.restrictions.save(RestrictionSettings(presets: ["vegan"], custom: ["kiwi"]))
        try store.events.record(.rejected, dishId: "ramen", sessionId: "s1", mode: .guided)
        try store.savedMeals.save(dishId: "pho-bo", place: Fixture.yelpPlace, note: "good", sessionId: "s1",
                                  mode: .guided)
        let meal = try store.history.record(dishId: "pho-bo", sessionId: "s1", mode: .guided)
        try store.history.confirm(meal.id, ate: true)
        try store.events.forgetDish("tacos")
        try store.settings.setPreviousOpener("light-hearty")
        try store.settings.setTelemetryEnabled(sharing)
        try store.settings.setTelemetryQueue(Data("queue".utf8))
        try store.settings.setIntroDone()
        try store.sessionSnapshot.saveNow(Data("snapshot".utf8))
        try store.sessionSnapshot.saveNearbyNow(Data("nearby".utf8))
        _ = try store.settings.installId()
        return store
    }

    @Test("Reset taste clears the event log, the session snapshot and Nearby's bytes, and nothing else")
    func resetTaste() throws {
        let store = try Self.filledStore()
        try store.resetTaste()
        #expect(try store.events.count() == 0)
        #expect(try store.sessionSnapshot.load() == nil)
        #expect(try store.sessionSnapshot.loadNearby() == nil)
        #expect(try store.settings.telemetryQueue() == Data("queue".utf8))
        #expect(try store.settings.introDone())
        #expect(try store.restrictions.load() ==
            RestrictionSettings(presets: ["vegan"], custom: ["kiwi"]))
        #expect(try store.savedMeals.all().count == 1)
        #expect(try store.history.all().count == 1)
        #expect(try store.settings.previousOpener() == "light-hearty")
        #expect(try store.settings.installId() == InstallIds.id(1))
    }

    @Test("Delete everything empties every user table")
    func deleteEverythingClearsTables() throws {
        let store = try Self.filledStore()
        try store.deleteEverything()
        let tables = try store.database.tableNames().filter { $0 != "settings" }
        // A new table must be added to `Schema.userTables`, or this fails.
        #expect(tables.sorted() == Schema.userTables.sorted())
        for table in tables {
            #expect(try store.database.rowCount(table) == 0, "\(table) not cleared")
        }
        #expect(try store.restrictions.load() == RestrictionSettings())
    }

    @Test("Delete everything resets settings, mints a new install id and keeps the data-sharing choice",
          arguments: [true, false])
    func deleteEverythingSettings(sharing: Bool) throws {
        let store = try Self.filledStore(sharing: sharing)
        try store.resetTaste()
        #expect(try store.settings.installId() == InstallIds.id(1))
        try store.deleteEverything()
        #expect(try store.database.rowCount("settings") == 1)
        #expect(try store.settings.previousOpener() == nil)
        #expect(try store.database.read { db in try SettingsRepository.tasteResetSeq(db) } == nil)
        #expect(try store.database.read { db in try TasteEventRepository.activityDays(db) } == [])
        // The erase count keeps counting, so a meal recorded after the wipe
        // still sorts after every earlier erase.
        #expect(try store.database.currentEraseSeq() > 0)
        #expect(try store.settings.telemetryEnabled() == sharing)
        // The queue would send events from before the wipe under the new id.
        #expect(try store.settings.telemetryQueue() == nil)
        // The restrictions the first-launch card leads to are gone.
        #expect(try !store.settings.introDone())
        #expect(try store.settings.installId() == InstallIds.id(2))
    }
}

/// What the user removes must leave the files on disk, the `-wal` and
/// `-shm` included, not only the tables. Each test writes a marker no other
/// value contains, runs one erase path on a real file, and scans the bytes.
@Suite("Erased data leaves the disk")
struct EraseTests {
    /// Opens a store on disk with the marker in a note, a custom
    /// restriction and an event's session id, then runs `erase` and scans
    /// the files. The marker is never a dish id: "Forget this dish" keeps
    /// the forgotten dish's catalogue id on purpose (`forgotten_dish`).
    static func filesContainingMarker(after erase: (DataStore, String) throws -> Void) throws -> [String] {
        let file = try TemporaryDatabaseFile()
        let marker = "marker-\(UUID().uuidString)"
        let store = try DataStore.onDisk(url: file.url, clock: TestClock().wall)
        try store.restrictions.save(RestrictionSettings(custom: [marker]))
        try store.savedMeals.save(dishId: "pho-bo", note: marker, sessionId: nil, mode: .guided)
        try store.events.record(.rejected, dishId: "ramen", sessionId: marker, mode: .guided)
        // The write must reach the files first, or the scan proves nothing.
        #expect(!file.filesContaining(marker).isEmpty, "the marker never reached the disk")
        try erase(store, marker)
        return file.filesContaining(marker)
    }

    @Test("Delete everything")
    func deleteEverything() throws {
        #expect(try Self.filesContainingMarker { store, _ in try store.deleteEverything() } == [])
    }

    enum Copy { case event, note, restriction }

    @Test("Reset taste, Forget this dish and the other removals")
    func eachRemoval() throws {
        // Each path removes one copy of the marker. The other two go first,
        // by plain writes that leave their old pages in the `-wal`, so the
        // files come clean only if the path under test empties the log.
        let paths: [(String, Copy, (DataStore, String) throws -> Void)] = [
            ("reset taste", .event, { store, _ in try store.resetTaste() }),
            ("forget dish", .event, { store, _ in try store.events.forgetDish("ramen") }),
            ("remove saved meal", .note, { store, _ in
                try store.savedMeals.remove(dishId: "pho-bo", place: nil)
            }),
            ("replace note", .note, { store, _ in
                let meal = try #require(try store.savedMeals.meal(dishId: "pho-bo", place: nil))
                try store.savedMeals.setNote("plain", for: meal.id)
            }),
            ("re-save with a new note", .note, { store, _ in
                try store.savedMeals.save(dishId: "pho-bo", note: "plain", sessionId: nil, mode: .guided)
            }),
            ("remove custom restriction", .restriction, { store, _ in
                try store.restrictions.save(RestrictionSettings())
            }),
        ]
        for (name, copy, path) in paths {
            let left = try Self.filesContainingMarker { store, marker in
                try Self.clearCopies(store, marker: marker, except: copy)
                try path(store, marker)
            }
            #expect(left == [], "\(name) left the marker in \(left)")
        }
    }

    /// Size of the large values: 16 pages at SQLite's default 4 KiB, so
    /// the marker sits on an overflow page, and `secure_delete` must zero
    /// those too. `snapshotLeavesDisk` checks it is more than a page.
    static let largeValueBytes = 64 * 1024

    @Test("a session snapshot and Nearby's bytes larger than a page leave the disk on each erase path")
    func snapshotLeavesDisk() throws {
        // Nearby's bytes may hold a typed origin; the snapshot gets the
        // same check.
        // Each saved twice, so the replaced copy's pages must go too.
        #expect(Self.largeValueBytes > (try Fixture.store().database.pageSize()))
        for (name, path) in SessionSnapshotRepositoryTests.erasePaths {
            let file = try TemporaryDatabaseFile()
            let marker = "marker-\(UUID().uuidString)"
            let store = try DataStore.onDisk(url: file.url, clock: TestClock().wall)
            try store.sessionSnapshot.saveNow(Fixture.bytes(Self.largeValueBytes, around: marker + "-1"))
            try store.sessionSnapshot.saveNow(Fixture.bytes(Self.largeValueBytes, around: marker + "-2"))
            try store.sessionSnapshot.saveNearbyNow(Fixture.bytes(Self.largeValueBytes, around: marker + "-3"))
            try store.sessionSnapshot.saveNearbyNow(Fixture.bytes(Self.largeValueBytes, around: marker + "-4"))
            #expect(!file.filesContaining(marker + "-1").isEmpty, "the replaced copy never reached the disk")
            #expect(!file.filesContaining(marker + "-3").isEmpty, "Nearby's replaced copy never reached the disk")
            try path(store)
            #expect(file.filesContaining(marker) == [], "\(name) left the snapshot or Nearby's bytes on disk")
        }
    }

    @Test("a full telemetry queue leaves the disk on Delete everything")
    func telemetryQueueLeavesDisk() throws {
        // Queued events would link the new install id to the old one.
        let file = try TemporaryDatabaseFile()
        let marker = "marker-\(UUID().uuidString)"
        let store = try DataStore.onDisk(url: file.url, clock: TestClock().wall)
        try store.settings.setTelemetryQueue(Fixture.bytes(SettingsRepository.telemetryQueueMaxBytes, around: marker))
        #expect(!file.filesContaining(marker).isEmpty, "the marker never reached the disk")
        try store.deleteEverything()
        #expect(file.filesContaining(marker) == [])
    }

    @Test("Removing a history entry")
    func removeHistoryEntry() throws {
        let file = try TemporaryDatabaseFile()
        let marker = "marker-\(UUID().uuidString)"
        let store = try DataStore.onDisk(url: file.url, clock: TestClock().wall)
        let entry = try store.history.record(dishId: "pho-bo", sessionId: marker, mode: .guided)
        try store.events.forgetDish("pho-bo")
        #expect(!file.filesContaining(marker).isEmpty)
        try store.history.remove(entry.id)
        #expect(file.filesContaining(marker) == [])
    }

    @Test("Replacing a history entry's place")
    func replaceHistoryPlace() throws {
        let file = try TemporaryDatabaseFile()
        let marker = "marker-\(UUID().uuidString)"
        let store = try DataStore.onDisk(url: file.url, clock: TestClock().wall)
        let entry = try store.history.record(
            dishId: "pho-bo", sessionId: nil, mode: .guided, place: Fixture.place(.apple, marker))
        #expect(!file.filesContaining(marker).isEmpty)
        try store.history.attachPlace(Fixture.yelpPlace, to: entry.id)
        #expect(file.filesContaining(marker) == [])
    }

    @Test("a failed checkpoint after a delete still reports the delete, and the next erase clears the log")
    func failedCheckpointRetriesOnNextErase() throws {
        let file = try TemporaryDatabaseFile()
        let marker = "marker-\(UUID().uuidString)"
        let refuse = Switch()
        let database = try AppDatabase.onDisk(url: file.url, checkpoint: { writer in
            if refuse.isOn { throw CheckpointRefused() }
            try AppDatabase.truncateLog(writer)
        })
        let store = try DataStore(database: database, clock: TestClock().wall)
        let meal = try store.savedMeals.save(dishId: "pho-bo", note: marker, sessionId: nil, mode: .guided).meal

        refuse.isOn = true
        #expect(try store.savedMeals.remove(meal.id))
        #expect(try store.savedMeals.meal(meal.id) == nil)
        #expect(database.checkpointPending)
        #expect(!file.filesContaining(marker).isEmpty, "the log was emptied anyway; the test proves nothing")

        refuse.isOn = false
        try store.events.forgetDish("ramen")
        #expect(!database.checkpointPending)
        #expect(file.filesContaining(marker) == [])
    }

    @Test("a checkpoint left pending is finished when the database opens")
    func failedCheckpointRetriesOnOpen() throws {
        let file = try TemporaryDatabaseFile()
        let marker = "marker-\(UUID().uuidString)"
        let refuse = Switch()
        let first = try AppDatabase.onDisk(url: file.url, checkpoint: { writer in
            if refuse.isOn { throw CheckpointRefused() }
            try AppDatabase.truncateLog(writer)
        })
        let store = try DataStore(database: first, clock: TestClock().wall)
        let meal = try store.savedMeals.save(dishId: "pho-bo", note: marker, sessionId: nil, mode: .guided).meal
        refuse.isOn = true
        #expect(try store.savedMeals.remove(meal.id))
        #expect(first.checkpointPending)
        #expect(!file.filesContaining(marker).isEmpty)

        // The first connection stays open, as when the app is killed: a
        // clean close would checkpoint by itself and prove nothing. The
        // second open empties the log.
        try withExtendedLifetime(first) {
            let second = try AppDatabase.onDisk(url: file.url)
            #expect(!second.checkpointPending)
            #expect(file.filesContaining(marker) == [])
        }
    }

    /// Removes every copy of the marker but `kept` with plain writes (no
    /// checkpoint), so only the path under test can clear the log.
    static func clearCopies(_ store: DataStore, marker: String, except kept: Copy) throws {
        try store.database.write { db in
            if kept != .event {
                try db.execute(sql: "DELETE FROM taste_event WHERE session_id = ?", arguments: [marker])
            }
            if kept != .restriction {
                try db.execute(sql: "DELETE FROM restriction_custom WHERE entry = ?", arguments: [marker])
            }
            if kept != .note {
                try db.execute(sql: "UPDATE saved_meal SET note = NULL WHERE note = ?", arguments: [marker])
            }
        }
    }
}
