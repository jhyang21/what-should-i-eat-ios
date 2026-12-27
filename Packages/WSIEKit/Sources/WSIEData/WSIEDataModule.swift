import DishCatalogue
import DishEngine
import StrictJSON

/// The on-device store: diet restrictions, the taste event log, saved meals,
/// meal history, settings and the session in progress, in one SQLite file
/// through GRDB. Two values are bytes another layer encodes and this one
/// never reads: the telemetry queue (`SettingsRepository.telemetryQueue`)
/// and the session snapshot (`SessionSnapshotRepository`). The API is
/// plain `Data`, so this module imports nothing above it.
///
/// ## Isolation model
///
/// - `AppDatabase` is a `final class` that is `Sendable`. It holds one
///   `any DatabaseWriter`: a `DatabasePool` on disk (WAL, reads run beside
///   the writer) or a `DatabaseQueue` in memory for tests and UI fixtures.
///   GRDB serialises every write on its own queue, so the class needs no
///   lock and no actor.
/// - Repositories are `Sendable` structs over one database and one
///   `WallClock`. `DataStore` builds them; their inits are internal. Their
///   methods are synchronous and `throws`, so a main actor view model may
///   call them directly. Reads are bounded: the event log holds at most
///   `EngineConfig.historyMax` rows, and history lists take a `limit`. Two
///   reads have no cap, because each row is one the user made by hand:
///   `SavedMealRepository.all()` and `RestrictionRepository.load()`. Work
///   that grows past that belongs in a `Task` off the main actor.
/// - A write that changes several tables (a meal and its taste event) is
///   one transaction. A write that removes what the user asked to remove
///   goes through `AppDatabase.erase`, which also empties the `-wal`.
/// - No `Database` value leaves this module. SQL lives only in the
///   repositories, so the schema can change without touching a feature.
/// - Nothing here reads the system clock except `WallClock.system`; tests
///   and UI fixtures inject a fixed clock. The hygiene check
///   (`scripts/ci/check-hygiene.py`) fails on a clock read anywhere else.
/// - Tests and fixtures make the store throw through `StoreFaults`.
///
/// ## Built to last
///
/// The schema must carry years of app updates, a later sync and widgets
/// without a rewrite. `Schema` lists the rules; tests hold each one:
/// forward-only migrations whose shipped text is frozen, an upgrade test
/// from every earlier version, a `uid` and `updated_at` on every user table
/// (exceptions listed with reasons), an append-only event log, and enum
/// columns that keep values this build does not know.
///
/// ## Yelp terms
///
/// No provider content is stored. A place is a `PlaceRef`: its source
/// (`PlaceSource`, open: `yelp`, `apple` or one added later) and its id.
/// Names, ratings, addresses and photos are fetched again when shown.
/// `YelpColumnGuardTests` fails if a column for any of them appears.
public enum WSIEDataModule {
    public static let name = "WSIEData"
    public static let dependsOn = [StrictJSONModule.name, DishCatalogueModule.name, DishEngineModule.name]
}
