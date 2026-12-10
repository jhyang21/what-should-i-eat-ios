import DishCatalogue
import DishEngine

/// The on-device store: diet restrictions, the taste event log, saved meals,
/// meal history and settings, in one SQLite file through GRDB.
///
/// ## Isolation model
///
/// - `AppDatabase` is a `final class` that is `Sendable`. It holds one
///   `any DatabaseWriter`: a `DatabasePool` on disk (WAL, reads run beside
///   the writer) or a `DatabaseQueue` in memory for tests and UI fixtures.
///   GRDB serialises every write on its own queue, so the class needs no
///   lock and no actor.
/// - Repositories are `Sendable` structs: a database, a `WallClock` and
///   nothing else. Their methods are synchronous and `throws`. Every query
///   is bounded (the event log holds at most `EventRetention.maxEvents`
///   rows; the other tables hold what one person saves by hand), so a main
///   actor view model may call them directly. Work that grows past that
///   belongs in a `Task` off the main actor.
/// - No `Database` value leaves this module. SQL lives only in the
///   repositories, so the schema can change without touching a feature.
/// - Nothing here reads the system clock except `WallClock.system`; tests
///   and UI fixtures inject a fixed clock.
///
/// ## Built to last
///
/// The schema must carry years of app updates, a later sync and widgets
/// without a rewrite. `Schema` lists the rules; tests hold each one:
/// forward-only migrations whose shipped text is frozen, an upgrade test
/// from every earlier version, a `uid` on every row the user makes,
/// `updated_at` on rows that change, an append-only event log, and enum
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
    public static let dependsOn = [DishCatalogueModule.name, DishEngineModule.name]
}
