import DishEngine
import Foundation
import GRDB

/// Saved meals: our dish id, an optional place reference and the user's own
/// note. Yelp terms: nothing else from the provider is stored; the place's
/// details are fetched again when the meal is shown online.
///
/// A meal's natural key is (dish, place): saving the same pair again
/// returns the same meal. A later sync must merge on that key as well as
/// on `uid` (see the decisions log in `docs/PROGRESS.md`).
public struct SavedMealRepository: Sendable {
    let database: AppDatabase
    let clock: WallClock
    /// A new save logs `saved`, in the same transaction.
    let events: TasteEventRepository

    init(database: AppDatabase, clock: WallClock, events: TasteEventRepository) {
        self.database = database
        self.clock = clock
        self.events = events
    }

    /// Saves a dish, at a place or not, from the session it was shown in.
    /// A new save also logs one `saved` taste event, in the same
    /// transaction. Saving the same dish and place again logs nothing,
    /// keeps the meal's id, moves it to the top, and replaces the note only
    /// when a new one that is not blank is given. A new note over a
    /// different old one (compared scalar for scalar) erases the old text
    /// from the files, as `setNote` does. The note is kept as typed
    /// (`UserText`); one holding U+0000 throws `TextHoldsNull`.
    @discardableResult
    public func save(dishId: String, place: PlaceRef? = nil, note: String? = nil, sessionId: String?,
                     mode: SessionMode, slot: String? = nil) throws -> (meal: SavedMeal, isNew: Bool) {
        let note = try UserText.kept(note)
        let now = clock.now()
        let time = now.timeIntervalSince1970
        return try database.write(erasingIf: { db in
            if let uid = try Self.existingUid(db, dishId: dishId, place: place) {
                let old = try Self.require(db, uid: uid).note
                try db.execute(
                    sql: "UPDATE saved_meal SET saved_at = ?, updated_at = ?, note = IFNULL(?, note) WHERE uid = ?",
                    arguments: [time, time, note, uid])
                let replaced = if let note, let old { !TextShape.same(note, old) } else { false }
                return ((meal: try Self.require(db, uid: uid), isNew: false), replaced)
            }
            let uid = Columns.newUid()
            try db.execute(
                sql: """
                    INSERT INTO saved_meal (uid, dish_id, place_provider, place_id, note, saved_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [uid, dishId, place?.source.rawValue, place?.id, note, time, time])
            try events.insert(db, kind: .saved, dishId: dishId, sessionId: sessionId, mode: mode, slot: slot,
                              at: now)
            return ((meal: try Self.require(db, uid: uid), isNew: true), false)
        })
    }

    /// Replaces the note, kept as typed; nil or blank clears it. The old
    /// text is erased from the files. Returns false when no meal has that
    /// id.
    @discardableResult
    public func setNote(_ note: String?, for id: SavedMeal.ID) throws -> Bool {
        let note = try UserText.kept(note)
        let time = clock.now().timeIntervalSince1970
        return try database.erase { db in
            try db.execute(
                sql: "UPDATE saved_meal SET note = ?, updated_at = ? WHERE uid = ?",
                arguments: [note, time, id])
            return db.changesCount > 0
        }
    }

    /// Returns false when no meal has that id.
    @discardableResult
    public func remove(_ id: SavedMeal.ID) throws -> Bool {
        try database.erase { db in
            try db.execute(sql: "DELETE FROM saved_meal WHERE uid = ?", arguments: [id])
            return db.changesCount > 0
        }
    }

    /// Removes the meal saved for this dish and place (nil place: the one
    /// saved without a place). Returns false when there is none.
    @discardableResult
    public func remove(dishId: String, place: PlaceRef?) throws -> Bool {
        try database.erase { db in
            guard let uid = try Self.existingUid(db, dishId: dishId, place: place) else { return false }
            try db.execute(sql: "DELETE FROM saved_meal WHERE uid = ?", arguments: [uid])
            return true
        }
    }

    public func meal(_ id: SavedMeal.ID) throws -> SavedMeal? {
        try database.read { db in try Self.fetch(db, uid: id) }
    }

    /// The meal saved for this dish and place (nil place: the one saved
    /// without a place), or nil.
    public func meal(dishId: String, place: PlaceRef?) throws -> SavedMeal? {
        try database.read { db in
            try Self.existingUid(db, dishId: dishId, place: place).flatMap { try Self.fetch(db, uid: $0) }
        }
    }

    /// Newest first. Not capped: each row is a meal the user saved by hand.
    /// Owner of paging, if a list that long ever appears: the meals feature.
    public func all() throws -> [SavedMeal] {
        try database.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM saved_meal ORDER BY saved_at DESC, id DESC").map(Self.mapRow)
        }
    }

    // MARK: Rows

    static func existingUid(_ db: Database, dishId: String, place: PlaceRef?) throws -> String? {
        try String.fetchOne(
            db,
            sql: "SELECT uid FROM saved_meal WHERE dish_id = ? AND place_provider IS ? AND place_id IS ?",
            arguments: [dishId, place?.source.rawValue, place?.id])
    }

    static func fetch(_ db: Database, uid: String) throws -> SavedMeal? {
        try Row.fetchOne(db, sql: "SELECT * FROM saved_meal WHERE uid = ?", arguments: [uid]).map(mapRow)
    }

    /// A row written earlier in the same transaction.
    static func require(_ db: Database, uid: String) throws -> SavedMeal {
        guard let meal = try fetch(db, uid: uid) else { throw MissingRow(table: "saved_meal", key: uid) }
        return meal
    }

    static func mapRow(_ row: Row) -> SavedMeal {
        SavedMeal(
            id: row["uid"], dishId: row["dish_id"], place: Columns.place(row), note: row["note"],
            savedAt: Columns.date(row, "saved_at"))
    }
}
