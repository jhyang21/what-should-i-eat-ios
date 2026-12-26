# Reviews

Approval is a recorded state that a check can test. It is never a bulk flip. The app ships only approved dishes, and
only an approved dish may show a class as absent.

## Files

- `backlog.md`: open questions no gate waits on (the a2 list); answer one with a US source, then delete it.
- `findings.json`: the review ledger. `reviews` lists each review: `{id, kind, date, by, dishes, note}`, where
  `kind` is `allergen` (a full allergen review of the listed dishes) or `editor` (a narrower editor's audit) and `by`
  names a role, never a person. `dishes` lists `{dish, fingerprint}`, each dish once: an allergen review records the
  fingerprint each dish had when the reviewer saw it, and covers the dish only while that fingerprint is current; an
  editor's audit may give `null`. `findings` lists what the rounds and the panel found:
  `{id, dish, class, source, status, note, resolution, commit}` plus `pin` for a held finding, and `reason` (with any
  field the reason needs, such as `searched`) for a rejected one.
  - `source` names a review round or a panel run.
  - `status` is `open` (blocks approval), `held` or `closed`.
  - A closed finding records its `resolution` and the `commit` that made it. Only a closed finding has them.
  - A closed finding the editor rejected, leaving the record as it was, also carries `reason`, one of the ids in
    `rejectionReasons` at the top of the file: `menu_variant` (the judge's reason is a version ordered under another
    name) or `on_request` (an add-on or swap the diner must ask for). Each entry says what its id `means`. These are the
    two ways a judge's "some kitchens" can fall outside the base order (catalogue README rule 11); what some kitchens
    plate unasked is adopted into the record, never rejected. A third reason, `certification_outside_catalogue`,
    closes a finding about halal or kosher certification (slaughter, supervised wine or cheese, a fryer kept apart),
    which no ingredient can show; the preset disclosures and notices already say so. A reason may list the `classes`
    it closes (`null` for a finding on no class): this one closes only findings on no class, `alcohol` or
    `animal_rennet`, so a class the catalogue tracks is never rejected as a certification question. A fourth,
    `no_us_evidence`, closes a finding whose reason no US menu, allergen chart or label bears out after a search: a
    general worry, not a practice found in US kitchens. A finding about what a product sold to US kitchens may contain
    is adopted as a may-contain instead, never closed this way. A reason may list in `needs` the finding fields it
    requires; `no_us_evidence` needs `searched`, the list of sources looked at (a chain's allergen guide, a search of
    US menus), so a later reviewer can repeat or widen the search. A fifth, `restaurant_dependent`, closes a finding
    whose reason is kitchen practice that only changes a diet claim (lard in a tortilla, bacon fat in grits, bouillon
    in a dressing): by owner direction (2026-12-11) that never blocks a diet claim, and the standing line covers it.
    It carries `"dietOnly": true`; the checker fails a dietOnly reason whose `classes` are missing or name a class an
    allergy preset excludes, so an allergen a practice brings is never closed this way. A new reason is a new entry here, with the lead's say. The checker fails a `reason` on a finding that is not closed, that names no entry, or whose class the
    reason's `classes` leaves out; it fails a needed field that is missing, blank or repeated, and the field on a
    finding whose reason does not need it. A rejection leaves the record below what the finding asked for: when the
    note starts `Wants <status>: ` and the dish's status for the class reaches that status, the checker fails
    (`review-rejected`), so a record cannot gain what the ledger says was turned down without the finding saying so. Panel findings
    carry no asked-for status, so the check covers allergen-round findings only.
  - A closed finding the editor neither adopted as asked nor rejected (a rule decided it another way: wine fining
    became the `animal_fining` notice) has no `reason`; its `resolution` says what was done instead.
  - A held finding is an open question that does not block approval. It names a `class` and pins it at the stricter
    status the dish keeps until the question is settled: `"pin": "mayContain"` (or `contains`, `adaptable`,
    `crossContact`). The checker fails (`review-held`) when the dish's status for that class ranks below the pin
    (contains > mayContain > adaptable > crossContact > absent): an open question never loosens a verdict. A pin on the
    class, not on presets, also covers a preset added later.
- `panel.json`: `runs` lists each panel run `{id, date, judges: [{model, vendor}], prompt, scorer, note}`, with the
  sha256 of the rendered judge prompt and of the scoring code when its batches were written. `results` holds one
  record per dish and run: `{dish, run, input, fingerprint, scorer, result}`, where `scorer` is the sha256 of the
  scoring code that produced the result and `result` is `pass` or `findings`. `runs` lists runs in the order they
  start, and a pass counts only from the newest run with a result for the dish, so an older pass never outlives a
  later run's findings. A pass counts only while that
  result's `scorer` equals the current scoring code's hash (`scorer_sha()` in `tools/dish_check.py`, over `tier`,
  `over_block`, `allergy_classes` and `AT_RISK`; `review-panel`). A change to the scorer therefore sends every result
  back to be scored again (`score --rescore`, below); the stored answers stay valid.
- `judge-prompt.md`: the judge prompt. `{classes}` is filled from `enums.json` (`render_prompt()` in
  `tools/dish_check.py`). A changed prompt or class list needs a new entry in `prompts.json`.
- `prompts.json`: every judge prompt, oldest first, as `{id, sha256, date, changed, rejudge}`. `sha256` is the hash of
  the rendered prompt (`prompt_sha()`), `changed` says what the prompt changed, and `rejudge` lists the dishes the
  change sends back to the judges. Each `rejudge` entry is one of:
  - `{"kind": "all"}`: every dish (a class-list change, or a rule that bears on every dish);
  - `{"kind": "dishes", "dishes": [ids]}`: the dishes listed;
  - `{"kind": "counterChoice"}`: every dish whose name or an alias a `counterChoice` rule in `hidden-ingredients.json`
    matches;
  - `{"kind": "changedSince", "round": "<id>"}`: every dish that no review of that allergen round (ids
    `<round>-<cuisine>`) holds at its current fingerprint, that is, every dish added or changed after the round.

  A dish falls in the scope when any entry covers it; an empty list sends no dish back. A panel pass counts for a dish
  only while `prompts.json` lists the run's prompt and no prompt listed after it covers the dish (`review-panel`).
  The checker fails (`review-ledger`) when the newest entry is not the current rendered prompt, when a run's prompt is
  not listed, and on a bad hash, date, kind or dish id. Entries are never edited once a run used them.
- `panel/<run>/`: the rendered prompt, the batches, each judge's answers and `score.json`.
- `allergen-prompt.md`: the allergen reviewer prompt, rendered the same way. `allergen/<round>/`: the rendered prompt,
  one packet per cuisine and each reviewer's return file.
- `samples/`: the human sample sheets.

The checker reads both ledger files on every run and checks their shape and their links (`review-ledger`): known
dishes, classes, presets, sources and runs; two judges or more per run; sha256 values where they belong.

## Approval

A dish's `review` is `{status, commit, fingerprint, allergenReview, panel}`. A dish is approved when:

1. the checker passes the whole catalogue at the commit that holds the dish's facts and the vocabulary;
2. an `allergen` review covers it at its current fingerprint and none of its findings is open.

The data panel and a second allergen round are not approval conditions (owner direction 2026-12-11); the panel stays a
tool the editor may run. No human review is a condition either: the allergen review a dish rests on is a model's
audit of the obvious facts, and the user confirms with the restaurant (same direction). `python -I tools/dish_check.py --approve <id>` refuses unless both hold and every vocabulary file and the dish's
record (its review and `art` aside) equal `HEAD`. It then writes `approved`, the `HEAD` commit, the fingerprint and the review
it rests on, with `panel` null. It approves one dish per call; there is no bulk approval.

The fingerprint is a sha256 over the dish without its review and `art` (the packet leaves both out too), every ingredient record it names (`ingredients`,
`sometimes`, `absentChecked`), the hidden rules it matches, the equipment rules it states, inherits or matches, its
cuisines' `cuisineMayContain` (none for a drink) and `CHECKER_SCHEMA`. Synonyms and `classImplies` are left out: neither feeds a dish's statuses. `classImplies` is a
check that runs on every dish, so an edit to it that a dish no longer meets fails the checker instead. Raise `CHECKER_SCHEMA` in
`tools/dish_check.py` when `statuses()`, `passes()` or `fingerprint()` change what they read; every approval then
goes stale on purpose. A new field that the fingerprint skips from its first day needs no raise.

On every run, an approved dish must still meet both conditions, and the panel run its record names, if any:

| Rule | Fails when |
|---|---|
| `review` | the record has the wrong keys or value shapes, or an approved dish has no commit or fingerprint |
| `review-stale` | the fingerprint no longer matches: the dish, an ingredient it names, a rule it matches or a cuisine default changed |
| `review-findings` | the dish has an open finding, or `allergenReview` is not an allergen review that covers the dish at its current fingerprint |
| `review-panel` | only when `panel` names a run (an approval from before the panel stopped being a condition): the run has no pass for the dish at its current fingerprint, is not the newest run with a result for the dish, ran under a judge prompt `prompts.json` does not list or that a later listed prompt's `rejudge` covers, or was scored by other scoring code |
| `review-held` | a dish's status for a held finding's class ranks below the finding's `pin` |
| `review-rejected` | a finding closed with a `reason` asked for a status (its note starts `Wants <status>: `, as the allergen round writes it) and the dish's status for the class now ranks at or above it: the record changed after the rejection, so the finding is closed as adopted or the change is taken back |
| `review-approved` | `--ship` only: a dish is not approved |

`python -I tools/dish_check.py --demote-stale` sets every approved dish whose fingerprint changed back to draft and
keeps the other review fields as the record of the last approval. It only lowers status.

`python -I tools/dish_check.py --gate dishes` prints the ship-gate counts: the coverage tests over approved dishes
only. It fails when no dish is approved, since the shipped bundle would be empty, and when any slot misses a coverage
minimum.

## The data panel

Two judge models answer, for every dish and class, whether a typical US restaurant version `contains` it, whether
`some_kitchens` add it, whether it meets it through `shared_equipment`, or whether it is `absent`. Judges see only
the dish's name, other names, cuisines and blurb, never its ingredients or statuses. So the stored answers stay valid
after a fix to the dish's facts, and `score` can run again after each fix. A change to what judges see sends the dish
back to the judges.

1. `python -B tools/panel.py batches --run <id> --judges opus:anthropic,sonnet:anthropic` writes the batches and the
   rendered prompt and adds the run to `panel.json` with the prompt and scorer hashes. The scorer is fixed before any
   answer exists. The batches hold only the dishes that need judges: no run has a result for the dish, its judge
   input changed since the newest run that has one, or `prompts.json` lists a newer prompt whose `rejudge` covers it
   (`needs_judges()` in `tools/panel.py`). It refuses when no dish needs judges.
2. The lead runs each judge as its own subagent with the rendered prompt and one batch at a time. Judges never share
   the editor's context, and the editor does not read their answers before scoring.
3. `python -B tools/panel.py validate --run <id>` checks every answer file: shape, every class answered, one-line
   recipe and reasons, and the wording checks. It prints counts only, never the text of an answer.
4. `python -B tools/panel.py score --run <id>` refuses if validation fails, and refuses if the scoring code changed
   since step 1 unless given `--rescore`. With `--rescore` it scores the stored answers with the current code; each
   result records the scorer hash it was scored with, and the run record keeps the hash fixed at step 1. A scorer
   change is for a scoring fault found later, never for tuning a run whose answers the editor has seen. It scores
   only cells where the catalogue would let some preset through (`absent`, or `crossContact` against a judge's
   `contains` or `some_kitchens`):
   - tier 1: every judge says `contains` or `some_kitchens`;
   - tier 2: one judge says `contains`;
   - tier 3: a judge says `shared_equipment` on an allergy class the catalogue calls absent;
   - tier 4: any other judge claim; listed in `score.json`, no finding.

   Tiers 1 to 3 open a finding (source = the run). A dish passes the run when each of its tier 1 to 3 cells is fixed
   (no longer scored) or its finding is closed or held. Over-block notes list cells where the catalogue says
   `contains` and every judge says `absent`; the editor reads them, and they never open a finding.

To overrule a judge, close the finding with the reason and the commit that recorded it; a closed finding needs both.

**Wording checks.** A judge that runs a script or fills in one sentence pattern gives answers that look complete and
say nothing. The validator rejects a judge's run when one wording pattern (the line with the dish's own words and the
class words blanked) covers more than `TEMPLATE_SHARE` of its recipe lines or of its reasons, or when more than that
share of recipe lines add no word to what the judge was shown. `TEMPLATE_SHARE` is 0.2. Owner: the catalogue editor.
Revisit after the first full panel run, from the shares real judges produce.

