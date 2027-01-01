# App spec: shell and feature areas (phases 8 and 9)

Status: Accepted 2026-12-13. Owner: app shell.

One engineer builds the app shell (phase 8), then four build the feature
areas on four branches (phase 9) without touching each other's files.
Sits on `docs/PLAN.md`, `docs/engine-spec.md` and `design/DesignDoc.md`;
section 7 names each doc that changes. Code names are real unless marked
**new** (the shell's to add, or a gap below). `WSIEData` paths are on the
`data-layer` branch (PR #5), not yet on `main`.

---

## 1. Screens and navigation

### 1.1 Root structure: no tab bar (D1)

One root screen, Decide, with Meals and Settings as sheets from its top
corners (DesignDoc §3, item 1); Nearby is a full-screen cover; no pushes.

### 1.2 Routes as values

All in `WSIEFeatures/Shell/Routes.swift` (**new**, shell-owned):

```swift
/// What the root shows over Decide. One at a time.
nonisolated enum AppSheet: Hashable, Identifiable { case meals, settings, restrictions(RestrictionsEntry) }
enum RestrictionsEntry: Hashable { case settings, firstLaunch, noDishes }
/// Nearby, over the reveal.
nonisolated struct NearbyRoute: Hashable, Identifiable {
    let dishId: String          // Dish.id
    let dishName: String        // for titles ("No Thai basil chicken nearby.")
    let search: DishSearch      // built from DishPick.search (WSIEServices DishSearch)
    let historyEntryId: MealHistoryEntry.ID    // "I'm having this" made it (D12)
    let sessionId: String
    let mode: SessionMode
}
/// Sheets inside Nearby and Settings.
nonisolated enum NearbySheet: Hashable, Identifiable { case typePlace }
nonisolated enum SettingsSheet: Hashable, Identifiable { case acknowledgements }
```

Each `Identifiable` type in WSIEFeatures is `nonisolated`: the target's
main-actor default would isolate the conformance, and Swift 6 rejects it
where SwiftUI needs the item (`check_nonisolated_identifiable`, section 5).

`AppRouter` (**new**, `@Observable`, shell) holds `sheet`, `nearby` and
`openNearby(_:)`, `closeNearby()`, `present(_:)`, `dismissSheet()`; an
area never sets another area's state. Restrictions sit at the root so
Decide can open them too; Settings hands over with
`router.present(.restrictions(.settings))`.

### 1.3 Screen map

Branch letters: **A** decide + reveal, **B** nearby + map, **C** meals,
**D** restrictions + settings, **S** shell.

| Screen | Owner | Entry points | Exits |
|---|---|---|---|
| Decide home | A | launch; "Start over" | "Just tell me" → reveal (instant); "Help me choose" → question; corner buttons → Meals sheet, Settings sheet |
| First-launch card (inline on Decide home, D11; one quiet row, "Anything you avoid?") | A (card), D (sheet it opens) | Decide home while `settings.introDone()` is false (G5) | "Set" → Restrictions sheet, whose save from the `.firstLaunch` entry writes the restrictions, calls `setIntroDone()`, then bumps `restrictionsChanged` whether or not that call threw (D; a failed intro write is not a failed save, so the card may show once more; cancel keeps the card); the dismiss control ("Nothing to avoid" to VoiceOver) → card goes until Delete everything (G5) |
| Question (no step indicator: the answers so far show progress; VoiceOver hears "Question 2" before the prompt, with no total) | A | "Help me choose"; restore | answer → next question or reveal; Undo; "Just tell me" (`recommendNow()`); "Start over" → home |
| Reveal | A | engine step `.recommend`; restore | refine chips (stay); alternative tile → `session.choosing(dishId)` (G1, stay); bookmark (save, stay); "I'm having this" → Nearby cover (the only way in, D12); "Start over" → home |
| No dish fits | A | engine step `.noDishes` | "Undo" the last act, when the session has one (a refine ran out of dishes); "Edit restrictions" ("Edit" when restrictions alone empty the list) → Restrictions sheet (D10); "Start over" |
| Nearby (map + place rows + place chips) | B | `router.openNearby` from "I'm having this" | Directions → Apple Maps (app backgrounds); place link → provider page; bookmark; close → reveal |
| Nearby: location ask (explain first) | B | `LocationNeed.notDetermined` | "Use my location" → system prompt; "Type a place" |
| Nearby: location denied / restricted / unavailable | B | `LocationNeed.denied`, `.restricted`, `.unavailable` | denied: the place field itself and "Open Settings"; restricted: "Type a place"; unavailable: "Try again", "Type a place" |
| Nearby: type a place (sheet) | B | "Type a place" on a state; "Change" on the "near …" line | submit → search with `OriginRequest.typed`; cancel |
| Nearby: place not found / lookup failed | B | `.placeNotFound(text)`, `.placeLookupFailed(text)` | edit text; "Try again" (lookup failed only); "Use my location" |
| Nearby: offline | B | `NearbyState.offline` | "Try again" |
| Nearby: no places | B | `NearbyState.empty` | "Type a place"; Undo chip after a refinement; "Close" → reveal (D8) |
| Nearby: no places service answered | B | `NearbyState.providerDown` | "Try again" |
| Meals (Saved / History segmented) | C | Decide corner button | "Did you eat it?" Yes/No; each row's "More" menu: Remove, "Forget this dish" (asks once, in a sheet over the rows; no swipe in v1); a saved place shows its looked-up place row with Directions, or a dish-only row (D9); close |
| Settings | D | Decide corner button | Restrictions; data switch with "What's shared"; Reset taste (confirm); Delete everything (confirm, D6); Privacy policy and Support (web pages, `SettingsLinks`; section 5); Acknowledgements; close |
| Restrictions (sheet) | D | Settings; first-launch card; No dish fits | save → `restrictions.save`, then `StoreEvents.restrictionsChanged` (1.4); cancel |
| Acknowledgements | D | Settings | close |

Every screen: ready element first below the status bar; no system
navigation bar; at most one primary action; every empty and error state
has a way forward (DesignDoc §2, Empty and error states).

### 1.4 Cross-area signals

`StoreEvents` (**new**, `@Observable`, shell-owned) holds three counters the
writer bumps and the readers watch: `restrictionsChanged`, `tasteErased`
(Reset taste, Forget dish, Delete everything), `mealsChanged`. This is the
only way one area learns another area wrote to the store.

A write that adds or removes a saved meal raises `mealsChanged` once it
succeeds, never when it throws, whichever area makes it: Decide's
bookmark, Nearby's, Remove on a Meals saved row and Delete everything.
Remove on a Meals history row and an answer to "Did you eat it?" raise
it too. Decide reads it for its bookmark and Meals for its rows. A Meals
act reads the store itself, so Meals does not read again for the rise it
made. `check_saved_meal_writes` (`scripts/lint_design.py`) fails a
function in WSIEFeatures that saves or removes a saved meal and does not
raise it.

- On `restrictionsChanged`, A calls `DecideModel.rebuild()` (2.5), the same
  path a relaunch uses. A revealed dish then never breaks a restriction the
  user just added (D4).
- On `tasteErased`, A does not touch the stored snapshot (the erase
  already cleared it). If a session is live, it stays on screen: its next
  act saves as usual after Reset taste or Forget dish and throws
  `.staleEpoch` after Delete everything (2.5). The next session starts
  from the new log.

---

## 2. State and ownership

### 2.1 `AppEnvironment`: the composition root

`App/AppEnvironment.swift` stays the only place that builds live objects.
It hands the features one value, `FeatureDependencies` (**new**, in
`WSIEFeatures/Shell/`), so fixtures can build the same value from fakes
without the App target.

```swift
struct FeatureDependencies {
    let catalogue: Catalogue                    // DishCatalogue
    let engine: Engine                          // DishEngine
    let store: DataStore                        // WSIEData
    let knownDishIDs: KnownDishIDs              // WSIEServices/Telemetry/CatalogueDishID.swift
    let places: RestaurantSearchCoordinator     // WSIEServices/Places
    var asksYelp: Bool                          // computed: places.sources has .yelp ("The Yelp switch")
    let placeLookup: any PlaceLookup            // WSIEServices/Places/PlaceLookup.swift; install-bound (G3)
    let location: any LocationProviding         // for authorization() / requestAuthorization()
    let directions: any DirectionsOpening
    let map: MapSurface                         // what Nearby draws its pins on; live: .mapKit, Apple's map
    let telemetry: any TelemetryRecording
    let clock: WallClock                        // the store's clock; features never call Date()
    let timeZone: TimeZone
    let seed: () -> UInt64                      // live: SystemRandomNumberGenerator; fixtures: fixed
}
```

Build order in `AppEnvironment.live()`; each step needs only earlier ones:

| # | Builds | From | On failure |
|---|---|---|---|
| 1 | `Catalogue.bundled()` | `DishCatalogue/Catalogue.swift` | launch failure screen (D7) |
| 2 | `Engine(catalogue:)`, `config = engine.config` | `DishEngine/Session.swift` | — |
| 3 | `DataStore.onDisk(config: engine.config)` | `WSIEData/DataStore.swift` | launch failure screen with "Try again"; never deletes the file (D7) |
| 4 | `KnownDishIDs(catalogue.dishes.map(\.id))` | `WSIEServices/Telemetry/CatalogueDishID.swift` | — |
| 5 | `InstallID(store.settings.installId())` | `WSIEServices/Network/InstallID.swift`, `WSIEData/SettingsRepository.swift` | the only source (D13). Nil cannot happen: WSIEData mints and keeps only ids that pass `TextShape.isLowerHexUUID`, the one check `InstallID.init?` makes too. The shell unwraps with a `preconditionFailure` whose message names `InstallIDTests.theDataLayersIdIsOneTheServerTakes`; the constructors take a non-optional `InstallID`, and there is no silent path. A throw from `installId()` (a database error, or a refused mint) goes to the launch failure screen, as in step 3 |
| 6 | `EdgeConfig(infoDictionary:)`, the Yelp switch (`asksYelp(_:)`, below), `URLSessionTransport()`, `NetworkReachability()` | `WSIEServices/Network/` | nil config is allowed: Yelp, if the switch is on, fails `.notConfigured`, and Apple answers |
| 7 | attestor: with the Yelp switch on, `AppAttestClient(config:transport:)` on device, `NoAppAttest()` in the simulator; off, `NoAppAttest(clearing:)` over the Keychain | `WSIEServices/Attest/` | grace mode; never throws |
| 8 | with the Yelp switch on, one `YelpEdgeProvider(config:installID:transport:attestor:)`; `AppleSearchProvider()`, `ApplePlaceLookup()`, `CoreLocationService()`, `MapKitGeocoder()`, one `PlaceCache()`, one `SearchActivity()`, and the `PlaceLookup` (G3): `LivePlaceLookup(providers: [yelp, applePlaceLookup], cache:activity:)`, or `[applePlaceLookup]` with the switch off, over that cache and activity. `NoPlaceLookup()` is for previews only. The lookup holds the install id through Yelp, so a wipe rebuilds it, its cache and its search mark with step 9 | `WSIEServices/Places/`, `Location/` | — |
| 9 | `RestaurantSearchCoordinator(providers: [yelp, apple], location:geocoder:reachability:cache:activity:)`, or `[apple]` with the switch off, with step 8's cache and activity | `Places/RestaurantSearchCoordinator.swift` | — |
| 10 | `TelemetryClient(config:installID:appVersion: AppVersion.current(), transport:reachability:enabled: sharingOff.telemetryEnabled(store), store: DataTelemetryQueueStore(store))` | `Telemetry/TelemetryClient.swift`; adapter **new** in `WSIEFeatures/Shell/` over G2. Every client, the rebuild's too, reads the switch here, once, through the marker (off while an "off" waits outside the store); later changes reach it only through the shell (below, "The data-sharing switch") | — |
| 11 | `FeatureDependencies`, `AppRouter`, `StoreEvents`, flow models | WSIEFeatures | — |

The adapter sits in `WSIEFeatures/Shell/`: the lowest target that sees
both WSIEData and WSIEServices, so its G2 bound test can run. Steps 1 and
2 take 51 and 82 ms on the build PC (release), behind the launch screen.

**The Yelp switch.** `YELP_PROVIDER_ENABLED` in `Config/App.xcconfig`,
YES or NO, says whether the build may ask Yelp. It reaches the app as
`YelpProviderEnabled` in Info.plist; `live()` reads it once, in step 6, and
a rebuild after a wipe keeps that read. Only `YES` is on; anything else,
a missing value too, is off. The first public release ships `NO`, since
Yelp's terms forbid one on the free trial; `docs/store/yelp-on.patch` turns
it on, with every text that must change, after
`docs/store/review-notes.md`, check 7. Off: there is no `YelpEdgeProvider`, so
no search point, dish word or saved-place id goes to `wsie_nearby`, and
Apple Maps is the one source, not a fallback (`isFallback` is false).
A Yelp place saved by an earlier build is not looked up: the lookup throws
`.notConfigured`, and the row shows the dish only, as after any failure
(6.3). Only Yelp requests carry App Attest headers, so
off, nothing registers and App Attest sends nothing; the launch step
and "Delete everything" delete a key an earlier build left in the Keychain,
a local call. So the install id leaves the phone only with usage data, while
sharing is on. `wsie_event` does not depend on the switch. The store texts
and the privacy manifest do, and so does copy that names or credits Yelp: it
reads `FeatureDependencies.asksYelp`, which is the search's own source list
(design/DesignDoc.md, "With Yelp off in the build"). The `beta` lane
uploads no archive whose value differs from the file's
(`scripts/ci/check_archive_switch.py`). Nearby's fixtures build
their own provider lists, so the tour shows both sources whatever the switch
says; Settings' fixture has the shipped value. Checks:
section 5.

After the first frame, detached tasks run, each after the one before:
`attestor.prepare(installID:)` (Services owes "launch-time attest"),
`telemetry.flush()`. The attest step is the `AttestRegistration` task
that "Delete everything" cancels (below). They run at `.utility` and
start once per launch, from the root view's first `.task`. On
`scenePhase == .background`: save the session snapshot (2.5; G4) through
`AppShell.didEnterBackground()`, which calls
`DecideModel.saveSnapshot()` (A writes its body), then
`telemetry.flush()`. Once after the first frame, started first, and on
each `scenePhase == .active`: `AppShell.retrySharingOff()` (below, "The
data-sharing switch").

`App/RootView.swift` decides the launch before building anything: with
the gallery or a fixture argument (DEBUG only) it builds no live object;
otherwise it calls `AppEnvironment.live()`, and a throw shows the D7
screen, whose "Try again" calls `live()` again. The app-hosted
`AppEnvironmentTests` run inside the app, so they call
`live(storeURL:attestor:clearAttestKey:readInstallID:sharingOff:infoDictionary:backgroundPriority:)`
with a store file, a data-sharing marker and an attest key clear of
their own. The app's default store, defaults and Keychain refuse to open
under them (DEBUG: `live()` with any of the three missing throws
`HostedTests.DefaultStoreRefused`), so no call a test makes,
`Launch.attempt()` and `Launch.atStart()` included, reads or writes the
host app's store, its telemetry row, the app's defaults or its Keychain
item (`AppEnvironmentTests.theDefaultStoreRefusesToOpenUnderTests`).
The guard reads `WSIE_HOSTED_TESTS`, which the scheme's test action sets
(`project.yml`). A process has its environment from its start, so the
host app's own launch is refused too and shows the D7 screen behind the
tests. The app a UI test launches does not get the variable, so
`LaunchTests` still builds the live app. Known limit: the hosted tests
are for the simulator, which has no App Attest. On a device, with the
Yelp switch on and no attestor passed, `live()` builds `AppAttestClient`
over the real Keychain. Owner: app shell; close it before any run of
these tests on a device.

"Delete everything" is a promise: once the wipe begins, no request
starts under the old install id. The one limit: the app cannot recall a
request already sent, so it may complete; the app ignores its answer.

The root hands the shell four closures, `stopSending`, `resumeSending`,
`setTelemetrySending` (below, "The data-sharing switch") and
`rebuildAfterWipe`. The shell runs `stopSending` and awaits it, then
the wipe, then the rebuild (`AppShell.deleteEverything()`, 3.2;
`AppShellTests.aWipeWaitsForTelemetryToStopAndNoSendStartsAfter` keeps
a telemetry request unanswered and checks the order). If the wipe throws, the
id did not change and `resumeSending` starts every sender again,
telemetry at the person's setting (its queue is gone). The shell runs one
delete at a time: a call while one runs starts nothing and returns that
one's outcome (`AppShellTests.aSecondDeleteJoinsTheOneUnderWay`), whoever
calls. The delete lets go of itself as it returns, so a call that comes
after it starts its own and never takes a finished outcome
(`AppShellTests.aCallAfterTheDeleteEndedStartsItsOwn`).

**The data-sharing switch.** One path changes the setting: Settings
calls `try await env.setTelemetryEnabled(_:)` (3.2), and the shell
(`AppShell.setTelemetryEnabled`) writes the setting and turns the live
client through the root's fourth closure, `setTelemetrySending`, which
calls `setEnabled` on the client the root holds now, so after a rebuild
it turns the new one. `check_feature_rules` fails a shipped
`.setTelemetryEnabled(` call in WSIEFeatures or App anywhere but
`Shell/AppShell.swift` and the shell's hook (`env.` or `hooks.`), so no
feature can write the setting without the client hearing of it.

A privacy choice fails closed, so "off" holds even when the store cannot
keep it. `SharingOffMarker` (`Shell/SharingOffMarker.swift`) is a flag in
`UserDefaults`, outside the store, since the store is what failed; the
privacy manifest declares reason CA92.1 for it (only the app reads and
writes it), and `check-hygiene.py` allows defaults in that file alone and
fails if the manifest and that allow list disagree. The effective value
is on only if the store says on and the marker is clear
(`SharingOffMarker.telemetryEnabled(_:)`). Every client starts from it
(step 10, and `resumeSending`), and Settings reads it through the
shell's hook, `env.telemetryEnabled()`. `check_feature_rules` fails a
shipped `.telemetryEnabled(` or `.telemetryEnabledOrOff(` read in
WSIEFeatures or App outside `Shell/SharingOffMarker.swift`, unless
called on `env.`, `hooks.` or `sharingOff.`, or on `self.` in
`Shell/AppShell.swift`, so no raw store read can start a client or show
"on" while an "off" waits. The marker itself may read only
`telemetryEnabledOrOff()`, so a read that fails counts as off.

- Default: off (`telemetry_enabled`, `DEFAULT 0`). App Review Guideline
  5.1.1(ii) asks for consent even for anonymous data, so until the user
  turns the switch on in Settings no event is kept and `wsie_event` gets
  no request, and so no install id. An upgrade keeps the user's choice.
- Off: the client goes off first, then the write. `setEnabled(false)`
  drops the queue, in memory and in the store, so nothing recorded
  before the switch leaves the phone after it. A flush under way starts
  nothing more while the switch stays off. If it is turned on again
  before that flush's wait ends (the network check or a request), the
  batch the flush holds is dropped, not sent, resent or queued again:
  each off raises the client's consent epoch, and a batch from an
  earlier epoch is dead. The flush may go on, with only events recorded
  after "on". A delete that throws (`stopSending`, then `resumeSending`)
  is the same off and on. An event is on one side of the switch or the
  other when it is recorded: `TelemetryRecording.record(_:)` is
  synchronous, and the client's `record` and `setEnabled` take one lock,
  so an off drops every event recorded before it. Feature code calls it
  where the event happens. A call inside a `Task` started for it can run
  after an off and on and be kept, and nothing needs one;
  `check_feature_rules` refuses the `await` such a hop had.
  If the write throws, the shell sets the marker
  and the call returns: the choice holds, so Settings shows sharing off
  and says nothing. A write that goes through clears the marker. The
  marker logs one line when it is set and one when it is cleared.
- Who holds "off": the consent epoch rules on events inside one running
  client, and lives in its memory. The marker rules on whether a client
  may start or go back on, and outlives the launch. Neither reads the
  other: an "off" with a live client raises its epoch before the marker
  is set, and a retry writes the setting only, never the client.
- Limits: a request already sent may complete. And a queue the phone
  could not clear stays in the store until a later save goes through. A
  launch with sharing off, by the setting or the marker, never loads it
  and clears it again. A launch with sharing on sends it: after an "off"
  that neither the store nor the marker kept, or after an off and on (a
  delete that throws included) with no save since. `docs/PROGRESS.md` has
  the open item.
- On: the write first, then the client. The client sends nothing from
  before the switch, since off emptied its queue (Limits has the stored
  one the phone could not clear). If the write throws, the client and
  the marker stay as they were (sharing off) and the call throws. If it
  goes through, the marker clears, then the client goes on.
- Retry: at launch (`AppEnvironment.afterFirstFrame`) and on each return
  to the foreground (`didBecomeActive`), `AppShell.retrySharingOff()`
  writes "off" again while the marker is set, in the same line as the
  deletes and switches, and reads the marker only when its turn comes.
  Once the write goes through, the marker clears; while it throws, the
  marker stays for the next try. A retry behind a switch to "on" finds
  the marker gone and writes nothing; one behind a failed "off" writes
  it again. The two call sites have no test of their own
  (`docs/compile-risk.md`, section 6, run time);
  `AppEnvironmentTests` drives `didBecomeActive()`.
- Order: deletes and switches wait in one line, each for the one before,
  so the last switch wins and no switch runs beside a delete. A switch
  that comes during a delete applies after it, to the client the rebuild
  built. The wipe leaves data sharing as it was, and "as it was" is the
  effective value: `DataStore.deleteEverything()` never writes
  `telemetry_enabled`, and nothing in a delete touches the marker, so a
  delete alone neither turns sharing off nor back on, and an "off" that
  waits for the store still holds after it. The new client reads the
  effective value (step 10). A delete that throws resumes sending at the effective value
  (`resumeSending`), then the switch applies. With the restart screen up
  there is no live client, so the switch writes the setting only (or
  sets the marker, for an "off" that fails) and the retried rebuild's
  client reads it.

Checks: `AppShellTests.withTheDefaultSettingsNothingIsKeptOrSent`,
`SettingsRepositoryTests.telemetrySwitch` (the stored default),
`MigrationTests` (an upgrade keeps the choice),
`AppShellTests.dataSharingOffEmptiesTheQueueAndOnSendsOnlyNewEvents`,
`dataSharingOffStopsAFlushUnderWay`,
`aWipeThatThrowsLeavesTheFlushUnderWayNothingToResend`,
`aFailedWriteOfOffSetsTheMarkerAndReturns`,
`aFailedWriteOfOnLeavesTheClientAndTheMarker`,
`aWriteThatGoesThroughClearsTheMarker`,
`theRetryClearsTheMarkerOnceTheStoreHoldsOff`,
`aRetryBehindASwitchToOnWritesNothing`,
`aRetryBehindAFailingSwitchToOffWritesItAgain`, `aWipeKeepsAWaitingOff` (each
outcome), `aSwitchDuringADeleteAppliesAfterIt` (each outcome),
`aDeleteDuringASwitchWaitsForIt`,
`rapidSwitchesRunInOrderAndTheLastWins`,
`theFixtureClientSwitchRecordsEachCall`;
`TelemetryTests.offThenOnDuringTheNetworkCheckSendsOnlyNewEvents`,
`anEventRecordedBeforeAnOffAndOnIsNeverKept`,
`offThenOnBeforeA400ResendsNothingFromBefore`,
`offThenOnBeforeA500QueuesNothingFromBefore`; and
`AppEnvironmentTests.theDataSharingSwitchTurnsTheCurrentClient` for the
root's wiring across a rebuild, and
`theMarkerKeepsEveryClientOffUntilTheStoreHoldsOff` for the launch's and
the rebuild's clients and the foreground retry; the lint tests
`FeatureRules.test_the_data_sharing_setting_is_read_only_through_the_marker`
and the hygiene self-test for the manifest.

Every sender that carries the install id, and who stops it. The root's
senders are the fields of `InstallBound`, and its `stopOnDelete` table
holds these rows; `AppEnvironmentTests.stopSendingReachesEverySenderOfTheInstallID`
fails on a field the table misses and on a root sender the shell's
`stopSending`, as the root wired it, leaves running.

| Sender | Stopped on delete by | Check |
|---|---|---|
| Telemetry (`TelemetryClient`) | root: `setEnabled(false)`, awaited. It drops the queue, stored events too, and every request checks its batch's consent epoch as it goes out, so a flush under way sends nothing from before | `TelemetryTests.turningItOffStopsAFlushUnderWay`, `TelemetryTests.turningItOffWhileTheFlushChecksTheNetworkSendsNothing` |
| Attest registration (`AppAttestClient.prepare`, run by `AttestRegistration`; with the Yelp switch off, `NoAppAttest.prepare`, which sends nothing) | root: cancels the task. A cancelled `prepare` starts no request, even once Apple has attested the key | `AppAttestClientTests.aCancelledRegistrationSendsNothing`, `AttestRegistrationTests` |
| Place search (`places`; it holds the id only through `YelpEdgeProvider`, with the Yelp switch on) | `.nearbyModel` (branch B): `NearbyModel` cancels its search when the cover closes | `NearbyModelTests.closingTheCoverCancelsTheSearchAndAsksNoMore` |
| Place lookup (`placeLookup`, `LivePlaceLookup`) | root: `stop()`, awaited (6.3; section 5). The Meals model also cancels its lookups when the sheet closes | `LivePlaceLookupTests.stopCancelsARunningAskAndWaitsForIt`, `.stopWaitsForAnAskNoLookupWaitsOn`, `.aStoppedLookupAsksNothingUntilRestart`; `MealsModelTests.aCancelledLookupAsksForNoFurtherRef` |

Every sheet closes Nearby (`AppRouter.present`;
`AppShellTests.aSheetClosesNearby`), and the router shows one sheet at a
time. So by the time Settings can start a delete, the cover and the
Meals sheet have closed and their stops have run.

No root stop waits on a request to answer: the telemetry actor runs
`setEnabled` while a flush is suspended, and a cancel returns at once.
The lookup's `stop()` waits for its cancelled asks to end. In an ask, the
search mark, URLSession's request and MapKit's request end on cancel. The
two request gates (the lookup's, and Yelp's for the whole app) do not, but
each passes on once the ask ahead ends, and that ask was cancelled too (a
Nearby search, by the cover closing). So a transport that never answers
cannot delay the wipe, and no timer is needed.

The wipe changes the install ID; steps 5, 8 (Yelp and the
place lookup, which holds Yelp when the switch is on), 9 and 10 hold it, so
`rebuildAfterWipe()` (**new**) rebuilds them over the
location service it kept from step 8, the new client over
`successor()` of the old client's `DataTelemetryQueueStore`. Every client
shares the one `telemetry_queue` row; the successor retires the old store,
so the old client can no longer write it, and clears the row
(`DataTelemetryQueueStoreTests`; `check_feature_rules` allows one
`DataTelemetryQueueStore(` call in shipped code, so the root cannot build
a second store beside the successor). It clears the row before it reads
the new id. It also starts one task per wipe that, once the cancelled
attest task has ended, clears the attest state (`AppAttesting.forget()`).
A rebuild that throws keeps that task, so "Try again" waits for the same
clear, and the new registration starts only after it
(`AppEnvironmentTests.aRetriedRebuildClearsOnceBeforeTheNewRegistration`
runs the root's own rebuild, the retry included). The next wipe starts
a clear of its own (`eachWipeClearsBeforeItsRegistration`). A read that
throws leaves every old sender stopped; the rebuild throws and the shell
shows the restart screen (3.2). It hands the shell
`old.replacingInstallBound(places:placeLookup:telemetry:)` (**new**, public, in
`FeatureDependencies`): the fields stay internal, so the root never reads
what it hands the features. It also starts a new `AttestRegistration`
with the new id after the clear (the attestor runs one registration at a
time). Without it, Yelp searches go without attest headers until the
next launch, since the stored key belongs to the old install.

**Install-bound state.** Anything stored between launches that belongs to
one install carries that install's tag, `InstallTag` (WSIEServices): the
SHA-256 of a fixed prefix and the install id, never the id itself, since
some of this state outlives the wipe. A reader drops stored state whose
tag is not the current install's, and state with no tag (written by an
older build) counts as a mismatch. The clears in the wipe path are best
effort; the tag is the guard, so a clear that fails cannot carry one
install's state into the next, nor can an uninstall that leaves the
Keychain behind. A write is bound too: the attest client writes only
while the stored state still carries the install tag it read
(`AttestStateSlot`, its only way to the store), so a call of the old
install that resumes after the wipe (a failed assertion, a refusal, a
registration) cannot replace the new install's state.

The tag hides the id, not the link. The Keychain item also keeps the old
`keyID`, which the server has on record against the old install id. It
is never sent under another install: the client signs nothing with it
and registers it under no other id. A `prepare` under the new install
replaces it, but `prepare` does nothing with no edge config or where App
Attest is unsupported, so after a failed clear the old `keyID` can stay
in the Keychain. With the Yelp switch off, every launch tries the clear
again.

A wipe or a reinstall also ends a running attest back-off
(`rejectionBackoff`), with the old key. Keeping it would need an
identifier that outlives the wipe, which this rule forbids. The server's
limits are the guard: its global caps, and its per-IP limits once they
are relied on (`supabase/README.md`, setup step 4).

Today two stores hold such state:

| Store | Kept in | On mismatch | Check |
|---|---|---|---|
| Attest state (`AttestState`, through `AttestStateStoring`) | the Keychain, which outlives the wipe and an uninstall | treated as absent: no headers from the old key, a new key registered under the new id, the old back-off gone with the old key; a late failed assertion or refusal of the old install leaves the new install's state alone | `AppAttestClientTests.anotherInstallNeverUsesTheOldKey`, `stateWithNoInstallTagIsNotUsed`, `theBackoffBelongsToItsInstall`, `aLateRefusalOfTheOldInstallKeepsTheNewKey`, `aLateFailedAssertionOfTheOldInstallKeepsTheNewKey`, `aLateWriteOfTheOldInstallKeepsTheNewState` (each write in `prepare`), `theSlotWritesOnlyOverTheTagTheCallerSaw` |
| Telemetry queue (`TelemetryQueueSnapshot`, through `TelemetryQueueStoring`) | the store's `telemetry_queue` row | dropped on load and the row cleared, so no old event goes out under the new id | `TelemetryTests.aQueueAnotherInstallStoredIsDropped`, `DataTelemetryQueueStoreTests.aRowTheWipeLeftIsNeverSentUnderTheNewID` |

`check-hygiene.py` fails on any other storage protocol (a name ending in
`Store` or `Storing`) declared in WSIEServices until it is added to its
allow list, with a reason that names its install tag or says why it holds
nothing bound to an install. It is a name check and not complete: it
misses a protocol named any other way, a concrete type with no protocol,
a store in any other module (WSIEData, WSIEFeatures, the app), and a
listed store that stops tagging. Review owns those cases.

### 2.2 One model per flow

All `@Observable`, main actor (WSIEFeatures has `.defaultIsolation(MainActor.self)`, `Package.swift`).

**`DecideModel`** (A):

```swift
enum DecideState {
    case home(firstLaunch: Bool)
    case asking(AskedQuestion)              // So far row: answers in session.actions; no .choose or .refine
    case revealed(RevealState)
    case noDishes(NoDishes, canUndo: Bool)
}
struct RevealState {
    let recommendation: Recommendation      // after a tile swap, the engine's new one (G1)
    var notice: RevealNotice?               // .noStrictImprovement(closest: DishPick?), .updatedForRestrictions
}
```

Engine calls are synchronous on the main actor (2.3), so there is no
working, pending or refining state. `RefineResult.noStrictImprovement(closest:)`
becomes `notice`; the closest pick (if any) shows as a tile whose tap
calls `session.choosing(closest.dish.id)` (G1). That tile is tagged
"Closest match" in place of its cuisine; a dish already in "Or maybe"
leaves that row, so it shows once. The chip tapped leaves the row
with the `errorShown` haptic, and VoiceOver hears "Nothing fits that
better."; no sentence shows. The dish stays and does not replay, and the
chip returns with the next dish (it could change nothing more for this
one).

No dish fits never follows an answer: answers only rank, and only
restrictions and the refine chips remove dishes (engine-spec). So the state
offers "Nothing fits." with "Undo" (the refine that ran out of dishes) and
"Edit restrictions" when `canUndo`, else "Nothing fits your restrictions."
with "Edit" (DesignDoc, Empty and error states).

**`NearbyModel`** (B), one per `NearbyRoute`:

```swift
enum NearbyPhase {
    case asking(LocationNeed)               // ask screen before any prompt
    case searching(previous: NearbyState?)  // after results: their card, skeleton rows for the places; else the loading screen (skeleton rows only)
    case shown(NearbyState)
}
```

| `NearbyState` (Services) | Screen |
|---|---|
| `.results(r)`, `r.source == .yelp` | map + up to 3 rows + Yelp attribution (`WSIEYelpAttribution`: the full line with stars, count and logo, or the link-only form for a place with no rating or count) |
| `.results(r)`, `r.source == .apple` | same, under the tag "Apple Maps"; no rating line |
| `.results(r)` | title "Places for {r.matchedTerm}", the one title, the term written with its capitals by `TermSpelling` ("Thai basil chicken"; the search itself gets the lower-case term); on a rung > 0 the term is broader (another name for the dish, or its cuisine), which shows the dish's own name found nothing (D8) |
| `.results(r)`, refine chips | Closer, Cheaper and Open now only when in `r.supportedRefinements`, what the provider that answered can apply: Yelp all three, Apple Closer alone |
| any `.shown` state, a refinement in force | a tag per refinement (`NearbyModel.tags`): over the rows, or under a state's title. A button, "Remove Closer", that takes it off (`NearbyModel.remove(_:)`); plain when applied or when no provider answered, struck with VoiceOver value "not applied to this search" when in `r.unappliedRefinements` |
| `.results(r)`, `r.unappliedQualifiers` not empty | a struck tag per diet word over the rows, under its label in the restrictions list ("Halal"), with the same value; not a button |
| any other `.shown` state, a step to undo | an "Undo" chip |
| `.empty` | "No places" state (D8) |
| `.offline` | offline symbol, "Offline", "Try again" |
| `.locationNeeded(.notDetermined)` | ask screen, then `location.requestAuthorization()` |
| `.locationNeeded(.denied / .restricted / .unavailable)` | Location state; a way to type a place always offered (denied: the field itself) |
| `.locationNeeded(.placeNotFound(t) / .placeLookupFailed(t))` | type-a-place sheet with `t` kept |
| `.providerDown` | No places service answered state |

The model keeps an undo stack of `(NearbyRequest, focus: Place.ID?)`.
Closer, Cheaper and Open now call `NearbyRequest.refined(_:current:)`;
Open now is a toggle, and a tap while it is on turns it off. A refine
chip that would not change the search, or that the provider cannot apply,
is hidden. Closer and Cheaper chips only go further; the tag takes any
refinement off. The filters outlive a relaunch and the undo steps do not, so every refinement
in force has its tag wherever a search's outcome shows: a tap takes it off
and searches again, with an undo step
(`NearbyModelTests.everyRefinementHasATagThatTakesItOff`).
"Another place" moves `focus` with
`PlaceResults.place(after:)` and does not search; it shows only when
there are more places than rows. The rows show 3 places starting at
`focus`, in wrap order (PROGRESS: up to 3 places and 3 pins in v1).
Results pin the search to their resolved origin, so a refinement or Undo
asks neither the location nor the geocoder again. Typing a place or "Use
my location" starts a new search with no refinements and clears Undo.
Searches are async, each in a task the model owns: a result for a request
the user has since replaced is dropped, and closing the cover cancels the
search in flight (`NearbyModelTests`). A save or unsave bumps
`events.mealsChanged` once the write succeeds, never when it throws. The
model starts from `restored` (2.5, "Nearby's slot"); a typed origin needs
no location, so it skips the ask screen. Each time the filters or the
chosen origin change, it hands the new `NearbySaved` to `save` once; a
pinned origin, Another place, a retry or an Undo that lands on the same
value saves nothing. The type-a-place sheet stays up while its search
runs, "Search" busy; the answer closes it unless the place was not found
or the lookup failed. A typed place not found, or a failed lookup, opens
the sheet with the text kept, also after a relaunch from `restored`; any
other search (a refinement, Undo) leaves the sheet as it was. When the app comes back to the front on location denied or
restricted and location is now allowed, the search runs again
(`becameActive`); otherwise nothing changes. That includes the ask
screen: the system prompt sends the app inactive and back, and "Use my
location" already runs the one search. `errorShown` plays when the
problem shown changes: a search keeps the problem it started from
(`errorKey(of:)`). A search started while another runs keeps the screen
the first one started from behind the spinner. "Try again" (`retry`)
runs the same search and shows only on location unavailable, offline
and service down. The search cache (`PlaceCache`) never
holds those: offline and location end the search before any provider,
and a provider failure is not stored. So "Try again" always asks again;
a retry of a search that did answer is served from the cache, which is
meant.

**`MealsModel`** (C): `segment: .saved | .history`, `saved: [SavedMeal]`,
`history: [MealHistoryEntry]` (`MealHistoryRepository.defaultLimit`),
`places: [PlaceRef: Place]` filled by `placeLookup` (G3, D9), in memory
only; a ref with no entry is a dish-only row. Each saved row on screen
asks for its ref once per load (`lookUp`): a ref counts as asked only once
a lookup for it finished un-cancelled, and calls that overlap all reach
the lookup, which joins them into one ask per ref (R4). An answer from an
earlier load is dropped, and each load drops places older than
`PlaceCache.defaultLifetime`, so a row off screen keeps no old Yelp
content, and lets rows ask again, even if its read fails; a cancelled
ask stores nothing and asks no further ref, and the row asks again when it shows. `resume()`, on open
and each time the scene becomes active: until a read went through it
reads the store first, so the rows show at once; then it resumes the
lookup, and only then may rows ask (`lookupsOpen`, then a new read on
each later call). A later call drops aged places before it waits for the
lookup, so none shows after a long suspension. One read per call, so a
failing store shows its error once. One rule (`MealsPlaceLine.of`)
decides a place's line: a Yelp place shows only with a Yelp business
link, stars and a review count (5); missing any one, with the Yelp
switch off (2.1), or for a source with no rule, the row is dish-only. An
Apple place shows the "Apple Maps" tag. Directions shows only when
`DirectionsLink` has a URL, and its haptic plays once Apple Maps opened;
a second tap for the same place while Apple Maps is opening does
nothing. A place with no price, category or address (blank counts as
none) has no line under its name.
A failed read after the first keeps the rows and offers "Try again" on
the error line. The model holds a failed read (`loadFailed`) apart from a
failed act (`actFailure`): only a read that goes through clears the first,
the next act clears the second, and both lines show if both hold. Remove
has no undo: saving again makes a new meal and a new `saved` event.

*Rows built.* Each list is a plain `VStack` over a window of its rows
(`MealsList`, `MealsWindow`), not a lazy stack: rows in a `LazyVStack` failed the
Dynamic Type audit, and the same rows in a plain one passed (DesignDoc §6).
A plain stack builds every row it is given, and History alone may hold 500,
so the window opens at one page of 20 and grows by a page when the last
built row comes on screen. Why 20: the shortest row is the 44 pt "More"
button and the 24 pt gap, 68 pt, so the tallest phone toured (956 pt)
shows at most 14. Each segment has its own count. A reload keeps it, held
to the rows left and never under a page, because every Remove and answer
reloads; only opening the sheet goes back to one page. A row is on screen
when `onScrollVisibilityChange` says half of it shows; only then does it
have a key to ask for its place under (`lookupKey(for:onScreen:)`).

**`SettingsModel`** and **`RestrictionsModel`** (D): restrictions as
`RestrictionSettings`, preset rows from `catalogue.vocabulary.restrictions`
(`DishCatalogue/Vocabulary.swift`), each custom entry checked live with
`engine.checkEntry(_:)` → `[EntryPart]`.

### 2.3 Where engine calls run: the main actor (D14)

Engine calls run on the main actor, called directly: no helper, no task,
no request numbers. Measured 2026-12-13 on the build PC (release build,
bundled catalogue of 470 dishes, no restrictions, 60 seeds, a scratch
harness outside the repo, not committed):

| Step | History empty: median / max ms | History at `historyMax` (1,000 events): median / max ms |
|---|---|---|
| `startSession` (first question choice) | 0.40 / 1.14 | 2.85 / **4.35** |
| `answering` | 0.66 / 1.64 | 0.51 / 1.37 |
| `recommendNow()` at start | 1.17 / 1.35 | 0.92 / 1.47 |
| `refining(.lighter)` | 0.51 / 1.02 | 0.36 / 1.00 |
| `undoing()` (replays every action) | 3.83 / 4.86 | 2.90 / 7.43 |
| rebuild (2.5): new session + replay | 3.68 / 4.35 | 6.19 / 8.63 |

`wsie-sim --quick` (1,000 dishes, empty history): mean 1.06, max 2.64 ms
a step. Debug builds run 10–25× slower (answering max 28, undo max 120).

The worst named step (question choice at start, full history) is 4.35
ms, under 5 ms. Undo and rebuild pass 5 ms at the history cap and stay
on the main actor too (7.3): undo is one tap; rebuild runs before the
first frame or as the Restrictions sheet closes. `dish_shown.milliseconds`
from TestFlight gives phone numbers. Data calls also stay on the main
actor (`WSIEDataModule.swift`, "Isolation model").

Guard (owner engine): `WSIESim.Timing` (`Sources/WSIESim/Gates.swift`)
gains a 1,000-event history, `undoing()` and the rebuild replay. It runs
each act 3 times and keeps the lowest, then prints the slowest act as
`timing.stepMaxMs` and `timing.replayMaxMs` (not the max over all
samples); `quality-gates.json` gates both in the `linux` job (`swift run
-c release wsie-sim --gates quality-gates.json`). Owner engine. The engine
PR sets the first bounds at 2 × a local release max, since no CI run had
measured them; the engine resets them to 2 × the most of the first 10
`linux` runs on main, and removes the gates once device timing replaces
the runner bound (engine-spec section 7, "Timing").

### 2.4 When each learning event is logged

`sessionId`: a lowercase UUID per engine session. `mode`: the act that
began the session, kept in `SessionStart.mode`: guided for "Help me
choose", instant for "Just tell me". Not `Session.mode`, which stays
guided when "Just tell me" changes nothing (one dish passes, or none).
`slot`: always nil, since no engine code reads `HistoryEvent.slot`; owner
engine, changes when learning reads it.

| User act | Data call (WSIEData) | Engine kind | Telemetry (`TelemetryEventType`) |
|---|---|---|---|
| Session starts asking | `settings.setPreviousOpener(question.id)`, after `SessionStart` has read the old value (2.5) | — | `session_started` |
| Question answered | — | — | `question_answered` (`questions`) |
| Primary dish card on screen (the reveal has settled, `.wsieRevealSettled`, which shortens under Reduce Motion; at once for a still reveal), once per dish per session | `events.record(.impression, dishId:sessionId:mode:)` | impression | `dish_shown` (`mode`, `first`, `milliseconds` since session start) |
| Alternative tile seen (`DecideTileSight`: half of it in the scroll view's visible region and half above the pinned bar), once per dish per session | `events.record(.impression, …)` | impression | — |
| Alternative tile tapped | — (`session.choosing`, G1) | — | — |
| "Not this" chip | `events.record(.rejected, dishId: <the dish>)` | rejected | `dish_rejected` |
| Any other dish chip | — | — | `dish_refined` |
| "I'm having this", once per session and dish: a later tap opens Nearby over the same entry and writes and sends nothing | `history.recordOnce(dishId:sessionId:mode:)` (writes `accepted` in the same transaction) | accepted, only when `isNew` | `dish_accepted`, only when `isNew`; with it, `guided_completed` once per guided session, however many dishes it accepts |
| Bookmark on reveal | `savedMeals.save(dishId:place: nil, sessionId:mode:)`; `saved` only when `isNew` | saved | `meal_saved` |
| Bookmark on a place row | `savedMeals.save(dishId:place: place.savableRef, …)`; hidden when `savableRef` is nil | saved | `meal_saved` |
| Unsave | `savedMeals.remove(dishId:place:)` | — (the event stays) | — |
| Places shown | — | — | `places_shown` (`source`, `rung`, `milliseconds`) |
| Directions | `events.record(.directions, …)`, then `history.attachPlace(ref, to: route.historyEntryId)` | directions | `directions_opened` (`source`), only when Apple Maps opened |
| Provider link opened | — | — | `place_opened` (`source`) |
| "Did you eat it?" Yes | `history.confirm(id, ate: true)` (logs `confirmedEaten` only if `mayLearn`) | confirmedEaten | `meal_confirmed` |
| "Did you eat it?" No | `history.confirm(id, ate: false)` | — | — |
| Remove (Meals history row) | `history.remove(id)` | — (the events stay) | — |
| Directions (Meals saved row) | — (not a session choice: no event, no `attachPlace`) | — | `directions_opened` (`source`) |
| Leaves a guided session with no reveal (Start over, or the snapshot expires) | — | — | `guided_abandoned` |
| Reset taste | `store.resetTaste()`; snapshot cleared | — | — |
| Forget this dish (Meals row, after one confirmation) | `events.forgetDish(dishId)`; snapshot cleared; `tasteErased += 1` | — | — |

Impressions come only from the view's `model.dishDidAppear(_:)`, never
from model code that runs before the dish shows (the old prototype's bug,
PLAN); the model keeps a `Set` of ids logged this session. A reveal that
ends under a sheet or the Nearby cover (a rebuild under a closing
Restrictions sheet) is not on screen: it logs when the router clears
both, through `model.coverDidClose()`, never on a timer. A write error
is logged. When the write is the act (a session start, "I'm having
this", the bookmark, the intro flag, a confirm), a failure changes
nothing on screen and plays `WSIEHaptics` error feedback; a write beside
an act (an event, the snapshot) never blocks it
(`DecideFailedWriteTests`, through the data layer's fault hook). A nil
`TelemetryEvent.init?` is a bug: `assertionFailure` in Debug, dropped in
Release. Dish ids go through `knownDishIDs.id(_:)` only.

No act on the reveal (a chip, a tile, Undo, the bookmark, "I'm having
this", Start over) runs before the reveal has settled uncovered, or while
a sheet or the Nearby cover is over it, so none logs an impression,
`dish_shown` or `dish_accepted` for a dish not yet seen, and a second tap
as Nearby opens does nothing: it cannot change or end the session Nearby
was opened for. One rule holds every act of every Decide screen to this
and to the revision below (`DecideModel.takesAct(on:)`), and a new act
starts with it. On the reveal the view also takes no tap
while an act may not run, and VoiceOver skips those controls until the
reveal has settled
(`DecideModelTests.noRevealActRunsBeforeTheRevealHasSettled`,
`noRevealActRunsUnderASheet`).

"I'm having this" is one decision per dish and session. The rule sits in
the store, not in the model: `MealHistoryRepository.recordOnce` looks for
the session's entry for the dish in the transaction that would add one,
so it holds for every caller and across a relaunch, which keeps the
session's id. An answered entry is reused; one removed in Meals no longer
counts, so the next tap adds one (`MealHistoryRepositoryTests`,
`DecideModelTests.havingThisAgainReopensNearbyOverTheSameEntry`).

`guided_completed` belongs to the session, not to the dish: the model
sends it with the session's first accepted dish and keeps that in the
snapshot, as it does the dishes sent as `dish_shown`
(`DecideModelTests.aGuidedSessionCompletesOnce`).

Every `DecideModel` act a view sends names the screen it was drawn on.
`DecideModel.revision` counts
the screens shown, home too; the root hands each screen its revision as a
value, each act passes it back (`on:`), and the model refuses an act whose
screen has been replaced (`isShowing(_:)`). So a late second tap never
answers the next question, starts a second session or acts on a dish not
yet seen. A tap on a screen already drawn is that screen's own. A refine
that found nothing better keeps its screen, so the model also refuses a
second tap on its chip (`refusedRefinements`). A refused act is silent; only one that ran and failed plays the
error haptic (`DecideActResult`). A new act takes `on:` and joins
`DecideModelTests.LateAct`, which every rule here is tested over, or has
its own test if a reveal cannot take it (`anActOnAReplacedScreenDoesNothing`,
`aDoubleTapStartsOneSession`,
`aLateSecondTapLeavesTheNextQuestionUnanswered`).

A tile counts as seen by the part of it above the pinned bar.
`WSIEPinnedActionLayout` gives its content the bar's top
(`wsiePinnedBarTop`, nil at accessibility text sizes, where the action
scrolls with the page and covers nothing, and minus infinity until the
bar is first measured, so no tile counts as seen before then), and
`DecideTileSight` needs
half the tile in the scroll view's visible region and
`WSIEPinnedBar.isSeen(frame, barTop:)`, which asks for half above the
bar. Test:
`DecideTileSightTests` (a tile under the bar is never reported).

### 2.5 Rebuild: one path for relaunch and restriction changes (D4, D15)

`DecideModel.rebuild()` (A) is the only code that remakes a session. It
never trusts an encoded context. Its inputs are the user's acts, as the
model keeps them (`[SessionAction]` in the order made; Undo pops the
last), and the session's start:

```swift
struct SessionStart: Codable, Hashable {    // WSIEFeatures/Decide, A
    let mode: SessionMode           // the act that began it (2.4)
    let seed: UInt64
    let previousOpener: String?     // read before this session stored its own opener
    let timeZoneId: String
    let temperatureC: Double?
}
```

A session starts live with `let input = try
store.startSession(timeZone:seed:temperatureC:)`. `SessionInput`
(WSIEData) holds the context and the mark as one value; only the store
makes one (its initializer is internal), so no caller holds a context
without its mark. The model takes it apart at once: `input.context`
starts the engine session, which keeps it, and that session, its id and
`input.mark` become one value for the session's life (`LiveSession`,
private to `DecideModel.swift`), so "Start over" drops all three. Only
two things make one: a `SessionInput` (a live start, a rebuild or a
restore) and a step of the live one, which keeps its id and mark. `show`
takes only that value, so no session that read a different history can
show, save or log against the live mark, and no check at run time is
needed (`DecideModelTests.everyRebuildKeepsTheStartsMark`,
`twoModelsOneStoreOnlyTheNewerStartSaves`).
Nothing stores `input`, so no second copy of the context can drift from
the session's own. Each save passes the mark to the store, which keeps
it in the snapshot row.

**Where a restored session's mark comes from.** From the session's own
snapshot row: `SessionSnapshot.mark`, which the store keeps beside the
bytes, the mark's one stored copy (`HistoryMark` is not `Codable`, so
the bytes cannot hold another). It loads back equal to the live mark:
the live start takes its time as the row stores times. A restore never
takes a new mark. A new mark is a live start: it would read the events
this session wrote after it began (its own impressions and acts), so
the rebuilt session would differ from the saved one, and it would end
the very session being restored (2.5, "History as of the start"). The
loaded mark is always the newest live start's: `load()` returns a row
only when its `start_seq` is the newest, and a save under any other
mark writes nothing.

1. `var input = try store.sessionInput(asOf: snapshot.mark,
   timeZone:seed:temperatureC:)`: restrictions and custom text fresh
   from the store; `now` the session's start; the history, event for
   event, what the live start read; `input.mark` is `snapshot.mark`.
2. `input.context.previousOpener = start.previousOpener` (a public `var`
   on `SessionContext`, `DishEngine/Context.swift`).
3. `engine.startSession(context:)`, then each act through `answering`,
   `refining`, `recommendNow` or `choosing`, in order. The model keeps
   `input.mark` with the rebuilt session, as at a live start.
4. An act that changes nothing (`answering` and `recommendNow` return
   the same session, so `actions.count` does not grow; `refining` gives
   `.noStrictImprovement`; `choosing` gives nil) is dropped from the
   session but kept in the model's list, so loosening a restriction later
   brings it back. A drop is an act that changed the session when made
   and changes nothing now; any drop sets `notice =
   .updatedForRestrictions`, on a rebuild, a restore or an Undo. No
   sentence shows: a rebuild or an Undo with a drop plays the reveal (a
   rebuild's waits until the Restrictions sheet has gone), and VoiceOver
   hears "Updated for your restrictions." before the dish. A restore
   shows its dish still. The opening "Just tell me" is kept even
   when it changed nothing live (one dish passes, or none), so it is no
   drop then. After a restriction change most answers drop and the user
   answers again; expected, not a bug (D17).

Why the mark and step 2: else the session's own opener is
`previousOpener`, which the planner skips as a first question
(`Planner.swift:170`), and its own impressions are in history. Measured
(same harness): a plain fresh context reached the same step in 0 of 60
sessions; one set back to the start in 60 of 60.

**A rebuild that cannot read** fails closed: the hard filter runs before
anything shows, so no session built under the old restrictions may stay
on screen or take another act. When `sessionInput(asOf:)` throws after a
restriction change, the model leaves the session as Start over does
(snapshot cleared, `guided_abandoned` if a guided session showed no
dish), home shows, the model announces "Something went wrong." to
VoiceOver (D7's line; no copy names this case), and the root plays the
error haptic when `DecideModel.failedRebuilds` changes; no sentence
shows. `DecideArea.root` is keyed by its model, so the new model that
Delete everything brings is a new view, and no counter is compared across
two models. An Undo that cannot read changes nothing and returns false
(`DecideFailedWriteTests.aRebuildThatCannotReadLeavesTheSession`,
`anUndoThatCannotReadKeepsTheScreen`).

**History as of the start** (data layer). The event log shrinks only at
a live start and on the three erases (Reset taste, Forget dish, Delete
everything: user acts); every other write appends, and a launch deletes
nothing. `startSession` is one write transaction, in this order: the
age prune (engine-spec 6), the count cap down to `historyMax`, a clear
of the snapshot row (Nearby origin included) and a bump of
`settings.live_start_seq`, the mark, then the history read through the
mark. Both trims run there and nowhere else, before the read. The
mark holds the start time, the newest event id, the new
`live_start_seq` and the build's read rule.

A live start ends every earlier session: none can be restored or saved
after it, so no restorable session read a row its trim deletes. The data
layer holds this itself. `sessionSnapshot.save(_:epoch:mark:)` throws
`SaveError.endedSession` and writes nothing unless `mark` is the newest
live start's, and `load()` returns a row only if it was saved under that
mark; A drops the error as it drops `.staleEpoch`. Delete everything
bumps `live_start_seq` too, so no mark is the newest until the next live
start. Reset taste and Forget dish do not: the live session saves on
after them. A live start does not move the epoch or end the shell's
snapshot generation (only a wipe does), so the new session saves as
usual. An event past `historyDays` is not read; the next live start
deletes it once engine-spec 6's day rule allows.

`sessionInput(asOf:)` reads through the same mark, with the same age
window and limit, and never trims. It leaves out every event written
after the start, whatever its stamp: a `confirmedEaten` carries the
meal's chosen time, and a clock can be set back. Event ids are never
reused (`AUTOINCREMENT`), so a later event cannot fall under the mark.
Reset taste and Forget dish remove their events from the rebuild too.

Equality is promised within one build. The read also depends on the
retention (`historyMax`, `historyDays`) and on the event kinds and modes
the build knows; the mark records them as its read rule, and
`sessionInput(asOf:)` throws `HistoryMark.RebuildError.readRuleChanged`
when this build's rule differs. A treats that as a snapshot it cannot
restore: the session starts fresh. A build that changes the engine or
catalogue but not the read rule restores as usual; the D4 rebuild
handles what changed.

A live start is a write. It runs on the caller's actor, the main actor
for A, and waits for the store's writer lock, which every other write
holds for one short transaction. What bounds it: the prune and the cap
delete at most the rows written since the last live start plus the
expired ones, and the read returns at most `historyMax` (1,000) rows. Not
yet timed on a device. Owner: A; move the call off the main actor if a
device run shows a hang at a session start.

The cap's order, and why: engine-spec 6.

Storage bound: `historyMax` events plus those written since the last
live start. No hard ceiling: each row is a user act, the log passes
`historyMax` only while one session keeps being restored or rebuilt
with no new live start, and every read has its limit. Owner: data
layer. Revisit when any device, test or sim run shows a log past 10 ×
`historyMax`: then add a ceiling that ends the restorable session
instead of trimming under it. Tests: `EngineInputTests` (data), which
fail under a cap on every write, a read by time alone, a prune when the
store opens (`relaunchKeepsTheEdge`), an earlier session's snapshot kept
or saved past a live start, a rebuild across read rules, reused ids, or
a stored mark that loads back unequal. A prune from the app at launch,
the old shape, is kept out by the compiler, not a test:
`TasteEventRepository.pruneExpired` is internal to WSIEData.

**Snapshot** (bytes kept by G4; format owned by A):

| Field | Why |
|---|---|
| `version` | any other version is dropped, as the telemetry queue does. Still 1: it moves only once a build has shipped a snapshot, and none has, so a changed field makes only a developer's own snapshot unreadable, and that one is dropped too |
| `SessionStart`, the acts, and for each act whether it changed the session when made | input to `rebuild()`; only an act that applied live counts as a drop |
| `sessionId`, dish ids already logged as impressions | a relaunch does not log twice |
| dish ids already sent as `dish_shown`, in order | a relaunch does not send `dish_shown` twice, keeps `first` right, and knows a guided session showed a dish (no `guided_abandoned`) |
| whether `guided_completed` was sent | a relaunch does not send it twice |
| none: the age is G4's `saved_at` column (store clock); the bytes keep no second copy | the restore window (D5) |
| none: the mark is G4's four mark columns (`SessionSnapshot.mark`) | rebuild and save (2.5) |

No encoded `Session`, mark, context, history or restriction text is
kept. Saved on each user act (acts are taps, so no debounce), after the
act has shown, so a failed save never blocks or undoes it, and on
`.background`; restored when younger than D5's window; cleared by Start
over, by the next live start (`startSession`), and inside the Reset
taste, Forget dish and Delete everything transactions (G4). A restore
clears it and shows home, as for another `version`, when
`sessionInput(asOf:)` throws `HistoryMark.RebuildError.readRuleChanged` (an update changed how
history is read since the start); any other failed read keeps it. If
Start over's `clear()` fails, the screen still goes home with no error
haptic (leaving, the act asked for, is done on screen, and the person can
do nothing about the fault), the snapshot of the session they had stays
for a relaunch inside D5's window to restore, and the next live start
clears it (`DecideFailedWriteTests.aFailedClearStillGoesHomeAndTheNextStartClears`).

Epoch: the shell hands each area model a reader,
`readEpoch: SnapshotEpochReader` (`@MainActor () throws ->
SessionSnapshotRepository.Epoch`, in `Shell/AppShell.swift`), through
`DecideArea.makeModel(deps:router:events:readEpoch:)`; the Nearby
cover's saves go through the shell, which takes a reader for each cover.
The model calls `readEpoch()` before every write and keeps no copy: it
passes the result to `save` (not in the bytes) with the live session's
mark (`LiveSession.mark`), and every other write (events, history,
bookmarks, the opener, the intro flag, Start over's `clear()`, and the
live start, since `startSession` trims the log and clears the snapshot)
goes ahead only when the call returns; it never calls
`sessionSnapshot.epoch()` itself. The readers of one
install share one cached epoch, read from the shell's store. The shell
reads it when it hands out a reader and none is cached, so the epoch is
pinned at launch (or at the rebuild after a wipe), before any later
save. A read that throws leaves it empty, so the next call reads again
and one failed read costs at most one write, not the rest of the run.
Only Delete everything moves the epoch, and only through the shell, so a
read that comes late still gets the launch's epoch. Once the wipe of Delete
everything has gone through, before the rebuild, the shell ends the
generation: every reader handed out before throws `SaveError.staleEpoch`
for ever, even one that never read, so a replaced model can never take
the new install's epoch and writes nothing. This covers the rebuild a wipe sets off:
Delete everything clears the restrictions, so `restrictionsChanged`
rebuilds the pre-wipe session, and its reader refuses; so does the
reader of a model the shell keeps behind the restart screen because its
rebuild failed. The new models
get new readers. A save after Delete everything throws `staleEpoch` and
writes nothing; A drops the error, and the live session stays on screen
unsaved. Once a newer live start has run, the store refuses a save under
an older mark (`endedSession`), and A drops that error the same way.
Reset taste and Forget dish do not move the epoch, and nor does
a live start. A relaunch that restores a
`SessionSnapshot` saves under the reader's epoch too: the store holds
only the current install's snapshot (Delete everything clears it), so
its `epoch` is the same one.

Residue: Start over (`clear()`), the clear at a live start, each save,
and the shell's `saveNearby`/`clearNearby` for Nearby's slot (below) are
plain writes, so the bytes they remove or replace, a typed Nearby origin
included, stay in the `-wal` until the next erase or the next open. Only
the three erase paths empty it at once.

**Nearby's slot.** The snapshot holds A's state only. Nearby's own state
(its filters and origin) is B's, so it has a slot of its own, which the
shell owns: Directions sends the person to Apple Maps, and the app may be
killed there.

- **What B hands over.** `NearbySaved` (B's type, `Nearby/NearbySaved.swift`):
  a small `Codable` value with its own `version`, holding the filters and
  the origin, `.currentLocation` or the typed place. No `Place`, no
  coordinates and no Yelp content, which may not be stored. B calls
  `save` each time the value changes, and gets the last one back as
  `restored` when the cover is built (3.2).
- **The typed place** is the person's own text. It is stored only on the
  phone, in the app's store, never sent in telemetry or to any server,
  and goes with Reset taste and Delete everything (and with every other
  clear below). Like the rest of the store (notes, custom restrictions,
  history), it is in the phone's own iCloud or computer backup; no file
  in the app opts the store out of backup today.
- **Where it lives.** The shell wraps the value in `NearbySlot`
  (`Shell/NearbySlot.swift`: the value's version, the session id, the
  history entry id and the dish id) and hands the JSON bytes to
  `SessionSnapshotRepository.saveNearby(_:epoch:mark:)`, which keeps them
  in their own one-row table, `nearby_snapshot`. WSIEData never reads the
  bytes. Each cover saves under the reader the shell took when it opened
  (see "Epoch" above), so a save after Delete everything throws
  `staleEpoch` and writes nothing. Each save also names the route's
  `historyMark`, the live start of the reveal the cover came from, so a
  save after a newer live start throws `endedSession` and writes nothing,
  and `loadNearby()` returns only the newest live start's bytes.
- **When it goes.** The slot lives exactly as long as the cover:
  - the cover closes, by any path (`AppRouter.nearby` tells the shell);
    every sheet closes the cover first (`AppRouter.present`), so a
    restriction change (the Restrictions sheet), Reset taste and Forget
    dish (Meals) and Delete everything (Settings) all find it gone;
  - the cover moves to another route: the new cover starts empty;
  - `SessionSnapshotRepository.clear(db)` deletes it with the snapshot,
    so Start over, the live start and the Reset taste, Forget dish and
    Delete everything transactions clear it even if the cover were open;
    a new session starts from Decide, with the cover closed.
  The slot dies with the install: the wipe deletes it, the epoch refuses
  a late save, and it is never written under a new install.
- **Restore.** At launch, after `DecideArea.makeModel`, the shell loads the
  slot and asks A for `DecideModel.restoredRoute(for: historyEntryId)`:
  the route over A's restored reveal, or nil (A owns the body). It reopens
  the cover only when the slot's version is this build's
  `NearbySaved.version` and the route's session, history entry and dish
  all match the slot; else it deletes the slot. The shell never decodes
  A's bytes, and A never sees B's.

Checks: `NearbySlotTests` (each clear path, a stale epoch, an ended
session, a version mismatch, unreadable bytes, each refused restore, a
restore, and the keys the shell adds to B's value);
`SessionSnapshotRepositoryTests.nearbyRoundTrips`,
`deleteEverythingFencesNearby`, `nearbyGoesWithTheSnapshot`;
`EngineInputTests.liveStartEndsEarlierSessions`, `restoreOnlyTheNewest`;
`ResetTests`; `YelpColumnGuardTests` lists the table's columns.

Tests: `DecideRebuildTests` (A), the D4 cases (7.2) plus "nothing changed:
same step and dish for 60 seeds with a full history".

---

## 3. Contract between the shell and the feature branches

### 3.1 Folder layout

```
Packages/WSIEKit/Sources/WSIEFeatures/
  Shell/        S  FeatureDependencies, AppRouter, Routes, StoreEvents,
                   DataTelemetryQueueStore, AppShell, RootScene (switches
                   on router state), BehindPresentation, LaunchFailureView,
                   ShellIDs (ShellID, FeatureTourID), TourEndLine,
                   FeatureFixtures (the list), ShellFixtures, NearbySlot
                   (Nearby's slot, 2.5)
  Decide/       A  DecideModel, SessionStart, Decide*View, Reveal*View, DecideArea.swift, DecideFixtures.swift
  Nearby/       B  NearbyModel, NearbySaved (what the slot keeps, 2.5), Nearby*View, NearbyArea.swift, NearbyFixtures.swift
  Meals/        C  MealsModel, Meals*View, MealsArea.swift, MealsFixtures.swift
  Settings/     D  SettingsModel, RestrictionsModel, views, SettingsArea.swift, SettingsFixtures.swift
Packages/WSIEKit/Tests/WSIEFeaturesTests/
  Shell/ Decide/ Nearby/ Meals/ Settings/   (same owners)
UITests/
  TourRegistry.swift      S  (one line per state, all areas; see 3.3)
  Areas/DecideTour.swift  A  TourID.Decide ids and check closures
  Areas/NearbyTour.swift  B  …and so on for C and D
  Areas/ShellTour.swift   S  TourID.Shell (launch failure, restart needed, unknown fixture)
  NavigationTests.swift   S  opens and closes every sheet and the cover (6.1)
App/                      S  AppEnvironment, RootView
```

### 3.2 Seams per area

Each area exposes one enum in its `*Area.swift`; the shell calls only
these. The shell writes all four with placeholder bodies in phase 8.

| Area | Seam the shell calls | What the area may call |
|---|---|---|
| A | `DecideArea.root(model:)`; `DecideArea.makeModel(deps:router:events:readEpoch:)`, with `readEpoch: @escaping SnapshotEpochReader` (2.5, "Epoch"); on the model, `restoredRoute(for:) -> NearbyRoute?` at launch (2.5, "Nearby's slot") | `router.openNearby`, `router.present(.meals / .settings / .restrictions)`, `router.sheet` and `router.nearby` (read), `events.restrictionsChanged` (read), `events.mealsChanged` (read, and `+= 1` after a bookmark) |
| B | `NearbyArea.cover(route:deps:router:events:restored:save:)`, with `restored: NearbySaved?` and `save: @MainActor (NearbySaved) -> Void` (2.5, "Nearby's slot") | `router.closeNearby()`, `events.mealsChanged += 1`, `save` |
| C | `MealsArea.sheet(deps:router:events:)` | `events.tasteErased += 1`, `events.mealsChanged` (read, and `+= 1` after Remove on either list and after an answer) |
| D | `SettingsArea.sheet(deps:router:events:env:)`, `SettingsArea.restrictions(entry:deps:router:events:)` | `events.restrictionsChanged += 1`, `events.tasteErased += 1`, `await env.deleteEverything() -> WipeOutcome`, `try await env.setTelemetryEnabled(_:)` and `env.telemetryEnabled() -> Bool` (2.1, "The data-sharing switch"), each through a closure |

`check_seams` (`scripts/lint_design.py`) holds this table to the code: each
`Area.name(labels:)` in a row is a `static func` of that enum in its
`*Area.swift` with those labels, in order, and each `static func` there
that is not `private` or `fileprivate` is in the table. It reads names and labels only, not types;
the hook on `DecideModel` is not an `*Area` seam and is not checked.

**Haptics.** The shell owns the one `WSIEHaptics` player
(`AppShell.haptics`), and `RootScene` hosts it once, with
`.wsieHaptics(shell.haptics)` over every area, so the sheets and the
cover read it from the environment too. An area reads it as
`@Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?` and
calls `play`; it never makes or hosts a player. Only the app's shell
(the public init) plays; a shell from the internal init, which fixtures
and most tests use, gets a silent player that still records `lastEvent`.
A haptic confirms an act after it has run: Decide's acts return whether
they took (`Bool`, or `DecideActResult` where a failure has the error
haptic), and the view plays the act's haptic only then. An act refused
because its screen has gone plays nothing (2.4).

**Delete everything** belongs to the shell (`AppShell.deleteEverything()`,
reached through `env`, async): the root's `stopSending` (awaited; 2.1),
the wipe, the store events, then the root's rebuild. Settings leaves the
confirmation before it awaits, so a second tap on Confirm cannot start a
second wipe (`AppShellTests.aSecondConfirmDuringADeleteStartsNoSecondWipe`). It ends in one of three `WipeOutcome`s, and the person is never
told the delete failed once the wipe has gone through:

| Outcome | When | What the person sees |
|---|---|---|
| `.deleted` | wipe and rebuild both went through | every sheet and the cover close (their models hold the old dependencies); Decide on a new model, the first-launch card back (D11) |
| `.nothingRemoved` | the wipe threw; it runs in one transaction, so nothing went | Settings says "Delete failed." until the next confirmation starts; sending resumes (`resumeSending`, 2.1) and the app goes on as before |
| `.deletedRestartNeeded` | the wipe went through, the rebuild threw (the store could not give the new install id) | every sheet and the cover close, `RootScene` shows only the restart screen and the background hook saves no session: "Everything was deleted." / "The app could not restart itself. Try again, or close and reopen it."; "Try again" runs the rebuild again. The old models are never shown again, since their data is gone, and telemetry stays off (the old client went off before the wipe, and no new one was built; 2.1) |

`AppShellTests` covers the three outcomes and the order of the steps; the `shell-restart-needed` tour
state shows the restart screen.

A branch may not touch: `Shell/`, `App/`, other areas' folders,
`Package.swift`, `project.yml`, `UITests/TourRegistry.swift` lines of other
areas, `UITests/ScreenshotTour.swift`, `TourAudit`, `scripts/`. A branch
that needs a change there asks the lead, who lands it on `main` as a small
shell PR and the branch merges `main`.

### 3.3 Adding a screen, fixture or tour state without editing shared lists

- **Fixtures.** Each area owns `static let all: [FeatureFixture]` in its
  `*Fixtures.swift`. `FeatureFixtures.all` (shell) is
  `ShellFixtures.all + DecideFixtures.all + NearbyFixtures.all + MealsFixtures.all + SettingsFixtures.all`,
  written once. Adding a fixture edits only the area's file.
  `FeatureFixtures.store` lists the App Store shots' own fixtures, each the
  `store-` twin of a tour state. The tour never visits them, and the lint
  (`check_store_shots`) ties them to `UITests/StoreShots.json`
  (`docs/store/screenshot-plan.md`).
- **Tour states.** The shell registers every planned state (section 4) in
  phase 8. `TourRegistry.states` stays one array, one line per state
  (`tour_state_order` and `tour_state_names` in `tour_plan.py` read it so;
  the shard split breaks ties by its order), grouped by area under a
  comment; a new state goes at the end of its group, so groups merge without conflict.
- **Ids.** Each area's ids live in its `UITests/Areas/*Tour.swift` as
  `extension TourID { enum Decide { … } }`, mirroring
  `WSIEFeatures/<Area>/<Area>IDs.swift`. The lint check that ties `TourID`
  to the design ids is extended to these pairs (phase 8).
  The UI tests run only on a Mac, so `check_ui_test_ids`
  (`scripts/lint_design.py`) holds them to the features on every machine: a
  UI test finds an element by its id, not by its words; an area's own
  `*Tour.swift` may check words, if the area's sources hold the same
  string; every area id a test reads is declared; and the area's code uses
  every id of its `<Area>ID`. An id passed to a primary button
  is built in the tour file with `AuditPolicy.primaryID`, and no other id
  is, since the button prefixes it; pass it as `identifier:` in the
  button's own arguments, not through a variable. So a feature may reword a
  button without a change to the UI tests, and one that removes a button
  must remove its id and the step that taps it. The button that closes a
  sheet or the cover without saving is its area's `close`, whatever its
  word. Only the Mac run sees an id that moved to another screen, or one
  screen of several that lost its `close`. An `AuditBaseline.json` entry
  names its element's id and label, so a new id or a new word changes its
  entries too.
- **Weights and baseline.** `TourWeights.json` and `AuditBaseline.json`
  stay single files. State names start with the area (`shell-`,
  `decide-`, `reveal-`, `nearby-`, `meals-`, `settings-`); with sorted
  keys each area's lines sit together and merge cleanly.

State names use hyphens (the lint takes `[\w-]+`, so a dotted name is
skipped) and equal their fixture names. engine-spec ("Custom free-text
entries", step 7) names `restrictions.customNotRecognised`; it becomes
`settings-restrictions-not-recognised` in the same commit.

### 3.4 Lint, test and workflow changes the shell makes in phase 8

1. `check_feature_tour` (`scripts/lint_design.py`, beside `check_tour`):
   every `.fixture("x", ready: TourID.<Area>.<id>)` line names a fixture
   in some `*Fixtures.swift`, every fixture has one line, names are
   unique, no pending state has a fixture, the state's prefix matches the
   area of its ready id, the id is declared, each `TourID.<Area>` equals
   its `<Area>ID` enum, and `FeatureTourID.end` equals `TourID.end`;
   `.fixture(` lines count as states in `tour_state_names` and
   `tour_state_order`. `check_feature_rules` holds the lint rows of
   section 5, the `behindPresentation` rule (4.1), the one-store rule
   for the telemetry queue (2.1) and the one path for the data-sharing
   setting (2.1). `check_seams` holds the seam table of 3.2 to the
   areas' `*Area.swift`. `check_haptics_host` holds the one haptics host
   (3.2, "Haptics"), and `check_nonisolated_identifiable` the rule of 1.2
   on `Identifiable` types.
2. `TourState.fixture(_:ready:check:)` helper beside `.gallery(_:)` in
   `UITests/TourRegistry.swift`.
3. Per-configuration weights (4.3, D3).
4. `FixtureTests` in `WSIEFeaturesTests/Shell`: every fixture builds, and
   reaches the model state its table row names (4.2). Catalogue or engine
   drift then fails a fast unit test, not a 30-minute tour.
5. Tour scope and the full-tour gate (D2): `scripts/screenshots/tour_scope.py`,
   the `scope` and `tour-complete` jobs in `.github/workflows/screenshots.yml`,
   `scripts/screenshots/check_full_tour.py`, and the CLAUDE.md DoD item 4
   wording.
6. DesignDoc changes from D6, D8 and D10, in the shell PR.

---

## 4. Fixtures and the tour

### 4.1 What every fixture builds

`FeatureDependencies.fixture(_ overrides:)` (**new**, `#if DEBUG`, shell)
starts from these and each fixture changes only what its row says:

| Part | Default |
|---|---|
| clock | `WallClock.fixed` at a Tuesday 12:30 in `TimeZone(identifier: "America/New_York")`, the same instant as a `FixedClock` for Services |
| store | `DataStore.inMemory(clock:makeInstallId:)` with a fixed id, a lowercase UUID (the only shape `InstallID` takes) |
| store faults | none armed: `deps.store.faults` (`StoreFaults`, below) is there and passes every call |
| engine | `Engine(catalogue: .bundled())`, seed fixed per fixture |
| places | `RestaurantSearchCoordinator` over `FixtureProvider.yelp()`, `FixtureProvider.apple()`, `FixedLocationService(authorization: .authorized)`, `FixedGeocoder()`, `FixedReachability(online: true)`, `PlaceCache()`, `SearchActivity()`. Each fixture provider supports the refinements its real provider does and leaves the same diet words unapplied, by the same rule (`supportedRefinements`, `unappliedQualifiers`; `FixtureProviderTests`). With `parts.asksYelp` false, search and the place lookup ask Apple alone, as with the Yelp switch off (2.1). |
| directions | `RecordingURLOpener()` |
| map | `MapSurface.plain`: the pins spread over `surfaceSunken`, north up and east right, no text, no network (`Nearby/PlainMap.swift`). Every element of a fixture's screen is then ours, and the audit reads the same screen each run. A fixture whose row below says so draws Apple's map |
| telemetry | `RecordingTelemetry()` |
| attest | none (`NoAppAttest`, never reached: no `YelpEdgeProvider`) |
| place lookup | `FixturePlaceLookup()` over `PlaceFixtures` (`.recorded`) |
| intro | done (`FixtureParts.introDone`), so Decide behind every sheet and cover shows its plain home |

**Store faults (the test hook).** A state or test for "a read or write
throws: nothing on screen changes, the error shows" makes the real store
throw; it never fakes the failure in model state. `StoreFaults`
(`Sources/WSIEData/StoreFaults.swift`) sits at `AppDatabase`'s entry
points (`read`, `write`, `erase`, `write(erasingIf:)`; the writer is
private), so the real repositories, SQL and transactions run and only
the planned call fails:

- `deps.store.faults?.arm(.read, repeats: true)`: every read throws
  until `disarm()` (a load error). `arm(.write)`: the next write throws
  once (a failed act). `skip: n` lets n calls of that access pass first;
  `code:` is `.diskFull` (`SQLITE_FULL`, the default) or `.ioError`
  (`SQLITE_IOERR`), thrown as GRDB's `DatabaseError`, as on a device.
  `faults.thrown` counts the faults thrown, so a test can tell the store
  threw.
- A read fault throws before the read. A write fault throws inside the
  transaction after its statements, so the whole write rolls back and an
  erase's log scrub does not run. `StoreFaultTests` holds this for the
  writes of more than one statement (a save with its `saved` event, a
  choice with its `accepted` event, "Forget this dish") and shows each is
  one write.
- A fixture builds its data first, then arms. Only `DataStore.inMemory`
  has the hook; the store on disk has `faults == nil`, and `package`
  access keeps `StoreFaults` and `DataStore.faults` out of the app target.

The root reads `-uitest-fixture <name>`: `gallery` goes to
`WSIEGalleryRoute` (`App/RootView.swift`), other names to
`FeatureFixtures`, an unknown name to a "No fixture named …" screen that
fails the tour on its ready id. All fixture code is `#if DEBUG`; the lint
holds `FeatureFixtures` to `#if DEBUG`, and the CI step "Release build has
no gallery or fixtures" proves it on the binaries.

A state that people see in a sheet or the cover is screenshotted there.
Its fixture builds the model, checks the state, then sets the route on a
fixture `AppShell` (`shell.present(_:fixture:)` or
`shell.openNearby(_:fixture:)`) and returns `RootScene(shell:)`, so the
sheet height, safe areas and large text are those of the real
presentation. Every view that presents a sheet or cover applies
`.behindPresentation(_:)` before it (the lint checks this), which takes
the screen underneath out of the accessibility tree. Settings applies it
too to its home page while a confirmation or "What's shared" covers it in
the same sheet. The tour then sees
one `tour.end` and the clear-top check reads the sheet alone. It sets the
flag on one container (`accessibilityElement(children: .contain)`), since
`accessibilityHidden(false)` on its own reaches every element inside and
undoes their `accessibilityHidden(true)`; the audit's
`sufficientElementDescription` rule fails if that comes back.

### 4.2 Named fixtures (= tour states)

The seconds column is the estimate made before any tour ran, at
small-ax3, from the gallery's per-state mean (88 s, `UITests/TourWeights.json`
without `gallery-longPlaces`) scaled to screen length. The tour now uses
measured seconds: see the end of this section.

| Name | Area | Builds (beyond 4.1) | Model state reached | Est. s |
|---|---|---|---|---|
| shell-launch-failure | S | `AppEnvironment.live()` threw (D7) | launch failure screen with "Try again" | 40 |
| shell-restart-needed | S | Delete everything, then a rebuild that throws (3.2) | restart screen with "Try again" | 40 |
| decide-first-launch | A | intro not done | `.home(firstLaunch: true)` | 60 |
| decide-home | A | — | `.home(firstLaunch: false)` | 50 |
| decide-questions-1 | A | guided, no answers | `.asking`, first question | 50 |
| decide-questions-2 | A | guided, one answer (first option) | `.asking`, second question, one answer sticker | 50 |
| decide-questions-3 | A | guided, two answers (first option each) | `.asking`, third question | 50 |
| reveal-guided | A | three answers | `.revealed`, reason cites answers | 90 |
| reveal-instant | A | `recommendNow()` | `.revealed`, mode instant | 90 |
| reveal-restricted | A | presets + one custom miss | `.revealed` with diet note, disclosures, miss notice | 100 |
| reveal-refined | A | then `.lighter` | `.revealed`, contrast reason, Undo | 90 |
| reveal-no-improvement | A | "Lighter" until no lighter dish is left | `.revealed` with a "Closest match" tile | 70 |
| reveal-updated | A | a tile swap, then a custom entry the swapped dish breaks | `.revealed`, `notice` updated for restrictions | 90 |
| reveal-ask-without | A | vegan, engine over the dishes with an item to leave off | `.revealed` with an "Ask without" line | 90 |
| reveal-long-names | A | engine over `Catalogue(vocabulary:dishes:)` holding the 12 longest names | `.revealed` | 150 |
| decide-no-dishes | A | every preset, then "Not this" until no dish is left | `.noDishes(canUndo: true)` | 60 |
| decide-no-dishes-restrictions | A | every preset, then each pick's commonest ingredient in the catalogue as a custom entry until no dish passes | `.noDishes(canUndo: false)` | 60 |
| nearby-yelp | B | defaults | `.shown(.results)`, source yelp | 90 |
| nearby-yelp-down | B | Yelp `.failure(.unavailable)` | `.results`, source apple, `isFallback` | 90 |
| nearby-fallback-rung | B | Yelp places on rung 2 | `.results`, `rung > 0` | 70 |
| nearby-location-ask | B | `authorization: .notDetermined` | `.asking(.notDetermined)` | 50 |
| nearby-location-denied | B | `.denied` | `.shown(.locationNeeded(.denied))`, no provider query | 50 |
| nearby-type-place | B | results, sheet open ("Change") | type-a-place sheet | 70 |
| nearby-place-not-found | B | `FixedGeocoder([:])`, typed "Nowhereville" | `.placeNotFound` | 60 |
| nearby-place-lookup-failed | B | `FixedGeocoder(failure: .unavailable)` | `.placeLookupFailed` | 60 |
| nearby-offline | B | `FixedReachability(online: false)` | `.offline` | 50 |
| nearby-empty | B | both `.empty` | `.empty` | 60 |
| nearby-empty-refined | B | restored with Closer asked for, `asksYelp` false, Apple `.empty` | `.empty` with a plain "Closer" tag, no Undo | 60 |
| nearby-provider-down | B | both `.failure(.unavailable)` | `.providerDown` | 50 |
| nearby-loading | B | Yelp never answers (G6) | `.searching(previous: nil)` | 50 |
| nearby-refined | B | restored with Cheaper asked for, Yelp down, then Closer | Apple results: plain "Closer" and struck "Cheaper" tags, each a button (`TourChecks.nearbyRefinementTags`), Undo, no Cheaper or Open now chip | 90 |
| nearby-apple | B | `asksYelp` false, as in the first release | `.results`, source apple, not `isFallback`; Closer the one chip, no word of Yelp | 90 |
| nearby-apple-map | B | as nearby-apple, `map` `.mapKit`: the one tour fixture on Apple's map (`AuditPolicy.liveMap`) | the same, with Apple's "Legal" link whole above the card (`TourChecks.nearbyMapLegalLink`) | 90 |
| nearby-apple-refined | B | `asksYelp` false, then Closer | as nearby-apple, with Undo and a plain "Closer" tag (`TourChecks.nearbyRefinementTags`) | 90 |
| nearby-long-names | B | long-name places | `.results` | 300 |
| meals-saved | C | 3 saved meals, 2 with places | `.saved` list | 80 |
| meals-saved-long | C | 21 saved meals, no places: one more than a page (2.2) | `.saved` list; the tour scrolls until row 21 is built, then back to the top | 350 |
| meals-apple | C | 3 saved meals, 2 with Apple places | `.saved` list, each place tagged "Apple Maps" | 80 |
| meals-saved-empty | C | empty store | empty state | 40 |
| meals-history | C | 4 entries: the 2 newest pending, then 1 eaten, 1 not | `.history` list, asking "Did you eat it?" | 90 |
| meals-history-empty | C | empty store | empty state | 40 |
| meals-offline | C | saved meals with places, lookup fails | dish-only rows (D9) | 60 |
| meals-forget-confirm | C | as meals-saved; Forget asked for the first row | the Forget sheet: "Forget this dish?", the dish, "Only its picks and passes are forgotten.", its two buttons | 80 |
| meals-load-failed | C | saved meals; the store's fault hook fails Meals' first read | error and "Try again", no rows | 40 |
| meals-reload-failed | C | as meals-saved; the fault hook fails the next read; reload | rows unchanged, "Can't load meals." and "Try again" above them | 80 |
| meals-act-failed | C | as meals-saved; the fault hook fails the next write; Remove | rows unchanged, "Couldn't remove." | 80 |
| settings-home | D | 2 presets, telemetry on, example addresses for the two links | Settings | 70 |
| settings-restrictions | D | 2 presets, custom "allergic to peanuts and tree nuts" stored | Restrictions, both parts of the entry recognised | 90 |
| settings-restrictions-not-recognised | D | custom "peanuts, durian" typed | entry parts: recognised + not recognised | 80 |
| settings-reset-confirm | D | Reset tapped | confirmation | 50 |
| settings-acknowledgements | D | — | Acknowledgements | 60 |
| settings-delete-confirm | D | Delete everything tapped | confirmation | 50 |
| settings-delete-failed | D | the store throws on the wipe (`faults.arm(.write)`), Delete everything confirmed | `.nothingRemoved`: "Delete failed." | 70 |
| settings-load-failed | D | the store throws on the model's read (`faults.arm(.read)`), once | "Can't load settings." with "Try again" | 40 |
| settings-restrictions-first-launch | D | intro not done, nothing stored, `.firstLaunch` entry | Restrictions titled "Anything to avoid?" | 90 |
| settings-restrictions-rejected | D | "ox" typed | typed entry rejected, no Add | 90 |
| settings-restrictions-load-failed | D | the store throws on the model's read, once | "Can't load restrictions." with "Try again", no Save | 40 |
| settings-data-switch-on-failed | D | sharing off; the store throws on the write; switch turned on | switch on while the shell works, then back to off, "Couldn't save." | 40 |
| settings-restrictions-retired | D | 2 presets, one id the catalogue does not offer (`paleo`) and the custom entry stored | the retired id with "No longer offered." and Remove; it stays in force until removed | 90 |
| settings-whats-shared | D | "What's shared" tapped | the list of what sharing sends, the line of what it never sends; with Yelp on, also the line of what goes out either way (the fixture has the shipped value) | 50 |
| settings-sharing-off | D | 2 presets, telemetry off (the default on a new install) | Settings, "Share usage data" off | 70 |

Answers alone never reach `.noDishes`: only restrictions take a dish out
for good, and "Not this" takes out the rest. Both recipes follow the
bundled catalogue, and `FixtureTests` runs every fixture and names any
that misses, so a catalogue change that breaks one fails there, not as a
wrong screenshot.

61 states, about 4,700 s at small-ax3 before measuring. One state per
question screen keeps each screenshot addressable and rerunnable on its
own. All 61 are registered; `UITests/TourPending.json` lists none, since
the gaps three waited on (G3, G5, G6) have merged. `TourWeights.json`
stamps each weight with the run that measured it, or `"estimate"` for a
state no full tour has reached; its `estimates` entry says what removes
them. `tour-complete` fails while one is left.

`nearby-loading` starts its search, waits until Yelp is asked, and checks
the model still searches; the cover then starts its own search, which
Yelp holds until the cover goes. `meals-offline` checks the lookup was
asked for both places and found neither.

### 4.3 Tour time against the 30-minute rule

The rule (DesignDoc §10, Workflow): no tour step passes 30 minutes; the
heaviest predicted shard plus `TOUR_OVERHEAD` (420 s) stays under
`TOUR_STEP_BUDGET` (1,800 s), which leaves 1,380 s for states. A split
must also leave 5% of that room free (`TOUR_MARGIN_PERCENT`), so a shard
holds at most 1,311 s of states (`TOUR_SHARD_LIMIT`), or the lint fails.
The reason: no split should be planned at the edge of its room. The 5% does
not cover the drift seen: on good hosts, states measured before took 12.4%
and 13.9% longer than their weights (run 52958507875). The part of
`TOUR_OVERHEAD` a job does not use covers that. Owner: tour maintainer;
DesignDoc §10 says when to raise the margin. It holds a full tour's splits
only. A draft's one job per configuration keeps the plain 30-minute rule
(7.1).

The table sums `TourWeights.json` for the 79 registered states (18 gallery,
61 from 4.2) and splits them over the shards of `TourMatrix.json`. Those
two files are in force and the lint checks one against the other; a change
to either updates this table.

| Configuration | Gallery | 4.2 states | Total | Shards | Heaviest shard |
|---|---|---|---|---|---|
| small-ax3 | 2,349 s | 3,138 s | 5,487 s | 5 | 1,100 s |
| small-default | 1,053 s | 1,869 s | 2,922 s | 3 | 979 s |
| large-light | 984 s | 1,686 s | 2,670 s | 3 | 892 s |
| large-dark | 893 s | 1,573 s | 2,466 s | 2 | 1,234 s |

Run 52423597773 measured every weight but twenty; runs 52958507875 and
53002199983 measured those, whose screens had changed since. Two of the
twenty come from hosts off by more than 15%: `gallery-type` in large-light
is an over-estimate and in large-dark probably about 6 s low (DesignDoc
§10). The heaviest shard, large-dark 1-of-2, is 77 s under the limit: 1,654
s with `TOUR_OVERHEAD`. The jobs of run 52423597773 spent 54 to 112 s
outside their states, so that step should take about 22 minutes. With one
shard fewer, small-ax3's heaviest would hold 1,380 s, large-light's 1,335 s
and small-default's 1,462 s, all over the limit.

A full tour is 13 macOS tour jobs, one per matrix row. `TourWeights.json`
holds seconds per configuration, and the lint and `TourShard` split each
configuration by its own (D3); `runs` there names the run that measured
each. A draft push that changes an area runs a scoped tour when its states
fit in one job (D2, 7.1).

---

## 5. Rules that need checks

Covered already, no new check: no location or free text in telemetry (by
type, `TelemetryEvent.swift`; dish ids only through `KnownDishIDs`),
Dynamic Type (`.wsieText` lint, small-ax3 tour), Reduce Motion (lint),
44 pt targets (tour audit).

| Rule | Check that fails today | Check to add (owner) |
|---|---|---|
| Settings' "What's shared" list (`UsageDataCopy.items(asksYelp:)`) names everything sharing sends | `UsageDataCopyTests`: every `TelemetryEventType` maps to an item (a new type does not compile until mapped); every key of an encoded batch holding one event with every stored property set maps to an item (a new field fails until mapped, and a sample that leaves one nil fails); and every item is one of those or a request item listed by hand with its reason (`transportItems`: the IP address, which the server's code keeps only as an HMAC in rate counters but the host's logs may hold, and URLSession's default User-Agent), so the list names nothing that is not sent; the line that place lookups and app checks send the install id either way (`always`) shows only with Yelp on, and holds while the bodies those requests send carry `installId`: `ContractTests.aSearchSendsOnlyContractFieldsWithinItsLimits`, `.aLookupSendsOnlyContractFieldsAndOp` and `.aRegistrationSendsOnlyContractFieldsAndHeaders` pin each body's keys to `supabase/contract.json` and its install id to the one given; no test sets sharing off and watches a request | the request items have no check: whoever changes the request's headers or what the server keeps of the caller updates `transportItems` and the list in the same commit (owner: services) |
| The policy and support addresses have one source each, `fastlane/metadata/en-US/privacy_url.txt` and `support_url.txt`: the listing uses them, `project.yml` copies them into the app, `SettingsLinks` reads them. A file with no https address gives no link | `scripts/ci/check_store_links.py` fails the TestFlight workflow before it builds, while either holds a placeholder or an example address, or its page's text (`docs/store/privacy-policy.md`, `support.md`) is missing, empty or holds a placeholder; `scripts/tests/test_store_links.py`: the app bundles and reads the files the check reads, and the workflow runs it; `AppEnvironmentTests.theAddressFilesReachTheApp`; `SettingsLinksTests` | — |
| No store text goes out unfinished | `scripts/check_store_submission.py`, run by hand before each submission: each text and each owner's answer is there, within Apple's limits and free of placeholders; `scripts/tests/test_store_submission.py` | it knows the marks in `scripts/ci/check_store_links.py` only; a person still reads the texts (owner: whoever submits) |
| No build has an icon that is not a 1024 x 1024 PNG without alpha (a dark one may have it), and no submission to the App Store has a placeholder; an internal TestFlight build may | `scripts/ci/check_app_icon.py` fails CI, and the TestFlight workflow before it signs, in a job of its own with no secrets; both run it with `--known-gap`, where a placeholder only warns and real art fails until the flag goes. `scripts/check_store_submission.py`, run by hand before each submission, fails on a placeholder too. `scripts/tests/test_app_icon.py`: each fault in each file the icon set names, the job the signing job waits for, and the flag in both workflows exactly while the App icon to-do in `docs/PROGRESS.md` is open; `scripts/tests/test_store_submission.py`: the submission check fails on today's icon while that to-do is open. What counts as a placeholder, and why: the docstring of `check_app_icon.py` | a placeholder with a gradient or a drawing passes; the owner looks at the icon in TestFlight. No workflow runs the submission check: whoever submits runs it, and chooses a build made from the commit it passed on; no check sees which build is chosen |
| The launch screen has the app's background, light and dark | `scripts/gen_tokens.py --check`: the color set differs from the `background` token; `scripts/tests/test_gen_tokens.py`: `App/Info.plist` names that color set; `AppEnvironmentTests.theLaunchScreenHasTheAppsBackground`: the built app finds the color, and it equals `WSIEColor.background` in both | that iOS draws it at launch: a device pass (`docs/compile-risk.md`, section 6) |
| The app's public name, subtitle and Home Screen label have one source, `Config/name.json`; `scripts/app_name.py` writes every place that carries them | `scripts/app_name.py --check` (CI's `design` job): a surface that differs from the source, a retired name, or any name in address encoding, in any tracked file its `INTERNAL` table does not list (a retired entry's `copy` is the one form that passes), a value over its limit, a keyword that repeats the name or subtitle, the name written out in Swift sources; `scripts/tests/test_app_name.py` | — |
| The app carries the notice of every Swift package it links | `scripts/tests/test_notices.py`: every `.package(url:)` in `Package.swift` and every remote package in `project.yml` has an entry in `Acknowledgements.shown` (`WSIEFeatures/Settings/Acknowledgements.swift`), every package entry names a linked package, and each pin is exact and equals the entry's `version`, so a bump fails until the licence is read again | a dependency's own dependencies: GRDB 7.11.1 ships none, and the repo keeps no `Package.resolved` to read them from; whoever adds a package with dependencies adds their notices too (owner: settings) |
| No location or place content on disk | `YelpColumnGuardTests` (data); `Place` not `Codable` (services test) | `SnapshotPrivacyTests` (S): encode a snapshot made during `nearby-yelp`, fail if any fixture place name, coordinate or address appears |
| Yelp shown with logo, Yelp stars, review count, link | services: a Yelp row without stars, a review count or a yelp.com link is dropped, so no view gets one (`YelpEdgeProviderTests.aRowThatCannotBeShownIsDropped`, `YelpPlaceLookupTests.theAskedBusinessThatCannotBeShownIsGone`); edge: `not_showable` | `TourChecks.nearbyYelpLine` on `nearby-yelp` and `nearby-long-names`: as many `yelp.stars`, `yelp.reviewCount` and `yelp.logo` as place rows, each logo a link to the business. `WSIEYelpAttribution` sets these ids itself (`WSIEYelpID`); B tags nothing (B); `NearbyCopyTests` checks the services and the logo accept the same Yelp hosts; assets are G7 |
| The Yelp switch (2.1) is set in one place, read in one place, and decides both provider lists; the store texts and the privacy manifest say what the shipped value does | `AppEnvironmentTests.theYelpSwitchDecidesTheSourcesAndAppAttest`, `.aSavedYelpPlaceIsNotAskedForWithYelpOff`, `.theYelpSwitchReachesTheBundle`; `scripts/tests/test_yelp_switch.py`: a second setter, reader or use of `YelpEdgeProvider` in shipped code, or a store text, the location purpose string or Settings' fixture that does not match the value; `FeatureDependenciesTests.asksYelpFollowsTheSearchsSources`; `AppAttestClientTests.noAppAttestClearsAnEarlierBuildsKey`; `UsageDataCopyTests.settingsNamesYelpOnlyWhileTheAppAsksIt` | that the Settings views pass `asksYelp` on: the tour's `settings-whats-shared` and `settings-acknowledgements` show the off state (D); `TourChecks.nearbyNamesNoYelp` on `nearby-apple`, `nearby-apple-map` and `nearby-apple-refined` (B); `MealsModelTests.noYelpPlaceShowsWithYelpOff` (C) |
| Never mix Yelp with other ratings | `PlaceResults` drops places of another source (`NearbyState.swift`) | `NearbyModel` holds one `PlaceResults` at a time (by type, B) |
| Yelp content kept ≤ 24 h, ids only | `PlaceCache.maximumLifetime` 24 h; data guard (`YelpColumnGuardTests`); lookups by ref (R1): `LivePlaceLookupTests.anAnswerIsAskedAgainPastADay`, `.resumeThroughThePlaceLookupProtocolIsTheLiveOne` | `SnapshotPrivacyTests` (above); `MealsModelTests.aLoadDropsAPlacePastTheCachesLifetime` (C) |
| Lookups by ref (G3) stop after a failure (R2): a 429 until its `Retry-After`; a failure that says nothing about the ref (a timeout, MapKit's throttle and a lookup's `upstream` that names a reason included) until `resume()`, not remembered; any other failure stops only its ref for a day, and a second ref's such failure since `resume()` pauses until `resume()`, so such failures cost at most two asks per visit; an ask that ends cancelled records nothing, and an already cancelled lookup asks nothing | `LivePlaceLookupTests.aServiceFailurePausesLookupsUntilResume`, `.aFailureOfOneRefStopsOnlyThatRef`, `.aSecondRefFailingPausesTheSource`, `.resumeStartsTheCountOfFailedRefsAgain`, `.aFailedRefIsAskedAgainAfterADay`, `.aRepeatingTimeoutCostsOneAskPerVisitAndIsNotRemembered`, `.theOldestFailedRefIsForgottenFirst`, `.aFaultThatLooksLikeARefFaultCostsTwoAsksPerVisit`, `.aRememberedRefThrowsItsOwnFailureWhilePaused`, `.aFailureIsNotFiledAsGone`, `.a429PausesUntilItsRetryAfter`, `.aPauseIsOnlyLengthened`, `.lookupsQueuedBehindA429SendNothing`, `.anAskThatEndsCancelledRecordsNothing`, `.aStoppedAskRecordsNothing`, `.cancellationIsNoFailureAndPausesNothing`, `.anAlreadyCancelledLookupStartsNoAsk`; `YelpPlaceLookupTests.aFunctionWithoutTheLookupPausesLookups`, `.a429FromTheFunctionPausesUntilItsRetryAfter`, `.theAskedBusinessThatCannotBeShownIsGone`, `.anUpstreamReasonMapsToItsServiceFailure`, `.anUpstreamReasonPausesLookupsAndRemembersNoRef`; `ContractTests.theReasonsALookupsUpstreamMayCarryAreTheContract`; edge (`index_test.ts`): a 3xx on a lookup is `place: null`, `lookup: moved`; `a lookup that meets … is 502 upstream` (each Yelp failure with its reason or none; a search never carries one); `contract_test.ts` pins the reasons | Meals calls `resume()` on open and on return to the foreground (`MealsModelTests`, C) |
| "Delete everything" stops lookups (6.3): `stop()` cancels every running ask, shared or not, and returns once each has ended; until `restart()` no lookup starts an ask, though cached answers still answer; `restart()` waits for the asks a `stop()` cancelled, and a later `stop()` wins | `LivePlaceLookupTests.stopCancelsARunningAskAndWaitsForIt`, `.stopWaitsForAnAskNoLookupWaitsOn`, `.aStoppedLookupAsksNothingUntilRestart`, `.aStoppedLookupStillAnswersFromTheCache`, `.restartWaitsForARunningStop`, `.aStopCalledDuringARestartWins`; root: `AppEnvironmentTests.stopSendingReachesEverySenderOfTheInstallID` (`stopSending()` awaits `stop()`, `resumeSending` awaits `restart()`; 2.1) | — |
| A search goes ahead of lookups (R3) | `LivePlaceLookupTests.aLookupWaitsForARunningSearch`, `.waitersWakeOnlyWhenEverySearchHasEnded`, `.theCoordinatorMarksEverySearch`, `.aSearchThatEndsNormallyEndsItsMark`, `.aMarkEndsWhetherTheSearchReturnsOrThrows`; a search is marked only through `SearchActivity.marking`, which ends the mark on every path; the coordinator's `activity` and `cache` have no default, so every caller chooses them; root: `AppEnvironmentTests.theSearchAndTheLookupShareTheCacheAndTheSearchMark` (one `SearchActivity`) | — |
| No repeat lookup for a ref within the cache life, "gone" included (R4) | `LivePlaceLookupTests.aRefIsAskedOnceWithinTheLifetime`, `.aGoneRefPausesNothing`, `.aPlaceASearchShowedNeedsNoLookup`, `.anAskReadsTheCacheAgainInItsTurn`, `.lookupsOfOneRefShareOneAsk`, `.aCancelledLookupLeavesTheSharedAskToTheOthers`; edge `place: null` reasons (supabase/README.md); root: `AppEnvironmentTests.theSearchAndTheLookupShareTheCacheAndTheSearchMark` (one `PlaceCache`) | — |
| Diet copy says "typical recipe; confirm with the restaurant", never certification | claim-word lint over WSIEFeatures string literals (`lint_design.py`) | lint: `.notices` and `.disclosures` of `DishPick`/`NoDishes`/`Recommendation` appear only as arguments to `WSIEDietNotices` or `WSIEDietNote` (S); the disclosures alone say it, so each screen says it once (engine-spec, Notices and disclosures); "Ask without" lines only through G8 |
| Places are suggestions, not verified menus or allergen safety | none | lint: `WSIEDietNote(.pass` only under `WSIEFeatures/Decide/` (S); Nearby copy "Places for {term}", never "places with"; unit tests that every `unappliedQualifiers` word and every refinement in force gets a tag, struck when unapplied (B); the diet line `WSIEDietCopy.standalone` once under the rows, checked by reading `NearbyResultsCard`, a stopgap: owner the design owner, removed when the copy lint (DesignDoc.md, Copy) lands in the follow-up PR after #40 |
| No silent default location | coordinator never makes one up (`RestaurantSearchCoordinator.swift`, rule 2) | `NearbyModelTests`: denied fixture → no `FixtureProvider.queries`; lint: no `GeoPoint(` in WSIEFeatures or App outside `#if DEBUG` (S) |
| Restrictions reach every pick | engine hard filter; `startSession` and `sessionInput(asOf:)` read the store | `DecideRebuildTests` (2.5, D4) (A) |
| A rebuild reads the history its live start read | `EngineInputTests` (data, 2.5) | — |
| Relaunch shows the same session | none | `DecideRebuildTests`, same step for 60 seeds (A) |
| Engine steps stay fast enough for the main actor | none (timing printed, not gated) | `wsie-sim --gates` timing gates in the `linux` job (engine, 2.3) |
| Telemetry queue fits its store | `DataTelemetryQueueStoreTests` (shell) and the repository bound (data), G2 | — |
| Impression only after the dish is on screen | none | `DecideModelTests`: zero impression rows until `dishDidAppear` (A) |
| Every dish has true art | none | the seven dish-art checks in the design lint (design, G10) |
| VoiceOver labels | tour audit (element description) | `DecideModelTests`: each new dish is announced once, when its reveal has settled uncovered (DesignDoc, The reveal); the app moves no focus (D16), so the owner's phone pass (8) hears what focus does (A) |
| Every sheet opens at full height (DesignDoc §2, Sheet) | lint: no `.presentationDetents` in a view (`lint_design.py`) | — |
| Every state has a way forward | none | tour check `TourChecks.wayForward` on every fixture state, error and empty states among them: the screen holds at least one enabled button (S) |
| Every state toured before merge | none | `tour-complete` job (S, D2) |
| The session is saved when the app goes to the background (2.1, 2.5) | `DecideModelTests.aBackgroundSaveKeepsTheSnapshot` (Decide): with the stored snapshot cleared, `shell.didEnterBackground()` saves the live session again | — |
| The first-launch card shows while the intro flag is unset and again after Delete everything (D11); Delete everything's three outcomes keep their own words, and after the wipe the old models never show (3.2) | `AppShellTests` (shell) | — |
| Events of one install id are never sent under another | `DataTelemetryQueueStoreTests.aSuccessorShutsOutTheOldStore` (shell) for the handover; `check_feature_rules`' one-store rule (shell) for the root; the install tag (2.1, "Install-bound state"): `TelemetryTests.aQueueAnotherInstallStoredIsDropped` (services) and `DataTelemetryQueueStoreTests.aRowTheWipeLeftIsNeverSentUnderTheNewID` (shell) for a row the wipe failed to clear | — |
| One install's attest key never signs for another (2.1, "Install-bound state") | `AppAttestClientTests.anotherInstallNeverUsesTheOldKey`, `stateWithNoInstallTagIsNotUsed`, `theBackoffBelongsToItsInstall`, `aLateRefusalOfTheOldInstallKeepsTheNewKey`, `aLateFailedAssertionOfTheOldInstallKeepsTheNewKey`, `aLateWriteOfTheOldInstallKeepsTheNewState` (each write in `prepare`), `theSlotWritesOnlyOverTheTagTheCallerSaw`, `forgetClearsTheStoredState` (services); `AppEnvironmentTests.aRetriedRebuildClearsOnceBeforeTheNewRegistration`, `eachWipeClearsBeforeItsRegistration` (shell, the root's wiring); `check-hygiene.py`'s storage-protocol rule for the next store (shell), a name check only: it misses a store protocol named otherwise, a concrete store type, a store outside WSIEServices and a listed store that stops tagging (2.1) | — |
| Delete everything runs once at a time | `AppShellTests.aSecondDeleteJoinsTheOneUnderWay`, `aCallAfterTheDeleteEndedStartsItsOwn` (shell) | — |
| The app-hosted tests never open the host app's store, defaults or Keychain | `AppEnvironmentTests.theDefaultStoreRefusesToOpenUnderTests` (shell) | no test covers the host app's own launch: it rests on the guard reading the process environment, which is set before launch. Nor a device run (2.1, known limit). Owner: app shell |
| No request starts under the old install id once Delete everything has begun (2.1) | `AppEnvironmentTests.stopSendingReachesEverySenderOfTheInstallID` (root: every sender has a stop, wired through the shell); `AttestRegistrationTests` (root: a stop cancels the run, a new run waits for the old); `AppShellTests.aSheetClosesNearby` (shell); `TelemetryTests.turningItOffStopsAFlushUnderWay` and `turningItOffWhileTheFlushChecksTheNetworkSendsNothing`, `AppAttestClientTests.aCancelledRegistrationSendsNothing`, `LivePlaceLookupTests.stopCancelsARunningAskAndWaitsForIt` (services); `AppShellTests.aWipeWaitsForTelemetryToStopAndNoSendStartsAfter` (shell: stop, awaited, before the wipe); `NearbyModelTests.closingTheCoverCancelsTheSearchAndAsksNoMore` (Nearby: a search held at its provider ends when the cover closes, and no provider is asked after). The place lookup needs no area test: the root stops it | — |
| One install id, the data layer's; user state only in the data layer, apart from the App Attest key id in the Keychain, tagged with its install, and the data-sharing marker in defaults (D13; 2.1, "The data-sharing switch") | `check-hygiene.py` (services PR 2a): no defaults, scene-storage or iCloud key-value store in kit sources or `App/` (defaults only in `SharingOffMarker.swift`), and the Keychain only in `AppAttestClient.swift`; one shape check, `TextShape.isLowerHexUUID` (`TextShapeTests`), and WSIEData refuses or replaces an id of another shape (`SettingsRepositoryTests`); `InstallIDTests.theDataLayersIdIsOneTheServerTakes` | files written outside the data layer: a source rule on file-writing calls in kit sources and `App/` (app shell); `InstallID` has no maker: a rule that fails on one (services) |
| Answering the first-launch card through Restrictions clears it (D11) | `RestrictionsModelTests.savingFromTheFirstLaunchCardSetsTheIntroFlag`, `cancellingFromTheFirstLaunchCardLeavesTheIntroFlag` (D) | — |
| A test waits for another task's step through its target's `Wait.until`, which sleeps between checks and fails at a deadline with an issue that names the step; only the sleeps count towards it, so time queued for a busy main actor does not | `WaitTests`; `scripts/lint_test_waits.py` (`design` job and preflight; its tests in `scripts/tests/`), over `AppTests/` and the kit tests: no `for`, `while` or `repeat` loop whose body awaits `Task.yield()`; no such loop that calls a `.sleep(` (`Task.sleep`, a clock's `sleep`) outside a `Wait.swift`; and every `Wait.swift` holds the same bytes, so one interval and one default deadline hold for all; only `WaitTests` passes its own (no test-support target is shared by the kit's test targets and the app tests). It does not see a poll by other means, such as a timer or a recursive function. Outside the rule: the loops of `await Task.detached {}.value` (`poolTurns` in `AppTests/AppEnvironmentTests.swift`, `settleTurns` in `AppShellTests`), which show that a step does not happen. The step logs' `reached(_:)` (`HeldAttestor`, `AppShellTests.StepLog`) wait through `Wait.until`. A wait does not raise the priority of the task it waits for, and a busy runner can start a `.utility` task seconds late, so the hosted tests start the root's attest work at `.userInitiated` (`AppEnvironment.live(backgroundPriority:)`); `AppEnvironmentTests.aRetriedRebuildClearsOnceBeforeTheNewRegistration` checks it | — |
| A feature test that runs on the main actor starts once the one before it has ended, so its time limit counts its own work and not its wait for the main actor. Started in parallel, 142 of the Decide branch's 151 feature tests reported over 30 s in a 38 s Mac run, against a limit of one minute; on Windows the longest reported 26 s in parallel and 5.7 s under the parent. The run as a whole gets no shorter | every such suite and free test sits in `MainActorTests` (`Tests/WSIEFeaturesTests/MainActorTests.swift`), which is `.serialized`; its nested suites inherit that. It sets no time limit, since the shortest that applies wins. `scripts/lint_main_actor_tests.py` (`design` job and preflight; its tests in `scripts/tests/`) fails on a test outside it unless the test or its nearest type is declared `nonisolated` or that type is an actor, and on a parent that is not serialized or sets a limit. It does not cover `AppTests`, whose tests also run on the main actor in parallel: there are 14, in a 9 s run. Bring them under a parent of their own once that run passes 30 s. It does not see a `nonisolated` test that waits for the main actor in its body, which `WaitTests` does on purpose. Owner: app shell | — |
| The data-sharing setting changes only with the live client, and "off" holds when the store cannot keep it (2.1, "The data-sharing switch") | `check_feature_rules`: `.setTelemetryEnabled(` only in `Shell/AppShell.swift` or on the shell's hook, and `.telemetryEnabled(` and `.telemetryEnabledOrOff(` only in `Shell/SharingOffMarker.swift` or through the hook, the shell or the marker; `AppShellTests` for the order, each failure and the marker; `AppEnvironmentTests.theDataSharingSwitchTurnsTheCurrentClient` and `theMarkerKeepsEveryClientOffUntilTheStoreHoldsOff` for the root's closures; `check-hygiene.py` for the manifest's UserDefaults reason (shell) | — |
| Nearby's slot holds no place content and dies with the cover, the session and the install (2.5, "Nearby's slot") | `NearbySlotTests` (shell); `SessionSnapshotRepositoryTests`, `ResetTests`, `YelpColumnGuardTests` (data); `NearbySavedTests.itHoldsOnlyFiltersAndTheTypedPlace` (Nearby: the encoded keys are the filters and the typed place, nothing else) | — |
| The seams in 3.2 match the code | `check_seams` (`lint_design.py`, shell): names and labels | — |
| Every area's haptics reach the phone, once (3.2, "Haptics") | `check_haptics_host` (`lint_design.py`, shell): `RootScene` hosts `.wsieHaptics(shell.haptics)` exactly once, no other shipped code in WSIEFeatures or `App/` hosts one, and only `AppShell` makes a `WSIEHaptics`; `AppShellTests.onlyTheLiveShellPlaysHaptics` | a device check that a haptic played from inside the Nearby cover is felt (the host sits under the cover's presenter); owner: the phone pass (section 8) |
| A write that adds or removes a saved meal raises `mealsChanged` (1.4) | `check_saved_meal_writes` (`lint_design.py`, shell); `MealsModelTests.anActRaisesMealsChangedOnceAndLoadsOnce` and `.unsaveTurnsDecidesBookmarkOffAndTheNextTapSaves` | a device check that the reveal's bookmark goes off after Remove in Meals (`docs/compile-risk.md`, 10); owner: the phone pass (section 8) |
| An `Identifiable` type in WSIEFeatures is `nonisolated` (1.2) | `check_nonisolated_identifiable` (`lint_design.py`, shell) | — |
| One failed epoch read costs at most one write: a save, or a start, which then stays on home; a model never saves under a later install's epoch (2.5, "Epoch") | `AppShellTests.aFailedEpochReadIsTriedAgainAndThenKept`, `aReaderFromBeforeAWipeNeverYieldsTheNewEpoch` (shell); `DecideModelTests.oneFailedEpochReadCostsOneWrite`, `oneFailedEpochReadCostsOneStart`, `aModelKeptAfterAWipeWritesNothingEvenAfterAFailedRead` (Decide) | — |
| A session live during Delete everything never saves again (2.5) | `SessionSnapshotRepositoryTests.deleteEverythingFencesTheLiveSession` (data side), `DecideModelTests.noWritesAfterDeleteEverything` (Decide) | — |

---

## 6. Phase 8 exit and the phase 9 plan

### 6.1 "Tour runs on empty screens", exactly

Phase 8 is done when all of these hold on `main`:

1. The app launches with no fixture to the real Decide home, built by
   `AppEnvironment.live()` (2.1), on the simulator in CI
   (`UITests/LaunchTests.swift` waits for `decide.firstLaunch`, the
   card a fresh install shows; CI's simulator is always fresh).
2. Every state in 4.2 is registered and shows its area's placeholder: the
   area's real model type in the named state, a heading naming the
   state, and its ready id as the first element below the status bar.
3. Each state passes the audit in all four configurations with no new
   baseline entry, and has a measured weight per configuration; the shard
   split meets the 30-minute rule in every configuration (lint).
4. The changes in 3.4 pass, and `tour-complete` passed on the shell PR.
5. One UI test opens and closes every sheet and the Nearby cover
   (`UITests/NavigationTests.swift`), by the ids of 3.3. Restrictions,
   the Reset taste confirmation and "What's shared", opened from
   Settings, close back to Settings. It also checks the order of
   Settings' data group (DesignDoc §3).
6. The launch work runs: attest `prepare`, telemetry
   flush, the G2 adapter with its bound test, `KnownDishIDs` from the
   catalogue, one shared `YelpEdgeProvider`, the data layer's install id.
7. The App Attest entitlement is in `project.yml`
   (`com.apple.developer.devicecheck.appattest-environment`).
8. PRs 1 and 2a (6.3) are merged; PRs 2b, 3 and 4 have owners.

### 6.2 Phase 9 branches

| Branch | Scope | Needs first | Cross-needs |
|---|---|---|---|
| A `decide` | Decide home, first-launch card, questions, reveal, refine, swap, No dish fits, snapshot and rebuild | shell, engine PR (G1), design PR (G8, G10) | opens D's restrictions sheet and B's cover only through the router |
| B `nearby` | Nearby cover, map, rows, place chips, location states, type a place, directions | shell, design PR (G7, G10) | needs `NearbyRoute` (shell) |
| C `meals` | Meals sheet, Saved, History, Did you eat it, Forget dish | shell, PR 2b (live G3 lookups), design PR (G10) | reuses `WSIEPlaceRow`; no code from B |
| D `settings` | Settings, Restrictions, Reset taste, data switch, Delete everything, acknowledgements | shell (the `setTelemetryEnabled` hook, through which alone the data switch changes), design PR (G7 for the Yelp line in acknowledgements; `WSIETextField` for custom entries) | — |

At most 3 branches on macOS CI at once (PLAN): start A, B and D when the
shell, engine and design PRs have merged, and C when the first of them
and PR 2b have merged. Each merge refreshes weights for its own states only.

### 6.3 Order of work before the shell merges

Five lower-layer PRs, one writer each; they can run at the same time.
Owners are roles.

| # | PR | Owner | Holds | Blocks |
|---|---|---|---|---|
| 1 | data | data layer | G2 (telemetry queue bytes and the byte bound), G4 (snapshot store), G5 (intro flag), all in schema v1, on PR #5 or after it merges | **the shell**: step 10's adapter, the erase paths that clear the snapshot, the `decide-first-launch` fixture |
| 2a | services | services | G3 part 1 (`PlaceLookup` protocol, `NoPlaceLookup`, the fixture lookup over `PlaceFixtures`), G6 (`waitsUntilCancelled`), G9 (remove `InstallID.loadOrCreate` and `InstallID.generate()`; the data layer owns the id's shape, `TextShape.isLowerHexUUID`) | **the shell**: `FeatureDependencies.placeLookup`, the `nearby-loading` fixture, step 5 |
| 2b | services + edge | services | G3 part 2: the Apple lookup by place id (`ApplePlaceLookup`), the Yelp lookup (`YelpEdgeProvider.place`), the `wsie_nearby` id mode (`op: "place"`), `LivePlaceLookup` with its cache, pauses and search priority, and step 8's swap from `NoPlaceLookup` to the live lookup | branch C only |
| 3 | engine | engine | G1 (`SessionAction.choose`, `Session.choosing`), the timing gates (2.3) | branch A only |
| 4 | design | design | G7 (Yelp assets), G8 (Ask-without copy), G10 (dish-art map and its check) | branches A, B, C, D (G7: B, D; G8: A; G10: A, B, C) |

The shell PR starts on `main` with placeholders where PRs 1 and 2a land,
and merges after both. PRs 2b, 3 and 4 do not block the shell.
`NoPlaceLookup` answers nil, so Meals shows dish-only rows (D9's failure
path); owner services; for previews only. Step 8 builds `LivePlaceLookup`
(PR 2b made the swap).

Lookups by ref (PR 2b, `LivePlaceLookup.swift`). Each lookup, in order:
a synthetic ref answers nil and asks nothing; a fresh cache answer, "gone"
included, answers and asks nothing; a ref whose ask failed in the last
day, in a way that may be its own (R2), throws that failure again and
asks nothing; a paused source
throws and asks nothing; an already cancelled lookup throws and starts no
ask; the lookup joins the ask already running for its ref, or starts one.
Asks go one at a time. In its turn an ask waits while a search runs,
reads the cache and the source's pause again, asks the ref's own provider, and files the answer, "gone"
included, in `PlaceCache`. "Delete everything" (2.1) calls `stop()`: it
cancels every running ask and returns once each has ended, and until
`restart()` no lookup starts an ask. `restart()`, after a wipe that
threw, first waits for every ask a `stop()` cancelled to end; a
`stop()` called after it began wins. Each rule has its check in section 5; R1 and R2
also need the caller's `resume()` (below). R2 is written here only; the
class doc and supabase/README.md point to it:

- R1: answers live in `PlaceCache` only, never served past 24 h;
  dropped at the next cache use or `resume()`; past the cache's lifetime
  the next lookup asks again. Only the ref reaches the store.
- R2: a failure tied to one ref must not stop other refs, visit after
  visit, whatever its cause; a pause rests on signals about the service.
  - A 429 pauses that source's lookups until the server's `Retry-After`
    (`RateLimitWait`, shared with telemetry).
  - A failure that says nothing about the one ref pauses them until
    `resume()` and is not remembered against the ref
    (`LivePlaceLookup.isAboutTheService`, an exhaustive switch): offline,
    a timeout (no answer from the function in time), attest, not set up,
    MapKit's throttle, and a lookup's `upstream` that names a reason.
    The function names one (`UpstreamReason`, pinned in
    supabase/contract.json) for Yelp's own 429 or a spent Yelp budget
    (`yelp_rate_limited`, sorted as `.rateLimited`), Yelp refusing the
    key with a 401 (`yelp_key_refused`, as `.notConfigured`) and Yelp
    not answering
    the function or not reachable (`yelp_unreachable`, as `.timeout`);
    never Yelp's own body or code. Such a failure that repeats costs one
    lookup per visit and leaves nothing remembered. MapKit's throttle
    (`MKError.loadingThrottled`, `.rateLimited`) gives no wait: no timer
    and no number.
  - Any other failure (5xx, malformed, a refused request, anything else)
    came back and may be about the one ref or about the service; the app
    cannot tell which. The ref is remembered for
    `PlaceCache.maximumLifetime` (R1's owner and removal condition; the
    first `resume()` after it drops the entry; at most
    `PlaceCache.refCapacity` refs, oldest forgotten first) and not asked
    again before it ends. A second, different ref failing so since the
    last `resume()` speaks for the service and pauses the source until
    `resume()`, which starts the count again. The function deployed
    before the id mode refuses `op: "place"` with 400: two refs are
    asked, then the pause holds. An `upstream` with no reason (a Yelp
    5xx, a 403 or another Yelp 4xx, a body that is not a business, our
    own database) counts here.
  - Cost bound: such failures spend at most two lookups per source per
    Meals visit, however many rows ask, and those two rows stay
    dish-only for a day; a ref that always fails costs one lookup a day. A
    definite answer about one business is different: it is kept like
    "gone" (the last item).
  - Cancellation is no failure. An ask that ends cancelled, by `stop()`
    or because every lookup on it left, records nothing, whatever the
    provider threw: no ref failure and no pause.
  - A pause only grows: a later failure never replaces a 429's wait,
    `resume()` never ends one early, and asks queued behind a 429 send
    nothing.
  - An answer about one business (a Yelp 404, 400, 410 or 3xx, a 403
    with `BUSINESS_UNAVAILABLE`, or a business with no id or a blank
    name) is no failure: the function answers `place: null`, kept like
    "gone". Any other 403 is a failure that may be the ref's own (the
    item above), so a revoked key never hides saved places for a day and
    one dead business never pauses the rest (supabase/README.md, "place
    lookup").
- R3: a search goes first. The coordinator runs each search inside
  `SearchActivity.marking`, the only way to mark one, which ends the mark
  however the search ends; an ask waits for it before taking its turn at
  the request gate. Asks go one at a time and an ask already at the gate
  finishes, so a search waits behind at most one lookup call.
- R4: a ref is asked at most once per cache lifetime, found or gone, and
  lookups of a ref while its ask runs share that ask. A lookup cancelled
  while others wait leaves the ask to them; the ask is cancelled when
  every lookup waiting on it was. An ask cancelled before its answer
  arrives files nothing, so the next lookup may send it again (known
  limit, `docs/compile-risk.md`, section 10). A search answer also files each place
  with a stable id by ref, without distance, so a place a search just
  showed needs no lookup.

The caller's rules (Meals, the app shell; `PlaceLookup.swift` says the
same). The first keeps cost down; R1's drop of expired answers and the end
of R2's pauses depend on the second:

- Look up only rows on screen (Meals: `onScrollVisibilityChange`, 2.2):
  each Yelp lookup spends the install's daily Yelp share.
- Call `resume()` when Meals opens and when the app returns to the
  foreground.
- On nil or on any throw, a dish-only row: no place line, no Yelp line
  and no error state. A Yelp place that lacks its business link, stars or
  review count is dish-only too: its name never shows without Yelp's
  full attribution (5). With the Yelp switch off (2.1), so is every Yelp
  place. A ref is all Meals stores, so there is no saved
  place data to show, and a Yelp line needs Yelp's own content. No link
  is ever made from an id: a Yelp link comes only with a place Yelp has
  just given.

Open item for the owner (product): each Yelp lookup spends one unit of
the install's daily Yelp share (a tenth of the daily cap, 15 at the
default 150), the same share a search spends, and one of the install's
10 `wsie_nearby` requests a minute (`INSTALL_PER_MINUTE`). Lookups can
use up the day's share before the person searches, and a Meals screen
with about 10 Yelp rows can make the next search that minute get a 429
and fall back to Apple. Nothing holds a reserve for search. No reserve
number is set now: measure calls per Meals visit once Meals fixtures
exist, then decide.

---

## 7. Decisions

Settled 2026-12-13 by the lead. Doc changes land in the shell PR unless
the row says otherwise.

| # | Decision | Reason | Doc change |
|---|---|---|---|
| D1 | Sheets (Meals, Settings, Restrictions) and a full-screen cover (Nearby), each with its own top row; no tab bar, no pushed screens | one job; DesignDoc §3 already puts Meals and Settings in Decide's corners; a tab bar takes height the AX3 reveal lacks; a system bar fails `ClearTop` (DesignDoc §9) | — |
| D2 | Scoped tour on draft pushes, full tour on the ready PR, and the `tour-complete` gate (7.1) | a full tour is 13 macOS tour jobs (4.3), and three branches share the runners | CLAUDE.md DoD item 4 |
| D3 | Seconds per configuration in `TourWeights.json`; the lint and `TourShard` split each configuration by its own | DesignDoc forbids a guessed weight, and one AX3 ratio is a guess | DesignDoc §10 |
| D4 | Restrictions changed mid-session: `rebuild()` and replay (2.5); dropped acts replay the reveal (2.5); one test per case (7.2) | keeps every answer that still applies; a revealed dish never breaks a restriction just added | — |
| D5 | Restore window 3 hours. Owner: app shell. Changes only from TestFlight feedback | the rebuilt session keeps its start time, which drives the meal slot and the reasons | — |
| D6 | "Delete everything" in Settings, last in the data switch's group, with a confirmation | `DataStore.deleteEverything()` exists; otherwise the only wipe is deleting the app | DesignDoc §3 |
| D7 | Launch failure: one retry screen ("Something went wrong. Try again."); never delete the database | a delete loses saved meals and history for a fault that may pass | — |
| D8 | Rung > 0 results are titled "Places for {term}" with that rung's term (another name for the dish, or its cuisine), its places below; the changed term shows the dish's own name found nothing (no second line since the 2026-12-14 copy cut); `.empty` offers "Type a place", and "Close" goes back to the dish | the coordinator already walks down to the cuisine, so "Show Thai places" could find no more | DesignDoc §2, Empty and error states |
| D9 | Saved places are looked up again (G3): Yelp through an id mode on `wsie_nearby` with the same allow-list, limits and attest; Apple by place id; on nil, on any failure, or for a Yelp place missing its link, stars or review count or met with the Yelp switch off, a dish-only row, with no Yelp line, no link made from the id and no error state (6.3) | PLAN: saved meals keep only the place id and "refetch details when online"; nothing is deployed, so the id mode costs no migration | — |
| D10 | No session-only restriction drop: "Edit restrictions" opens the sheet, and a save rebuilds (D4) | a chip that ignores a diet rule for one session is easy to tap by mistake | DesignDoc §2 |
| D11 | First launch: an inline card on Decide, not a modal, shown until answered; Delete everything shows it again | a vegetarian must not get a steak first; a modal blocks the one job | — |
| D12 | "I'm having this" is the only way to Nearby in v1 | the North Star is that tap, and Directions attaches to its history entry | — |
| D13 | One install id, the data layer's; G9 removes `InstallID.loadOrCreate(in:)` | two ids would let telemetry from before a wipe join up with after | — |
| D14 | Engine calls on the main actor; guard is a release `wsie-sim` gate (2.3) | worst named step 4.35 ms, under 5 ms | — |
| D15 | Restore never trusts the encoded context: relaunch and restriction changes share `rebuild()`, one test file; the snapshot keeps acts and `SessionStart` | restrictions and custom text are read fresh, so a vocabulary change in an update reaches a restored session | — |
| D16 | Tile swap in the engine (`Session.choosing`, G1) before branch A starts; any showable dish, held-back ones too; no app-side focus | contrast lines, undo and restore need the swap to be a session act | engine-spec, in the engine PR |
| D17 | After a restriction change, replay by order with the notice. Most answers drop and the user answers again: expected, not a bug | the same path as restore (D15). Measured: adding one preset after a full guided session dropped 233 (vegetarian) to 340 (halal, nut free) of at most 360 answers over 60 seeds, since a new filter usually changes the first question; matching answers by question id reused only 31 to 174 and left 55+ of 60 sessions asking | — |
| D18 | No `nearby_closed` event in v1; the D12 funnel is inferred per install in time order (section 8) | a new type changes `TelemetryEventType`, `supabase/contract.json`, the `wsie_event` function and its reference migration | — |

### 7.1 D2: the check that makes it true

- `scripts/screenshots/tour_scope.py` (**new**) picks the states and jobs
  of a run. A ready PR, or a manual run with an empty `only`, gets the full
  tour. A manual run with states tours those, one job per configuration
  with no shard, and fails at once on a name the registry lacks.
- A draft PR tours what it changes, one job per configuration with no
  shard:
  - *Areas* (`decide` → `decide-`, `reveal-`; `shell`, `nearby`, `meals`,
    `settings` → their own prefix; `TOUR_AREAS` in
    `scripts/screenshots/tour_plan.py`): the area the branch is named for
    (the area's name, or the name, a slash and anything), and each area
    with a changed file under `WSIEFeatures/<Area>/` or at
    `UITests/Areas/<Area>Tour.swift`. `gallery-index` joins them.
  - *Shared files*: a changed file on the workflow's own `paths` list that
    no area holds, `UITests/TourRegistry.swift` and `TourWeights.json`
    included. It adds no state, since the gallery does not fit in one job:
    on 2026-12-27 its states needed 43 minutes at small-ax3 (2,156 s and
    `TOUR_OVERHEAD`). The scope line then names the gallery, with the
    reason, among what was not toured. A path on that list that the
    rule cannot place is shared, never dropped; a file off the list counts
    for nothing.
  - *Full tour instead*: when git cannot give the changed files
    (`HEAD^1..HEAD` of GitHub's merge commit), when the draft picks no area
    (a design or CI draft), when a picked area has no state in
    `TourRegistry.swift` (the scope line names it; a part tour would count
    it as toured), or when one job for the picked states would pass
    `TOUR_STEP_BUDGET` in any configuration by `TourWeights.json`. This
    check has no margin; the 5% of 4.3 holds a full tour's splits.
  - *The cost*: a draft from a feature branch can break a gallery page or
    another area's screen and not see it until it is marked ready. A
    change to code in `WSIEFeatures/Shell/` that other areas use is one
    way. The scope line on the run page names what was toured and what was
    not, and says that only the ready PR's full tour counts for the
    Definition of done.
- What the tour reads is defined once, in
  `scripts/screenshots/tour_plan.py`: the areas, the matrix, the registry's
  names and order, the weights, the pending list, the time rule and the
  retry ceiling. The design lint imports it to check those files; no tour
  script imports the lint. Most design commits change the lint, so it must
  not be one of the tour's inputs. The import test of the tour's key (below)
  holds this.
- The full tour's rows move from the workflow to `UITests/TourMatrix.json`
  (`{"include": rows}`), so the script can hand a part of them on; the
  lint reads the configurations and shards from it and holds its rows to
  one shape (`check_tour_matrix`).
- `screenshots.yml`: `pull_request` gains `types: [opened, synchronize,
  reopened, ready_for_review]`, so marking a PR ready starts a full run;
  a `scope` job runs the script (with full history, to rebuild the tree an
  earlier tour's record names, below) and feeds `ONLY` and the matrix to
  `tour`.
- The app is built once per run. The `build` job builds it and the UI
  tests for the generic simulator and uploads `Build/Products` as a tar
  (`build-products`; an artifact drops file modes and symlinks). Each
  `tour` job unpacks it and builds nothing. The generic destination is
  there because the tour runs on two iPhones, and a build for one can
  leave out resources for the other. A failed or cancelled `build` skips
  every tour job, so `tour-complete` fails. A rerun of failed tour jobs
  uses the first attempt's products for the 7 days they are kept (a full
  tour takes hours, so its rerun can come the next day or later); after
  that, rerun all jobs. A rerun of `build` replaces them (`overwrite`).
  `BuildOnce` (`scripts/tests/test_screenshots.py`) holds the workflow to
  this.
  - *Job limits* (owner: design module). `build` has 26 minutes: 17 for
    set-up and the build, 8 for its two uploads, 1 spare. The 17 comes from
    the slowest build inside a tour job, 12.7 minutes. Lower it once five
    runs have timed this job; raise it when a build that then passed came
    near it. `tour` has 84 minutes: 8 for set-up (the products' download 4
    at most, the rest 4), 11 for quieting the simulator, 55 for the tour
    step, 9 for the steps after it, 1 spare. Change the 8 when a run's
    set-up moves past it, and the total when a step's own limit moves.
    The first of the five is run 52017769074 (2026-12-27, a manual run of
    `gallery-index` in the four configurations): `build` took 2 min 46 s,
    136 s of it the build step. The products were 24.8 MB; their upload
    took 6 s and each download 5 s. In the tour jobs the boot took 51 to
    119 s, the quieting 143 to 322 s and the tour step 96 to 201 s.
    `TourUploads` (`scripts/tests/test_screenshots.py`) holds these figures
    to the workflow's.
- *Quieting right after the boot.* The build inside each tour job also
  gave the simulator time to settle. Without it, `quiet_sim.py` starts
  sooner, takes longer and, in the four jobs so far, stopped less in its
  one pass (its records, read on 2026-12-27):

  | | After an 11-minute build: runs 51918649241 and 52016461323, 20 jobs | Right after the boot: run 52017769074, 4 jobs |
  |---|---|---|
  | Wait for launchd | 0 to 2 s in 17 jobs; 110, 148 and 169 s in three | 38, 46, 50 and 120 s |
  | The script, from the wait to its end | 31 to 69 s in those 17; 212 to 235 s in the three | 101, 112, 123 and 212 s |
  | Stopped and disabled, of 20 | 20 in 13 jobs, 16 to 19 in six, 12 in one | 20, 16, 16 and 16 |

  The whole step took 143 to 322 s in the new run, against 45 to 257 s
  (median 71 s) in the ten jobs that gave the builds' 11 minutes. Every one
  of the 37 misses in the 24 records is a `launchctl` call that ran out at
  `CALL_LIMIT`, often several neighbours in the list at once, and launchd
  answered every read back after them. 27 of the 37 are among the last six
  services in the list. Why the calls run out is not known. All 13 services
  whose `bootout` ran out were still running when the tour began; the 24
  whose `disable` ran out were not, but launchd was free to start them.

  So `quiet_sim.py` gives the services it missed a second pass, then reads
  every service back again. A job with no miss pays nothing. A miss of four
  costs `SETTLE` (10 s) and a few calls, 90 s at most, and the pass runs
  only when that fits in the time the step already allows (`worst`). That
  leaves out the step's own start, up to about 110 s in run 52017769074, so
  the step's limit could still cut a second pass after a wait for launchd
  near `READY_CAP`; the longest wait so far is 169 s. Not chosen: a wait
  before the first pass, which costs every job time; a longer `CALL_LIMIT`,
  which holds the calls while nothing answers; and fewer `WORKERS`, since no
  record shows that calls finish when fewer run at once. No Mac run has
  shown the second pass yet. Owner: design module; after the first full
  tour with the `build` job, read each `quiet-sim.txt`. If more than 3 of
  its 13 jobs still miss a service, make the script wait before the first
  pass. Remove the second pass if it finishes less than half of what the
  first missed.
- macOS jobs take turns. The runner label gives one to four machines at a
  time, and GitHub cancels a job that waits 15 to 50 minutes for one, so
  ten tour jobs at once lost most of them. `MACOS_PARALLEL` in
  `.github/macos.env` (with its owner and the condition that raises it) is
  the tour's `max-parallel`, and every macOS job (`build`, `tour`, `macos` in
  `ci.yml`, `beta` in `testflight.yml`, `shots` in `store-shots.yml`) is in
  the concurrency group
  `macos-runner` with `queue: max`: one runs, the rest wait in the group,
  before they ask for a runner, and none replaces another. A run has one
  tour job in line at a time, so two pull requests' tours alternate and a
  `macos` job waits for one tour job of each run, not a whole tour. This
  trades speed for a tour that finishes: it uses one machine even when the
  label would give four. At 15 to 35 minutes a job, a full tour of ten
  ran for 2.5 to 6 hours when each job built the app, plus the wait for a
  machine before each job (none to 50 minutes), and about twice that beside
  another. Ten builds of about 11 minutes, each beside a booted simulator,
  are now one of about 2 with none booted (run 52017769074). The quieting
  takes back about 2 minutes a job (above), so a full tour of ten
  should take about 90 minutes less; each job past ten (4.3 has
  thirteen) adds its own set-up. No full tour has shown it yet. Owner: design
  module; put the new times here after the first full tour with the `build`
  job. A push to the branch still cancels its tour, so push only when
  the tour may start again. `MacQueue` (`scripts/tests/test_screenshots.py`)
  holds every macOS job to the group and the tour to the number.
  GitHub's docs do not give the limit, and it is not one number. Jobs
  were cancelled after 44 minutes in run 51734894298, 40 to 50 in the
  `macos-26` trial (PR #55), and 32 to 37 and then exactly 15 in attempts
  1 and 2 of run 51790453496. Run 51734894298 also showed that a job held
  by `max-parallel` is outside the runner's queue: GitHub created each tour
  job only when the one before it ended. And it showed what turns cannot
  fix: its first job waited 35 minutes and passed, and its second was
  alone in line and was cancelled because no machine came. On 2026-12-25,
  three of four full tours lost jobs to the queue, and no job failed a
  test.
  A rerun of the failed jobs, once the run has ended, takes in the
  cancelled jobs, and the gate reads the earlier attempts' artifacts too
  (run 51790453496 passed on its third attempt).
- `macos-retry.yml` makes that rerun, for the `build` and `tour` jobs and for
  the `macos` job of `ci.yml`, on a pull request and on `main`. It starts
  when a Screenshots or CI run ends, and reruns the failed jobs only when
  every job that did not pass is a Mac job lost to the queue: cancelled, with
  no runner and no step, and with GitHub's annotation "The job was not
  acquired by Runner of type hosted". The annotation is the proof, since a
  job that a person or a newer push cancels in the queue looks the same
  without it. The other jobs that need a Mac job (`contact-sheet` and
  `tour-complete`; `vouch` in CI) do not count: they fail or are skipped
  because it did not pass. When `build` is lost, the workflow's conditions
  skip `tour` and `contact-sheet`, and `tour-complete` fails on a ready
  pull request, is skipped on a draft and passes on a manual run (run
  52348602978 showed the ready pull request; see below).
  Any other skipped job does not count either, `tour` after a lost `build`
  included: it neither stops a rerun nor starts one.
  It does not rerun a run with a real failure or a job cancelled after it
  started, a run that a person or a newer push cancelled (such a run ends
  as `cancelled`, and the jobs that need a Mac job are cancelled too; the
  one cancelled run it does rerun is the watcher's, below), a run
  whose branch has moved on or has a newer
  run (a higher run number for the same event and branch; on a pull request
  both workflows cancel the older run, so rerunning it would cancel the new
  one), a run whose pull request is closed or
  merged, a fork's run, or a run at its last attempt
  (`MACOS_ATTEMPTS` in `.github/macos.env`, with its owner and the
  condition that removes it all). The rule is `decide` in
  `scripts/ci/retry_macos.py`; `scripts/tests/test_retry_macos.py` runs it
  on recorded runs and holds the workflow to its three permissions and to
  main's code. A rerun must still pass `tour-complete`. Past the last
  attempt, rerun by hand: `gh run rerun <id> --failed`. `beta` is not
  covered: a person starts each TestFlight run, watches it and reruns it.
  A push to `main` or a manual run has no pull request to close, so the
  other rules decide. A `pull_request` run for which the API lists no pull
  request at its commit is a doubt, so it is not rerun. Nor is a run that
  the API does not yet call `completed`: the script says so and does not
  ask again, and a person reruns it.
  The workflow holds a token that can write, after a run whose code and job
  names a pull request chose. So it checks out main's own commit
  (`workflow_run` runs main's copy) and downloads no artifact (of the
  watcher's marker, below, it reads the name alone); only the run
  id and the attempt leave the event, through `env`; the script reads the
  rest from the API and prints no branch, title, job name or annotation, and
  a failed call prints a fixed label, with the HTTP status if there is one,
  and fails the job. The token gets `actions: write` for the rerun,
  `checks: read` for the annotations and `contents: read` for the checkout
  and the branch's commit.
  If `contact-sheet` or `tour-complete` also has a fault of its own, the
  rerun does not see it, because the job fails or is skipped anyway. The
  fault costs at most the attempts left, and it still shows once the Mac jobs
  pass; that run is not rerun.
  The script reads the newest run and the branch's commit last, just
  before the rerun. Three gaps stay open, the first two only for the time
  of a few API calls, so there is no lock. Owner of all three: the repo
  owner; close one if it happens.
  First, a push, or a new run on the same commit (the pull request marked
  ready or reopened), after the check that would see it (the branch's
  commit, the newest run) and before the rerun request. The rerun then
  cancels that one newer run, which ends as `cancelled`, so nothing reruns
  it: a person must (`gh run rerun <id>`). On the same commit
  `tour-complete` may then show as skipped, which is not a pass. On `main`
  the rerun waits for a CI run that has started; it can cancel only one that
  is still waiting behind that run. A CI run pushed to `main` during a rerun
  waits for the rerun to end, and a third push cancels the one that waits,
  as with any CI run on `main`.
  Second, a pull request closed or merged, with its branch left in place,
  after its state is read. It costs one run nobody needs.
  Third, on `main`, a manual CI run that waits behind another run: the
  newest-run check compares runs of one event, so it does not see that run,
  and the rerun cancels it.
- Shown on `main`: the token may list pull requests, and GitHub accepts its
  rerun. Screenshots run 52016461323 lost one tour job in attempt 1. Retry
  run 52098200154 (2026-12-27, with the first form of this workflow, for the
  tour alone) printed "Run 52016461323, attempt 1: rerun, because the queue
  cancelled 1 job(s) before they had a runner, and no other job failed.",
  and the Actions bot started attempt 2. If the list call fails one day, the
  summary gives the count and the HTTP status, and nothing is rerun.
- Shown on 2026-12-27: the end of an attempt that this workflow started
  starts it again. Run 52016461323 lost the same tour job in attempt 2, which
  the Actions bot had started, retry run 52101660386 reran it, and attempt 3
  passed. So the limit is what ends a run that always loses jobs; a test
  drives the script through one: two reruns, then none. A run can need more
  than the limit: run 52099843704 lost one tour job in each of attempts 1 to
  4 and passed on attempt 5, and a person started the last two.
- Shown on 2026-12-27, by one run: a run whose only bad job was lost to the
  queue ends as `failure`, which is what the script needs to rerun it. In
  attempt 1 of CI run 52152291617 GitHub cancelled `macos`, `vouch` was
  skipped, no job failed, and the run's conclusion was `failure`. It passed
  when a person reran it.
- Shown by Screenshots run 52348602978 (PR #71, a ready pull request), for a
  lost `build`. In attempt 1 GitHub cancelled `build` in the queue and put
  its annotation on it once, `tour` and `contact-sheet` were skipped,
  `tour-complete` failed, and the run ended as `failure`. The rerun of the
  failed jobs (attempt 2) built again and started the tour jobs that had
  been skipped. Once `build` had passed, `macos-retry.yml` on `main` started
  attempt 3.
- Not shown yet: that a lost `build` on a draft or manual run ends the run as
  `failure`. No other job fails there, as in the CI run above. If the run
  ends as `cancelled`, nothing is rerun. Owner: the CI maintainer, who
  replaces this item with the id of the first such run.
- Seen once, in attempt 4 of the same run: the large-light 1-of-2 job failed
  because the app crashed at `gallery-diet-01` in Apple's accessibility code
  (`EXC_BAD_ACCESS`, `SIGBUS`, on `AXBinaryMonitorQueue`, in
  `-[AXBinaryMonitor _loadedImagePathsMatchingName:]`, with no frame of the
  app; the audit gave error -51, "Invalid XCUIApplication"). The same state
  passed on large-dark with the same products, and on large-light in
  attempt 7. A second sighting needs an owner and a rule, not a rerun.
- The number of attempts is to be set from data. Each run of
  `macos-retry.yml` writes "Mac jobs lost to the queue: 2 of 12" with the
  workflow, run and attempt to its job summary and its log, for a run that
  passed or was cancelled too (cancelled runs since the runner-wait rule,
  below); the second number is the Mac jobs that asked for a machine in that
  attempt and got one or were lost. Read them with
  `gh run list --workflow macos-retry.yml --limit 1000`, leaving out the
  skipped runs, and `gh run view <id> --log`, within the days GitHub keeps
  logs. Owner: the repo owner, who reviews `MACOS_ATTEMPTS` after ten full
  tours. A first estimate: on the day of the first tour in the group (run
  51979696435), GitHub lost four of nine Mac jobs, two of them among that
  tour's first five. If each job were lost at that rate, apart from the
  others, all 13 tour jobs would pass within three attempts about 30% of the
  time ((1 - (4/9)^3)^13), and within five about 80%. Nine jobs of one
  afternoon are too few to set a number by, and the losses may come together,
  since they follow how many machines GitHub has free that hour. The estimate
  leaves out `build`: one more Mac job in each run is one more chance of
  loss, and no tour job can start before it passes.
  Nothing else in this repo asked for a machine while the tour's two lost
  jobs waited: turns do not prevent this loss.
- *The runner-wait rule* (**new**): a macOS job that has asked for a runner
  longer than `MACOS_RUNNER_WAIT` (10 minutes, `.github/macos.env`) counts
  as lost, and must not hold the group until GitHub gives up.
  - *Evidence.* 82 macOS jobs took turns between 2026-12-26 21:53 UTC and
    2026-12-28. GitHub cancelled 23, each 15, 30, 45 or 60 minutes after the
    Mac was free for it, 24 on average. Of the 59 that ran, 33 had a runner
    within seconds, 16 at about 5 minutes, 7 at about 10, and 3 later (15,
    20 and 65). The 7 sit on the limit itself, so 10 minutes may stop more
    than those 3; the first phase must count them.
  - *How.* `ci.yml` and `screenshots.yml` each have a job `runner-wait`,
    which calls `.github/workflows/runner-wait.yml` (**new**). It runs
    `scripts/ci/runner_wait.py` on Linux, outside the group. It starts under
    the same `needs` and `if:` as the workflow's first Mac job, so not when a
    record or the scope skips that job. No job needs it, and
    `continue-on-error` keeps its result out of the run's. It ends when a job
    that needs the Mac jobs has started or ended, at the latest after 345
    minutes.
  - *How often it asks.* Once a minute while a Mac job of the run asks for a
    runner; every 3 minutes otherwise, and after a failed call. All jobs of
    the repository share 1,000 API calls an hour, and each watcher holds a
    Linux runner. The docstring of `runner_wait.py` gives the arithmetic for
    the ten waiting runs this supports. A run, and so its retry, ends up to 3
    minutes later than without a watcher.
  - *What it measures.* The time since a poll first saw the job ask, not a
    time from the API: a job lost in the queue has the same `created_at` and
    `started_at`. So a wait starts up to 3 minutes late and ends up to a
    minute early: the true wait is up to 4 minutes longer than the one shown,
    and more if a call failed. The watcher needs a Linux runner first: a job
    that already asks in the log's first poll may have asked for longer, by
    up to the time the watcher itself waited. For the seven jobs on the
    limit: one that waited 10 minutes can show as 6 to 10, so read every job
    that ran and shows 6 or more, not only those past the limit, and leave
    out a job that already asked in the first poll of a watcher that started
    late. The summary's "would have acted" is still what the acting watcher
    would do, since it measures the same way.
  - *Phase 1, observe only (now; `MACOS_RUNNER_WAIT_ACT=0`).* Each poll logs
    every unfinished Mac job's `status`, `created_at`, `started_at` and
    `runner_name`. The job summary gives each job's longest wait and when the
    watcher would have acted. It can only read, and it exits 0 whatever
    happens.
  - *Phase 2, act (`MACOS_RUNNER_WAIT_ACT=1`).* The watcher cancels the run
    and `macos-retry.yml` reruns it (next item). It reads the job once more
    just before it cancels, and leaves the run if the job has a runner by
    then.
  - *Before the switch is 1.* The evidence it needs is beside it in
    `macos.env`. The code needs these too; none is built. Owner: the repo
    owner, who sets the switch only when each is closed, with a test.
    1. *No cancel that the retry will refuse.* The watcher reads only the
       wait. In attempt 9, after eight stopped ones, it would cancel again
       and the retry would refuse, so the run is dead. In CI, `linux` fails
       at minute 3 and `macos` still asks at minute 11: the watcher cancels,
       the retry refuses because a job failed, and nobody gets the `macos`
       result. One function, shared by both scripts, must say whether a
       rerun can follow, before the marker goes up.
    2. *A cancel call that fails here and works at GitHub.* The answer is a
       502, the script exits at once, and the watcher can end as a failure
       before the cancel reaches it. The run ends as `cancelled` with a
       watcher that was not, so nothing reruns it. After a failed call the
       watcher must still wait `CANCEL_GRACE`.
    3. *Watching on.* After a cancel it declined, or one that failed and did
       not take effect, the watcher must go on watching the attempt's later
       Mac jobs. Today it ends there.
    4. *A rerun without a watcher.* All tour jobs of attempt 1 get a runner
       and one fails; the watcher passes. A rerun of the failed jobs leaves
       it out, so in attempt 2 a job can hold the group for up to an hour
       again. The same follows a job GitHub itself cancelled.
    5. *A marker that undoes someone else's cancel.* See "A forged marker"
       below. The repo owner closes it or accepts it here.
    6. The commit that sets the switch changes the test that pins it to 0
       (`Settings` in `scripts/tests/test_runner_wait.py`) and gives the
       watcher `actions: write` in the three workflow files. A test fails if
       the switch changes without them.
  - *Changing the numbers.* `.github/macos.env` is among the inputs of the
    `macos` record and of the full tour's, as all of `.github/` is. So each
    change to these numbers, or to a comment beside them, makes `macos` and
    the tour run again.
  - *Another Mac job of the run on a runner.* A cancel would end it too, so
    no job counts as late while one is. This cannot happen while
    `MACOS_PARALLEL` is 1 and all Mac jobs share one group; it could if that
    number is raised.
  - *The watcher in a rerun.* A rerun of the failed jobs leaves out a job
    that passed. After its cancel the watcher therefore waits to be cancelled
    with the run, so the next attempt has one. After a watcher that passed,
    in either phase, such a rerun, by `macos-retry.yml` or by hand, has no
    watcher and gives no log. A person who cancels the run cancels the
    watcher too; a rerun starts it again, and it counts from zero.
  - *What a cancel costs.* When GitHub cancels one tour job, the others go
    on. The watcher's cancel ends them all, with any Linux job still running,
    and the rerun joins the end of the group's line.
  - *What the first runs showed* (pull request 72 at `3eb26f9`, 2026-12-29,
    times in UTC; attempt 1 of each run). In both, the API named the
    watcher's job `runner-wait / watch`, as `retry_macos.py` expects.
    - A job GitHub lost, `build` in screenshots run 52620985856. The watcher
      started in the same second as `build`. It logged `build` as `queued`
      with no runner on 15 polls a minute apart, 21:48:51 to 22:02:57, each
      with a `started_at` equal to its `created_at` (21:48:38). GitHub
      cancelled the job 15 minutes after it asked. The watcher ended by
      itself at 22:03:59 as a success, its marker and cancel steps skipped.
      The run ended as `failure`, and `macos-retry.yml` reran it.
    - A job that ran, `macos` in CI run 52620985871. It was `pending` on 5
      polls 3 minutes apart, 21:49:01 to about 22:01, while that `build` held
      the group. It was then `queued` on 10 polls a minute apart from
      22:04:05, and `in_progress` from 22:14:10, with a `started_at` of
      22:13:43. The watcher ended at 22:44:20 with the run, as a success, and
      the run passed.
    - So both support `is_asking()` in `runner_wait.py`: `pending` means that
      the group holds the job, and `queued` with no runner that it asks. That
      is one lost job and one that ran, of the five and five the switch needs.
      If a later log shows a held job as `queued`, the wait includes the turn
      in the group and phase 2 must not start.
    - The job that ran waited 9 to 10 minutes, on the limit itself. After the
      seven above, this is a second sign that 10 may be too low. The number
      stays until the summaries settle it. Owner: the repo owner.
    - Attempts 2 to 4 of the tour had no watcher, as "The watcher in a rerun"
      says. Attempts 2 and 3 lost three legs to the queue, after 53, 30 and
      about 30 minutes with no runner, and no log shows those waits. Attempt
      4 passed; a person started it, since `MACOS_ATTEMPTS` was spent.
  - *Not shown yet.* Owner: the CI maintainer, who replaces each with the
    runs that show it.
    - The text of the job summary. We could not read it through the API, so it
      must be read on the run's page.
    - More than a few watchers at once.
    - Every part of phase 2, the next three included.
    - That a run can be cancelled while its job asks for a runner, that it
      ends as `cancelled`, and that the group's next job then starts.
    - That asking again gets a runner sooner than waiting on.
    - That one lost job says nothing of the next, which the number of reruns
      assumes.
- *A run the watcher cancelled* (the acting half of the runner-wait rule;
  nothing here happens while `MACOS_RUNNER_WAIT_ACT` in `.github/macos.env`
  is 0). GitHub can cancel a run, not a job, and it ends as `cancelled`, as
  when a person cancels it. So the watcher first uploads a marker, a small
  artifact named `runner-wait-attempt-<attempt>-job-<job id>`, and then
  cancels. `macos-retry.yml` starts for cancelled runs too, and
  `retry_macos.py` reruns the failed jobs of one only when a marker names
  the attempt that ended and a Mac job of it that never had a runner and that
  GitHub did not cancel itself, and the watcher was cancelled with the run,
  as it is after its own cancel. Every other cancelled run stays as it is.
  The other rules hold too: no newer push or run, an open pull request, no
  fork, and no job that failed (a job cancelled with the run, a Linux one
  included, is no failure and runs again). The workflow's `if:` cannot read
  the switch, so while it is 0 each cancelled run costs one short Linux job
  that reads no marker and reruns nothing.
  - *Its own count.* `MACOS_RUNNER_WAIT_RERUNS` (8) limits the attempts the
    watcher may stop, and those do not count against `MACOS_ATTEMPTS`. When
    GitHub cancels a tour job, the rest of the run goes on, so one attempt
    can lose several jobs. A cancel ends the attempt at its first lost job.
    The arithmetic behind the 8 is beside the number. No attempt from the two
    numbers added up (3 + 8 = 11) on is rerun, whatever the markers say. The
    script reads the markers only when they can change the answer, so a
    failed read costs neither the count of a failed run nor a rerun that
    needs no marker.
  - *A cancel that does not happen.* If the job gets a runner while the
    marker goes up, or the cancel call fails, the watcher ends and the run
    goes on. Its marker stays, but the watcher was not cancelled with the
    run, so a person's later cancel stands. Items 2 and 3 above are about
    the rest of that attempt. That the marker gives the run one attempt more,
    within the 11, is accepted. Owner: the repo owner, who looks at it again
    if the watcher's log shows it twice.
  - *A forged marker.* A pull request from this repo can edit its own
    workflow, and upload or delete any artifact of its run. Reruns stay
    within the 11 attempts. But they are more than its author could start by
    hand: a marker uploaded as soon as the Mac job is listed, by a watcher
    that then sleeps, makes the retry start again a run that a maintainer
    cancelled to free the Mac, and nobody has to act for it. One way to close
    it: act only when the run's copies of the workflow files and scripts
    match main's. Owner: the repo owner (item 5 above). The name gives two
    numbers and nothing else, and no text of it is printed. A fork's run is
    never rerun.
  - *A person cancels at the same time.* Before the marker is up, the
    person's cancel ends the watcher, so there is no marker and no rerun.
    In the seconds between the marker and the watcher's cancel, the two look
    the same and the run is rerun once; the person cancels it again, and that
    attempt has no marker. If the job got a runner in those seconds, the
    script does not rerun: a person may have cancelled it, so a person reruns
    it.
  - *A newer push.* It cancels the run, or finds it cancelled. The branch has
    then moved on, so nothing is rerun, with a marker or without. The gap
    between that check and the rerun is one of the three gaps named above.
- Not shown yet of the group: that a job it holds for another run's job is
  outside the runner's queue too. The first two runs in the group that
  overlap must show a job held over 50 minutes that then ran. Owner: the
  repo owner; replace these sentences with that run's id.
- `tour-complete` (**new** job, ubuntu, skipped on drafts) runs after
  `tour` with `!cancelled()`, so on a ready PR it skips only when the
  whole run was cancelled (a new push replaced it), never because the tour
  failed or skipped, and
  runs `scripts/screenshots/check_full_tour.py` (**new**) over the tour
  output. On a `pull_request` event it fails unless the tour jobs
  succeeded (a failed or cancelled tour fails it, and so does a skipped one
  unless an earlier run stands for it, below), every state
  in `TourRegistry.states`
  (read with `tour_state_names`) has a first screen and an audit log in
  every configuration, `TourWeights.json` stamps no weight "estimate", and
  `UITests/TourPending.json` (planned states waiting on a gap, each with
  its area and gap; the lint fails when one is also registered) is empty.
  A scoped run, a tour split by guessed seconds, or one that skips a
  planned state can never pass it. A manual run (`workflow_dispatch`) is
  not gated: the script prints the same problems as notices and exits 0.
- A full tour that passed counts for a later run on the same inputs
  (`scripts/ci/tour_record.py`), as a `macos` pass does in `ci.yml`. The
  two share their record rules (`scripts/ci/engine_only.py`).
  - *The key* is a hash of every Apple build input (every tracked path not
    on `.github/not-apple-inputs.txt`; `.github/` and `scripts/ci/`
    always) and every path on `.github/tour-inputs.txt`: the tour's
    scripts and what they import, without the two store-shot scripts
    that share their folder. A test follows the imports of every
    script the tour runs and fails on one outside the key. So a change to
    docs or to the lint alone does not tour again, and any doubt means a
    tour.
  - *Looking*: on a pull request, a draft included, the `scope` job runs
    the base commit's copy of the script and lists, so a change to these
    rules does not judge itself by accident. That is all the copies do:
    someone who can push to this repo can still edit the workflow. The
    script looks only when the pull request's base is the repo's default
    branch, as GitHub's event file names both; on another base, whoever
    writes that branch writes the rules, so the tour runs and the run page
    says why. A record counts only if its run was a
    `screenshots.yml` run of this repo on a pull request, not from a fork;
    its one `build` job succeeded; every row of the matrix toured and
    succeeded; `contact-sheet` passed (it fails on audit findings that
    `tour-complete` does not read); `tour-complete` passed, and ended
    before the record was made; `build`, every `tour` job and
    `tour-complete` ended in the last 7 days (`MAX_AGE`);
    and the tree rebuilt from the record's commits has the same key. The
    record's own age does not count, here or for `macos`: a rerun of
    `vouch` alone makes a new record of an old pass. A rerun of some jobs
    does not renew the others: on 2026-12-26 the jobs list
    (`filter=latest`) of run 51918649241, after six attempts, still gave
    each job that had not run again its first `completed_at`. A base
    without the script, an error or no such record means the tour runs. A
    manual run always tours.
  - *Passing*: `build`, every `tour` job and `contact-sheet` are skipped.
    `tour-complete` runs and passes, and its summary names the earlier run,
    its head commit and its pull request. The pass carries over. The
    screenshot inspection (Definition of done, item 5) carries over only
    when that run was on the same pull request; otherwise open that run's
    contact sheets and inspect them. GitHub keeps them longer than the
    record. `scope` hands on when the oldest of that run's `build` and
    `tour` jobs ended, and `tour-complete` fails when that is over 7 days
    ago (the same `MAX_AGE`): a rerun of `tour-complete` alone
    reads what `scope` found in an earlier attempt. Its error says to rerun
    all jobs, which looks again.
  - *Writing*: the `vouch` job stores the record after `tour-complete`
    passed on a ready pull request's full tour. A manual run, a draft (even
    one that ran the full tour) and a run that passed by a record write
    none, so no pass can renew itself past the 7 days.
  - *The cost*: the key leaves out the runner image and the simulator
    runtime, which GitHub changes about weekly; the 7 days bound that.
- A Swift test that reads the source tree must be in `SOURCE_TREE_READERS`
  (`scripts/ci/engine_only.py`) with the paths it reads, so that none of
  them is left off the build inputs. The gate finds a reader by `#filePath`,
  or by a name another file of its target makes from it: a path, or a helper
  that returns a file's text or `Data`. A test fails on an entry whose file
  never names the last part of the path, and on a plain string that holds a
  path with a slash, from the repo or package root, when the entry holds
  nothing in or above it. It sees no other missing path. The finder reads
  patterns, not Swift syntax. These limits are the engine maintainer's (a
  role) until it reads Swift syntax. The forms known to be missed include:
  - declared as: a name in a nested type or in a type indented inside `#if`,
    an instance member, a subscript, an untyped `var`, an untyped `let` made
    with `try`, a tuple, the second name of one `let`;
  - a helper that returns anything but `URL`, `String` or `Data` (decoded
    values, `[UInt8]`), that hands the path or text to a closure, that has a
    closure parameter on its own line before the return type, or whose body
    has text at the start of a line (`#if`, a multi-line string) before it
    uses the path;
  - used through a typealias, a subclass, a protocol extension, a generic type
    (`Paths<Int>.root`) or the module's name (`ATests.Paths.root`), in the
    short form (`.root`), or with `Paths` and `.root` on two lines;
  - used in an extension written `extension Module.Paths` or indented inside
    `#if`.
- CLAUDE.md DoD item 4 asks that the screenshot workflow's `tour-complete`
  job passed on the ready PR's final head commit, by a full tour in that
  run or by naming the earlier full tour that passed on the same tour
  inputs; a draft's tour does not count, and a skipped `tour-complete` is
  not a pass. A merge without it breaks DoD item 4.

### 7.2 D4: one test per dropped-act case

In `DecideRebuildTests` (A):

1. an answer to a question the new context no longer asks is dropped;
   later answers still apply where the new session asks them;
2. a refine with no strict improvement under the new filter is dropped,
   and so is one that names a dish no longer approved;
3. `recommendNow` when the new context has no dish is dropped, and the
   state is `.noDishes(canUndo: false)`;
4. `choose(dishId)` is dropped when the session may no longer show the
   dish (the new filter removes it), or when earlier dropped acts made
   it the primary already (`choosing` gives nil). A chosen dish that is
   still showable but no longer among the alternatives is not dropped:
   it becomes the primary. In every case the primary passes the filter;
5. restrictions that pass no dish give `.noDishes(canUndo: false)`; the
   acts stay in the model, and removing the restriction brings the
   session back;
6. any drop sets the notice; no drop sets none;
7. a refine that names a dish the new filter fails is kept unless case 2
   drops it, and no reason or contrast names that dish.

### 7.3 Where the code changed a first ruling (approved)

- **D14.** Undo (7.43 ms) and rebuild (8.63 ms) pass 5 ms at the history
  cap and stay on the main actor. The guard is a release `wsie-sim` gate,
  not an engine-suite test: `swift test` builds Debug, 10–25× slower.
- **D15.** A plain fresh context changed every measured session, so
  `rebuild()` reads the history through the live start's `HistoryMark`
  and sets the opener back (2.5, steps 1 and 2).

### 7.4 The features typecheck

`scripts/typecheck_features.py` compiles `WSIEFeatures` and its tests on
Windows and Linux, before any macOS job runs. It copies the package under
`.build/`, puts the stand-ins in `scripts/typecheck/stand-ins/` in place of
Apple's modules, and builds it against the real GRDB and the real
declarations of every layer. The copy's manifest is the kit's own
`Package.swift`, so each layer keeps its real dependencies, settings and
language mode. GRDB is held to the commit in the script (`GRDB_PINS`) when
it is fetched, and on every use to the hash beside it, taken over the very
bytes that are built; no later use runs git in the clone. A second, release
build compiles `WSIEFeatures` for what `#if DEBUG` leaves to its `#else`.
The first, debug build also compiles `TourAudit` and its tests, which the script
does not run, on a `CGRect` with none of CoreGraphics' additions
(`docs/compile-risk.md`, "Foundation-only targets on Apple").
One run at a time works in a worktree; a second fails at once and says so.
Preflight runs the script with `--swift`; CI runs it in the
`features-typecheck` job. With `--test`, a step of its own in both, it then
runs the feature tests once on that build, within a time budget
(`TEST_SECONDS`): a run past it is stopped with all it started, fails and
names the tests that had not finished. Nothing runs it again.

- **A pass proves** that the feature code and its tests agree with
  `WSIEData`, `WSIEServices` and `WSIEDesign`: names, types, missing
  imports of those modules, and actor isolation. Passing tests prove the
  models' own logic over the real catalogue, engine and store.
- **A pass does not prove** that any Apple symbol exists, takes those
  arguments or behaves so: the stand-ins are written from memory, and the
  tests run on them. It does not check what `scripts/typecheck/cuts.json`
  leaves out, or a layout. Only a Mac build retires an entry in
  `docs/compile-risk.md`.
- **Known limits**, where Xcode may refuse what passes here: breaking main
  actor isolation inside a view's `@Sendable` closure gives only a warning;
  and the stand-in `Binding(get:set:)` takes closures that are not
  `@Sendable`.
- **Known fault**: on Windows, Swift 6.2.4 sometimes dies while it compiles
  GRDB and lists no error; the cause is not known. Measured 2026-12-25: 5 of
  24 forced release compiles, 2 of 12 with LF files and 3 of 12 with CRLF; a
  debug build died so too. It can strike whenever GRDB compiles afresh, such
  as the first run after a fetch. The script does not retry; its failure
  text says to run it again. Owner: the build maintainer, who measures again
  at the next toolchain version and deletes this entry and the script's line
  if the fault is gone.
- `cuts.json` is the one list of what is left out of the real sources, each
  entry with its reason. An entry whose file is gone, or that finds nothing
  to cut, fails the check.
- When a correct Apple call fails for want of a stand-in, add the stand-in,
  no wider than the call. Never change a correct call to suit one.

### 7.5 The audit's text log

A finding with no element does not say which text it means. The audit's
own debug log does, so `run_tour.sh` can stream the lines that say "Reporting
the following feature as inaccessible" from the simulator to
`build/logs/audit-text-<name>.log` (the configuration and shard), in the
diagnostics artifact. In the probe (screenshots run 52255801288) each of the
25 lines gave the text, its frame and a confidence.

It is off by default, on every pull request too: no gate reads it, and
what it costs is not known. In screenshots run 52282386284, which carried
it, large-light 1-of-2 took 152 to 244 s longer than each of three earlier
legs without it, over the 31 states they share that show no results map, but
large-light 2-of-2 took 1,017 s against 1,014 s over 33 shared states. The
slow leg's runner also started busier. What slowed it is unproved.

To turn it on, start the workflow by hand, with few states to keep it short:
`gh workflow run screenshots.yml --ref <branch> -f audit_text_log=true
-f only=<states>`. The script reads it as `AUDIT_TEXT_LOG`.

The log is evidence for a person, never a gate. The stream starts just
before the tour and stops when the script exits; if it ends early, the job
warns and goes on. A file with no such line proves nothing (`log stream`
writes a header of its own): the lines are Apple's, not an interface, and
an Xcode that words them another way, a stream that stopped and a tour with
no finding all leave no line. Read the
tour's own findings first. The probe also turned on debug logging for the
`com.apple.AccessibilityAudit` subsystem; the lines carry no subsystem, so
the tour does not, and the first run with the log on and a finding shows
whether that is right. Owner: tour maintainer (a role). It goes with
`AuditPolicy.liveMap`, unless another finding needs it by then.

---

## 8. Owner's phone pass

D12: "I'm having this" is the only way to Nearby. Does the label stop
people who only want to look? Telemetry that sizes it: `dish_accepted` →
`places_shown` → no `directions_opened` before the next
`session_started`, read per install in time order (events carry no
session id; a cover closed at the location ask leaves no `places_shown`,
and closing the cover logs nothing; D18).

VoiceOver on: after a refine chip or a tile tap, the phone reads the new
dish's name and reason once. The app moves no focus (D16), and the new
dish is a new view, so check too that focus does not land somewhere
unhelpful, such as the top bar.

Save a dish on the reveal, open Meals, remove it there and close Meals:
the reveal's bookmark is off, and a tap turns it on again (1.4).

Haptics, which no test or screenshot shows: the error tap when a rebuild
fails, and none after Delete everything.

Taps at the edge of a screen change. Start over, like every control on
the reveal, takes no tap until the reveal settles: does it feel stuck?
Tap "I'm having this", then Meals or Settings at once, as Nearby opens:
which screen shows, and does closing it lead somewhere sensible? Start
over sits where Meals sits on the home screen: does a double tap on Start
over open Meals?

Meals with VoiceOver on: after Remove, and after Yes or No on "Did you eat
it?", the control that had focus is gone. Does focus land on the next row
or the answer, and not back at the top of the sheet? No code moves it
today; if it jumps, branch C adds the focus move.

Meals with VoiceOver on, when "Forget this dish" fails: does it speak
"Couldn't forget."? The confirmation sheet closes in the same update that
posts the words, so the closing sheet may cut them off. Not confirmed; a
debug build needs the store's write fault armed to reach it. If the words
are lost, branch C posts them once the sheet has gone.

Meals with VoiceOver on, with more than 20 meals in History: swipe right
from the first row to the last. Does focus pass from row 20 to row 21 with
no stop, no repeat and no jump to the top, and does it reach the oldest
meal? The list builds 20 rows at a time and adds the next page when the
last built row comes on screen. If focus stops at row 20, branch C starts
the next page earlier.

A place row with VoiceOver on, at AX4 and AX5, which the tour does not
run: swipe right through one row. Is the order number, name, facts,
bookmark, Directions, then the rating line (DesignDoc, section 2, Place
row)? The rating needs a build with Yelp on; without one, check the rest.

---

## Gaps in lower layers

Smallest addition that fits each layer's rules. PRs and order in 6.3.

| # | Layer | Gap | Addition | Blocks |
|---|---|---|---|---|
| G1 | DishEngine | No way to make an alternative the primary; DesignDoc says a tile "swaps it with the main dish" | `SessionAction.choose(dishId)` and `Session.choosing(_:) -> Session?` for any dish the session may show: a shown alternative swaps slots with the primary; another showable dish (such as the `closest` of `.noStrictImprovement`) becomes primary with alternatives recomputed; nil for the current primary, an unknown id or a dish the session may not show. A held-back dish may be chosen; engine-spec section 3's rule becomes "never the engine's own pick". Reason and contrasts recomputed, replayed like other acts; no interim app-side focus (D16) | A (lands before A starts) |
| G2 | WSIEData | No storage for the telemetry queue bytes (`TelemetryQueueStoring`, Services) | one-row table `telemetry_queue (data BLOB)` in v1, `SettingsRepository.telemetryQueue()` / `setTelemetryQueue(_:)`, cleared by `deleteEverything`. Empty bytes: nil or empty `Data` removes the row, so an empty queue reads back nil; the table refuses `X''`. Bound: `SettingsRepository.telemetryQueueMaxBytes = 262_144`; the repository enforces it, throwing `.tooLarge` and keeping the old bytes, and the adapter logs and lets the client keep its queue in memory. Size: the client holds at most `queueCapacity` (500) events, its pending batch of up to `batchSize` (50) included; `DataTelemetryQueueStoreTests` (S) builds more than that, 500 queued plus a pending batch of 50, each the largest event with the longest dish id, and fails if it does not fit | shell |
| G3 | WSIEServices + edge | No lookup of a place by `PlaceRef`; `RestaurantProvider` only searches | `protocol PlaceLookup { func place(_ ref: PlaceRef) async throws -> Place? }`; Apple by place id (`MKMapItemRequest`, compile risk); Yelp through an id mode on `wsie_nearby` with the same field allow-list, limits and attest; a fixture lookup over `PlaceFixtures`; answers go in `PlaceCache` only (D9). 2a is in `PlaceLookup.swift`: the rules 2b's lookups must match, `NoPlaceLookup`, `FixturePlaceLookup(.recorded | .failure)`. 2b: `YelpEdgeProvider.place`, `ApplePlaceLookup`, `LivePlaceLookup` (pauses, search priority, cache by ref; 6.3), and `PlaceLookup.resume()` | shell (2a: protocol, fixture), C (2b: live lookups) |
| G4 | WSIEData | No session snapshot store | one-row table `session_snapshot (data BLOB, saved_at REAL, start_seq INTEGER NOT NULL, started_at REAL NOT NULL, last_event_id INTEGER NOT NULL, read_rule TEXT NOT NULL)` in v1, `SessionSnapshotRepository.epoch() / save(_:epoch:mark:) / load() / clear()`, `saved_at` from the store clock on save; the four mark columns hold the saving session's `HistoryMark`, its one stored copy, which `load()` returns as `SessionSnapshot.mark`; cleared inside `resetTaste`, `forgetDish`, `deleteEverything` and the live start (`startSession`, which keeps the epoch). Empty bytes: `save` throws and the old snapshot stays. Epoch: `settings.wipe_seq`, bumped only by `deleteEverything`; a save with an older one throws `.staleEpoch` and writes nothing; a save under a mark older than the newest live start throws `.endedSession` and writes nothing (2.5). Residue: Start over, the live start's clear and saves leave old bytes in the `-wal` until the next erase or open (2.5). Nearby's slot (2.5): a second one-row table, `nearby_snapshot (data BLOB, start_seq INTEGER NOT NULL)`, no save time, through `saveNearby(_:epoch:mark:) / loadNearby() / clearNearby()`, the same epoch and mark fences; `clear()`, the live start and the three erase paths delete it with the snapshot, `clearNearby()` deletes it alone | shell, A, B |
| G5 | WSIEData | No first-launch flag | `settings.intro_done INTEGER` in v1, `introDone()` / `setIntroDone()`; `deleteEverything` sets it back to 0, so the card shows again (D11) | shell, A |
| G6 | WSIEServices | `FixtureProvider.Outcome` has no "never answers", so the loading state cannot be held for the tour | `case waitsUntilCancelled`; `CoordinatorEdgeTests.aWaitingProviderHoldsTheSearchWithoutFallback` fails if the coordinator answers or falls back to Apple while Yelp waits | shell |
| G7 | WSIEDesign (assets) | No Yelp logo or Yelp star images in any target; `WSIEYelpAttribution` draws them, in its two forms (the full line; the link-only form) | Yelp's official logo and star images (half steps 1–5, light and dark) fetched from Yelp's own source, with a `WSIEYelpStars(rating:)` view. The task records the source URL and the terms in the PR and in acknowledgements, and stops and asks the lead if the terms bar redistribution in a public repo | B, D |
| G8 | WSIEDesign | No Swift for the "Ask without" lines ("Usually made with {item}. Ask for it without.", "Ask for the {restriction} version.") | `WSIEDietCopy.askWithout(item:sometimes:)` and `.askVersion(restriction:)`, with tests, so features never build diet copy | A |
| G9 | WSIEServices | `InstallID.loadOrCreate(in:)` duplicates the data layer's id | remove it and `InstallID.generate()` (D13); `check-hygiene.py` fails on `UserDefaults`, `AppStorage`, `SceneStorage`, `CFPreferences…` or `NSUbiquitousKeyValueStore` in kit sources or `App/` (state outside the data layer, apart from `SharingOffMarker.swift`; `UserDefaults` is also a required-reason API, which the privacy manifest declares for that file alone), and on `SecItem…` calls outside `AppAttestClient.swift` | shell |
| G10 | WSIEDesign | No per-dish glyph map: `design/glyphs/README.md` gives a map shape and 20 examples, and no code maps a dish to `WSIEDishArt` | a WSIEDesign resource keyed by dish id (vessel, fill, toppings, placemat), which `scripts/gen_dish_art.py` draws from each dish's ingredients by one rule; no dish has a map of its own. The rule's data is `design/glyphs/dish-art.json`. The design lint runs seven checks on it (Bare, Base, Trace, Class, Coverage, Dead data, Placeholder; `design/glyphs/README.md`, Dish art) and fails while the resource is stale. Shallow: no per-dish research | A, B, C |
| G11 | WSIEData | A rebuild cannot read the history its live start read: every write trimmed the log to `historyMax`, and a read by time takes in events stamped before the start but written after it | `DataStore.startSession(...) -> SessionInput` (the context and its `HistoryMark` as one value) trims and reads in one transaction and ends earlier sessions; `sessionInput(asOf:...)` reads through the mark, bound to it, and never trims; writes only append; ids `AUTOINCREMENT` (2.5) | A |

Already true, so not gaps: the location purpose string
(`App/Info.plist`), which names who gets the location (section 5, the Yelp
switch); `DishSearch` strips qualifiers; the data layer's id
is a lowercase UUID `InstallID.init?` accepts; `SessionContext`'s fields
are public `var`s, so `rebuild()` needs no engine change.
