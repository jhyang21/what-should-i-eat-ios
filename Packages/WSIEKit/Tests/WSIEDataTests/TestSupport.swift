import DishEngine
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


/// Hands out `id(1)`, `id(2)`, ... so a re-mint is visible. Each is a
/// lowercase UUID, the only shape the store keeps.
final class InstallIds: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    static func id(_ n: Int) -> String {
        "00000000-0000-4000-8000-" + String(format: "%012d", n)
    }

    func next() -> String {
        lock.withLock {
            count += 1
            return Self.id(count)
        }
    }
}

/// A flag a test flips while code under test reads it from a `@Sendable`
/// closure.
final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false

    var isOn: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue } }
    }
}

/// Text as its scalars, for comparing stored user text. `String ==` calls
/// canonically equivalent texts equal, so it would pass a changed text.
func scalars(_ text: String?) -> [Unicode.Scalar]? {
    text.map { Array($0.unicodeScalars) }
}

func scalars(_ texts: [String]) -> [[Unicode.Scalar]] {
    texts.map { Array($0.unicodeScalars) }
}

/// What an injected checkpoint throws to act like a busy database.
struct CheckpointRefused: Error {}

enum Fixture {
    /// Every byte value, so a text or encoding step on the way would show.
    static let everyByte = Data((0...255).map { UInt8($0) })

    /// `count` bytes with `marker` in the middle. Big enough, the value
    /// spills onto overflow pages, so an on-disk scan covers them too.
    static func bytes(_ count: Int, around marker: String) -> Data {
        let pad = max(0, count - marker.utf8.count)
        return Data(repeating: 0x2E, count: pad / 2) + Data(marker.utf8) + Data(repeating: 0x2E, count: pad - pad / 2)
    }

    /// 2026-12-10 12:00:00 UTC.
    static let start = Date(timeIntervalSince1970: 1_796_904_000)

    static func store(clock: TestClock = TestClock(), config: EngineConfig = .default,
                      ids: InstallIds = InstallIds()) throws -> DataStore {
        try DataStore.inMemory(clock: clock.wall, config: config, makeInstallId: { ids.next() })
    }

    /// The default engine config with a smaller event log.
    static func config(maxEvents: Int = EngineConfig.default.historyMax,
                       maxAgeDays: Double = EngineConfig.default.historyDays) -> EngineConfig {
        var config = EngineConfig.default
        config.historyMax = maxEvents
        config.historyDays = maxAgeDays
        return config
    }

    static let yelpPlace = place(.yelp, "yelp-business-1")
    static let applePlace = place(.apple, "apple-place-1")

    /// A place the test knows is valid.
    static func place(_ source: PlaceSource, _ id: String) -> PlaceRef {
        try! PlaceRef(source: source, id: id)
    }
}

/// A database file in a fresh temporary folder, removed with its `-wal`
/// and `-shm` when the test ends.
final class TemporaryDatabaseFile {
    let folder: URL
    let url: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("wsie-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("wsie.sqlite")
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The database, its `-wal` and its `-shm`, as they are on disk now.
    func files() -> [(name: String, bytes: Data)] {
        ["", "-wal", "-shm"].map { suffix in
            (url.lastPathComponent + suffix, FileManager.default.contents(atPath: url.path + suffix) ?? Data())
        }
    }

    /// The files that contain `text` (UTF-8) anywhere in their bytes.
    func filesContaining(_ text: String) -> [String] {
        let needle = Data(text.utf8)
        return files().filter { $0.bytes.range(of: needle) != nil }.map(\.name)
    }
}

extension Fixture {
    /// Appends an event at the clock's time, then moves the clock one
    /// second on, so each write has its own stamp.
    static func write(_ store: DataStore, _ clock: TestClock, _ dishId: String,
                      kind: HistoryEvent.Kind = .rejected) throws {
        try store.events.append(kind, dishId: dishId, sessionId: nil, mode: .guided)
        clock.advance(seconds: 1)
    }
}

extension TasteEventRepository {
    /// The log as a session starting now would read it, with no mark and
    /// no trim.
    func engineHistory() throws -> [HistoryEvent] {
        let now = clock.now()
        return try database.read { db in try engineHistory(db, at: now, lastEventId: .max) }
    }

    /// The age prune alone, at the clock's time.
    func pruneExpired() throws -> Int {
        let now = clock.now()
        return try database.write { db in try pruneExpired(db, now: now) }
    }
}

extension SessionSnapshotRepository {
    /// A mark naming the newest live start, as that session's saves carry
    /// it, without running a live start.
    func currentMark() throws -> HistoryMark {
        let now = clock.now()
        return try database.read { db in
            HistoryMark(startedAt: now, lastEventId: .max, startSeq: try Self.liveStartSeq(db), readRule: "")
        }
    }

    /// A save by the newest session.
    func saveNow(_ data: Data) throws {
        try save(data, epoch: epoch(), mark: currentMark())
    }

