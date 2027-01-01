# Compile risk — things written from memory

This repo is authored on Windows with no Xcode. Every SDK call, manifest
API or build setting written from memory gets an entry here: the file and
the symbol, which do not go stale as lines move. Do not cite line numbers;
older entries that do lose them when next edited.
Delete an entry once CI's macOS build compiles or runs the code it names;
the same call compiling elsewhere does not remove it. The features
typecheck proves nothing here: its Apple modules are stand-ins written
from memory (`docs/app-spec.md`, 7.4). Work top to bottom when a run
fails; fix every error from one run in one commit.

## 0. Get it building

```sh
xcodegen generate
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig
```

Fix errors package-first, in dependency order: StrictJSON → DishCatalogue →
DishEngine → WSIEData → WSIEServices → WSIEDesign → WSIEFeatures → app target → tests.
CI uploads a `diagnostics` artifact on every macOS run
(`gh run download <id> -n diagnostics`): xcresult build and test summaries
plus the raw xcodebuild logs.

## Runner and Xcode

`.github/macos.env` is the one place that picks the macOS runner and Xcode
for every workflow: `MACOS_RUNNER=xcode-27`, `XCODE_VERSION=27.2` (exact).
`macos-target.yml` reads the runner label for `ci.yml`, `screenshots.yml`,
`store-shots.yml` and `testflight.yml`;
`scripts/ci/select-xcode.sh` reads the Xcode values on the runner. The
deployment target stays iOS 26.0.

The fallback (`macos-26` + newest Xcode 26.x, at least 26.4), its owner and
the condition for switching are written in `.github/macos.env`. That path
ran green in run 48609165407 (Xcode 26.6). A queued `xcode-27` job that gets
no runner is cancelled by GitHub after 15 to 50 minutes ("not acquired by
Runner of type hosted"; the times seen are in `docs/app-spec.md`, 7.1), so
macOS jobs take turns (`MACOS_PARALLEL` in `.github/macos.env`), and
`macos-retry.yml` reruns a `build`, `tour` or `macos` job lost that way
(`MACOS_ATTEMPTS`, same file); rerun a `beta` or `shots` job once by hand before
switching.

The runner-wait rule (`docs/app-spec.md`, 7.1) first ran on GitHub in runs
52620985856 (screenshots) and 52620985871 (CI), in observe mode: the workflow
starts, reads the jobs with a read-only token and ends by itself. What the
two showed of the jobs API, and what is still open, is listed there. Also
still unproven:

1. `runner-wait.yml` `watch`: that `continue-on-error` inside a called
   workflow keeps the calling run's result unchanged when the job fails or
   times out. In observe mode the script exits 0, so only a failed checkout
   or a lost Linux runner would test it. Both first watchers passed.
2. `runner_wait.py` `finished()`: that `vouch`, `contact-sheet` and
   `tour-complete` are not listed as ended while a Mac job can still follow.
   If they are, the watcher stops early. It did not in the two runs above,
   while `macos` waited and ran and while `build` waited. No watcher has
   seen the tour's legs yet.
3. With the switch on: that the marker outlives the cancel, that a job which
   waits after the cancel ends as `cancelled`, and that a rerun of the
   failed jobs starts it again.
4. `retry_macos.py` `read_marks()`: that the artifacts of earlier attempts
   stay listed after a rerun. If not, the limit of 8 never applies, only the
   total of 11 attempts does, and stopped attempts count against
   `MACOS_ATTEMPTS`: after two of them, a job lost in attempt 3 is not rerun.
5. `retry_macos.py` `stoppable_jobs()`: how the API reports a cancelled
   `continue-on-error` job of a called workflow, and whether the run then
   ends as `cancelled`. The rerun needs both to say `cancelled`.
6. A pull request from a fork with the switch on: its token is normally
   read-only, so the cancel should fail and the run go on.

## Proven by CI

The scaffold's manifest (`.iOS(.v26)`, `.defaultIsolation(MainActor.self)`,
`swiftLanguageModes`, executables in the `WSIEKit-Package` scheme), GRDB
7.11.1, the app-hosted Swift Testing bundle, the UI launch test, the
privacy-manifest check, Xcode selection, simulator discovery and
`xcresulttool` first ran green in run 48609165407 (`macos-26`, Xcode 26.6)
and on `xcode-27` in run 48617825932 (Xcode 27.2 build 27B52, iPhone 18 Pro
on iOS 27.2, no Swift warnings). No open entries there.

## 1. TestFlight path (not run yet; signing secrets are not set)

1. `project.yml`, target `WhatShouldIEat` — `PROVISIONING_PROFILE_SPECIFIER: match AppStore
   com.immform.whatshouldieat` (Release only) must match the profile name
   match mints.
2. `fastlane/Fastfile`, lane `beta` — `build_app` export mapping via
   `ENV["sigh_<bundle id>_appstore_profile-name"]`.
3. `fastlane/Fastfile`, lane `beta` — match is read-only unless `MATCH_CREATE_PROFILE` is
   `"true"` (`testflight.yml`, step "Build and upload to TestFlight", from
   the `create_profile` input). The
   first run needs `create_profile=true`.
