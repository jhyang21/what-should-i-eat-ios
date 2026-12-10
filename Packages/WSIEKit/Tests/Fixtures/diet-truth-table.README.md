# Diet and allergen truth table

`diet-truth-table.json` lists expected results for the diet and allergen
hard filter and the diet rules of catalogue-lint. The rows were written by
hand from `docs/engine-spec.md` ("Diet and allergen model" and
"catalogue-lint") and from the catalogue vocabulary (`enums.json`, and
`ingredients.json` through a frozen copy; see "Ingredient fixture"). The author read no implementation, oracle or unit test.
A filter, its oracle and its tests can share one misreading of the spec; this
table is meant to catch that.

## Using it

A test loads each row, fills missing dish fields from `dishDefaults` and
missing session fields from `sessionDefaults`, builds the dish and session,
runs the filter, and compares:

- `passes` and `failedBy`: the active presets (`preset id`, in preset order)
  and then the custom entries (`custom:<text as typed>`, in entry order) that
  reject the dish.
- `statuses`: every class not listed has the status in `otherClasses`
  (`absent`, or `unknown` for draft dishes). Implied parent classes are
  listed too (crossContact `pork` also gives crossContact `meat` and
  `animal_product`).
- `notices`: `null` when the dish fails; otherwise the full list, in order.
  A `crossContact` item gives the class; its text is `crossContactNotice`
  with `{class}` filled by that class's `sentenceLabel`. An `adaptableNote`
  item gives the removed ingredient and its note.
- `disclosures`: keys into `texts`, plus `customDisclosure` (from
  `enums.json`), in the order shown.
- `customRejected` (when present): entries rejected at input. They are not
  active.

Rows with `expect.lint` are catalogue-lint cases: the dish gives only diet
fields, and the harness fills the other required schema fields with valid
values. `rules` names the broken rules. Filter rows on a dish that lint
rejects carry `lintInvalid` and still state the filter result. The row with
`expect.load` must fail to load. `unknownIdOnPurpose` names an id that is
meant to be missing.

`needsField` names a vocabulary field the row depends on that the catalogue
does not have yet. `openQuestion` points at an entry in `openQuestions`.

Custom-entry rows use `synonymsFixture` as the synonyms table (reading R4).

## Ingredient fixture

Every row reads ingredient data (`name`, `classes`, `mayContain`, `base`)
from `ingredientsFixture`, not from the shipped `ingredients.json` (reading
R5). The rows test rules, so they must not move when ingredient data moves.
A test feeds the filter these records. The fixture holds exactly the
ingredients that rows, decision cases and `synonymsFixture` use, copied from
`ingredients.json` at the commit named in `derivedFrom.ingredientsFixture`.

When the shipped records differ from the fixture, the validator prints one
drift warning per difference and still passes. The spec owner reads them and
refreshes the fixture when a spec example changes, or when a row needs a new
ingredient: copy the records again from the shipped file, update the commit in
`derivedFrom.ingredientsFixture`, rerun both scripts, and fix the spec example
and its rows in the same commit. Drift alone does not call for a refresh.

## Decisions and open questions

`decisions` lists each point the first version found open (A01 to A24), the
decision now in the spec, and the rows that test it. C1 to C3 began as
choices made where the decisions were silent; the coordinator accepted them.
`openQuestions` lists what is still open: A26, where BD04 asserts the literal
reading while the question is raised.

## Checking the file

```
git show origin/catalogue-foundations:Packages/WSIEKit/Catalogue/enums.json > enums.json
git show origin/catalogue-foundations:Packages/WSIEKit/Catalogue/ingredients.json > ingredients.json
python -I -B validate_diet_truth_table.py diet-truth-table.json enums.json ingredients.json
python -I -B recompute_diet_truth_table.py diet-truth-table.json enums.json
```

The validator checks shape, id order, that every ingredient is in the
fixture and every fixture record is used, that every class, preset and
cuisine exists, that texts match `enums.json`, notice order, and that the
vocabulary has every field a `needsField` names:
`allergenClasses[].sentenceLabel`, top-level `classImplies` and top-level
`customDisclosure`. `catalogue-foundations` has all three since 0cfcf67.
Against an older vocabulary, `--allow-missing-fields` turns the missing-field
errors into warnings. The flag belongs to the catalogue merge: the PR that
brings the vocabulary to `main` deletes the flag, here and in CI. The
`ingredients.json` argument is optional and feeds only the drift warnings.

The recompute script is a second derivation: it applies the spec rules to
each row's dish and session and compares every expected value. It reads only
`enums.json` and the table's inputs, the ingredient fixture included. While `enums.json` has no
`classImplies`, it skips the rows tagged with that field and prints how many;
the same catalogue merge removes that skip.

CI runs both scripts in the `linux` job against the vocabulary checked out
with the branch, and prints a note and skips while that vocabulary is not on
`main` yet.
