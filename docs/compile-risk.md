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
`macos-target.yml` reads the runner label for `ci.yml`, `screenshots.yml`
and `testflight.yml`;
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
actor `init`. Run 48659773463 then proved the simplify pass, including
the `DCError` `.serverUnavailable` catch around `attestKey` (110 kit tests,
no warnings).

Open (compile; written from memory for the blind-review fixes, not yet
built):

- `Core/ServiceClock.swift:24,29` — `ContinuousClock.now`,
  `Instant.duration(to:)` and `Duration / Duration` giving a `Double`.
- `Network/HTTPTiming.swift:8,14` — `HTTPURLResponse.value(forHTTPHeaderField:)`;
  `:24-27` — `DateFormatter` with `en_US_POSIX`, GMT and the RFC 1123
  pattern for `Date` and `Retry-After`.
- `Places/AppleSearchProvider.swift:191` — `userInfo[NSUnderlyingErrorKey]`
  cast to `any Error`, then `as? URLError` on the bridged value.
- `Tests/WSIEServicesTests/AppAttestClientTests.swift:129` —
  `DCError(.serverUnavailable)` built in a test.
- `Tests/WSIEServicesTests/SearchLadderTests.swift:230-236` and
  `Tests/WSIEServicesTests/CoordinatorTableTests.swift:543,551` —
  `MKError(_:userInfo:)` built in a test.
- `Tests/WSIEServicesTests/AppAttestClientTests.swift:9`,
  `NetworkTimingTests.swift:6` — the `.timeLimit(.minutes(1))` suite trait.

Open (run-time only; CI cannot prove them):

