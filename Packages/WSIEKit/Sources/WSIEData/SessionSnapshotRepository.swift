import Foundation
import GRDB

/// The guided session in progress, kept so a relaunch can bring it back.
public struct SessionSnapshot: Sendable, Equatable {
    /// Bytes the features layer encodes; this layer never reads them.
    public let data: Data
    /// The store clock when `data` was saved.
    public let savedAt: Date
    /// The store's epoch when this was read. It equals the install's
    /// epoch, since "Delete everything" clears the snapshot.
    public let epoch: SessionSnapshotRepository.Epoch
    /// The live start the saved session read as of, stored in the row with
    /// the bytes: the one copy. The restored session rebuilds through it
    /// (`DataStore.sessionInput(asOf:...)`) and saves with it.
    public let mark: HistoryMark
}

/// One snapshot at most, replaced whole on each save, and beside it, in a
/// table of its own, Nearby's bytes (`saveNearby`), which go wherever the
/// snapshot goes.
///
/// Privacy: Nearby's bytes may hold place text the user typed (an origin).
/// The saves and clears are plain writes, so the bytes they replace or
/// remove stay in the `-wal` until the next erase or the next open. The
/// removal guarantee is the three erase paths: "Reset taste", "Forget this
/// dish" and "Delete everything" clear both tables inside their erase
/// transactions, which also empty the `-wal` (`AppDatabase.erase`). Start
/// over is not an erase: making it one would bump the erase count and
/// force a truncating checkpoint on every new session.
///
/// A session can be live during an erase (Settings is a sheet over
/// Decide), so the store checks each save, and callers need no lock or
/// flag: each save carries the `Epoch` read for its install (`epoch()`),
/// and a save after "Delete everything" throws `SaveError.staleEpoch` and
/// writes nothing.
/// "Reset taste" and "Forget this dish" do not move the epoch: they clear
/// the snapshot, but the live session is still the user's and its next
/// save is expected.
///
/// A live start (`DataStore.startSession`) ends every earlier session
/// without moving the epoch: it clears the snapshot, and each save also
/// names its session's `HistoryMark`, taken only from the newest live
/// start. So an earlier session's late save (a debounced one, or a model
/// still held) writes nothing, and a restore never brings back a session
/// whose history the new start's trim may have cut.
///
/// The two overlap inside `save` but fence different things: the epoch,
/// any write after a wipe (by any model, with a session or not); the
/// mark, a save from a session a later live start ended.
public struct SessionSnapshotRepository: Sendable {
    /// The store's count of "Delete everything" runs (`settings.wipe_seq`)
    /// as a session read it. Only this layer makes one, so a caller cannot
    /// save with a count it did not read.
    public struct Epoch: Sendable, Equatable {
        let wipeSeq: Int64
    }

    public enum SaveError: Error, Equatable {
        /// "Delete everything" ran after the session read its epoch.
        case staleEpoch
        /// A newer live start, or a wipe, ended the session that saves.
        case endedSession
    }

    let database: AppDatabase
    let clock: WallClock

    /// The epoch the sessions of one install save with. The features layer
    /// reads it through readers it hands its models, and a reader handed
    /// out before a "Delete everything" refuses to read afterwards
    /// (docs/app-spec.md, 2.5, "Epoch"): a plain read there would give the
    /// new install's epoch, and the old session could save into it.
    public func epoch() throws -> Epoch {
        try database.read { db in try Self.epoch(db) }
    }

    /// Replaces the snapshot with `data`, stamped with the store clock, and
    /// stores `mark` beside it (`SessionSnapshot.mark`). Writes nothing and
    /// throws `SaveError.staleEpoch` if "Delete everything" ran since
    /// `epoch` was read, or `SaveError.endedSession` if `mark` is not the
    /// newest live start's; the checks and the write are one transaction.
    /// Throws for empty bytes (the table's CHECK), so a snapshot that loads
    /// is never empty.
    public func save(_ data: Data, epoch: Epoch, mark: HistoryMark) throws {
        let time = clock.now().timeIntervalSince1970
        try write(under: epoch, mark: mark) { db in
            try db.execute(
                sql: """
                    INSERT INTO session_snapshot (id, data, saved_at, start_seq, started_at, last_event_id, read_rule)
                    VALUES (1, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT (id) DO UPDATE SET
                      data = excluded.data, saved_at = excluded.saved_at, start_seq = excluded.start_seq,
                      started_at = excluded.started_at, last_event_id = excluded.last_event_id,
                      read_rule = excluded.read_rule
                    """,
                arguments: [data, time, mark.startSeq, mark.startedAt.timeIntervalSince1970, mark.lastEventId,
                            mark.readRule])
        }
    }

