# What this bench can and cannot tell you

Every number the bench prints comes from simulated people. This file states
where the simulation is weak, what has been measured about it, and how real
people will replace each guess. Read it before you trust a result.

Owner: harness owner. Each open item names the event or study that closes it.

## 1. Where the truth comes from

Three views are kept apart (README, PREREGISTRATION.md section L):
- **engine view**: the catalogue (attributes, slots, popularity, the bank);
- **truth view**: personas, 0-3 grades and bank-question taps from a panel
  of language-model judges, plus dish attributes re-rated blind;
- **judge view**: the same grades, used to score.

Known weak points:
1. **One vendor.** Every judge is one vendor's model (two sizes for the full
   set, a third for six tie-break batches). Shared training can give shared
   blind spots that agreement figures cannot show. Open item for the owner:
   a second-vendor judge on the same batches.
2. **No human audit yet.** The preregistration asks for 300 (persona, dish)
   pairs graded by people, with weighted kappa of 0.6 or more against the
   panel. Until then **every result is provisional**.
3. **Shared source.** Judges read the catalogue's names, aliases, cuisine,
   course and blurbs. Engines read the same catalogue. A blurb that misleads
   both will not show up as an engine error. Option matches on format,
   course, proteins, textures, cuisines or ingredients also read the
   catalogue's own values; only attributes are re-rated blind.
4. **Restaurant-bound personas.** Some personas are already at one
   restaurant (a BBQ joint, an izakaya). Judges grade most other dishes 0,
   so these personas have few acceptable dishes. That is intended (it tests
   narrow wants), but it lowers every arm's mean.

## 2. What was measured about the panel (dev and test sets together)

As of the last collect (2026-12-10): opus and sonnet each graded 72
personas in 18 of 19 batches.
- opus–sonnet quadratic weighted kappa: 0.74 over 72 personas;
  Krippendorff's alpha (interval) 0.74.
- Per batch: 1 .79, 2 .71, 3 .80, 4 .51, 5 .61, 6 .68, 7 .71, 8 .76, 9 .63,
  10 .74, 11 .72, 12 .80, 13 .88, 14 .87, 15 .88, 16 .44, 17 .84, 18 .77,
  19 n/a (opus run dropped).
- Third votes (haiku), by the frozen rule: batches 19, 16, 4, 5, 9, 6.
  Only batch 05's third vote is accepted (haiku agrees with opus at kappa
  0.70 and with sonnet at 0.34 on its 4 personas). Batch 16's run failed the
  method audit (a search tool on its own input file); the other four wrote
  no output, because the judge folders sit outside the agents' writable
  area.
- **Missing, and staying missing for this label set (amendment 6):** haiku
  third votes for batches 04, 06, 09 and 16, and the sonnet_19 rerun. The
  only open route, a read-only judge that returns its answer in its report,
  would need a change to the frozen grading prompt (PREREGISTRATION.md
  section L), and the new votes would move the dev numbers while the eval
  reviewer works. So batches 04, 06, 09 and 16 rest on two votes (opus and
  sonnet), and batch 19's two personas (one dev, one test) have no grades
  and stay unused: 49 dev and 23 test personas are in use.
- Self-consistency on aliased repeats only (amendment 2): reported per run
  in the private label report; batch 01 and the control runs are "not
  informative".

Runs that failed the method audit, all counted (private `FAILED_RUNS.txt`):
- sonnet_05 try 1 (named a path outside its folder);
- opus_13 try 1, opus_16 try 1, opus_19 try 1 and try 2. opus_19 failed
  twice and is dropped, so batch 19 has no opus vote.

**The audit rule is coarse.** It fails any tool call whose code mentions
"grades" and also reads a dish name. All four opus failures were check or
listing scripts that printed names next to hand-typed key lists, not
rule-based grading. The rule stays frozen; a finer rule (does the script
*assign* a grade from a name?) is an open item for the next label set.

Other label notes:
- Judges sometimes typed item keys that do not exist (one sonnet run had
  3). Intake drops them; the dish stays at grade 0 for that judge.
- haiku_07 was launched by mistake (a bug in the third-vote code skipped
  the dropped batch); its output is not used.

## 3. How users answer (PREREGISTRATION.md section 7)

Bank questions get the judge's own tap. Other questions get a computed
answer from the user's grades and its own blind-rated view of each dish,
then stated noise.

Measured on the dev truth (5,544 judge × persona × bank-question pairs):
- the judge's tap differs from the computed answer in **42%** of pairs
  (neutral taps are 39% of those); the rate barely moves with the rule
  used for an option's value (mean 0.42, best 3 dishes 0.41, best 10 0.39);
- two judges of one persona tap differently in **18%** of pairs.

