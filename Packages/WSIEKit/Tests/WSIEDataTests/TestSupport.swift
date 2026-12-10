import Foundation
import GRDB
@testable import WSIEData

/// A clock tests can move. Shared across the store's repositories.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Fixture.start) {
        current = start
    }

    var now: Date { lock.withLock { current } }

    func advance(days: Double = 0, hours: Double = 0, seconds: Double = 0) {
        lock.withLock { current = current.addingTimeInterval(days * 86_400 + hours * 3600 + seconds) }
    }

    var wall: WallClock { WallClock { self.now } }
}

/// Hands out "install-1", "install-2", ... so a re-mint is visible.
final class InstallIds: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> String {
        lock.withLock {
            count += 1
            return "install-\(count)"
        }
    }
}

enum Fixture {
    /// 2026-12-10 12:00:00 UTC.
    static let start = Date(timeIntervalSince1970: 1_796_904_000)

    static func store(clock: TestClock = TestClock(), retention: EventRetention = .init(),
                      ids: InstallIds = InstallIds()) throws -> DataStore {
        try DataStore.inMemory(clock: clock.wall, retention: retention, makeInstallId: { ids.next() })
    }
}

/// Schema introspection for the guard and reset tests.
extension AppDatabase {
    /// Tables the app owns: everything except SQLite's and GRDB's own.
    func tableNames() throws -> [String] {
        try read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT name FROM sqlite_master
                    WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%'
                    ORDER BY name
                    """)
        }
    }

    func columnNames(_ table: String) throws -> [String] {
        try read { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))").map { row -> String in row["name"] }
        }
    }

    func rowCount(_ table: String) throws -> Int {
        try read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
    }

    func appliedMigrations() throws -> [String] {
        try read { db in try Schema.migrator.appliedMigrations(db) }
    }

    /// Every table, index and trigger the app owns, as normalized SQL.
    func schemaDump() throws -> [String] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT type, name, sql FROM sqlite_master
                    WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%'
                    ORDER BY type, name
                    """
            ).map { row -> String in
                let type: String = row["type"]
                let name: String = row["name"]
                let sql: String = row["sql"]
                return "\(type) \(name): \(Fingerprint.normalized(sql))"
            }
        }
    }

    func updatedAt(_ table: String, uid: String) throws -> Double? {
        try read { db in
            try Double.fetchOne(db, sql: "SELECT updated_at FROM \(table) WHERE uid = ?", arguments: [uid])
        }
    }
}

/// A stable fingerprint of SQL text: FNV-1a 64 over the statements with
/// runs of whitespace collapsed, so indentation edits do not count but any
/// other change does.
enum Fingerprint {
    static func normalized(_ sql: String) -> String {
        sql.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func of(_ migration: Migration) -> UInt64 {
        let text = migration.statements.map(normalized).joined(separator: "\n")
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
