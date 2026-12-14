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
enum AppSheet: Hashable, Identifiable { case meals, settings, restrictions(RestrictionsEntry) }
enum RestrictionsEntry: Hashable { case settings, firstLaunch, noDishes }
/// Nearby, over the reveal.
struct NearbyRoute: Hashable, Identifiable {
    let dishId: String          // Dish.id
    let dishName: String        // for titles ("No Thai basil chicken nearby.")
    let search: DishSearch      // built from DishPick.search (WSIEServices DishSearch)
    let historyEntryId: MealHistoryEntry.ID    // "I'm having this" made it (D12)
    let sessionId: String
    let mode: SessionMode
}
/// Sheets inside Nearby and Settings.
enum NearbySheet: Hashable, Identifiable { case typePlace }
enum SettingsSheet: Hashable, Identifiable { case acknowledgements }
```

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
| First-launch card (inline on Decide home, D11) | A (card), D (sheet it opens) | Decide home while `settings.introDone()` is false (G5) | "Set restrictions" → Restrictions sheet; "Nothing to avoid" → card goes until Delete everything (G5) |
| Question | A | "Help me choose"; restore | answer → next question or reveal; Undo; "Just tell me" (`recommendNow()`); "Start over" → home |
| Reveal | A | engine step `.recommend`; restore | refine chips (stay); alternative tile → `session.choosing(dishId)` (G1, stay); bookmark (save, stay); "I'm having this" → Nearby cover (the only way in, D12); "Start over" → home |
| No dish fits | A | engine step `.noDishes` | Undo last answer; "Edit restrictions" → Restrictions sheet (D10); "Start over" |
| Nearby (map + place rows + place chips) | B | `router.openNearby` from "I'm having this" | Directions → Apple Maps (app backgrounds); place link → provider page; bookmark; close → reveal |
| Nearby: location ask (explain first) | B | `LocationNeed.notDetermined` | "Use my location" → system prompt; "Type a place" |
| Nearby: location denied / restricted / unavailable | B | `LocationNeed.denied`, `.restricted`, `.unavailable` | "Type a place"; "Open Settings" (denied only); "Try again" (unavailable) |
| Nearby: type a place (sheet) | B | any location state; "Change" on the "near …" line | submit → search with `OriginRequest.typed`; cancel |
| Nearby: place not found / lookup failed | B | `.placeNotFound(text)`, `.placeLookupFailed(text)` | edit text; "Try again" (lookup failed only); "Use my location" |
| Nearby: offline | B | `NearbyState.offline` | "Try again" |
| Nearby: no places | B | `NearbyState.empty` | "Type another place"; "Another dish" → close cover, reveal (D8) |
| Nearby: places service down | B | `NearbyState.providerDown` | "Try again"; "Another dish" |
| Meals (Saved / History segmented) | C | Decide corner button | "Did you eat it?" Yes/No; swipe: remove, "Forget this dish"; a saved place shows its looked-up name, or a dish-only row (D9); close |
| Settings | D | Decide corner button | Restrictions; Reset taste (confirm); data switch; Delete everything (confirm, D6); Acknowledgements; close |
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
    let location: any LocationProviding         // for authorization() / requestAuthorization()
    let directions: any DirectionsOpening
    let telemetry: any TelemetryRecording
    let placeLookup: any PlaceLookup            // G3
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
| 6 | `EdgeConfig(infoDictionary:)`, `URLSessionTransport()`, `NetworkReachability()` | `WSIEServices/Network/` | nil config is allowed: Yelp fails `.notConfigured`, Apple answers |
| 7 | attestor: `AppAttestClient(config:transport:)` on device, `NoAppAttest()` in the simulator | `WSIEServices/Attest/` | grace mode; never throws |
| 8 | one `YelpEdgeProvider(config:installID:transport:attestor:)`, `AppleSearchProvider()`, `ApplePlaceLookup()`, `CoreLocationService()`, `MapKitGeocoder()`, one `PlaceCache()`, one `SearchActivity()`, and the `PlaceLookup` (G3): `LivePlaceLookup(providers: [yelp, applePlaceLookup], cache:activity:)` over that cache and activity. `NoPlaceLookup()` is for previews only. The shell and PR 2b may merge in either order; the second to land writes this step as given here | `WSIEServices/Places/`, `Location/` | — |
| 9 | `RestaurantSearchCoordinator(providers: [yelp, apple], location:geocoder:reachability:cache:activity:)`, with step 8's cache and activity | `Places/RestaurantSearchCoordinator.swift` | — |
| 10 | `TelemetryClient(config:installID:appVersion: AppVersion.current(), transport:reachability:enabled: store.settings.telemetryEnabled(), store: DataTelemetryQueueStore(store))` | `Telemetry/TelemetryClient.swift`; adapter **new** in `WSIEFeatures/Shell/` over G2 | — |
| 11 | `FeatureDependencies`, `AppRouter`, `StoreEvents`, flow models | WSIEFeatures | — |

The adapter sits in `WSIEFeatures/Shell/`: the lowest target that sees
both WSIEData and WSIEServices, so its G2 bound test can run. Steps 1 and
2 take 51 and 82 ms on the build PC (release), behind the launch screen.

After the first frame, one detached task runs, in order:
`store.events.pruneExpired()` (PROGRESS: phase 8 owes the caller),
`attestor.prepare(installID:)` (Services owes "launch-time attest"),
`telemetry.flush()`. On `scenePhase == .background`: save the session
snapshot (2.5), then `telemetry.flush()`.

"Delete everything" changes the install ID; steps 5, 8 (Yelp), 9 and 10
hold it, so `rebuildAfterWipe()` (**new**) turns the old telemetry client
off (`setEnabled(false)` clears its queue) and rebuilds them.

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
calls `session.choosing(closest.dish.id)` (G1).

**`NearbyModel`** (B), one per `NearbyRoute`:

```swift
enum NearbyPhase {
    case asking(LocationNeed)               // explain screen before any prompt
    case searching(previous: NearbyState?)  // skeleton rows, or old rows dimmed
    case shown(NearbyState)
}
```

| `NearbyState` (Services) | Screen |
|---|---|
| `.results(r)`, `r.source == .yelp` | map + up to 3 rows + Yelp attribution (`WSIEProviderAttribution`) |
| `.results(r)`, `r.source == .apple` | same, under `WSIESourceHeader("From Apple Maps")`; no rating line |
| `.results(r)`, `r.rung > 0` | title "No {dish} nearby." then "Places for {r.matchedTerm}" (D8) |
| `.results(r)`, `r.unappliedRefinements` or `r.unappliedQualifiers` not empty | one line: "{words} not applied to this search" |
| `.empty` | "No places" state (D8) |
| `.offline` | Offline state, "Try again" |
| `.locationNeeded(.notDetermined)` | explain screen, then `location.requestAuthorization()` |
| `.locationNeeded(.denied / .restricted / .unavailable)` | Location state; "Type a place" always offered |
| `.locationNeeded(.placeNotFound(t) / .placeLookupFailed(t))` | type-a-place sheet with `t` kept |
| `.providerDown` | Places service down state |

The model keeps an undo stack of `(NearbyRequest, focus: Place.ID?)`.
Closer, Cheaper and Open now call `NearbyRequest.refined(_:current:)`;
"Another place" moves `focus` with `PlaceResults.place(after:)` and does
not search. The rows show 3 places starting at `focus`, in wrap order
(PROGRESS: up to 3 places and 3 pins in v1). Searches are async; a result
for a request the user has since replaced is dropped.

**`MealsModel`** (C): `segment: .saved | .history`, `saved: [SavedMeal]`,
`history: [MealHistoryEntry]` (`MealHistoryRepository.defaultLimit`),
`places: [PlaceRef: PlaceDisplay]` filled by `placeLookup` (G3, D9).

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
-c release wsie-sim --gates quality-gates.json`; today no workflow runs
it). The engine PR sets the bounds at 2 × the CI max, `owner: engine`,
`removeWhen: bounds reset from the first 10 linux CI runs`.

