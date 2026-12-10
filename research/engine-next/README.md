# engine-next test bench

Research only. Nothing here ships in the app, and nothing here changes app
code. One writer: the harness owner on branch `engine-next-harness`.
Prototype authors read this branch and work on their own branches.

Status: **interface v1 and a stub are final enough to code against.** The
baseline port, user families, metrics and runner land in later commits on
this branch; this file lists what is done.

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
| `data/catalogue/` | Snapshot of `Packages/WSIEKit/Catalogue`; source commit in `data/SOURCE.json`. |
| `heldout/` | **Off-limits to prototype authors.** Do not open, import or tune on it. |

Run everything with `python -I -B` (no site packages, no bytecode files).
Standard library plus numpy (already installed).

## Engine interface (v1)

An engine is a Python module with `make_engine(catalogue) -> Engine`.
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
- A Recommendation is one primary `Pick(dish_id, reason)` and three
  alternatives (fewer only when fewer dishes are allowed).
- Determinism: same context and answers, same steps. Seed from `context.seed`.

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
{"dishes": ["pho-bo"]}              # dish pictures (1-4 per option, 8 per screen)
```

Options with role `either`, `not_sure`, `none` or `surprise` need no match.
The simulated users answer any valid question from the match expressions,
read through **their own** view of each dish (see "Simulated users"); they
never see engine state. `bench/answerable.py` states the limits (depth,
leaves, values, pictures) that stop an engine from asking questions no
person could answer, such as "is it one of these 200 dishes?". Every
question an engine shows is written to the result file for a human review
of its labels.

Time per question is fixed in `bench/costs.py`: pair 2.0 s, ternary 2.5 s,
multi 2.0 + 0.5 per option, dish_pick 1.0 + 0.8 per dish, rank 1.0 + 1.5
per item, free_choice 2.0 + 0.4 per item, refinement 1.5 s. The first
three are the spec's; the others are stated assumptions.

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
4. **Held-out user parameters and seeds** live in `heldout/`, read only by
   `heldout/run_final.py` (lead and harness owner).
5. **Statistics:** paired seeds across engines, bootstrap intervals,
   Holm correction across the metric family, and variance from user-model
   parameters reported apart from sampling noise.

Open doubts: the time costs beyond the spec's three; whether "in
ingredients" options can be limited by rule rather than by review.
