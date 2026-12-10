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

## 2. WSIEServices (Phase 7, branch `services`)

Paths are under `Packages/WSIEKit/Sources/WSIEServices/` unless they start
with `Tests/` (under `Packages/WSIEKit/`).

Proven by CI: PR #2's first run, 48650954139 (Xcode 27.2, iPhone 18 Pro on
iOS 27.2), built WSIEServices and its tests with no errors and no
warnings, and all 106 kit tests passed, the 126-row coordinator table
included. That run closed the old entries for MapKit (`MKLocalSearch`,
`MKGeocodingRequest`, `MKMapItem`, `MKError`), CoreLocation (the
`@MainActor` service and its `nonisolated` delegate methods), DeviceCheck
(`DCAppAttestService` from static functions), CryptoKit, the Keychain
calls, `NWPathMonitor` in a `Sendable` class, URLSession,
`UIApplication.open`, `Date.ISO8601FormatStyle`, regex literals, `Mutex`,
`SerialGate`'s continuation, the Swift Testing forms and the telemetry
actor `init`.

Open:

1. `Attest/AppAttestClient.swift:97` — `catch let error as DCError where
   error.code == .serverUnavailable` around `attestKey`. Not yet compiled
   (added after run 48650954139).
2. Run, not compile: the app's Info.plist needs
   `NSLocationWhenInUseUsageDescription` (not added; `project.yml` is out
   of this branch's scope).
3. Run, not compile: App Attest needs the
   `com.apple.developer.devicecheck.appattest-environment` entitlement
   (not added). Without it the client sends no headers, which the
   server's grace mode accepts.
4. Run, not compile: `Network/Transport.swift:41` sets the session's
   `timeoutIntervalForRequest` (15 s), and requests set their own
   `timeoutInterval` (search 12 s, telemetry 15 s, attest registration
   20 s). Confirm which one URLSession honours; if the session's wins,
   raise it to 20 s. Kit tests use a stub transport, so CI cannot show it.

Contract notes (not compile risks)

- `wsie_nearby` takes one diet word (`qualifier`). The client keeps every
  active word in catalogue preset order and reports the unsent ones in
  `unappliedQualifiers`. Requested change for the edge-function owner:
  accept `qualifiers: [String]` (each from the same allow-list). When it
  ships, set `YelpEdgeProvider.qualifierEncoding` (`Places/YelpEdgeProvider.swift:21`)
  to `.list` and add `qualifiers` to the known-field list in
  `YelpEdgeProviderTests.everyFieldSentIsOneTheContractKnows`; nothing
  else on the client changes.
- `wsie_event` refuses a whole batch (400) when one event's `ts` is more
  than 5 minutes ahead of the server clock. A phone whose clock runs fast
  loses every batch it sends, since the client drops a refused batch.
  Open question for the edge-function owner: clamp or drop the one event
  instead of refusing the batch.
- App Attest: Apple says to retry a `serverUnavailable` attestation later
  "using the same key and client data hash". The client keeps the key but
  builds a fresh hash, because the hash carries a timestamp and
  `wsie_nearby` allows 300 s of skew. Registration also runs inline
  before the first attested search, which can hold that search up to
  20 s. Both are open for the edge-function owner.
