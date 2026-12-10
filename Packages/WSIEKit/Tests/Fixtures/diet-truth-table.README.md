# Diet and allergen truth table

`diet-truth-table.json` lists expected results for the diet and allergen
hard filter. The rows were written by hand from `docs/engine-spec.md` and
`docs/PLAN.md` (origin/main 10c1eca) and from the catalogue vocabulary
(`enums.json`, `ingredients.json` at catalogue-foundations 73adff6). The
author read no implementation, oracle or unit test. A filter, its oracle and
its tests can share one misreading of the spec; this table is meant to catch
that.

## Using it

A test loads each row, fills missing dish fields from `dishDefaults` and
missing session fields from `sessionDefaults`, builds the dish and session,
runs the filter, and compares:

- `passes` and `failedBy`: the active presets (`preset id`) or custom entries
  (`custom:<text as typed>`) that reject the dish.
- `statuses`: every class not listed has the status in `otherClasses`
  (`absent`, or `unknown` for draft dishes).
- `notices`: `null` means not checked (always `null` when the dish fails).
  Otherwise the full list. Compare as a set unless `noticesOrdered` is true.
- `disclosures`: keys into `texts`, in the order shown. `null` means not
  checked (see `disclosuresAmbiguous`).

Rows with `expect.lint` are catalogue-lint cases: the dish gives only diet
fields, and the harness fills the other required schema fields with valid
values. `unknownIdOnPurpose` names an id that is meant to fail lint.

Custom-entry rows use `synonymsFixture` as the synonyms table (reading R4).

## Readings

The spec leaves some points open. Rows that depend on a choice name it in
`assumes`; `readings` explains each one. R1 matters most: the status order
as written makes `adaptable` unreachable, so the table reads `contains` as
coming only from ingredients that are not in `adaptable[].remove`.

The `ambiguous` list holds cases the spec does not decide, each with the
readings in play. No row asserts an answer to them. They need a spec
decision; then they can become rows.

## Spec points that conflict

- Status order: `contains` comes from ingredients and comes first, yet a
  removable ingredient is still an ingredient. Taken word for word,
  `adaptable` can never apply (R1).
- `crossContactNotice` puts the class label mid-sentence; labels start with
  a capital ("…equipment with Fish."). See A22.
- Results the spec gives word for word that may surprise a reader: halal
  passes chicken that shares a grill with pork (SX14), kosher passes salmon
  that shares equipment with shellfish (SX15), halal passes frog legs
  (BD04), and the typed entry "nuts" misses a peanut dish (CU42).

## Checking the file

```
git show origin/catalogue-foundations:Packages/WSIEKit/Catalogue/enums.json > enums.json
git show origin/catalogue-foundations:Packages/WSIEKit/Catalogue/ingredients.json > ingredients.json
python -I -B validate_diet_truth_table.py diet-truth-table.json enums.json ingredients.json
```

The validator checks shape, id order, that every ingredient, class, preset
and cuisine exists, that texts match `enums.json`, and some internal
agreement (for example `passes` against `failedBy`). It computes no expected
result.
