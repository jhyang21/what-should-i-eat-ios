import Foundation
import GRDB

/// The guided session in progress, kept so a relaunch can bring it back.
public struct SessionSnapshot: Sendable, Equatable {
    /// Bytes the features layer encodes; this layer never reads them.
    public let data: Data
    /// The store clock when `data` was saved.
    public let savedAt: Date
}

/// One snapshot at most, replaced whole on each save.
///
/// Privacy: the bytes may hold place text the user typed (a Nearby origin).
/// `save` and `clear` are plain writes, so the bytes they replace or remove
/// stay in the `-wal` until the next erase or the next open. The removal
/// guarantee is the three erase paths: "Reset taste", "Forget this dish"
/// and "Delete everything" clear the snapshot inside their erase
/// transactions, which also empty the `-wal` (`AppDatabase.erase`). Start
/// over is not an erase: making it one would bump the erase count and
/// force a truncating checkpoint on every new session.
public struct SessionSnapshotRepository: Sendable {
    let database: AppDatabase
    let clock: WallClock

    /// Replaces the snapshot with `data`, stamped with the store clock.
    /// Throws for empty bytes (the table's CHECK), so a snapshot that loads
    /// is never empty.
    public func save(_ data: Data) throws {
        let time = clock.now().timeIntervalSince1970
        try database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO session_snapshot (id, data, saved_at) VALUES (1, ?, ?)
                    ON CONFLICT (id) DO UPDATE SET data = excluded.data, saved_at = excluded.saved_at
                    """,
                arguments: [data, time])
        }
    }

    /// The snapshot last saved, or nil.
    public func load() throws -> SessionSnapshot? {
        try database.read { db in
            try Row.fetchOne(db, sql: "SELECT data, saved_at FROM session_snapshot WHERE id = 1").map { row in
                SessionSnapshot(data: row["data"], savedAt: Columns.date(row, "saved_at"))
            }
        }
    }

    /// Removes the snapshot ("Start over"). A plain write (see the type's
    /// privacy note); the erase paths call `clear(_:)` inside their own
    /// transactions instead.
    public func clear() throws {
        try database.write { db in try Self.clear(db) }
    }

    static func clear(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM session_snapshot")
    }
}
