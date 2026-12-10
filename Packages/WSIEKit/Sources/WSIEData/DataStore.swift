import DishEngine
import Foundation
import GRDB

/// Every repository over one database and one clock: what the composition
/// root builds once and hands to services and features.
public struct DataStore: Sendable {
    public let database: AppDatabase
    public let clock: WallClock
    public let restrictions: RestrictionRepository
    public let events: TasteEventRepository
    public let savedMeals: SavedMealRepository
    public let history: MealHistoryRepository
    public let settings: SettingsRepository

    public init(database: AppDatabase, clock: WallClock = .system, retention: EventRetention = .init(),
                makeInstallId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        self.database = database
        self.clock = clock
        let events = TasteEventRepository(database: database, clock: clock, retention: retention)
        self.events = events
        restrictions = RestrictionRepository(database: database)
        savedMeals = SavedMealRepository(database: database, clock: clock)
        history = MealHistoryRepository(database: database, clock: clock, events: events)
        settings = SettingsRepository(database: database, makeInstallId: makeInstallId)
    }

    /// The store on disk at `url`, or at `DatabaseLocation.defaultURL()`.
    public static func onDisk(url: URL? = nil, clock: WallClock = .system) throws -> DataStore {
        try DataStore(database: AppDatabase.onDisk(url: url), clock: clock)
    }

    /// An empty store in memory, for tests and UI fixtures.
    public static func inMemory(
        clock: WallClock, retention: EventRetention = .init(),
        makeInstallId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) throws -> DataStore {
        try DataStore(database: AppDatabase.inMemory(), clock: clock, retention: retention,
                  makeInstallId: makeInstallId)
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

    // MARK: Reset paths

    /// "Reset taste": clears the event log only (spec section 6: reset
    /// equals cold start; restrictions stay).
    public func resetTaste() throws {
        try events.removeAll()
    }

    /// "Delete everything": clears every user table in one transaction and
    /// resets settings. A new install id is minted on next read, so
    /// telemetry after the wipe cannot be linked to before. The telemetry
    /// switch keeps its value: a wipe never turns telemetry back on.
    public func deleteEverything() throws {
        try database.write { db in
            for table in Schema.userTables {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            try db.execute(
                sql: "UPDATE settings SET install_id = NULL, adaptable_opt_in = 0, previous_opener = NULL WHERE id = 1")
        }
    }
}
