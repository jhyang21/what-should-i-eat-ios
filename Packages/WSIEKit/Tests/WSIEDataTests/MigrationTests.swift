import DishEngine
import Foundation
import GRDB
import Testing
@testable import WSIEData

/// The schema has to carry years of app updates. These tests hold the
/// rules in `Schema`: forward-only migrations, frozen once shipped, and a
/// clean upgrade with data from every earlier version.
@Suite("Migrations")
struct MigrationTests {
    /// The committed list of shipped migrations and their fingerprints
    /// (`Fingerprint.of`), read from the source tree. A migration on that
    /// list never changes: write a new one instead.
    static func shippedListing() throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("shipped-migrations")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The problems with `listing` against `migrations`: a line that does
    /// not parse, a listed id that no longer exists, or a listed id whose
    /// text changed. Empty means every shipped migration is intact.
    static func shippedProblems(_ listing: String, migrations: [Migration] = Schema.migrations) -> [String] {
        var problems: [String] = []
        for line in listing.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text.hasPrefix("#") { continue }
            let parts = text.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, let listed = UInt64(parts[1].replacingOccurrences(of: "0x", with: ""), radix: 16)
            else {
                problems.append("cannot read the line '\(text)'")
                continue
            }
            let id = String(parts[0])
            guard let migration = migrations.first(where: { $0.id == id }) else {
                problems.append("shipped migration \(id) was removed")
                continue
            }
            let actual = Fingerprint.of(migration)
            if actual != listed {
                problems.append(
                    "shipped migration \(id) changed: fingerprint 0x\(String(actual, radix: 16)), listed "
                        + "0x\(String(listed, radix: 16)). Undo the edit and add a new migration.")
            }
        }
        return problems
    }

    /// Rows written in each version's own shape, before the later
    /// migrations run. Every migration needs an entry, with values no other
    /// entry uses; timestamps must be inside the event retention window at
    /// `Fixture.start`.
    static let seeds: [String: @Sendable (Database) throws -> Void] = [
        "v1": { db in
            let time = Fixture.start.timeIntervalSince1970
            try db.execute(sql: "INSERT INTO restriction_preset (position, preset_id) VALUES (100, 'seed-v1-preset')")
            try db.execute(sql: "INSERT INTO restriction_custom (position, entry) VALUES (100, 'seed-v1-entry')")
            try db.execute(
                sql: """
                    INSERT INTO taste_event (uid, dish_id, kind, occurred_at, session_id, mode, slot)
                    VALUES ('seed-v1-event', 'seed-v1-dish', 'accepted', ?, 'seed-v1-session', 'guided', 'lunch')
                    """,
                arguments: [time])
            try db.execute(
                sql: """
                    INSERT INTO forgotten_dish (uid, dish_id, forgotten_seq, updated_at)
                    VALUES ('seed-v1-forgotten', 'seed-v1-forgotten-dish', 1, ?)
                    """,
                arguments: [time - 60])
            try db.execute(
                sql: """
                    INSERT INTO saved_meal (uid, dish_id, place_provider, place_id, note, saved_at, updated_at)
                    VALUES ('seed-v1-saved', 'seed-v1-dish', 'yelp', 'seed-v1-place', 'note', ?, ?)
                    """,
                arguments: [time, time])
            try db.execute(
                sql: """
                    INSERT INTO meal_history (uid, dish_id, chosen_at, session_id, mode, chosen_seq, updated_at)
                    VALUES ('seed-v1-meal', 'seed-v1-dish', ?, 'seed-v1-session', 'instant', 2, ?)
                    """,
                arguments: [time, time])
            try db.execute(
                sql: """
                    UPDATE settings SET install_id = '5eed0001-0000-4000-8000-000000000001', previous_opener = 'seed', erase_seq = 2,
                      taste_reset_seq = 1, activity_days = '20797', wipe_seq = 3, intro_done = 1,
                      live_start_seq = 4, telemetry_enabled = 1
                    WHERE id = 1
                    """)
            try db.execute(sql: "INSERT INTO telemetry_queue (id, data) VALUES (1, X'7631')")
            try db.execute(
                sql: """
                    INSERT INTO session_snapshot (id, data, saved_at, start_seq, started_at, last_event_id, read_rule)
                    VALUES (1, X'7631', ?, 4, ?, 9, 'seed-rule')
                    """,
                arguments: [time, time])
            try db.execute(sql: "INSERT INTO nearby_snapshot (id, data, start_seq) VALUES (1, X'763142', 4)")
        },
    ]

    @Test("migration ids are unique and registered in order")
    func idsUniqueAndOrdered() {
        let ids = Schema.migrations.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(Schema.migrator.migrations == ids)
    }

    @Test("a shipped migration never changes")
    func shippedMigrationsAreFrozen() throws {
        let problems = Self.shippedProblems(try Self.shippedListing())
        let current = Schema.migrations.map { "\($0.id) 0x\(String(Fingerprint.of($0), radix: 16))" }
        #expect(problems == [], "Current fingerprints: \(current.joined(separator: ", "))")
    }

    @Test("the shipped check catches a changed, removed or unreadable entry")
    func shippedCheckCatchesChanges() throws {
        let v1 = try #require(Schema.migrations.first)
        let good = "\(v1.id) 0x\(String(Fingerprint.of(v1), radix: 16))"
        #expect(Self.shippedProblems("# header\n\n\(good)\n") == [])
        #expect(Self.shippedProblems("\(v1.id) 0x\(String(Fingerprint.of(v1) ^ 1, radix: 16))").count == 1)
        #expect(Self.shippedProblems("v0 0x1").count == 1)
        #expect(Self.shippedProblems("\(v1.id)").count == 1)
        let edited = Migration(id: v1.id, statements: v1.statements + ["SELECT 1"])
        #expect(Self.shippedProblems(good, migrations: [edited]).count == 1)
    }

    @Test("the fingerprint ignores layout but not a space inside quotes")
    func fingerprintKeepsQuotedSpace() {
        func fingerprint(_ sql: String) -> UInt64 { Fingerprint.of(Migration(id: "x", statements: [sql])) }
        let base = "CREATE TABLE t (a TEXT DEFAULT ' ', \"b c\" TEXT)"
        #expect(fingerprint(base) == fingerprint("  CREATE TABLE t (a TEXT\n    DEFAULT ' ',\n\t\"b c\"  TEXT)\n"))
        #expect(fingerprint(base) != fingerprint("CREATE TABLE t (a TEXT DEFAULT '  ', \"b c\" TEXT)"))
        #expect(fingerprint(base) != fingerprint("CREATE TABLE t (a TEXT DEFAULT ' ', \"b  c\" TEXT)"))
        #expect(Fingerprint.normalized("SELECT  'it''s  here' ,\n x") == "SELECT 'it''s  here' , x")
    }

    @Test("no migration has SQL the fingerprint would read wrongly")
    func statementsAreReadable() {
        for migration in Schema.migrations {
            for sql in migration.statements {
                #expect(Fingerprint.unreadable(in: sql) == nil, "\(migration.id): \(sql.prefix(60))")
            }
        }
    }

    @Test("SQL that would give two schemas one fingerprint is refused", arguments: [
        ("--", "CREATE TABLE t (a -- note\n, b)", "CREATE TABLE t (a -- note , b)"),
        ("/*", "SELECT 1 /* it's */ + ' x'", "SELECT 1 /* it's */ + '  x'"),
        ("[", "CREATE TABLE t ([a b])", "CREATE TABLE t ([a  b])"),
        ("`", "CREATE TABLE t (`a b`)", "CREATE TABLE t (`a  b`)"),
        ("\u{A0}", "CREATE TABLE t (a\u{A0}b)", "CREATE TABLE t (a\u{A0}\u{A0}b)"),
    ])
    func unreadableSQLIsRefused(_ mark: String, _ one: String, _ other: String) {
        #expect(Fingerprint.normalized(one) == Fingerprint.normalized(other))
        #expect(Fingerprint.unreadable(in: one) == mark)
        #expect(Fingerprint.unreadable(in: other) == mark)
    }

    @Test("every migration has an upgrade seed")
    func everyMigrationHasASeed() {
        #expect(Set(Self.seeds.keys) == Set(Schema.migrations.map(\.id)))
    }

    @Test("a database from every earlier version upgrades with its data intact")
    func upgradesFromEveryVersion() throws {
        let fresh = try AppDatabase.inMemory().schemaDump()
        for last in Schema.migrations.indices {
            // Build the database as version `last` shipped it, with rows
            // written at each step along the way.
            let queue = try DatabaseQueue(configuration: AppDatabase.configuration())
            for step in Schema.migrations[...last] {
                try Schema.migrator.migrate(queue, upTo: step.id)
                let seed = try #require(Self.seeds[step.id], "no seed for \(step.id)")
                try queue.write(seed)
            }
            let counts = try queue.read { db in
                try Dictionary(uniqueKeysWithValues: Schema.userTables.compactMap { table -> (String, Int)? in
                    guard try db.tableExists(table) else { return nil }
                    return (table, try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0)
                })
            }
            let installId = try queue.read { db in
                try String.fetchOne(db, sql: "SELECT install_id FROM settings WHERE id = 1")
            }
            let (storedQueue, introDone, snapshot, wipeSeq) = try queue.read { db in
                (try Data.fetchOne(db, sql: "SELECT data FROM telemetry_queue WHERE id = 1"),
                 try Bool.fetchOne(db, sql: "SELECT intro_done FROM settings WHERE id = 1"),
                 try Data.fetchOne(db, sql: "SELECT data FROM session_snapshot WHERE id = 1"),
                 try Int64.fetchOne(db, sql: "SELECT wipe_seq FROM settings WHERE id = 1"))
            }
            let nearby = try queue.read { db in
                try Data.fetchOne(db, sql: "SELECT data FROM nearby_snapshot WHERE id = 1")
            }

            let store = try DataStore(database: AppDatabase(queue), clock: TestClock().wall)
            let version = Schema.migrations[last].id
            #expect(try store.database.appliedMigrations() == Schema.migrations.map(\.id), "from \(version)")
            #expect(try store.database.schemaDump() == fresh, "upgraded schema differs from a new one, from \(version)")
            for (table, count) in counts {
                #expect(try store.database.rowCount(table) == count, "\(table) lost rows upgrading from \(version)")
            }
            // Every seeded row still reads back through the repositories.
            #expect(try store.events.engineHistory().count == counts["taste_event"] ?? 0)
            #expect(try store.savedMeals.all().count == counts["saved_meal"] ?? 0)
            #expect(try store.history.all().count == counts["meal_history"] ?? 0)
            let restrictions = try store.restrictions.load()
            #expect(restrictions.presets.count == counts["restriction_preset"] ?? 0)
            #expect(restrictions.custom.count == counts["restriction_custom"] ?? 0)
            #expect(installId != nil)
            #expect(try store.settings.installId() == installId, "the install id changed upgrading from \(version)")
            // Set, so a seed that stops writing them fails here.
            #expect(snapshot != nil, "the seed wrote no snapshot")
            #expect(storedQueue != nil, "the seed wrote no telemetry queue")
            #expect(introDone == true, "the seed did not set intro_done")
            // Data sharing is off by default; the seed turned it on, and an
            // upgrade must not turn it off.
            #expect(try store.settings.telemetryEnabled(), "the data-sharing choice was lost upgrading from \(version)")
            let seq = try #require(wipeSeq, "the seed wrote no wipe_seq")
            #expect(seq > 0, "the seed left wipe_seq at its default")
            #expect(try store.sessionSnapshot.load()?.data == snapshot, "from \(version)")
            #expect(nearby != nil, "the seed wrote no Nearby bytes")
            #expect(try store.sessionSnapshot.loadNearby() == nearby, "from \(version)")
            // A session saved before the upgrade still saves after it.
            #expect(try store.sessionSnapshot.epoch() == .init(wipeSeq: seq), "from \(version)")
            try store.sessionSnapshot.save(Data("after upgrade".utf8), epoch: .init(wipeSeq: seq),
                                           mark: try store.sessionSnapshot.currentMark())
            #expect(try store.settings.telemetryQueue() == storedQueue, "from \(version)")
            #expect(try store.settings.introDone() == introDone, "from \(version)")
        }
    }

    @Test("a new database applies every migration")
    func freshDatabaseIsCurrent() throws {
        let store = try Fixture.store()
        #expect(try store.database.appliedMigrations() == Schema.migrations.map(\.id))
    }

    @Test("the settings row exists with its defaults")
    func settingsDefaults() throws {
        let store = try Fixture.store()
        #expect(try store.database.rowCount("settings") == 1)
        #expect(try store.settings.previousOpener() == nil)
        #expect(throws: (any Error).self) {
            try store.database.write { db in try db.execute(sql: "INSERT INTO settings (id) VALUES (2)") }
        }
    }

    @Test("reopening a file keeps its data and runs no migration twice")
    func reopenOnDisk() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wsie-\(UUID().uuidString).sqlite")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: url.path + suffix)
            }
        }
        let clock = TestClock()
        let mealId: String
        do {
            let first = try DataStore.onDisk(url: url, clock: clock.wall)
            try first.restrictions.save(RestrictionSettings(presets: ["vegan"]))
            try first.events.append(.accepted, dishId: "pho-bo", sessionId: "s1", mode: .guided)
            mealId = try first.savedMeals.save(dishId: "pho-bo", sessionId: "s1", mode: .guided).meal.id
        }
        let second = try DataStore.onDisk(url: url, clock: clock.wall)
        #expect(try second.database.appliedMigrations() == Schema.migrations.map(\.id))
        #expect(try second.restrictions.load().presets == ["vegan"])
        #expect(try second.events.count() == 2)
        #expect(try second.savedMeals.meal(mealId) != nil, "ids must survive a relaunch")
        #expect(try second.database.rowCount("settings") == 1)
    }
}

