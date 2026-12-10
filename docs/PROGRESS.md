# Progress

Phase table is in `docs/PLAN.md`. Update this file when a phase moves.

| # | Phase | State | Notes |
|---|---|---|---|
| 0 | Repo + Andrew's batch | In progress | Repo created 2026-12-10. Andrew's batch not done (see below). |
| 1 | Scaffold | In progress | PR #1 open; CI on `xcode-27` + Xcode 27.2. Engine spec written. Blank TestFlight upload waits on Andrew's batch. |
| 2 | Visual directions | Checkpoint 1 done | Andrew picked **A, Plateful** (2026-12-10). Tokens, generator, design doc, glyph spec in progress on `design-directions`. |
| 3 | Engine + catalogue | In progress | Vocabulary files on `catalogue-foundations`; allergen audit running. Engine code starts after PR #1 merges. |
| 4 | Edge functions | In progress | Written on `edge-functions`; blind-review fixes in progress. Deploy needs Supabase login + Yelp key. |
| 5 | Data layer | Not started | |
| 6 | Design module + tour | Not started | Needs Checkpoint 1 |
| 7 | Services | Not started | |
| 8 | App shell | Not started | |
| 9 | Features | Not started | |
| 10 | Hardening | Not started | |
| 11 | TestFlight | Not started | Checkpoint 2 |

## Waiting on Andrew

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
- 2026-12-10: CI uses the `xcode-27` runner (free for this public repo);
  fallback is `macos-26` + newest Xcode 26.x.
- 2026-12-10: edge functions cap Yelp at 150 calls a day by default
  (`WSIE_YELP_DAILY_CAP`), fail closed, and store install IDs only as a
  keyed hash.