4. `testflight.yml`, step "Write Secrets.xcconfig" — the `://` → `:/$()/` escape; confirm the value
   that lands in `Bundle.main` under `SupabaseURL` (`App/Info.plist`).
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

The `macos` job of PR 66 (Xcode 27.2, iOS 27.2) built the blind-review
fixes and the place lookup by id, and all 260 WSIEServices tests passed.
Their compile entries are gone; what they do at run time is below.

Open (compiled, but a build cannot show it):

- `Places/ApplePlaceLookup.swift`, `MKMapItem.Identifier(rawValue:)` —
  whether it can fail is not known. The result is typed optional, so the
  line compiles either way. Removed once Apple's documentation or the SDK
  interface shows it.

Open (run-time only; CI cannot prove them):

1. The location prompt. `App/Info.plist` holds
   `NSLocationWhenInUseUsageDescription`. Without it,
   `Location/CoreLocationService.swift`, `requestAuthorization()`, waits
   for ever: the system shows no prompt and sends no callback. No timeout
   is added on purpose — a person may take any time on the prompt, so no
   small value is safe. The tour uses a fake location, so it never shows
   the prompt. Owner: app shell. Removed when a device pass shows the
   prompt with that text.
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
and on Linux (`swift:6.2` in Docker). The `macos` job of PR 66 built them
in Xcode and passed their tests in the iOS simulator: the `#if os(macOS)`
manifest gate gave the full target graph, `ShippingTests` read the source
tree and the resource bundle, `@_spi(Simulation)` built for `WSIESim`, and
the app loaded the bundled catalogue at launch (`LaunchTests`). No open
entries here.

## 4. WSIEDesign, the gallery and the screenshot tour (Phase 6)

All of it has compiled and run in CI (last: screenshots run 49052112064,
whose tour showed `WSIEScrollPage`'s status-bar backdrop: no text under the
clock on any scrolled page, in all four configurations, and the heading
still at the clear top); git history names the run that proved each part.

### Foundation-only targets on Apple

On Apple platforms Foundation gives `CGRect` without CoreGraphics'
additions; Windows and Linux Foundation have them, so code that uses one
builds locally and fails on macOS. Four have bitten. The design lint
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
- `==` on `CGRect` (CI run 49000989862). Linted for CGRect, CGPoint and
  CGSize on a name declared as one, on its `origin` or `size`, and on a
  value written out (`CGRect.zero`, `CGPoint(…)`). Not linted: a name the
  file also writes with another type or value, or binds with `in`. An
  argument label before any other capitalized type
  (`make(frame: Self.start)`) counts as another type, so it turns this
  check off for that name in the whole file; outside `TourAudit` only the
  Mac build covers that. A comparison with nil passes. Compare
  fields, as `AuditLedgerTests.same` does.
- A synthesized `Equatable`, `Hashable` or `Comparable` on a struct or
  enum that stores one of the three (CI run 52196109871, `TourRow` and
  `TourRow.Item`). Linted, with a declared optional or array type, an
  associated value and a conformance on an extension in the same file.
  Drop the conformance when nothing compares the type, as `TourRow` does,
  or write `==` (and `hash(into:)`) over the fields.

The features typecheck (`docs/app-spec.md`, 7.4) also builds `TourAudit`
and its tests, the only Foundation-only code that uses these types, on
stand-ins that have none of CoreGraphics' additions. There the compiler
finds each fault above, and what the lint misses below, except an `init`
that takes `Double` values. It also refuses `CGRect()` and `CGRect.zero`,
which no macOS run has settled.

Not covered: a typealias of CGRect, an array element (`rects[0].width`),
a property chain (`screen.frame.width`), `.init(x:` where the type comes
from context (`rects.append(.init(x:`), a loop variable
(`for f in frames where f.isEmpty`), a closure parameter with no type
(`{ r in r.width }`), an array or a call's result compared with `==`,
`contains` on an array of rects, `[CGRect]()` as a stored property's
value, a conformance through a protocol of ours, a member on a call's
result (`CGRect(origin:size:).width`), and CoreGraphics' `CGPoint` and `CGSize`
`init(x: Double, …)` and `init(x: Int, …)`: text cannot tell their
arguments from CGFloat ones, so only the CGFloat form is known to build.
Whether `CGRect.zero` or `.null` alone build without CoreGraphics is not
known; only a member read on them, or an `==`, is flagged. `NSSet.intersects(_:)` is
flagged though it is not geometry. A miss outside `TourAudit` fails on
macOS CI, not on a phone.

### Compiled on Apple, with behavior still open

Written on branch `design-gaps` for PR 40, from memory:

1. (Removed: `WSIEAnnounce.post(_:)` in `Announce.swift` compiles; the
   `macos` job of PR 66 built it.)
2. `Chips.swift`, `WSIEChip.body` — `accessibilityAddTraits` given
   `WSIEChipState.traits(isOn:)`, with an `accessibilityValue(Text(_:))`.
   Screenshots run 49464321026 (iOS 27.2) settled the element type: XCUI
   reports the toggle chip as `.switch` (raw value 40), not `.toggle`
   (41), and the one-shot chip as `.button` with no value. So
   `TourChecks.toggleChips` (`UITests/TourRegistry.swift`) accepts either
   type and still checks the value "On" or "Off", and
   `DesignLogicTests`, `onlyAToggleChipCarriesTheToggleTrait`, checks the
   traits the chip adds. Not known (`WSIEChip`, the toggle branch): whether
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
5. `PressStyle.swift`, `WSIEForcedPressHint` — `.accessibilityHint` set
   on a button style's label reaching the button's element is from
   memory; gallery pressed copies show it.