### 2.4 When each learning event is logged

`sessionId`: a lowercase UUID per engine session. `mode`: `Session.mode`.
`slot`: always nil, since no engine code reads `HistoryEvent.slot`; owner
engine, changes when learning reads it.

| User act | Data call (WSIEData) | Engine kind | Telemetry (`TelemetryEventType`) |
|---|---|---|---|
| Session starts asking | `settings.setPreviousOpener(question.id)`, after `SessionStart` has read the old value (2.5) | — | `session_started` |
| Question answered | — | — | `question_answered` (`questions`) |
| Primary dish card on screen (end of the reveal timeline, `WSIERevealTimeline`), once per dish per session | `events.record(.impression, dishId:sessionId:mode:)` | impression | `dish_shown` (`mode`, `first`, `milliseconds` since session start) |
| Alternative tile at least half visible (`onScrollVisibilityChange`, compile risk), once per dish per session | `events.record(.impression, …)` | impression | — |
| Alternative tile tapped | — (`session.choosing`, G1) | — | — |
| "Not this" chip | `events.record(.rejected, dishId: <the dish>)` | rejected | `dish_rejected` |
| Any other dish chip | — | — | `dish_refined` |
| "I'm having this" | `history.record(dishId:sessionId:mode:)` (writes `accepted` in the same transaction) | accepted | `dish_accepted`; `guided_completed` when guided |
| Bookmark on reveal | `savedMeals.save(dishId:place: nil, sessionId:mode:)`; `saved` only when `isNew` | saved | `meal_saved` |
| Bookmark on a place row | `savedMeals.save(dishId:place: place.savableRef, …)`; hidden when `savableRef` is nil | saved | `meal_saved` |
| Unsave | `savedMeals.remove(dishId:place:)` | — (the event stays) | — |
| Places shown | — | — | `places_shown` (`source`, `rung`, `milliseconds`) |
| Directions | `events.record(.directions, …)`, then `history.attachPlace(ref, to: route.historyEntryId)` | directions | `directions_opened` (`source`) |
| Provider link opened | — | — | `place_opened` (`source`) |
| "Did you eat it?" Yes | `history.confirm(id, ate: true)` (logs `confirmedEaten` only if `mayLearn`) | confirmedEaten | `meal_confirmed` |
| "Did you eat it?" No | `history.confirm(id, ate: false)` | — | — |
| Leaves a guided session with no reveal (Start over, or the snapshot expires) | — | — | `guided_abandoned` |
| Reset taste | `store.resetTaste()`; snapshot cleared | — | — |
| Forget this dish (Meals row) | `events.forgetDish(dishId)`; snapshot cleared | — | — |

Impressions come only from the view's `model.dishDidAppear(_:)`, never
from model code that runs before the dish shows (the old prototype's bug,
PLAN); the model keeps a `Set` of ids logged this session. A write error
is logged and never blocks the screen; a failed save or confirm leaves
the toggle unchanged and plays `WSIEHaptics` error feedback. A nil
`TelemetryEvent.init?` is a bug: `assertionFailure` in Debug, dropped in
Release. Dish ids go through `knownDishIDs.id(_:)` only.

### 2.5 Rebuild: one path for relaunch and restriction changes (D4, D15)

