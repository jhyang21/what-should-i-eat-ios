# Diet and allergen truth table

`diet-truth-table.json` lists expected results for the diet and allergen
hard filter and the diet rules of catalogue-lint. The rows were written by
hand from `docs/engine-spec.md` ("Diet and allergen model", "Ask without",
"Custom free-text entries", "Notices and disclosures" and "catalogue-lint")
and from the catalogue vocabulary (`enums.json`, `synonyms.json`, and
`ingredients.json` through a copy; see "Fixtures"). The
author read no implementation, oracle or unit test, and ran the catalogue
checker only as a black box from its README. A filter, its oracle and its
tests can share one misreading of the spec; this table is meant to catch that.

Owner: the spec owner (diet truth table). A change to the diet rules in the
spec changes the rows in the same commit.

## Using it

A test loads each row, fills missing dish fields from `dishDefaults` and
missing session fields from `sessionDefaults`, builds the dish and session,
runs the filter, and compares:

- `passes` and `failedBy`: the active presets (`preset id`, in preset order)
  and then the custom entries (`custom:<text as typed>`, in entry order) that
  reject the dish.
- `statuses`: every class not listed has the status in `otherClasses`
  (`absent`, or `unknown` for draft dishes). Records and dish fields carry
  their parent classes; the engine adds none.
- `status` and `ask` (when present): the dish fails, and under vegetarian or
  vegan it is *adaptable* (spec "Ask without"): `status` is `adaptable` and
  `ask` is the ask of the first entry whose removal makes it pass. Every
  item the dish fails must be able to ask: vegetarian or vegan, switched on
  or typed as a preset term with no peel. A custom class, ingredient or miss
  and every other preset never ask, so with one of them failing too the dish
  is not shown.
- `notices`: `null` when the dish fails and is not adaptable; otherwise (it
  passes, or it is shown with its ask) the full list, in order.
  A `crossContact` item gives its `classes`, in `allergenClasses` order;
  its text is `crossContactNotice` with `{class}` filled by their
  `sentenceLabel`s, joined "a, b and c".
- `disclosures`: keys into `texts`, plus `customDisclosure` (from
  `enums.json`), in the order shown.
- `customRejected` (when present): entries rejected at input: every result
  of the entry falls under the length floors. They are not active.

An entry that misses whole may be a list ("dairy, eggs"); custom entries
step 3 cuts it into parts, and each part also peels the separator words
("peanuts and/or tree nuts" gives both terms). Consecutive parts too short to
act join back into one part ("PB&J, durian" gives "PB&J" and "durian").
Each result acts under the entry's own label, and a missing result gives a
`customMiss` notice that quotes it; a text that two results share, scalar for
scalar, gets one notice. Step 0 removes format characters (U+200B and the
like) before any other step.

Rows with an `entry` and no dish (ids `EC`) test `Engine.checkEntry`, which the
restrictions screen calls when the user enters an entry (custom entries
step 7). A test calls it on the entry, with no session, and compares
`expect.parts`, one item per result in order, each with `part` (the result's
range of the entry as typed, format characters removed, White_Space trimmed)
and one of
`{entryCheck: recognised, term}` (the `synonyms.json` term matched),
`{entryCheck: notRecognised, notice}` (the custom miss text, quoting the result)
or `{entryCheck: rejected}`. The filter must resolve each custom entry in the
dish rows the same way.

A dish's `review` is `{status}`: the engine reads only `review.status`
(`approved` or `draft`). `sometimes` lists ingredients some kitchens add;
`course` matters only as `drink` (no cuisine defaults); `format`,
`alcoholic`, `crossContactChecked` and `absentChecked` are read by lint only.

Row ids are stable: a cut row leaves a gap, and no id is reused. Rows hold
only characters that Unicode 15.0 assigns, so the fold gives the same result
on every runtime from 15.0 on. The validator prints the runtime's Unicode
version and fails on a character that is unassigned there or that
`ASSIGNED_AFTER_15` marks as assigned after 15.0. On a version that list does
not name, it warns and checks against the newest version listed.

Rows with `expect.lint` are catalogue-lint cases; `rules` names the checker's
rule ids they must get, and nothing else. Filter rows on a dish that lint
rejects carry `lintInvalid` (rule ids) and still state the filter result. The
row with `expect.load` must fail to load. `unknownIdOnPurpose` names an id that
is meant to be missing.

## Fixtures

