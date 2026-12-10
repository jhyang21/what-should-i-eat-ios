import DishCatalogue
import Foundation
import GRDB

/// Placeholder until Phase 5 adds the schema and stores. It opens an
/// in-memory database so CI proves GRDB links and runs.
public enum WSIEDataModule {
    public static let name = "WSIEData"
    public static let dependsOn = [DishCatalogueModule.name]

    public static func selectOne() throws -> Int? {
        let queue = try DatabaseQueue()
        return try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT 1")
        }
    }
}
