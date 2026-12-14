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

    /// Replaces the snapshot with `data`, stamped with the store clock.
    /// Throws `SaveError.staleEpoch`, writing nothing, if "Delete
    /// everything" ran since `epoch` was read; the check and the write are
    /// one transaction. Throws for empty bytes (the table's CHECK), so a
    /// snapshot that loads is never empty.
    public func save(_ data: Data, epoch: Epoch) throws {
        let time = clock.now().timeIntervalSince1970
        try write(under: epoch) { db in
            try db.execute(
                sql: """
                    INSERT INTO session_snapshot (id, data, saved_at) VALUES (1, ?, ?)
                    ON CONFLICT (id) DO UPDATE SET data = excluded.data, saved_at = excluded.saved_at
                    """,
                arguments: [data, time])
        }
    }

    /// Runs `body` in one transaction with the epoch check, so a save
    /// under a stale epoch throws `SaveError.staleEpoch` and writes nothing.
    private func write(under epoch: Epoch, _ body: (Database) throws -> Void) throws {
        try database.write { db in
            guard try Self.epoch(db) == epoch else { throw SaveError.staleEpoch }
            try body(db)
        }
    }

    /// The snapshot last saved, with the store's epoch read in the same
    /// transaction, or nil.
    public func load() throws -> SessionSnapshot? {
        try database.read { db in
            let epoch = try Self.epoch(db)
            return try Row.fetchOne(db, sql: "SELECT data, saved_at FROM session_snapshot WHERE id = 1").map { row in
                SessionSnapshot(data: row["data"], savedAt: Columns.date(row, "saved_at"), epoch: epoch)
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
    /// layer encodes) with `data`. The same epoch rule as `save`: after
    /// "Delete everything" it throws `SaveError.staleEpoch` and writes
    /// nothing. Throws for empty bytes.
    public func saveNearby(_ data: Data, epoch: Epoch) throws {
        try write(under: epoch) { db in
            try db.execute(
                sql: """
                    INSERT INTO nearby_snapshot (id, data) VALUES (1, ?)
                    ON CONFLICT (id) DO UPDATE SET data = excluded.data
                    """,
                arguments: [data])
        }
    }

    /// Nearby's bytes last saved, or nil.
    public func loadNearby() throws -> Data? {
        try database.read { db in
            try Data.fetchOne(db, sql: "SELECT data FROM nearby_snapshot WHERE id = 1")
        }
    }

    /// Removes Nearby's bytes alone (the cover closed). A plain write, as
    /// `clear()` is.
    public func clearNearby() throws {
        try database.write { db in try db.execute(sql: "DELETE FROM nearby_snapshot") }
    }

    static func epoch(_ db: Database) throws -> Epoch {
        guard let wipeSeq = try Int64.fetchOne(db, sql: "SELECT wipe_seq FROM settings WHERE id = 1") else {
            throw MissingRow(table: "settings", key: "wipe_seq")
        }
        return Epoch(wipeSeq: wipeSeq)
    }
}
