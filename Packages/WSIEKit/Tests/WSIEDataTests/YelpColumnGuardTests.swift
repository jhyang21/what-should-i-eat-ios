import Foundation
import GRDB
import Testing
@testable import WSIEData

/// Yelp terms: store no Yelp content except the business id. These tests
/// fail when a table or column is added, so every schema change gets read
/// against the terms. A place is `place_provider` + `place_id`, nothing more.
/// Scope: column names only (see `Schema`'s Yelp terms note).
@Suite("Yelp column guard")
struct YelpColumnGuardTests {
    /// The whole schema, column by column. Updating this list is a review
    /// step: a new column must not hold provider content.
    static let expected: [String: [String]] = [
        "settings": ["id", "install_id", "telemetry_enabled", "previous_opener",
                     "erase_seq", "taste_reset_seq", "activity_days", "wipe_seq", "intro_done", "live_start_seq"],
        // Bytes the telemetry client encodes from its own events: a place's
        // source name at most, no place id or content
        // (`TelemetryQueueSnapshot.StoredEvent` in WSIEServices is built only
        // from a `TelemetryEvent`, which has no field for one).
        "telemetry_queue": ["id", "data"],
        // Bytes the features layer encodes; `SnapshotPrivacyTests`, owed by
        // that layer, will hold them free of place content. A new column
        // must not hold place content taken from these bytes.
        "session_snapshot": [
            "id", "data", "saved_at", "start_seq", "started_at", "last_event_id", "read_rule",
        ],
        // Nearby's filters and origin, which the features layer encodes:
        // no place, no coordinates, no provider content
        // (`NearbySlotTests` in WSIEFeaturesTests holds the shell's keys).
        "nearby_snapshot": ["id", "data", "start_seq"],
        "restriction_preset": ["position", "preset_id"],
        "restriction_custom": ["position", "entry"],
        "taste_event": ["id", "uid", "dish_id", "kind", "occurred_at", "session_id", "mode", "slot"],
        "forgotten_dish": ["id", "uid", "dish_id", "forgotten_seq", "updated_at"],
        // A saved meal keeps the place id, provider, dish id and note; the
        // rest are the row's own ids and timestamps.
        "saved_meal": ["id", "uid", "dish_id", "place_provider", "place_id", "note", "saved_at", "updated_at"],
        "meal_history": [
            "id", "uid", "dish_id", "chosen_at", "session_id", "mode", "slot", "place_provider", "place_id",
            "confirmation", "confirmed_at", "chosen_seq", "updated_at",
        ],
    ]

    /// Words that name provider content. A column containing any of them as
    /// a word fails, whatever the allow-list says.
    static let forbidden: Set<String> = [
        "name", "title", "alias", "rating", "ratings", "stars", "review", "reviews", "address", "street",
        "city", "zip", "postal", "phone", "photo", "photos", "image", "images", "url", "link", "lat",
        "latitude", "lng", "lon", "longitude", "coordinate", "coordinates", "location", "distance",
        "price", "hours", "category", "categories", "menu", "display", "yelp", "business",
    ]

    @Test("every table has exactly the reviewed columns")
    func schemaMatchesSnapshot() throws {
        let database = try Fixture.store().database
        let tables = try database.tableNames()
        #expect(tables == Self.expected.keys.sorted(), "a table was added or removed; review it against the Yelp terms")
        for table in tables {
            #expect(try database.columnNames(table) == Self.expected[table], "columns of \(table) changed")
        }
    }

    @Test("no column holds a provider name, rating, address, photo or similar")
    func noProviderContentColumns() throws {
        let database = try Fixture.store().database
        for table in try database.tableNames() {
            for column in try database.columnNames(table) {
                let words = Set(column.lowercased().split(separator: "_").map(String.init))
                let hits = words.intersection(Self.forbidden)
                #expect(hits.isEmpty, "\(table).\(column) looks like provider content: \(hits.sorted())")
            }
        }
    }

    @Test("a place needs both its provider and its id")
    func placeNeedsBothParts() throws {
        let database = try Fixture.store().database
        // Each row is valid except for the half place, so only that CHECK
        // can refuse it.
        let statements = [
            "INSERT INTO saved_meal (uid, dish_id, place_provider, saved_at, updated_at) VALUES ('u1', 'a', 'yelp', 0, 0)",
            "INSERT INTO saved_meal (uid, dish_id, place_id, saved_at, updated_at) VALUES ('u2', 'a', 'x', 0, 0)",
            "INSERT INTO meal_history (uid, dish_id, chosen_at, mode, place_id, updated_at) VALUES ('u3', 'a', 0, 'guided', 'x', 0)",
        ]
        for statement in statements {
            #expect(throws: (any Error).self, "\(statement)") {
                try database.write { db in try db.execute(sql: statement) }
            }
        }
        try database.write { db in
            try db.execute(
                sql: "INSERT INTO saved_meal (uid, dish_id, place_provider, place_id, saved_at, updated_at) VALUES ('u4', 'a', 'yelp', 'x', 0, 0)")
        }
    }
}
