# Status: work stopped 2026-12-10

The owner stopped the next-engine exploration on 2026-12-10, at a point
where the work could pause cleanly. This file records where the harness
stands and how to resume.

**Read this first:**

- **The test split was never opened.** No final run (`heldout/run_final.py`)
  has started, and no figure in this file or on this branch comes from the
  test personas.
- **No prototype went into the app.** All work is under `research/` on the
  `engine-next-harness` branch and its prototype branches. Nothing merged
  into `main`, `engine` or any app branch.
- **Nothing here is a result about the shipping engine.** The figures below
  are dev-set directions from small runs, on simulated users graded by
  language-model judges, with no human audit (VALIDITY.md, weak point 2).
  They do not show that any prototype is better or worse than the engine
  in the app.

## 1. What is built and tested

| Part | State |
|---|---|
| Bench: one-shot users, lives (100 sessions), sanity cards, guardrails G1-G5, gates | built; used on dev |
| Python port of the baseline engine | built; parity tests pass (`parity/`) |
| Truth: 74 personas, two judges, dev/test split (50/24; 49/23 in use) | frozen (amendments 4-6) |
| Persona-cluster bootstrap and detectable gain | built (amendment 7) |
| Engine host: no state across users, no file writes, reverse-order replay | built (amendment 8) |
| Freeze of the four prototypes by folder hash | built (`heldout/frozen_engines.json`) |
| Transcript audit of the prototype writers | run; none named the private folder |
| Coded verdict (`bench/verdict.py`) | built; checked on dev summaries |
| Final runner: fresh checkout per frozen commit, refuses a dirty folder | built (`heldout/run_final.py`); never run |
| Size study (`size_study.py`) | built; never finished a run (section 4) |

Tests: `.venv/Scripts/python -I -B -m unittest discover -s tests` from this
folder; 110 tests, all passing on 2026-12-10.

## 2. Dev results (fast tier, a direction only)

Both runs used the dev truth and the dev seed, on the prototypes' frozen
commits. A small run (20 users a family, 1 world, `flip`) gave the same
per-user columns from clean checkouts and from the writers' folders. At
the fast tier there is no verdict and no guardrail ruling (PREREGISTRATION
section 6 and 8.6).

### 2a. First session (300 users a family, 3 worlds, time model middle, noise `flip`)

Success = a dish accepted from the first slate. Differences are paired
against the baseline; 95% CIs resample personas. "Detects" is the gain the
23 test personas could detect at that arm's effective SD.

| Arm | Success [95% CI] | vs baseline [95% CI] | Effective SD | Detects at 23 |
|---|---|---|---|---|
| baseline | 0.565 [0.512, 0.620] | - | - | - |
| personal | 0.564 [0.512, 0.618] | -0.001 [-0.009, +0.007] | 0.03 | 1.8 pts |
| policy | 0.560 [0.503, 0.619] | -0.005 [-0.041, +0.029] | 0.13 | 8.1 pts |
| bayes | 0.502 [0.451, 0.553] | -0.063 [-0.100, -0.025] | 0.13 | 8.6 pts |
| embed | 0.481 [0.430, 0.533] | -0.084 [-0.119, -0.051] | 0.12 | 7.8 pts |
| ceiling:clairvoyant | 0.954 [0.927, 0.973] | +0.389 [+0.339, +0.438] | 0.18 | - |
| floor:popularity | 0.341 [0.279, 0.411] | -0.224 [-0.286, -0.163] | 0.22 | - |

Guardrails at this size (a direction only): personal fails G3 (instant,
-0.019) and G5 (fairness, -0.017) and passes the rest; policy, bayes and
embed fail G2-G5. Two sanity cards were "not detected" (random vs
popularity; permuted attributes), so this run could not have given a
"better" verdict anyway.

### 2b. Learning (10 lives a family, 3 worlds, 100 sessions, memoryless truth, `flip`)

Guided slate hit, difference to the baseline on the same lives [95% CI]:

