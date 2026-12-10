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
(`gh run download <id> -n diagnostics`).

## 1. Package manifest (Packages/WSIEKit)

1. `Package.swift:79` — `.iOS(.v26)` exists only from tools 6.2.
2. `Package.swift:46` — `.defaultIsolation(MainActor.self)` as a
   `SwiftSetting` (SE-0466, tools 6.2).
3. `Package.swift:84` — `swiftLanguageModes: [.v6]` spelling.
4. `Package.swift:30` — `#if !os(Linux)` in the manifest is evaluated on the
   host that loads it; on macOS the full graph must appear, on Linux only
   the pure-Swift targets.
5. `Package.swift:24-25` — executable targets built for the iOS Simulator
   inside the `WSIEKit-Package` scheme (`ci.yml:134`). If xcodebuild
   refuses, test the libraries through a narrower scheme.
6. `ci.yml:134` — scheme name `WSIEKit-Package` (the name xcodebuild gives a
   package with several products). `xcodebuild -list` output lands in
   `diagnostics/kit-list.log`.

## 2. SDK and library calls

1. `WSIEDataModule.swift:12-14` — GRDB 7 `DatabaseQueue()` (in-memory),
   `read { }`, `Int.fetchOne(_:sql:)` under Swift 6 strict concurrency.
2. `LaunchTests.swift:8` — `XCUIApplication` on the main actor;
   `waitForExistence(timeout:)`.
3. `AppEnvironmentTests.swift:2` — Swift Testing inside an app-hosted
   XCTest bundle with `@testable import WhatShouldIEat`.
4. `WhatShouldIEatApp.swift:5` — `@State` holding a non-`Observable`
   `@MainActor` class.

## 3. Project and build settings (project.yml)

1. `project.yml:78` — `TEST_HOST`/`BUNDLE_LOADER` for the app-hosted unit
   tests (copied from notes-organizer).
2. `project.yml:94` — `TEST_TARGET_NAME` on the UI-test bundle.
3. `project.yml:52` — `ASSETCATALOG_COMPILER_APPICON_NAME` with a single
   1024 universal icon (copied from relora).
4. `ci.yml:114` — `PrivacyInfo.xcprivacy` copied into the bundle because
   `App/` is a folder source.

## 4. CI tooling

1. `select-xcode.sh:28` — BSD `sort -t. -k1,1n -k2,2n -k3,3n` picks the
   newest `Xcode_26.x.app`.
2. `ci.yml:73` — `simctl list devices --json` runtime keys look like
   `com.apple.CoreSimulator.SimRuntime.iOS-26-4`.
3. `ci.yml:147-148` — `xcresulttool get build-results` and
   `get test-results summary` (Xcode 16+ subcommands).
4. `ci.yml:21` — Docker Hub `swift:6.2` image; Swift Testing runs under
   `swift test` on Linux.
5. `probe-xcode27.yml:13` — runner label `xcode-27`.