`DecideModel.rebuild()` (A) is the only code that remakes a session. It
never trusts an encoded context. Its inputs are the user's acts, as the
model keeps them (`[SessionAction]` in the order made; Undo pops the
last), and the session's start:

```swift
struct SessionStart: Codable, Hashable {    // WSIEFeatures/Decide, A
    let startedAt: Date             // store clock when the session started
    let seed: UInt64
    let previousOpener: String?     // read before this session stored its own opener
    let timeZoneId: String
    let temperatureC: Double?
}
```

1. `var context = try store.sessionContext(timeZone:seed:temperatureC:)`:
   restrictions, custom text and the event log fresh from the store.
2. Set it back to the session's start: `context.now = start.startedAt`,
   `context.previousOpener = start.previousOpener`,
   `context.history.removeAll { $0.timestamp >= start.startedAt }`
   (all public `var`s on `SessionContext`, `DishEngine/Context.swift`).
3. `engine.startSession(context:)`, then each act through `answering`,
   `refining`, `recommendNow` or `choosing`, in order.
4. An act that changes nothing (`answering` and `recommendNow` return
   the same session, so `actions.count` does not grow; `refining` gives
   `.noStrictImprovement`; `choosing` gives nil) is dropped from the
   session but kept in the model's list, so loosening a restriction later
   brings it back. Any drop sets `notice = .updatedForRestrictions`
   ("Updated for your restrictions"). After a restriction change most
   answers drop and the user answers again; expected, not a bug (D17).

Why step 2: else the session's own opener is `previousOpener`, which the
planner skips as a first question (`Planner.swift:170`), and its own
impressions are in history. Measured (same harness): a plain fresh
context reached the same step in 0 of 60 sessions; step 2's in 60 of 60.

**Snapshot** (bytes kept by G4; format owned by A):

| Field | Why |
|---|---|
| `version` | any other version is dropped, as the telemetry queue does |
| `SessionStart`, the acts | input to `rebuild()` |
| `sessionId`, dish ids already logged as impressions | a relaunch does not log twice |
| Nearby open: filters, origin as `.currentLocation` or the typed text | Directions sends the user to Apple Maps; the app may be killed there. The route is rebuilt from the replayed reveal; no coordinates and no `Place` are kept |
| none: the age is G4's `saved_at` column (store clock); the bytes keep no second copy | the restore window (D5) |

No encoded `Session`, context, history or restriction text is kept. Saved
on each user act (debounced) and on `.background`; restored when younger
than D5's window; cleared by Start over and inside the Reset taste,
Forget dish and Delete everything transactions (G4).

Epoch: the model reads `sessionSnapshot.epoch()` once, when a session
starts, or takes `SessionSnapshot.epoch` when a relaunch restores one,
keeps it in memory with the session (not in the bytes), and passes it to
every `save`. A rebuild keeps the epoch it has: Delete everything clears
the restrictions, so `restrictionsChanged` rebuilds the pre-wipe
session, and a fresh read there would let it save again. Only a new
session reads a new epoch: after Start over, or the new models the shell
makes when it rebuilds after a wipe. A save after Delete everything throws
`SaveError.staleEpoch` and writes nothing; A drops the error, and the
live session stays on screen unsaved. Reset taste and Forget dish do not
move the epoch.

Residue: Start over (`clear()`) and each save are plain writes, so the
bytes they remove or replace, a typed Nearby origin included, stay in
the `-wal` until the next erase or the next open. Only the three erase
paths empty it at once.

Tests: `DecideRebuildTests` (A), the D4 cases (7.2) plus "nothing changed:
same step and dish for 60 seeds with a full history".

---

## 3. Contract between the shell and the feature branches

### 3.1 Folder layout

```
Packages/WSIEKit/Sources/WSIEFeatures/
  Shell/        S  FeatureDependencies, AppRouter, Routes, StoreEvents,
                   DataTelemetryQueueStore, RootScene (switches on router
                   state), FeatureFixtures (the list)
  Decide/       A  DecideModel, SessionStart, Decide*View, Reveal*View, DecideArea.swift, DecideFixtures.swift
  Nearby/       B  NearbyModel, Nearby*View, NearbyArea.swift, NearbyFixtures.swift
  Meals/        C  MealsModel, Meals*View, MealsArea.swift, MealsFixtures.swift
  Settings/     D  SettingsModel, RestrictionsModel, views, SettingsArea.swift, SettingsFixtures.swift
Packages/WSIEKit/Tests/WSIEFeaturesTests/
  Shell/ Decide/ Nearby/ Meals/ Settings/   (same owners)
UITests/
  TourRegistry.swift      S  (one line per state, all areas; see 3.3)
  Areas/DecideTour.swift  A  TourID.Decide ids and check closures
  Areas/NearbyTour.swift  B  …and so on for C and D
App/                      S  AppEnvironment, RootView
```

### 3.2 Seams per area

Each area exposes one enum in its `*Area.swift`; the shell calls only
these. The shell writes all four with placeholder bodies in phase 8.

| Area | Seam the shell calls | What the area may call |
|---|---|---|
| A | `DecideArea.root(model:)`; `DecideArea.makeModel(deps:router:events:)` | `router.openNearby`, `router.present(.meals / .settings / .restrictions)`, `events.restrictionsChanged` (read) |
| B | `NearbyArea.cover(route:deps:router:)` | `router.closeNearby()`, `events.mealsChanged += 1` |
| C | `MealsArea.sheet(deps:router:events:)` | `events.tasteErased += 1`, `events.mealsChanged` (read) |
| D | `SettingsArea.sheet(deps:router:events:env:)`, `SettingsArea.restrictions(entry:deps:router:events:)` | `events.restrictionsChanged += 1`, `events.tasteErased += 1`, `env.rebuildAfterWipe()` through a closure |

