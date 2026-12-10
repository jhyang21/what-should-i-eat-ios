# Progress

Phase table is in `docs/PLAN.md`. Update this file when a phase moves.

| # | Phase | State | Notes |
|---|---|---|---|
| 0 | Repo + the owner's batch | In progress | Repo created 2026-12-10. the owner's batch not done (see below). |
| 1 | Scaffold | In progress | PR #1 open; CI on `xcode-27` + Xcode 27.2. Engine spec written. Blank TestFlight upload waits on the owner's batch. |
| 2 | Visual directions | Checkpoint 1 done | The owner picked **A, Plateful** (2026-12-10). Tokens, generator, design doc, glyph spec in progress on `design-directions`. |
| 3 | Engine + catalogue | In progress | Vocabulary files on `catalogue-foundations`; allergen audit running. Engine code starts after PR #1 merges. |
| 4 | Edge functions | In progress | Written on `edge-functions`; blind-review fixes in progress. Deploy needs Supabase login + Yelp key. |
| 5 | Data layer | In progress | `WSIEData` written on `data-layer`; 50 tests pass locally against a GRDB stand-in over SQLite. Builds in CI once `engine` is in its base. Open questions in the decisions log. |
| 6 | Design module + tour | Not started | Needs Checkpoint 1 |
| 7 | Services | Not started | |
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
- 2026-12-10: data layer schema rules (each held by a test in
  `WSIEDataTests`): migrations run forward only and never change once
  shipped (fingerprint test); every release adds a seed and the upgrade is
  tested from every earlier version; user rows carry a `uid` (the public and
  sync id) and changed rows an `updated_at`; `taste_event` is append-only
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
- 2026-12-10: P2, owner "widgets phase": widgets need the database in an
  app-group container (entitlement in `project.yml`). `DataStore.onDisk(url:)`
  already takes the location; nothing else changes.
- 2026-12-10: no sync tombstones in v1. Until a second replica exists, the
  first sync uploads current state, so deletes made before it lose nothing.
  Removal condition: add the tombstone table in the migration that
  introduces sync.
