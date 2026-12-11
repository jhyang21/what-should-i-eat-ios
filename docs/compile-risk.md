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

## Proven by CI

The scaffold's manifest (`.iOS(.v26)`, `.defaultIsolation(MainActor.self)`,
`swiftLanguageModes`, the `#if !os(Linux)` split, executables in the
`WSIEKit-Package` scheme), GRDB 7.11.1, the app-hosted Swift Testing bundle,
the UI launch test, the privacy-manifest check, Xcode selection, simulator
discovery and `xcresulttool` all ran green in CI run 48609165407 (Xcode
26.6, iPhone 17 on iOS 26.5; Linux Swift 6.2.4). No open entries there.

## 1. TestFlight path (not run yet; signing secrets are not set)

1. `project.yml:58` — `PROVISIONING_PROFILE_SPECIFIER: match AppStore
   com.immform.whatshouldieat` must match the profile name match mints.
2. `Fastfile:31-37` — `build_app` export mapping via
   `ENV["sigh_<bundle id>_appstore_profile-name"]` (copied from relora).
3. `testflight.yml:47` — the `://` → `:/$()/` escape; confirm the value
   that lands in `Bundle.main` under `SupabaseURL` (`Info.plist:36`).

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
4. `Packages/WSIEKit/Tests/DishCatalogueTests/ShippingTests.swift:10`, `:27`
   and `:50` read `Package.swift` and `project.yml` through `#filePath` and list
   `Bundle.module.bundleURL` (`Sources/DishCatalogue/Catalogue.swift:32`).
   Checked with SwiftPM on Windows and Linux. Not yet run in the iOS
   simulator by xcodebuild, where the bundle layout differs and the test
   reads the source tree from the host; the test skips `Info.plist`,
   `PkgInfo`, `CodeResources` and `_CodeSignature` for that layout.
