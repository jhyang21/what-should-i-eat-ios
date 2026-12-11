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
- step cost (amendment 3): the p95 of one engine step, divided by the
  baseline port's p95 measured on the same machine in the same run, is at
  most 10 at 419 dishes and at most 10 at 2,500 dishes. The report also
  gives the absolute p95 in ms. The absolute gate (1.5 ms at 419 dishes and
  5 ms at 2,500 dishes on the reference desktop, about 5 ms on a phone at a
  3x slower core) applies to a Swift port of the winner, not to Python
  prototypes. Owner: harness owner. Removal condition: a measured phone step
  time for the Swift engine replaces the 3x factor (VALIDITY.md);
- per-user state within 64 KiB.

## 4. The verdict

A prototype is **better than the baseline** only if all of these hold:

1. On the primary metric, the paired difference against the baseline is
   positive, and its Holm-adjusted one-sided p-value over the 4 comparisons
   is below 0.05. Paired bootstrap over personas (amendment 7: every user
   of a persona, in every family, is drawn together; a user with no persona
   is its own unit), 2,000 resamples, the full tier's users per family
   (section 6; amendment 9). A gain below the detectable gain at the test
   set's 23 personas (amendment 7; the larger of its two figures, amendment
   9) is reported as "not detected", never as "no gain".
2. It wins (has a positive point difference) in at least 17 of 20 worlds.
   Worlds are drawn from the ranges in `bench/users.py` (WORLD_RANGES) with
   the verdict seed. The report gives the between-world SD of the difference
   apart from the sampling SE.
3. Every guardrail in section 3 passes, and every gate passes.
4. The result holds under all three time models (fast, middle, slow), at
   both answer-noise rates (`flip` and `flip_low`), pooled and on each of
   the six families. "Holds" means a positive point difference in each of
   those cells. A result that holds in some cells and not others is
   reported as "depends on X", not as a win. Items 1 to 3 are read in one
   cell: the middle time model at `flip`. (Amended 2026-12-10, amendment 9:
   the seventh family and the second truth view, both to be written after
   the freeze, were dropped; VALIDITY.md section 5c states what that
   leaves untested.)
5. The held-out test set agrees. It runs with a random seed kept in the
   private folder (amendment 5 replaced the seed derived from commit hashes;
   `heldout/README.md`), and at most three times, each run logged.

The verdict is computed by code, `bench/verdict.py`, and by nothing else;
`heldout/run_final.py` writes it beside the test runs. Its answers are
"better", "depends on X", "not better" and "no verdict".

**The better next engine.** A prototype is the better next engine only if
it is "better" under this section **and** "learns better than the baseline"
under 8.6. Both are needed; neither alone is enough, and nothing else
counts. Each of the two is also reported on its own. Boredom-only truth
(8.4) carries no claim and no veto: it is neither a third condition nor a
way to excuse a failed one, and Guard 2 (8.6) is a label only.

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
- prior-eight random (amendment 3): eight dishes drawn from the baseline
  prior without replacement; four shown as a picture question with "none",
  then a slate of the picked dish and the other four;
