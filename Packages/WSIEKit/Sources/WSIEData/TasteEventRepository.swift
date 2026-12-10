import DishEngine
import Foundation
import GRDB

/// The append-only feedback log the engine learns from (spec section 6).
///
/// Callers record an `impression` only once the dish is on screen, and
/// `accepted` only on an explicit tap. Every write trims the log to
/// `retention`, so it never grows past what the engine reads.
public struct TasteEventRepository: Sendable {
    let database: AppDatabase
    let clock: WallClock
    public let retention: EventRetention

    public init(database: AppDatabase, clock: WallClock, retention: EventRetention = .init()) {
        self.database = database
        self.clock = clock
        self.retention = retention
    }

    /// Appends one event stamped with the clock's time.
    public func record(_ kind: HistoryEvent.Kind, dishId: String, sessionId: String?,
                       mode: SessionMode, slot: String? = nil) throws {
        try database.write { db in
            try insert(db, kind: kind, dishId: dishId, sessionId: sessionId, mode: mode, slot: slot)
        }
    }

    /// The log as the engine reads it: events inside the retention window
    /// at the clock's time (none from the future), at most `maxEvents`,
    /// oldest first.
    public func engineHistory() throws -> [HistoryEvent] {
        let now = clock.now()
        return try database.read { db in try engineHistory(db, now: now) }
    }

    public func count() throws -> Int {
        try database.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM taste_event") ?? 0 }
    }

    /// "Forget this dish": deletes every event for it.
    public func forgetDish(_ dishId: String) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM taste_event WHERE dish_id = ?", arguments: [dishId])
        }
    }

    /// "Reset taste": clears the log and nothing else. Restrictions, saved
    /// meals, history and settings stay.
    public func removeAll() throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM taste_event")
        }
    }

    // MARK: Inside a transaction

    func insert(_ db: Database, kind: HistoryEvent.Kind, dishId: String, sessionId: String?,
                mode: SessionMode, slot: String?) throws {
        let now = clock.now()
        try db.execute(
            sql: """
                INSERT INTO taste_event (uid, dish_id, kind, occurred_at, session_id, mode, slot)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [Columns.newUid(), dishId, kind.rawValue, now.timeIntervalSince1970, sessionId, mode.rawValue,
                        slot])
        try prune(db, now: now)
    }

    func prune(_ db: Database, now: Date) throws {
        try db.execute(sql: "DELETE FROM taste_event WHERE occurred_at < ?", arguments: [retention.cutoff(now)])
        try db.execute(
            sql: """
                DELETE FROM taste_event WHERE id NOT IN (
                  SELECT id FROM taste_event ORDER BY occurred_at DESC, id DESC LIMIT ?
                )
                """,
            arguments: [retention.maxEvents])
    }

    func engineHistory(_ db: Database, now: Date) throws -> [HistoryEvent] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT dish_id, kind, occurred_at, mode, slot FROM taste_event
                WHERE occurred_at >= ? AND occurred_at <= ?
                ORDER BY occurred_at DESC, id DESC
                LIMIT ?
                """,
            arguments: [retention.cutoff(now), now.timeIntervalSince1970, retention.maxEvents])
        // A row whose kind or mode this build does not know (a newer build
        // or a sync wrote it) is skipped, not guessed at, and kept.
        return rows.reversed().compactMap { row -> HistoryEvent? in
            let kind: String = row["kind"]
            let mode: String = row["mode"]
            guard let type = HistoryEvent.Kind(rawValue: kind), let sessionMode = SessionMode(rawValue: mode) else {
                return nil
            }
            return HistoryEvent(
                dishId: row["dish_id"], type: type, timestamp: Columns.date(row, "occurred_at"),
                slot: row["slot"], mode: sessionMode)
        }
    }
}
