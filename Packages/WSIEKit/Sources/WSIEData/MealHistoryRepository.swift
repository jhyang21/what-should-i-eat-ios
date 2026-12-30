import DishEngine
import Foundation
import GRDB

/// Meals the user chose ("I'm having this"), and the answer to
/// "Did you eat it?".
public struct MealHistoryRepository: Sendable {
    /// The longest list `all()` and `pending()` return by default, so one
    /// read stays bounded on the main actor; older entries stay stored.
    /// Owner: the meals feature, which adds paging if a history this long
    /// appears.
    public static let defaultLimit = 500

    let database: AppDatabase
    let clock: WallClock
    /// Choosing a meal logs `accepted`, and "Yes, I ate it" logs
    /// `confirmedEaten`, each in the same transaction as the row.
    let events: TasteEventRepository

    init(database: AppDatabase, clock: WallClock, events: TasteEventRepository) {
        self.database = database
        self.clock = clock
        self.events = events
    }

    /// "I'm having this": the session's entry for the dish, as
    /// `recordOnce` gives it.
    @discardableResult
    public func record(dishId: String, sessionId: String?, mode: SessionMode, slot: String? = nil,
                       place: PlaceRef? = nil) throws -> MealHistoryEntry {
        try recordOnce(dishId: dishId, sessionId: sessionId, mode: mode, slot: slot, place: place).entry
    }

    /// "I'm having this", once per session and dish. The first call adds a
    /// pending entry stamped with the clock's time and logs one `accepted`
    /// taste event, in one transaction. A later call for the same session
    /// and dish writes nothing and returns that entry as it is, answered or
    /// not, with `isNew` false. The key is the stored row, so it holds for
    /// every caller and across a relaunch; an entry removed in Meals no
    /// longer counts, and a nil session always adds.
    public func recordOnce(
        dishId: String, sessionId: String?, mode: SessionMode, slot: String? = nil, place: PlaceRef? = nil
    ) throws -> (entry: MealHistoryEntry, isNew: Bool) {
        let now = clock.now()
        let time = now.timeIntervalSince1970
        return try database.write { db in
            if let sessionId,
               let entry = try Row.fetchOne(
                   db,
                   sql: "SELECT * FROM meal_history WHERE session_id = ? AND dish_id = ? ORDER BY id DESC LIMIT 1",
                   arguments: [sessionId, dishId]).flatMap(Self.mapRow) {
                return (entry, false)
            }
            let uid = Columns.newUid()
            try db.execute(
                sql: """
                    INSERT INTO meal_history
                      (uid, dish_id, chosen_at, session_id, mode, slot, place_provider, place_id, chosen_seq,
                       updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [uid, dishId, time, sessionId, mode.rawValue, slot,
                            place?.source.rawValue, place?.id, try AppDatabase.eraseSeq(db), time])
            try events.insert(db, kind: .accepted, dishId: dishId, sessionId: sessionId, mode: mode, slot: slot,
                              at: now)
            guard let entry = try Self.fetch(db, uid: uid) else { throw MissingRow(table: "meal_history", key: uid) }
            return (entry, true)
        }
    }

    /// Sets the place the user went to (after "Directions"). Replacing a
    /// different place erases the old one from the files. Returns false
    /// when no entry has that id.
    @discardableResult
    public func attachPlace(_ place: PlaceRef, to id: MealHistoryEntry.ID) throws -> Bool {
        let time = clock.now().timeIntervalSince1970
        return try database.write(erasingIf: { db in
            // The raw columns, not `fetch`: a row this build cannot map (a
            // newer mode) still takes the place, and any stored part that
            // differs counts as replaced.
            guard let old = try Row.fetchOne(
                db, sql: "SELECT place_provider, place_id FROM meal_history WHERE uid = ?", arguments: [id])
            else { return (false, false) }
            let source: String? = old["place_provider"]
            let placeId: String? = old["place_id"]
            try db.execute(
                sql: "UPDATE meal_history SET place_provider = ?, place_id = ?, updated_at = ? WHERE uid = ?",
                arguments: [place.source.rawValue, place.id, time, id])
            // Scalar for scalar: an id canonically equal to the old one but
            // spelled with other scalars still replaces it, so its bytes go.
            func differs(_ stored: String?, _ new: String) -> Bool {
                stored.map { !TextShape.same($0, new) } ?? true
            }
            let replaced = (source != nil || placeId != nil)
                && (differs(source, place.source.rawValue) || differs(placeId, place.id))
            return (true, replaced)
        })
    }

    /// Records the answer to "Did you eat it?". Only a pending entry takes
    /// an answer, so `confirmedEaten` is logged at most once per meal.
    /// Returns false when the entry is missing or already answered.
    ///
    /// The event is stamped with the meal's `chosen_at` (when the user ate,
    /// near enough), not with the answer time; `confirmed_at` keeps that.
    /// A meal chosen before the last "Reset taste" or the last "Forget this
    /// dish" for its dish logs no event (`TasteEventRepository.mayLearn`),
    /// so the erase holds; the entry is still marked eaten.
    @discardableResult
    public func confirm(_ id: MealHistoryEntry.ID, ate: Bool) throws -> Bool {
        let now = clock.now()
        let time = now.timeIntervalSince1970
        return try database.write { db in
            guard let entry = try Self.fetch(db, uid: id), entry.confirmation == .pending else { return false }
            let answer: MealConfirmation = ate ? .eaten : .notEaten
            try db.execute(
                sql: "UPDATE meal_history SET confirmation = ?, confirmed_at = ?, updated_at = ? WHERE uid = ?",
                arguments: [answer.rawValue, time, time, id])
            let chosenSeq = try Int64.fetchOne(
                db, sql: "SELECT chosen_seq FROM meal_history WHERE uid = ?", arguments: [id]) ?? 0
            if ate, try TasteEventRepository.mayLearn(db, dishId: entry.dishId, chosenSeq: chosenSeq) {
                try events.insert(db, kind: .confirmedEaten, dishId: entry.dishId, sessionId: entry.sessionId,
                                  mode: entry.mode, slot: entry.slot, at: entry.chosenAt,
                                  recordedAt: now)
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
    public func pending(limit: Int = defaultLimit) throws -> [MealHistoryEntry] {
        try database.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM meal_history WHERE confirmation = ? ORDER BY chosen_at DESC, id DESC LIMIT ?",
                arguments: [MealConfirmation.pending.rawValue, limit]
            ).compactMap(Self.mapRow)
        }
    }

    /// Removes one entry. Its taste events stay; "Forget this dish" or
    /// "Reset taste" clears those. Returns false when no entry has that id.
    @discardableResult
    public func remove(_ id: MealHistoryEntry.ID) throws -> Bool {
        try database.erase { db in
            try db.execute(sql: "DELETE FROM meal_history WHERE uid = ?", arguments: [id])
            return db.changesCount > 0
        }
    }

    // MARK: Rows

    static func fetch(_ db: Database, uid: String) throws -> MealHistoryEntry? {
        try Row.fetchOne(db, sql: "SELECT * FROM meal_history WHERE uid = ?", arguments: [uid]).flatMap(mapRow)
    }

    /// An entry whose mode or answer this build does not know is skipped,
    /// not guessed at.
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