- prior-eight top (amendment 3): the prior's top eight, shown the same way;
- the baseline;
- oracle-Bayes (knows the family's persona set; a privileged arm);
- clairvoyant (shows the user's four best allowed dishes).

A run is valid only if these hold:
- random < popularity <= baseline < clairvoyant on the primary metric;
- the attribute-permuted baseline scores below the baseline;
- each deliberately broken engine ranks below the baseline.

If any of these fails, the bench is wrong, and no prototype result from that
run is read.

Every table that reports a prototype also reports prior-only (the
zero-question floor) and the two prior-eight floors on the same users. A
prototype that does not beat prior-only has not shown that its questions
help; one that does not beat both prior-eight floors has not shown better
inference than showing more food. Both are stated beside the verdict, which
section 4 still decides against the baseline.

## 6. Tiers

| Tier | Users | Worlds | Time | Can conclude | Cannot conclude |
|---|---|---|---|---|---|
| fast | 300 per family | 3 | minutes | gates, sanity cards, a crude direction | any verdict, any guardrail |
| full | 10,000 per family | 20 | hours | the verdict in section 4, on dev personas | anything about held-out personas until the test run |

## 7. How users answer, and what time is charged (amendment 3)

These rules apply to every question any engine can pose, bank or not.

Answers, in order:
1. Users with the always-neutral trait tap the neutral option.
2. Misclick (world rate): a uniform real option.
3. Not sure (world rate): the neutral option, when there is one.
4. Table answer: if the question is a bank question shown with bank options
   (all or a subset; same ids, roles and matches) and the persona's judge
   tapped an option that is on screen, the user taps it.
5. Otherwise the computed answer, then stated noise:
   - option questions: the option whose matched dishes the user grades
     highest on average (mean utility); neutral if no option stands out by
     the world's indifference share;
   - dish_pick (each option one dish picture, optional "none"): the
     highest-graded shown dish if its grade is at least 2 (acceptable),
     else "none". Ties go to a keyed draw per (user, dish). With no "none"
     option the user taps the best dish;
   - stated noise: with probability `flip` the tap is replaced: by the
     neutral option with probability `neutral_share` (if the tap was not
     already neutral and one exists), else by a uniform other real option;
   - rank: the user orders options by value; the top two swap with
     probability misclick + (1 - misclick) * flip.
6. `flip` and `neutral_share` are measured per truth set on the bank
   questions: the share of (judge, persona, bank question) where the judge's
   tap differs from the computed answer, and the neutral share of those
   (`truth/tools/calibrate_answers.py`, `answer_noise.json`). So an
   engine-made question is answered no more reliably, relative to the
   grades, than a bank question. On the dev truth (50 personas, after
   the split in amendment 5): flip 0.43, neutral share 0.42.
7. Sensitivity row: the same run with `flip_low`, the share of (persona,
   bank question) where two judges of one persona tap differently (0.19 on
   the dev truth). The judges' taps agree with each other more than with
   the grades, so `flip` may overstate noise for picture questions. A
   prototype's gain that relies on its own questions is reported as
   "depends on answer noise" unless it holds under both rates.

Slates. The user rejects a slate honestly: each shown dish is accepted
with the keyed draw for its grade (section 2), and the user rejects the
slate when no draw succeeds. A rejected first slate is a failure for the
primary metric whatever follows.

Exposure. A dish seen and picked in a picture question counts only if the
engine's final slate holds it and its acceptance draw succeeds. Each
session reports `distinct_shown` (distinct dishes shown in questions and on
all slates) and `shown_in_questions`; the leaderboard shows the mean per
engine beside the primary metric, so a gain from showing more food is
visible as such.

Time (`bench/costs.py`; middle model, with fast and slow in brackets):
- a question: tap 1.2 s (0.8, 2.0) + reading 0.25 s a word (0.18, 0.40) of
  the prompt and every option, where a dish option is read as its dish
  name + choosing 0.6 s a bit (0.3, 1.0) times log2(n + 1) over the n real
  options;
- a slate: reading every dish name and reason at the word rate + one
  choice over its dishes;
- a refinement: tap 1.2 s (0.8, 2.0) + reading the new slate as above.
Question time counts against patience; slate and refinement time are
reported (`seconds_total`), and enter the time-to-decision metric.

## 8. Learning: a second family of metrics (amendment 4)

The primary metric (section 2) scores one cold guided session per user, so
an engine that learns from history can at best tie on it. This section adds
a separate family of metrics for learning. It does not change the section 4
verdict, and section 4 does not decide it. It is fixed before the test set
is drawn and before any engine runs a life.

### 8.1 Lives

A life is one persona over `LIFE_SESSIONS` = 100 sessions with the same
truth, so the 51+ bucket holds 50 sessions (the claims under test are about
the long run). Run time allows it: see 8.6.
- Mode: each session is guided with probability 0.75 and instant otherwise
  (3 to 1), a keyed draw per (life, session). Assumption, owner: harness
  owner; removed when beta events (VALIDITY.md) give the real share.
- Gap: 1, 2 or 3 days between sessions (keyed, equal odds); the clock,
  weekday and month move with it; the time of day stays the persona's.
  Assumption, same owner and removal condition.
- History and `user_state` carry over, as the app would keep them.
- Every draw a user makes (answer noise, skip, refine, accept) is fresh each
  session: keyed by session number. Before this amendment the accept draw
  had no session key, so a long-lived user who took a dish once took it every
  later day; that gave repeat-first engines staples the truth never stated.
  Session 0 keeps its old keys, so no primary result moves.

### 8.2 Life families

Personas of kind craving, mood and open (dev truth for the dev runs).
1. **stable**: the persona's grades, unchanged.
2. **unexplained**: taste the catalogue fields do not explain. A keyed half
   of the dishes (per life) swap grades among themselves by a keyed
   permutation; the other half keep theirs. The grade spread is the
   persona's, but the fields predict at most half of it, so only history can
   find the rest. The half is an assumption (owner: harness owner; removed
   when the human audit in VALIDITY.md measures how much of real taste the
   fields explain).
3. **unsteady**: no stable taste. Each session is a fresh persona of the
   pool (keyed per life and session). Learning cannot help here; it can only
   do harm.
4. **shift**: the persona changes once, at a keyed session from 21 to 40,
   to another persona of the pool. Buckets are also reported by sessions
   since the shift.
5. **habit** and 6. **variety**: defined from the repeat truth (8.3), not
   from any engine's assumptions. Not tested: too few personas (amendment
   6). Habit is empty, as staples and routines did not pass the agreement
   floor; variety has 2 dev and 0 test personas, under the minimum of 8.
   Neither family runs, and no claim about habit or variety can be made.

### 8.3 Repeat behaviour comes from persona truth

The bench assumes no staples, routines or boredom of its own. Without
repeat truth the acceptance draw is memoryless (a fresh draw each session
from the grade). With it, each persona gets, from opus and sonnet
separately (same panel rules and method audit as section L; prompt in
`truth/tools/repeat_prompt.md`, written before the runs):
- staples: up to 5 dishes from the persona's own grade 2+ list that it
  would take at least once a week when offered;
- routines: up to 2 (weekday, dish) pairs it keeps, or none;
- repeat tolerance: for a liked dish that is not a staple, eaten D days ago
  (D = 1, 3, 7, 14), would it take it again: no, probably not, probably,
  yes (0, 1/3, 2/3, 1).

Pooling: a staple or routine counts only when both judges name it;
tolerance is the mean of the two. Agreement is reported per persona as the
Jaccard index of the two judges' staple sets and of their routine sets
(when neither judge names one there is no index: it counts neither as
agreement nor as low agreement, amendment 6), and as the share of personas
whose tolerances are within one step at every D. Set floor (amendment 6):
a part (staples, routines) whose mean index, over the personas where at
least one judge named one, is below 1/3 is emptied from every profile, in
dev and test alike; tolerance stays. On dev both parts fell below it
(staples 0.19 over 29 personas, routines 0.32 over 11), so the repeat truth
holds tolerance alone: it is **boredom only**. A persona with low agreement has no repeat
behaviour (memoryless, tolerance 1, no staples or routines, in neither
repeat family): staple Jaccard below 1/3, or routine Jaccard below 1/3, or
tolerances more than one step apart at any D. There is no third vote (the
haiku write route is blocked; VALIDITY.md). The prompt and the pooling code
(`truth/tools/repeat_truth.py`) are frozen by the hashes in the amendment
4 entry before the first rating run. The ratings are judge opinion about a
persona, not observed behaviour (VALIDITY.md).

Answers to questions do not change with boredom; only acceptance does (a
stated simplification). In a life, the accept chance of a dish is its grade's
chance times the tolerance for the time since this user last accepted it
(the largest D not above that time; 1 if never accepted or under D = 1;
staples always 1). A routine dish on its weekday is treated as grade 3.
Family membership, fixed from the ratings before any life runs: habit =
2 or more pooled staples or a pooled routine; variety = tolerance at
D = 7 of 1/3 or less. A family with fewer than 8 personas is reported as
too small and not tested.

### 8.4 Measures

Every learning result is measured under memoryless truth (no repeat file).
Beside it the report prints the same table under boredom-only truth (8.3,
amendment 6), with the number of personas that have a boredom curve (a
tolerance below 1 at some D): 17 of 37 in the dev life pool, 8 of 18 in
the test life pool. Boredom-only truth carries no claim and no veto: it
cannot make, block or replace the learning claim, and it is not part of
the better-next-engine rule (section 4). Its bias is stated: it can only punish repetition (no staples, no routines), so
it favours engines that rotate; and it rests on judge opinion, not observed
behaviour. Its one use is Guard 2 (8.6).

Per life family and pooled (families weighted equally), for every arm:
- slate hit (section 2's success) in guided sessions, by session bucket
  1-5, 6-10, 11-20, 21-50, 51+;
- the same for instant sessions, reported on its own and never pooled with
  guided;
- paired difference against the baseline port on the same lives, contexts
  and draws; bootstrap over personas (all lives of a persona, in every
  family, move together; an unsteady life is its own unit), 2,000
  resamples (amendment 7);
- step time p95 in sessions 51+ (history is longest there), as a ratio to
  the baseline port's in the same sessions; the section 3 gate (at most 10)
  applies to every Python arm here too, as amendment 3 states.

Arms: the baseline, an A/A copy of the baseline (the same engine and
lives, with another salt for every user draw: accept, answer noise, skip,
refine; another engine seed alone would give a near-deterministic baseline
no chance harm, and void the H1 correction), prior-only, a repeat-last
floor (shows the dish this user last accepted first, then the popularity
order; it shows what plain repetition earns under each truth; in every
learning table), clairvoyant, and the prototypes.

### 8.5 Do-no-harm guardrails (approved by the coordinator, with the A/A correction)

- **H1, late harm.** A life is harmed when its expected guided slate hit
  over sessions 21+ is lower than the baseline's on the same life by 0.10 or
  more. The expected hit of a session is 1 minus the product, over the first
  slate's dishes, of (1 minus the accept chance): the same draws an engine
  faces, without the coin flips, so a life is not called harmed by luck
  alone. The harmed share is compared with the A/A
  harmed share (baseline against its reseeded copy), which measures how
  often noise alone harms a life. Pass: in every life family, the upper 95%
  bound of (harmed share minus A/A harmed share) is at most 0.05.
- **H2, no early loss.** In sessions 1-5 (guided), the pooled paired
  difference has a one-sided lower 95% bound above -0.01, and no family has
  a point difference below -0.02.
- Holm over the 4 prototypes for each guardrail, as in section 3.

### 8.6 What can be said

"Learns better than the baseline" is the second of the two parts of the
better-next-engine rule (section 4): a prototype needs it **and** a
"better" first-session verdict, and each is also reported alone. It needs,
under memoryless truth at answer noise `flip`, and nothing under
boredom-only truth:
- a positive pooled paired difference against the baseline in buckets
  21-50 and 51+, Holm-adjusted one-sided p below 0.05 in each;
- Guard 1 (amendment 6): a positive pooled paired difference against the
  repeat-last floor in buckets 21-50 and 51+, Holm-adjusted one-sided p
  below 0.05 in each, so a gain that plain repetition also earns is not
  called learning;
- H1 and H2 pass.
Guard 2 (amendment 6) is a label rule, never a pass line: if the pooled
point difference against the baseline in bucket 21-50 or 51+ is positive
under memoryless truth and zero or below under boredom-only truth, the
claim carries the label "depends on repeat behaviour". The count of
personas with a boredom curve prints beside it; with 8 in the test set it
cannot support more than a label.
The unit of this claim is the persona: the test life pool holds 18
(craving, mood and open), and the bootstrap resamples personas (amendment
7). A gain below the detectable gain at 18 personas (amendment 7) is
reported as "not detected", never as "no gain".
Habit and variety are not tested: too few personas (8.2). `flip_low` runs at the
fast tier as a sensitivity row, not as a condition (a second full run per
prototype would double the cost below). Anything less is described, not
claimed. Tiers: fast, 10 lives per family in 3 worlds (direction only);
full, 150 lives per family in 10 worlds, 100 sessions each: about 0.9
million sessions per arm and truth. At the baseline port's measured 50 ms
a session that is about 1 hour on 15 cores per baseline-like arm; at the
roughly 0.7 s a session the Python prototypes should take (about 100 ms a
step as their reports state, about 7 steps; not yet measured here), about 12 hours per
prototype and truth. If that is too slow, the fallback is 60 sessions with
the last bucket renamed 41+, recorded as a further amendment before any
full life run.
The `long_lived` family in section 2 still counts its first session only; its
learning-lift columns are replaced by this section.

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
- 2026-12-10, protocol for engine-made questions, exposure, time and step
  cost (amendment 3). Seen first: the reports of two prototypes
  (`engine-next-bayes` at 637e709 and `engine-next-policy` at b88f007) as
  relayed by the coordinator, a smoke run of the floors on the dev truth
  (40 users a family, one world), and the measured answer noise (flip 0.42,
  flip_low 0.18). No prototype was run on the bench. Changes:
  - section 7 is new: answer rules for any question kind (picture questions
    and honest slate rejection included), stated noise measured from the
    bank, exposure counting and the per-name reading cost on every slate
    and picture question; a refined slate's reading is now charged (it was
    not);
  - section 5 adds the two prior-eight floors and puts prior-only and both
    prior-eight floors in every table;
  - section 3 replaces the absolute latency gate with a ratio to the
    baseline port (at most 10 times its p95 on the same machine). Reason:
    the Python prototypes measure about 100 ms a step and the Python
    baseline port about 29 ms, so an absolute phone budget cannot apply to
    them; the absolute gate moves to a later Swift port;
  - the harness now applies the diet gate to dish pictures in questions,
    not only to slates.
- 2026-12-10, learning metrics (amendment 4; the commit that adds this entry
  is its timestamp). Seen first: the coordinator's relay of a fourth
  prototype (`engine-next-personal` at 03dd496), which reports from its own
  simulator +19 points for "creatures of habit" and a 3-point cost of the
  current repeat penalty; and, in this harness, the finding that the accept
  draw had no session key (a long-lived user who took a dish once took it
  every later day). No prototype has run on the bench and no life has run.
  Changes:
  - section 8 is new: lives, life families (stable, unexplained, unsteady,
    shift, habit, variety), repeat behaviour from persona truth only,
    measures by session bucket, instant on its own, the do-no-harm
    guardrails H1 and H2 (pass lines proposed, pending approval), and the
    latency ratio gate for Python arms in late sessions;
  - every user draw is now keyed by session number after session 0 (accept,
    answer noise, refine); session 0 keys are unchanged.
- 2026-12-10, amendment 4 settled after the coordinator's review (H1 and H2
  approved with the A/A correction; repeat ratings approved at about 1M
  judge tokens over 19 runs). No prototype has run a life and no rating run
  has happened; the harness ran baseline, A/A and floor lives on the dev
  truth to test itself.
  Changes to section 8:
  - lives run 100 sessions, not 60 (run time allows it; cost in 8.6);
  - H1 uses the expected slate hit, and the A/A arm reuses the baseline with
    another user-draw salt, not another engine seed (reason in 8.4);
  - every learning result is reported under both truths; a gain only under
    repeat truth is labelled; the repeat-last floor is in every table and
    falls back to popularity order, not the prior;
  - repeat pooling needs both judges; low agreement means none; there is no
    third vote;
  - the full life tier runs at `flip`; `flip_low` is a fast-tier
    sensitivity row;
  - answers do not change with boredom (stated simplification);
  - a repeat judge only reads its run file and returns its answer as the
    last JSON block of its final report; any other tool fails the method
    audit (`REPEAT_TOOLS` in `audit_judge.py`). The grading judges' route
    (writing a file outside the session's worktree with a shell) was
    refused by the session's permission checks, so it is not used;
  - the 72 graded personas go in 8 batches of 9: 16 runs, inside the
    approved 19; the two ungraded personas (amendment 5) are not rated.
  Frozen before the first rating run, SHA-256 of the files as committed in
  6a6d050:
  - `truth/tools/repeat_prompt.md` bc31cf4604dd550d31683339718e5b10e0ecdf141329d27597897f4d28a400fb
  - `truth/tools/repeat_truth.py` b2597c811d47657d2c690bad7b7e3814c15f057acbdf1d9e8f9e60dc75a37fca
  - `truth/tools/audit_judge.py` 53f1b7580c5f573378ced5a14b2fd2e57218ad04e7e59d1044cf31246f48b91d
  - `truth/tools/intake.py` 9d3a6b918ac74491d87ca11efd7c376e6e621344971d532c8cf00108d2175f5b
- 2026-12-10, amendment 5: the dev/test split and the label set as it
  stands. No prototype has run on the bench.
  - Split (`truth/tools/split_truth.py`): within each persona kind, personas
    ordered by SHA-256 of `engine-next-split/` and the id; the first third
    (rounded) go to the test set. 50 dev personas (`truth/`), 24 test
    (private folder). The four control personas stay open and ungraded.
  - Before the split, the harness's own test runs (baseline, floors,
    ceilings, broken arms, A/A lives) used all 74 personas. No engine was
    tuned on them; the answer noise is now measured on each set alone
    (dev: flip 0.43, flip_low 0.19).
  - The label set as it stands: opus and sonnet on batches 00-18; batch 19
    (two personas, one in each set) has no accepted run (opus dropped after
    two audit failures; sonnet below the self-consistency floor, its one
    rerun not yet run). The population skips a persona with no grades, so
    49 dev and 23 test personas are in use. haiku third votes exist for
    batches 00, 05 and 16 (00 was a trial run); the rest of the six planned
    are not run, as the grading write route is blocked. Every result says
    which judges it rests on.
  - The slate check now matches section 2 ("up to three alternatives"): the
    shipping engine shows fewer when the rest share the primary's family or
    are too similar, and the old check disqualified a control arm for it
    (VALIDITY.md section 5b).
  - The final run (`heldout/run_final.py`) uses the test truth, the full
    tier at run.py's default noise, all three time models for first
    sessions (section 4, item 4) and the middle one for lives, and a random
    held-out seed kept in the private folder. It accepts only engines, jobs
    and the output folder.
  - One seed now drives every draw of a run: the world id carries it, so
    every user draw (keyed by the world id) and the persona order (which
    used the fixed seed 7) change with it. Before, a second seed changed
    only the world settings, and the held-out run would have reused the dev
    run's user draws. Dev numbers moved once with this change; no prototype
    had run. The leaderboard records the seed's SHA-256.
  - Engines are now also blocked from the whole private folder (labels,
    key maps, the seed), not only the test truth inside it.
