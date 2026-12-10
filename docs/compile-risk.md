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

## 2. WSIEServices (Phase 7, branch `services`; never compiled)

Paths are under `Packages/WSIEKit/Sources/WSIEServices/` unless they start
with `Tests/` (under `Packages/WSIEKit/`). MapKit and DeviceCheck names were
checked against Apple's documentation JSON on 2026-12-10; the rest is from
memory.

MapKit (iOS 26 names)

1. `Places/AppleSearchProvider.swift:137` — `MKLocalSearch.Request`:
   `naturalLanguageQuery`, `region`
   (`MKCoordinateRegion(center:latitudinalMeters:longitudinalMeters:)`),
   `resultTypes = .pointOfInterest` (`:143`), `pointOfInterestFilter =
   MKPointOfInterestFilter(including: [.restaurant, .cafe, .bakery, .foodMarket])` (`:144`).
2. `Places/AppleSearchProvider.swift:148` — `try await MKLocalSearch(request:).start()`
   from a `@MainActor` static; `response.mapItems` (`:154`).
3. `Places/AppleSearchProvider.swift:156` — `MKMapItem.location`
   (non-optional `CLLocation` in iOS 26), `address?.shortAddress` /
   `fullAddress` (`:160`), `url`, `identifier?.rawValue` (`:162`).
4. `Places/AppleSearchProvider.swift:173` — `error as? MKError`; `.code`
   cases `.placemarkNotFound` and `.loadingThrottled`.
5. `Location/MapKitGeocoder.swift:20` — `MKGeocodingRequest(addressString:)`
   is `init?` (checked); `try await request.mapItems` (`:23`) as an async
   throwing property.

CoreLocation

6. `Location/CoreLocationService.swift:8` — a `@MainActor` class meets the
   nonisolated async requirements of `LocationProviding`. If Swift 6
   refuses, mark the three methods `nonisolated` and hop to the main actor
   inside.
7. `Location/CoreLocationService.swift:94` — `nonisolated` delegate methods
   that call `MainActor.assumeIsolated` (`:96`, `:102`, `:107`). The
   manager is made on the main thread, so callbacks arrive there.
8. `Location/CoreLocationService.swift:22` — `kCLLocationAccuracyHundredMeters`;
   `manager.authorizationStatus` (`:26`); `requestWhenInUseAuthorization()`
   (`:35`); `requestLocation()` (`:51`); `(error as? CLError)?.code == .denied` (`:106`).
9. `Location/CoreLocationService.swift:32` — `withCheckedContinuation` and
   `withCheckedThrowingContinuation` (`:48`) stored and resumed on the main
   actor; `Task.sleep(for:)` timeout (`:53`).
