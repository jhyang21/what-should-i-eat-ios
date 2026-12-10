import DishEngine
import Foundation
import GRDB

/// The append-only feedback log the engine learns from (spec section 6).
///
/// Callers record an `impression` only once the dish is on screen, and
/// `accepted` only on an explicit tap. Every write trims the log to
/// `EventRetention.maxEvents`, dropping zero-signal events (impressions)
/// before any event that carries a signal. Nothing is deleted by age on a
/// write: a clock that jumps ahead must not wipe the log. `pruneExpired`
/// does the age trim, and refuses when the clock looks wrong.
public struct TasteEventRepository: Sendable {
    let database: AppDatabase
    let clock: WallClock
    let retention: EventRetention

    init(database: AppDatabase, clock: WallClock, retention: EventRetention) {
        self.database = database
        self.clock = clock
        self.retention = retention
    }

    /// Appends one event stamped with the clock's time.
    public func record(_ kind: HistoryEvent.Kind, dishId: String, sessionId: String?,
                       mode: SessionMode, slot: String? = nil) throws {
        let now = clock.now()
        try database.write { db in
            try insert(db, kind: kind, dishId: dishId, sessionId: sessionId, mode: mode, slot: slot, at: now)
        }
    }

    /// The log as the engine reads it: known kinds and modes inside the
    /// retention window at the clock's time (none from the future), at most
    /// `maxEvents`, oldest first.
    public func engineHistory() throws -> [HistoryEvent] {
        let now = clock.now()
        return try database.read { db in try engineHistory(db, now: now) }
    }

    public func count() throws -> Int {
        try database.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM taste_event") ?? 0 }
    }

    /// Deletes events older than the retention window. Returns how many
    /// went, or nil without deleting when the clock reads more than
    /// `EventRetention.pruneClockToleranceDays` past the newest event: the
    /// clock may be wrong, and the read filter hides old events anyway.
    /// The app calls this once a launch.
    @discardableResult
    public func pruneExpired() throws -> Int? {
        let now = clock.now()
        return try database.write { db in
            guard let newest = try Double.fetchOne(db, sql: "SELECT MAX(occurred_at) FROM taste_event") else {
                return 0
            }
            let tolerance = EventRetention.pruneClockToleranceDays * 86_400
            guard now.timeIntervalSince1970 - newest <= tolerance else { return nil }
            try db.execute(
                sql: "DELETE FROM taste_event WHERE occurred_at < ?", arguments: [retention.cutoff(now)])
            return db.changesCount
        }
    }

    /// "Forget this dish": deletes every event for it and keeps the time,
    /// so a meal of the dish chosen before now teaches nothing when
    /// confirmed later (`mayLearn`).
    public func forgetDish(_ dishId: String) throws {
        let time = clock.now().timeIntervalSince1970
        try database.erase { db in
            try db.execute(sql: "DELETE FROM taste_event WHERE dish_id = ?", arguments: [dishId])
            try db.execute(
                sql: """
                    INSERT INTO forgotten_dish (uid, dish_id, forgotten_at, updated_at) VALUES (?, ?, ?, ?)
                    ON CONFLICT (dish_id) DO UPDATE SET forgotten_at = excluded.forgotten_at,
                      updated_at = excluded.updated_at
                    """,
                arguments: [Columns.newUid(), dishId, time, time])
        }
    }

    // MARK: Inside a transaction

    /// The one rule for an event about a meal chosen earlier (today only
    /// `confirmedEaten`): log it only when the meal was chosen after the
    /// last "Reset taste" and after the last "Forget this dish" for its
    /// dish. Otherwise the answer would bring back taste the user removed.
    static func mayLearn(_ db: Database, dishId: String, chosenAt: Date) throws -> Bool {
        let erasedAt = try Double.fetchOne(
            db,
            sql: """
                SELECT MAX(erased_at) FROM (
                  SELECT taste_reset_at AS erased_at FROM settings WHERE id = 1
                  UNION ALL
                  SELECT forgotten_at FROM forgotten_dish WHERE dish_id = ?
                )
                """,
            arguments: [dishId])
        return erasedAt.map { chosenAt.timeIntervalSince1970 > $0 } ?? true
    }

    /// Appends one event stamped `at`, then applies the count cap.
    func insert(_ db: Database, kind: HistoryEvent.Kind, dishId: String, sessionId: String?,
                mode: SessionMode, slot: String?, at time: Date) throws {
        try db.execute(
            sql: """
                INSERT INTO taste_event (uid, dish_id, kind, occurred_at, session_id, mode, slot)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [Columns.newUid(), dishId, kind.rawValue, time.timeIntervalSince1970, sessionId,
                        mode.rawValue, slot])
        try capCount(db)
    }

    /// Keeps at most `maxEvents`: every signal-carrying event before any
    /// zero-signal one, then the most recently recorded. The cap ranks by
    /// recording order (`id`), not by timestamp, so an event stamped by a
    /// clock set ahead does not outlive the events recorded after it.
    /// Owner of a change: the sync phase, whose imported events get new ids
    /// and will need ranking by time.
    func capCount(_ db: Database) throws {
        let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM taste_event") ?? 0
        guard count > retention.maxEvents else { return }
        let zero = retention.zeroSignalKinds
        var arguments = StatementArguments(zero)
        arguments += [retention.maxEvents]
        try db.execute(
            sql: """
                DELETE FROM taste_event WHERE id NOT IN (
                  SELECT id FROM taste_event
                  ORDER BY kind NOT IN (\(Self.placeholders(zero.count))) DESC, id DESC
                  LIMIT ?
                )
                """,
            arguments: arguments)
    }

    func engineHistory(_ db: Database, now: Date) throws -> [HistoryEvent] {
        // Unknown kinds and modes (a newer build or a sync wrote them) are
        // filtered here, before the limit, so they never crowd out events
        // the engine can use. They stay stored.
        var arguments: StatementArguments = [retention.cutoff(now), now.timeIntervalSince1970]
        arguments += StatementArguments(Self.knownKinds)
        arguments += StatementArguments(Self.knownModes)
        arguments += [retention.maxEvents]
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT dish_id, kind, occurred_at, mode, slot FROM taste_event
                WHERE occurred_at >= ? AND occurred_at <= ?
                  AND kind IN (\(Self.placeholders(Self.knownKinds.count)))
                  AND mode IN (\(Self.placeholders(Self.knownModes.count)))
                ORDER BY occurred_at DESC, id DESC
                LIMIT ?
                """,
            arguments: arguments)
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

    // MARK: Known values

    static let knownKinds = HistoryEvent.Kind.allCases.map(\.rawValue).sorted()

    /// `SessionMode` is not `CaseIterable`. The exhaustive switch stops
    /// compiling when the engine adds a mode, so this list cannot fall
    /// behind.
    static let knownModes = [SessionMode.guided, .instant].map { mode -> String in
        switch mode {
        case .guided, .instant: mode.rawValue
        }
    }

    /// `?, ?, ?` for an `IN` list; `NULL` when empty, which matches nothing.
    static func placeholders(_ count: Int) -> String {
        count == 0 ? "NULL" : Array(repeating: "?", count: count).joined(separator: ", ")
    }
}