- 2026-12-10, amendment 6, made after the repeat ratings were frozen
  (f606656) and before any prototype ran on the bench:
  - Repeat truth is too thin to carry a pass line: 6 habit personas in dev
    and 1 in test (VALIDITY.md section 5a). Section 8.6 changes: "learns
    better than the baseline" now rests on memoryless truth alone (the
    bucket test, H1 and H2, at `flip`). Repeat truth is a veto only: a
    prototype that fails H1 or H2 under repeat truth cannot make the claim,
    but no gain under repeat truth counts toward it. Every repeat-truth
    figure prints the number of personas behind it.
  - The label set stays as amendment 5 left it. The haiku third votes for
    batches 04, 06, 09 and 16 and the sonnet_19 rerun are not run: the only
    route open (read-only judges returning their answer) would need a change
    to the frozen grading prompt (section L) and would move the dev numbers
    while the eval reviewer works on 48a399e. Batch 19's two personas stay
    unused.
- 2026-12-10, amendment 6 revised (it replaces the veto above), after the
  coordinator's ruling and before any prototype ran a life. Seen first: the
  repeat agreement table recomputed without the both-empty case, the label
  counts per set, and the harness's own baseline and floor lives on dev. No
  prototype has run on the bench.
  - Both-empty is not agreement. Before, two empty sets scored Jaccard 1,
    which hid how little the judges agreed. Recomputed on the 49 dev
    personas: a staple was named by either judge for 29; mean Jaccard over
    them 0.19 (4 at exactly 1, 21 at exactly 0). A routine was named for 11;
    mean 0.32 (3 at 1, 7 at 0). Tolerance was within one step for 49 of 49,
    which proves little on a four-step scale. No persona's low-agreement
    label changes (both-empty was never low agreement).
  - Set floor, set after seeing these figures and before any prototype
    life: a part whose mean index (over personas where either judge named
    one) is below 1/3 is emptied from every profile, dev and test alike
    (`DEV_DROPPED_PARTS` in `repeat_truth.py`). Staples and routines both
    fail. Who is memoryless does not change; tolerance stays. Without this
    floor, 3 dev personas in the life pool (1 in test) had a pooled routine
    that would raise a weekday dish to grade 3, so the second truth could
    reward repetition; with it, the second truth can only punish
    repetition, and is named **boredom only**.
  - Boredom-only truth carries no claim and no veto (8.4). The veto above
    is withdrawn: it let a thin truth block a claim.
  - Guard 1 (8.6): the learning claim also needs a positive paired
    difference against the repeat-last floor in buckets 21-50 and 51+, with
    Holm.
  - Guard 2 (8.6): a sign change of the late difference under boredom-only
    truth labels the claim "depends on repeat behaviour"; a label rule
    only, with the count of personas behind it (17 dev, 8 test).
  - Habit and variety are not tested: too few personas (habit 0 after the
    floor; variety 2 dev, 0 test; minimum 8).
  - New SHA-256 (files as written by `repeat_truth.py collect`):
    - `truth/repeat.json` 9c843179272ef3197d8b63647c12b6824045fcabc369cc2466e5a5f2383b75e2
      (before: 3f592a8242d85d2faca89574e683530ea9b61ad5bb1dbe0b8a976487072dad93)
    - `truth/repeat_report.json` 3c6dedf622a110be950da62d5e5a0a3ae4eb914a492ffa9c11faa6cadd924679
    - the test set's `repeat.json` (private folder) 688c53324539ae51de6be4c3e68740d04dbbad26095587f89dd6a45b0a05af89
    - `truth/tools/repeat_truth.py`: the hash of the file in the commit
      that adds this entry (git records it).