So judges' taps agree with each other more than with the grades. Part of
the 42% is the gap between how the bank's option matches describe dishes
and how a person reads the option. For picture questions there is no such
gap, so 42% may overstate their noise; the bench reports both rates and
calls a gain "depends on answer noise" unless it holds under both.

## 4. Early readings (smoke run, not a result)

One world, 40 users per family, dev truth, before the test split. These
numbers only check that the bench ranks known arms sensibly.

| Arm | Success | Questions | Seconds | Dishes shown |
|---|---|---|---|---|
| prior-only (zero questions) | .58 | 0 | 10 | 4.6 |
| baseline | .61 | 4.8 | 35 | 3.7 |
| random questions | .61 | 5.0 | 34 | 3.5 |
| prior-eight top | .54 | 1 | 14 | 7.5 |
| prior-eight random | .52 | 1 | 18 | 7.5 |
| random | .43 | 0 | 9 | 4.3 |
| popularity | .41 | 0 | 7 | 4.3 |
| oracle-Bayes (ceiling) | .77 | 3.1 | 29 | 3.5 |
| clairvoyant (ceiling) | .98 | 0 | 8 | 4.0 |

What this already says, if it holds at full size:
- The baseline's questions add 2 to 3 points over its own prior with no
  questions, at 25 more seconds and 15% abandoned sessions. Asking bank
  questions at random does as well as choosing them by information gain.
  Two prototypes report the same shape on their own users. **Prior-only is
  the bar that matters**, and it is in every table.
- Popularity scored below random at 40 users per family. At 250 users per
  family (one world) the preregistered order holds: random .36, popularity
  .40, prior-only .59. The gap between random and popularity is small,
  because the popularity prior ignores time and story; the sanity card
  checks the order on every run.
- The gap from the baseline to oracle-Bayes (16 points) is what a perfect
  model of the persona pool gains with bank questions alone.

## 5. Findings reported by prototypes, not yet reproduced here

Two prototypes report, on their own users, that a slate chosen to cover the
engine's own similarity kernel gains about 5 points on users built from the
engine's model and loses 5 to 15 on independent users. The bench has not
yet reproduced the sign on persona truth; it will be cited as a finding
once a run of such a slate policy shows it on both user kinds. Until then it
is a warning: do not tune slates against users built from your own kernel.

## 5a. Learning over many sessions (PREREGISTRATION.md section 8)

**Repeat truth is judge opinion, not observed behaviour.** Staples,
routines and boredom come from two language-model judges reading a
persona's story. Nobody watched these people eat. Every learning result is
measured under memoryless truth (a fresh accept draw each session from the
grade alone). `lives.md` prints the same table under **boredom-only**
truth beside it, with no claim and no veto (amendment 6). The repeat-last
floor is in every learning table, and the claim must beat it (Guard 1), so
a learning engine is read against plain repetition.

There is no third vote on repeat ratings: the approved plan has opus and
sonnet only, and the haiku grading route is blocked (section 2). Repeat
judges only read their run file and return their answer in their final
report; they write nothing and run no code. A staple or routine counts only when both judges name it, and a
persona whose judges disagree (Jaccard below 1/3 on staples or routines, or
tolerance more than one step apart) has no repeat behaviour.

**Repeat ratings, frozen 2026-12-10.** 16 runs (8 batches of 9 graded
personas, opus and sonnet), files as hashed in amendment 4. Every run used
only the Read tool, passed the method audit and gave a well-formed answer;
the largest used about 199k tokens, under the 200k stop. Two-judge
agreement on dev (`truth/repeat_report.json`; the test set's report is
private), counted only where at least one judge named something. The first
version of this table counted two empty sets as Jaccard 1 and showed 0.52
and 0.85; that hid the split.

| dev, 49 rated by both | named by either | mean Jaccard | exactly 1 | exactly 0 |
|---|---|---|---|---|
| staples | 29 | 0.19 | 4 | 21 |
| routines | 11 | 0.32 | 3 | 7 |

Tolerance was within one step for 49 of 49, but on a four-step scale that
proves little. Low agreement (no repeat behaviour): 51% of dev personas.

**The two judges split on staples.** opus names staples for most personas;
sonnet names them for few, and two sonnet batches (04 and 05) named none at
all. Low agreement comes almost all from this.

So staples and routines fail the set floor (mean Jaccard 1/3) and are
emptied from every profile, dev and test alike (amendment 6). Before the
floor, 3 dev personas in the life pool (1 in test) had a pooled routine,
which raises a weekday dish to grade 3 and so rewards repetition. After it
the second truth holds tolerance curves alone: it is boredom only, and can
only punish repetition. That bias favours engines that rotate; so it
carries no claim and no veto, and serves only as Guard 2's label rule. 17
of 37 dev life-pool personas and 8 of 18 test life-pool personas have a
boredom curve. Habit (0 after the floor) and variety (2 dev, 0 test) are
not tested: too few personas. p73 and p74 have no grades and no repeat
ratings.