Every row reads ingredient data (`name`, `classes`, `mayContain`, `base`)
from `ingredientsFixture`, and custom entries resolve through
`synonymsFixture`, `wrappersFixture` and `separatorsFixture` (readings R4
and R5), copied from the shipped files at the commit named in `derivedFrom`.
The first two hold exactly what the rows use. `wrappersFixture` is the whole
`wrappers` object of `synonyms.json`: the prefix and suffix words peeled from
an entry that misses. `separatorsFixture` is its whole `separators` list: the
marks and words that cut a list. No script holds a wrapper word or a
separator; both derivations read them from the data.

The fixtures must equal the shipped records. Any difference fails the
validator, unless `deliberateDifferences` lists the ingredient id or synonym
term with a reason; a listed entry that equals the shipped record fails too.
`wrappersFixture` and `separatorsFixture` can list no differences. A
separator must be one ASCII punctuation character or a lower-case word with
one space each side, and no shipped term or wrapper may hold one.
The validator also fails when a shipped term that carries a wrapper word
("nut allergy") means something other than the term it would peel to ("nut"),
and when one wrapper overlaps another ("allergic" and "allergic to"): no row
can pin the longest-first peel until a pair overlaps, so such a pair must come
with rows that do.
So a data change that would move a row fails CI, and the spec owner decides:
copy the records again (`derivedFrom` names the new commit), and fix the rows
whose results move, in the same commit.

`deliberateDifferences` has four lists:

- `ingredients`: fixture-only records (none today).
- `synonyms`: fixture-only terms (today "wheat free", for the first lookup,
  and "surf and turf", for the whole-text lookup before any cut).
- `synonymRows`: rows whose result differs when computed with the shipped
  `synonyms.json`; every other custom row must agree with it.
- `checkerRows`: rows the catalogue checker rejects on purpose (none today),
  each with the exact rule ids it prints and the reason. Any other rule id on
  such a row fails the lint script.

## Decisions

`decisions` lists each point found open (A01 to A42), the decision now in the
spec, and the rows that test it. C1 to C3 began as choices made where the
decisions were silent; the coordinator accepted them. The catalogue merge of
2026-12-11 replaced the adaptable opt-in with the spec's "Ask without": the
decisions it overrode (A15 to A17, A19, A27, C1, C3) are one-line pointers
marked `superseded`, A28 now states main's rule for `sometimes`, and A18 (the
engine's class closure) is gone.
`openQuestions` lists what is still open; it is empty now.

## Checking the file

From `Packages/WSIEKit`:

```
python -I -B Tests/Fixtures/validate_diet_truth_table.py Tests/Fixtures/diet-truth-table.json Catalogue/enums.json Catalogue/ingredients.json Catalogue/synonyms.json
python -I -B Tests/Fixtures/recompute_diet_truth_table.py Tests/Fixtures/diet-truth-table.json Catalogue/enums.json Catalogue/synonyms.json
python -I -B Tests/Fixtures/lint_diet_truth_table.py Tests/Fixtures/diet-truth-table.json Catalogue/tools/dish_check.py
python -I -B Tests/Fixtures/test_diet_truth_table_scripts.py
```

- The validator checks shape, ids and order, that every id, class, preset and
  cuisine exists, that texts match `enums.json`, notice order and the
  fixtures against the shipped files, and that no synonym term carries
  `preset` with a non-empty `classes` or `ingredients`, in the fixtures or the
  shipped file.
  Rule ids must be in the checker's one-dish rule-id list
  (`Catalogue/README.md`). It never raises: a malformed file, row or entry
  prints as `ERROR`.
- The recompute is a second derivation: it applies the spec rules to each
  row's dish and session, or to an entry row's entry, and compares every
  expected value. Custom and entry rows run twice, with the fixtures and with
  the shipped `synonyms.json`.
- The lint script sends every row dish, with its name and aliases, through
  `tools/dish_check.py --lint-dish` and requires exactly the rule ids the row
  names. The name matters: the hidden-ingredient, sentinel and equipment rules
  read it, so a row dish needs a name those rules accept.
- The test script feeds the first three faulty tables, files and copies of
  `synonyms.json`, and fails unless each fault exits 1 with a named error: no
  traceback, and not the validator's last guard. It also fails on any import
  between the scripts but one: the lint script takes the claims it sends the checker from the
  recompute, and the checker judges those claims on its own. The validator and
  the recompute each carry their own reading of the custom-entry steps.

CI runs all four in the `catalogue` job, with the job's `python3`.