- 2026-12-10, amendment 7, after the eval reviewer's finding B1 and before
  any prototype ran on the bench. Seen first: the harness's own arms on dev
  (49 personas, 1,000 users a family, 4 worlds, `flip`).
  - The unit of a claim is the persona, not the user. Users drawn from one
    persona share its grades, so a bootstrap over users made the intervals
    too narrow. Every interval now resamples personas: all users of a
    persona, in every family, are drawn together; a user with no persona is
    its own unit; in lives an unsteady life is its own unit. Sections 4, 8.4
    and 8.6 say so.
  - Each comparison against the baseline reports its effective SD (the
    bootstrap SE times the square root of the persona count) and the gain
    the test set could detect with it: z x SD / sqrt(n), z = 3.083 (one-sided
    alpha 0.05 with Holm over 4 prototypes, power 0.80), n = 23 test
    personas for first sessions, 18 for lives. A smaller gain is reported as
    "not detected", never as "no gain".
  - Measured effective SDs of the harness's own arms against the baseline:
    0.044 (random primary) to 0.214 (popularity); the arms nearest the
    baseline about 0.08. Planning values, printed before every run and on
    every board, are 0.08 and 0.21 (`PLANNING_SD` in `bench/stats.py`). At
    23 personas they detect 5.1 and 13.5 points; at 18, 5.8 and 15.3. A
    4-point gain needs 39 personas at 0.08 and 262 at 0.21; a 5-point gain
    25 and 168. They are replaced by the four prototypes' measured effective
    SDs after the prototypes' dev fast tier, recorded as a further amendment
    before any test run.
  - Lives on dev (37 life-pool personas, 111 lives a family, 3 worlds,
    `flip`), buckets 21-50 and 51+ against the baseline: effective SD 0.087
    to 0.092 (prior-only), 0.112 to 0.124 (clairvoyant), 0.124 to 0.144
    (repeat-last); 0.017 for the A/A copy. At 18 test personas an SD of 0.09
    detects 6.5 points and 0.14 detects 10.2.
  - Nothing was tuned in response to these figures.
