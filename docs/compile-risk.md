# Compile risk — things written from memory

This repo is authored on Windows with no Xcode. Every SDK call, manifest
API or build setting written from memory gets an entry here (file:line).
Delete an entry once CI proves it compiles or runs. Work top to bottom when
a run fails; fix every error from one run in one commit.

## 0. Get it building

```sh
xcodegen generate
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig
```

Fix errors package-first, in dependency order: DishCatalogue → DishEngine →
WSIEData → WSIEServices → WSIEDesign → WSIEFeatures → app target → tests.
CI uploads a `diagnostics` artifact on every macOS run
(`gh run download <id> -n diagnostics`): xcresult build and test summaries
plus the raw xcodebuild logs.

## Runner and Xcode

`.github/macos.env` is the one place that picks the macOS runner and Xcode
for every workflow: `MACOS_RUNNER=xcode-27`, `XCODE_VERSION=27.2` (exact).
`macos-target.yml` reads the runner label for `ci.yml` and `testflight.yml`;
`scripts/ci/select-xcode.sh` reads the Xcode values on the runner. The
deployment target stays iOS 26.0.

The fallback (`macos-26` + newest Xcode 26.x, at least 26.4), its owner and
the condition for switching are written in `.github/macos.env`. That path
ran green in run 48609165407 (Xcode 26.6). A queued `xcode-27` job that gets
no runner is cancelled by GitHub after 15 minutes ("not acquired by Runner
of type hosted"); rerun the failed job once before switching.

## Proven by CI

The scaffold's manifest (`.iOS(.v26)`, `.defaultIsolation(MainActor.self)`,
`swiftLanguageModes`, executables in the `WSIEKit-Package` scheme), GRDB
7.11.1, the app-hosted Swift Testing bundle, the UI launch test, the
privacy-manifest check, Xcode selection, simulator discovery and
`xcresulttool` first ran green in run 48609165407 (`macos-26`, Xcode 26.6)
and on `xcode-27` in run 48617825932 (Xcode 27.2 build 27B52, iPhone 18 Pro
on iOS 27.2, no Swift warnings). No open entries there.

## 1. TestFlight path (not run yet; signing secrets are not set)

1. `project.yml:58` — `PROVISIONING_PROFILE_SPECIFIER: match AppStore
   com.immform.whatshouldieat` (Release only) must match the profile name
   match mints.
2. `Fastfile:42` — `build_app` export mapping via
   `ENV["sigh_<bundle id>_appstore_profile-name"]`.
3. `Fastfile:24` — match is read-only unless `MATCH_CREATE_PROFILE` is
   `"true"` (`testflight.yml:82`, from the `create_profile` input). The
   first run needs `create_profile=true`.
4. `testflight.yml:60` — the `://` → `:/$()/` escape; confirm the value
   that lands in `Bundle.main` under `SupabaseURL` (`Info.plist:36`).
5. `Gemfile.lock` — locked on Windows with `arm64-darwin` and
   `x86_64-darwin` added (fastlane 2.242.0, bundler 4.0.6). Every locked gem
   allows Ruby 3.3, but no macOS `bundle install` has used it yet.

## 2. Dish engine (branch `engine`)

The engine targets, their tests and both CLIs compile and pass on Windows
and on Linux (`swift:6.2` in Docker). These parts have not been compiled on
macOS or iOS:

1. `Packages/WSIEKit/Package.swift:31` — the gate changed from
   `#if !os(Linux)` to `#if os(macOS)`, so Windows skips the Apple-only
   targets. xcodebuild evaluates the manifest on macOS, so the full graph
   should still appear there.
2. `Packages/WSIEKit/Package.swift:23` — `resources: [.copy("Resources/catalogue.json")]`
   and `Bundle.module` in `Sources/DishCatalogue/Catalogue.swift:20`. They
   work in the SwiftPM build on Windows and Linux; not yet checked inside
   the app bundle that XcodeGen builds.
3. `Packages/WSIEKit/Sources/DishEngine/Simulation.swift:5` — `@_spi(Simulation)`
   on a public struct and method, used by `wsie-sim`. Compiles with
   SwiftPM 6.2; not yet checked with library evolution or in an Xcode build.

## 3. WSIEData (phase 5, branch `data-layer`, stacked on `engine`; not built by CI yet)

GRDB does not build on Windows. Every GRDB signature below was checked
against the GRDB v7.11.1 source, and the target plus its tests type-checked
and passed (73 tests) on the Windows toolchain against a stand-in module with
the same signatures over real SQLite 3.50.4. The stand-in is not GRDB, so
each call still needs one CI run. Paths are under
`Packages/WSIEKit/Sources/WSIEData/` unless they start with `Tests/`.

1. `AppDatabase.swift:34` — `DatabasePool(path:configuration:)`; `:39` —
   `DatabaseQueue(configuration:)` (in memory);
   `Tests/WSIEDataTests/MigrationTests.swift:95` — the same, for upgrade
   tests.
