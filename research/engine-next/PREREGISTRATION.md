# Preregistration: engine-next verdict

This file fixes how the four engine-next prototypes are judged against the
current engine. It was committed before any prototype result existed. A change
after that needs a dated entry in "Amendments" (at the end) that says what
the author had seen when making it. Git history is the timestamp.

Owner: harness owner. Nothing here changes because a result came out a
certain way.

## 1. What is compared

- Arms: the baseline (Python port of the current engine, `engines/baseline`)
  and four prototypes, frozen by commit hash.
- Comparisons: each prototype against the baseline (4 comparisons). The
  prototypes are not ranked against each other for the verdict; the
  leaderboard shows their order as description only.
- The diet filter (`bench/diet.py`) is a fixed front stage for every arm. A
  shown dish outside `context.allowed`, or one the independent safety oracle
  (`bench/safety_oracle.py`) refuses, disqualifies the run. It is never a
  score term.

## 2. Primary metric

**Slate success within patience.** In one guided session a simulated user
answers questions until the engine shows a slate (the primary pick and up to
three alternatives) or the user's patience runs out. Patience is in seconds of
question time, under the harness time model (`bench/costs.py`).
- When patience runs out, the user presses "show me now" with the world's
  skip probability and sees the slate; otherwise the user abandons, and the
  session fails.
- On the slate, the user takes each dish in order (primary first). Each dish is
  accepted with a probability set by the user's 0-3 grade for it (world
  parameters accept1..accept3; grade 0 is never accepted). The draw is keyed
  by (world, user, dish), so two arms that show the same dish to the same
  user get the same draw.
- Success = a dish accepted on the first slate.

Refinements, instant mode and learning are guardrails or descriptive
metrics (section 3), not part of the primary metric.

Each user counts once (unit = user-session). The pooled estimate weights the
six families equally.

## 3. Guardrails (non-inferiority, one-sided, alpha 0.05, Holm over the 4 comparisons)

A prototype that fails any guardrail gets no "better" verdict, whatever
its primary result.

| Guardrail | Measure | Margin (prototype minus baseline must be above) | Why this margin |
|---|---|---|---|
| G1 time | mean question seconds to the slate | +3.0 s (worse allowed by at most 3 s) | about one extra short question under the middle time model |
| G2 serious miss | share of sessions where every shown dish is grade 0 while an allowed dish of grade 2 or more exists | +1.0 point | a dead slate is the failure people remember |
| G3 instant | instant-mode success (first instant slate) | -2.0 points | instant mode must not be traded away |
| G4 refinement | share of failed first slates rescued by one refinement | -3.0 points | refinements are a lesser path; looser margin |
| G5 fairness | lowest per-cuisine success (cuisines with 30 or more target users) | -5.0 points | coarse; cuisine groups are small |

Gates (pass or fail, no test):
- zero diet violations;
- every question answerable (`bench/answerable.py`);
- determinism (the same seed gives the same trace);
- step latency: p95 of one engine step, on the reference desktop, at most
  1.5 ms at 419 dishes and 5 ms at 2,500 dishes. This assumes a phone core
  runs about 3 times slower than the reference desktop, so 1.5 ms here is
  about 5 ms on a phone. Owner: harness owner. Removal condition: replace the
  factor with a measured step time on a phone (VALIDITY.md);
- per-user state within 64 KiB.

## 4. The verdict

A prototype is **better than the baseline** only if all of these hold:

1. On the primary metric, the paired difference against the baseline is
   positive, and its Holm-adjusted one-sided p-value over the 4 comparisons
   is below 0.05. Paired bootstrap over users, 2,000 resamples, 10,000 users
   per family.
2. It wins (has a positive point difference) in at least 17 of 20 worlds.
   Worlds are drawn from the ranges in `bench/users.py` (WORLD_RANGES) with
   the verdict seed. The report gives the between-world SD of the difference
   apart from the sampling SE.
3. Every guardrail in section 3 passes, and every gate passes.
4. The result holds under all three time models (fast, middle, slow), on
   every family including the seventh family written after the freeze, and
   on both truth views (the second truth view is also written after the
   freeze). "Holds" means a positive point difference in each cell. A
   result that holds in some cells and not others is reported as "depends
   on X", not as a win.
5. The held-out test set agrees. It is generated after the freeze from a seed
   derived from the frozen commit hashes (`heldout/README.md`), and run at
   most three times, each run logged.

No quality winner is declared from the synthetic catalogues (1,000 and 2,500
dishes). Those runs measure latency and memory only.

Results before the human label audit (VALIDITY.md: 300 pairs, kappa of
0.6 or more) are **provisional**.

## 5. Floors and ceiling (in every run)