Written on branch `audit-primary-rule` for the accepted-component audit rules, from
memory:

1. `Buttons.swift`, `WSIEPrimaryButton.body` — `.accessibilityIdentifier`
   after `.buttonStyle` on its `Button`. From memory: that the identifier
   lands on the XCUI button element the audit names, and that the outer
   `WSIEGalleryID.pressed` that `wsieGalleryPressed()` sets on the pressed
   copy (`GalleryPages.swift`, `WSIEGalleryButtonsPage`) replaces it or is
   replaced, either way a key apart from the plain copy's. Proven when
   the tour's element trees show the identifier on the button. Also from
   memory: that
   `NavigationTests.testEverySheetAndTheCoverOpenAndClose`, whose `tap`
   taps `TourID.Decide.havingThis` through `app.buttons[_:]`, finds the
   button by its prefixed identifier (`AuditPolicy.primaryID`).
   `ScreenshotTour.testTour`, writing `componentHits` to `components.txt`,
   is new code in the UI test target.
2. `Questions.swift`, `WSIEPlateButton.body` — `.accessibilityIdentifier`
   on the title `Text` inside the `Button`'s label. The tour's element
   trees show that `Text` as a `staticText` child of the button, with the
   button's whole frame and no identifier, and an identifier on the button
   does not reach it. From memory: that one set on the `Text` does reach
   that child; later trees show it on the button too. Proven when the first tour's
   `components.txt` counts plate title findings in all four
   configurations. If the id does not arrive, 'just tell me' fails
   gallery-buttons as a new contrast finding, since its baseline entry is
   gone. The rule is exact: a longer identifier on the title fails too.
3. `ScreenshotTour.testTour` — reads `AuditComponents.json` from the UI test
   bundle through `AuditTypes.bundled`, as it reads `AuditBaseline.json`
   and `AuditWaivers.json`; XcodeGen takes every file in UITests/. No new
   Apple call, but the UI test target compiles only on a Mac. Proven when a
   tour gets past its setup; a file that is not there fails every
   configuration at once.
4. `Diet.swift`, `WSIEDietNoticeRow.body` — `.accessibilityIdentifier` on
   the `Text` of a row with `.accessibilityElement(children: .combine)`.
   The probe's trees (run 52348402679) show the words as a `staticText`
   inside the row's own, both with the same label, and its findings name
   the inner one by its frame. From memory: that the identifier reaches the
   inner one, as it does in `WSIEPlateButton`, where the tree shows it on
   the outer button too; on both elements of a row it is still one key,
   since one frame holds the other. Proven when `components.txt`
   counts diet notice findings; if not, the finding fails as new and its
   line says what carries the identifier.

Written on branch `shell/top-bar-fit`, from memory:

11. `TopBar.swift`, `WSIETopBar` — the calls are `WSIEFlowLayout`'s,
   which compiles on Apple. From memory: that a `Button` given
   `ProposedViewSize(width: nil, height: nil)` answers with its label on one
   line, so the row gives way before a label wraps. gallery-buttons at
   small-ax3 shows it: `TourChecks.topBarLabelsStayOnOneLine` fails if not.
   CI run 51852070942 compiled these calls. The draft tour does not visit
   gallery-buttons; the full tour of the ready pull request does.

Written on branch `features/combined`, from memory:

12. `Chips.swift`, `WSIEChipLabelLayout` — the calls are
   `WSIESegmentLayout`'s and `WSIEFlowLayout`'s, but `place(at:anchor:proposal:)`
   takes `.center` here. From memory: that a label given
   `ProposedViewSize.unspecified` answers with its one-line height, so only
   a wrapped chip gets the inset. At small-ax3 `TourChecks.toggleChips` fails if a
   one-line chip gets it; the picture of gallery-chips shows the long chip's.

Compiles on Windows; what iOS draws is from memory:

- `Place.swift`, `priceText` — that a line never breaks at a word joiner
  (U+2060), and that it draws nothing and leaves the line's height alone,
  though the bundled font has no glyph for it. Proven when the second row
  of nearby-long-names at small-ax3 shows "$$" whole on one line, with no
  gap or box, and the third row's one-line meta ("$$$") is still 35 pt high.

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
the mutating `WSIERevealOnce.owed` inside it. Fixed: the `macos`
job of PR 66 built it, and all 69 WSIEDesign tests passed.

Before this branch: none. Screenshots run 49211540598 ran the stall capture's last three:
the simulator log's filter (34,572 and 77,114 lines in large-dark and
small-ax3 2-of-2, all from runningboardd, SpringBoard, launchd_sim and
backboardd), and the `sysctl` and `ps` calls
behind the per-state host line (load, free memory and five busiest
processes in every tour log). Screenshots run 49211831478 compiled
`getloadavg` in the UI test target, and all 995 `calls.tsv` rows in its
four tour artifacts have a load (23 to 729).

