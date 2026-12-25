# Compile risk — things written from memory

This repo is authored on Windows with no Xcode. Every SDK call, manifest
API or build setting written from memory gets an entry here: the file and
the symbol, which do not go stale as lines move. Do not cite line numbers;
older entries that do lose them when next edited.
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
   `Config/App.xcconfig`, `YELP_PROVIDER_ENABLED` → `YelpProviderEnabled`:
   `AppEnvironmentTests.theYelpSwitchReachesTheBundle` checks it for Debug;
   the `beta` lane checks the archive before it uploads (section 6, `check_archive_switch.py`).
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
no warnings). Run 48855348290 proved the contract round: `ContractTests` reads
`supabase/contract.json` by `#filePath` from inside the simulator and
walks the sources with `FileManager.enumerator` (149 kit tests, no
warnings).

Open (compile; written from memory for the blind-review fixes, not yet
built):

- `Core/ServiceClock.swift:24,29` — `ContinuousClock.now`,
  `Instant.duration(to:)` and `Duration / Duration` giving a `Double`.
- `Network/HTTPTiming.swift:8,14` — `HTTPURLResponse.value(forHTTPHeaderField:)`;
  `:24-27` — `DateFormatter` with `en_US_POSIX`, GMT and the RFC 1123
  pattern for `Date` and `Retry-After`.
- `Places/AppleSearchProvider.swift:210` — `userInfo[NSUnderlyingErrorKey]`
  cast to `any Error`, then `as? URLError` on the bridged value.
- `Tests/WSIEServicesTests/SearchLadderTests.swift:230-236` and
  `Tests/WSIEServicesTests/CoordinatorTableTests.swift:543,551` —
  `MKError(_:userInfo:)` built in a test.
- `Tests/WSIEServicesTests/NetworkTimingTests.swift:6` — the
  `.timeLimit(.minutes(1))` suite trait. (The `AppAttestClientTests`
  half of this entry, and its `DCError(.serverUnavailable)` entry, closed:
  CI run 49298595437 built and ran that suite.)
- `Places/ApplePlaceLookup.swift:80` — `MKMapItem.Identifier(rawValue:)`.
  Written from memory, unsure whether it can fail; the result is typed
  optional so the line compiles either way.
- `Places/ApplePlaceLookup.swift:82` — `MKMapItemRequest(mapItemIdentifier:)`
  (iOS 18+).
- `Places/ApplePlaceLookup.swift:139` — `getMapItem(completionHandler:)`
  with an `(MKMapItem?, (any Error)?)` handler, written `@Sendable` (open
  item 8); `:172` `MKMapItemRequest.cancel()`.
- `Places/ApplePlaceLookup.swift:83-89,99-183` — the checked continuation
  inside `withTaskCancellationHandler` from a `@MainActor` function,
  calling the `@MainActor` `MapItemCall.start` from the continuation's
  body; `Mutex<State>` holding a `CheckedContinuation`; the
  `@unchecked Sendable` wrapper for `MKMapItem`.
- `Places/AppleSearchProvider.swift:170` — `@MainActor init?(mapItem:)` in
  an extension of a `Sendable` struct.
- `Places/SearchActivity.swift:45` — `withTaskCancellationHandler` and
  `withCheckedContinuation` inside an actor, writing actor state from the
  continuation's body.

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
   `com.apple.developer.devicecheck.appattest-environment` entitlement,
   set to `production`: `wsie_nearby` accepts only production keys
   (supabase/README.md, "App Attest"). Without it the client sends no
   headers, which the server's grace mode accepts. The app shell adds it
   (section 6, the App Attest entitlement entry); this entry goes when
   that one does.
3. (Removed: the composition root calls `prepare(installID:)` after the
   first frame and after a wipe, `App/AppEnvironment.swift`. After a wipe
   the stored key is not reused: the attest state carries its install's
   tag, so under the new id the client registers a new key; app-spec 2.1,
   "Install-bound state".)
4. `Attest/AppAttestClient.swift`, `AppAttestClient.rejectionBackoff` — 24 h after
   any refused registration or assertion; while it holds the client sends
   no headers. Owner: services. Removal condition: in the release before
   `WSIE_ATTEST_MODE` moves to `enforce`, set it to one hour
   (supabase/README.md, setup step 2); an enforce-mode device in back-off
   gets Apple results only.
5. `Telemetry/CatalogueDishID.swift:35` — `KnownDishIDs` stands in for a
   dish-ID type, since `DishCatalogue` has none (`Dish.id` is a
   `String`). Owner: services; the engine merge wires it. Until
   then the composition root builds `KnownDishIDs` from the catalogue's
   IDs; removed when a `DishCatalogue` ID type exists and
   `CatalogueDishID` wraps it.
6. MapKit's offline error: `Places/AppleSearchProvider.swift:183-213`
   reads it as an `MKError` with a `URLError` under
   `NSUnderlyingErrorKey`, from memory. If MapKit reports no network some
   other way, the person sees "Apple Maps is down" instead of "offline".
   Removed when a device run with networking off shows `.offline`.
7. MapKit's "no such place" for a lookup by id:
   `Places/ApplePlaceLookup.swift:44` reads it as
   `MKError.placemarkNotFound` (nil, a dish-only row), from memory. If
   MapKit reports it another way, a gone Apple place throws `.unavailable`
   and pauses Apple lookups until `resume()`, and the row shows its saved
   data. Removed when a device run with a made-up Apple place id shows nil.
8. `Places/ApplePlaceLookup.swift:139`: the `getMapItem` handler is
   `@Sendable`, so it is not main-actor code. A closure made in a
   `@MainActor` function without it would be main-actor code, and Swift 6
   traps at run time if MapKit calls it off the main thread; a compile
   cannot show that, and the services tests stub MapKit out. Owed by the
   Meals branch (C): a tour state or test that runs the real
   `MapKitMapItemLookup` path for a saved Apple place, before any
   TestFlight build with Meals. Removed when that run passes.
9. `Places/ApplePlaceLookup.swift:99-183`: `MapItemCall` (about 75 lines)
   bridges `getMapItem` to a continuation with its own cancel, because
   what MapKit does with a cancelled request (calls the handler with an
   error, or never) is not known. Owner: services. Removed, for a plain
   `try await request.mapItem` and a small cancel box, when a CI or device
   run shows that MapKit calls the handler after `cancel()`.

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