A branch may not touch: `Shell/`, `App/`, other areas' folders,
`Package.swift`, `project.yml`, `UITests/TourRegistry.swift` lines of other
areas, `UITests/ScreenshotTour.swift`, `TourAudit`, `scripts/`. A branch
that needs a change there asks the lead, who lands it on `main` as a small
shell PR and the branch merges `main`.

### 3.3 Adding a screen, fixture or tour state without editing shared lists

- **Fixtures.** Each area owns `static let all: [FeatureFixture]` in its
  `*Fixtures.swift`. `FeatureFixtures.all` (shell) is
  `DecideFixtures.all + NearbyFixtures.all + MealsFixtures.all + SettingsFixtures.all`,
  written once. Adding a fixture edits only the area's file.
- **Tour states.** The shell registers every planned state (section 4) in
  phase 8. `TourRegistry.states` stays one array, one line per state (the
  lint's `tour_state_order` and `tour_state_names` read it so; the shard
  split breaks ties by its order), grouped by area under a comment; a new
  state goes at the end of its group, so groups merge without conflict.
- **Ids.** Each area's ids live in its `UITests/Areas/*Tour.swift` as
  `extension TourID { enum Decide { … } }`, mirroring
  `WSIEFeatures/<Area>/<Area>IDs.swift`. The lint check that ties `TourID`
  to the design ids is extended to these pairs (phase 8).
- **Weights and baseline.** `TourWeights.json` and `AuditBaseline.json`
  stay single files. State names start with the area (`decide-`,
  `reveal-`, `nearby-`, `meals-`, `settings-`); with sorted keys each
  area's lines sit together and merge cleanly.

