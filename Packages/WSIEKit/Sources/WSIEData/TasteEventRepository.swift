import DishEngine
import Foundation
import GRDB

/// The append-only feedback log the engine learns from (spec section 6).
///
/// `record` takes only the kinds that stand alone (`StandaloneKind`).
/// The others are logged with the row they belong to, in one transaction,
/// by the path that holds their check: `accepted` by
/// `MealHistoryRepository.record`, `confirmedEaten` by
/// `MealHistoryRepository.confirm` (`mayLearn`), `saved` by
/// `SavedMealRepository.save`. Callers record an `impression` only once
/// the dish is on screen; nothing here can check that (the app shell
/// owns it). Every write trims the log to
/// `EventRetention.maxEvents`, dropping zero-signal events (impressions)
/// before any event that carries a signal. Nothing is deleted by age on a
/// write: a clock that jumps ahead must not wipe the log. `pruneExpired`
/// does the age trim, and only on evidence from several days.
public struct TasteEventRepository: Sendable {
    let database: AppDatabase
    let clock: WallClock
    let retention: EventRetention

    init(database: AppDatabase, clock: WallClock, retention: EventRetention) {
        self.database = database
        self.clock = clock
        self.retention = retention
    }

    /// The event kinds with no row of their own elsewhere, which callers
    /// log directly. `TasteEventRepositoryTests.standaloneKinds` fails when
    /// the engine adds a kind, until it is put here or given its own path.
    public enum StandaloneKind: Sendable, Hashable, CaseIterable {
        case impression, directions, rejected

        var kind: HistoryEvent.Kind {
            switch self {
            case .impression: .impression
            case .directions: .directions
            case .rejected: .rejected
            }
        }
    }

    /// Appends one event stamped with the clock's time.
    public func record(_ kind: StandaloneKind, dishId: String, sessionId: String?,
                       mode: SessionMode, slot: String? = nil) throws {
        try append(kind.kind, dishId: dishId, sessionId: sessionId, mode: mode, slot: slot)
    }

