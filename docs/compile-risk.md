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

## 2. WSIEData (phase 5, branch `data-layer`; not built by CI yet)

GRDB does not build on Windows. Every GRDB signature below was checked
against the GRDB v7.11.1 source, and the target plus its tests type-checked
and passed (50 tests) on the Windows toolchain against a stand-in module with
the same signatures over real SQLite 3.50.4. The stand-in is not GRDB, so
each call still needs one CI run. Paths are under
`Packages/WSIEKit/Sources/WSIEData/` unless they start with `Tests/`.

0. **Needs the engine.** `HistoryEvent`, `SessionContext`, `SessionMode`,
   `RestrictionSettings`, `Region` and `Engine` exist only on `engine`.
   This branch builds once `engine` is in its base. `engine` also adds
   `resources: [.copy("Resources/catalogue.json")]` to `DishCatalogue` in
   `Package.swift`; expect a one-line conflict beside the `WSIEData` target.
1. `AppDatabase.swift:34` — `DatabasePool(path:configuration:)`; `:39` —
   `DatabaseQueue(configuration:)` (in memory);
   `Tests/WSIEDataTests/MigrationTests.swift:82` — the same, for upgrade
   tests.
2. `AppDatabase.swift:43-48` — `Configuration()`, `foreignKeysEnabled`, and
   `prepareDatabase { db in try db.execute(sql: "PRAGMA secure_delete = ON") }`
   (`@Sendable` closure, runs on every connection).
3. `Schema.swift:44` — `registerMigration(_:migrate:)` with a `@Sendable`
   closure; `AppDatabase.swift:27` — `migrate(_:)`;
   `Tests/WSIEDataTests/MigrationTests.swift:84` — `migrate(_:upTo:)`;
   `Tests/WSIEDataTests/TestSupport.swift:72` — `appliedMigrations(_:)`;
   `MigrationTests.swift:54` — `migrator.migrations`.
4. `AppDatabase.swift` `read`/`write` wrappers call GRDB's **sync**
   `read(_:)`/`write(_:)`. They are called from sync code only. If a caller
   becomes `async`, the compiler may pick GRDB's async overload instead.
5. Fetches: `String/Int/Double/Bool.fetchOne`, `String.fetchAll`,
   `Row.fetchOne`, `Row.fetchAll` with `arguments: [...]` array literals
   holding `String?`, `Double`, `Bool` and `nil`
   (`SettingsRepository.swift:21-55`, `RestrictionRepository.swift:48-50`,
   `SavedMealRepository.swift:70-84`, `MealHistoryRepository.swift:84-112`,
   `TasteEventRepository.swift:38-102`).
6. Row subscripts typed by annotation (`let s: String = row["kind"]`,
   `let d: Double? = row[column]`): `AppDatabase.swift:71-84`,
   `TasteEventRepository.swift:95-102`, `MealHistoryRepository.swift:118-124`,
   `SavedMealRepository.swift:89`. A non-optional read of a NULL traps; the
   schema makes those columns `NOT NULL`.
7. `db.changesCount` — `SavedMealRepository.swift:49`,
   `MealHistoryRepository.swift:53`.
8. `db.tableExists(_:)` — `Tests/WSIEDataTests/MigrationTests.swift:90`.
9. `Row.fetchAll(db, sql: "PRAGMA table_info(...)")` reading `row["name"]` —
   `Tests/WSIEDataTests/TestSupport.swift:63`.
10. SQL GRDB passes through untouched; checked on SQLite 3.50.4 (iOS 26
    ships a newer 3.x): the expression unique index
    `IFNULL(place_provider, '')` (`Schema.swift:128`), the
    `RAISE(ABORT, ...)` trigger (`Schema.swift:109`) and `IS ?` with a NULL
    argument (`SavedMealRepository.swift:79`).
11. Foundation: `FileManager.url(for:in:appropriateFor:create:)` and
    `createDirectory(at:withIntermediateDirectories:)` (`AppDatabase.swift:9-13`);
    `NSLock.withLock` (`Tests/WSIEDataTests/TestSupport.swift:14-29`);
    `TimeZone.gmt` (`Tests/WSIEDataTests/EngineInputTests.swift:39`).
