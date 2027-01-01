# Progress

Phase table is in `docs/PLAN.md`. Update this file when a phase moves.

| # | Phase | State | Notes |
|---|---|---|---|
| 0 | Repo + the owner's batch | In progress | Repo created 2026-12-10. the owner's batch not done (see below). |
| 1 | Scaffold | Merged, upload pending | PR #1 merged 2026-12-10 (CI green: linux, hygiene, macos). Runner and Xcode are set in `.github/macos.env`. Blank TestFlight upload waits on the owner's batch; the first run needs `create_profile=true` once. |
| 2 | Visual directions | Checkpoint 1 done | The owner picked **A, Plateful** (2026-12-10). Tokens, generator, design doc and glyph spec feed Phase 6. |
| 3 | Engine + catalogue | Merged | Catalogue merged (PR #9, 1d3103d): 470 dishes, all approved; lint, coverage and the obvious-facts checks pass in CI; open questions are a plain list in `Packages/WSIEKit/Catalogue/reviews/backlog.md`. Diet rules: truth table merged (PR #4, 51b4c2f) on the catalogue's Ask-without model, with the typed-entry rules; two blind passes. Engine merged (PR #27, d2cee6d, 2026-12-13) after two blind review rounds with no diet-safety defect: typed-entry lookup, Ask without, one showable ranking for stop rules, primary and alternatives, load errors on unknown vocabulary references, and text folding from a pinned, generated Unicode table (checked against Unicode 15.1.0 on every scalar), so matching does not depend on the platform. 206 tests, 77 safety mutants, sweep of 382,631 shown dishes with 0 violations. Catalogue data and fixtures the macOS tests read are Apple build inputs. Follow-up PR owed (`engine-followups`): banned-call scan gaps, mutant lock clean-up, one Python tool's fold, a nightly mutant workflow. The next-engine research track is stopped (2026-12-10); its state is in `research/engine-next/STATUS.md` on `engine-next-harness` and it ships nothing. |
| 4 | Edge functions | Merged (PR #7, 6c31d5b), not deployed | Two blind reviews, three simplify passes; 192 tests, 61 mutations caught. Nothing has run on a real project: the "Not proven" list in `supabase/README.md` (client IP header, gateway key on `apikey`, rate SQL on real Postgres, bundling, real device attestation) closes with the owner's setup steps there. Client follow-up merged (PR #8, e043367): key on `apikey` only, `qualifiers` list, full `Retry-After`, and `supabase/contract.json` checked by both test suites. |
| 5 | Data layer | Merged (PR #5, 291f779, 2026-12-13) | Stored user text is kept scalar for scalar; preset ids have the catalogue id shape; the engine's banned text calls apply to the store. Follow-ups: PR #34 (services uses the data layer's `PlaceRef`; module `dependsOn` checked against Package.swift and the layer order) and PR #35, merged 5f047f1 (telemetry queue, session snapshot with its erase epoch, intro flag in schema v1). Phase 8 owes: impressions logged only once the dish is on screen. Schema v1 is listed in `shipped-migrations` (2026-12-24, for the first TestFlight upload), so v1 is frozen: a schema change from now on is a new migration. |
| 6 | Design module + tour | Merged (PR #3, e69a3c7, 2026-12-13) | Four blind reviews; the fourth said merge. CI and all five tours green on 4f6f897; sheets inspected. Tour: weighted two-shard split at AX3, log-silence watchdog, wait-until-still before each shot, audit ledger with baseline (35 entries, each with a reason), scoped waivers and timeouts, measured-outside ceilings. Follow-up PR (`design-followups`) owed: the fourth review's eight Lows, one logged retry for an unlisted audit timeout (seen once, run 49149211578 attempt 1), scroll checks at frame noise, narrowed glyph resource. |
| 7 | Services | Merged (PR #2, 72b1950) | `PlaceRef` swap to the data layer's type (PR #34, merged dde3d22); PR 2a (#41; `PlaceLookup`, G6, G9), merged 36139cc. PR 2b (live lookups by ref, `wsie_nearby` `op: "place"`, and the root swap to `LivePlaceLookup`) is draft PR #42 on branch `services-place-lookup-live`. Phase 8 owes: launch-time attest `prepare(installID:)`, `KnownDishIDs` from the catalogue, one shared `YelpEdgeProvider`, location purpose string, App Attest entitlement, telemetry queue persistence (all on branch `app-shell`, PR #39). Edge-function owner owes: `dish_ids.json` (empty), final attest back-off at enforce. |
| 8 | App shell | Merged (PR #39, 4c04396, 2026-12-14) | `docs/app-spec.md` (2026-12-13): screens, state, shell and feature contract, 39 tour states, all registered, decisions D1 to D18, gaps G1 to G10 with owners. Built locally: the composition root and launch work, the router, the four area seams with placeholders, 39 fixtures shown through `RootScene` (the restart screen after a wipe whose rebuild throws, the first-launch card from the G5 intro flag, the loading state held by G6, Meals rows looked up through `placeLookup`, G3), per-configuration weights stamped per state with the run that measured them (screenshots run 49243723279, the first full tour: every state in all four configurations), the scoped tour and the `tour-complete` gate (runs on every ready pull request unless the whole run was cancelled; manual runs report only), the lint checks of 3.4 and section 5, the App Attest entitlement, the telemetry queue kept in the data store (G2 adapter and its bound test), the background hook that calls `DecideModel.saveSnapshot()` (G4; branch A writes the body), and install-bound state (app-spec 2.1: the attest state and the stored telemetry queue carry the install's tag and are dropped on a mismatch, so neither crosses "Delete everything" or a reinstall; follow-up branch `install-bound-followup`: every attest write is checked against the tag it read, one attest clear per wipe across "Try again", and the default store refuses to open under the app-hosted tests). The full tour passes in CI; the compile entries for the install tag and the two run-time entries (the App Attest entitlement, proved by a TestFlight run, and the cover-then-sheet watch item) are in `docs/compile-risk.md`, section 6. Before the shell, all merged: the data PR (#35; G2, G4, G5), the `PlaceRef` swap (#34) and services PR 2a (#41; `PlaceLookup` protocol, G6, G9). Before branches: engine PR (G1, timing gate), design PR (G7, G8, G10), services PR 2b (lookups, blocks Meals only). |
| 9 | Features | Merged (PR #70, 6092aa6, 2026-12-30) | All four areas (Decide, Nearby, Meals, Settings); 79 tour states, 18 of them the gallery's. The full tour passed in all four configurations on 8832366, the same tree as the merge (screenshots run 52621189549). Follow-up PR #75 (`fix/text-breaks`, merged a60a78f): text and layout faults found on that run's pictures. Open entries: `docs/compile-risk.md`, sections 7 to 11. |
| 10 | Hardening | Not started | |
| 11 | TestFlight | Not started | Checkpoint 2 |

## Waiting on the owner

- [ ] Developer portal: App ID `com.immform.whatshouldieat` with App Attest
- [ ] App Store Connect: app record + internal TestFlight group. The name
      and subtitle are in `Config/name.json`; if the name is refused, change
      it there and run `python scripts/app_name.py`
- [ ] Repo secrets: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8_BASE64`,
      `MATCH_PASSWORD`, `MATCH_GIT_TOKEN`, `IOS_SUPABASE_URL`,
      `IOS_SUPABASE_ANON_KEY`
- [ ] Fill in and host the privacy policy and support pages (`docs/store/`)
      and put each https address in
      `fastlane/metadata/en-US/privacy_url.txt` and `support_url.txt`. Every TestFlight run fails until both are set
      (`scripts/ci/check_store_links.py`)
- [ ] Before submission: the copyright line, the price and the EU trader answers
      (`docs/store/app-store-connect.md`); `scripts/check_store_submission.py`
      fails until they are filled in
- [ ] When the app first goes live, write its version in
      `docs/store/first-release.json` (same page, "What's New")
- [ ] Run `store-shots.yml`, look at each picture, and upload both sets
      (`docs/store/screenshot-plan.md`). Any submission from April 2027 also
      needs iPhone Duo sets (same page)
- [ ] Turn off Mac and Vision Pro in App Store Connect (same page; no check
      can see it)
- [ ] Say whether a typed restriction in the phone's backup counts as health
      information in iCloud (`docs/store/submission-audit.md`, M12)
- [ ] App icon: commit the real art as
      `App/Assets.xcassets/AppIcon.appiconset/AppIcon.png`, 1024 x 1024, no
      alpha; today's is a placeholder (owner: the repo owner).
      `scripts/check_store_submission.py` fails until then; CI and the
      TestFlight workflow only warn (`--known-gap`), so the internal group can
      have a build. Closed when the real art is committed; the flag then goes
      from `ci.yml`, `testflight.yml` and `scripts/preflight.py`
- [ ] Supabase: CLI login; function secrets `YELP_API_KEY`,
      `WSIE_IP_HASH_KEY`, `WSIE_ATTEST_MODE=grace`; run `wsie_` table SQL

## Known gaps

Faults no check catches yet, each with the role that owns it. Delete an
entry when its check lands.

- **Nobody has looked at the app on an iPhone Duo** (tour maintainer). An app
  built on the iOS 27.1 SDK or later extends to the full inner display, and
  ours is portrait only and laid out for one narrow column. The tour never
  picks a phone that folds (`scripts/screenshots/pick_simulator.py`). Closed
  when someone has viewed a tour, or a one-off run, on an iPhone Duo
  simulator, both displays.
- **A long word in body text** (UI engineer). At AX3 to AX5 a word wider
  than its column breaks after any letter, with no hyphen, in text that does
  not go through `WSIEWords`: reasons, notes, meta lines and state messages.
  `test_word_breaks.py` measures none of these. Closed when body text breaks
  at syllables too and that test measures it (`design/DesignDoc.md`,
  section 6).
- **Long eyebrow words on a 320 pt screen** (design). With Display Zoom on
  the smallest iPhone, five words of the answer card's eyebrow may break
  after any letter at AX4 or AX5 (`design/DesignDoc.md`, section 6, names
  them), because the eyebrow is plain text. Now that its dot has plain
  spaces it may be able to go through `WSIEWords` again; the tour has tested
  it only as plain `Text`. Closed by a follow-up change that does so and
  passes the full tour.
- **No check proves a long word breaks at a syllable** (tour maintainer).
  `TourChecks.longWordBreaks` passes on a word that breaks after any letter
  with no hyphen, as it would if `WSIEWords` never learned that the word is
  too wide (`docs/compile-risk.md`, section 11). Closed when a hosted test
  of `WSIEWords` makes it narrow, wide and narrow again, and asserts the
  string drawn and the label each time.
- **`WSIEWordsLayout` finds its children by position** (design). A child
  added or moved in `WSIEWords` makes the layout measure the wrong one, and
  nothing fails. Closed when each child carries a `LayoutValueKey` role and
  the `design-lint: allow` on the index goes, in the same change that moves
  the eyebrow back to `WSIEWords`.
- **Contrast of a text with its own VoiceOver label** (tour maintainer). The
  audit does not report on a text whose label is set, and `WSIEWords` still
  sets one on text drawn with break marks and on the question prompt. Closed
  when the lint requires each style and color pair drawn that way to appear
  on a gallery page as text with no label of its own, where the audit sees
  it. That check will not see a wrong background on the real screen.
- **A line limit around a place name** (UI engineer). The lint
  (`check_place_name`) reads the modifiers on the name itself. A
  `wsieLineLimit` on a stack that holds the name reaches it through the
  environment and passes. The tour's `longNamesShowWhole` catches a cap of
  one or two lines, on `gallery-longPlaces` alone. The audit's clipped-text
  flag on place names in small-ax3 went away when `fixedSize` replaced the
  name's line cap (run 52877809556); which of the two changes silenced it is
  not separated. Closed when the lint also refuses a limit on any
  view around the name.
- **Two label starts the lint does not tie** (tour maintainer).
  `MealsTour.swift` finds the More menus and the Directions buttons by
  "More for " and "Directions to ", copied by hand from `MealsCopy`. If the
  app's words change, the tour fails and the lint says nothing. Closed when
  the lint compares both with `MealsCopy`.
- **The audit moves a long page back up** (tour maintainer). A cost, not a
  missed fault. After its calls on a screen far down a page, the audit
  leaves the page higher up, and the tour drags down again to reach the
  next screen, so the time grows with the square of the page's length.
  `gallery-longPlaces` in run 52423597773:

  | Configuration | Time | Screens | New page dragged | Dragged again |
  |---|---|---|---|---|
  | small-ax3 | 752 s | 21 | 6,881 pt | 38,161 pt |
  | small-default | 163 s | 7 | 2,002 pt | 62 pt |
  | large-light | 125 s | 6 | 1,881 pt | 97 pt |
  | large-dark | 122 s | 6 | 1,881 pt | 97 pt |

  At small-ax3 the audit calls took 230 s and the waits for the page to
  rest 102 s; nothing times the other 420 s, drags among them. From screen
  7 on, every audit there left the page at one place, 1,882 pt down. That is
  about how far the whole page scrolls at the default size, so the likely
  cause is that the audit draws the page at a smaller text size, the page
  gets shorter, and its scroll position is cut to fit. No run has proved
  that, or shown which call does it. Open question: can the tour put the
  scroll position back after an audit, make the calls that move the page
  last, or reach a row by its id instead of by drags? If none works, split
  the page into two states of ten rows; that should about halve the
  distance dragged again, and the lint's check of the row count must then
  add up both. Closed when the small-ax3 `scroll.txt` shows less dragged
  again than new page.

  The page also uses up the audit's retry. In run 52958507875 the contrast
  call hit its 15 s limit there in three of four configurations, on screen
  06 (large-light, large-dark) and 07 (small-default), and passed on the
  second call. The ceiling is one retry per configuration
  (`AUDIT_RETRY_CEILING`), so a second timeout in the same configuration
  fails the tour. The cause is unknown; neither the ceiling nor the limit
  changes until a run measures it.
- **The reveal eyebrow can start a line with its dot** (design). By the
  measure of `test_word_breaks.py`, a cuisine that fills its line sends the
  dot to line two: on a 375 pt screen "Southern & BBQ" at AX3, and
  "Vietnamese" and "Salvadoran" at AX5. Closed when the dot goes at a wrap.
- **Licence text hyphenates ordinary words** (design). At small-ax3 the
  acknowledgements break "docu-mentation" and "con-ditions" across lines.
  Closed when only a word wider than its line is hyphenated.
- **Two tour weights come from hosts off by more than 15%** (tour
  maintainer). `gallery-type` is an over-estimate in large-light and
  probably low in large-dark; never use either as a control. DesignDoc
  section 10, *When a run may stamp*, has the run, the numbers and the
  condition that closes each.
- **Two shards stand on a thin margin** (tour maintainer). small-ax3 has a
  fifth shard and large-light a third because one fewer would hold 1,380 s
  and 1,335 s, over the 1,311 s a shard may hold (`TOUR_SHARD_LIMIT`). Each
  costs a full tour one more job. Remove small-ax3's when the lint passes
  it with four, and large-light's when the lint passes it with two.

## Decisions log

- 2026-12-10: plan approved. Engine rebuilt from scratch; scope = all P0;
  old Yelp key only; checkpoints = design pick + TestFlight pass.
- 2026-12-10: visual direction A, Plateful (drawn dish glyphs, warm paper,
  saffron button, Bricolage Grotesque).
- 2026-12-10: local engine tests run on the native Windows Swift 6.2.4
  toolchain (`scripts/swiftw.cmd`); WSL has no outbound network.
- 2026-12-10: CI uses the `xcode-27` runner (free for this public repo)
  with Xcode 27.2; `macos-26` failed to get a runner on 4 of 5 tries that
  day. Fallback if `xcode-27` stops being free or loses capacity:
  `macos-26` + newest Xcode 26.x (at least 26.4). The runner and Xcode are
  set once in `.github/macos.env`, which also holds the fallback, its owner
  and when to switch.
- 2026-12-10: match runs read-only. The first TestFlight run needs
  `create_profile=true` to mint this app's profile.
- 2026-12-10: CI's `hygiene` job fails on sibling product names, personal
  names and local user paths (`scripts/ci/check-hygiene.py`; words stored
  as hashes).
- 2026-12-10: edge functions cap Yelp at 150 calls a day by default
  (`WSIE_YELP_DAILY_CAP`), fail closed, and store install IDs only as a
  keyed hash.
- 2026-12-10: allergen audit applied to the vocabulary (branch
  `catalogue-foundations`, a3f2226): 18 classes, 12 presets (adds
  fish-free, sesame-free), restrictions are data in `enums.json`,
  `base` flag on ingredients, kosher blocks meat with fish and
  non-kosher fish, vegetarian shows a rennet notice. Halal does not
  count fermentation alcohol (soy sauce, miso). Spec updated (fe1fc93).
- 2026-12-10: design system for Plateful on branch `design-directions`
  (b414079): tokens, generator, glyph set, DesignDoc. Haptics player
  lives in `WSIEDesign`. Swift not compiled yet.
- 2026-12-10: edge functions at b01581b, 122 tests pass; PR waits on the
  scaffold merge (CI job goes into `ci.yml`).
- 2026-12-10: data layer schema rules (each held by a test in
  `WSIEDataTests`): migrations run forward only and never change once
  shipped (fingerprint test); every release adds a seed and the upgrade is
  tested from every earlier version; every user table has
  `uid TEXT NOT NULL UNIQUE` (the public and sync id) and `updated_at`,
  except tables named with a reason in the test's exception lists
  (`syncColumns`); `taste_event` is append-only
  (trigger); enum columns have no value lists, so older builds keep and skip
  values they do not know. Saved meals store dish id, place source + id
  and the user's note only.
- 2026-12-10: `PlaceRef {source: PlaceSource, id}` is defined once, in
  `WSIEData`; services and features import it. `PlaceSource` is open (a
  raw string with `yelp` and `apple` as static members), so an unknown
  source is kept and round-trips (test `unknownPlaceSourceRoundTrips`).
- 2026-12-10: telemetry defaults on (anonymous counts, no location, no
  free text, in-app off switch, as the plan says), and "Delete everything"
  keeps the telemetry choice. Owner to confirm at Checkpoint 2.
  Replaced 2026-12-24: data sharing is off until the user turns it on
  (App Review Guideline 5.1.1(ii) asks for consent even for anonymous
  data). Schema v1 changed in place to `DEFAULT 0`, since no build had
  shipped; "Delete everything" still keeps the choice.
- 2026-12-10: the database file stays in Application Support for v1.
  Widgets (P2, owner "widgets phase") need it in an app-group container,
  which takes more than a new path: an entitlement in `project.yml`; a
  one-time move of the file with its `-wal` and `-shm` (or a checkpoint
  first), done before any connection opens and safe to retry if the app
  dies halfway; and handling suspension, since iOS kills an app that holds
  a lock on a shared-container SQLite file while suspended. Tests that move
  will need: the move from every earlier version's file, a move cut off
  halfway and run again, data intact after the move, a second process
  (the widget) reading while the app writes, and no open lock when the app
  is suspended.
- 2026-12-10: event log retention (engine-spec §6). The count cap drops
  zero-signal events (impressions) first, then by recording order. The
  age window applies on read; the age prune is a separate call
  (`TasteEventRepository.pruneExpired`) that deletes an expired event only
  after activity on `EventRetention.pruneEvidenceDays` (3) distinct days
  past its expiry (`settings.activity_days`, the 3 latest UTC days). No
  network time: one session under a jumped clock is one day and prunes
  nothing. Days are UTC, not local, so a time-zone change neither adds nor
  merges a day. Owner of wiring it once a launch: the app shell phase.
  Owner of the 3-day rule: the data layer; no removal condition, it is the
  rule.
- 2026-12-10: a late "Yes, I ate it" logs `confirmedEaten` only when the
  meal was chosen after every erase that covers it. Order comes from a
  counter, not the clock: `settings.erase_seq` goes up in every erase;
  `meal_history.chosen_seq`, `settings.taste_reset_seq` and
  `forgotten_dish.forgotten_seq` store it. The meal learns when its seq is
  at least the latest covering erase's seq. One function decides
  (`TasteEventRepository.mayLearn`). Delete everything keeps the counter.
  The columns went into v1 before it shipped.
- 2026-12-10: every erase empties the WAL with `checkpoint(.truncate)`,
  and `onDisk` does once after migrating. A checkpoint that fails after a
  committed delete does not fail the delete: the call returns success, the
  store marks the checkpoint pending, and the next open or erase runs it
  again. A re-save with a new note and a place replaced on a history entry
  count as erases.
- 2026-12-10: the migration freeze is a check. `shipped-migrations` (in
  `WSIEDataTests`) lists each shipped migration id with its
  fingerprint, and the test fails when a listed migration changes.
- 2026-12-24: one rule for the freeze: v1 is frozen now, before the first
  TestFlight build. A schema change is a new migration (v2), listed after
  it. CI runs `scripts/ci/check_shipped_migrations.py --frozen-only` on
  every pull request and push to main: the list only grows, held to its own
  history on main; listed migrations keep their SQL and come first, in the
  list's order; `Schema.migrator` stands as the script pins it and nothing
  else registers a migration; a statement has no SQL comment.
- 2026-12-13: the TestFlight workflow runs
  `scripts/ci/check_shipped_migrations.py` before it builds: the checks
  above (a dispatched build waits for no CI run), and it fails while the
  app target links a WSIEKit product that reaches WSIEData (directly or
  through another target) and main's `shipped-migrations` does not list
  every migration in `Schema.swift`. So a build with a new migration goes
  out only once main has its line. v1 was listed 2026-12-24, with the
  data-sharing default already off.
- 2026-12-24, open: when the phone cannot write the cleared queue (a full
  disk) and the app ends before a later save, the next launch with sharing
  on sends the old events (app-spec 2.1, "Limits"). Three ways: an off
  that neither the setting nor the marker (`SharingOffMarker`) kept; a
  "Delete everything" that throws with sharing on, which writes no
  setting; an off and then on whose setting writes both work. The marker
  covers an off whose setting write alone fails: the next launch starts
  off and drops the queue. Owner: the data-layer maintainer; closed when a failed clear can no
  longer send at the next launch, with a test for each of: an off, a delete
  that throws, and an off then on, each with every queue clear failing.
- 2026-12-10: sync must merge `saved_meal` on its natural key (dish id +
  place) as well as on `uid`: the same meal saved on two devices gets two
  uids, and the table allows one row per dish and place. Owner: the sync
  phase.
- 2026-12-10: device backups (iCloud and computer) include this database.
  It holds no provider content beyond place ids, which the Yelp terms
  allow us to keep. The rule against caching other Yelp content belongs to
  `WSIEServices` and is tested there, not here.
- 2026-12-10: no sync tombstones in v1. Until a second replica exists, the
  first sync uploads current state, so deletes made before it lose nothing.
  Removal condition: add the tombstone table in the migration that
  introduces sync.
- 2026-12-10: services decisions (branch `services`). A Yelp answer empty
  after the whole ladder falls to Apple, recorded as fallback reason
  `empty`; `.empty` only when no provider found a place. A geocoder outage
  is `placeLookupFailed`, not `placeNotFound`. Every active diet word is
  kept end to end (`DishSearch.qualifiers`, catalogue preset order); Yelp
  gets the first one today and the rest come back in
  `unappliedQualifiers`. Contract change requested: `wsie_nearby` should
  take `qualifiers: [String]` (edge-function owner); the client switch is
  `YelpEdgeProvider.qualifierEncoding`, one line (removed 2026-12-11: the
  function takes `qualifiers`).
- 2026-12-11: services follow the merged edge contract (branch
  `services-edge-contract`). The anon key goes on `apikey` only. Yelp
  gets every diet word it takes as `qualifiers`; the one-word path is
  gone, on the server too. Telemetry obeys a 429's full `Retry-After`, up
  to the end of the server's UTC day plus 5 minutes, as a span from the
  429. The search path still reads no `Retry-After`. Only a 401
  `attest_failed` touches the attest key; a gateway 401 reads as "no key
  in this build". No build with search goes to testers before the smoke
  run's gateway check passes (supabase/README.md, setup step 5).
  `supabase/contract.json` holds the shared contract; a deno test and a
  Swift test hold each side to it (see `docs/compile-risk.md`).
- 2026-12-10: telemetry queue storage. Done on branch `app-shell` (PR
  #39): the composition root passes `DataTelemetryQueueStore`
  (WSIEFeatures/Shell), an adapter over WSIEData storage, and the
  in-memory store stays for tests and previews only.
- 2026-12-10: `PlaceRef`/`PlaceSource` belong to WSIEData (`data-layer`).
- 2026-12-13: services uses the data layer's `PlaceRef` (PR #34); its copy
  is gone and WSIEServices depends on WSIEData for `PlaceRef`,
  `PlaceSource` and `TextShape` only. It opens no database and never
  imports GRDB; `check-hygiene.py` fails on any other WSIEData type in
  services. `PlaceRef` refuses a blank source or id, so the providers
  drop a Yelp row with a blank id and treat a blank Apple place ID as none
  (synthetic id, not savable; `AppleSearchProvider.ref` holds that rule
  for the provider and the fixtures). A place name is held to the same
  blank rule (`TextShape.isBlank`, public in WSIEData for this): a Yelp
  row or Apple hit with a blank name is dropped. Nothing counts a dropped
  row: telemetry has no event type for it. The client's blank rule is
  stricter than `wsie_nearby`'s (empty only) on purpose.
  `ModuleDependencyTests` (WSIEFeaturesTests) fails when a module's
  `dependsOn` and its Package.swift `dependencies:` differ, when a layer
  uses one to its right in the manifest's layer line, or when a `.target`
  is neither a layer nor one that stands apart (TourAudit, WSIESim).
- 2026-12-14: PR #42 blind-review fixes. A failure that may be one ref's
  own (5xx, malformed, refused, anything else that came back) no longer
  pauses Yelp lookups: the ref is remembered for a day
  (`PlaceCache.maximumLifetime`) and not asked again before it, and the
  source pauses until `resume()` only when a second ref fails so, so such
  failures cost at most two lookups per visit (app spec 6.3, R2).
  Offline, a timeout, attest, not set up and MapKit's throttle pause at
  once and hold nothing against the ref. The function asks Yelp with
  `redirect: 'manual'` and answers a 3xx on a lookup with `place: null`,
  `lookup: moved` and `yelp_status`, never following it; a search's 3xx
  stays `upstream`. Names are trimmed of White_Space on the server, and a
  blank one is `unavailable`; the app files the asked business with a
  blank name as gone. A search is marked only through
  `SearchActivity.marking`, which ends the mark on every path. An already
  cancelled lookup starts no ask, and an ask that ends cancelled records
  nothing. The lookup tests wait on states (waiter
  counts) instead of a 200 ms window, and the three lookup suites have a
  one-minute limit. Second round: on `op: "place"` the function adds an
  allow-listed `reason` to `upstream` when the failure is about the
  service (Yelp's 429 or a spent budget, a 401 refusing the key, Yelp
  unreachable; pinned in `contract.json`), and the app sorts each into
  the pause class, so a spent Yelp budget is never held against one ref.
  A 403 names no reason: it may be one business, so it stays a failure of
  that ref. A search carries no reason. `LivePlaceLookup.stop()` (for
  "Delete everything") waits for every unfinished ask, and `restart()`
  waits for those asks too. The pause rule is written once, in app spec 6.3.
  With the shell in main, step 8 builds `LivePlaceLookup` over the cache
  and search mark step 9 shares; the root stops it before "Delete
  everything" wipes (`stopOnDelete` `.root`) and restarts it after a wipe
  that threw. The root test the client half below left owed is
  `AppEnvironmentTests.theSearchAndTheLookupShareTheCacheAndTheSearchMark`.
- 2026-12-14: services PR 2b, Yelp display rule. `YelpEdgeProvider` drops
  a Yelp row without stars, a review count or a yelp.com link, as
  `wsie_nearby` does, so no view draws a partial Yelp row; the asked
  business in such a row is "gone".
- 2026-12-13: services PR 2b, client half (app spec 6.3, G3 part 2). The
  edge half (`op: "place"` on `wsie_nearby`) is in the same branch.
  `YelpEdgeProvider.place(_:)` sends `installId`, `op` and `id` only, and
  shares one send path (the process gate, attest headers, the headerless
  retry, the enforce memory) and one status map with search. A null place
  is nil; a place under another id is `.malformed` and never filed under
  the asked ref; an id outside the contract's pattern is never sent.
  `ApplePlaceLookup` asks MapKit by place id (`MKMapItemRequest`, a compile
  risk), with "not found" as nil. `LivePlaceLookup` adds the steps and the
  rules R1 to R4 (app spec 6.3 and section 5): answers by ref in
  `PlaceCache` only, "gone" included, one ask per ref per cache lifetime;
  a 429 pauses that source's lookups until its `Retry-After`, any other
  failure until `resume()`, and a pause only grows; a search goes first
  (`SearchActivity`). Asks go one at a time and read the pause again in
  their turn; lookups of one ref share one ask. Meals owes `resume()` on
  open and on return to the foreground. The 429 clamp moved from `TelemetryClient` to `RateLimitWait`,
  shared by both. `PlaceLookup` gains `resume()`, a requirement every
  lookup implements; on the live one it also drops expired answers. Step 8 now
  builds `LivePlaceLookup`; the shell and 2b may land in either order.
  Open for the owner: lookups spend the install's daily Yelp share (15 by
  default) with no reserve for search; measure calls per Meals visit
  first. The edge lookup answers `place: null` for a Yelp 404 (`gone`)
  and for a 400, a 410, a 403 with `BUSINESS_UNAVAILABLE` or a business
  with no id or name (`unavailable`); 401, any other 403, 429, 5xx,
  redirects, timeouts and network failures stay `upstream`
  (supabase/README.md). The coordinator's `cache` and `activity` have no
  default; the shell owes a root test that one search fills the cache
  the lookup reads and marks the activity it waits on (app spec
  section 5).
- 2026-12-13: services PR 2a (app spec 6.3). `PlaceLookup` finds a saved
  place by ref; its doc comment holds the rules the live lookups in PR 2b
  must match. `NoPlaceLookup` answers nil (owner
  services; live app until PR 2b, then previews only). `FixturePlaceLookup`
  answers from `PlaceFixtures` or throws one `ProviderFailure`
  (`meals-offline`). A made-up Apple id is known by its ref alone
  (`PlaceRef.isSynthetic`, which `Place.hasStableID` now reads), so a
  lookup answers nil for it without asking. Answers kept by ref in
  `PlaceCache` come with the live lookups in PR 2b. `FixtureProvider`
  gains `.waitsUntilCancelled` for `nearby-loading`. `InstallID.loadOrCreate` and `InstallID.generate` are
  gone (D13): the data layer mints the one id, and loadOrCreate read
  UserDefaults, a required-reason API that `App/PrivacyInfo.xcprivacy`
  does not declare. `check-hygiene.py` now fails on state kept outside
  the data layer (`UserDefaults`, `AppStorage`, `CFPreferences`,
  `NSUbiquitousKeyValueStore`, and `SceneStorage`, per-scene state the
  system keeps) in kit sources and `App/`, and on Keychain calls outside
  `AppAttestClient.swift`. The id's shape is one check,
  `TextShape.isLowerHexUUID` in WSIEData, which both the store and
  `InstallID.init?` call: the store refuses a minted id of another shape
  and replaces a damaged stored one once, so the shell unwraps at step 5
  (app spec 3).
- 2026-12-10: the vocabulary now has 20 classes (the 18 above plus
  later additions; `enums.json` is the source).
- 2026-12-10: allergen round a1 rulings. Evidence standard is the typical
  US restaurant version. Every dish states its `equipment`; ingredients
  may carry it. The fryer shares soy. Flour tortillas carry a lard
  warning; a kitchen-made dough or frying fat gets one only where a US
  source shows the practice. Wine and beer carry an animal-product
  warning (fining). Halal and kosher certification is outside the
  catalogue (`certification_outside_catalogue`).
- 2026-12-10: coverage floors count food only (course is not `drink`).
  A cell that cannot reach 12 gets a lower floor in data with an owner
  and a removal condition. The pick and the instant pick are always
  food; a drink may appear only as one alternative after "Just a bite".
- 2026-12-10: text folding for typed diet entries uses the engine's own
  Unicode 16.0 tables, not platform ones.
- 2026-12-10: tour audit policy. Contrast is gated by token math over
  declared pairs; the XCUITest contrast audit is report-only (owner and
  removal condition in `DesignDoc.md`). Other audit types fail the run.
- 2026-12-11: ask-without. Vegan and vegetarian also show a dish that
  passes when one marked `adaptable` entry is left out: `leave_off` (one
  plated item) or `kitchen_version` (two named ordinary US places show the
  version). The card names the ask; the dish is never called vegan. Allergy
  presets, halal and kosher stay strict. The old opt-in is gone. Owner
  reviews this at Checkpoint 2.
- 2026-12-11: coverage floor is 12 food dishes per slot (mains and sides;
  afternoon counts sides and desserts; drinks never), for vegetarian, vegan
  and gluten-free. Cells below it carry an exception in data that fails
  when the count drops, rises or reaches the floor. Short today: vegan
  brunch and late, gluten-free breakfast, brunch and late (3).
- 2026-12-11: shared equipment adds cross-contact by rule, with shares by
  cuisine; each share names a US source or says none was found.
- 2026-12-11: hidden-ingredient rules are answered only by an ingredient
  named on the dish, never by another record's may-contain, so a typed
  ingredient entry still excludes the dish.
- 2026-12-11: tour audit. Clipped-text predictions on text with no line
  limit are under a last diagnostic run; ruling in the design module's
  audit policy.
- 2026-12-11: certification. The catalogue never states or denies halal
  or kosher certification; both presets exclude by ingredient class and
  carry a standing notice. Owner reviews at Checkpoint 2.
- 2026-12-11: side evidence. A side enters a dish's `sometimes` only with
  a named US menu or restaurant page that shows it served with the dish.
- 2026-12-11: drinks carry `alcoholic`, set from ingredients marked
  `beverageAlcohol`; cuisine may-contain defaults do not apply to drinks.
- 2026-12-11: rate limits charge all or nothing in one SQL call
  (`wsie_consume_rates`); a refused request spends no limit. Per-IP and
  per-install Yelp shares derive from `WSIE_YELP_DAILY_CAP` in one place.
- 2026-12-11: gateway key goes on the `apikey` header only, never as a
  bearer token; `verify_jwt` stays on. The smoke run checks it first.
- 2026-12-11 (owner): the catalogue promises a dish's obvious ingredients
  and nothing about kitchen practice (frying fat, stock in rice, brand of
  base, sides). Kitchen practice does not block a diet claim; the user
  confirms with the restaurant. Ambiguous ingredients get a judgment call,
  no source research. Approval rests on lint plus one blind model review of
  obvious facts, not a human check.
- 2026-12-11: Nearby shows up to 3 places and 3 pins in v1; the 20-row
  gallery page is a stress page for the row component.
- 2026-12-12: CI runs `macos` only when it can tell us something new. PR #10
  (1393438): a draft PR that changes only engine paths skips it. PR #28
  (4ac050f): a PR or push skips it when a trusted run passed `macos` on the
  same Apple build inputs within 7 days; the summary links that run. Any
  error means a full run. XcodeGen is pinned in `.github/macos.env`. Replay
  of 99 runs: 29 skipped, 375 of 1284 macOS minutes.
- 2026-12-13: The engine compares entered and catalogue text scalar by scalar
  (`ScalarText`) and folds with pinned tables; no result rests on the
  platform's Unicode data. The full mutant set (about 70 minutes) stays out of
  PR CI: a nightly workflow runs it, and `--touching` on changed files stays a
  local step before a PR.
- 2026-12-13: The data layer keeps user text (custom restriction entries,
  saved-meal notes) scalar for scalar: no trim, case fold or normalization.
  It drops only text that is empty or all White_Space by the engine's
  pinned table, keeps a repeat once only when its scalars are equal (as the
  engine dedups), and refuses text holding U+0000. A preset id must be a
  catalogue id (a-z, 0-9, "-", "_") or the save throws. `restriction_custom`
  uses SQLite's BINARY collation, so "Peanuts" and "peanuts" stay two, as
  in the engine; `UserTextTests.schemaIsBinary` fails on any column or
  index key of the real schema that is not BINARY. A hygiene source rule
  applies to WSIEData the engine's banned text calls (read from
  `BannedTextCallTests`), byte decoders the engine's list does not name,
  and, in any letter case, any collation but BINARY, LIKE, GLOB and SQL's
  case and trim functions. Place ids are compared scalar for scalar too.
  `TasteEventRepository.record` takes only impression, directions and
  rejected; accepted, saved and confirmedEaten are logged only with their
  rows (history entry, saved meal, confirmation). The settings table lost
  `adaptable_opt_in` with the engine's opt-in (v1 has not shipped).
- 2026-12-13: Schema v1 (not shipped) gains what the app shell needs from
  the store. The one-row `telemetry_queue` table keeps the telemetry
  client's queue as bytes (its own table, so the busy settings row is not
  rewritten with up to 256 KiB on each small change);
  `SettingsRepository.setTelemetryQueue` throws `.tooLarge` past
  `telemetryQueueMaxBytes` (256 KiB) and keeps the bytes before, and
  removes the row for empty bytes. `settings.intro_done` is the
  first-launch flag.
  `session_snapshot` is one row of bytes the features layer encodes, with
  the store clock's `saved_at`; empty bytes are refused. The data layer
  never reads either set of bytes, and its API is plain `Data`, so it does
  not import WSIEServices. "Reset taste", "Forget this dish" and "Delete
  everything" clear the snapshot inside their erase transactions, so the
  `-wal` is emptied too; Start over (`clear()`) is a plain write, so it
  does not bump the erase count or force a checkpoint each session. "Delete
  everything" also clears the telemetry queue (it would send pre-wipe
  events under the new install id) and the intro flag (the restrictions
  the card leads to are gone); the telemetry switch still keeps its value.
  Privacy: the snapshot may hold place text the user typed; plain save and
  clear leave the old bytes in the `-wal` until the next erase or open, and
  the three erase paths are the removal guarantee. A session can be live
  during an erase (Settings is a sheet over Decide), so the store fences
  saves: `settings.wipe_seq` goes up only in "Delete everything", each
  save carries the epoch its session read at start (or restored with the
  snapshot), and a stale one throws `.staleEpoch` and writes nothing.
  Reset taste and Forget dish keep the epoch: the live session is still
  the user's. App spec 2.5 holds the caller's side. Owed checks: Phase 8
  (app shell) owes the queue adapter and `DataTelemetryQueueStoreTests`,
  which proves the client's largest queue fits the bound; the features
  layer owes `SnapshotPrivacyTests`, which proves no place content goes
  into the snapshot.
- 2026-12-14: Schema v1 (not shipped) gains `nearby_snapshot`, a second
  one-row table of bytes for Nearby's slot (app spec 2.5): Nearby's
  filters and origin, kept by the shell while the cover is open, so a
  relaunch after Directions can reopen it. It keeps no save time, since
  nothing reads one. It has the session snapshot's
  epoch fence, and `SessionSnapshotRepository.clear(db)` deletes it with
  the snapshot, so Start over and the three erase paths take it too. The
  typed place it may hold stays on the phone and never goes in telemetry.
- 2026-12-14: The shell hosts the one haptics player at the root
  (`RootScene`, `.wsieHaptics(shell.haptics)`); before, no area's haptics
  played. `check_haptics_host` fails if the host goes or a second one
  comes. The shell now hands each model a session-snapshot epoch reader.
  It reads the epoch at launch; a failed read is tried again on the next
  call, and once "Delete everything" has gone through every earlier
  reader throws `staleEpoch`, so a replaced model can never save into
  the new install. `check_nonisolated_identifiable` fails on an
  `Identifiable` type in WSIEFeatures that is not `nonisolated`, the
  Swift 6 error branch B hit.
- 2026-12-14: Data sharing fails closed. Before, if the store could not
  write "off", sharing stayed off for that launch only. Now a marker in
  `UserDefaults` (`SharingOffMarker`, the one defaults user; the privacy
  manifest declares reason CA92.1) keeps the "off", every client starts
  from it, and the shell writes "off" again at launch and on each return
  to the foreground until the store holds it. A failed "off" no longer
  throws, so the Settings branch drops its "off failed" state.
  `check_feature_rules` fails a raw `.telemetryEnabled(` read, and
  `check-hygiene.py` fails if the manifest's UserDefaults entry and the
  files allowed to use defaults disagree.
- 2026-12-14: a session restored or rebuilt reads, event for event, the
  history its live start read (app spec 2.5, G11). The log now shrinks
  only at a live start (`DataStore.startSession`) and on the three
  erases. Per-write trimming let a session's own writes delete rows its
  start had read, and the launch prune cut rows at the age edge, so both
  are gone. The live start returns a `SessionInput`, the context and its
  `HistoryMark` as one value, so no caller holds one without the other;
  `sessionInput(asOf:)` reads through the mark and returns the same
  shape. The mark has one stored copy: the snapshot row keeps it beside
  the bytes, `load()` returns it as `SessionSnapshot.mark`, and a
  restored session rebuilds and saves through it; `HistoryMark` is not
  `Codable`, so the feature's bytes cannot hold another. Decide takes
  the value apart at once: the engine session keeps the context, the
  model keeps only the mark beside it, and `show` refuses a session
  whose context is not the live one's, so no session that read a
  different history is stored against the live mark. Ids are
  `AUTOINCREMENT` (v1 has not shipped), so events written after the
  start stay out whatever their stamp. A live start ends every earlier
  session: it clears the snapshot and bumps `settings.live_start_seq`,
  and a save or restore under an older mark gets nothing; the epoch
  stays. Nearby's slot is bound the same way:
  `nearby_snapshot.start_seq`, `saveNearby(_:epoch:mark:)`, and
  `NearbyRoute.historyMark`, which the shell passes on each save. A
  rebuild by another build's read rule throws `readRuleChanged`. No hard
  ceiling on the log (app spec 2.5 says why and when to revisit).
- 2026-12-24: The first public release leaves Yelp out of the build, not
  only off on the server (app spec 2.1, "The Yelp switch"). Before, every
  search sent its point, dish word and install id to `wsie_nearby` before
  Apple was asked, key or no key. `YELP_PROVIDER_ENABLED` in
  `Config/App.xcconfig` is the one setting, `NO` by default. The store
  texts and the privacy manifest now describe a build with Yelp off, and
  `scripts/tests/test_yelp_switch.py` fails when they and the value
  disagree, or a second place sets or decides it. Turning it on needs a
  paid Yelp plan (the owner) and `docs/store/yelp-on.patch`, which holds
  the switch and every Yelp-on text; the same test proves that it still
  applies and that the texts then match.
  In Settings, "What's shared" and Acknowledgements follow
  `FeatureDependencies.asksYelp`; the patch turns its tour fixture too.
  Nearby shows Closer, Cheaper and Open now only when in
  `PlaceResults.supportedRefinements` (lead's ruling, 2026-12-25). Each
  provider declares what it can apply; Apple applies Closer alone.
  `nearby-apple`, `nearby-apple-map` and `nearby-apple-refined` tour that
  screen; only `nearby-apple-map` shows Apple's map.
  Every refinement in force has a tag that takes it off, on results and on
  every state screen (lead's ruling, 2026-12-25; `NearbyModel.tags`).
  A saved Yelp place whose lookup fails shows the dish only, and no link is
  ever built from an id (app spec 6.3, D9): `YelpLinks.businessPage` is gone.
  Off, App Attest does not run either (lead's ruling, 2026-12-24): nothing
  registers, a key an earlier build left goes at launch, and the install id
  goes out with shared usage data only. Turning Yelp on brings App Attest
  and its texts back. Owed for the phone pass: install a build with Yelp on,
  then one with it off, and check that the Keychain item is gone.
  Owed to the stand-in compile of `App/`: a call that missed a new
  argument of `AppEnvironment.init` passed every local check, since nothing
  on Windows type-checks `App/`; make that call its first mutant.
- 2026-12-30: the app has a new name and subtitle, since another app holds
  the first name on the App Store. `Config/name.json` is the one source and
  lists the retired names; `scripts/app_name.py` writes every
  public place from it, and CI fails on a place that differs or a retired
  name that comes back. The bundle ID, repo, targets, modules and `wsie_`
  prefix keep their names. The Swift sources show the name nowhere today.
