# Cookie Says — native iPhone app: autonomous build plan

## Context

The prototype (`jhyang21/what-should-i-eat`, Expo) proves the idea: a few questions, one dish, one restaurant from Yelp. Its dish engine ran in a backend whose source is lost, and every step needs a network call. The PRD (v1.0) asks for a new native Swift iPhone app with a new identity; the prototype is a functional reference only. This plan builds that app from an empty repo to a TestFlight build with two stops for the owner.

**Decisions already made (2026-12-10):** rebuild the engine from scratch · scope = every P0 feature (P1/P2 designed for, not built) · only the old prototype Yelp key exists · checkpoints = visual direction pick, then TestFlight phone pass.

## Findings that shape the design

- **No Mac.** Both of the owner's iOS apps build only through GitHub Actions. A CI round trip is 6–14 minutes, so the engine must compile and test locally (Swift in WSL) and everything else must batch.
- **Yelp.** The free trial may not ship publicly; the cheapest paid plan is $229/month. Terms: no Yelp content stored over 24 hours (business IDs excepted), Yelp logo + Yelp star images + review count + link back, no blending with other ratings, and **no Yelp content into any generative AI model**. Yelp does not document that search `term` matches dishes.
- **Prototype bugs not to copy:** restrictions never reached the dish picker; "selected" logged before the dish was shown; silent San Francisco fallback; dead-end error screens; first-launch modal on every cold start; refine lost the dish and restrictions.

## Product shape (P0)

| PRD feature | How it is met |
|---|---|
| Guided discovery | 2–6 adaptive questions: visual either/or pairs, yes/no/not sure, one multi-choice. Stops itself when confident. |
| Instant recommendation | "Just tell me": one tap, zero questions, picked from time of day, season and history. |
| Dish recommendation | One primary dish, a one-line reason built from the user's answers, three varied alternatives (one a wildcard). |
| Restaurant discovery | Dish search term → nearby places, on an Apple map, directions open in Apple Maps. |
| Refinement | Chips, no restart. Dish: not this · lighter · cheaper · less spicy · more like this. Place: closer · cheaper · open now · another place. Undo. |
| Dietary preferences | Hard filter in front of the engine. Diet facts are derived from ingredients, never hand-set. Wording always "typical recipe; confirm with the restaurant". |
| Saved meals, history | One "Meals" area. History asks "Did you eat it?" to confirm. |
| Personalization | On-device event log (accepted, saved, directions, eaten, rejected) with decay; "Reset taste" control. |

A **successful decision** (North Star) = explicit "I'm having this" tap or a confirmed meal. Logged only after the dish is on screen.

Failure modes: **location denied** → type a place (city, ZIP, address); never a silent default. **Offline** → dish engine, saved meals and history all work; nearby shows an offline state. **Yelp down or no key** → Apple `MKLocalSearch` results, labelled as Apple's.

## Architecture