### Screenshot load fixes: not yet shown by a run's records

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
- `quiet_sim.py`, the second pass: `disable` and `bootout` finish for a
  service whose first call ran out of time. Only a Mac run shows this. The
  first line of `quiet-sim.txt`'s summary then ends "with a second pass for
  <n>" and counts 20 of 20, or names what is still missed; the "first pass:"
  lines above it name what the second pass was given.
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
- `screenshots.yml`: `SIM_BOOTED_AT` written to `GITHUB_ENV` in the boot
  step reaching `run_tour.sh` and `watch_tour.py`. A since-boot host log in
  a stall's records shows it. The quiet step's `if:` on the job's `env`
  works: the step ran in all four jobs of run 52017769074.

### One build for every tour job (`screenshots.yml`)

Run 52017769074 (2026-12-27, `gallery-index` in the four configurations)
closed the entries for the one `.xctestrun` file of the generic build and
for the unsigned products run on another runner from the tar, on both
iPhones. Delete each line below once a run shows it.

- "Build app and UI tests": the generic build holds the resources of every
  page for both iPhones. That run opened `gallery-index` alone; the first
  full tour's sheets show the rest.
- "Upload the products": `overwrite: true` replaces the artifact when
  `build` is rerun, and a rerun of only the failed tour jobs finds the
  `build-products` of the earlier attempt.
- `tour-complete` runs, and fails, when GitHub cancels the `build` job
  because no machine came. GitHub's documentation says `cancelled()` is
  true when the workflow was cancelled, and does not name this case.

### A record of a passed tour (`screenshots.yml`)

Delete each line once two runs on the same inputs show it. If one is wrong,
the tour runs when it could have been skipped, or `tour-complete` fails.

- `scripts/ci/tour_record.py`, `LEG`: GitHub names a matrix job that was
  skipped before it expands `tour`. The name of one that ran,
  `tour (<values>)`, is as `LEG` has it (`scripts/tests/fixtures/macos-runs.json`).
- "Look for an earlier tour": the base commit's two scripts run side by side
  from `RUNNER_TEMP`, and `HEAD^1` is the base with full history.
- `scripts/ci/tour_record.py`, `decide`: the file at `GITHUB_EVENT_PATH`
  has `pull_request.base.ref` and `repository.default_branch`. If not, no
  record is used.
- `build` skipped by its own `if:` skips every `tour` job, which has none,
  and `tour-complete` then reads `skipped` and the `vouched` output.
- `vouch`: `needs.tour-complete.result`, a name with a hyphen, reads as a
  property. If not, no run writes a record.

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
   move the call into a workflow step in each of ci.yml, screenshots.yml,
   store-shots.yml and testflight.yml before `xcodegen generate`.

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