State names use hyphens (the lint takes `[\w-]+`, so a dotted name is
skipped) and equal their fixture names. engine-spec ("Custom free-text
entries", step 7) names `restrictions.customNotRecognised`; it becomes
`settings-restrictions-not-recognised` in the same commit.

### 3.4 Lint, test and workflow changes the shell makes in phase 8

1. `check_tour` (now gallery only, `scripts/lint_design.py:762`): every
   `.fixture("x")` line names a fixture in some `*Fixtures.swift`, every
   fixture has a state, names are unique; `.fixture(` lines count as
   states in `tour_state_names` and `tour_state_order`.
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
| engine | `Engine(catalogue: .bundled())`, seed fixed per fixture |
| places | `RestaurantSearchCoordinator` over `FixtureProvider.yelp()`, `FixtureProvider.apple()`, `FixedLocationService(authorization: .authorized)`, `FixedGeocoder()`, `FixedReachability(online: true)`, `PlaceCache()`, `SearchActivity()` |
| directions | `RecordingURLOpener()` |
| telemetry | `RecordingTelemetry()` |
| attest | none (`NoAppAttest`, never reached: no `YelpEdgeProvider`) |
| place lookup | the fixture `PlaceLookup` over `PlaceFixtures` (G3) |

The root reads `-uitest-fixture <name>`: `gallery` goes to
`WSIEGalleryRoute` (`App/RootView.swift`), other names to
`FeatureFixtures`, an unknown name to a "No fixture named …" screen that
fails the tour on its ready id. All fixture code is `#if DEBUG`.

### 4.2 Named fixtures (= tour states)

Seconds are estimates at small-ax3, from the gallery's per-state mean
(88 s, `UITests/TourWeights.json` without `gallery-longPlaces`) scaled to
screen length. The phase 8 run replaces every estimate with a measure.

| Name | Area | Builds (beyond 4.1) | Model state reached | Est. s |
|---|---|---|---|---|
| decide-first-launch | A | empty store | `.home(firstLaunch: true)` | 60 |
| decide-home | A | intro done | `.home(firstLaunch: false)` | 50 |
| decide-questions | A | guided, seed walks one of each question form | `.asking` ×3, one screenshot each | 150 |
| reveal-guided | A | three answers | `.revealed`, reason cites answers | 90 |
| reveal-instant | A | `recommendNow()` | `.revealed`, mode instant | 90 |
| reveal-restricted | A | presets + one custom miss | `.revealed` with diet note, "Ask without", disclosures, miss notice | 100 |
| reveal-refined | A | then `.lighter` | `.revealed`, contrast reason, Undo | 90 |
| reveal-no-improvement | A | a refine that has none | `.revealed` with `notice` | 70 |
| reveal-long-names | A | engine over `Catalogue(vocabulary:dishes:)` holding the 12 longest names | `.revealed` | 150 |
| decide-no-dishes | A | answers that empty the filter | `.noDishes(canUndo: true)` | 60 |
| decide-no-dishes-restrictions | A | restrictions that pass no dish | `.noDishes(canUndo: false)` | 60 |
| nearby-yelp | B | defaults | `.shown(.results)`, source yelp | 90 |
| nearby-yelp-down | B | Yelp `.failure(.unavailable)` | `.results`, source apple, `isFallback` | 90 |
| nearby-fallback-rung | B | Yelp places on rung 2 | `.results`, `rung > 0` | 70 |
| nearby-location-ask | B | `authorization: .notDetermined` | `.asking(.notDetermined)` | 50 |
| nearby-location-denied | B | `.denied` | `.shown(.locationNeeded(.denied))`, no provider query | 50 |
| nearby-type-place | B | denied, sheet open | type-a-place sheet | 70 |
| nearby-place-not-found | B | `FixedGeocoder([:])`, typed "Nowhereville" | `.placeNotFound` | 60 |
| nearby-place-lookup-failed | B | `FixedGeocoder(failure: .unavailable)` | `.placeLookupFailed` | 60 |
| nearby-offline | B | `FixedReachability(online: false)` | `.offline` | 50 |
| nearby-empty | B | both `.empty` | `.empty` | 60 |
| nearby-provider-down | B | both `.failure(.unavailable)` | `.providerDown` | 50 |
| nearby-loading | B | Yelp never answers (G6) | `.searching(previous: nil)` | 50 |
| nearby-refined | B | Apple results, then Cheaper | unapplied "Cheaper" line, Undo | 90 |
| nearby-long-names | B | long-name places | `.results` | 300 |
| meals-saved | C | 3 saved meals, 2 with places | `.saved` list | 80 |
| meals-saved-empty | C | empty store | empty state | 40 |
| meals-history | C | 4 entries: 2 pending, 1 eaten, 1 not | `.history` list | 90 |
| meals-history-empty | C | empty store | empty state | 40 |
| meals-offline | C | saved meals with places, lookup fails | dish-only rows (D9) | 60 |
| settings-home | D | 2 presets, telemetry on | Settings | 70 |
| settings-restrictions | D | presets on | Restrictions | 90 |
| settings-restrictions-not-recognised | D | custom "durian, PB&J" typed | entry parts: recognised + not recognised | 80 |
| settings-reset-confirm | D | Reset tapped | confirmation | 50 |
| settings-acknowledgements | D | — | Acknowledgements | 60 |

35 states, about 2,770 s at small-ax3 before measuring.

### 4.3 Tour time against the 30-minute rule

The rule (DesignDoc §10, Workflow): no tour step passes 30 minutes; the
heaviest predicted shard plus `TOUR_OVERHEAD` (420 s) stays under
`TOUR_STEP_BUDGET` (1,800 s), so each shard holds at most 1,380 s of
states.

| Configuration | Gallery now | Feature states (est.) | Total | Shards needed |
|---|---|---|---|---|
| small-ax3 | 2,383 s | 2,770 s | 5,153 s | 4 (1,288 s each if even; `gallery-longPlaces` alone is 1,151 s), likely 5 for headroom |
| small default | 759–874 s | ~1,660 s (0.6 of AX3) | ~2,530 s | 2 |
| large light | ~870 s | ~1,660 s | ~2,530 s | 2 |
| large dark | ~870 s | ~1,660 s | ~2,530 s | 2 |

Full-tour jobs per run go from 5 to about 11. The lint allows shards only
for the weighed configuration today; the other three need their own
weights and split (D3). Draft pushes run a scoped tour (D2).

---

## 5. Rules that need checks

Covered already, no new check: no location or free text in telemetry (by
type, `TelemetryEvent.swift`; dish ids only through `KnownDishIDs`),
Dynamic Type (`.wsieText` lint, small-ax3 tour), Reduce Motion (lint),
44 pt targets (tour audit).

| Rule | Check that fails today | Check to add (owner) |
|---|---|---|
| No location or place content on disk | `YelpColumnGuardTests` (data); `Place` not `Codable` (services test) | `SnapshotPrivacyTests` (S): encode a snapshot made during `nearby-yelp`, fail if any fixture place name, coordinate or address appears |
| Yelp shown with logo, Yelp stars, review count, link | none | tour check on `nearby-yelp`: ids `yelp.logo`, `yelp.stars`, `yelp.reviewCount`, `yelp.link` present on every row screen (B); assets are G7 |
| Never mix Yelp with other ratings | `PlaceResults` drops places of another source (`NearbyState.swift`) | `NearbyModel` holds one `PlaceResults` at a time (by type, B) |
| Yelp content kept ≤ 24 h, ids only | `PlaceCache.maximumLifetime` 24 h; data guard (`YelpColumnGuardTests`); lookups by ref (R1): `LivePlaceLookupTests.anAnswerIsAskedAgainPastADay`, `.resumeThroughThePlaceLookupProtocolIsTheLiveOne` | `SnapshotPrivacyTests` (above) |
| Lookups by ref (G3) stop after a failure (R2): a 429 until its `Retry-After`; a failure that says nothing about the ref (a timeout, MapKit's throttle and a lookup's `upstream` that names a reason included) until `resume()`, not remembered; any other failure stops only its ref for a day, and a second ref's such failure since `resume()` pauses until `resume()`, so such failures cost at most two asks per visit; an ask that ends cancelled records nothing, and an already cancelled lookup asks nothing | `LivePlaceLookupTests.aServiceFailurePausesLookupsUntilResume`, `.aFailureOfOneRefStopsOnlyThatRef`, `.aSecondRefFailingPausesTheSource`, `.resumeStartsTheCountOfFailedRefsAgain`, `.aFailedRefIsAskedAgainAfterADay`, `.aRepeatingTimeoutCostsOneAskPerVisitAndIsNotRemembered`, `.theOldestFailedRefIsForgottenFirst`, `.aFaultThatLooksLikeARefFaultCostsTwoAsksPerVisit`, `.aRememberedRefThrowsItsOwnFailureWhilePaused`, `.aFailureIsNotFiledAsGone`, `.a429PausesUntilItsRetryAfter`, `.aPauseIsOnlyLengthened`, `.lookupsQueuedBehindA429SendNothing`, `.anAskThatEndsCancelledRecordsNothing`, `.aStoppedAskRecordsNothing`, `.cancellationIsNoFailureAndPausesNothing`, `.anAlreadyCancelledLookupStartsNoAsk`; `YelpPlaceLookupTests.aFunctionWithoutTheLookupPausesLookups`, `.a429FromTheFunctionPausesUntilItsRetryAfter`, `.theAskedBusinessWithABlankNameIsGone`, `.anUpstreamReasonMapsToItsServiceFailure`, `.anUpstreamReasonPausesLookupsAndRemembersNoRef`; `ContractTests.theReasonsALookupsUpstreamMayCarryAreTheContract`; edge (`index_test.ts`): a 3xx on a lookup is `place: null`, `lookup: moved`; `a lookup that meets … is 502 upstream` (each Yelp failure with its reason or none; a search never carries one); `contract_test.ts` pins the reasons | Meals calls `resume()` on open and on return to the foreground (`MealsModelTests`, C) |
| "Delete everything" stops lookups (6.3): `stop()` cancels every running ask, shared or not, and returns once each has ended; until `restart()` no lookup starts an ask, though cached answers still answer; `restart()` waits for the asks a `stop()` cancelled, and a later `stop()` wins | `LivePlaceLookupTests.stopCancelsARunningAskAndWaitsForIt`, `.stopWaitsForAnAskNoLookupWaitsOn`, `.aStoppedLookupAsksNothingUntilRestart`, `.aStoppedLookupStillAnswersFromTheCache`, `.restartWaitsForARunningStop`, `.aStopCalledDuringARestartWins` | the root's `stopSending()` awaits `stop()` and `resumeSending` calls `restart()` once step 8 builds the live lookup (2.1) |
| A search goes ahead of lookups (R3) | `LivePlaceLookupTests.aLookupWaitsForARunningSearch`, `.waitersWakeOnlyWhenEverySearchHasEnded`, `.theCoordinatorMarksEverySearch`, `.aSearchThatEndsNormallyEndsItsMark`, `.aMarkEndsWhetherTheSearchReturnsOrThrows`; a search is marked only through `SearchActivity.marking`, which ends the mark on every path; the coordinator's `activity` and `cache` have no default, so every caller chooses them | root test (S): the root's coordinator and `LivePlaceLookup` share one `SearchActivity`, so a lookup started during a root search waits for it |
| No repeat lookup for a ref within the cache life, "gone" included (R4) | `LivePlaceLookupTests.aRefIsAskedOnceWithinTheLifetime`, `.aGoneRefPausesNothing`, `.aPlaceASearchShowedNeedsNoLookup`, `.anAskReadsTheCacheAgainInItsTurn`, `.lookupsOfOneRefShareOneAsk`, `.aCancelledLookupLeavesTheSharedAskToTheOthers`; edge `place: null` reasons (supabase/README.md) | root test (S): a search through the root fills the `PlaceCache` the root's `LivePlaceLookup` reads, so a place it showed needs no lookup |
| Diet copy says "typical recipe; confirm with the restaurant", never certification | claim-word lint over WSIEFeatures string literals (`lint_design.py`) | lint: `.notices` and `.disclosures` of `DishPick`/`NoDishes`/`Recommendation` appear only as arguments to `WSIEDietNoticeRow` or `WSIEDietNote` (S); "Ask without" lines only through G8 |
| Places are suggestions, not verified menus or allergen safety | none | lint: `WSIEDietNote(.pass` only under `WSIEFeatures/Decide/` (S); Nearby copy "Places for {term}", never "places with"; unit test that `unappliedQualifiers` always shows its line (B) |
| No silent default location | coordinator never makes one up (`RestaurantSearchCoordinator.swift`, rule 2) | `NearbyModelTests`: denied fixture → no `FixtureProvider.queries`; lint: no `GeoPoint(` in WSIEFeatures or App outside `#if DEBUG` (S) |
| Restrictions reach every pick | engine hard filter; `sessionContext` reads the store | `DecideRebuildTests` (2.5, D4) (A) |
| Relaunch shows the same session | none | `DecideRebuildTests`, same step for 60 seeds (A) |
| Engine steps stay fast enough for the main actor | none (timing printed, not gated) | `wsie-sim --gates` timing gates in the `linux` job (engine, 2.3) |
| Telemetry queue fits its store | none | `DataTelemetryQueueStoreTests` (S) and the repository bound (data), G2 |
| Impression only after the dish is on screen | none | `DecideModelTests`: zero impression rows until `dishDidAppear` (A) |
| Every dish has art | none | dish-art coverage check (design, G10) |
| VoiceOver labels | tour audit (element description) | tour check per reveal state: one announcement, focus on the dish name (DesignDoc §2) (A) |
| Every state has a way forward | none | `FixtureTests`: every error/empty fixture's screen holds at least one enabled button (S) |
| Every state toured before merge | none | `tour-complete` job (S, D2) |
| One install id, the data layer's; user state only in the data layer, apart from the App Attest key id in the Keychain (D13) | `check-hygiene.py` (services PR 2a): no defaults, scene-storage or iCloud key-value store in kit sources or `App/`, and the Keychain only in `AppAttestClient.swift`; one shape check, `TextShape.isLowerHexUUID` (`TextShapeTests`), and WSIEData refuses or replaces an id of another shape (`SettingsRepositoryTests`); `InstallIDTests.theDataLayersIdIsOneTheServerTakes` | files written outside the data layer: a source rule on file-writing calls in kit sources and `App/` (app shell); `InstallID` has no maker: a rule that fails on one (services) |
| A session live during Delete everything never saves again (2.5) | `SessionSnapshotRepositoryTests.deleteEverythingFencesTheLiveSession` (data side) | owed by branch A: `DecideModelTests` starts a session, runs Delete everything and the rebuild its restriction change sets off, acts, and expects `sessionSnapshot.load() == nil` |

---

## 6. Phase 8 exit and the phase 9 plan

### 6.1 "Tour runs on empty screens", exactly

Phase 8 is done when all of these hold on `main`:

1. The app launches with no fixture to the real Decide home, built by
   `AppEnvironment.live()` (2.1), on the simulator in CI.
2. Every state in 4.2 is registered and shows its area's placeholder: the
   area's real model type in the named state, a heading naming the
   state, and its ready id as the first element below the status bar.
3. Each state passes the audit in all four configurations with no new
   baseline entry, and has a measured weight per configuration; the shard
   split meets the 30-minute rule in every configuration (lint).
4. The changes in 3.4 pass, and `tour-complete` passed on the shell PR.
5. One UI test opens and closes every sheet and the Nearby cover.
6. The launch work runs: `pruneExpired`, attest `prepare`, telemetry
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
| D `settings` | Settings, Restrictions, Reset taste, data switch, Delete everything, acknowledgements | shell, design PR (G7 for the Yelp line in acknowledgements) | — |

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
path); owner services; for previews only. Step 8 builds `LivePlaceLookup`;
whichever of the shell and PR 2b lands second makes that swap.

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
    Meals visit, however many rows ask, and those two rows show saved
    data for a day; a ref that always fails costs one lookup a day. A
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
  every lookup waiting on it was. A search answer also files each place
  with a stable id by ref, without distance, so a place a search just
  showed needs no lookup.

