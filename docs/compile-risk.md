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

CI and TestFlight run on `runs-on: xcode-27` with Xcode 27.2 selected
exactly (`scripts/ci/select-xcode.sh`, `XCODE_VERSION`); the deployment
target stays iOS 26.0.

**Fallback:** if `xcode-27` stops being free for this public repo or loses
capacity, switch both workflows to `runs-on: macos-26` and give the Select
Xcode step `XCODE_SERIES: "26"` and `MIN_XCODE: "26.4"` in place of
`XCODE_VERSION`. That path ran green in run 48609165407 (Xcode 26.6).

## Proven by CI

The scaffold's manifest (`.iOS(.v26)`, `.defaultIsolation(MainActor.self)`,
`swiftLanguageModes`, the `#if !os(Linux)` split, executables in the
`WSIEKit-Package` scheme), GRDB 7.11.1, the app-hosted Swift Testing bundle,
the UI launch test, the privacy-manifest check, Xcode selection, simulator
discovery and `xcresulttool` all ran green in CI run 48609165407 (Xcode
26.6, iPhone 17 on iOS 26.5; Linux Swift 6.2.4). No open entries there.

1. Xcode 27.2 on `xcode-27`: the whole macOS job must pass again on the new
   SDK (stricter checks may surface). Delete this entry once it does.

## 1. TestFlight path (not run yet; signing secrets are not set)

1. `project.yml:58` — `PROVISIONING_PROFILE_SPECIFIER: match AppStore
   com.immform.whatshouldieat` must match the profile name match mints.
2. `Fastfile:31-37` — `build_app` export mapping via
   `ENV["sigh_<bundle id>_appstore_profile-name"]` (copied from relora).
3. `testflight.yml:47` — the `://` → `:/$()/` escape; confirm the value
   that lands in `Bundle.main` under `SupabaseURL` (`Info.plist:36`).
