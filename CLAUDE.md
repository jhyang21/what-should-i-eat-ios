# CLAUDE.md — what-should-i-eat-ios

## What this is

"Cookie Says": a native SwiftUI iPhone app that picks a dish on the
phone (works offline), then finds a nearby place to eat it. It replaces the
Expo prototype `jhyang21/what-should-i-eat`, which is a functional
reference only. This repo is **public** so macOS CI minutes are free.
Never commit anything private.

Bundle ID `com.immform.whatshouldieat`, team `SUFCW5V2QV`, iOS 26+,
Swift 6 strict concurrency.

Read first: `docs/PLAN.md` (approved build plan), `docs/PROGRESS.md`
(phase state; update it when a phase moves), `docs/engine-spec.md`.

## Layout

- `App/` — thin shell and composition root (`AppEnvironment.swift`).
- `Packages/WSIEKit/` (the only package) — all real code, layered:
  `StrictJSON` ← `DishCatalogue` ← `DishEngine` ← `WSIEData` (GRDB) ←
  `WSIEServices` ← `WSIEDesign` ← `WSIEFeatures`. Outside the layers: `TourAudit` (the
  screenshot tour's audit policy, linked by the UI tests), `WSIESim` (the
  offline evaluation, never linked into the app) and the CLIs
  `catalogue-lint`, `wsie-sim` and `wsie-safety`. `StrictJSON`, `DishCatalogue`,
  `DishEngine`, `TourAudit`, `WSIESim` and the CLIs are Foundation only and
  also build on Windows and Linux. `Catalogue/` holds the dish data and its
  Python tools.
- `UITests/` — the screenshot tour.
- `supabase/functions/wsie_*` — edge functions on the team's shared Supabase
  project. Every object carries the `wsie_` prefix.
- `design/` — tokens and mockups. `scripts/` — generators and checks.

## Invariants

- **Never commit an `.xcodeproj` or secrets.** XcodeGen builds the project
  from `project.yml`. CI writes `Config/Secrets.xcconfig`.
- **No local Xcode.** Authored on Windows. The engine targets test with the native Windows
  Swift toolchain (`scripts\swiftw.cmd test` from `Packages/WSIEKit`; WSL has
  no outbound network on this PC). They also run on Linux in CI.
  `scripts/typecheck_features.py` compiles WSIEFeatures and runs its tests
  on Windows and Linux against stand-ins for Apple's modules
  (`docs/app-spec.md`, 7.4), which proves nothing about an Apple call;
  everything else is checked by GitHub Actions. One push
  per layer or feature; fix every error from a run in one commit.
- **Engine purity.** `DishCatalogue` and `DishEngine` import Foundation and
  `StrictJSON` only, never read the system clock or system RNG, and sort
  dictionary keys before iterating. Same seed → same trace.
- **Diet safety.** Diet and allergen facts are derived from ingredients,
  never hand-set. No API returns a "safe" boolean. Copy always says
  "typical recipe; confirm with the restaurant".
- **Yelp terms.** Yelp is called only from the edge function. Store no
  Yelp content past 24 hours except business IDs. Show the Yelp logo, Yelp
  star images, review count and a link. Never mix Yelp ratings with other
  ratings. Never pass Yelp content to a generative model.
- **Design.** No literal colors, sizes or durations in views; use
  `WSIEDesign` tokens. Only `WSIEDesign` reads Reduce Motion. Every new
  screen state gets a tour entry and passes the accessibility audit.
- **Kit tests never touch the network.** HTTP goes through an injected
  `Transport`.
- **Edge functions:** modules stay import-safe; deploy only `wsie_*`.
- Build number = `github.run_number`. Bump `MARKETING_VERSION` in
  `project.yml` before a TestFlight run that ships new work.
- match does not create App IDs. Never `match nuke`; the certificates repo
  is shared with other apps on the team. match runs read-only; only a
  TestFlight run with `create_profile=true` may write to it.
