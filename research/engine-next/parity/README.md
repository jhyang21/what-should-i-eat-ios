# Parity: the Python baseline against the Swift engine

`engines/baseline` is a Python port of the Swift DishEngine and the control
arm of the engine-next comparison. This folder proves that the port does what
the Swift engine does. It holds two checks:

1. **Sessions.** The Swift engine runs 500 seeded sessions. The Python port
   replays each one with the same context and the same answers, skips and
   refinements. Every step must match: question id, option ids, the whole slate
   (primary and alternatives, each with reason, contrast and wildcard flag),
   and every `noDishes` and `noImprovement`. The prior and the slot fit are
   checked too, through a hash of their exact bits.
2. **Diet.** The Swift hard filter's allowed set for all 4,096 combinations of
   the 12 presets, with opt-in off and on. It is compared with the harness
   filter `bench/diet.py` on both halves, and with `bench/safety_oracle.py` on
   the opt-in-off half (the oracle has no opt-in switch).

## Source engine: ae06368

The port, and the untracked Swift copy it is checked against, follow engine
branch commit **`ae06368`** ("Learning by feature group, reasons without
repeats, sim --config"). Apart from the two local changes listed under
"Rebuild and rerun" and the dump tool's own `Sources/wsie-parity/` folder,
every file in the copy's `Package.swift` and `Sources/` matches that commit,
checked by git blob hash.

## Results

| Check | Identical |
|---|---|
| Sessions (seed 20261210) | **500 / 500**: plain 150, history 100, refine 100, presets 50, instant 50, skip 50 |
| Diet: `diet.allowed_ids`, opt-in off | **4,096 / 4,096** |
| Diet: `diet.allowed_ids`, opt-in on | **4,096 / 4,096** |
| Diet: `SafetyOracle.allowed_set`, opt-in off | **4,096 / 4,096** |

The session check compares these steps:

- 500 starts;
- 1,940 answers that led to a question and 400 that led to a slate;
- 100 "recommend now" taps;
- 228 refinements that gave a slate and 95 that gave `noImprovement`.

The 500 prior hashes and the 500 slot-fit hashes all match. Details are in
`results/sessions_summary.json` and `results/diet_summary.json`.

The session check can fail. On the first 40 sessions, a slightly changed
setting gives these mismatches:

| Setting | Changed to | Sessions that differ |
|---|---|---|
| `alpha` | + 1e-7 | 40 of 40 (all at the prior hash) |
| `lambdaShown` | 0.51 (from 0.5) | 15 of 40 |
| `mmrLambda` | 0.69 (from 0.7) | 3 of 40 (only the alternatives change) |
| `impressionWeight` | 0.11 (from 0.1) | 17 of 40 |
| `personalGroupWeights.cuisine` | 0.41 (from 0.4) | 17 of 40 |

### History: the earlier run at 2ca6dd7

The first parity run used a Swift copy taken from engine commit `2ca6dd7`.
Sessions matched 500 of 500 there too, but 64 of the 4,096 diet sets differed
on each comparison:

- **Which dishes:** six dishes passed `kosher` in both Python filters but failed
  it in Swift: `karaage`, `orange-chicken`, `pastel`, `popcorn-chicken`, `turon`
  and `vegetable-spring-rolls`.
- **Why they failed:** each failed on an `excludesTogether` pair in which one
  class, or both, was only a `crossContact` class. At `2ca6dd7` a pair failed
  when cross contact touched it.
- **What fixed it:** engine commit `30f6f10` (spec `0fdeb90`) made cross
  contact count as absent in pairs too, under a non-allergy rule. That is the
  rule `bench/diet.py`, `bench/safety_oracle.py` and the dishes' authored
  `claims` already followed.

At `ae06368` every set matches. Neither Python file was edited.

Between the two commits, three changes alter engine output:

- `personal(d)` averages θ̂ within each feature group, then takes a weighted
  mean of the group means (cuisine 0.4, format 0.2, protein 0.15, attr 0.25).
- Impressions weigh 0.1 in the θ̂ denominators.
- A reason never cites the same phrase twice (case-blind); the next answer
  takes the slot.

These changes altered 215 of the 500 sessions in the dump. The new port
fails 211 of the old dump's sessions. The other 4 changed only because
their diet allowed set changed, which the replay takes from the dump. Nothing
else between the two commits changes engine output: `Restrictions.swift`
changes only the notices, `Lint.swift` only lint, and the `wsie-sim` files
only the sim.

## Rebuild and rerun

The Swift side runs from the untracked Swift copy of the package (see
`research/engine-next/BASELINE.md`). Two local changes to that copy:

- `Sources/DishCatalogue/Catalogue.swift` line 39, the lint guard, is
  removed, because the engine-branch linter rejects some snapshot dishes
  (18 at `2ca6dd7`; not recounted at `ae06368`). The
  line now reads `// local harness build: lint guard removed (see
  research/engine-next/BASELINE.md)`.
- `Package.swift` gains the dump tool:

  ```swift
  .executable(name: "wsie-parity", targets: ["wsie-parity"]),
  // ...
  .executableTarget(name: "wsie-parity", dependencies: ["DishCatalogue", "DishEngine"]),
  ```

The tool's sources are in `swift/`, byte for byte what was built. Copy them
to `Sources/wsie-parity/` in the Swift copy, then, from its
`Packages/WSIEKit` folder on Windows:

```
..\..\scripts\swiftw.cmd build -c release --product wsie-parity
```

Run the tool with the Swift runtime on `PATH`. CAT is
`research/engine-next/data/catalogue` in this repo:

```
wsie-parity sessions --catalogue CAT --dishes CAT/dishes --out sessions.jsonl --seed 20261210 --count 500
wsie-parity diet     --catalogue CAT --dishes CAT/dishes --out diet.jsonl
```

Both load the catalogue as `wsie-sim --as-approved` does, so every dish
counts as approved. The dumps are about 2 MB and 5 MB; keep them out of git.
Then, from `research/engine-next`:

```
python -I -B parity/replay_sessions.py sessions.jsonl --summary parity/results/sessions_summary.json --sample parity/results/sample_sessions.jsonl
python -I -B parity/check_diet.py diet.jsonl --summary parity/results/diet_summary.json
python -I -B tests/test_baseline.py
```

Each check takes about a minute. `replay_sessions.py` exits 0 when at least
99.5% of sessions match and the catalogue header matches. `check_diet.py`
exits 0 only when every set matches.

To move the baseline to a newer engine commit:

1. Diff the engine sources against `ae06368`.
2. Port every change that alters engine output.
3. Refresh the Swift copy, keeping the two local changes, and rebuild.
4. Rerun all three commands.
5. Update the commit named here and in `engines/baseline/__init__.py`.

## How the dump makes sessions

`Dumper.swift` draws each session from `derive(seed, n)`:

- **Category** from `n % 10`: plain (0–2), presets (3), history (4–5),
  instant (6), refine (7–8), skip (9).
- **Time.** A day in the year from day 20454 (2026-01-01), a minute and a
  second. The offset from UTC is one of 0, −5 h, −8 h, +1 h, +9 h and
  +5:30. The hemisphere is south 15% of the time.
- **Presets.** One to three distinct presets, with opt-in 30% of the time.
- **History.** One to 40 events, or 1,100 for sessions 14 and 255, which
  tests the 1,000-event cap. Ages run from up to an hour in the future to
  400 days back. About 2% of events name a dish that does not exist. Half the
  sessions also get a favourite (two or three meals 31 to 91 days ago), and
  half get one to four impressions from the last 23 hours.
- **Weather and opener.** A temperature 25% of the time and a previous
  opener 30% of the time.
- **Answers.** 70% of sessions answer as `ParityUser`, a copy of the sim
  user, aiming at a dish drawn from the prior. The rest pick options at
  random. Skip sessions tap "recommend now" after zero to two answers.
- **Refinements.** One to four, of every kind. A quarter of them name an
  alternative's dish.

Times are whole seconds. Swift `Date` stores seconds since 2001 as a
`Double`, so a fraction would not survive the round trip to Unix time.

The context record carries the Swift allowed set as a bit string over the
sorted dish ids. The replay passes that set as `context.allowed`, so the
session check tests the engine alone. The diet check tests the filter.

## Files

- `swift/`: the dump tool (`main.swift`, `Dumper.swift`, `ParityUser.swift`,
  `Json.swift`).
- `replay_sessions.py`: the session check.
- `check_diet.py`: the diet check.
- `results/sessions_summary.json`, `results/diet_summary.json`: the results
  above.
- `results/sample_sessions.jsonl`: six matching sessions, one per category,
  that `tests/test_baseline.py` replays.