- Both functions get the anon key on the `apikey` header only, never as
  `Authorization: Bearer` (supabase/README.md, "Contract").
  `EdgeConfig.request` builds every edge request. The search (signed and
  headerless retry), telemetry and registration tests fail if any header
  but `apikey` carries the key, and `ContractTests` fails if `URLRequest(`
  appears in `WSIEServices` outside `EdgeConfig.swift`.
- A 401 is about the attest key only when its body is
  `{"error":"attest_failed"}`. Any other 401 is the gateway refusing the
  anon key: search throws `notConfigured` (Apple Maps), registration keeps
  the key with no back-off, and telemetry keeps the batch without counting
  an attempt (while the gateway refuses, each flush sends one request).
  `wsie_event` has no App Attest, so every 401 it sends is the gateway's.
  Reading a gateway 401 as "no key" hides its cause in the app: a gateway
  that refuses `apikey` alone looks the same as a build without a key.
  Owner: the edge-function owner. Settled when the smoke run's gateway
  check passes (supabase/README.md, setup step 5); from then a gateway 401
  can only mean a wrong key in the build. No build with search reaches
  testers before that check passes.
- `wsie_nearby` takes every diet word as `qualifiers: [String]`. The client
  sends each active word the function accepts, in catalogue preset order,
  and reports the rest in `unappliedQualifiers`. The function no longer
  takes a one-word `qualifier`; no build ever sent one.
- `wsie_nearby` 429 on a search: the provider reads no `Retry-After`. The
  search falls back to Apple, and each later search asks `wsie_nearby`
  again, so a spent day share costs one refused request per search until
  the UTC day ends. Not changed: the client cannot tell the install's share
  from the IP's, and the IP's share no longer applies once the phone
  changes network.
- `wsie_nearby` 429 on a lookup by id: `LivePlaceLookup` reads
  `Retry-After` through `RateLimitWait` (the clamp telemetry uses) and asks
  no more Yelp lookups until it passes, on the elapsed clock. A search is
  not held back by it. The pause lives in memory, so a relaunch may spend
  one refused request.
- `wsie_event` refuses a whole batch (400) when one event's `ts` is more
  than 5 minutes ahead of the server clock. The client reads the server's
  `Date` header on every answer and clamps each `ts` to the server's time
  plus 4 minutes (`TelemetryClient.futureAllowance`). If a 400 arrives and
  the clock lead it carried changes the clamped body, the batch is resent
  once with the same `batchId`.
- `wsie_event` failures: a 5xx (or any status but 200, 400, 401 and 429)
  counts toward `TelemetryClient.maxBatchAttempts` (5); at the cap the
  batch is dropped. Network errors do not count. A 429 waits for its
  full `Retry-After` (default 60 s), up to the end of the server's UTC day
  plus `RateLimitWait.dayEndMargin` (5 min); a day window's 429 is not
  retried before the day ends. The wait is a span from the 429: a clock
  moved back before the 429 ends it.
- The 429 wait lives in memory, so after a day window's 429 each launch
  sends one request that is refused (a refusal charges nothing). Owner:
  services, which owns the stored format (`TelemetryQueueSnapshot`); the
  app now keeps those bytes across launches (`DataTelemetryQueueStore`).
  Removal condition: the wait is stored in the snapshot beside the queue.
- Telemetry obeys an IP-day 429 (`e:ipd`) to the end of the UTC day even
  after the phone changes network, where that share no longer applies;
  and a full batch refused by a nearly spent day share waits the day even
  if a smaller batch would fit. Delay only, never loss. Not changed: the
  client sees no network change (`ReachabilityProviding` has only
  `isOnline()`), and the 429 does not say which window refused. Owner:
  services. Revisit when Reachability reports path changes, or when the
  server names the refusing window, or when logs show `e:ipd` refusals.
- A global-cap 429 (`e:g`) sends every refused install back in the same
  second after UTC midnight; no jitter. Harmless at today's scale. Owner:
  services. Add a random spread of up to a minute when logs show `e:g`
  refusals or installs near the global cap.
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
  (`YelpEdgeProvider.search`, `noteEnforced`). A gateway 401 has another
  body: it neither drops the key nor counts as enforce.

## 3. Dish engine (branch `engine`)

The engine targets, their tests and both CLIs compile and pass on Windows
and on Linux (`swift:6.2` in Docker). These parts have not been compiled on
macOS or iOS:

1. `Packages/WSIEKit/Package.swift:37` — the gate changed from
   `#if !os(Linux)` to `#if os(macOS)`, so Windows skips the Apple-only
   targets. xcodebuild evaluates the manifest on macOS, so the full graph
   should still appear there.
2. `Packages/WSIEKit/Package.swift:24` — `resources: [.copy("Resources/catalogue.json")]`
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

## 4. WSIEDesign, the gallery and the screenshot tour (Phase 6)

All of it has compiled and run in CI (last: screenshots run 49052112064,
whose tour showed `WSIEScrollPage`'s status-bar backdrop: no text under the
clock on any scrolled page, in all four configurations, and the heading
still at the clear top); git history names the run that proved each part.

### Foundation-only targets on Apple

On Apple platforms Foundation gives `CGRect` without CoreGraphics'
additions; Windows and Linux Foundation have them, so code that uses one
builds locally and fails on macOS. Three have bitten. The design lint
(`check_foundation_geometry`) checks every WSIEKit file that imports none
of CoreGraphics, UIKit, SwiftUI, XCTest or MapKit:

- `CGRect(x:y:width:height:)` (CI runs 48902027779 and 49098849391,
  `TourAuditTests`). Linted, with `CGRect.init(x:` and `.init(x:` on a
  name declared CGRect; build the rect from origin and size. CGPoint's
  `init(x:y:)` with CGFloat values builds without CoreGraphics
  (`AuditLedgerTests.rect` uses it, green on macOS) and is not flagged.
