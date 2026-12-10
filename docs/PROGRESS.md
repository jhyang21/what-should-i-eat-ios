# Progress

Phase table is in `docs/PLAN.md`. Update this file when a phase moves.

| # | Phase | State | Notes |
|---|---|---|---|
| 0 | Repo + Andrew's batch | In progress | Repo created 2026-12-10. Andrew's batch not done (see below). |
| 1 | Scaffold | Not started | |
| 2 | Visual directions | Not started | Checkpoint 1 |
| 3 | Engine + catalogue | Not started | |
| 4 | Edge functions | Not started | Needs Supabase login + Yelp key |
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