10. Run, not compile: the app's Info.plist needs
    `NSLocationWhenInUseUsageDescription` (not added; `project.yml` is out
    of this branch's scope).

DeviceCheck, CryptoKit, Security

11. `Attest/AppAttestClient.swift:128` — `DCAppAttestService.shared.isSupported`,
    `generateKey()` (`:132`), `attestKey(_:clientDataHash:)` (`:136`),
    `generateAssertion(_:clientDataHash:)` (`:140`) as async throws.
    `DCAppAttestService` is not `Sendable`; the calls sit in static
    functions so it never crosses the actor. If Swift 6 still complains,
    move them into a `@MainActor` helper.
12. `Attest/AppAttestClient.swift:72` — `Data(SHA256.hash(data:))`.
13. `Attest/AppAttestClient.swift:159` — `SecItemCopyMatching` with
    `var item: CFTypeRef?` (`:169`), `SecItemUpdate` (`:181`), `SecItemAdd`
    (`:185`), `SecItemDelete` (`:189`),
    `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (`:184`).
14. Run, not compile: App Attest needs the
    `com.apple.developer.devicecheck.appattest-environment` entitlement
    (not added). Without it the client sends no headers, which the
    server's grace mode accepts.

Network, Foundation, UIKit

15. `Network/Reachability.swift:23` — `NWPathMonitor()`; `pathUpdateHandler`
    (`:24`) capturing a `Sendable` state box; `path.status == .satisfied`
    (`:25`); `start(queue:)` (`:28`); `cancel()` in `deinit` (`:32`).
16. `Network/Transport.swift:21` — `session.data(for:)`;
    `URLSessionConfiguration.ephemeral` with `waitsForConnectivity`,
    `requestCachePolicy` and `urlCache = nil` (`:37`).
17. Run, not compile: `Network/Transport.swift:40` sets the session's
    `timeoutIntervalForRequest` (15 s), and requests set their own
    `timeoutInterval` (search 12 s, telemetry 15 s, attest registration
    20 s). Confirm which one URLSession honours; if the session's wins,
    raise it to 20 s.
18. `Directions/Directions.swift:64` — `await UIApplication.shared.open(url, options: [:])`
    returning `Bool`, from a `@MainActor` static.
19. `Telemetry/TelemetryEvent.swift:106` —
    `Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .gmt)`;
    expected output `2027-01-15T08:00:00.123Z` (test
    `theTimestampIsUTCWithMilliseconds`).
20. `Network/EdgeConfig.swift:73`, `Network/InstallID.swift:10`,
    `Telemetry/TelemetryEvent.swift:67` — bare-slash regex literals with
    `wholeMatch(of:)`.

Swift concurrency and Swift Testing

21. `Core/ServiceClock.swift:19`, `Network/Reachability.swift:45`,
    `Fakes/Fakes.swift:26`, `Places/FixtureProvider.swift`,
    `Telemetry/TelemetryQueueStore.swift:23` — `Mutex` from
    `Synchronization` (iOS 18+) held in `final class ...: Sendable`.
22. `Core/SerialGate.swift:27` — `withCheckedContinuation` whose body
    appends to actor state; relies on its `isolation: #isolation` parameter.
    `run` is `async rethrows` over a non-escaping `@Sendable` closure.
23. `Tests/WSIEServicesTests/CoordinatorTableTests.swift:101` and
    `Tests/WSIEServicesTests/SearchLadderTests.swift:47` — `@Test(arguments:)`
    over a custom `Row` type and over `(String, String)` tuples spread into
    two parameters; `CoordinatorTableTests.swift:370` and
    `TelemetryTests.swift:280` over `ProviderFailure` and `Data` values.
24. `Tests/WSIEServicesTests/YelpEdgeProviderTests.swift:241`,
    `SearchLadderTests.swift:199`, `WSIEServicesModuleTests.swift:77` —
    `await #expect(throws: <Equatable error value>) { ... }`.
25. `Tests/WSIEServicesTests/YelpTermsTests.swift:12` — `type is any Encodable.Type`
    on an `Any.Type` value, so the "not Codable" checks run at run time.
26. `Tests/WSIEServicesTests/CoordinatorTableTests.swift:162` — a `switch`
    over `(FallbackReason, FallbackReason?)` with `.empty?` and
    `.failed(let x)?` patterns (`:190`); relies on the compiler proving it
    exhaustive without a `default`.
27. `Telemetry/TelemetryClient.swift:81` — the synchronous actor `init`
    calls the `store` parameter (not `self.store`) and sets `pending` and
    `queue` last, so `self` is never used before it is fully initialised.
28. `Places/YelpEdgeProvider.swift:166` — a `switch` expression as the
    implicit return of `QualifierEncoding.sent(from:)`.

Contract notes (not compile risks)

- `wsie_nearby` takes one diet word (`qualifier`). The client keeps every
  active word in catalogue preset order and reports the unsent ones in
  `unappliedQualifiers`. Requested change for the edge-function owner:
  accept `qualifiers: [String]` (each from the same allow-list). When it
  ships, set `YelpEdgeProvider.qualifierEncoding` (`Places/YelpEdgeProvider.swift:19`)
  to `.list` and add `qualifiers` to the known-field list in
  `YelpEdgeProviderTests.everyFieldSentIsOneTheContractKnows`; nothing
  else on the client changes.
