# Progress

Phase table is in `docs/PLAN.md`. Update this file when a phase moves.

| # | Phase | State | Notes |
|---|---|---|---|
| 0 | Repo + the owner's batch | In progress | Repo created 2026-12-10. the owner's batch not done (see below). |
| 1 | Scaffold | Merged, upload pending | PR #1 merged 2026-12-10 (CI green: linux, hygiene, macos). Runner and Xcode are set in `.github/macos.env`. Blank TestFlight upload waits on the owner's batch; the first run needs `create_profile=true` once. |
| 2 | Visual directions | Checkpoint 1 done | The owner picked **A, Plateful** (2026-12-10). Tokens, generator, design doc and glyph spec feed Phase 6. |
| 3 | Engine + catalogue | In progress | Catalogue (`catalogue-foundations`): 419 draft dishes; allergen round a1 done (443 findings, fixed by rule group with lints, in progress); then a vegan and gluten-free expansion, round a2 and the judge panel. No dish is approved yet. Diet rules: truth table and custom-entry rules on PR #4 (`diet-truth-table`). Engine (`engine`): ported to the 20-class vocabulary, 0 safety violations in the sims; custom-entry port and the food-only pick rule in progress; no PR yet. Merge order: catalogue, PR #4, engine, PR #5. The next-engine research track is stopped (2026-12-10); its state is in `research/engine-next/STATUS.md` on `engine-next-harness` and it ships nothing. |
| 4 | Edge functions | In progress | Written on `edge-functions`; blind-review fixes in progress. Deploy needs Supabase login + Yelp key. |
| 5 | Data layer | Draft PR #5 | Stacked on `engine`; retarget after the engine merges. |
| 6 | Design module + tour | Draft PR #3 | CI green. Screenshot tour red on audit findings and one timeout; fixes in progress. |
| 7 | Services | Merged (PR #2, 72b1950) | `PlaceRef` swap to the data layer's type follows PR #5. Phase 8 owes: launch-time attest `prepare(installID:)`, `KnownDishIDs` from the catalogue, one shared `YelpEdgeProvider`, location purpose string, App Attest entitlement, telemetry queue persistence. Edge-function owner owes: `dish_ids.json` (empty), final attest back-off at enforce. |
| 8 | App shell | Not started | |
| 9 | Features | Not started | |
| 10 | Hardening | Not started | |
| 11 | TestFlight | Not started | Checkpoint 2 |

## Waiting on the owner

- [ ] Developer portal: App ID `com.immform.whatshouldieat` with App Attest
- [ ] App Store Connect: app record + internal TestFlight group
- [ ] Repo secrets: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8_BASE64`,
      `MATCH_PASSWORD`, `MATCH_GIT_TOKEN`, `IOS_SUPABASE_URL`,
      `IOS_SUPABASE_ANON_KEY`
- [ ] Supabase: CLI login; function secrets `YELP_API_KEY`,
      `WSIE_IP_HASH_KEY`, `WSIE_ATTEST_MODE=grace`; run `wsie_` table SQL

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
- 2026-12-10: services decisions (branch `services`). A Yelp answer empty
  after the whole ladder falls to Apple, recorded as fallback reason
  `empty`; `.empty` only when no provider found a place. A geocoder outage
  is `placeLookupFailed`, not `placeNotFound`. Every active diet word is
  kept end to end (`DishSearch.qualifiers`, catalogue preset order); Yelp
  gets the first one today and the rest come back in
  `unappliedQualifiers`. Contract change requested: `wsie_nearby` should
  take `qualifiers: [String]` (edge-function owner); the client switch is
  `YelpEdgeProvider.qualifierEncoding`, one line.
- 2026-12-10: telemetry queue storage. Owner: Phase 8 (app shell).
  Services defines `TelemetryQueueStoring` with an in-memory default; the
  composition root supplies an adapter over WSIEData storage (WSIEData sits
  below Services and cannot implement a Services protocol). Removal
  condition: when the composition root passes that adapter, the in-memory
  store stays for tests and previews only. Until then a relaunch starts
  with an empty queue.
- 2026-12-10: `PlaceRef`/`PlaceSource` belong to WSIEData (`data-layer`).
  Services keeps an identical copy in `Places/PlaceRef.swift` until the
  data layer's `PlaceRef {source: PlaceSource, id}` lands; then that file
  is deleted and WSIEServices depends on WSIEData.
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
- 2026-12-11: the tour audit ratchets contrast and clipped text against
  a committed baseline (`UITests/AuditBaseline.json`) instead of reporting
  them: a new finding fails, a gone one is flagged stale. A finding with no
  element always fails. Policy and ledger live in the `TourAudit` target,
  tested on every platform.
