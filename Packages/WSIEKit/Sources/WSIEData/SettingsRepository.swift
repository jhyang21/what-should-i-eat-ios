import Foundation
import GRDB

/// The one settings row: install id, telemetry switch, the engine's pacing
/// memory and the erase count at the last "Reset taste".
public struct SettingsRepository: Sendable {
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
