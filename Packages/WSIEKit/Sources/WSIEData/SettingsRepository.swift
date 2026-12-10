import Foundation
import GRDB

/// The one settings row: install id, telemetry switch and the engine's
/// pacing memory.
public struct SettingsRepository: Sendable {
    let database: AppDatabase
    let makeInstallId: @Sendable () -> String

    /// `makeInstallId` is injected so UI fixtures get a stable id.
    public init(database: AppDatabase,
                makeInstallId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        self.database = database
        self.makeInstallId = makeInstallId
    }

    /// The anonymous install id telemetry sends. Minted on first read, and
    /// again after "Delete everything".
    public func installId() throws -> String {
        try database.write { db in
            if let id = try String.fetchOne(db, sql: "SELECT install_id FROM settings WHERE id = 1") {
                return id
            }
            let id = makeInstallId()
            try db.execute(sql: "UPDATE settings SET install_id = ? WHERE id = 1", arguments: [id])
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

    static func previousOpener(_ db: Database) throws -> String? {
        try String.fetchOne(db, sql: "SELECT previous_opener FROM settings WHERE id = 1")
    }
}