The `macos` job of PR 56 built and ran the haptics host, the install
epoch, the data-sharing marker, the Yelp switch, the attest work's
priority, `NoAppAttest.init(clearing:)` with the `clearAttestKey` closure,
and their tests. Their entries are gone.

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
3. (Removed: the test host gets the scheme's `WSIE_HOSTED_TESTS` and a UI
   test's app does not. Both checks passed in the `macos` job of PR 56,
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
6. `scripts/gen_tokens.py`, `generate_launch_color` — the dark entry of
   `LaunchBackground.colorset`, `appearances` with `luminosity` and `dark`.
   Apple's asset catalog reference, which the rest of the file follows,
   does not show it. Removed once `AppTests/AppEnvironmentTests.swift`,
   `theLaunchScreenHasTheAppsBackground`, passes in the `macos` job. That
   test was written without a compiler; its
   `UIColor(named:in:compatibleWith:)` matches Apple's page.
7. `App/Info.plist`, `UILaunchScreen` with `UIColorName` — Apple documents
   the key, but no test sees the launch screen itself, and iOS may keep an
   old one after an update. Watch: on a device, delete the app, install it, and
   launch it in light and in dark; the screen before the first frame has
   the app's background. Removed once that pass shows both.

## 7. Decide (branch `feature-decide`)

A Mac run compiled an earlier head of this branch and ran its feature tests
(`docs/app-spec.md`, 5). Screenshots run 52423597773 compiled Decide
together with the other three areas on fe0287d and toured every state; no
full tour of the combined tree has passed yet. No one has checked the entries below against
either run, so every entry stays open. Paths are under `Packages/WSIEKit/Sources/WSIEFeatures/Decide/`.
Owner: branch A. Delete each entry once the `macos` job builds it, or, for
run-time entries, once the named check passes.

Compile:

1. Every call into `DishEngine` (`Session.choosing`, `Refinement(_:dishId:)`,
   `RefineResult`, `AskedQuestion.number`, `DishPick`, `NoDishes`), into
   `WSIEDesign` (`WSIEDishCard`, `WSIEAlternativeTile`, `WSIEChipRow`,
   `WSIEStateView`, `WSIEPinnedActionLayout`, `WSIEEitherOrQuestion`,
   `WSIEStackedQuestion`, `WSIEMultiChoiceQuestion`, `WSIESoFarRow`,
   `WSIEPlateButton`, `WSIERevealTimeline`, `wsieRevealSettled`,
   `WSIEDietCopy`) and into the data layer (`DataStore.startSession(timeZone:seed:)`
   returning `SessionInput` in `DecideModel.beginSession`,
   `DataStore.sessionInput(asOf:timeZone:seed:temperatureC:)` and
   `input.context.previousOpener = …` on a `var` in `DecideModel.replay`,
   `SessionSnapshot.mark` in `DecideModel.restore`,
   `SessionSnapshotRepository.save(_:epoch:mark:)` and
   `SaveError.endedSession` in `DecideModel.saveSnapshot`,
   `NearbyRoute(…historyMark:)` in `DecideModel.havingThis` and
   `restoredRoute(for:)`, `HistoryMark.RebuildError.readRuleChanged` in
   `DecideModel.replay`, the internal
   `HistoryMark(startedAt:lastEventId:startSeq:readRule:)` and
   `HistoryMark`'s internal fields in
   `aRelaunchUnderAChangedReadRuleStartsAtHome`, and
   `DataStore.contextNow` in the Decide tests)
   was read from the source on main, not compiled against it; so were
   `Engine.checkEntry(_:)` and `EntryCheck.recognised(term:)`
   (`DecideDiet.strictestAsking`).
2. `DecideRevealView.swift`, `TileSight` —
   `onScrollVisibilityChange(_:)` with its default threshold (iOS 18) inside
   `WSIEPinnedActionLayout`'s scroll view; `onGeometryChange(for:of:action:)`
   reading `frame(in: .global)`; the `wsiePinnedBarTop` environment value
   and `WSIEPinnedBar.isSeen(_:barTop:)`.
3. `DecideArea.swift`, `DecideRootView` — `onChange(of:)` with a
   closure that takes no arguments (iOS 17), four times; the last
   watches `model.isCovered`, a `Bool` the model computes from two
   `@Observable` router properties.
4. `DecideQuestionView.swift`, the multi-choice answer —
   `Binding(get:set:)` over a `@State` set.
5. `DecideModel.swift`, `LiveSession` — a file-private struct as the type
   of `DecideModel.live`, a `private` stored property of an `@Observable`
   class (the macro makes its storage and accessors at that access); its
   `private init(id:mark:session:)` called from its own methods and from
   its file-private `init(id:input:engine:)`; `Refined`, an enum nested in
   it, switched on in `DecideModel.refine`; `DecideModel.apply(_:to:)`
   called from it. `millisecondsSinceStart()` —
   `Measurement<UnitDuration>.converted(to: .milliseconds)`.
6. `DecideRevealView.swift`, `DecideRevealView.body` — `onChange(of:)`
   with a closure that takes no arguments, watching `model.isCovered`;
   `controls` — `wsieAnimation(_:value:)` with a
   `Set<Refinement.Kind>` as the value.
7. `DecideHomeView.swift`, `DecideFirstLaunchCard` —
   `accessibilityLabel(_:)` with a string literal on a `WSIETextButton`;
   `DecideQuestionView.swift`, `body` — `accessibilityLabel(_:)` with an
   interpolated string on the prompt's `Text`.
8. `Tests/WSIEFeaturesTests/Decide/DecideFailedWriteTests.swift`, every
   test — the data layer's fault hook (`StoreFaults.swift`, `package`
   access), read from its source:
   `DataStore.faults` (a `StoreFaults?`, set on in-memory stores),
   `arm(_:code:skip:repeats:)` with `.write` or `.read` and `code:
   .diskFull` or `.ioError`, `disarm()`, and `thrown` read as an `Int`. `aFailedStartStaysHomeAndSaysSo` —
   `@Test(arguments: [SessionMode.guided, .instant])` and a local
   closure over the `@MainActor` model.
9. `DecideRevealView.swift` — `WSIEHaptics.confirm(_:_:)`, an extension
   in WSIEFeatures on WSIEDesign's `@Observable` class.
   `DecideHomeView.swift` — `DecideFirstLaunchCard` reads
   `@Environment(WSIEHaptics.self)` as an optional, as `DecideHomeView`
   does.
10. `DecideRevealView.swift`, `TakesActsOnceSettled` — a
    `ViewModifier` applying `allowsHitTesting(_:)` and, on a `.contain`
    element, `accessibilityHidden(_:)`, each with a `Bool` the `@Observable`
    model computes (`takesActs`, `isSettled`), used through
    `.modifier(_:)` after `wsieRevealStep(_:)`, and on the top bar's
    Start over.
11. `DecideArea.swift`, `DecideRootView` — `@Environment(WSIEHaptics.self)`
    read as an optional; `model.rebuild()`'s discardable `Bool` dropped in the `restrictionsChanged` closure.
    `DecideArea.root(model:)` — `id(_:)` with an `ObjectIdentifier`;
    `DecideModelTests.theRootIsKeyedByItsModel` reads the view's type
    name with `type(of:)`, which shows it only if SwiftUI's `id(_:)`
    keeps the id's type in the view's.
    `DecideModel.init` — the static method `WSIEAnnounce.post` as the
    default for a `@MainActor (String) -> Void` parameter.
    `MealHistoryRepository.recordOnce` — a labelled tuple returned from
    the `database.write` closure.
    `DecideFixtures.decide` — the `nonisolated` functions `longestNames`
    and `withLeaveOffs` passed as an optional `(Catalogue) -> Catalogue`.
    `DecideModelTests.aRefineWithNoClosestDishAddsNoTile` — the pattern
    `.noStrictImprovement(closest: nil)` on a non-`Equatable`
    `DishPick?`.