The caller's rules (Meals, the app shell; `PlaceLookup.swift` says the
same). The first keeps cost down; R1's drop of expired answers and the end
of R2's pauses depend on the second:

- Look up only rows on screen: each Yelp lookup spends the install's
  daily Yelp share.
- Call `resume()` when Meals opens and when the app returns to the
  foreground.
- On nil, a dish-only row. On a throw, the row shows its saved data and,
  for a Yelp ref, the link `YelpLinks.businessPage(for:)` builds
  (`https://www.yelp.com/biz/{id}`), with no error state. That link is
  Yelp website behaviour (checked 2026-12-13), not an API promise.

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
| D2 | Scoped tour on draft pushes, full tour on the ready PR, and the `tour-complete` gate (7.1) | a full tour is about 11 macOS jobs (4.3), and three branches share the runners | CLAUDE.md DoD item 4 |
| D3 | Seconds per configuration in `TourWeights.json`; the lint and `TourShard` split each configuration by its own | DesignDoc forbids a guessed weight, and one AX3 ratio is a guess | DesignDoc §10 |
| D4 | Restrictions changed mid-session: `rebuild()` and replay (2.5); dropped acts show "Updated for your restrictions"; one test per case (7.2) | keeps every answer that still applies; a revealed dish never breaks a restriction just added | — |
| D5 | Restore window 3 hours. Owner: app shell. Changes only from TestFlight feedback | the rebuilt session keeps its start time, which drives the meal slot and the reasons | — |
| D6 | "Delete everything" in Settings, under the data switch, with a confirmation | `DataStore.deleteEverything()` exists; otherwise the only wipe is deleting the app | DesignDoc §3 |
| D7 | Launch failure: one retry screen ("Something went wrong. Try again."); never delete the database | a delete loses saved meals and history for a fault that may pass | — |
| D8 | Rung > 0 results get "No {dish} nearby." with the cuisine places below; `.empty` offers "Type another place" and "Another dish" | the coordinator already walks down to the cuisine, so "Show Thai places" could find no more | DesignDoc §2, Empty and error states |
| D9 | Saved places are looked up again (G3): Yelp through an id mode on `wsie_nearby` with the same allow-list, limits and attest; Apple by place id; on nil a dish-only row, on a failure the saved data plus, for Yelp, the `/biz/{id}` link, with no error state (6.3) | PLAN: saved meals keep only the place id and "refetch details when online"; nothing is deployed, so the id mode costs no migration | — |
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

