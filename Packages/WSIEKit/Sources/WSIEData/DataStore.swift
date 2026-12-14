import DishEngine
import Foundation
import GRDB

/// Every repository over one database and one clock: what the composition
/// root builds once and hands to services and features. This is the only
/// way to get a repository, so they all share the clock and the retention
/// the engine uses.
public struct DataStore: Sendable {
    public let database: AppDatabase
    public let clock: WallClock
    public let restrictions: RestrictionRepository
    public let events: TasteEventRepository
    public let savedMeals: SavedMealRepository
    public let history: MealHistoryRepository
    public let settings: SettingsRepository
    public let sessionSnapshot: SessionSnapshotRepository

    /// `config` must be the `EngineConfig` the app gives the engine: the
    /// event log keeps what the engine reads (`historyMax`, `historyDays`)
    /// and drops zero-signal kinds first (`signals`). Throws
    /// `EngineConfigError` for a config the engine refuses
    /// (`EngineConfig.validate`), so the store never keeps a log by numbers
    /// no engine runs on.
    public init(database: AppDatabase, clock: WallClock = .system, config: EngineConfig = .default,
                makeInstallId: @escaping @Sendable () -> String = Columns.newUid) throws {
        try config.validate()
        self.database = database
        self.clock = clock
        let events = TasteEventRepository(database: database, clock: clock, retention: EventRetention(config: config))
        self.events = events
        restrictions = RestrictionRepository(database: database)
        savedMeals = SavedMealRepository(database: database, clock: clock, events: events)
        history = MealHistoryRepository(database: database, clock: clock, events: events)
        settings = SettingsRepository(database: database, makeInstallId: makeInstallId)
        sessionSnapshot = SessionSnapshotRepository(database: database, clock: clock)
    }

    /// The store on disk at `url`, or at `DatabaseLocation.defaultURL()`.
    public static func onDisk(url: URL? = nil, clock: WallClock = .system,
                              config: EngineConfig = .default) throws -> DataStore {
        try DataStore(database: AppDatabase.onDisk(url: url), clock: clock, config: config)
    }

    /// An empty store in memory, for tests and UI fixtures.
    public static func inMemory(
        clock: WallClock, config: EngineConfig = .default,
        makeInstallId: @escaping @Sendable () -> String = Columns.newUid
    ) throws -> DataStore {
        try DataStore(database: AppDatabase.inMemory(), clock: clock, config: config, makeInstallId: makeInstallId)
    }

    // MARK: Engine inputs

    /// A session context built from the store in one read: restrictions for
    /// the hard filter, the event log for the prior and the taste model
    /// (both read `SessionContext.history`), the pacing opener, and the
    /// clock's time. The caller supplies what the store does not know.
    public func sessionContext(timeZone: TimeZone, region: Region = .init(), seed: UInt64,
                               temperatureC: Double? = nil) throws -> SessionContext {
        let now = clock.now()
        return try database.read { db in
            let restrictions = try RestrictionRepository.load(db)
            let history = try events.engineHistory(db, now: now)
            let opener = try SettingsRepository.previousOpener(db)
            return SessionContext(
                restrictions: restrictions, now: now, timeZone: timeZone, region: region, history: history,
                seed: seed, temperatureC: temperatureC, previousOpener: opener)
        }
    }

    /// The context of a session that starts at `start`, the same however
    /// late it is read: `now` is `start`, and the history is the log as it
    /// stood just before `start` (the age window and `historyMax` counted
    /// from `start`; events at or after it left out). The live start of a
    /// session and every rebuild of it read this with the same `start`, so
    /// both hand the engine the same history (app-spec 2.5). Restrictions
    /// and the opener are read as they are now. Holds while the clock only
    /// moves forward: an event stamped before `start` but written after it
    /// (a clock set back) shows in a rebuild only.
    public func sessionContext(startingAt start: Date, timeZone: TimeZone, region: Region = .init(), seed: UInt64,
                               temperatureC: Double? = nil) throws -> SessionContext {
        try database.read { db in
            let restrictions = try RestrictionRepository.load(db)
            let history = try events.engineHistory(db, now: start, beforeNow: true)
            let opener = try SettingsRepository.previousOpener(db)
            return SessionContext(
                restrictions: restrictions, now: start, timeZone: timeZone, region: region, history: history,
                seed: seed, temperatureC: temperatureC, previousOpener: opener)
        }
    }

    // MARK: Reset paths

    /// "Reset taste": clears the event log and the session snapshot (spec
    /// section 6: reset equals cold start; restrictions stay). The reset's
    /// erase count is kept, so a meal chosen before it and confirmed after
    /// logs nothing. The wipe count stays: a live session is still the
    /// user's, and its next snapshot save is expected.
    public func resetTaste() throws {
        try database.erase { db in
            try db.execute(sql: "DELETE FROM taste_event")
            try SessionSnapshotRepository.clear(db)
            try db.execute(sql: "UPDATE settings SET taste_reset_seq = erase_seq WHERE id = 1")
        }
    }

    /// "Delete everything": clears every user table in one transaction and
    /// resets settings. A new install id is minted on next read, so
    /// telemetry after the wipe cannot be linked to before; the stored
    /// telemetry queue (a user table) goes for the same reason. The
    /// telemetry switch keeps its value: a wipe never turns telemetry back
    /// on. The first-launch card shows again, since the restrictions it
    /// leads to are gone. The erase count keeps counting (it only grows);
    /// the days with activity go, since they tell when the app was used.
    /// The wipe count goes up, so a session live now can never save its
    /// snapshot again (`SessionSnapshotRepository.Epoch`).
    public func deleteEverything() throws {
        try database.erase { db in
            for table in Schema.userTables {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            try db.execute(
                sql: """
                    UPDATE settings SET install_id = NULL, previous_opener = NULL,
                      taste_reset_seq = NULL, activity_days = '', intro_done = 0, wipe_seq = wipe_seq + 1
                    WHERE id = 1
                    """)
        }
    }
}
