import Foundation
import GRDB

/// The guided session in progress, kept so a relaunch can bring it back.
public struct SessionSnapshot: Sendable, Equatable {
    /// Bytes the features layer encodes; this layer never reads them.
    public let data: Data
    /// The store clock when `data` was saved.
    public let savedAt: Date
}

/// One snapshot at most, replaced whole on each save. "Reset taste",
/// "Forget this dish" and "Delete everything" clear it inside their own
/// transactions, so no snapshot outlives the taste it was built on.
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
                SessionSnapshot(data: row["data"], savedAt: Date(timeIntervalSince1970: row["saved_at"]))
            }
        }
    }

    /// Removes the snapshot ("Start over"). A plain write: the erase paths
    /// call `clear(_:)` inside their own transactions instead.
    public func clear() throws {
        try database.write { db in try Self.clear(db) }
    }

    static func clear(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM session_snapshot")
    }
}