- `minX`, `maxY` and the other edge properties, and `width` and `height`
  (CI run 48901655245). The edges are linted, with the methods only
  CGRect has (`insetBy`, `offsetBy`, `intersects`, `isNull`, `integral`,
  `divided`). `width`, `height`, `contains`, `intersection`, `union`,
  `isEmpty` and `standardized` share names with other types, so they are
  linted only on a name declared as a CGRect (`let r: CGRect`,
  `var r = CGRect(`), and only where that declaration is in force: the
  whole file for a property, the rest of its block for a local, the body
  for a parameter. An argument label (`f(frame: CGRect(`) declares
  nothing, and `intersects(integersIn:` with a label is not CGRect's.
  Also linted: `$0.width` and `$1.height` in a closure (a CGSize element
  is flagged too; name the parameter), `r!.width`, and a shared member on
  `CGRect.zero`, `.null` or `.infinite`. Read `origin` and `size`.
- `==` on `CGRect` (CI run 49000989862). Not linted: compare fields, as
  `AuditLedgerTests.same` does.

Not covered: a typealias of CGRect, an array element (`rects[0].width`),
a property chain (`screen.frame.width`), `.init(x:` where the type comes
from context (`rects.append(.init(x:`), a loop variable
(`for f in frames where f.isEmpty`), a closure parameter with no type
(`{ r in r.width }`), a member on a call's result
(`CGRect(origin:size:).width`), and CoreGraphics' `CGPoint` and `CGSize`
`init(x: Double, …)` and `init(x: Int, …)`: text cannot tell their
arguments from CGFloat ones, so only the CGFloat form is known to build.
Whether `CGRect.zero` or `.null` alone build without CoreGraphics is not
known; only a member read on them is flagged. `NSSet.intersects(_:)` is
flagged though it is not geometry. A miss fails on macOS CI, not on a
phone.

### Not yet compiled on Apple

Written on branch `design-gaps` for PR 40, from memory:

1. `Announce.swift`, `WSIEAnnounce.post(_:)` — `import Accessibility` and
   `AccessibilityNotification.Announcement(_:).post()` called from a
   `@MainActor` static. If it does not compile, use
   `UIAccessibility.post(notification: .announcement, argument:)` there
   and keep the lint's file rule.
2. `Chips.swift`, `WSIEChip.body` — `accessibilityAddTraits` given
   `WSIEChipState.traits(isOn:)`, with an `accessibilityValue(Text(_:))`.
   Screenshots run 49464321026 (iOS 27.2) settled the element type: XCUI
   reports the toggle chip as `.switch` (raw value 40), not `.toggle`
   (41), and the one-shot chip as `.button` with no value. So
   `TourChecks.toggleChips` (`UITests/TourRegistry.swift`) accepts either
   type and still checks the value "On" or "Off", and
   `DesignLogicTests`, `onlyAToggleChipCarriesTheToggleTrait`, checks the
   traits the chip adds. From memory: that `AccessibilityTraits` is a
   `SetAlgebra` with `contains(_:)` and `isEmpty`, so the test needs
   `import SwiftUI`. Not known (`WSIEChip`, the toggle branch): whether
   VoiceOver reads the "On"/"Off" value and then the toggle trait's own
   state, so the state twice; and the chip no longer adds `.isSelected`,
   which changes what VoiceOver says for every selected chip. Settle both
   on a device with VoiceOver on.