/// Stored values outlive the code that wrote them.
@Suite("Stable stored values")
struct StableValueTests {
    @Test("enum columns carry no list of allowed values")
    func noValueListsInSchema() throws {
        // A value list would make an older build refuse a row that a newer
        // build or a sync wrote, and each new case would need a table rebuild.
        for line in try AppDatabase.inMemory().schemaDump() {
            #expect(!line.contains("IN ('"), "value list in \(line)")
        }
    }

    @Test("raw values written to the database never change")
    func rawValuesAreFrozen() {
        // Renaming a case orphans every stored row that used the old name.
        // Adding a case is fine: add its raw value here.
        #expect(Set(HistoryEvent.Kind.allCases.map(\.rawValue)) ==
            ["impression", "accepted", "saved", "directions", "confirmedEaten", "rejected"])
        #expect(SessionMode(rawValue: "guided") == .guided)
        #expect(SessionMode(rawValue: "instant") == .instant)
        #expect(Set(MealConfirmation.allCases.map(\.rawValue)) == ["pending", "eaten", "notEaten"])
        #expect(PlaceSource.yelp.rawValue == "yelp")
        #expect(PlaceSource.apple.rawValue == "apple")
    }

    @Test("a place source this build does not know survives save, load and JSON")
    func unknownPlaceSourceRoundTrips() throws {
        let store = try Fixture.store()
        let place = try PlaceRef(source: PlaceSource("newmaps"), id: "newmaps-place-1")

        let saved = try store.savedMeals.save(dishId: "pho-bo", place: place, note: "corner spot", sessionId: nil,
                                              mode: .guided).meal
        #expect(try store.savedMeals.meal(saved.id)?.place == place)
        #expect(try store.savedMeals.meal(dishId: "pho-bo", place: place)?.id == saved.id)
        #expect(try store.savedMeals.save(dishId: "pho-bo", place: place, sessionId: nil, mode: .guided).meal.id
            == saved.id)

        let entry = try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .guided, place: place)
        #expect(try store.history.entry(entry.id)?.place == place)

        let json = try JSONEncoder().encode(place)
        #expect(String(decoding: json, as: UTF8.self).contains(#""source":"newmaps""#))
        #expect(try JSONDecoder().decode(PlaceRef.self, from: json) == place)
    }

    @Test("every event kind and mode this build writes reads back")
    func everyKindRoundTrips() throws {
        let store = try Fixture.store()
        for kind in HistoryEvent.Kind.allCases {
            for mode in [SessionMode.guided, .instant] {
                try store.events.append(kind, dishId: "pho-bo", sessionId: nil, mode: mode)
            }
        }
        let history = try store.events.engineHistory()
        #expect(history.count == HistoryEvent.Kind.allCases.count * 2)
        #expect(Set(history.map(\.type)) == Set(HistoryEvent.Kind.allCases))
    }

    @Test("values this build does not know are kept and skipped, not refused")
    func unknownValuesAreKept() throws {
        let store = try Fixture.store()
        let time = Fixture.start.timeIntervalSince1970
        try store.database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO taste_event (uid, dish_id, kind, occurred_at, mode)
                    VALUES ('future-1', 'pho-bo', 'liked', ?, 'guided'), ('future-2', 'pho-bo', 'accepted', ?, 'later')
                    """,
                arguments: [time, time])
            try db.execute(
                sql: """
                    INSERT INTO meal_history (uid, dish_id, chosen_at, mode, confirmation, confirmed_at, updated_at)
                    VALUES ('future-3', 'pho-bo', ?, 'guided', 'skipped', ?, ?)
                    """,
                arguments: [time, time, time])
            try db.execute(
                sql: """
                    INSERT INTO saved_meal (uid, dish_id, place_provider, place_id, saved_at, updated_at)
                    VALUES ('future-4', 'pho-bo', 'newmaps', 'p1', ?, ?)
                    """,
                arguments: [time, time])
        }
        try store.events.append(.accepted, dishId: "ramen", sessionId: nil, mode: .guided)

        #expect(try store.events.count() == 3)
        #expect(try store.events.engineHistory().map(\.dishId) == ["ramen"])
        #expect(try store.history.all().isEmpty)
        #expect(try store.database.rowCount("meal_history") == 1)
        let meal = try #require(try store.savedMeals.meal("future-4"))
        #expect(meal.place == Fixture.place(PlaceSource("newmaps"), "p1"))
    }

    @Test("the event log is append-only")
    func eventLogIsAppendOnly() throws {
        let store = try Fixture.store()
        try store.events.append(.accepted, dishId: "pho-bo", sessionId: nil, mode: .guided)
        #expect(throws: (any Error).self) {
            try store.database.write { db in try db.execute(sql: "UPDATE taste_event SET kind = 'rejected'") }
        }
        try store.events.forgetDish("pho-bo")
        #expect(try store.events.count() == 0)
    }

    /// User tables without a `uid`, and why. Every other user table must
    /// have `uid TEXT NOT NULL UNIQUE`.
    static let withoutUid: [String: String] = [
        // A set replaced whole on every save, so a row id would change each
        // time. The preset id is the row's own key (UNIQUE); a sync merges
        // on the value.
        "restriction_preset": "keyed by preset_id",
        // The same; the entry text is the key (UNIQUE, compared as BINARY:
        // scalar for scalar).
        "restriction_custom": "keyed by entry",
        // One row on this device (id = 1), replaced whole; a sync never
        // copies a session in progress.
        "session_snapshot": "one local row",
        // Nearby's part of the same session.
        "nearby_snapshot": "one local row",
        // The same: one row of this device's unsent telemetry.
        "telemetry_queue": "one local row",
    ]

    /// User tables without `updated_at`, and why. Every other user table
    /// must have `updated_at REAL NOT NULL`.
    static let withoutUpdatedAt: [String: String] = [
        // Rows are never edited, only replaced.
        "restriction_preset": "replaced, never edited",
        "restriction_custom": "replaced, never edited",
        // Append-only (a trigger refuses updates): occurred_at is its only
        // time.
        "taste_event": "append-only",
        // Replaced whole on each save; saved_at is its only time.
        "session_snapshot": "replaced, never edited",
        // Replaced whole on each save, and keeps no time at all.
        "nearby_snapshot": "replaced, never edited",
        "telemetry_queue": "replaced, never edited",
    ]

    @Test("every user table has a uid and updated_at, or a written reason not to")
    func syncColumns() throws {
        let database = try AppDatabase.inMemory()
        let exempt = Set(Self.withoutUid.keys).union(Self.withoutUpdatedAt.keys)
        #expect(exempt.isSubset(of: Schema.userTables), "an exception names a table that is not a user table")
        for table in Schema.userTables {
            let columns = try database.read { db in try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))") }
            func column(_ name: String) -> Row? {
                columns.first { row in (row["name"] as String) == name }
            }

            if Self.withoutUid[table] == nil {
                let uid = try #require(column("uid"), "\(table) has no uid")
                #expect((uid["type"] as String) == "TEXT" && (uid["notnull"] as Int) == 1, "\(table).uid")
                #expect(try database.uniqueColumns(table).contains(["uid"]), "\(table).uid is not UNIQUE")
            } else {
                #expect(column("uid") == nil, "\(table) has a uid now: drop it from withoutUid")
            }
            if Self.withoutUpdatedAt[table] == nil {
                let updatedAt = try #require(column("updated_at"), "\(table) has no updated_at")
                #expect((updatedAt["type"] as String) == "REAL" && (updatedAt["notnull"] as Int) == 1,
                        "\(table).updated_at")
            } else {
                #expect(column("updated_at") == nil, "\(table) has updated_at now: drop it from withoutUpdatedAt")
            }
        }
    }

    @Test("a place needs a source and an id that are not blank, in code and in JSON")
    func placeRefValidates() throws {
        #expect(throws: PlaceRef.Invalid.self) { try PlaceRef(source: PlaceSource(""), id: "x") }
        #expect(throws: PlaceRef.Invalid.self) { try PlaceRef(source: .yelp, id: "  ") }
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(PlaceRef.self, from: Data(#"{"source":"yelp","id":""}"#.utf8))
        }
        #expect(try PlaceRef(source: .yelp, id: "b1").id == "b1")
    }

    @Test("every row the user makes gets its own uid")
    func uidsAreUnique() throws {
        let store = try Fixture.store()
        for dish in ["a", "b", "c"] {
            try store.events.record(.impression, dishId: dish, sessionId: nil, mode: .guided)
            try store.savedMeals.save(dishId: dish, sessionId: nil, mode: .guided)
            try store.history.record(dishId: dish, sessionId: nil, mode: .guided)
        }
        let uids = try store.database.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT uid FROM taste_event UNION ALL SELECT uid FROM saved_meal UNION ALL SELECT uid FROM meal_history")
        }
        // Per dish: an impression, a saved event, an accepted event, a saved
        // meal and a history entry.
        #expect(uids.count == 15)
        #expect(Set(uids).count == 15)
        #expect(uids.allSatisfy { UUID(uuidString: $0) != nil })
    }
}
