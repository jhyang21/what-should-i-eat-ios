# questions.json — match grammar

Each question has `id`, `kind` (`pair` | `ternary` | `multi`), `axis`, `stage` (`broad` | `mid` | `specific`), `prompt`, `imageKey`, `reliability` (ε) and `options[]`. Each option has `id`, `role`, `label`, `match`, `reasonPhrase`, and for pair and multi options an `imageKey`.

## Held-back courses

The file's `heldBack` lists the courses the pick leaves out until the diner chooses an option that admits them; today it holds `drink`. An option may add `admits`, the held-back courses that answer lets in: `meal_or_bite` "Just a bite" has `["drink"]` (`docs/engine-spec.md` section 2). The checker fails:

- a `heldBack` course that is not in `enums.json` `courses`, is listed twice, or that no option admits (it could never be offered);
- an `admits` course that is listed twice or is not in `heldBack`;
- an `admits` course that the option's own match does not score as a hit: the match must be `{"in": "course", ...}` naming the course, with `hit` above `miss`.

## Roles

| kind | roles, in order | likelihood (spec §2) |
|---|---|---|
| `pair` | `a`, `b`, `either` | `a`, `b` use their `match`; `either` has `match: null` and uses ν + γ·min(m_a, m_b) |
| `ternary` | `yes`, `no`, `not_sure` | m = the `yes` match. The `no` option's match is always `{"not": <yes match>}`, written out for readers; the engine may ignore it and use 1 − m. `not_sure` has `match: null` |
| `multi` | `choice` × n, then `surprise` | each choice uses its match; `surprise` is `{"const": 1}` |

`pick_cuisine` has `"dynamicOptions": true`: its choices are the candidate groups. At run time the engine keeps the 4 with the highest expected information gain and posterior mass ≥ 3%, plus `surprise`.

## Match expressions

A match evaluates a dish `d` to m(d) ∈ [0, 1]. Every expression is a JSON object with exactly one of these shapes:

| shape | value |
|---|---|
| `{"attr": A, "table": [t0, t1, t2, t3, t4]}` | `table[d.attr[A]]`. `A` is an id from `enums.json` `attributes`. `price` runs 1–4, so `t0` is never read (it repeats `t1`). |
| `{"in": F, "values": [...], "hit": h, "miss": x}` | `h` if the dish has any of `values` in field `F`, else `x`. |
| `{"mean": [e1, e2, ...]}` | arithmetic mean of the sub-expressions |
| `{"min": [e1, e2, ...]}` | smallest sub-expression |
| `{"max": [e1, e2, ...]}` | largest sub-expression |
| `{"not": e}` | 1 − e |
| `{"const": c}` | c |

Fields for `in`:

| `F` | dish value tested | `values` come from |
|---|---|---|
| `format` | `d.format` | `formats` |
| `course` | `d.course` | `courses` |
| `proteins` | any of `d.proteins` | `proteins` |
| `textures` | any of `d.textures` | `textures` |
| `cuisines` | any of `d.cuisines` | `cuisines[].id` |
| `cuisineFamily` | the `family` of any of `d.cuisines` | `cuisineFamilies[].id` |
| `ingredients` | any of `d.ingredients` | ids in `ingredients.json` |

`hit` and `miss` are always written out. Every value must exist in the list its field names; the checker fails an unknown one. A `proteins` list that names both `beef` and `pork` is a meat group and must name every land-animal protein (`beef`, `pork`, `chicken`, `duck`, `turkey`, `lamb`, `goat`, `other_meat`), so a rabbit or venison dish never scores as veggie. `other_meat` is any land-animal meat outside the named ones; a question may count it as meat or land, but must not single it out as one animal. Sub-expressions nest without limit; the bank uses at most two levels.

## Reason phrases

`reasonPhrase` is a lower-case fragment that fits the template "Warm and spicy, and quick enough for a Tuesday lunch": `warm`, `spicy`, `quick`, `a proper treat`. `null` means the answer is never cited (always for `either`, `not_sure`, `surprise`, and for some `no` answers where the absence is not a reason, such as "no soup").

## Axes

Questions that share an `axis` are alternatives: once one is asked, the others are spent (pacing rule "no axis twice"). The eight seed pair axes are `rich`, `temp`, `spice`, `texture`, `price`, `wholesome`, `familiar`, `speed`.