3. `Yelp.swift`, `WSIEYelpAttribution.body` — switches between two
   `WSIEProviderAttribution` types (its rating art is `WSIEYelpStars` in
   one, `EmptyView` in the other) under the implicit `@ViewBuilder` of
   `body`; `Places.swift`, `WSIEProviderAttribution`'s internal
   `init(reviewCount:link:linkTitle:yelpIDs:ratingArt:logo:)`, which a
   public one forwards to with `@ViewBuilder` closures; `States.swift`, the
   `@ViewBuilder` extension `wsieIdentifier(_:)` that applies an optional
   identifier (also on `WSIEStateView`'s buttons). The element types that
   `TourChecks.yelpAttribution` expects (stars `.image`, review count
   `.staticText`, logo and link `.link`) passed in screenshots run
   49464321026. Not known (`scripts/lint_design.py`, `YELP_ID_VIEWS`):
   whether an outer `.accessibilityIdentifier` replaces the one a Yelp part
   sets inside; the lint refuses one on `WSIEYelpAttribution` on the
   belief that it does.
4. `Fields.swift`, `WSIETextField.body` — `TextField(text:prompt:label:)`
   with a styled `Text` prompt, `.submitLabel`, `.onSubmit`, `.focused` on
   a `@FocusState`, and an `.accessibilityLabel` on the field, which
   `TourChecks.fieldsReadTheirMessage` read as the element's label, with
   type `.textField`, in screenshots run 49464321026. Also from memory:
   that `.contentShape` and `.onTapGesture` on the padded box focus the
   field from a tap on its padding without taking the taps on the text
   itself, and whether the audit's hit-region check then measures the box
   or only the line of text; and `.onChange(of:)` with the two-value
   closure, posting `WSIEAnnounce` when a problem appears. A device pass
   with VoiceOver should hear the problem once.
5. `RevealTimeline.swift`, `wsieRevealSettled(...)` and the `.task(id:)`
   in `WSIERevealHapticsModifier.body` and `WSIERevealSettledModifier.body`,
   with a `@MainActor` closure called after `Task.sleep(for:)`; both
   modifiers mutate a `@State` `WSIERevealOnce` inside `.task`.
   `aRevealDoesItsWorkOncePerReveal` tests the once-per-reveal rule; that
   `.task` runs again on reappear, which the rule answers, is from memory.
   `WSIERevealOnce` is `nonisolated` because WSIEDesign defaults to the
   main actor and that test suite is not; that a `nonisolated` struct sits
   in `@State` and is mutated from the main-actor `.task` without a
   warning is unchecked.
6. `project.yml`, scheme `WhatShouldIEat`, `test:` —
   `captureScreenshotsAutomatically: false`. Not yet seen: that XcodeGen
   writes it and that it reaches the `.xctestrun`. `run_tour.sh` prints
   the xctestrun's capture settings; if they still ask for screen
   recordings, find the key that stops them and set it there. Keep this
   entry until a failed tour's result bundle shows no video.
7. `States.swift`, `WSIEPinnedActionLayout.body` — reads the bar's frame
   with `.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) }`
   and passes its top down through a custom `EnvironmentKey` with a
   `CGFloat?` default (`wsiePinnedBarTop`). That `.global` is the space a
   feature's own `.global` frame reads, so `WSIEPinnedBar.uncovered`
   compares like with like, is from memory; the first feature that counts
   impressions should log one tile's frame and the bar's top once.
8. `Questions.swift`, `WSIESoFarRow.body` — `.accessibilityElement(children:
   .ignore)` with one `.accessibilityLabel` built from the stickers (was
   `.combine` with an on-screen heading), hidden while there are none.
   That VoiceOver reads the row as one element with that label is from
   memory; check on a device with VoiceOver.
9. `States.swift`, `WSIEStateView.body` — `WSIESymbol` at
   `WSIEType.display` in place of the plate; its size beside the title at
   AX sizes is unseen.
10. `Questions.swift`, `WSIEAnswerCard.body` —
   `.accessibilityHint(_:isEnabled:)` given a `String`, off when the
   option has no hint. That a hint that is off leaves the press style's
   "Shown pressed" in place, and that VoiceOver reads the card's label
   and then its hint, is from memory; check on a device with VoiceOver.

Written on branch `design-meals-parts` for the Meals parts, from memory:

1. `Segmented.swift`, `WSIESegmentLayout` — a segment's one-line width
   read as `sizeThatFits(.unspecified)` through its
   `.frame(maxWidth: .infinity, minHeight:)`, and a `ForEach` over
   `Array(options.enumerated())` with `id: \.offset` as the layout's
   subviews. That the unspecified proposal gives the label's one-line
   width is from memory; gallery-meals shows whether a row label wraps.
2. `Segmented.swift`, `WSIESegment.body` — `.accessibilityAddTraits` with
   `.isSelected` or `[]`, and `.accessibilityValue(Text(_:))`, on a
   `Button`. That `.accessibilityIdentifier` on the group made by
   `.accessibilityElement(children: .contain)` does not replace the
   segments' own is from memory; `TourChecks.mealsParts` counts
   each segment id. What VoiceOver says ("Saved, 1 of 2, selected,
   button" or another order) waits for a device with VoiceOver.
3. `Buttons.swift`, `WSIEIconMenu.body` — `Menu(content:label:)` with
   `.menuStyle(.button)` and `.buttonStyle(WSIEPressStyle(.secondary))`.
   That the button style draws the menu's label is from memory; if the
   label shows no outline on gallery-meals, draw the secondary surface
   around the label in the view instead. Also from memory: that
   `wsieForcePressed` reaches the label, so the pressed copy sinks. The
   gallery's items use `Button(_:role:action:)` with `.destructive`.
4. `UITests/TourRegistry.swift`, `TourChecks.mealsParts` —
   `isSelected` on an `XCUIElementSnapshot`, and a `for` loop that takes
   labeled tuples apart by position. That a `Menu` reads as a
   `.button` element with its label is from memory; the tour shows it.
5. `Places.swift`, `WSIEPlaceRow.body` — the `@MainActor` action of
   `WSIEDirectionsAction` called from a closure passed to
   `WSIEIconButton`'s `() -> Void` action. That the closure takes the
   view's main-actor isolation, so the call needs no `await`, is from
   memory.
6. `PressStyle.swift`, `WSIEForcedPressHint` — `.accessibilityHint` set
   on a button style's label reaching the button's element is from
   memory; gallery pressed copies show it. `Segmented.swift`,
   `WSIESegmentedControl` — `@Environment(\.displayScale)`.

Not compile risks, but unproven until a run shows them (PR 40):

- `scripts/gen_tokens.py`, `edge_pairs` — an edge whose colours already
  form a text pair gets no UI row of its own; its use is listed on the
  text pair's row, since text's 4.5:1 is stricter than 3:1. Proven when a
  screenshots run's contrast audit finds no edge the report dropped.

Compiled on Apple in CI run 49452727961 (4fc7710), then with entries 8
to 10 and the code changed after it (`WSIEStateAction`'s `identifier:`,
`wsieIdentifier(_:)` in `States.swift` and its calls, `words(_:)`) in CI
run 49464321010 and screenshots run 49464321026 (ace8368). Of what the entries name, that run's tour
failed only entry 2's element type, now fixed (it passed the one-shot
chip, the last open part of an old entry 8, which went); what they say
about VoiceOver waits for a device. `DesignLogicTests` did not build at
4fc7710, because `#expect` holds its subject immutable and the test called
the mutating `WSIERevealOnce.owed` inside it. Fixed, but at ace8368 the
app tests failed first (`AttestRegistrationTests` timed out), so the
WSIEKit test step did not run; `DesignLogicTests` waits for the next
macOS run.

Before this branch: none. Screenshots run 49211540598 ran the stall capture's last three:
the simulator log's filter (34,572 and 77,114 lines in large-dark and
small-ax3 2-of-2, all from runningboardd, SpringBoard, launchd_sim and
backboardd), and the `sysctl` and `ps` calls
behind the per-state host line (load, free memory and five busiest
processes in every tour log). Screenshots run 49211831478 compiled
`getloadavg` in the UI test target, and all 995 `calls.tsv` rows in its
four tour artifacts have a load (23 to 729).

### Screenshot load fixes: not yet run on a runner

Every command here is from other projects' pull requests and scripts, not
Apple's documentation. Delete each line once a screenshots run's records
show it worked.

- `quiet_sim.py`: `simctl spawn <udid> launchctl disable system/<label>`,
  then `bootout system/<label>` (one project's code on iOS 27.0; another
  used `user/<uid>/` for apsd). The read-back shows which domain works:
  a wrong one leaves every service running or not disabled.
- `quiet_sim.py`: bootout's exit status 3 for a service that is not
  loaded, and `launchctl print-disabled system` printing
  `"<label>" => disabled` (or `=> true`).
- `stall_capture.py`: `/usr/bin/log show --last <n>s --style compact
  --info --predicate 'process IN {"CoreSimulatorService", "simdiskimaged"}'`
  on the host (another project used `--start` and `==` with `OR`), and the
  shutdown lines it greps for.
- `stall_capture.py`: `simctl list devices -j` giving each device a
  `state` ("Booted", "Shutdown").
- `screenshots.yml`, "Quiet the simulator": `continue-on-error: true`
  letting the tour run after the step fails or reaches its
  `timeout-minutes`. GitHub's documentation does not say so for a step
  timeout; quiet_sim.worst() keeps the script under the limit either way.
- `screenshots.yml`: the step-level `if: ${{ env.QUIET_SIM == 'on' }}`
  reading the job's `env`, and `SIM_BOOTED_AT` written to `GITHUB_ENV` in
  the boot step reaching `run_tour.sh` and `watch_tour.py`. The quiet
  step's record and a since-boot host log in a stall's records show both.