Simplifications: answers to questions do not reflect boredom, only
acceptance does; the 3:1 guided-to-instant mix and the 1 to 3 day gaps are
guesses (owner: harness owner; replaced by beta events, section 7).

**The session-key bug (fixed in amendment 4).** Until the fix, a simulated
user's accept draw for a dish had no session term: a long-lived user who
took a dish once took it, when shown, every later day. So repeating the
last accepted dish looked like learning, with staples the truth never
stated. The fix keys every user draw (accept, answer noise, refine) by
session after session 0; session 0 keeps its old keys, so no primary result
moves. A test (`tests/test_lives.py`) checks that a repeat-last engine,
re-showing the dish a user took last time, sees it taken at that dish's
accept chance, not every time; it fails under the old key.

The same artefact is in the prototypes' own simulators. In
`engine-next-bayes` (`bayes/simuser.py`) and `engine-next-policy`
(`wsie_policy/users.py`) a simulated user accepts a dish when its
similarity clears a fixed line, with no session term, so it accepts the
same dish every session. Both prototype reports rest on those simulators,
so any history or learning gain they report is suspect until it is rerun
on this bench. `engine-next-personal` (`wsie_personal/simuser.py`) builds
staples, weekday routines and satiation in by assumption; its +19 points
for "creatures of habit" and the 3-point cost of the repeat penalty measure
those assumptions, not people. The coordinator relayed "both prototype
reports"; this file reads that as bayes and policy, the two whose
simulators have the bug as such (see the final report).

## 5b. Harness bugs found by its own runs (before any prototype ran)

The session-key bug is in 5a. Found by the first lives smoke run: the engine pipe
turns lists into tuples, and the answerable check accepted only a list for
an attribute table, so any prototype question with a table (the stub's own
opener included) was refused after the pipe and the prototype
disqualified. No prototype had run on the bench. Fixed, with a test that
every bank question and the stub's opener pass the check after the pipe.

Found by the first fast-tier run: the slate check disqualified an
engine that showed fewer than three alternatives while more dishes were
allowed. Section 2 says "up to three", and the shipping engine itself
shows fewer when the rest share the primary's family or are too similar
(`Recommend.swift`, `diverse`). On the real catalogue the baseline did it
in none of 5,400 first-session users; the permuted-attributes control did
it in 4 and was disqualified, so its sanity card could not be read. The
check now allows short slates; a short slate costs any-success and shows
in the Shown column. A test covers both sides.

**At persona level the bench cannot show that the baseline's attribute
data or its question order helps (CIs include 0, 49 personas).** The
earlier reading, "every sanity card passes, both CIs exclude zero", came
from a bootstrap over users, which made intervals too narrow (amendment 7).
Resampling personas, on dev (1,000 users a family, 4 worlds, `flip`):

| Arm minus baseline | Difference | 95% CI | Effective SD |
|---|---|---|---|
| permuted attributes | -0.018 | -0.039 to +0.005 | 0.077 |
| random questions | -0.013 | -0.035 to +0.008 | 0.077 |
| random primary | -0.026 | -0.039 to -0.015 | 0.044 |
| prior-only | -0.062 | -0.124 to -0.005 | 0.208 |

So the permuted-attributes card reads "not detected", not "pass"; no
"better" verdict comes from a run where a card is not detected (amendment
8). Under blind-judge truth the baseline may gain little from the hand-set
attribute values and from choosing its questions; this is a finding about
the baseline and the bench's power, not a flaw in the card. Nothing was
tuned in response.

Found while adding the order gate: the cuisine columns read a field the
catalogue does not have (`cuisine`; the field is `cuisines`), so every
earlier board showed `cuisines_on_slate` as 1 and `worst_cuisine` as n/a.
No verdict used them. Fixed, with a test that users carry a target cuisine
and that slates count more than one cuisine.

**What an engine can see (amendment 8).** The host blocks engines from the
private folder, resets every engine and module it loaded before each
session, and refuses file writes; the runner replays users in reverse order.
That stops state passing between users at run time. It does not stop a
prototype's author from reading the test set while writing the engine: the
folder is readable on disk by any agent on this machine; the control is
audit, not prevention; encryption with an owner-held key is the stronger
option and is the owner's call. The audit has two parts: the four
prototypes are frozen by hash (`heldout/frozen_engines.json`) and the final
runner refuses any other; and a transcript scan of each writer and its
helpers (`heldout/writer_audit.py`, counts only) found none naming the
folder in 1,390 tool calls. A scan cannot see an agent whose transcript is
gone or that read the folder by a path the patterns miss; such a writer is
labelled "writer not audited".