| Arm | 1-5 | 6-10 | 11-20 | 21-50 | 51+ |
|---|---|---|---|---|---|
| personal | +0.052 [+0.025, +0.080] | +0.177 [+0.120, +0.239] | +0.196 [+0.131, +0.267] | +0.222 [+0.167, +0.279] | +0.295 [+0.235, +0.361] |
| policy | +0.068 [-0.003, +0.146] | +0.096 [+0.027, +0.165] | +0.083 [+0.027, +0.143] | +0.065 [+0.026, +0.109] | +0.066 [+0.021, +0.115] |
| embed | +0.016 [-0.043, +0.078] | +0.095 [+0.030, +0.160] | +0.085 [+0.022, +0.154] | +0.046 [+0.008, +0.088] | +0.038 [+0.002, +0.079] |
| bayes | -0.013 [-0.077, +0.058] | +0.015 [-0.046, +0.083] | +0.031 [-0.021, +0.083] | +0.014 [-0.019, +0.051] | +0.014 [-0.024, +0.055] |
| baseline#aa (A/A copy) | -0.014 [-0.065, +0.036] | -0.012 [-0.054, +0.031] | -0.009 [-0.046, +0.029] | +0.001 [-0.021, +0.023] | -0.002 [-0.014, +0.010] |

Late-bucket effective SDs (21-50 / 51+): personal 0.14 / 0.16, policy
0.11 / 0.12, embed 0.10 / 0.10, bayes 0.09 / 0.10; at 18 test personas
these detect about 6.7 to 11.4 points. Do-no-harm checks: personal passes
H1 and H2; policy passes H2 and fails H1; bayes and embed fail both. Guard
1 (beats the repeat-last floor late) passes for all four. Under
boredom-only truth (17 personas; no claim, a label only) no sign changed.

The no-taste row (the `unsteady` life family, sessions 1-5): personal is
about 1 point below the baseline (-0.0088). It stays a reported line under
every outcome.

The full tables, with instant hit and boredom-only truth, are what
`run.py` prints at the fast tier (section 6, step 1).

## 3. Size study: what was run

Ruling 2: pick the smallest users x worlds whose effective SD is within 5%
of a larger run's, the same size for every arm, before any test run. Two
large dev runs were started on 2026-12-10 and **stopped unfinished** by the
owner's decision; they wrote no units file and no figures.

| Run | Size | Done when stopped | Time taken (8 jobs) |
|---|---|---|---|
| one-shot, `flip`, time model middle | 300 users x 20 worlds | all bench arms; bayes (20 worlds); policy worlds 0-3 | bench arms 38 min; bayes 45 min |
| lives, memoryless truth, `flip` | 40 lives x 5 worlds | all bench arms; bayes worlds 0-3 | bench arms 19 min; bayes 4 worlds 52 min |

On those timings a full rerun takes about 3.5 to 4 hours (one-shot) and
about 5 hours (lives); the other prototypes' times are not measured at
these sizes. The first one-shot attempt at 600 x 10 was stopped early on
purpose: section 4 item 2 needs 20 worlds, so only users can shrink.

`run.py` still holds the old full tiers (`TIERS["full"]` 10,000 users x 20
worlds; `LIFE_TIERS["full"]` 150 lives x 10 worlds) and the planning SDs
(`PLANNING_SD` 0.08 and 0.21). The size study was to replace all three.

## 4. Ruled but not yet written as binding text

These rulings came from the coordinator. They are **not** in
PREREGISTRATION.md as amendment entries, so they bind nothing until written
and cleared by the eval reviewer.

**Amendment 9 (dated 2026-12-10, entry not written).** Parts already in
the text: section 4 item 4 rewritten (three time models x both noises x
pooled and six families; the seventh family and the second view dropped),
reading (a) in section 4, 8.4 and 8.6, the coded verdict, VALIDITY 5c.
Still to write:

- the measured effective SDs (section 2 above), in place of `PLANNING_SD`;
- both detectable figures (all units and persona rows only) and the rule
  that the larger is used;
- the chosen sizes and the section 6 table, and the 8.6 tier and cost
  text;
- attribute_target clustered per profile across worlds (the coordinator
  confirmed this reading of ruling 8);
- the loader change (`bench/engine_host.py`: package mode only for entries
  with relative imports);
- `run_final.py`: clean checkout per frozen commit and refusal of a dirty
  harness folder.

**Amendment 10, the "learning upgrade" claim (ruled; code done, entry not
written).** The coordinator's ruling, summarised:

- "Better next engine" does not change: section 4 superiority AND the 8.6
  learning claim.
- A second, separately named claim, **learning upgrade**: first-session
  non-inferiority AND the 8.6 learning claim. Its text must say it is
  weaker than "better next engine", that it was added after dev results
  were seen, and why: on dev the prototype with the clearest learning gain
  (personal) was flat on first sessions (-0.1 points).