### Runtime checks the compiler will not make

1. `Motion.swift:13` — `WSIEReduceMotion` holds an `@Environment` inside a
   `DynamicProperty`. The reveal page draws both timelines from data, so
   the tour does not prove that the wrapper reads a live value; a run
   with Reduce Motion on would.
2. `Motion.swift:108,148,266` — `withoutWSIEAnimation`,
   `WSIEContentTransitionModifier` and `WSIEFadeTransition` compile, but no
   view uses them yet; a feature screen that uses them is the runtime proof.
3. **Line height.** `lineSpacing` comes from each font's `hhea` metrics.
   If text looks too loose or tight in the tour, compare one paragraph
   against `design/directions/a/`.
4. **Tracking and line spacing are fixed points** and do not scale with
   Dynamic Type. The largest is 1 pt. Every element the textClipped audit
   flagged in run 48723806209 has nonzero tracking, though none is
   clipped in the PNGs (TourAudit/AuditPolicy.swift, textClipped reason).
5. **Glyph SVGs.** Asset-catalog SVG import with "Preserve Vector Data"
   may not support group `opacity`. If a glyph renders wrong on the
   gallery glyph page, bake opacity into fills in `design/glyphs/`.
6. **Bold Text.** `WSIEBoldText` (`Typography.swift:86`) swaps each face
   one step heavier when `legibilityWeight == .bold`, on the belief that
   `Font.custom` does not follow Bold Text by itself. Check one tour run
   with Bold Text on; if the text doubles in weight, remove the swap.

### Yelp images fetched at build time (branch `design-gaps`)

1. `project.yml`, `options.preGenCommand` — written from memory. CI run
   49211831555 printed "Yelp assets: 12 image sets" in the macos job, so
   XcodeGen runs it. Not yet seen: that a failing command (exit 1) stops
   `xcodegen generate`. If it goes on after a failure,
   `yelpImageIsInTheBundle` still fails the run; if a run shows that,
   move the call into a workflow step in each of ci.yml, screenshots.yml
   and testflight.yml before `xcodegen generate`.

The same runs (49211831555 and screenshots 49211831478) settled the
rest: the asset catalog's JSON (no actool warning; the dark logo on the
dark place pages), the stars' number format, `UIImage(named:in:with:)`
(`yelpImageIsInTheBundle`, 12 cases), the logo `Link` (the tour's
`yelpLogosAreLinks` check, now part of `yelpAttribution`), `actions/cache` (restored on its key), and
the dish art map (`DishArtMapTests` passed on macOS).

## 5. WSIEData (branch `data-layer`)

1. `Sources/WSIEData/UserText.swift`, `TextHoldsNull` — the store refuses
   text holding U+0000, on the belief that GRDB, like the stand-in, binds
   and reads text as a C string and so cuts it at U+0000. With the check
   removed the stand-in stores `"pea\u{0}nuts"` as `"pea"`. Not checked
   against GRDB's source. The refusal is safe either way; if GRDB keeps
   U+0000, the check can go. Owner: the data-layer owner. Delete this
   entry once someone reads GRDB's `String` binding or a test on Apple
   shows it. Preset ids do not lean on it: `RestrictionRepository.save`
   accepts only catalogue-id text (`TextShape.isCatalogueId`).

Every other GRDB call, the raw SQL, the Foundation calls and the
`PlaceRef` and `SessionMode` code compiled against real GRDB 7.11.1, and the
WSIEData tests passed on the iOS 27.2 simulator (Xcode 27.2): 73 in run
48668009366, 86 in run 48677351194, 97 in run 49149475897, 112 in run
49173049821. The second run also compiled `Database.totalChangesCount` and
the `#filePath` read of `shipped-migrations`; the third ran
`UserTextTests`, so typed text (a leading U+FEFF, decomposed accents,
mathematical bold capitals) comes back from a file through real GRDB
scalar for scalar; the fourth compiled the BLOB code (`Data` arguments,
`Data.fetchOne`, a `Row` subscript to `Data`). No GRDB call behaved
differently from the Windows stand-in. The macOS job on 1c19013
(PR 52) built the `data-history-as-of-start` and `data-fault-hook`
batches: `SessionSnapshotRepository.load`'s typed `Row` reads,
`DecideModel.show(_:canUndo:)`, and `StoreFaults` with its tests. Not known: whether GRDB on Apple
binds an empty `Data` as NULL or as a zero-length BLOB (the stand-in does
the latter). Nothing relies on it: the snapshot table refuses both NULL
and `X''`, the queue repository never sends empty bytes (it deletes the
row), and both CHECKs are tested by raw SQL.

## 6. App shell (phase 8, branch `app-shell`)

Runs 49196268279, 49223989874 and 49227346599 built the app,
`WSIEFeatures` and every test target, and ran them all:
`DataTelemetryQueueStore`, the async delete, `InstallBound`,
`AttestRegistration`, the cancel checks in `TelemetryClient` and
`AppAttestClient`, their tests, and the attest order test in
`AppTests/AppEnvironmentTests.swift`. Paths under `Shell/` and the
area folders are in `Packages/WSIEKit/Sources/WSIEFeatures/`. Owner: app
shell. Delete each entry once the `macos` job builds it (or, for
run-time entries, once the named check passes).

CI run 49272234234 (fbd31e0) built and ran the install-bound batch: the
`SecItemDelete` clear in `KeychainAttestStateStore`, the `InstallTag`
SHA-256 hex, and the app tests' own store folder and pool turns. CI run
49298595437 (f49ab16) built and ran the follow-up: `AttestStateSlot`,
the `live(storeURL:attestor:readInstallID:)` seams, the stub's
`DCError(.invalidKey)`, and every new test, `LaunchTests` included.

CI run 49476728460 (41b450c, branch `services-place-lookup-live`) built
its entries on macOS: the `Wait` and `StepLog.reached` helpers, the
`Gate` tests' `defer`, the `settleTurns` loops, the labeled-tuple
typealias in `RestaurantProvider.swift` and the `FixtureProvider` init
and tests.