- `scripts/screenshots/tour_scope.py` (**new**) maps the head branch to an
  area (`decide` → `decide-`, `reveal-`; `nearby`, `meals`, `settings` →
  their own prefix) and, on a draft PR only, prints that area's
  registered states plus `gallery-index` as `ONLY`, one shard per
  configuration. Any other branch, a ready PR, or a manual run with an
  empty `only` gets the full tour.
- `screenshots.yml`: `pull_request` gains `types: [opened, synchronize,
  reopened, ready_for_review]`, so marking a PR ready starts a full run;
  a `scope` job runs the script and feeds `ONLY` and the matrix to `tour`.
- `tour-complete` (**new** job, ubuntu, skipped on drafts) needs `tour`
  and runs `scripts/screenshots/check_full_tour.py` (**new**) over the
  tour output: it fails unless every state in `TourRegistry.states` (read
  with `tour_state_names`) has output in every configuration. A scoped
  run can never pass it.
- CLAUDE.md DoD item 4 gains: "…with the screenshot workflow's
  `tour-complete` job passed on the ready PR's final head commit." A
  merge without it breaks DoD item 4.

### 7.2 D4: one test per dropped-act case

In `DecideRebuildTests` (A):

1. an answer to a question the new context no longer asks is dropped;
   later answers still apply where the new session asks them;
2. a refine with no strict improvement under the new filter is dropped;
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
6. any drop sets the notice; no drop sets none.

### 7.3 Where the code changed a first ruling (approved)

- **D14.** Undo (7.43 ms) and rebuild (8.63 ms) pass 5 ms at the history
  cap and stay on the main actor. The guard is a release `wsie-sim` gate,
  not an engine-suite test: `swift test` builds Debug, 10–25× slower.
- **D15.** A plain fresh `sessionContext` changed every measured session,
  so `rebuild()` sets it back to the session's start (2.5, step 2).

---

## 8. Owner's phone pass

D12: "I'm having this" is the only way to Nearby. Does the label stop
people who only want to look? Telemetry that sizes it: `dish_accepted` →
`places_shown` → no `directions_opened` before the next
`session_started`, read per install in time order (events carry no
session id; a cover closed at the location ask leaves no `places_shown`,
and closing the cover logs nothing; D18).

---