**One vendor.** Both judges today come from one vendor, so their errors may be shared. A judge from a second vendor
is an owner decision, raised at the TestFlight checkpoint.

## The allergen round

One round runs after the panel is scored and its findings are fixed. Reviewers are non-author agents. Unlike the
judges, they see the dish record (its review and `art` aside), its ingredient records, its cuisine defaults, the lint rules it matches and
the status of every class. Each works on one cuisine and tries to break every `absent` and `crossContact` cell.

1. `python -B tools/allergen.py packets --round <id>` writes `allergen/<round>/prompt.md` (the rendered prompt) and
   `allergen/<round>/packets/<cuisine>.json`, one per cuisine, with each dish's fingerprint. It refuses a catalogue
   with errors and a round id already used.
2. The lead runs one reviewer per cuisine with the prompt and its packet. The reviewer writes
   `allergen/<round>/returns/<cuisine>.json`: for each dish of the packet, in order, the packet's fingerprint, a
   one-line `checked` note and its `findings`, each `{class, want, note}`; and `overBlock` notes, each
   `{dish, class, note}`. A finding asks for a stricter status than the packet's (`want`), or names no class for a
   problem with the record as a whole. The prompt states the full shape.
3. `python -B tools/allergen.py check --round <id> [--cuisine <c>]` checks each return against its packet: shape,
   every dish in order, fingerprints, one-line notes, findings stricter than the packet, over-block notes only on
   classes the packet does not call absent, and the wording check (`TEMPLATE_SHARE`) over the `checked` lines and
   the finding notes. It prints counts, never notes.