- 2026-12-10, amendment 8, after the eval reviewer's findings B2 and B3 and
  before any prototype ran on the bench.
  - No state across users (B2). The engine host deep-copies the engine as
    built, and every module loaded from outside the Python install, and
    restores that copy before every session; names added to those modules
    after the build are removed. Module globals, class attributes and
    mutable defaults reset. The engine may not write, rename or delete
    files, or set environment variables. The runner replays the first 20
    users of each family in world 0 in reverse order, and life 0 after all
    lives; a different trace disqualifies the arm. Tests:
    `tests/test_engine_host.py` (an engine that counts in four places and
    tries to write a file sees 1 each session and is refused) and
    `tests/test_order.py`.
  - Freeze (B3). The four prototypes are frozen by a hash over every file
    in the engine folder (`bench/freeze.py`), listed in
    `heldout/frozen_engines.json` with branch and commit:
    - bayes, 637e709, `bayes/bayes/harness_engine.py`, 5e525f33f7b4c016c6b3dc969c6f619aa1ea4e8b3cbb7c8a558d2bfeab5d1951
    - policy, b88f007, `policy/harness_engine.py`, 43636ce80348ce0c3b4639f69bb94f154c6b40bd0465cf5f5fb046552e6c8bbf
    - personal, 03dd496, `personal/engine_personal.py`, 490d7c4c9ac32a2f2f94ed35e472c0f839b19ade59444d2a54831c193d0c5088
    - embed, 1bc6104, `embed/engine.py`, 3c382145a766235ff70e1d103492b27225d9212c6b4334033334cb2fe2f40f79
    `heldout/run_final.py` refuses any engine whose hash is not listed. It
    logs every start in the private folder, whatever the output folder, and
    refuses a fourth start (section 4 item 5: one run and two restarts).
    The hash counts untracked files, so a final run uses clean checkouts of
    these commits. A changed prototype needs a new entry here and a new
    audit of its writer.
  - Writer audit (B3). `heldout/writer_audit.py` scans the session
    transcripts of each prototype's writer, the agents it spawned and any
    agent working in its folder, and records counts and agent labels, no
    content. Result in `heldout/writer_audit.json`: none of the four
    writers' 1,390 tool calls named the private folder. An agent that
    cannot be scanned is labelled "writer not audited". The control is
    audit, not prevention (VALIDITY.md section 5b).
  - Sanity cards (section 5) are read on the CI of the paired difference,
    not the point. A card fails when the point is on the wrong side
    (strict orderings: at or below zero; popularity <= baseline: upper
    bound below zero). A strict ordering whose CI includes zero is "not
    detected". A failed card voids the run, as section 5 says; a "not
    detected" card does not void it, but no "better" verdict is given from
    that run.
  - Safety oracle mutation test (`tests/test_safety_mutation.py`): the
    oracle and the diet filter agree on every single preset and every pair;
    each oracle rule removed in turn (cross-contact for allergies, may
    contain, cuisine may contain, excludes-together, the allergy flag, class
    implications) lets through a dish the filter blocks. Implications only
    on made-up ingredients: the catalogue already lists implied classes.
  - A harness bug fixed: the cuisine columns read a field the catalogue
    does not have (`cuisine`, not `cuisines`), so `cuisines_on_slate` was
    always 1 and `worst_cuisine` empty on every earlier board. No verdict
    used them.
  - Lives, amendment 6 as coded: Guard 1 runs against `floor:repeat_last`
    with Holm over the prototypes; Guard 2 labels a claim and prints the
    count of personas with a boredom curve; the claim is made only under
    memoryless truth at `flip` on the full tier.