## Gaps in lower layers

Smallest addition that fits each layer's rules. PRs and order in 6.3.

| # | Layer | Gap | Addition | Blocks |
|---|---|---|---|---|
| G1 | DishEngine | No way to make an alternative the primary; DesignDoc says a tile "swaps it with the main dish" | `SessionAction.choose(dishId)` and `Session.choosing(_:) -> Session?` for any dish the session may show: a shown alternative swaps slots with the primary; another showable dish (such as the `closest` of `.noStrictImprovement`) becomes primary with alternatives recomputed; nil for the current primary, an unknown id or a dish the session may not show. A held-back dish may be chosen; engine-spec section 3's rule becomes "never the engine's own pick". Reason and contrasts recomputed, replayed like other acts; no interim app-side focus (D16) | A (lands before A starts) |
| G2 | WSIEData | No storage for the telemetry queue bytes (`TelemetryQueueStoring`, Services) | one-row table `telemetry_queue (data BLOB)` in v1 (`shipped-migrations` is empty), `SettingsRepository.telemetryQueue()` / `setTelemetryQueue(_:)`, cleared by `deleteEverything`. Empty bytes: nil or empty `Data` removes the row, so an empty queue reads back nil; the table refuses `X''`. Bound: `SettingsRepository.telemetryQueueMaxBytes = 262_144`; the repository enforces it, throwing `.tooLarge` and keeping the old bytes, and the adapter logs and lets the client keep its queue in memory. Size: the client holds at most `queueCapacity` (500) plus one pending batch of `batchSize` (50); `DataTelemetryQueueStoreTests` (S) builds that largest queue with every field set and the longest dish id and fails if it does not fit | shell |
| G3 | WSIEServices + edge | No lookup of a place by `PlaceRef`; `RestaurantProvider` only searches | `protocol PlaceLookup { func place(_ ref: PlaceRef) async throws -> Place? }`; Apple by place id (`MKMapItemRequest`, compile risk); Yelp through an id mode on `wsie_nearby` with the same field allow-list, limits and attest; a fixture lookup over `PlaceFixtures`; answers go in `PlaceCache` only (D9). 2a is in `PlaceLookup.swift`: the rules 2b's lookups must match, `NoPlaceLookup`, `FixturePlaceLookup(.recorded | .failure)`. 2b: `YelpEdgeProvider.place`, `ApplePlaceLookup`, `LivePlaceLookup` (pauses, search priority, cache by ref; 6.3), and `PlaceLookup.resume()` | shell (2a: protocol, fixture), C (2b: live lookups) |
| G4 | WSIEData | No session snapshot store | one-row table `session_snapshot (data BLOB, saved_at REAL)` in v1, `SessionSnapshotRepository.epoch() / save(_:epoch:) / load() / clear()`, `saved_at` from the store clock on save; cleared inside `resetTaste`, `forgetDish` and `deleteEverything`. Empty bytes: `save` throws and the old snapshot stays. Epoch: `settings.wipe_seq`, bumped only by `deleteEverything`; a save with an older one throws `.staleEpoch` and writes nothing (2.5). Residue: Start over and saves leave old bytes in the `-wal` until the next erase or open (2.5) | shell, A |
| G5 | WSIEData | No first-launch flag | `settings.intro_done INTEGER` in v1, `introDone()` / `setIntroDone()`; `deleteEverything` sets it back to 0, so the card shows again (D11) | shell, A |
| G6 | WSIEServices | `FixtureProvider.Outcome` has no "never answers", so the loading state cannot be held for the tour | `case waitsUntilCancelled`; `CoordinatorEdgeTests.aWaitingProviderHoldsTheSearchWithoutFallback` fails if the coordinator answers or falls back to Apple while Yelp waits | shell |
| G7 | WSIEDesign (assets) | No Yelp logo or Yelp star images in any target; `WSIEProviderAttribution` takes them as views | Yelp's official logo and star images (half steps 1–5, light and dark) fetched from Yelp's own source, with a `WSIEYelpStars(rating:)` view. The task records the source URL and the terms in the PR and in acknowledgements, and stops and asks the lead if the terms bar redistribution in a public repo | B, D |
| G8 | WSIEDesign | No Swift for the "Ask without" lines ("Usually made with {item}. Ask for it without.", "Ask for the {restriction} version.") | `WSIEDietCopy.askWithout(item:sometimes:)` and `.askVersion(restriction:)`, with tests, so features never build diet copy | A |
| G9 | WSIEServices | `InstallID.loadOrCreate(in:)` duplicates the data layer's id | remove it and `InstallID.generate()` (D13); `check-hygiene.py` fails on `UserDefaults`, `AppStorage`, `SceneStorage`, `CFPreferences…` or `NSUbiquitousKeyValueStore` in kit sources or `App/` (state outside the data layer; `UserDefaults` is also a required-reason API the privacy manifest does not declare), and on `SecItem…` calls outside `AppAttestClient.swift` | shell |
| G10 | WSIEDesign | No per-dish glyph map: `design/glyphs/README.md` gives a map shape and 20 examples, and no code maps a dish to `WSIEDishArt` | a WSIEDesign resource keyed by dish id (vessel, fill, toppings, placemat), with a default derived from catalogue attributes for dishes with no entry. A check in `scripts/lint_design.py` reads `catalogue.json` and the resource and fails on an unknown id or on a dish with neither an entry nor a derivable default. Shallow: no per-dish research | A, B, C |

Already true, so not gaps: the location purpose string
(`App/Info.plist`); `DishSearch` strips qualifiers; the data layer's id
is a lowercase UUID `InstallID.init?` accepts; `SessionContext`'s fields
are public `var`s, so `rebuild()` needs no engine change.