12. `Tests/WSIEFeaturesTests/Decide/DecideHarness.swift`, `passes(_:_:_:)` —
    `@testable import DishEngine` for the internal `Engine.core`,
    `CatalogueIndex.indexById`, `HardFilter.init(_:core:)` and
    `HardFilter.allows(_:_:)`, read from the engine source on this branch;
    `findOneDish(_:)` also reads the internal `CatalogueIndex.isHeld`, and
    `restrictionsLeaving(_:_:)` the internal `CatalogueIndex.dishes`.
    `DecideRebuildTests.swift`, `dishesNoBetter(_:than:_:)` — the internal
    `StrictBetter.init(attribute:reference:lower:)`,
    `StrictBetter.passes(_:)`, `CatalogueIndex.attr(_:_:)` and
    `CatalogueIndex.config`.
13. `Sources/WSIEServices/Telemetry/TelemetryClient.swift`,
    `TelemetryClient.inbox` — a `private let` `Mutex` of a private struct
    in an actor, set in its `init`; `record(_:)`, a `nonisolated` witness
    of `TelemetryRecording` that starts `Task { await takeRecorded() }`.

Run time:

1. `DecideRevealView.swift`, `TileSight` — the tile's `.global` frame
   and the bar's `.global` top must be in one space, or a tile under the
   bar counts as seen. `TileSight.report()` logs both at debug level each
   time a tile's seen state flips (DEBUG builds only). Watch: in the
   screenshot run on this branch's ready PR, one logged frame and bar
   top agree with the screenshot, and the tour's reveal states log one
   impression per tile in view. That run removes it: delete the debug
   line and this entry in the PR's next commit.
2. `DecideModel.swift`, `dishDidAppear(revision:)` — the announcement
   posts once the reveal has settled, or as a sheet over it closes, and
   VoiceOver may drop it if focus moves at the same time (`.id(revision)`
   replaces the view after a chip or a tile tap). Watch: a VoiceOver
   pass on a device hears "<name>. <reason>" once per new dish, with "Updated for your
   restrictions." first after a rebuild that dropped an act, and "Nothing
   fits that better." after a chip that found nothing better.
   `DecideModel.swift`, `rebuild()` — "Something went wrong." after a
   rebuild that could not read posts while the Restrictions sheet closes,
   and VoiceOver may drop it as focus moves. Watch: the same device pass
   hears it once (forced with the data layer's fault hook in a debug
   build).
3. `DecideRevealView.swift`, `DecideRevealView.body` — a reveal under a
   sheet starts once the sheet has gone. Watch: on a device, saving new
   restrictions that drop an answer plays the reveal after the sheet
   closes, and an impression is logged once.

### The tour's sideways steps

Written on branch `feature-decide` for PR 58, from memory:

1. `UITests/ScreenshotTour.swift`, `sweep` — `XCUIElementQuery.matching(identifier:)`
   finds a SwiftUI `ScrollView` by its accessibility label (the tree gives
   it the label "Refine" and no identifier); `count`, `element`, and
   `descendants(matching:)[label]` on it. If the count reads 0, every cut
   row fails with "0 scroll views carry it", and the query needs a predicate on
   `label`.
2. The same file, `show` — a nested function that changes `visit`'s local
   variables, passed as `@MainActor () -> ShownScreen`.
3. Not known until a tour runs: that a drag starting on a chip scrolls the
   row and does not tap the chip.

## 8. Settings (area D, branch `feature-settings`)

Paths are in `Packages/WSIEKit/Sources/WSIEFeatures/Settings/` and
`Packages/WSIEKit/Tests/WSIEFeaturesTests/Settings/`. Owner: branch D.
Delete each entry once the `macos` job builds it (or, for run-time
entries, once the named check passes).

The area's sources and tests compiled and passed on Apple in CI run
51857142884, and `NavigationTests` opened Restrictions from Settings and came back.

Compile (open until the `macos` job builds it):

- `SettingsArea.swift`, `SettingsSheetView`: `ScrollViewReader` and
  `ScrollViewProxy.scrollTo(_:anchor:)` with a nil anchor.

Run time (open until the named check passes):

1. The custom entry field with the keyboard up over the pinned Save bar.
   No tour state focuses the field. Watch on a device that the field and
   the part lines stay visible above the keyboard. Removed after that
   pass.
2. The data switch chip's VoiceOver output, from `WSIEChip`'s toggle
   semantics. Check on a device with VoiceOver that it
   reads the switch's on or off state. Removed after that pass.
3. `WSIEAnnounce.post` fired from `.onChange` while the sheet updates.
   Check on a device with VoiceOver that each failure is heard, a repeat
   included. Removed after that pass.
4. The data switch chip springing back after a failed "on"
   (`switchShowsOn`, `.wsieAnimation(.tap, value:)`). The fixture's store
   throws at once, so the tour shows only the end state. Check on a
   device with a hook that waits that the chip shows on, then goes back
   to off. Removed after that pass.