    /// Runs `body` in one transaction after both checks (see `save`).
    private func write(under epoch: Epoch, mark: HistoryMark, _ body: (Database) throws -> Void) throws {
        try database.write { db in
            guard try Self.epoch(db) == epoch else { throw SaveError.staleEpoch }
            guard try Self.liveStartSeq(db) == mark.startSeq else { throw SaveError.endedSession }
            try body(db)
        }
    }

    /// The snapshot last saved, with its mark and the store's epoch read in
    /// the same transaction, or nil. Only the newest live start's session is
    /// returned. `save` and the live start's clear already keep any other
    /// out; the filter is kept on purpose, so the rule holds in this read
    /// too (`EngineInputTests.restoreOnlyTheNewest`).
    public func load() throws -> SessionSnapshot? {
        try database.read { db in
            let epoch = try Self.epoch(db)
            return try Row.fetchOne(
                db, sql: """
                    SELECT data, saved_at, start_seq, started_at, last_event_id, read_rule
                    FROM session_snapshot WHERE id = 1 AND start_seq = ?
                    """,
                arguments: [try Self.liveStartSeq(db)]
            ).map { row in
                let lastEventId: Int64 = row["last_event_id"]
                let startSeq: Int64 = row["start_seq"]
                let readRule: String = row["read_rule"]
                return SessionSnapshot(
                    data: row["data"], savedAt: Columns.date(row, "saved_at"), epoch: epoch,
                    mark: HistoryMark(startedAt: Columns.date(row, "started_at"), lastEventId: lastEventId,
                                      startSeq: startSeq, readRule: readRule))
            }
        }
    }

    /// Removes the snapshot and Nearby's bytes ("Start over"). A plain
    /// write (see the type's privacy note); the erase paths call
    /// `clear(_:)` inside their own transactions instead.
    public func clear() throws {
        try database.write { db in try Self.clear(db) }
    }

    /// Every path that clears the snapshot clears Nearby's bytes with it.
    static func clear(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM session_snapshot")
        try db.execute(sql: "DELETE FROM nearby_snapshot")
    }

    // MARK: Nearby's bytes

    /// Replaces Nearby's bytes (its filters and origin, which the features
    /// layer encodes) with `data`. The same rules as `save`: after "Delete
    /// everything" it throws `SaveError.staleEpoch`, and under a mark a
    /// later live start ended it throws `SaveError.endedSession`; neither
    /// writes. Throws for empty bytes.
    public func saveNearby(_ data: Data, epoch: Epoch, mark: HistoryMark) throws {
        try write(under: epoch, mark: mark) { db in
            try db.execute(
                sql: """
                    INSERT INTO nearby_snapshot (id, data, start_seq) VALUES (1, ?, ?)
                    ON CONFLICT (id) DO UPDATE SET data = excluded.data, start_seq = excluded.start_seq
                    """,
                arguments: [data, mark.startSeq])
        }
    }

    /// Nearby's bytes last saved, or nil. Only the newest live start's are
    /// returned, by the same rule as `load()`.
    public func loadNearby() throws -> Data? {
        try database.read { db in
            try Data.fetchOne(
                db, sql: "SELECT data FROM nearby_snapshot WHERE id = 1 AND start_seq = ?",
                arguments: [try Self.liveStartSeq(db)])
        }
    }

    /// Removes Nearby's bytes alone (the cover closed). A plain write, as
    /// `clear()` is.
    public func clearNearby() throws {
        try database.write { db in try db.execute(sql: "DELETE FROM nearby_snapshot") }
    }

    /// A live start's part, inside its write transaction: clears the
    /// snapshot and counts the start, so every earlier mark is ended.
    /// Returns the count, for the new mark. The epoch stays.
    static func endEarlierSessions(_ db: Database) throws -> Int64 {
        try clear(db)
        try bumpLiveStartSeq(db)
        return try liveStartSeq(db)
    }

    /// Counts a live start or a wipe, which ends every mark made before it.
    static func bumpLiveStartSeq(_ db: Database) throws {
        try db.execute(sql: "UPDATE settings SET live_start_seq = live_start_seq + 1 WHERE id = 1")
    }

    static func liveStartSeq(_ db: Database) throws -> Int64 {
        guard let seq = try Int64.fetchOne(db, sql: "SELECT live_start_seq FROM settings WHERE id = 1") else {
            throw MissingRow(table: "settings", key: "live_start_seq")
        }
        return seq
    }

    static func epoch(_ db: Database) throws -> Epoch {
        guard let wipeSeq = try Int64.fetchOne(db, sql: "SELECT wipe_seq FROM settings WHERE id = 1") else {
            throw MissingRow(table: "settings", key: "wipe_seq")
        }
        return Epoch(wipeSeq: wipeSeq)
    }
}
