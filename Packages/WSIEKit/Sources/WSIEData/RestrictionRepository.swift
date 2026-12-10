import DishEngine
import Foundation
import GRDB

/// The active diet restrictions, stored and returned as the engine's own
/// `RestrictionSettings`. This store keeps what the user chose; the engine
/// decides what it means (unknown preset ids fail closed there).
public struct RestrictionRepository: Sendable {
    let database: AppDatabase

    init(database: AppDatabase) {
        self.database = database
    }

    public func load() throws -> RestrictionSettings {
        try database.read { db in try Self.load(db) }
    }

    /// Replaces every restriction in one transaction. Order is kept; a
    /// repeated preset, or a custom entry repeated in any letter case, is
    /// kept once; blank custom entries are dropped. Custom entries are
    /// trimmed but otherwise kept as typed. An entry the user removed is
    /// erased from the files (`AppDatabase.erase`).
    public func save(_ settings: RestrictionSettings) throws {
        var presets: [String] = []
        for id in settings.presets where !id.isEmpty && !presets.contains(id) { presets.append(id) }
        var custom: [String] = []
        for typed in settings.custom {
            guard let entry = Columns.text(typed) else { continue }
            if !custom.contains(where: { $0.caseInsensitiveCompare(entry) == .orderedSame }) { custom.append(entry) }
        }
        try database.erase { db in
            try db.execute(sql: "DELETE FROM restriction_preset")
            try db.execute(sql: "DELETE FROM restriction_custom")
            for (position, id) in presets.enumerated() {
                try db.execute(
                    sql: "INSERT INTO restriction_preset (position, preset_id) VALUES (?, ?)", arguments: [position, id])
            }
            for (position, entry) in custom.enumerated() {
                try db.execute(
                    sql: "INSERT INTO restriction_custom (position, entry) VALUES (?, ?)", arguments: [position, entry])
            }
            try db.execute(
                sql: "UPDATE settings SET adaptable_opt_in = ? WHERE id = 1", arguments: [settings.adaptableOptIn])
        }
    }

    static func load(_ db: Database) throws -> RestrictionSettings {
        let presets = try String.fetchAll(db, sql: "SELECT preset_id FROM restriction_preset ORDER BY position")
        let custom = try String.fetchAll(db, sql: "SELECT entry FROM restriction_custom ORDER BY position")
        let optIn = try Bool.fetchOne(db, sql: "SELECT adaptable_opt_in FROM settings WHERE id = 1") ?? false
        return RestrictionSettings(presets: presets, custom: custom, adaptableOptIn: optIn)
    }
}