    /// Nearby's save by the newest session.
    func saveNearbyNow(_ data: Data) throws {
        try saveNearby(data, epoch: epoch(), mark: currentMark())
    }
}

/// Schema introspection for the guard and reset tests.
extension AppDatabase {
    func pageSize() throws -> Int {
        try read { db in try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0 }
    }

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

    /// The columns of each unique index or constraint on `table`.
    func uniqueColumns(_ table: String) throws -> [[String]] {
        try read { db in
            try Row.fetchAll(db, sql: "PRAGMA index_list(\(table))")
                .filter { row in (row["unique"] as Int) == 1 }
                .map { row -> [String] in
                    let index: String = row["name"]
                    // An expression part has no column name.
                    return try Row.fetchAll(db, sql: "PRAGMA index_info(\(index))").map { info in
                        (info["name"] as String?) ?? "(expression)"
                    }
                }
        }
    }

    /// Every column and index key whose collation is not BINARY, as
    /// "table.column NAME" or "index index_name.column NAME". No pragma
    /// gives a column's collation, so each column gets a probe index,
    /// which takes the column's collation, read with `PRAGMA index_xinfo`
    /// and dropped again.
    func nonBinaryCollations() throws -> [String] {
        try write { db in
            /// The key columns of `index` whose collation is not BINARY.
            func keyCollations(_ index: String) throws -> [(String, String)] {
                try Row.fetchAll(db, sql: "PRAGMA index_xinfo(\"\(index)\")")
                    .filter { row in (row["key"] as Int) == 1 }
                    .map { row in ((row["name"] as String?) ?? "(expression)", row["coll"] as String) }
                    // SQLite matches collation names in any letter case.
                    .filter { _, collation in collation.uppercased() != "BINARY" }
            }
            var found: [String] = []
            let tables = try String.fetchAll(
                db,
                sql: """
                    SELECT name FROM sqlite_master
                    WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%'
                    """)
            for table in tables {
                for index in try Row.fetchAll(db, sql: "PRAGMA index_list(\"\(table)\")") {
                    let name: String = index["name"]
                    for (column, collation) in try keyCollations(name) {
                        found.append("index \(name).\(column) \(collation)")
                    }
                }
                for column in try Row.fetchAll(db, sql: "PRAGMA table_xinfo(\"\(table)\")") {
                    let name: String = column["name"]
                    try db.execute(sql: "CREATE INDEX collation_probe ON \"\(table)\" (\"\(name)\")")
                    for (_, collation) in try keyCollations("collation_probe") {
                        found.append("\(table).\(name) \(collation)")
                    }
                    try db.execute(sql: "DROP INDEX collation_probe")
                }
            }
            return found
        }
    }

    func currentEraseSeq() throws -> Int64 {
        try read { db in try AppDatabase.eraseSeq(db) }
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

    /// Makes every insert into `taste_event` fail, so a test can show that
    /// a write spanning two tables rolls back whole.
    func refuseTasteEvents() throws {
        try write { db in
            try db.execute(sql: """
                CREATE TRIGGER refuse_events BEFORE INSERT ON taste_event
                BEGIN SELECT RAISE(ABORT, 'refused'); END
                """)
        }
    }
}

/// A stable fingerprint of SQL text: FNV-1a 64 over the statements with
/// runs of whitespace outside quotes collapsed, so indentation edits do not
/// count but any other change does, a space inside a string literal or a
/// quoted name included.
enum Fingerprint {
    /// `sql` with each run of whitespace outside '...' and "..." made one
    /// space, and none at either end. Text inside quotes is kept as is
    /// (SQL's doubled quote closes and reopens, so it is kept too).
    static func normalized(_ sql: String) -> String {
        var out = String.UnicodeScalarView()
        var quote: Unicode.Scalar?
        var space = false
        for scalar in sql.unicodeScalars {
            if let open = quote {
                out.append(scalar)
                if scalar == open { quote = nil }
            } else if scalar.properties.isWhitespace {
                space = !out.isEmpty
            } else {
                if space { out.append(" ") }
                space = false
                out.append(scalar)
                if scalar == "'" || scalar == "\"" { quote = scalar }
            }
        }
        return String(out)
    }

    /// The first thing in `sql` that `normalized` would read wrongly, so
    /// that two schemas could share a fingerprint, or nil: a `--` comment
    /// ends at a newline, a quote in a comment opens no string, whitespace
    /// counts inside [...] and `...` names, and SQLite takes whitespace
    /// outside ASCII as part of a name. A migration uses none of them; its
    /// comments go in the Swift. `UNREAD_SQL` in
    /// scripts/ci/check_shipped_migrations.py refuses the same SQL.
    static func unreadable(in sql: String) -> String? {
        if let mark = ["--", "/*", "[", "`"].first(where: { sql.contains($0) }) { return mark }
        let plain: Set<Unicode.Scalar> = ["\t", "\n", "\u{0C}", "\r"]
        return sql.unicodeScalars.first { !(" "..."~").contains($0) && !plain.contains($0) }.map { String($0) }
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
