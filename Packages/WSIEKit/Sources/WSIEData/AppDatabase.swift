import Foundation
import GRDB

/// Where the database file lives on the device.
public enum DatabaseLocation {
    /// `Application Support/WhatShouldIEat/wsie.sqlite`, creating the folder
    /// when it is missing.
    public static func defaultURL() throws -> URL {
        let fileManager = FileManager.default
        let support = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("WhatShouldIEat", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("wsie.sqlite", isDirectory: false)
    }
}

/// The one connection to the store, migrated on open. See `WSIEDataModule`
/// for the isolation model.
public final class AppDatabase: Sendable {
    /// Empties the `-wal` after an erase (see `erase`). Injected so tests
    /// can make it fail.
    typealias Checkpoint = @Sendable (any DatabaseWriter) throws -> Void

    /// `DatabasePool` and `DatabaseQueue` are both `Sendable` in GRDB 7; the
    /// other properties are `Sendable` too, so the class is safe to share.
    /// Private: only `read`, `transaction`, `scrub` and `init` use it, so
    /// `faults` sees every read and write.
    private let writer: any DatabaseWriter
    let checkpoint: Checkpoint
    /// The test hook: set only by `inMemory()`, so the store on disk has
    /// none. The migration and the log scrub do not go through it.
    let faults: StoreFaults?
    private let pending = PendingFlag()

    init(_ writer: any DatabaseWriter,
         checkpoint: @escaping Checkpoint = { try AppDatabase.truncateLog($0) },
         faults: StoreFaults? = nil) throws {
        self.writer = writer
        self.checkpoint = checkpoint
        self.faults = faults
        try Schema.migrator.migrate(writer)
    }

    /// Opens (creating if needed) the file at `url`, or at
    /// `DatabaseLocation.defaultURL()`. Opening empties the `-wal`, which
    /// also finishes a checkpoint that failed before the app last quit.
    public static func onDisk(url: URL? = nil) throws -> AppDatabase {
        try onDisk(url: url, checkpoint: { try truncateLog($0) })
    }

    static func onDisk(url: URL?, checkpoint: @escaping Checkpoint) throws -> AppDatabase {
        let path = try (url ?? DatabaseLocation.defaultURL()).path
        let database = try AppDatabase(
            DatabasePool(path: path, configuration: configuration()), checkpoint: checkpoint)
        database.scrub()
        return database
    }

