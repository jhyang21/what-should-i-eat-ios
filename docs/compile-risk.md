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

## 3. WSIEData (branch `data-layer`, stacked on `engine`)

Open entries from the second review round (written against the Windows
stand-in, not yet compiled with real GRDB):

1. `Packages/WSIEKit/Tests/WSIEDataTests/SettingsRepositoryTests.swift:20` —
   `Database.totalChangesCount`, written from memory.
2. `Packages/WSIEKit/Tests/WSIEDataTests/MigrationTests.swift:16` — reads
   the `shipped-migrations` file next to the test through `#filePath`. The
   engine tests read files the same way and pass on the simulator; this file
   is excluded from the target in `Package.swift`, so it is not a resource.

Earlier state: every GRDB call, the raw SQL, the Foundation calls and the
`PlaceRef` and `SessionMode` code compiled against real GRDB 7.11.1 and all
73 WSIEData tests passed on the iOS 27.2 simulator (Xcode 27.2) in run
48668009366. No GRDB call behaved differently from the Windows stand-in.
The run's one warning (the unused result of `barrierWriteWithoutTransaction`
in `AppDatabase.erase`) came from this code, not GRDB, and the stand-in
build gave it too; the checkpoint closure now returns Void.
