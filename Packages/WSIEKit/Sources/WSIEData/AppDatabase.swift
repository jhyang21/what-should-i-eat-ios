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
    /// `DatabasePool` and `DatabaseQueue` are both `Sendable` in GRDB 7, and
    /// this class holds nothing else, so it is safe to share.
    let writer: any DatabaseWriter

    init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Schema.migrator.migrate(writer)
    }

    /// Opens (creating if needed) the file at `url`, or at
    /// `DatabaseLocation.defaultURL()`.
    public static func onDisk(url: URL? = nil) throws -> AppDatabase {
        let path = try (url ?? DatabaseLocation.defaultURL()).path
        return try AppDatabase(DatabasePool(path: path, configuration: configuration()))
    }

    /// A fresh, empty database in memory, for tests and UI fixtures.
    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue(configuration: configuration()))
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
        try writer.read(block)
    }

    @discardableResult
    func write<T>(_ block: (Database) throws -> T) throws -> T {
        try writer.write(block)
    }

    /// Every write that removes or replaces something the user asked to
    /// remove goes through here: "Delete everything", "Reset taste",
    /// "Forget this dish", removing a saved meal or a history entry, editing
    /// a note, and saving restrictions. After the transaction commits, a
    /// truncating checkpoint copies the zeroed pages into the main file and
    /// empties the `-wal`, so the old text is in neither file.
    /// `EraseTests` scans the files on disk for each path.
    @discardableResult
    func erase<T>(_ block: (Database) throws -> T) throws -> T {
        let result = try writer.write(block)
        // The barrier waits for open reads, which would otherwise keep the
        // log from being truncated. The closure returns Void: the barrier's
        // result is not discardable, and the frame counts are not needed.
        try writer.barrierWriteWithoutTransaction { db in
            _ = try db.checkpoint(.truncate)
        }
        return result
    }
}

/// A row the same transaction just wrote could not be read back.
struct MissingRow: Error, Hashable {
    let table: String
    let key: String
}

/// Row helpers shared by the repositories.
enum Columns {
    /// A new row `uid`: minted once, never changed (see `Schema`).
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

    /// Trims a user's text; empty becomes nil.
    static func text(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