    /// A fresh, empty database in memory, for tests and UI fixtures, with
    /// an unarmed `StoreFaults`.
    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue(configuration: configuration()), faults: StoreFaults())
    }

    static func configuration() -> Configuration {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        // Deleted content is overwritten with zeros in the main file. This
        // does not reach the WAL: old frames keep the old page images until
        // a checkpoint truncates the log. `erase` does that.
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA secure_delete = ON")
        }
        return configuration
    }

    func read<T>(_ block: (Database) throws -> T) throws -> T {
        try faults?.check(.read)
        return try writer.read(block)
    }

    @discardableResult
    func write<T>(_ block: (Database) throws -> T) throws -> T {
        try transaction(block)
    }

    /// The one write transaction under `write`, `erase` and
    /// `write(erasingIf:)`. A planned fault throws after `block`'s
    /// statements, so GRDB rolls them all back.
    private func transaction<T>(_ block: (Database) throws -> T) throws -> T {
        try writer.write { db in
            let result = try block(db)
            try faults?.check(.write)
            return result
        }
    }

    /// Every write that removes or replaces something the user asked to
    /// remove goes through here: "Delete everything", "Reset taste",
    /// "Forget this dish", removing a saved meal or a history entry, editing
    /// a note, and saving restrictions. Writes that replace only sometimes
    /// use `write(erasingIf:)`. `EraseTests` scans the files on disk for
    /// each path.
    ///
    /// In the transaction, `settings.erase_seq` goes up by one before
    /// `block` runs, so `block` reads the new value (`eraseSeq`). The
    /// counter orders erases against meals without the clock (see
    /// `TasteEventRepository.mayLearn`).
    ///
    /// After the commit, a truncating checkpoint copies the zeroed pages into
    /// the main file and empties the `-wal`, so the old text is in neither
    /// file (`scrub`).
    @discardableResult
    func erase<T>(_ block: (Database) throws -> T) throws -> T {
        let result = try transaction { db in
            try Self.bumpEraseSeq(db)
            return try block(db)
        }
        scrub()
        return result
    }

    /// A write that erases only in some cases, such as a new note over an
    /// old one. `block` returns its result and whether it replaced or
    /// removed something; if so, `erase_seq` goes up (after `block`) and the
    /// log is emptied as in `erase`.
    @discardableResult
    func write<T>(erasingIf block: (Database) throws -> (result: T, erased: Bool)) throws -> T {
        let outcome = try transaction { db in
            let outcome = try block(db)
            if outcome.erased { try Self.bumpEraseSeq(db) }
            return outcome
        }
        if outcome.erased { scrub() }
        return outcome.result
    }

    /// True while an erase's checkpoint has failed and no later one has
    /// worked: the removed text may still be in the `-wal`.
    var checkpointPending: Bool { pending.value }

    /// Empties the `-wal`. A failure is not the caller's failure: the
    /// delete has committed and the data is gone from the tables. It is
    /// recorded (`checkpointPending`), and the next erase or the next open
    /// tries again.
    func scrub() {
        do {
            try checkpoint(writer)
            pending.value = false
        } catch {
            pending.value = true
        }
    }

    /// The default `Checkpoint`. The barrier waits for open reads, which
    /// would otherwise keep the log from being truncated. The closure
    /// returns Void: the barrier's result is not discardable, and the frame
    /// counts are not needed.
    static func truncateLog(_ writer: any DatabaseWriter) throws {
        try writer.barrierWriteWithoutTransaction { db in
            _ = try db.checkpoint(.truncate)
        }
    }

    /// The count of erases so far: never reset, not even by "Delete
    /// everything", so it only grows. Local to this install; a sync must
    /// not copy it.
    static func eraseSeq(_ db: Database) throws -> Int64 {
        try Int64.fetchOne(db, sql: "SELECT erase_seq FROM settings WHERE id = 1") ?? 0
    }

    private static func bumpEraseSeq(_ db: Database) throws {
        try db.execute(sql: "UPDATE settings SET erase_seq = erase_seq + 1 WHERE id = 1")
    }
}

/// A Bool behind a lock. `Mutex` needs macOS 15, which the package does not
/// declare, so this uses `NSLock`.
private final class PendingFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// An expected row is missing, such as the one settings row, or a row
/// the same transaction just wrote.
struct MissingRow: Error, Hashable {
    let table: String
    let key: String
}

/// Row helpers shared by the repositories.
@usableFromInline
enum Columns {
    /// A new row `uid`: minted once, never changed (see `Schema`). Also
    /// the default install id. The one `lowercased()` in WSIEData: ASCII
    /// hex, never user text (hygiene allow-list).
    @usableFromInline
    static func newUid() -> String {
        UUID().uuidString.lowercased()
    }

    static func date(_ row: Row, _ column: String) -> Date {
        let seconds: Double = row[column]
        return Date(timeIntervalSince1970: seconds)
    }

    static func optionalDate(_ row: Row, _ column: String) -> Date? {
        let seconds: Double? = row[column]
        return seconds.map { Date(timeIntervalSince1970: $0) }
    }

    /// `place_provider` + `place_id`, or nil when the row has no place. An
    /// unknown source is kept as is.
    static func place(_ row: Row) -> PlaceRef? {
        let source: String? = row["place_provider"]
        let id: String? = row["place_id"]
        guard let source, let id else { return nil }
        // The schema refuses empty parts; a blank one (written by a sync)
        // reads as no place rather than failing the whole row.
        return try? PlaceRef(source: PlaceSource(source), id: id)
    }
}