2. `AppDatabase.swift:43-50` — `Configuration()`, `foreignKeysEnabled`, and
   `prepareDatabase { db in try db.execute(sql: "PRAGMA secure_delete = ON") }`
   (`@Sendable` closure, runs on every connection).
3. `Schema.swift:46` — `registerMigration(_:migrate:)` with a `@Sendable`
   closure; `AppDatabase.swift:27` — `migrate(_:)`;
   `Tests/WSIEDataTests/MigrationTests.swift:97` — `migrate(_:upTo:)`;
   `Tests/WSIEDataTests/TestSupport.swift:135` — `appliedMigrations(_:)`;
   `MigrationTests.swift:67` — `migrator.migrations`.
4. `AppDatabase.swift` `read`/`write`/`erase` wrappers call GRDB's **sync**
   `read(_:)`/`write(_:)`. They are called from sync code only. If a caller
   becomes `async`, the compiler may pick GRDB's async overload instead.
5. Fetches: `String/Int/Double/Bool.fetchOne`, `String.fetchAll`,
   `Row.fetchOne`, `Row.fetchAll` with `arguments: [...]` array literals
   holding `String?`, `Double`, `Bool` and `nil`
   (`SettingsRepository.swift:20-67`, `RestrictionRepository.swift:49-51`,
   `SavedMealRepository.swift:104-118`, `MealHistoryRepository.swift:96-126`,
   `TasteEventRepository.swift:42-146`).
6. Row subscripts typed by annotation (`let s: String = row["kind"]`,
   `let d: Double? = row[column]`): `AppDatabase.swift:96-109`,
   `TasteEventRepository.swift:158-165`, `MealHistoryRepository.swift:132-138`,
   `SavedMealRepository.swift:129`. A non-optional read of a NULL traps; the
   schema makes those columns `NOT NULL`.
7. `db.changesCount` — `SavedMealRepository.swift:64,73`,
   `MealHistoryRepository.swift:59,119`, `TasteEventRepository.swift:61`.
8. `db.tableExists(_:)` — `Tests/WSIEDataTests/MigrationTests.swift:103`.
9. `Row.fetchAll(db, sql: "PRAGMA table_info/index_list/index_info(...)")`
   reading `row["name"]`, `row["unique"] as Int`, `row["notnull"] as Int` and
   `info["name"] as String?` — `Tests/WSIEDataTests/TestSupport.swift:111-125`,
   `Tests/WSIEDataTests/MigrationTests.swift:303-324`.
10. SQL GRDB passes through untouched; checked on SQLite 3.50.4 (iOS 26
    ships a newer 3.x): the expression unique index
    `IFNULL(place_provider, '')` (`Schema.swift:148`), the
    `RAISE(ABORT, ...)` trigger (`Schema.swift:116`; also a test trigger at
    `Tests/WSIEDataTests/TestSupport.swift:169`), `IS ?` with a NULL argument
    (`SavedMealRepository.swift:113`) and `ORDER BY kind NOT IN (...) DESC`
    (`TasteEventRepository.swift:127-132`), the upsert `INSERT ... ON CONFLICT
    (dish_id) DO UPDATE` (`TasteEventRepository.swift:72-78`) and `MAX` over a
    `UNION ALL` that ignores NULL (`TasteEventRepository.swift:89-98`).
11. Foundation: `FileManager.url(for:in:appropriateFor:create:)` and
    `createDirectory(at:withIntermediateDirectories:)` (`AppDatabase.swift:9-13`);
    `NSLock.withLock` (`Tests/WSIEDataTests/TestSupport.swift:15-33`);
    `TimeZone.gmt` (`Tests/WSIEDataTests/EngineInputTests.swift:39`);
    `FileManager.contents(atPath:)` and `Data.range(of:)`
    (`Tests/WSIEDataTests/TestSupport.swift:83-90`).
12. `AppDatabase.swift:75-76` — `writer.barrierWriteWithoutTransaction { db in
    try db.checkpoint(.truncate) }`: `barrierWriteWithoutTransaction` is a
    `DatabaseWriter` requirement (non-async overload); `checkpoint(_:on:)`
    returns a discardable `(walFrameCount:checkpointedFrameCount:)` tuple.
    On a `DatabaseQueue` in memory the checkpoint is a no-op that must not
    throw; the in-memory tests cover that.
13. `TasteEventRepository.swift:125-126,142-145` — `StatementArguments(_:)`
    from a `[String]` (the `Sequence` init) and `+=` with an array literal
    or another `StatementArguments`.
14. Swift, not GRDB: `PlaceRef.init(from:)` delegating to a throwing
    `init(source:id:)` with `try self.init(...)` (`Models.swift:65-69`), and
    the exhaustive `switch mode` over `SessionMode`
    (`TasteEventRepository.swift:177`) — both compiled on the Windows
    toolchain, listed only because `SessionMode` comes from `engine`.
