import DishCatalogue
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

    /// Replaces every restriction in one transaction. Order is kept. A
    /// preset id must be a catalogue id (`TextShape.isCatalogueId`), or the
    /// save throws `InvalidPresetId` and changes nothing; a repeat is kept
    /// once. Blank custom entries are dropped. Custom entries are kept as typed, scalar
    /// for scalar (`UserText`), and a repeat is kept once only when its
    /// scalars are equal, as the engine dedups (`UnicodeText.distinct`):
    /// "Peanuts" and "peanuts" stay two entries, and the engine names each
    /// in `failedBy`. An entry holding U+0000 throws `TextHoldsNull`. An
    /// entry the user removed is erased from the files
    /// (`AppDatabase.erase`).
    public func save(_ settings: RestrictionSettings) throws {
        if let bad = settings.presets.first(where: { !TextShape.isCatalogueId($0) }) {
            throw InvalidPresetId(id: bad)
        }
        let presets = UnicodeText.distinct(settings.presets)
        let custom = try UnicodeText.distinct(settings.custom.compactMap { try UserText.kept($0) })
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
        }
    }

    static func load(_ db: Database) throws -> RestrictionSettings {
        let presets = try String.fetchAll(db, sql: "SELECT preset_id FROM restriction_preset ORDER BY position")
        let custom = try String.fetchAll(db, sql: "SELECT entry FROM restriction_custom ORDER BY position")
        return RestrictionSettings(presets: presets, custom: custom)
    }
}
