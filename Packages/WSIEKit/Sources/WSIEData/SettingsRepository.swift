import Foundation
import GRDB

/// The one settings row (install id, telemetry switch, first-launch flag,
/// the engine's pacing memory, the erase count at the last "Reset taste"),
/// and the telemetry queue in its own one-row table.
public struct SettingsRepository: Sendable {
    /// The most bytes `setTelemetryQueue` keeps: 256 KiB. A bug that grows
    /// the queue without end must not grow the file with it; the row is
    /// replaced on every flush.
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

    public enum InstallIdError: Error, Equatable {
        /// `makeInstallId` gave an id that fails `isInstallIdShape`.
        case notALowercaseUUID
    }

    /// The anonymous install id telemetry and the edge functions send.
    /// Minted on first read, and again after "Delete everything". A plain
    /// read once minted. A stored id that fails `isInstallIdShape` (damaged,
    /// or written by a build before the rule) is replaced once, as if none
    /// was stored. The write keeps a good id another first read stored in
    /// between, so two first reads agree. Throws `InstallIdError` when
    /// `makeInstallId` gives a bad id, and stores nothing.
    public func installId() throws -> String {
        if let id = try database.read({ db in try Self.installId(db) }), Self.isInstallIdShape(id) {
            return id
        }
        let minted = makeInstallId()
        guard Self.isInstallIdShape(minted) else { throw InstallIdError.notALowercaseUUID }
        return try database.write { db in
            if let id = try Self.installId(db), Self.isInstallIdShape(id) { return id }
            try db.execute(sql: "UPDATE settings SET install_id = ? WHERE id = 1", arguments: [minted])
            guard let id = try Self.installId(db) else { throw MissingRow(table: "settings", key: "install_id") }
            return id
        }
    }

    /// The install id's shape, stated once: a lowercase UUID, 32 hex digits
    /// `0-9a-f` in groups of 8, 4, 4, 4 and 12 joined by `-`, the only shape
    /// the edge functions take (D13). Checked byte for byte. `InstallID` in
    /// WSIEServices takes the same set;
    /// `InstallIDTests.dataAndServicesAgreeOnTheShape` holds the two
    /// together.
    public static func isInstallIdShape(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        guard bytes.count == 36 else { return false }
        for (index, byte) in bytes.enumerated() {
            if [8, 13, 18, 23].contains(index) {
                guard byte == UInt8(ascii: "-") else { return false }
            } else {
                guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                    || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
                else { return false }
            }
        }
        return true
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
            try Data.fetchOne(db, sql: "SELECT data FROM telemetry_queue WHERE id = 1")
        }
    }

    /// Replaces the stored queue; nil or empty bytes remove it, so an empty
    /// queue is no row (GRDB may bind empty bytes as NULL, and the table
    /// refuses them). Throws `TelemetryQueueError.tooLarge` past
    /// `telemetryQueueMaxBytes` and keeps the bytes stored before.
    public func setTelemetryQueue(_ data: Data?) throws {
        if let data, data.count > Self.telemetryQueueMaxBytes {
            throw TelemetryQueueError.tooLarge(bytes: data.count)
        }
        try database.write { db in
            guard let data, !data.isEmpty else {
                try db.execute(sql: "DELETE FROM telemetry_queue")
                return
            }
            try db.execute(
                sql: """
                    INSERT INTO telemetry_queue (id, data) VALUES (1, ?)
                    ON CONFLICT (id) DO UPDATE SET data = excluded.data
                    """,
                arguments: [data])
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
