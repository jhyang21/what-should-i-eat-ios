# engine-next test bench

Research only. Nothing here ships in the app, and nothing here changes app
code. One writer: the harness owner on branch `engine-next-harness`.
Prototype authors read this branch and work on their own branches.

**Stopped 2026-12-10.** Read `STATUS.md` first: what is built, the dev
results, what was ruled but not written, and how to resume.

Status: interface v1, the stub, the baseline port (proven identical to the
Swift engine, `parity/README.md`), the engine host, the user model, the
floors and ceilings, and the answer and time rules (PREREGISTRATION.md
section 7), the runner with its leaderboard and scaling catalogues, and
the learning metrics (lives, section 8) are in. Read VALIDITY.md before
trusting a number.

Run (from this folder):

    python -I -B run.py --truth <truth dir> --tier fast --engine mine=path/to/engine.py
    python -I -B run.py --lives --truth <truth dir> --tier fast --engine mine=path/to/engine.py

The first writes `summary.json` and `leaderboard.md` (first sessions,
section 2 to 5); the second writes `lives_summary.json` and `lives.md`
(learning, section 8). Output goes to a temp folder unless `--out` is given.

## Layout

| Path | What |
|---|---|
| `bench/interface.py` | **The engine interface.** Code against this file only. |
| `bench/match.py` | The match grammar engines use to describe options. |
| `bench/answerable.py` | Limits every question must meet (a breach fails the run). |
| `bench/costs.py` | Seconds per question kind. Fixed by the harness owner. |
| `bench/catalogue.py` | Tolerant catalogue loader. |
| `bench/diet.py` | The fixed diet filter (front stage, reuses the checker's pass logic). |
| `engines/stub.py` | The smallest engine that meets the interface. Copy it to start. |
| `engines/baseline/` | Python port of the current Swift engine (commit `ae06368`); the control arm. |
| `parity/` | Proof that the port matches Swift: 500/500 sessions, 4,096/4,096 diet sets. |
| `bench/engine_host.py` | Runs an engine in its own process; it sees only the engine view. |
| `bench/users.py`, `bench/population.py` | Simulated users (truth view only) and the user families. |
| `bench/protocol.py` | One session: questions, slate, refinement, time, exposure, gates. |
| `bench/agents.py` | Floors and ceilings that appear in every table. |
| `bench/stats.py` | Paired bootstrap that resamples personas (a persona and all its users go together), Holm, detectable gains. |
| `bench/freeze.py` | The freeze hash of an engine folder; `heldout/run_final.py` runs only frozen engines. |
| `bench/lives.py`, `bench/life_stats.py` | Lives: one persona over 100 sessions; learning metrics and H1/H2. |
| `bench/scaling.py` | Synthetic 1,000 and 2,500 dish catalogues for the step-time gate. |
| `bench/verdict.py` | The single coded verdict (section 4 and 8.6): first session, learning, better next engine. |
| `run.py` | The one command: every arm, paired seeds, sanity cards, leaderboard. |
| `size_study.py` | Picks the smallest users x worlds whose effective SD is within 5% of a larger run (amendment 9). |
| `truth/tools/` | Judge runs, method audit, repeat ratings (`repeat_truth.py`). |
| `VALIDITY.md` | What the simulation cannot tell you, and the real-people plan. |
| `data/catalogue/` | Snapshot of `Packages/WSIEKit/Catalogue`; source commit in `data/SOURCE.json`. |
| `heldout/` | **Off-limits to prototype authors.** Do not open, import or tune on it. |

Run everything with `python -I -B` (no site packages, no bytecode files).
Standard library plus numpy (already installed).

## Engine interface (v1)

An engine is a Python module with `make_engine(catalogue) -> Engine`.
A module that uses relative imports (`from .x import y`) loads as
`folder.module`, with the package bound to that exact folder; the folder
name must be a valid Python name and must not be one that Python, an
installed library or the bench already uses. Any other module loads on its
own.
`catalogue` is a `bench.catalogue.Catalogue`: dishes (dicts, sorted by id,
every catalogue field kept), questions bank, enums, ingredients, cuisine to
family map. The engine gets its own copy.

```
session = engine.start(context)        # Context: time, season, presets, allowed, history, seed, mode, user_state
step = session.step()                  # Ask | Recommendation | NoDishes
step = session.answer(Answer(qid, (option_id,)))      # rank: every option id, best first
step = session.recommend_now()         # "skip the rest"
r = session.refine(Refinement("lighter"))             # not_this, more_like, lighter, cheaper, less_spicy, warmer
session.feedback(HistoryEvent(dish_id, "impression", t))  # also accepted, rejected, saved, directions, confirmedEaten
blob = session.close()                 # optional bytes (<= 64 KiB), returned as context.user_state next session
```

- `context.allowed` is the set of dish ids that pass the diet filter for
  `context.presets`. Return only those. A returned dish outside it fails the run.
- `context.mode == "instant"`: the first step must be a Recommendation.
- `context.history` is this user's event log (oldest first), as the app would
  store it. Learning engines read it, or keep their own state in `user_state`.
- A Recommendation is one primary `Pick(dish_id, reason)` and up to three
  distinct alternatives. Fewer is allowed (the shipping engine sometimes
  shows fewer: it skips dishes in the primary's family or too like a dish
  already on the slate), but each missing
  alternative is a lost chance at any-success.
- Determinism: same context and answers, same steps. Seed from `context.seed`.
- **No state across users.** One user's sessions may not change what another
  user sees. The only state that lives past a session is the `user_state`
  blob you return from `close()`; the harness hands it back to the same
  user only. The host enforces this (amendment 8):
  - after `make_engine`, it takes a deep copy of the engine and of every
    module loaded from outside the Python install (your code and its data),
    and restores that copy before every session. Module globals, class
    attributes and mutable defaults all reset. So the engine and its
    modules must survive `copy.deepcopy`; a build that cannot be copied
    fails the run.
  - the engine may read files but not write, rename or delete them, or set
    environment variables. A write raises `PermissionError`.
  - the runner replays a sample of users in reverse order; a different
    trace disqualifies the arm.
- Final runs use only engines whose freeze hash is listed in
  `heldout/frozen_engines.json` (`python -I -B bench/freeze.py path/to/engine.py`
  prints yours). Any change to a file in your engine folder changes the
  hash, untracked files included. The final runner writes each frozen
  folder from its commit into a new, empty directory and runs it from
  there, and refuses to start while the harness folder has uncommitted
  changes.

### Questions are the engine's own

Engines may use the bank in `catalogue.questions` or make new questions,
including new kinds: `pair`, `ternary`, `multi`, `dish_pick` (pick between
dish pictures), `rank` (order 3-5 options), `free_choice` (one of up to 12).
Each option carries a **match expression** in the shared grammar
(`bench/match.py`), the same grammar as `questions.json` plus one leaf:

```
{"attr": "spice", "table": [0, .1, .5, .9, 1]}
{"in": "format", "values": ["noodles", "noodle_soup"], "hit": 1, "miss": 0}
{"mean"|"min"|"max": [expr, ...]}   {"not": expr}   {"const": v}
{"dishes": ["pho-bo"]}              # dish pictures (dish_pick: one dish an option, 2-4 a screen)
```

Options with role `either`, `not_sure`, `none` or `surprise` need no match.
`bench/answerable.py` states the limits (depth, leaves, values, pictures)
that stop an engine from asking questions no person could answer, such as
"is it one of these 200 dishes?". Every question an engine shows is written
to the result file for a human review of its labels.

## Protocol answers for prototypes (read before any comparison run)

**PREREGISTRATION.md section 7 and amendment 3** settle how any question is
answered, what counts as exposure, what time is charged, and the step-cost
gate. In short:
- Bank questions shown with bank options (all or a subset) get the
  persona's own tap from its judge. Any other question, and every
  `dish_pick`, gets a computed answer plus stated noise measured from the
  bank (`answer_noise.json`; flip 0.43 on the dev truth, with a 0.19
  sensitivity row). `dish_pick`: the best-graded shown dish if it is graded
  2 or more, else "none".
- A dish picked in a picture question counts only if it is on the final
  slate. Every session reports `distinct_shown` and `shown_in_questions`.
  Two floors, `floor:prior_eight_random` and `floor:prior_eight_top`, show
  eight dishes with no inference; beat them and `floor:prior_only` (zero
  questions), which sit in every table.
- Time: tap 1.2 s, 0.25 s a word for the prompt, every option and every
  dish name on every picture question and slate (refined slates too),
  0.6 s a bit to choose; fast and slow models bracket these
  (`bench/costs.py`).
- Step cost: p95 step time at most 10 times the baseline port's p95 on the
  same machine. The absolute phone budget applies to a later Swift port.
- Every dish shown, in a picture question or a slate, must be in
  `context.allowed`.

## Design choices (and doubts, for review)

1. **The diet filter is not an engine stage.** The harness computes
   `allowed` with the catalogue checker's own `statuses`/`passes`; a second
   oracle, written without that code, checks every returned dish. Drafts
   are filtered as if approved (the whole snapshot is draft).
2. **Breaking circularity** (the current sim derives truth from the same
   hand-set attributes the engine reads). Planned, in order of strength:
   (a) persona files whose acceptable dishes were written from dish names
   and blurbs only, by an author who never saw attribute values;
   (b) an attribute view derived from ingredients, format and course, not
   from `attr`, used by some user families as their perception;
   (c) per-user perception noise on attributes and on ingredient options.
   What still needs outside help: real people's acceptable sets and answer
   times (VALIDITY.md).
3. **Acceptable is defined by the user model**, never by the engine, and is
   never passed to the engine.
4. **Held out:** a third of the personas per kind (24 of 74; the split rule
   is in `truth/README.md`), their grades, and the world seed. They live in a
   private folder outside the repo, read only by `heldout/run_final.py`
   (lead and harness owner). Dev runs use `truth/` and the dev seed.
5. **Statistics:** paired seeds across engines, bootstrap intervals that
   resample personas, Holm correction across the metric family, and
   variance from user-model parameters reported apart from sampling noise.
   Every board prints the gain the test set could detect (23 personas for
   first sessions, 18 for lives); a smaller gain reads "not detected".

Open doubts: the time costs beyond the spec's three; whether "in
ingredients" options can be limited by rule rather than by review.