**The test set holds out personas, not dishes.** The 419 dishes, and the
blind raters' attribute values that some user families perceive dishes
through, are the same in dev and test (`truth/tools/split_truth.py` copies
the rater files to both). An engine fitted to how dev users perceive dishes
meets the same perception in test; only the personas' grades and answers
are new. So the test set guards against tuning to people, not to the
catalogue or the raters. A dish-level hold-out would need a second
catalogue the prototypes never saw.

Three smaller fixes from the review before the first rating run: lives
passed `{}` instead of None as the previous opener in a user's first
session (the baseline ignores it; a prototype might not); the repeat-rating
key draw failed past 1,000 dishes; some rating files were never closed.

## 5c. What the verdict leaves untested (amendment 9)

**No family or truth view written after the freeze.** Section 4 item 4
first asked for a seventh user family and a second one-shot truth view,
both written after the prototypes froze, so that no prototype could have
been shaped to them. Neither was built: the coordinator dropped both and
had the coded verdict built in their place before any test run. So item 4
reads only the six families and the one truth view the prototype authors
could study on dev. The test set holds out personas, not the families'
rules or the raters (5b); an engine fitted to how these six families
choose and answer would pass item 4 and could still fail on a kind of user
none of them describes. Only real people (section 7) can close that gap.

**Lives: unsteady and shift lives (coordinator: acceptable).** The
bootstrap draws an unsteady life as its own unit, though each of its
sessions borrows a fresh persona from the pool, and draws a shift life
with its home persona, though from its shift session on it uses another
persona's grades. Neither life is independent of the personas it borrows
from, so intervals for those two families may be a little too narrow.

**attribute_target has no persona.** Its users are synthetic profiles,
the same profile and rater in every world. Its resampling unit is the
profile (family and index), so all of a profile's worlds are drawn
together; it is not per world, which would count one profile 20 times.
This is the harness owner's reading of the coordinator's ruling ("cluster
by persona wherever the user has one").

**Two detectable gains.** The detectable gain at the test set's persona
count is printed twice: from the SE with every unit (one-user units
included) and from the SE with persona rows only. A one-user unit adds to
the SE but not to the persona count, so neither figure is exact. The
verdict and every "not detected" line use the larger (amendment 9).

**Disk reads stay possible (accepted residual risk).** An agent on this
machine can still read the private folder from disk while it writes an
engine (5b). The coordinator accepted that as a stated residual risk:
the controls stay the freeze, the transcript audit and a run from clean
checkouts; no encryption is planned.

## 6. Step time on a phone

Python prototypes are gated on step time relative to the Python baseline
port on the same machine (at most 10 times). The phone budget (5 ms a step)
applies to a Swift port. The 3x desktop-to-phone factor is a guess; it is
replaced by a measured step time on a phone for the Swift engine.

## 7. Real-people validation plan

In order; each step replaces a named guess.

1. **Five-person test** (owner runs it, 30 minutes each). Each person does
   ten guided sessions on a build with the beta events below, then grades
   20 dishes for three of their own moments. Replaces: the time model
   (tap, word rate, choice slope), patience, skip share, and gives a first
   check of the persona grades.
2. **Human label audit**: 300 (persona, dish) pairs graded by at least two
   people, stratified by batch and grade. Pass: weighted kappa of 0.6 or
   more against the panel. Ends "provisional".
3. **Beta events** (below) for four weeks. Replace WORLD_RANGES
   (misclick, not sure, patience, skip share, accept rates, refine share)
   with medians and the 20th/80th percentiles, and the answerable limits
   with measured answer consistency per option count.
4. **Live A/B** of the winner against the current engine on the primary
   metric (a dish accepted from the first slate), only after 1 to 3.

### Beta events (anonymous)

No location, no free text, no diet presets, no account or device id.
Each install gets a random id that rotates every 30 days. Times are
milliseconds since the session started; the wall clock is bucketed to the
hour.

| Event | Fields |
|---|---|
| `session_started` | mode (guided or instant), hour bucket, weekday, engine version |
| `question_shown` | question id (bank) or kind (engine-made), option count, dish pictures shown |
| `answered` | option role (a, b, yes, no, choice, neutral kind), ms since shown |
| `slate_shown` | dish ids shown, ms since session start |
| `dish_accepted` | position on the slate (0-3), ms since slate shown |
| `slate_rejected` | ms since slate shown |
| `refined` | refinement kind, ms since slate shown |
| `skipped` | questions answered so far ("show me now") |
| `abandoned` | stage (question, slate), ms since session start |
| `confirmed_eaten` | position, hours since session (bucketed) |

What each replaces: `answered` ms → the time model and patience;
`skipped`/`abandoned` → skip share and patience; `dish_accepted` by
position → accept rates; `refined` → refine share; answer consistency on
repeated bank questions → misclick and not-sure; `question_shown` with
option counts → the answerable limits.