That tree holds the phase 9 seams (9ce3db0: the data-sharing switch,
Nearby's events and slot), so the same run built them too: the switch's
`Task` line in `Shell/AppShell.swift`, `AppRouter.nearby`'s `didSet`,
`NearbySlot` and `NearbySaved`, `NearbyArea.cover(...save:)`,
`SessionSnapshotRepository.saveNearby` and their tests. The macOS job on
1c19013 (PR 52) built what changed in them since: the history mark on
`saveNearby` and `loadNearby`, and `AppShellTests.storedTelemetry`. Their
entries are gone.

Compile time, the haptics host, the install epoch and the data-sharing
marker (app spec 2.1, "The data-sharing switch"; 2.5, "Epoch"; 3.2,
"Haptics"), branch `shell/haptics-host`, not yet built on Apple:

1. `Shell/AppShell.swift`, `AppShell.haptics` — a `let` of `WSIEHaptics`
   (a WSIEDesign `@Observable` class) on the `@Observable` shell, made in
   the init from `playsHaptics: Bool = false`; `import WSIEDesign`.
2. `Shell/AppShell.swift`, `AppShell.init(...readEpoch:sharingOff:playsHaptics:)`
   — a default `@escaping (DataStore) throws ->
   SessionSnapshotRepository.Epoch` closure argument, handed to
   `SnapshotEpochs` before every stored property is set;
   `SnapshotEpochReader`, a typealias of a `@MainActor () throws ->`
   function type; `SnapshotEpochs.reader(on:)`, `_ = try?` on a throwing
   call, then a `[weak self]` closure that captures a `DataStore`, throws
   a WSIEData error case and calls a `private` method;
   `SnapshotEpochs.epoch(_:)`, `if let cached` shorthand on a stored
   property; a `private` class as the type of an `@ObservationIgnored
   private let`.
3. `Shell/RootScene.swift`, `RootScene.body` — `Group { if … else … }`
   with `.wsieHaptics(shell.haptics)` on it.
4. `Decide/DecideArea.swift`, `DecideArea.makeModel(deps:router:events:readEpoch:)`,
   and `Decide/DecideModel.swift`, `DecideModel.readEpoch` and
   `DecideModel.init(deps:router:events:readEpoch:state:)` — an
   `@escaping` parameter of the shell's typealias, kept in a `let`.
5. `Tests/WSIEFeaturesTests/Shell/AppShellTests.swift`,
   `onlyTheLiveShellPlaysHaptics` (the public convenience init from a
   test), `aFailedEpochReadIsTriedAgainAndThenKept` (a throwing
   `readEpoch` closure that appends to a `@MainActor` log; a `@MainActor`
   reader called inside `#expect`),
   `aReaderFromBeforeAWipeNeverYieldsTheNewEpoch` (`@Test(arguments:)`; a
   rebuild closure that reads the test's argument and a log;
   `#expect(throws: SessionSnapshotRepository.SaveError.staleEpoch)`
   around a `@MainActor` closure call; the internal `retryRebuild()`) and
   the reader check in `aWipeThatThrowsRemovesNothingAndSaysSo`;
   `import WSIEDesign` for `tick` and `.answerPicked`.
6. `Shell/SharingOffMarker.swift`, `SharingOffMarker` — `import os` and a
   `static let` of `Logger` in a class under the package's default
   main-actor isolation; `UserDefaults` held as an optional `let` in a
   non-Sendable class; `bool(forKey:)`, `set(_:forKey:)`,
   `removeObject(forKey:)`; `log.notice` with a plain string; `public
   static let key`.
7. `Shell/AppShell.swift`, `AppShell.applyTelemetry(_:)` — `do { try … }
   catch { guard !on else { throw error }; … }` in an `async throws`
   method; `AppShell.retrySharingOff()`, a `public … async` method that
   sets `lastInLine` to a `Task<Void, Never>` and awaits `run.value`;
   `AppShell.writePendingOff()`, `(try? writeTelemetrySetting(…, false))
   != nil` on a `Void`-returning throwing closure; `AppShell.hooks`, the
   `telemetryEnabled:` closure `{ [weak self] in self?.telemetryEnabled()
   ?? false }`.
8. `Shell/FeatureDependencies.swift`, `ShellHooks.telemetryEnabled` — a
   third stored closure, `@MainActor () -> Bool`, in the memberwise init.
9. `App/AppEnvironment.swift`, `AppEnvironment.live(...sharingOff:)` —
   `SharingOffMarker(defaults: .standard)` from the app target (a public
   init of WSIEFeatures taking `UserDefaults`), and the extra
   `sharingOff` parameter through `init` and `installBound`;
   `AppEnvironment.didBecomeActive()` — `@discardableResult` on a
   `Task<Void, Never>` return; the private
   `AppEnvironment.retrySharingOff()`, a `[shell]` capture list in its
   `Task`.
10. `App/RootView.swift`, `RootView.body`, `.onChange(of: scenePhase)` —
    a `switch` over `ScenePhase` with `.background`, `.active` and
    `default`.
11. Tests: `AppShellTests.SettingWrites` (a `@MainActor` class with
    `init(log: StepLog = StepLog())`, a default argument of a main-actor
    class, whose method a closure passed as `write:` calls),
    `AppShellTests.makeShell(…marker:)`, the internal `SharingOffMarker()`
    and `set()` through `@testable`, and the `ShellHooks(...)` call in
    `aSecondConfirmDuringADeleteStartsNoSecondWipe` that passes
    `telemetryEnabled: hooks.telemetryEnabled`;
    `AppTests/AppEnvironmentTests.swift`, `newMarker(pending:)` (`try
    #require(UserDefaults(suiteName:))` in a static throwing func),
    `theMarkerKeepsEveryClientOffUntilTheStoreHoldsOff` (`await
    environment.didBecomeActive().value`; `DataStore.onDisk(url:)` opened
    on the file before the launch opens it), and the public
    `AppShell.telemetryEnabledForTests()` in `#if DEBUG`.
12. The Yelp switch in `App/AppEnvironment.swift` and
    `App/WhatShouldIEatApp.swift`, `NoAppAttest.clearingStoredKey()`,
    `HeldAttestor.priorities` (`Task.basePriority`),
    `RestaurantProvider.supportedRefinements` and
    `FixturePlaceLookup.asking(_:)` — Swift 6 compile. Windows only parses
    them. Removed once the `macos` job builds them.

Screenshots run 49243723279 (the first full tour, every state in all
four configurations) proved the two tour entries: every sheet and cover
state showed at launch, `settings-acknowledgements` and
`nearby-type-place` included, and with `.behindPresentation` on one
`.contain` container no unpresented state failed
`sufficientElementDescription`, each sheet or cover state found one
`tour.end`, and the clear-top check passed in every shard. CI run
49243723225 ran the "Release build has no gallery or fixtures" step to
success, so the Debug app's binary holds `FeatureFixtures` and the
Release search proves something.

Run time (open until the named check passes):

1. `project.yml` — the App Attest entitlement
   (`com.apple.developer.devicecheck.appattest-environment: production`)
   written by XcodeGen into `Config/WhatShouldIEat.entitlements`. The App
   ID needs the App Attest capability, or the TestFlight profile refuses
   the entitlement. Removed when a TestFlight run signs with it.
2. `Shell/AppRouter.swift:27-30`, `present(_:)` — closes the Nearby
   cover and sets the sheet in one update. SwiftUI may refuse a sheet presented
   while a full-screen cover is still going away, and log "Attempt to
   present … which is already presenting". Watch: on a device, open
   Nearby, then a sheet from it, and check the sheet shows. Removed once
   that pass shows the sheet, or once the tour has a state that presents a
   sheet from the open cover.
3. (Removed: the `HostedTests.areLoaded` bundle check passed both its
   checks in CI run 49298595437,
   `AppEnvironmentTests.theDefaultStoreRefusesToOpenUnderTests` and
   `LaunchTests.testAppLaunchesToDecideHome`.)
4. `App/AppEnvironment.swift`, `afterFirstFrame()`, and
   `App/RootView.swift`, the `.active` case — the two calls that start
   `AppShell.retrySharingOff()`. No test drives either:
   `afterFirstFrame` also starts the attest and flush, and the scene
   phase comes only from a real scene. Watch: on a device, with the
   marker set by hand in a debug build, launch, and come back from the
   background; the log shows "marker cleared" each time it was set.
   Removed once a hosted test drives `afterFirstFrame` or that pass is
   done.
5. `fastlane/Fastfile`, the `sh` call to
   `scripts/ci/check_archive_switch.py` — written from memory of fastlane
   (`sh` with separate arguments, `SharedValues::XCODEBUILD_ARCHIVE`).
   Removed once the first `beta` run passes it.

## 7. Nearby (branch `feature-nearby`)

Not built on Apple yet. Paths are under
`Packages/WSIEKit/Sources/WSIEFeatures/Nearby/` unless named. Owner:
branch B (Nearby). Delete each entry once the `macos` job builds it (or,
for run-time entries, once the named check passes).

Compile:

1. `NearbyResults.swift`, `NearbyMap` — MapKit for SwiftUI:
   `Map(position:content:)` with a `MapContentBuilder` `ForEach` over
   `Identifiable` pins; `Annotation(_:coordinate:content:)` with a
   `String` title (the `StringProtocol` overload);
   `.annotationTitles(.hidden)` on the annotation;
   `.mapStyle(.standard(pointsOfInterest: .excludingAll))`;
   `MapCameraPosition.automatic`; `CLLocationCoordinate2D(latitude:longitude:)`
   through `import MapKit`. All written from memory, fairly sure.
   `NearbyMapPin` is `nonisolated` so its `Identifiable` conformance is
   not main-actor (see 14).
2. `NearbyResults.swift`, `NearbyYelpLine` —
   `.environment(\.openURL, OpenURLAction { _ in … return .systemAction })`
   around `WSIEYelpAttribution`, whose handler calls the main-actor
   `NearbyModel.providerLinkOpened(_:)` with no `Task`. Apple documents
   the init as `@MainActor @preconcurrency` with a handler that is not
   `@Sendable`, so the closure takes the view's isolation. `attribution`
   returns from an `if let …, let … { } else { }` expression.
3. `NearbyResults.swift`, `NearbyResultsCard` — `ForEach(Array(rows.enumerated()), id: \.element.id)`;
   `if case let .refine(refinement) = kind, …` in `tap(_:)`.
4. `NearbyStates.swift`, `NearbyStateScreen` —
   `UIApplication.openSettingsURLString` (with `import UIKit`) and
   `@Environment(\.openURL)` called as a function; nested enum patterns
   such as `.shown(.empty)` and `.shown(.locationNeeded(.denied))` in one
   `switch`; `case let .shown(.locationNeeded(need)) where …` in a
   `switch` expression (now in `NearbyPlaceForm.problem`);
   `if case … { true } else { false }` as a computed
   property's single expression (`isDenied`, `symbol`); the
   `private extension View` `nearbyPageMargins()`.
5. `NearbyStates.swift`, `NearbyPlaceForm` (in the sheet and on the denied
   screen) — `@Bindable var model` and
   `$model.typedText` into `WSIETextField(_:text:prompt:id:message:submitLabel:onSubmit:)`,
   with `.problem(_:)` as a `WSIEFieldMessage?` built in `Optional.map`;
   `submitLabel: .search`.
6. `NearbyArea.swift`, `NearbyCover` — `.presentationDetents([.medium, .large])`
   inside the sheet; `.onChange(of:initial:_:)` with the two-value
   closure on an optional `String`; `@Environment(\.scenePhase)` and
   `.onChange(of: scenePhase)` comparing with `.active`.
7. `NearbyModel.swift`, `run(_:focus:)` — `withTaskCancellationHandler`
   with an `async` operation awaiting `task.value` and a `Task` captured
   in `onCancel` (needs the `Task` to be `Sendable`, which it is);
   `let previous: NearbyState? = switch phase { … }`. `show(_:focus:started:)`:
   `let typedPlaceProblem = if case let … { … } else { false }`.
   `errorKey(of:)`: `case let .searching(previous: previous?)` and
   `case .searching(previous: nil), .asking` in one `switch`.
8. `NearbyFixtures.swift`, `longNamePlaces` — `enumerated().compactMap`
   with a `(index, entry) -> Place?` closure over labelled tuples.
9. `Tests/WSIEFeaturesTests/Nearby/` — `#expect(await …)` and
   `#expect(try …)`; `try #require` inside the static helper `make`;
   `yelpIsAsked`, whose `@Sendable` closure reads `FixtureProvider.queries`
   through `Wait.until`.
10. `NearbyResults.swift`, `NearbyPlaceRow` —
    `WSIEDirectionsAction(label:action:)` given the view's method
    `directions` as its `@MainActor () -> Void`.
11. `NearbyModelTests.swift`, `refuse` and `allow` — `store.database.write`
    (internal to WSIEData, reached through `@testable import WSIEData`)
    and `db.execute(sql:)` on GRDB's `Database` with no `import GRDB`:
    the test target lists no GRDB dependency. If GRDB's members are not
    visible, add the import. No store API or fake makes a `saved_meal`
    insert or delete throw, so the raw SQL stays until the data layer
    offers one; branch B asked the lead for it.
12. `NearbySaved.swift` — a `nonisolated struct` with synthesized
    `Codable` reading `PlaceFilters.default` and building `OriginRequest`
    from WSIEServices.
13. `NearbyModel.swift` — the stored `@MainActor (NearbySaved) -> Void`
    closure under `@ObservationIgnored private let`.
14. Every `Identifiable` type in WSIEFeatures is `nonisolated`
    (`NearbyMapPin`; the chips are WSIEDesign's `WSIEChipItem`): the
    package has no `InferIsolatedConformances`, so a main-actor type's
    `Identifiable` conformance fails. Branch B asked the lead for a design
    lint rule that fails on one that is not; until it exists, this entry
    is the only guard.
15. `NearbyCopy.swift`, `meta(_:locale:)` — LESS SURE, from memory:
    `Measurement<UnitLength>.formatted(.measurement(width:usage: .road).locale(_:))`
    with `.abbreviated` and `.wide`.
16. `NearbyModelTests.swift` — `SettableLocation`, an `actor` that
    conforms to `LocationProviding` (all `async` requirements);
    `currentLocation()` as a `switch` expression with `throw` branches;
    `make` rebuilding `FeatureDependencies` through its public `init` from
    the fixture's internal fields (`@testable`), with
    `RestaurantSearchCoordinator(providers:location:geocoder:reachability:cache:activity:)`.
17. `Sources/WSIEServices/Places/PlaceFilters.swift`,
    `PlaceFilters.without(_:)` (public;
    `SearchLadderTests.withoutTakesOffOneRefinementAlone`).
18. `NearbyModel.swift` — `nonisolated extension NearbyRequest` (a
    WSIEServices type) with `toggling(_:current:)`;
    `NearbyChipKind.all` built as `PlaceRefinement.allCases.map(Self.refine)`
    (a case with a payload used as a function); `switch` cases such as
    `case .refine(.closer)` on a nested payload; `init?(id:)` assigning
    `self` in a `nonisolated enum`.
19. Calls into WSIEDesign from Nearby:
    `WSIEStateView(title:message:symbol:chips:onChip:primary:secondary:tags:)`
    called with `message` left out, which needs its default of nil, and
    `tags` as a labelled closure; the generic `WSIEStateView<Tags>` and its
    `where Tags == EmptyView` init (`States.swift`), which every caller
    with no tags must resolve to
    (`NearbyStates.swift`, `NearbyStateScreen`), `WSIEIcon.offline`,
    `WSIEChipItem(id:title:isSelected:)` (`NearbyModel.chips(for:)`), and
    `WSIETag(_:notApplied:)` and
    `WSIERemovableTag(_:notApplied:accessibilityLabel:action:)` with a
    trailing closure and an identifier after it (`NearbyResults.swift`,
    `NearbyTags`).
20. `NearbyStates.swift` — `case let .asking(need), let .shown(.locationNeeded(need)):`
    binding one name in two patterns; `NearbyPlaceForm` with
    `@Bindable var model` built from a plain `NearbyModel` in
    `NearbyStateScreen`; `.accessibilityIdentifier` on
    `WSIEPlaceRowSkeleton` (an element that ignores its children).
    `NearbyResults.swift` — `.accessibilityElement(children: .contain)`
    with an identifier on the card, and `ForEach(Array(tags.enumerated()), id: \.offset)`
    with an `if let` inside `WSIEFlowLayout(…, alignment: .center)`.
    `NearbyCopy.tags(_:restrictions:)` takes
    DishCatalogue's `Restriction` (new `import DishCatalogue` in
    `NearbyCopy.swift`, `NearbyResults.swift` and `NearbyCopyTests.swift`).
    `NearbyCopyTests.everyDietWordFindsItsLabel` — a trailing closure
    inside `try #require(...)`.

Run time (open until the named check passes):

1. `NearbyMap` — the map's own elements (the legal link, the Maps logo)
   in the accessibility audit and the clear-top check on `nearby-yelp`.
   The map stays inside the safe area (`WSIEMapCardShell` adds no
   `ignoresSafeArea`). Removed when the screenshot tour passes every
   Nearby state.
2. `NearbyYelpLine` — the `openURL` override on the whole attribution
   sends `place_opened` and still opens the page (`.systemAction`). Watch on a device: tap the
   Yelp logo, Yelp opens. Removed after that pass.
3. `TourChecks.nearbyYelpLine` (`UITests/Areas/NearbyTour.swift`) —
   expects one element each with `TourID.yelpStars`, `yelpReviewCount` and
   `yelpLogo` per place row, and the logo to read as `.link`. Removed when `nearby-yelp`
   and `nearby-long-names` pass it.
4. `WSIERemovableTag` (`Chips.swift`) — a `Button` with both an
   `accessibilityLabel` and an `accessibilityValue`, expected to read as one
   `.button` with that label and value, and to pass the hit region audit on
   gallery-chips and `nearby-refined`. Removed when both pass, the second
   with `TourChecks.nearbyRefinementTags`. The same check expects a plain
   removable tag to read an empty value (`nearby-apple-refined`,
   `nearby-empty-refined`).
5. `NearbyMap` — the camera is `.automatic` and is set to `.automatic`
   again when the pins change. Check on a device or simulator that a
   refinement or Another place frames the new pins; if it stays on the
   old ones, set a region built from the pins. Removed after that pass.
6. `NearbyResultsCard` — the ready id now sits on the card container
   (`nearby.results`, or `nearby.searching` while a refinement runs), and
   `nearby.searching` on the loading screen's skeleton. Check the tour
   finds them on `nearby-yelp`, `nearby-refined` and `nearby-loading`, and
   that the clear-top check accepts a card with no title line. Removed
   when the tour passes every Nearby state.