4. `python -B tools/allergen.py record --round <id> --cuisine <c>` refuses a return with faults, then adds review
   `<round>-<cuisine>` to `findings.json`. The review covers each dish at the packet's fingerprint, and only the
   dishes whose fingerprint is still current; it opens one finding per returned finding (source = the review). The
   over-block notes stay in the return file for the editor; they never open a finding.

A fix changes the dish's fingerprint, so the review no longer covers it: a reviewer checks the fixed record again.
`python -B tools/allergen.py packets --round <new id> --stale` writes packets only for dishes no allergen review
covers at their current fingerprint, and the same steps record that pass.

## The human sample

`python -B tools/panel.py sheet --seed <n>` draws 300 cells at random (the seed makes the draw repeatable) from the
absent cells of approved dishes and of dishes whose newest panel run passed their current facts under a judge
prompt that still covers them. `--drafts` draws from every
dish without an open finding, for a trial sheet. It writes `samples/sample-s<seed>-n300.xlsx`, with a verdict
drop-down and a "how to fill in" sheet, and a CSV twin. The sheet shows what the judges see and the class's
description; it never shows our ingredients. `python -B tools/panel.py sheet-check <file>` passes only when every row
is checked and says `absent`; each other row needs a finding.

Zero errors in 300 random cells bounds the error rate at about 1% with 95% confidence (the rule of three: 3/300). It
says nothing about cells outside the drawn population. Whether to run the sample, and who checks it, is an owner
decision, raised at the TestFlight checkpoint.

## Not recorded

The five allergen reviews in `dishes.README.md` ("Review log") came before this ledger. By the lead's decision they do
not count toward approval and are not recorded as allergen reviews; the allergen round above replaces them.
