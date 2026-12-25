import GRDB

/// One schema step. Migrations run forward only, and one listed in
/// `shipped-migrations` (v1 is) never changes: add a new one, last.
/// `scripts/ci/check_shipped_migrations.py` holds the list, each listed
/// migration's SQL, this type and `Schema.migrator` as they are;
/// `MigrationTests` upgrades a seeded database from every earlier version.
/// Comments go in the Swift, not in the SQL (`Fingerprint.unreadable`).
struct Migration: Sendable {
    let id: String
    let statements: [String]
}

/// The schema as an ordered list of migrations.
///
/// Conventions, each held by a test:
/// - snake_case names; timestamps are `REAL` seconds since 1970
///   (`Date.timeIntervalSince1970`), so ordering and range queries are
///   plain numbers.
/// - Every user table has `uid TEXT NOT NULL UNIQUE`, a UUID minted once
///   and never changed, and `updated_at`, the time of the last edit. The
///   `uid` is the public id and the key a later sync merges on; the
///   integer `id` is local insertion order only and never leaves the
///   module. The exceptions, each with its reason, are listed in
///   `StableValueTests.withoutUid` and `withoutUpdatedAt`: the restriction
///   tables are sets replaced whole on each save, keyed by their value,
///   `taste_event` rows never change, so they have no `updated_at`, and
///   `session_snapshot`, `nearby_snapshot` and `telemetry_queue` are one
///   row each on this device that a sync never copies.
/// - `taste_event` is append-only: a trigger refuses updates. Rows leave
///   only by retention, "Forget this dish" or a reset.
/// - Enumerations are `TEXT` with no list of allowed values. An older build
///   must keep a row that a newer build or a sync wrote; its readers skip a
///   value they do not know. The Swift enums gate what this build writes.
///   A value list here would need a table rebuild for every new case. The
///   place source is open in Swift too (`PlaceSource`): an unknown one is
///   read back unchanged instead of skipped.
///
/// Yelp terms: a place is `place_provider` + `place_id` and nothing else.
/// The column keeps its v1 name; Swift calls it `PlaceRef.source`.
/// `YelpColumnGuardTests` holds the exact column list of every table and
/// checks column names only. No check reads values: that `note`,
/// `place_id`, `session_id`, `slot`, `telemetry_queue.data`,
/// `session_snapshot.data` and `nearby_snapshot.data` never hold provider
/// text is a rule for the layers that write them. The queue's events hold
/// no free text, only
/// enums, numbers, a catalogue dish id and a place source
/// (`TelemetryQueueSnapshot.StoredEvent` in WSIEServices, built only from a
/// `TelemetryEvent`, which has no field for any text); the snapshot's
/// check, `SnapshotPrivacyTests`, is owed by the features layer.
enum Schema {
    static let migrations: [Migration] = [
        Migration(id: "v1", statements: v1),
    ]

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        for migration in migrations {
            let statements = migration.statements
            migrator.registerMigration(migration.id) { db in
                for statement in statements {
                    try db.execute(sql: statement)
                }
            }
        }
        return migrator
    }

    /// Tables that hold the user's data, in the order `deleteEverything`
    /// clears them. `settings` is reset, not cleared.
    static let userTables = [
        "session_snapshot", "nearby_snapshot", "telemetry_queue", "taste_event", "forgotten_dish", "meal_history", "saved_meal", "restriction_preset", "restriction_custom",
    ]

    // MARK: v1

    private static let v1: [String] = [
        // One row. `install_id` is minted on first read (and again after
        // "delete everything"). Data sharing (`telemetry_enabled`) is off
        // until the user turns it on in Settings: consent comes first, even
        // for anonymous counts (App Review Guideline 5.1.1(ii)). "Delete
        // everything" keeps the choice.
        //
        // `erase_seq` counts erases (`AppDatabase.erase`) and only grows.
        // `taste_reset_seq` is its value at the last "Reset taste": a meal
        // chosen before it logs no taste event when confirmed later
        // (`TasteEventRepository.mayLearn`). A counter, not a time, so a
        // clock change cannot reorder a meal and an erase. It counts this
        // device's erases only, and `chosen_seq`, `taste_reset_seq` and
        // `forgotten_seq` are compared with it, so a sync must never copy
        // it from another device (no sync exists yet; nothing checks this).
        //
        // `activity_days` lists the most recent days (UTC day numbers,
        // comma-separated, newest first) on which an event was recorded,
        // at most `EventRetention.pruneEvidenceDays` of them. The age prune
        // needs that many days after an event's expiry before it deletes it.
        //
        // `wipe_seq` counts "Delete everything" runs and only grows. Each
        // save carries the value its install read and goes through only
        // while it is unchanged
        // (`SessionSnapshotRepository.Epoch`), so a session live during a
        // wipe never writes itself back. Like `erase_seq` it
        // is this device's alone; a sync must never copy it.
        //
        // `live_start_seq` counts live starts and wipes and only grows
        // (`SessionSnapshotRepository`). This device's alone.
        //
        // `intro_done` is 1 once the user has answered the first-launch
        // card; "Delete everything" sets it back to 0.
        """
        CREATE TABLE settings (
          id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
          install_id TEXT,
          telemetry_enabled INTEGER NOT NULL DEFAULT 0 CHECK (telemetry_enabled IN (0, 1)),
          previous_opener TEXT,
          erase_seq INTEGER NOT NULL DEFAULT 0,
          taste_reset_seq INTEGER,
          activity_days TEXT NOT NULL DEFAULT '',
          wipe_seq INTEGER NOT NULL DEFAULT 0,
          intro_done INTEGER NOT NULL DEFAULT 0 CHECK (intro_done IN (0, 1)),
          live_start_seq INTEGER NOT NULL DEFAULT 0
        )
        """,
        "INSERT INTO settings (id) VALUES (1)",

        // The guided session in progress, so a relaunch can bring it back:
        // one row, replaced whole on each save. `data` is bytes the features
        // layer encodes; this layer never reads them. `saved_at` is the
        // store clock at the save. `start_seq`, `started_at`,
        // `last_event_id` and `read_rule` are the saving session's
        // `HistoryMark`, its one stored copy (`SessionSnapshot.mark`).
        // Cleared inside the "Reset taste",
        // "Forget this dish" and "Delete everything" transactions and at
        // each live start. Empty bytes are refused: GRDB may bind them as
        // NULL, so they would not read back the same on every platform.
        """
        CREATE TABLE session_snapshot (
          id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
          data BLOB NOT NULL CHECK (length(data) > 0),
          saved_at REAL NOT NULL,
          start_seq INTEGER NOT NULL,
          started_at REAL NOT NULL,
          last_event_id INTEGER NOT NULL,
          read_rule TEXT NOT NULL
        )
        """,

        // Nearby's part of the session in progress, beside the snapshot:
        // one row, replaced whole on each save, as bytes the features layer
        // encodes (`SessionSnapshotRepository.saveNearby`). Its own table,
        // so Nearby can save before the snapshot's first save and one save
        // never rewrites the other's bytes. Cleared wherever the snapshot
        // is: Start over, each live start and the three erase transactions.
        // `start_seq` as in `session_snapshot`: Nearby's save is fenced by
        // it and needs no more of the mark. The bytes may hold a place
        // the user typed, so the same `-wal` note applies. No save time:
        // nothing reads one, so none is kept.
        """
        CREATE TABLE nearby_snapshot (
          id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
          data BLOB NOT NULL CHECK (length(data) > 0),
          start_seq INTEGER NOT NULL
        )
        """,

        // The telemetry client's queue: one row, replaced whole on each
        // flush, as bytes the client encodes. This layer never reads them
        // and holds them to `SettingsRepository.telemetryQueueMaxBytes`. Its
        // own table, not a `settings` column, so the busy settings row is
        // not rewritten with up to 256 KiB on each small change. No row
        // means an empty queue; empty bytes are refused, as for the
        // snapshot. Cleared by "Delete everything".
        """
        CREATE TABLE telemetry_queue (
          id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
          data BLOB NOT NULL CHECK (length(data) > 0)
        )
        """,

        // Active restrictions. Preset ids come from the catalogue's
        // `enums.json`; custom entries are kept as typed, scalar for scalar,
        // and read by the engine at session start. UNIQUE uses SQLite's
        // BINARY collation, which compares UTF-8 bytes, so two entries are
        // one only when their scalars are equal: the engine's own rule
        // (`ScalarText`, engine-spec "Custom free-text entries"). "Peanuts"
        // and "peanuts", or "café" composed and decomposed, stay two.
        """
        CREATE TABLE restriction_preset (
          position INTEGER PRIMARY KEY NOT NULL,
          preset_id TEXT NOT NULL UNIQUE CHECK (preset_id <> '')
        )
        """,
        """
        CREATE TABLE restriction_custom (
          position INTEGER PRIMARY KEY NOT NULL,
          entry TEXT NOT NULL UNIQUE CHECK (entry <> '')
        )
        """,

        // The engine's feedback log (`HistoryEvent`). `kind` and `mode` hold
        // the raw values of `HistoryEvent.Kind` and `SessionMode`. `id` is
        // `AUTOINCREMENT` so an id is never reused, even after the newest
        // row is deleted: a `HistoryMark` holds the last id a session's
        // start saw, and a later event must never fall under it. SQLite keeps
        // the high-water id in `sqlite_sequence`; it is a count, not user
        // data, and "Delete everything" leaves it.
        """
        CREATE TABLE taste_event (
          id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
          uid TEXT NOT NULL UNIQUE CHECK (uid <> ''),
          dish_id TEXT NOT NULL CHECK (dish_id <> ''),
          kind TEXT NOT NULL CHECK (kind <> ''),
          occurred_at REAL NOT NULL,
          session_id TEXT,
          mode TEXT NOT NULL CHECK (mode <> ''),
          slot TEXT
        )
        """,
        "CREATE INDEX taste_event_occurred_at ON taste_event (occurred_at)",
        "CREATE INDEX taste_event_dish_id ON taste_event (dish_id)",
        """
        CREATE TRIGGER taste_event_append_only BEFORE UPDATE ON taste_event
        BEGIN
          SELECT RAISE(ABORT, 'taste_event is append-only');
        END
        """,

        // "Forget this dish": `settings.erase_seq` at the last time the user
        // forgot each dish. With `settings.taste_reset_seq` it decides
        // whether a late "Yes, I ate it" may teach
        // (`TasteEventRepository.mayLearn`).
        """
        CREATE TABLE forgotten_dish (
          id INTEGER PRIMARY KEY NOT NULL,
          uid TEXT NOT NULL UNIQUE CHECK (uid <> ''),
          dish_id TEXT NOT NULL UNIQUE CHECK (dish_id <> ''),
          forgotten_seq INTEGER NOT NULL,
          updated_at REAL NOT NULL
        )
        """,

        // Saved meals: our dish id, an optional place reference and the
        // user's own note. Nothing from the provider.
        """
        CREATE TABLE saved_meal (
          id INTEGER PRIMARY KEY NOT NULL,
          uid TEXT NOT NULL UNIQUE CHECK (uid <> ''),
          dish_id TEXT NOT NULL CHECK (dish_id <> ''),
          place_provider TEXT CHECK (place_provider <> ''),
          place_id TEXT CHECK (place_id <> ''),
          note TEXT,
          saved_at REAL NOT NULL,
          updated_at REAL NOT NULL,
          CHECK ((place_provider IS NULL) = (place_id IS NULL))
        )
        """,
        "CREATE UNIQUE INDEX saved_meal_dish_place ON saved_meal (dish_id, IFNULL(place_provider, ''), IFNULL(place_id, ''))",
        "CREATE INDEX saved_meal_saved_at ON saved_meal (saved_at)",

        // Meal history: each "I'm having this", then the answer to
        // "Did you eat it?". `chosen_seq` is `settings.erase_seq` when the
        // meal was chosen. A row without one (a sync wrote it) counts as
        // chosen before every erase, so it never brings back erased taste.
        """
        CREATE TABLE meal_history (
          id INTEGER PRIMARY KEY NOT NULL,
          uid TEXT NOT NULL UNIQUE CHECK (uid <> ''),
          dish_id TEXT NOT NULL CHECK (dish_id <> ''),
          chosen_at REAL NOT NULL,
          session_id TEXT,
          mode TEXT NOT NULL CHECK (mode <> ''),
          slot TEXT,
          place_provider TEXT CHECK (place_provider <> ''),
          place_id TEXT CHECK (place_id <> ''),
          confirmation TEXT NOT NULL DEFAULT 'pending' CHECK (confirmation <> ''),
          confirmed_at REAL,
          chosen_seq INTEGER NOT NULL DEFAULT 0,
          updated_at REAL NOT NULL,
          CHECK ((place_provider IS NULL) = (place_id IS NULL)),
          CHECK ((confirmation = 'pending') = (confirmed_at IS NULL))
        )
        """,
        "CREATE INDEX meal_history_chosen_at ON meal_history (chosen_at)",
    ]
}