1. The app's Info.plist needs
   `NSLocationWhenInUseUsageDescription` (not added; `project.yml` is out
   of this branch's scope). Without it,
   `Location/CoreLocationService.swift:32` `requestAuthorization()` waits
   for ever: the system shows no prompt and sends no callback. No timeout
   is added on purpose — a person may take any time on the prompt, so no
   small value is safe. Owner: Phase 8 (app shell). Removed when the key is
   in `project.yml` and the screenshot tour shows the prompt.
2. App Attest needs the
   `com.apple.developer.devicecheck.appattest-environment` entitlement
   (not added). Without it the client sends no headers, which the
   server's grace mode accepts.
3. The app shell must call `AppAttestClient.prepare(installID:)` once at
   launch (`Attest/AppAttestClient.swift:62`). Registration never runs on
   a search; until `prepare` finishes, searches go without headers. Owner:
   Phase 8. Removed when the composition root calls it.
4. `Attest/AppAttestClient.swift:34` — `rejectionBackoff` is 24 h after
   any refused registration or assertion; while it holds the client sends
   no headers. Owner: services. Removal condition: when `WSIE_ATTEST_MODE`
   moves to `enforce`, the edge-function owner sets the final value (an
   enforce-mode device in back-off gets Apple results only).
5. `Telemetry/CatalogueDishID.swift:35` — `KnownDishIDs` stands in for a
   dish-ID type, since `DishCatalogue` has none (`Dish.id` is a
   `String`). Owner: services; the engine merge wires it. Until
   then the composition root builds `KnownDishIDs` from the catalogue's
   IDs; removed when a `DishCatalogue` ID type exists and
   `CatalogueDishID` wraps it.
6. MapKit's offline error: `Places/AppleSearchProvider.swift:164-193`
   reads it as an `MKError` with a `URLError` under
   `NSUnderlyingErrorKey`, from memory. If MapKit reports no network some
   other way, the person sees "Apple Maps is down" instead of "offline".
   Removed when a device run with networking off shows `.offline`.

Settled (from Apple's documents or source, with a CI guard):

- Which timeout wins: the request's `timeoutInterval` wins over the
  session's `timeoutIntervalForRequest`, except that a request value of
  exactly 60 s (the default) counts as unset and the session's applies.
  Both are idle timers, not totals. Source: Apple DTS on the developer
  forums (thread 43311). Guard: `NetworkTimingTests.noEdgeTimeoutIsSixtySeconds`
  and `theTimeoutIsSetOnTheRequest`.
- `destination-place-id`: Apple's unified Maps URL reference lists it
  for `/directions`, and it needs `destination` as well
  (developer.apple.com, MapKit "Unified Map URLs"). `Directions/Directions.swift:37`
  sends both.
- `Date.ISO8601FormatStyle` with fractional seconds always writes exactly
  three digits: swift-foundation rounds to the millisecond, clamps at 999
  and pads to three (`ISO8601FormatStyle.swift`, `zeroPad: 3`). The server
  allows three. Guard: `TelemetryTests.aSubMillisecondTimeStillWritesThreeDigits`.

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
  than 5 minutes ahead of the server clock. The client reads the server's
  `Date` header on every answer and clamps each `ts` to the server's time
  plus 4 minutes (`TelemetryClient.futureAllowance`). If a 400 arrives and
  the clock lead it carried changes the clamped body, the batch is resent
  once with the same `batchId`.
- `wsie_event` failures: a 5xx (or any status but 200, 400 and 429)
  counts toward `TelemetryClient.maxBatchAttempts` (5); at the cap the
  batch is dropped. Network errors do not count. A 429 waits for
  `Retry-After` (default 60 s, at most 1 h).
- `wsie_event` checks `dishId` against `dish_ids.json`, which ships empty
  (`[]`). For the edge-function owner: fill it from the catalogue, or every
  event that carries a dish is refused once the check is on.
- App Attest: Apple says to retry a `serverUnavailable` attestation later
  "using the same key and client data hash". The client keeps the key but
  builds a fresh hash, because the hash carries a timestamp and
  `wsie_nearby` allows 300 s of skew. Open for the edge-function owner.
- App Attest 401: the client retries a refused key once without headers,
  for grace mode. Once a headerless search has come back 401
  `{"error":"attest_failed"}` — only enforce mode answers that — it stops
  the headerless retry for the life of the provider
  (`Places/YelpEdgeProvider.swift:73`). A gateway 401 (bad JWT) has a
  different body and does not count.

## 3. WSIEDesign, the gallery and the screenshot tour (Phase 6)

Compiled in CI run 48661784130 (Xcode 27.2, no Swift warnings): WSIEDesign
under Swift 6 with `.defaultIsolation(MainActor.self)` and `nonisolated`
value types, the generated tokens, the components, the gallery, the tour
and their tests (40 Swift Testing tests). The same run proved the
Debug-only gallery: the Debug app holds gallery type names and the Release
app holds none. Run 48665437270 proved the simulator pick (screen size
from the device-type plists), `simctl bootstatus`, `status_bar` and
`ui appearance`, and that `TEST_RUNNER_WSIE_TOUR_*` variables reach the
tour. Run 48669187392 proved the audit handler (issues reach the log and
fail the state), the slow drag (screens overlap) and PNG writes to a host
path. Run 48708700729 proved the AX3 launch argument, the end-line
frame check, the pinned bar's frame (the `gallery-coveredEnd` fixture
reported its covered line in all four configurations), the audit type
names, the waiver file as a bundle resource, the map card's height,
glyph images from the package bundle and the four font names. Runs
48719310864 and 48723806209 proved one audit call per type
(`performAccessibilityAudit(for:)` with a single type) and the issue's
element identifier, which the audit policy and waivers read. Probe run
48773169558 proved that the bar's `.contain` group keeps its identifier.
Probe runs 48873441880 and 48880883893 traced the audit's findings with no
element to a hidden number badge and to a layout that swapped its scroll
view on the text size, which let the `noElement` exception go. The entries left are behavior the tour shows but does not
test, and the tour changes below that no run has compiled yet.

### Views

5. `Motion.swift:13` — `WSIEReduceMotion` holds an `@Environment` inside a
   `DynamicProperty`. The reveal page draws both timelines from data, so
   the tour does not prove that the wrapper reads a live value; a run
   with Reduce Motion on would.

6. `Motion.swift` — `withoutWSIEAnimation` (`Transaction()`,
   `disablesAnimations`, `withTransaction(_:_:)` with a throwing body under
   `rethrows`), `WSIEContentTransitionModifier` (`ContentTransition`
   `.numericText()`, `.interpolate`, `.opacity`) and `WSIEFadeTransition`
   were written from memory and no view uses them yet. The WSIEDesign
   build on CI proves they compile; a feature screen that uses them is the
   runtime proof.

7. `Components/States.swift` — `WSIEPinnedActionLayout` keeps one
   `ScrollView` at every text size and moves only the action: inline at
   accessibility sizes, else in `.overlay(alignment: .bottom)` with the
   height kept clear by `.contentMargins(.bottom, barHeight)`, read by
   `onGeometryChange(for:_:action:)`. The tour's end-line check
   (`gallery-coveredEnd` must still report, every other page must not)
   shows whether the margin keeps the last line clear of the bar, and the
   gallery-dish audit in small-default shows whether its clipped-text
   findings now name their element.

### The tour and the TourAudit target

12. `project.yml` — the UI test target links the `TourAudit` package
    product. Swift tests on Windows build the target; the first macOS run
    proves the UI test bundle links it.
13. `UITests/AuditTypes.swift:23` — `CocoaError(.fileNoSuchFile,
    userInfo: [NSFilePathErrorKey: …])` when a JSON resource is missing.
14. `UITests/ScreenshotTour.swift` — `xcodebuild -version` parsed in
    `run_tour.sh` and passed as `TEST_RUNNER_WSIE_TOUR_XCODE`; the tour
    fails if it arrives empty.

### Runtime checks the compiler will not make

8. **Line height.** `lineSpacing` comes from each font's `hhea` metrics.
   If text looks too loose or tight in the tour, compare one paragraph
   against `design/directions/a/`.
9. **Tracking and line spacing are fixed points** and do not scale with
   Dynamic Type. The largest is 1 pt. Every element the textClipped audit
   flagged in run 48723806209 has nonzero tracking, though none is
   clipped in the PNGs (TourAudit/AuditPolicy.swift, textClipped reason).
10. **Glyph SVGs.** Asset-catalog SVG import with "Preserve Vector Data"
    may not support group `opacity`. If a glyph renders wrong on the
    gallery glyph page, bake opacity into fills in `design/glyphs/`.
11. **Bold Text.** `WSIEBoldText` (`Typography.swift:51`) swaps each face
    one step heavier when `legibilityWeight == .bold`, on the belief that
    `Font.custom` does not follow Bold Text by itself. Check one tour run
    with Bold Text on; if the text doubles in weight, remove the swap.