These arms run beside the prototypes in every run:
- random;
- popularity (the catalogue prior, no questions);
- prior-only (the baseline with no questions);
- random questions (the baseline asking bank questions in random order);
- the baseline;
- oracle-Bayes (knows the family's persona set; a privileged arm);
- clairvoyant (shows the user's four best allowed dishes).

A run is valid only if these hold:
- random < popularity <= baseline < clairvoyant on the primary metric;
- the attribute-permuted baseline scores below the baseline;
- each deliberately broken engine ranks below the baseline.

If any of these fails, the bench is wrong, and no prototype result from that
run is read.

## 6. Tiers

| Tier | Users | Worlds | Time | Can conclude | Cannot conclude |
|---|---|---|---|---|---|
| fast | 300 per family | 3 | minutes | gates, sanity cards, a crude direction | any verdict, any guardrail |
| full | 10,000 per family | 20 | hours | the verdict in section 4, on dev personas | anything about held-out personas until the test run |

## L. Label set (frozen before the remaining judge runs)

The judge view comes from a panel of language-model judges. They grade
personas (the dev and test sets together, 74 personas, 19 batches of 4)
without the catalogue's attributes.

- **Judges.** opus and sonnet grade all 19 batches. haiku gets one rerun of
  the control batch (00) under the method ban below. If that rerun fails the
  method audit, haiku is dropped and the panel is opus and sonnet only. If it
  passes, haiku grades the 6 third-vote batches only.
- **Third-vote rule.** The 6 batches with the lowest opus–sonnet quadratic
  weighted kappa, ties broken by the lower batch number. A batch with a
  dropped run counts as the least agreed. Code: `third_vote_batches` in
  `truth/tools/judge_runs.py`. The report gives per-batch kappa for all 19.
- **Prompt.** `truth/tools/judge_prompt.md`. Each judge works in its own
  empty folder that holds only a copy of its run file.
- **Method audit.** `truth/tools/audit_judge.py` reads the judge agent's
  tool-call log. A run fails if:
  - it names any path outside its folder;
  - it uses a search or listing tool outside its folder;
  - any script that writes grades also reads dish names, aliases, cuisines,
    courses or blurbs, or matches text.

  A failed run is rerun once, then dropped and counted in the report.
- **Self-consistency.** Each run shows 21 dishes (5%) twice. The second
  showing uses an alias as its name. Only these aliased repeats count.
  - Floor: quadratic weighted kappa of 0.6 or more.
  - When fewer than 5 repeat pairs are non-zero, the floor is exact
    agreement of 0.9 or more instead.

  A run below the floor is rerun once, then dropped.
- **Controls** (batch 00; definitions in `_expected`, `truth/tools/judge_runs.py`):
  - c01 vegan:
    - clear yes = mains that the strict vegan filter allows;
    - clear no = dishes whose proteins include any animal protein.
  - c02 breakfast:
    - clear yes = non-drinks with a breakfast slot weight of 0.7 or more;
    - clear no = a breakfast slot weight of 0.1 or less.
  - c03 soup:
    - clear yes = soup or noodle-soup formats with a temperature of 3 or more;
    - clear no = handheld, salad, bread, pastry, shareable or drink formats, or desserts.
  - c04 dessert:
    - clear yes = dessert course;
    - clear no = main course.

  Two scores, each with a floor:

  | Score | Definition | Floor |
  |---|---|---|
  | Precision | 1 − (share of grade-2-or-higher dishes that are in clear no) | 0.95 |
  | Recall | share of clear yes graded 1 or more | 0.5 |

  A judge whose control run fails is not used.
- **Disagreement stays.** Grades are kept per judge. A simulated user draws one
  judge per dish, so disagreement between judges becomes noise in the user,
  not an average.
- All judges are one vendor's models. A second-vendor judge and a human audit
  of 300 pairs are open items for the owner (VALIDITY.md).

## Amendments

- 2026-12-10, control check. The first control definitions compared judges
  with the catalogue's strict diet filter (as "expected") and counted drinks
  and plain duplicates. The author changed them after seeing the sonnet and
  opus control outputs, which failed those definitions while grading sanely:
  - they rated ghee-free Indian vegetable dishes as vegan;
  - they did not rate cold brew as a vegan dinner.

  The definitions in section L replace them, with a stricter precision floor
  (0.95 instead of 0.8). The haiku control output was a keyword script; it is
  rejected on method, whatever its scores.
- 2026-12-10, hidden repeats (amendment 2). Seen first: batch 01 (opus and
  sonnet) and the haiku control rerun. All three scored self-consistency
  kappa 1.0 on aliased repeats. Two of the judges said they had found each
  twin by its identical blurb and copied its grade. The prompt also told them
  that some items appear twice. So an aliased repeat with its blurb measures
  memory, not judgement. From batch 02 on:
  - the second showing has the alias as its name, no other aliases, and no
    blurb;
  - the prompt no longer mentions repeats; it says that some items have no
    blurb.

  The self-consistency of batch 01 and of the control runs is reported as
  "not informative". The floors are unchanged. The haiku control rerun passed
  the method audit and the controls, so haiku stays as the third-vote judge.