5. `SettingsSheetView` scrolls to the line of a failed action
   (`page.scrollTo`), which appears in the same update. The fixtures fail
   before the sheet opens and never scroll. Check on a device at AX3,
   with a store that fails, that "Reset failed." and "Delete failed."
   come into view. Removed after that pass.
6. `SettingsSheetView` keeps the home page under a confirmation and
   "What's shared", hidden by `behindPresentation`. The one ready id and
   end line in the tour's `settings-reset-confirm`,
   `settings-delete-confirm` and `settings-whats-shared` prove it hides;
   `NavigationTests` proves it comes back. Removed after both pass.
7. The same pages on a device. With VoiceOver: focus goes to the new
   page's title, not its pinned button, and back to the home page on
   Cancel and Back. At AX3: a tap on the status bar still scrolls "What's
   shared" to its top with the home page's scroll view under it. Removed
   after that pass.

## 9. Nearby (branch `feature-nearby`)

The `macos` job of PR 64 (3d3b3dc) built and ran everything Nearby had
listed here to compile. Those entries are gone. Paths are under
`Packages/WSIEKit/Sources/WSIEFeatures/Nearby/` unless named. Owner:
branch B (Nearby). Delete each entry once its named check passes.

Compile:

1. `scripts/ci/check_ui_test_isolation.py`, `WARNING` and `COMPILED` —
   the `macos` job fails when its build log warns of the main actor in
   `UITests/`. The patterns match the Xcode 27.2 logs saved up to
   2026-12-25. Only a Mac run proves that the text of a later log matches:
   if Swift words the warning another way, the check passes what it should
   fail, so look at the log again when the Xcode version changes.
   `ScreenshotTour.swift`, `key(_:)`, is on the main actor for the three
   warnings that every one of those logs holds. Delete that last point
   when the `macos` job passes the check.
2. `PlainMap` (`PlainMap.swift`) — `.position(_: CGPoint)`.

Screenshots run 52621189549 passed all four configurations and retired the
run-time entries for the map's own elements in the audit, the Yelp line's
parts and the removable tags.

Run time (open until the named check passes):

1. `NearbyYelpLine` — the `openURL` override on the whole attribution
   sends `place_opened` and still opens the page (`.systemAction`). Watch on a device: tap the
   Yelp logo, Yelp opens. Removed after that pass.
2. `NearbyMap` — the camera is `.automatic` and is set to `.automatic`
   again when the pins change. Check on a device or simulator that a
   refinement or Another place frames the new pins; if it stays on the
   old ones, set a region built from the pins. Removed after that pass.
3. `NearbyResultsCard` — the ready id now sits on the card container
   (`nearby.results`, or `nearby.searching` while a refinement runs), and
   `nearby.searching` on the loading screen's skeleton. Check the tour
   finds them on `nearby-yelp`, `nearby-refined` and `nearby-loading`, and
   that the clear-top check accepts a card with no title line. Removed
   when the tour passes every Nearby state.

## 10. Meals (branch `feature-meals`)

The `macos` job of PR 60 built the Meals sources and ran
`MealsModelTests`. The compile entries are gone.

Screenshots run 52621189549 passed all four configurations and retired the
run-time entries for "Did you eat it?" and for the long list's last swipe.

Run time (open until the named check passes):

1. `MealsSheet`: `.task(id: scenePhase)` runs `resume()` on open and on
   each return to `.active`, and `.onChange(of: model.events.mealsChanged)`
   reads again unless the model already read that change. `DecideRootView`
   watches the same counter under the sheet and rereads its bookmark. No
   test reaches either view; `MealsModelTests` covers what each calls.
   Removed when a device pass shows the reveal's bookmark off after Remove
   in Meals, and a lookup again after the app returns from the background.
2. `MealsSavedRow`: `.task(id: MealsLookupKey?)`, nil while
   `onScrollVisibilityChange` says the row is off screen, so only rows on
   screen ask, once per load. Removed when a device run with
   more saved Yelp meals than fit on screen shows asks only for the rows
   shown (6.3).
3. `MealsRows.swift`, `MealsPlaceRow`: the `OpenURLAction` around the Yelp
   line returns `.systemAction`, so a tap on the logo or the link must
   record `place_opened` and still open Yelp. `MealsModelTests` covers the
   record alone. Removed when a device pass opens Yelp from both.