    /// Appends an event of any kind, stamped with the clock's time, without
    /// the row or the check its own path adds. Internal: callers outside
    /// the module go through `record` or the kind's own path; tests use it
    /// to put the log in a given state.
    func append(_ kind: HistoryEvent.Kind, dishId: String, sessionId: String?,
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

    /// Deletes events past the retention window, and returns how many
    /// went. The app calls this once a launch.
    ///
    /// An event goes only when `EventRetention.pruneEvidenceDays` distinct
    /// days with recorded events fall after its expiry, and when it is past
    /// the window at the clock's time too. One session under a clock set
    /// far ahead is one day of evidence, so it deletes nothing; a clock set
    /// back moves the window back and drops the days after today, so it
    /// deletes nothing new either.
    ///
    /// Known limit: the days are clock days. A user who sets the clock to
    /// three later dates in one sitting, using the app on each, meets the
    /// rule. That user chose those dates; no network time is used.
    @discardableResult
    public func pruneExpired() throws -> Int {
        let now = clock.now()
        let today = EventRetention.day(now)
        return try database.write { db in
            let days = try Self.activityDays(db).filter { $0 <= today }
            guard days.count >= EventRetention.pruneEvidenceDays else { return 0 }
            let evidence = EventRetention.start(ofDay: days[EventRetention.pruneEvidenceDays - 1])
            try db.execute(
                sql: "DELETE FROM taste_event WHERE occurred_at < ?", arguments: [retention.cutoff(min(now, evidence))])
            return db.changesCount
        }
    }

    /// "Forget this dish": deletes every event for it and the session
    /// snapshot (which may list the dish as shown), and keeps the erase
    /// count, so a meal of the dish chosen before now teaches nothing when
    /// confirmed later (`mayLearn`).
    public func forgetDish(_ dishId: String) throws {
        let time = clock.now().timeIntervalSince1970
        try database.erase { db in
            try db.execute(sql: "DELETE FROM taste_event WHERE dish_id = ?", arguments: [dishId])
            try SessionSnapshotRepository.clear(db)
            try db.execute(
                sql: """
                    INSERT INTO forgotten_dish (uid, dish_id, forgotten_seq, updated_at) VALUES (?, ?, ?, ?)
                    ON CONFLICT (dish_id) DO UPDATE SET forgotten_seq = excluded.forgotten_seq,
                      updated_at = excluded.updated_at
                    """,
                arguments: [Columns.newUid(), dishId, try AppDatabase.eraseSeq(db), time])
        }
    }

    // MARK: Inside a transaction

    /// The one rule for an event about a meal chosen earlier (today only
    /// `confirmedEaten`): log it only when the meal was chosen after the
    /// last "Reset taste" and after the last "Forget this dish" for its
    /// dish. Otherwise the answer would bring back taste the user removed.
    ///
    /// "After" compares erase counts, not times: `chosenSeq` is
    /// `settings.erase_seq` when the meal was chosen, and each erase stores
    /// the count it raised. Equal means the meal came after that erase. A
    /// clock moved back or ahead cannot change the order.
    static func mayLearn(_ db: Database, dishId: String, chosenSeq: Int64) throws -> Bool {
        let erasedSeq = try Int64.fetchOne(
            db,
            sql: """
                SELECT MAX(seq) FROM (
                  SELECT taste_reset_seq AS seq FROM settings WHERE id = 1
                  UNION ALL
                  SELECT forgotten_seq FROM forgotten_dish WHERE dish_id = ?
                )
                """,
            arguments: [dishId])
        return erasedSeq.map { chosenSeq >= $0 } ?? true
    }

    /// Appends one event stamped `at`, applies the count cap, and notes the
    /// day of `recordedAt` (default: `at`) as a day with activity.
    func insert(_ db: Database, kind: HistoryEvent.Kind, dishId: String, sessionId: String?,
                mode: SessionMode, slot: String?, at time: Date, recordedAt: Date? = nil) throws {
        try db.execute(
            sql: """
                INSERT INTO taste_event (uid, dish_id, kind, occurred_at, session_id, mode, slot)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [Columns.newUid(), dishId, kind.rawValue, time.timeIntervalSince1970, sessionId,
                        mode.rawValue, slot])
        try capCount(db)
        try Self.noteActivity(db, day: EventRetention.day(recordedAt ?? time))
    }

    /// The days in `settings.activity_days`, newest first.
    static func activityDays(_ db: Database) throws -> [Int64] {
        let text = try String.fetchOne(db, sql: "SELECT activity_days FROM settings WHERE id = 1") ?? ""
        return text.split(separator: ",").compactMap { Int64($0) }
    }

    /// Adds `day` to the activity days and keeps the newest
    /// `pruneEvidenceDays`. Days after `day` go: they were written under a
    /// clock set ahead (or this clock is behind), and kept they would stand
    /// in for real days. Dropping real days under a clock set back costs
    /// only a later prune.
    static func noteActivity(_ db: Database, day: Int64) throws {
        let days = try activityDays(db)
        let kept = Array((days.filter { $0 < day } + [day]).sorted(by: >).prefix(EventRetention.pruneEvidenceDays))
        guard kept != days else { return }
        try db.execute(
            sql: "UPDATE settings SET activity_days = ? WHERE id = 1",
            arguments: [kept.map(String.init).joined(separator: ",")])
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

    /// The log the engine reads at `now`: the newest `maxEvents` events
    /// inside the age window, oldest first. `beforeNow` leaves out events
    /// at `now` itself, for a context as of a session's start
    /// (`DataStore.sessionContext(startingAt:...)`).
    func engineHistory(_ db: Database, now: Date, beforeNow: Bool = false) throws -> [HistoryEvent] {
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
                WHERE occurred_at >= ? AND occurred_at \(beforeNow ? "<" : "<=") ?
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
