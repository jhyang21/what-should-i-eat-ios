import Foundation
import GRDB

/// Saved meals: our dish id, an optional place reference and the user's own
/// note. Yelp terms: nothing else from the provider is stored; the place's
/// details are fetched again when the meal is shown online.
public struct SavedMealRepository: Sendable {
    let database: AppDatabase
    let clock: WallClock

    public init(database: AppDatabase, clock: WallClock) {
        self.database = database
        self.clock = clock
    }

    /// Saves a dish, at a place or not. Saving the same dish and place again
    /// keeps its id, moves it to the top, and replaces the note only when a
    /// new non-empty one is given. The caller logs the `saved` taste event.
    @discardableResult
    public func save(dishId: String, place: PlaceRef? = nil, note: String? = nil) throws -> SavedMeal {
        let note = Columns.text(note)
        return try database.write { db in
            let now = clock.now().timeIntervalSince1970
            if let uid = try Self.existingUid(db, dishId: dishId, place: place) {
                try db.execute(
                    sql: "UPDATE saved_meal SET saved_at = ?, updated_at = ?, note = IFNULL(?, note) WHERE uid = ?",
                    arguments: [now, now, note, uid])
                return try Self.fetch(db, uid: uid)!
            }
            let uid = Columns.newUid()
            try db.execute(
                sql: """
                    INSERT INTO saved_meal (uid, dish_id, place_provider, place_id, note, saved_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [uid, dishId, place?.provider.rawValue, place?.id, note, now, now])
            return try Self.fetch(db, uid: uid)!
        }
    }

    /// Replaces the note; nil or blank clears it. Returns false when no meal
    /// has that id.
    @discardableResult
    public func setNote(_ note: String?, for id: SavedMeal.ID) throws -> Bool {
        try database.write { db in
            try db.execute(
                sql: "UPDATE saved_meal SET note = ?, updated_at = ? WHERE uid = ?",
                arguments: [Columns.text(note), clock.now().timeIntervalSince1970, id])
            return db.changesCount > 0
        }
    }

    public func remove(_ id: SavedMeal.ID) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM saved_meal WHERE uid = ?", arguments: [id])
        }
    }

    public func meal(_ id: SavedMeal.ID) throws -> SavedMeal? {
        try database.read { db in try Self.fetch(db, uid: id) }
    }

    public func isSaved(dishId: String, place: PlaceRef? = nil) throws -> Bool {
        try database.read { db in try Self.existingUid(db, dishId: dishId, place: place) != nil }
    }

    /// Newest first.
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
            arguments: [dishId, place?.provider.rawValue, place?.id])
    }

    static func fetch(_ db: Database, uid: String) throws -> SavedMeal? {
        try Row.fetchOne(db, sql: "SELECT * FROM saved_meal WHERE uid = ?", arguments: [uid]).map(mapRow)
    }

    /// A place whose provider this build does not know reads as no place;
    /// the meal itself still shows.
    static func mapRow(_ row: Row) -> SavedMeal {
        SavedMeal(
            id: row["uid"], dishId: row["dish_id"], place: Columns.place(row), note: row["note"],
            savedAt: Columns.date(row, "saved_at"))
    }
}