4. `MealsListRow`: `onScrollVisibilityChange` must fire for a row already
   on screen when it appears (Apple's page says it does), and for a row
   that layout moves on or off screen with no scroll, such as after Remove
   or when a place fills the row above (the page does not say). If it does
   not, that row asks for its place only after the next scroll. No local
   test shows it: fixtures look places up themselves. Removed when a device
   run shows places on the first screen of Saved before any scroll, and on
   a row that a Remove brought up.
5. `MealsListRow`: the action fires at half of the row visible, so a row
   more than twice the screen's height would never count as on screen: it
   would not ask, and as the last built row it would end the list early.
   Removed when the screenshot run passes `meals-saved-long`, and the
   small-ax3 trees of `meals-saved` and `meals-history` show no row taller
   than one screen.

Known limit, `LivePlaceLookup.leave`: when a Meals row leaves the screen, the
sheet closes or the list reloads, and no other lookup waits on the place,
the ask is cancelled even if it was already sent. An ask cancelled before its
answer arrives files nothing, so the next lookup may send it again and cost
one more of the day's Yelp lookups. Yelp is off in the first public build. Removed
when a sent request finishes and fills the cache, and only queued ones
cancel.

## 11. Words and row layouts (branch `fix/text-breaks`)

Screenshots run 53096473945 built `Words.swift` and retired its entries but
the last one here. `WSIEWordsLayout.explicitAlignment` went on the picture of
`settings-acknowledgements` in large-light (default text size): the title
"Acknowledgements" and "Close" stand on one baseline.

1. `WSIETitleRow` (`Components/SheetTopRow.swift`): the layout asks its
   title for its ideal width and gets the longest word. Removed when
   `settings-acknowledgements` at small-ax3 shows "Close" under the title
   and the other sheets at default size show it beside theirs.
2. `WSIEEqualColumns` inside `ViewThatFits`, `WSIEAlternativeTiles`: tiles
   placed with a full height proposal must fill it through
   `frame(maxHeight: .infinity)`. Removed when `alternativesLineUp` passes
   on `gallery-dish`, `reveal-guided` and `reveal-long-names`.
3. `WSIEAtLeastSquare` (`Components/Places.swift`): the badge must fill the
   width it is placed with. Removed when `numbersAreRound` passes on
   `gallery-places`, `gallery-map` and `nearby-yelp`.
4. `UITests`: `screenElements` must return the new ids on containers
   (`alternative.tile`) and on text (`place.row.name`), and the frame of a
   `Text` with several lines must be its whole height. Removed when the
   checks named here and `longNamesShowWhole` pass.
5. `WSIEProviderAttribution` (`Components/Places.swift`): a count with
   `fixedSize()` inside `WSIEFlowLayout` must keep its one line and its
   ideal width, and a row whose rating is empty must get no extra space from
   the stack around it. Removed when `yelpAttribution` passes on
   `gallery-places` and `gallery-longPlaces`, `widestCountShowsWhole` on the
   second, the picture of its last row at small-ax3 shows "99,999 reviews"
   whole beside the stars, and the Apple Maps row on `gallery-places` shows
   equal space above and below.
6. `WSIEAlternativeTiles`: the audit changes the text size while it looks,
   and this may then swap a tile's button for a row's. A swapped view can
   lose its element (`WSIETitleRow`), and a finding with no element fails
   the tour. If one does on these states, draw both forms from one layout,
   as `WSIETitleRow` does. Removed when a full tour, every state in every
   configuration, has no such finding.
7. `WSIEWords`: `onGeometryChange(for: Bool.self)` must run its action for
   the first value too. Apple's page does not say that it does. It does
   today: in run 53096473945 `settings-acknowledgements` at small-ax3 opens
   with "Acknowledge-ments" broken at a syllable, with its hyphen. If an SDK
   changes it, a word too wide from the start is drawn with no hyphen and no
   check fails. Removed when the hosted test named in `docs/PROGRESS.md`,
   Known gaps ("No check proves a long word breaks at a syllable"), runs in
   CI.

## 12. Store shots (branch `release/store-shots`)

Nothing here has run on a Mac. All entries go when `store-shots.yml` passes
once and a person has looked at both sets.

1. `UITests/StoreShotCapture.swift`, `listingArguments` — the launch arguments
   `-AppleLanguages (en-US)`, `-AppleLocale en_US` and
   `-UIPreferredContentSizeCategoryName UICTContentSizeCategoryL` must set the
   app's language, region and text size.
2. `UITests/StoreShotCapture.swift`, `atRest` — `XCUIScreen.main.screenshot()`
   must give equal `pngRepresentation` bytes for an unchanged screen. If it
   does not, no shot is ever taken; compare pixels instead.
   Apple's map may never give three equal shots in a row. After `maxShots`
   the capture fails with "`<fixture>`: the screen still changed after 30
   shots" and writes no file, so the check also reports that shot as
   missing. It never saves a moving frame.
3. `UITests/StoreShotCapture.swift`, `take` — `XCUIApplication.snapshot()`
   must return the elements of Apple's map on `store-nearby-apple-map`
   without an error.
4. `UITests/StoreShots.json` must be a resource of the UI test bundle
   (`AuditTypes.bundled`), as the other JSON files in that folder are.
5. `scripts/screenshots/run_store_shots.sh` — one `xcodebuild
   test-without-building` after another in one job, each on its own
   simulator. The tour once failed to start its second test runner on the same
   boot (run 48669187392); here each size boots another phone.
6. `xcrun simctl status_bar override` — the call is `run_tour.sh`'s, which
   works on Xcode 27.2. We found no Apple page that lists its
   options; the run keeps
   `simctl help status_bar` in `build/logs/status-bar-help.txt`.
7. `XCUIScreen.main.screenshot().pngRepresentation` may hold 16 bits a
   channel. `store_shots.py flatten` then writes 8 when it drops an alpha
   channel, so colors lose their finer steps; it leaves a picture without
   one as it is. Read the depth of the first run's pictures.
8. `pick_simulator.py --pixels` — the runner image must hold an iPhone of
   1206 x 2622 and one of 1320 x 2868.
