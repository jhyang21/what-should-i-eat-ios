import DishEngine
import Foundation
import GRDB

/// Meals the user chose ("I'm having this"), and the answer to
/// "Did you eat it?".
public struct MealHistoryRepository: Sendable {
    /// The longest list `all()` returns by default, so one read stays
    /// bounded on the main actor; older entries stay stored. Owner: the
    /// meals feature, which adds paging if a history this long appears.
    public static let defaultLimit = 500

    let database: AppDatabase
    let clock: WallClock
    /// "Yes, I ate it" also logs `confirmedEaten`, in the same transaction.
    let events: TasteEventRepository

    public init(database: AppDatabase, clock: WallClock, events: TasteEventRepository) {
        self.database = database
        self.clock = clock
        self.events = events
    }

    /// Adds a pending entry stamped with the clock's time. The caller logs
    /// the `accepted` event itself; this table is what the Meals screen
    /// lists.
    @discardableResult
    public func record(dishId: String, sessionId: String?, mode: SessionMode, slot: String? = nil,
                       place: PlaceRef? = nil) throws -> MealHistoryEntry {
        try database.write { db in
            let uid = Columns.newUid()
            let now = clock.now().timeIntervalSince1970
            try db.execute(
                sql: """
                    INSERT INTO meal_history
                      (uid, dish_id, chosen_at, session_id, mode, slot, place_provider, place_id, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [uid, dishId, now, sessionId, mode.rawValue, slot,
                            place?.provider.rawValue, place?.id, now])
            return try Self.fetch(db, uid: uid)!
        }
    }

    /// Sets the place the user went to (after "Directions"). Returns false
    /// when no entry has that id.
    @discardableResult
    public func attachPlace(_ place: PlaceRef, to id: MealHistoryEntry.ID) throws -> Bool {
        try database.write { db in
            try db.execute(
                sql: "UPDATE meal_history SET place_provider = ?, place_id = ?, updated_at = ? WHERE uid = ?",
                arguments: [place.provider.rawValue, place.id, clock.now().timeIntervalSince1970, id])
            return db.changesCount > 0
        }
    }

    /// Records the answer to "Did you eat it?". Only a pending entry takes
    /// an answer, so `confirmedEaten` is logged at most once per meal.
    /// Returns false when the entry is missing or already answered.
    @discardableResult
    public func confirm(_ id: MealHistoryEntry.ID, ate: Bool) throws -> Bool {
        try database.write { db in
            guard let entry = try Self.fetch(db, uid: id), entry.confirmation == .pending else { return false }
            let answer: MealConfirmation = ate ? .eaten : .notEaten
            let now = clock.now().timeIntervalSince1970
            try db.execute(
                sql: "UPDATE meal_history SET confirmation = ?, confirmed_at = ?, updated_at = ? WHERE uid = ?",
                arguments: [answer.rawValue, now, now, id])
            if ate {
                try events.insert(db, kind: .confirmedEaten, dishId: entry.dishId, sessionId: entry.sessionId,
                                  mode: entry.mode, slot: entry.slot)
            }
            return true
        }
    }

    public func entry(_ id: MealHistoryEntry.ID) throws -> MealHistoryEntry? {
        try database.read { db in try Self.fetch(db, uid: id) }
    }

    /// Newest first.
    public func all(limit: Int = defaultLimit) throws -> [MealHistoryEntry] {
        try database.read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM meal_history ORDER BY chosen_at DESC, id DESC LIMIT ?", arguments: [limit]
            ).compactMap(Self.mapRow)
        }
    }

    /// Entries still waiting for "Did you eat it?", newest first.
    public func pending() throws -> [MealHistoryEntry] {
        try database.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM meal_history WHERE confirmation = ? ORDER BY chosen_at DESC, id DESC",
                arguments: [MealConfirmation.pending.rawValue]
            ).compactMap(Self.mapRow)
        }
    }

    /// Removes one entry. Its taste events stay; "Forget this dish" or
    /// "Reset taste" clears those.
    public func remove(_ id: MealHistoryEntry.ID) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM meal_history WHERE uid = ?", arguments: [id])
        }
    }

    // MARK: Rows

    static func fetch(_ db: Database, uid: String) throws -> MealHistoryEntry? {
        try Row.fetchOne(db, sql: "SELECT * FROM meal_history WHERE uid = ?", arguments: [uid]).flatMap(mapRow)
    }

    /// An entry whose mode or answer this build does not know is skipped,
    /// not guessed at. A place with an unknown provider reads as no place.
    static func mapRow(_ row: Row) -> MealHistoryEntry? {
        let mode: String = row["mode"]
        let confirmation: String = row["confirmation"]
        guard let sessionMode = SessionMode(rawValue: mode),
              let answer = MealConfirmation(rawValue: confirmation) else { return nil }
        return MealHistoryEntry(
            id: row["uid"], dishId: row["dish_id"], chosenAt: Columns.date(row, "chosen_at"),
            sessionId: row["session_id"], mode: sessionMode, slot: row["slot"], place: Columns.place(row),
            confirmation: answer, confirmedAt: Columns.optionalDate(row, "confirmed_at"))
    }
}
