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

    /// `config` must be the `EngineConfig` the app gives the engine: each
    /// live start trims the event log to what the engine reads
    /// (`historyMax`, `historyDays`), dropping zero-signal kinds first
    /// (`signals`); between live starts the log only grows. Throws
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

    /// The test hook (`StoreFaults`, app-spec 4.1): unarmed in every store
    /// `inMemory` makes, nil in the store on disk.
    package var faults: StoreFaults? { database.faults }

    /// An empty store in memory, for tests and UI fixtures.
    public static func inMemory(
        clock: WallClock, config: EngineConfig = .default,
        makeInstallId: @escaping @Sendable () -> String = Columns.newUid
    ) throws -> DataStore {
        try DataStore(database: AppDatabase.inMemory(), clock: clock, config: config, makeInstallId: makeInstallId)
    }

    // MARK: Engine inputs

    /// A new session's live start, in one write transaction: trims the
    /// event log (`TasteEventRepository.trimAtLiveStart`), ends every
    /// earlier session (`SessionSnapshotRepository.endEarlierSessions`), and
    /// reads the context at the clock's time. The mark in the result is
    /// for every rebuild (`sessionInput(asOf:...)`) and every save
    /// (app-spec 2.5).
    public func startSession(timeZone: TimeZone, region: Region = .init(), seed: UInt64,
                             temperatureC: Double? = nil) throws -> SessionInput {
        // As the snapshot row stores it, so a loaded mark equals this one.
        let now = Date(timeIntervalSince1970: clock.now().timeIntervalSince1970)
        return try database.write { db in
            let lastEventId = try events.trimAtLiveStart(db, now: now)
            let startSeq = try SessionSnapshotRepository.endEarlierSessions(db)
            let mark = HistoryMark(startedAt: now, lastEventId: lastEventId, startSeq: startSeq,
                                   readRule: events.retention.readRule)
            return SessionInput(context: try context(db, through: mark, timeZone: timeZone, region: region,
                                                     seed: seed, temperatureC: temperatureC), mark: mark)
        }
    }

    /// The input of the session that started live at `mark`, for a
    /// rebuild, bound to that same mark: `now` is the start and the history
    /// is, event for event, what the live start read, however late or after
    /// however many writes this runs (less any events "Reset taste" or
    /// "Forget this dish" took).
    /// Restrictions and the opener are read as they are now; a rebuild puts
    /// back the opener its start read (app-spec 2.5, step 2). Reads only.
    /// Throws `HistoryMark.RebuildError.readRuleChanged` when this build
    /// reads the log by another rule than the start's build.
    public func sessionInput(asOf mark: HistoryMark, timeZone: TimeZone, region: Region = .init(),
                             seed: UInt64, temperatureC: Double? = nil) throws -> SessionInput {
        guard mark.readRule == events.retention.readRule else { throw HistoryMark.RebuildError.readRuleChanged }
        return try database.read { db in
            SessionInput(context: try context(db, through: mark, timeZone: timeZone, region: region, seed: seed,
                                              temperatureC: temperatureC), mark: mark)
        }
    }

    /// Restrictions for the hard filter, the history through `mark` for
    /// the prior and the taste model, and the pacing opener; the caller
    /// supplies what the store does not know.
    private func context(_ db: Database, through mark: HistoryMark, timeZone: TimeZone, region: Region,
                         seed: UInt64, temperatureC: Double?) throws -> SessionContext {
        SessionContext(
            restrictions: try RestrictionRepository.load(db), now: mark.startedAt, timeZone: timeZone,
            region: region,
            history: try events.engineHistory(db, at: mark.startedAt, lastEventId: mark.lastEventId),
            seed: seed, temperatureC: temperatureC, previousOpener: try SettingsRepository.previousOpener(db))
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
    /// snapshot again (`SessionSnapshotRepository.Epoch`); so does the live
    /// start count, so no mark is the newest until the next live start.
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
            try SessionSnapshotRepository.bumpLiveStartSeq(db)
        }
    }
}