- Margin -2.0 points (G3's line), one margin for every arm. Item 2 becomes
  17 of 20 worlds above -2.0 points; item 4's cells read "above -2.0
  points"; item 3 (guardrails and gates) is unchanged.
- The non-inferiority tests form their own Holm family, so the
  preregistered superiority tests are untouched (cost: familywise error
  across both families up to 0.10).
- VALIDITY must state the dev trigger figures; that the switch was not
  blind; that any margin of 1 point or more passes personal on dev; and
  the power line (about 0.89 for personal, under 0.10 for the others, at
  23 personas, to be recomputed with the final SDs).
- The verdict reports three outcomes per prototype: better next engine,
  learning upgrade, neither. The no-taste cost stays a reported line.
- It is its own dated amendment, flagged for the reviewer's third pass. If
  the reviewer rejects it, it is dropped, not argued.

`bench/verdict.py`, `run.py` (`NI_MARGIN`, the separate Holm loop) and
`tests/test_verdict.py` already implement this ruling.

## 5. Eval reviewer

- **Findings answered:** B1 (persona-cluster unit; amendment 7), B2 (no
  state across users) and B3 (freeze and writer audit; both amendment 8).
  The coordinator's rulings 1-12 that followed are applied on this branch.
- **Not reviewed:** commit fa1bff0 (coded verdict, clean-checkout final
  run, reading (a), VALIDITY 5c), this file, and amendments 9 and 10. The
  third pass never ran.
- **The reviewer has not cleared the harness for a test run.** Under the
  standing rule, the test split stays closed until it does.

## 6. Open owner decisions

1. **Test-set size.** At the measured SDs (section 2), 23 test personas
   detect first-session gains of about 2 to 9 points, and the 18 in the
   life pool detect late learning gains of about 7 to 11; a 4-point gain at
   SD 0.08 needs 39 personas. Expanding the test set is the owner's call.
2. **Second-vendor judge** on the same batches (VALIDITY weak point 1).
3. **Human label audit** of 300 pairs (VALIDITY weak point 2; until then
   every result is provisional) and the five-person test (VALIDITY 7).
4. **Amendment 10**, if the work resumes: the reviewer may reject it; it
   was added after dev results were seen.

## 7. To resume

Run Python as `.venv/Scripts/python -I -B` from this folder. Engines come
from clean checkouts of the commits in `heldout/frozen_engines.json`
(`$BAYES`, `$POLICY`, `$PERSONAL`, `$EMBED` below are the entry files in
those checkouts; `$OUT` is any folder outside the repo).

1. Rerun the size study's two dev runs (about 9 hours together):

       run.py --truth truth --users 300 --worlds 20 --noise flip --no-scaling --jobs 8 \
         --engine bayes=$BAYES --engine policy=$POLICY --engine personal=$PERSONAL --engine embed=$EMBED \
         --units $OUT/size-oneshot.pkl.gz --out $OUT/size-oneshot
       run.py --lives --truth truth --life-count 40 --worlds 5 --noise flip --no-boredom --jobs 8 \
         (same --engine flags) --units $OUT/size-lives.pkl.gz --out $OUT/size-lives

2. Pick the sizes:

       size_study.py $OUT/size-oneshot.pkl.gz --sizes 50x20,100x20,150x20,200x20,250x20
       size_study.py $OUT/size-lives.pkl.gz --sizes 10x3,10x5,20x3,20x5,30x3,30x5,40x3

   If no lives size is within 5%, report the figures and the options with
   their costs to the coordinator; do not pick a weaker rule.
3. Set `TIERS["full"]`, `LIFE_TIERS["full"]` and `PLANNING_SD` to the
   chosen sizes and measured SDs; recompute the non-inferiority power line.
4. Write the amendment 9 and 10 entries (section 4), the section 6 table,
   the 8.6 size and cost text, and the VALIDITY disclosures for both.
5. A non-author `/simplify` pass, the full suite, then commit and push
   `engine-next-harness` (no PR; nothing into `main`).
6. The eval reviewer's third pass. Apply its findings; drop amendment 10
   if it is rejected.
7. Only after the reviewer clears everything: `heldout/run_final.py` (the
   lead and the harness owner only; one run and two restarts).
