import Foundation
import GRDB

/// The one settings row: install id, telemetry switch and queue, the
/// first-launch flag, the engine's pacing memory and the erase count at the
/// last "Reset taste".
public struct SettingsRepository: Sendable {
    /// The most bytes `setTelemetryQueue` keeps: 256 KiB. A bug that grows
    /// the queue without end must not grow the file with it; the row is
    /// rewritten on every flush.
    ///
    /// Owner: WSIEData. Its check is owed by Phase 8 (app shell):
    /// `DataTelemetryQueueStoreTests` will encode the telemetry client's
    /// largest queue (`queueCapacity` events plus one pending batch, every
    /// field set) and fail if it does not fit, so a larger client queue
    /// raises this number in the same change. Only the shell sees both this
    /// number and the client.
    /// Removal condition: the queue moves to a table with one row per
    /// event, bounded by row count instead.
    public static let telemetryQueueMaxBytes = 256 * 1024

    public enum TelemetryQueueError: Error, Equatable {
        /// More than `telemetryQueueMaxBytes`; the bytes kept before stay.
        case tooLarge(bytes: Int)
    }

    let database: AppDatabase
    let makeInstallId: @Sendable () -> String

    /// `makeInstallId` is injected so UI fixtures get a stable id.
    init(database: AppDatabase, makeInstallId: @escaping @Sendable () -> String) {
        self.database = database
        self.makeInstallId = makeInstallId
    }

    /// The anonymous install id telemetry sends. Minted on first read, and
    /// again after "Delete everything". A plain read once minted; the write
    /// sets the id only if it is still empty, so two first reads agree.
    public func installId() throws -> String {
        if let id = try database.read({ db in try Self.installId(db) }) {
            return id
        }
        let minted = makeInstallId()
        return try database.write { db in
            try db.execute(
                sql: "UPDATE settings SET install_id = ? WHERE id = 1 AND install_id IS NULL", arguments: [minted])
            guard let id = try Self.installId(db) else { throw MissingRow(table: "settings", key: "install_id") }
            return id
        }
    }

    public func telemetryEnabled() throws -> Bool {
        try database.read { db in
            try Bool.fetchOne(db, sql: "SELECT telemetry_enabled FROM settings WHERE id = 1") ?? true
        }
    }

    public func setTelemetryEnabled(_ enabled: Bool) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE settings SET telemetry_enabled = ? WHERE id = 1", arguments: [enabled])
        }
    }

    /// The telemetry client's queue as it last saved it, or nil. The bytes
    /// are the client's (`TelemetryQueueStoring` in WSIEServices); this
    /// layer never decodes them.
    public func telemetryQueue() throws -> Data? {
        try database.read { db in
            try Data.fetchOne(db, sql: "SELECT telemetry_queue FROM settings WHERE id = 1")
        }
    }

    /// Replaces the stored queue; nil or empty bytes clear it (GRDB may
    /// bind empty bytes as NULL, so empty is stored as nil everywhere).
    /// Throws `TelemetryQueueError.tooLarge` past `telemetryQueueMaxBytes`
    /// and keeps the bytes stored before.
    public func setTelemetryQueue(_ data: Data?) throws {
        if let data, data.count > Self.telemetryQueueMaxBytes {
            throw TelemetryQueueError.tooLarge(bytes: data.count)
        }
        let stored = data?.isEmpty == false ? data : nil
        try database.write { db in
            try db.execute(sql: "UPDATE settings SET telemetry_queue = ? WHERE id = 1", arguments: [stored])
        }
    }

    /// True once the user has answered the first-launch card. False on a
    /// new install and again after "Delete everything".
    public func introDone() throws -> Bool {
        try database.read { db in
            try Bool.fetchOne(db, sql: "SELECT intro_done FROM settings WHERE id = 1") ?? false
        }
    }

    public func setIntroDone() throws {
        try database.write { db in
            try db.execute(sql: "UPDATE settings SET intro_done = 1 WHERE id = 1")
        }
    }

    /// The first question of the last session, for the engine's pacing rule
    /// (`SessionContext.previousOpener`).
    public func previousOpener() throws -> String? {
        try database.read { db in try Self.previousOpener(db) }
    }

    public func setPreviousOpener(_ questionId: String?) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE settings SET previous_opener = ? WHERE id = 1", arguments: [questionId])
        }
    }

    static func installId(_ db: Database) throws -> String? {
        try String.fetchOne(db, sql: "SELECT install_id FROM settings WHERE id = 1")
    }

    static func previousOpener(_ db: Database) throws -> String? {
        try String.fetchOne(db, sql: "SELECT previous_opener FROM settings WHERE id = 1")
    }

    /// The erase count at the last "Reset taste", or nil.
    static func tasteResetSeq(_ db: Database) throws -> Int64? {
        try Int64.fetchOne(db, sql: "SELECT taste_reset_seq FROM settings WHERE id = 1")
    }
}