- The macOS runner, Xcode and CI's XcodeGen release are set once, in
  `.github/macos.env` (the fallback is written there). Never put a macOS
  runner label or Xcode version in a workflow. macOS jobs take turns on it:
  every one is in the concurrency group `macos-runner` (`MACOS_PARALLEL`,
  same file). `macos-retry.yml` reruns a Screenshots or CI macOS job the runner
  queue cancelled (`MACOS_ATTEMPTS`, same file).
- **Public-repo hygiene.** No sibling product names, personal names, local
  user paths or Supabase project refs in tracked files; CI's `hygiene` job
  (`scripts/ci/check-hygiene.py`) fails on them. Pointers to the owner's
  other repos go in the gitignored `docs/local-references.md`.
- **App name.** The app's public name lives in `Config/name.json`; run
  `python scripts/app_name.py` after a change. Never write the name in
  Swift.
- `docs/compile-risk.md`: add an entry (file and symbol, no line number)
  for every SDK call written from memory; delete it once it compiles in CI.

## Build for the long term

- Fix the cause that let a bug exist, not the one case that showed it. When a
  review finds a wrong record, ask which rule or check should have caught it
  and add that rule.
- Rules live in data and checks (vocabulary files, lint, tests, CI), not in
  one-off edits or in someone's memory. A fix without a check that would fail
  if it came back is not done.
- No temporary fallbacks, positional references, magic numbers or provisional
  thresholds without a written owner and the condition that removes them.
- Change the spec or guide in the same commit as the behavior.
- Prefer the design that the next 400 dishes, the next screen and the next
  provider fit into without edits elsewhere.

## Definition of done for a PR

1. `python -I -B scripts/preflight.py --swift` exits 0: every check CI's
   Linux jobs run, the Swift package through `scripts\swiftw.cmd`, and
   one check CI cannot make: every workflow loads in PyYAML as
   `scripts/ci_workflow.py` reads it, since a workflow that does not
   parse runs no job (`--list` shows the steps). Run it with the
   worktree's `.venv` Python (set-up in the script's docstring), so its
   packages are CI's versions. Exit 1 means a step
   failed; exit 2 means none failed but a step was SKIPPED or ran on a
   tool version that differs from CI's pin. Neither is a pass: install
   the tool, or say in the PR which steps were skipped or ran on another
   version. Preflight prints the local Python version but does not
   compare it with CI's.
   With `--swift`, preflight also compiles `WSIEFeatures` and its tests
   with stand-ins for Apple's modules (run
   `python -I -B scripts/typecheck_features.py --fetch` once per worktree).
   A pass shows the feature code agrees with our own modules. It proves
   nothing about an Apple API: only a Mac build retires a
   `docs/compile-risk.md` entry (`docs/app-spec.md`, 7.4).
   Engine or catalogue changes also pass the safety mutants on the changed
   files (`python -I scripts/safety-mutants.py --touching <paths>`). This is
   a local step today: no PR job runs it. The full set runs nightly on main
   (`mutants.yml`); that is the full check, so no full local run is needed.
   A sharded PR job for the touched mutants is owed by the engine
   maintainer (a role).
2. `/simplify` pass by an agent that did not write the code.
3. Blind review by a fresh agent (diff and description only).
4. CI green on the ready PR, with the `macos` job succeeded on the final tree's Apple build inputs, in this run or in the run that vouched for it; screenshot workflow green for UI changes, with the screenshot workflow's `tour-complete` job passed on the ready PR's final head commit, by a full tour in that run or by naming the earlier full tour that passed on the same tour inputs (a draft's tour does not count, even a full one; `docs/app-spec.md`, 7.1). A named earlier tour carries over the pass; the screenshot inspection of item 5 carries over only if that tour ran on the same pull request. A skipped `tour-complete` is not a pass: on a ready PR it runs unless the whole run was cancelled, so read the newest run; a skip there means the run went wrong.
5. Screenshots inspected; the PR body lists each state viewed.
6. `docs/compile-risk.md` updated.

One writer per branch. No attribution lines in commits or PRs.