- **Repo:** `jhyang21/what-should-i-eat-ios`, **public** (free macOS CI minutes, as with the owner's other iOS apps). Bundle ID `com.immform.whatshouldieat`, team `SUFCW5V2QV`.
- **Toolchain:** Swift 6, SwiftUI, Observation MVVM, Swift Testing, XcodeGen, minimum iOS 26.0. CI tries the `xcode-27` runner with Xcode 27.2; if that label is not free for public repos, use `macos-26` + Xcode 26.6. No iOS 27-only API without `#available`.
- **One local package `Packages/WSIEKit`**, layered targets, thin app target as composition root (`AppEnvironment.swift`):

| Target | Holds | Tested where |
|---|---|---|
| `StrictJSON` | Reads JSON and refuses a repeated key; text that compares scalar by scalar. Foundation only. | WSL locally + Linux CI + macOS CI |
| `DishCatalogue`, `DishEngine` | Models, loader, validator; prior, Bayesian update, question choice, stopping, alternatives, reasons, refinement, learning. Foundation only, seeded RNG, injected clock. Plus CLIs `catalogue-lint`, `wsie-sim`. | WSL locally + Linux CI + macOS CI |
| `WSIEData` | GRDB/SQLite: restrictions, event log, saved meals, history | macOS CI |
| `WSIEServices` | `RestaurantProvider` protocol (`YelpEdgeProvider`, `AppleSearchProvider`, `FixtureProvider`), `PlaceLookup` protocol (`NoPlaceLookup`, `FixturePlaceLookup`; live lookups in services PR 2b), `RestaurantSearchCoordinator`, location, telemetry (queue storage is a protocol here; the app shell adapts WSIEData to it), App Attest. No haptics: they live in `WSIEDesign`. | macOS CI |
| `WSIEDesign` | Generated tokens, motion (Reduce Motion handled once), haptics player, components | macOS CI |
| `WSIEFeatures` | Screens and view models | macOS CI + screenshot tour |

- **Dish engine** (full spec goes to `docs/engine-spec.md` in Phase 1): log-space posterior over dishes that pass the hard filter; next question = most expected information per second; stop at confidence, or at 6 questions. Catalogue ≈ 400 dishes / 24 cuisines as JSON per cuisine, US launch market. Each dish carries ingredients, attributes (temp, spice, richness, price, …), meal-slot weights, and `search {term, alt[], fallback}`.
- **Restaurant layer:** search ladder `term` → `alt` → `fallback` cuisine. Yelp is reached only through Supabase edge function `wsie_nearby` (key server-side, field allow-list, per-install and per-IP limits, App Attest in `grace` mode). Yelp results show Yelp logo, Yelp stars, review count and a link; saved meals keep only the Yelp business ID (or Apple place ID) plus our own dish data, and refetch details when online.
- **Supabase:** reuse the team's shared Supabase project with a `wsie_` prefix, as another app on the team does. Also `wsie_event`: anonymous counts for the PRD metrics (install ID, event type, dish ID, timings; **no location, no free text**), off until the user turns it on in Settings.
- **Not used:** Yelp AI API, any LLM in the P0 app, accounts. P1 hook only: a plain `CravingIntent` struct in the engine that a Foundation Models adapter can fill later.

## Patterns to copy (do not reinvent)

Reference patterns from the owner's other app repos live in the gitignored
`docs/local-references.md` on the owner's machine.

## Feedback loop

1. **Local, seconds:** `swift test` in WSL (toolchain installed with `swiftly`) for the engine; `deno test` for edge functions.
2. **CI, minutes:** one push per layer or feature. Every macOS job uploads a `diagnostics` artifact; fix all errors from one run in one commit. The `macos` job runs only when it can tell us something new. Every tracked file is an input of the Apple build unless `.github/not-apple-inputs.txt` lists it (docs, store listing text, edge functions, catalogue data and tools); `.github/`, `scripts/ci/` and git's own files (`.gitattributes` and the like) always are. `.github/macos.env` pins the runner, Xcode and XcodeGen, so they are in the key; the runner image and simulator runtime are not, and the 7-day limit bounds them. When `macos` passed on the same inputs, and ended in the last 7 days, a pull request or a push to `main` skips it, and the job summary links the run that vouched; so the push of a merged up-to-date pull request and a progress commit cost no macOS run. A draft pull request that changes only files on `.github/engine-paths.txt` (the Foundation-only targets, catalogue data, docs) also skips it, so engine work can iterate on the Linux jobs alone; marking it ready starts a run where only a voucher can skip. Manual runs always run everything. `main` has no branch protection: a change merged through a pull request with green CI has had `macos` pass on its Apple build inputs, but a direct push to `main` is judged by its own script and lists, and nothing stops a merge with a red check.
3. **Seeing the UI:** an XCUITest tour. Launch argument `-uitest-fixture <name>` builds an in-memory database, fixed clock, fixture restaurants and a fake location. Each named state saves a PNG and the accessibility tree and runs `performAccessibilityAudit()`. Matrix: large iPhone light + dark, small iPhone default + AX3 text. I download the PNGs with `gh run download` and inspect every state.

## Phases and exit criteria

| # | Phase | Exit (machine-checked) |
|---|---|---|
| 0 | **The owner's one batch** (below); I create the repo, `CLAUDE.md`, `docs/PLAN.md`, `docs/PROGRESS.md` | 7 secret names listed; repo reachable |
| 1 | Scaffold: XcodeGen project, empty layered package, CI, fastlane; engine spec written | CI green; **blank shell uploads to TestFlight** (proves bundle ID, match, ASC early) |
| 2 ∥ | **Visual directions:** 3 token sets, HTML mockups of 4 real screens each (light/dark, one tappable reveal animation), each showing its dish-imagery approach → **Checkpoint 1: the owner picks** | Pick recorded; `gen_tokens.py` emits Swift tokens; all text pairs ≥ 4.5:1 |
| 3 ∥ | **Engine + catalogue:** build stages 0–10 of the spec; catalogue drafted per cuisine, linted, then an adversarial allergen-review pass | `catalogue-lint` clean; sim gates pass: **0 restriction violations** over all preset combinations, median ≤ 5 questions, instant-mode variety, same seed → same trace |
| 4 ∥ | **Edge functions:** test the old Yelp key, check dish-term search quality on ~30 dishes, deploy, record fixtures | `deno test` green; smoke returns ≥ 5 places, or key is dead and fixtures come from the documented schema |
| 5 ∥ 6 | Data layer ∥ Design module + component gallery + screenshot workflow | Kit tests green; gallery tour passes audit; PNGs inspected |
| 7 | Services | Coordinator table test green over {Yelp ok, empty, 5xx, 429, timeout, malformed, no key} × {Apple ok, empty, failed} × {location states} × {online, offline}; a Yelp answer empty after the whole ladder falls to the next provider (recorded as `empty`, not a failure), and `.empty` only when no provider found a place; geocoder "no match" and "could not look up" are separate states |
| 8 | App shell, navigation, fixtures, tour registry (serial, one owner) | Tour runs on empty screens |
| 9 ∥ | Features, one branch each: decide + reveal · nearby + map · meals (saved + history) · restrictions + settings | Each state passes the tour with no audit finding outside the baseline; the baseline only shrinks |
| 10 | Hardening: failure-mode tours, privacy manifest, purpose strings, icon, Yelp display rules check, version | Full matrix green |
| 11 | TestFlight build → **Checkpoint 2: the owner's phone pass**, with an allergen spot-check sheet | Build state VALID in App Store Connect |

Phases 2, 3 and 4 start together right after Phase 1; nothing in 3–5 waits on the design pick.

## How the work runs

- I (Fable) own specs, review and judgment. **Opus** subagents implement from written specs; **Sonnet** drafts catalogue cuisines and does mechanical edits. Every prompt opens with a role, goals, files to read, and the ask-the-parent rule.
- One writer per branch, in worktrees; at most 3 branches on macOS CI at once.
- **Definition of done per PR:** local tests green → `/simplify` by a non-author agent → blind review (diff + description only) → CI green → screenshots inspected and listed in the PR → `compile-risk.md` updated. Then I merge to `main` in this repo. No attribution lines.
- `docs/PROGRESS.md` records phase state so the run survives context resets.

## What I need from the owner, once, at the start

1. **Developer portal:** register App ID `com.immform.whatshouldieat` with App Attest.
2. **App Store Connect:** create the app record (its name is in `Config/name.json`) and an internal TestFlight group.
3. **Repo secrets** (via `! gh secret set`): `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8_BASE64`, `MATCH_PASSWORD`, `MATCH_GIT_TOKEN`, `IOS_SUPABASE_URL`, `IOS_SUPABASE_ANON_KEY`.
4. **Supabase:** CLI login on this PC; set function secrets `YELP_API_KEY` (the old key), `WSIE_IP_HASH_KEY`, `WSIE_ATTEST_MODE=grace`; run the `wsie_` table SQL I draft.

## Actions this plan authorizes

Create the public GitHub repo · install Swift in WSL · push branches, open and merge PRs in the new repo · deploy only the `wsie_*` edge functions · dispatch TestFlight uploads to the internal group. Nothing touches other apps' objects, `match nuke`, or the certificates repo's contents beyond adding the new profile.

## Verification (end to end)

- Engine: `swift run wsie-safety` passes every gate in `safety-gates.json` on the bundled catalogue; `swift run wsie-sim --seed 42` passes `quality-gates.json`; `catalogue-lint` clean.
- Edge: `deno test`; one hand-run smoke call per deploy.
- App: full CI green; screenshot tour over the matrix, including `nearby.locationDenied`, `nearby.offline`, `nearby.yelpDown`; accessibility audit clean.
- Device: the owner's phone pass against a short script: guided pick, instant pick, refine dish, refine place, save, history confirm, airplane mode, location off.

## Open items (do not block the build)

- **Yelp plan ($229+/month) before a public release that asks Yelp** — the owner's call after the beta. The first public release ships with Yelp off in the build (`Config/App.xcconfig`; app-spec 2.1) and runs on Apple search.
- Does Yelp's "no generative AI" clause cover on-device models? Matters only for P1; ask Yelp then.
- Halal/kosher: the filter excludes obvious ingredients and adds a search word; it never claims certification.
- Sim thresholds marked provisional get set from the first baseline run; a small human "think of a dish" test is still needed in beta.
- Dish imagery (illustration vs photo vs typographic cards) is chosen at Checkpoint 1.
