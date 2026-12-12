# Dish engine spec

The contract for `DishCatalogue`, `DishEngine`, `catalogue-lint` and `wsie-sim` in `Packages/WSIEKit`. Foundation only. Nothing reads the system clock or system RNG: the caller passes `now`, `TimeZone`, region and a seed (`SplitMix64`). Sort dictionary keys before iterating. Same inputs and seed → byte-identical trace.

Approach: a log-space Bayesian posterior over the dishes that pass a deterministic hard filter. Rejected: plain weighted scores (no principled next question or stop), fixed trees (break on noisy answers), on-device ML (no data, not explainable), an LLM picking the dish (not deterministic, cannot guarantee restrictions).

## 1. Catalogue

Source files: `Packages/WSIEKit/Catalogue/dishes/<cuisine>.json`, `enums.json`, `ingredients.json`, `questions.json`, `hidden-ingredients.json`, `sentinels.json`, `synonyms.json`, `coverage.json` (lint only). `catalogue-lint --merge` writes `catalogue.json` into the `DishCatalogue` resources.

Launch size: about 400 dishes, 24 cuisines, US market. Tier A = 12 cuisines × 20–30 dishes; Tier B = 12 × 8–12. Coverage tests, not headcount, guard breadth:

- every meal slot × each of {vegetarian, vegan, gluten-free} has ≥ 12 eligible food dishes: drinks never count; mains, sides and snacks count (in the afternoon, sides, snacks and desserts), each passing strictly or *adaptable* ("Ask without"). The floor, the counted courses and any one-cell exception (a lower floor with an owner and the condition that removes it) live in the catalogue's `coverage.json`, a lint file outside the app bundle (Catalogue `README.md`, `coverage.json`)
- every slot has ≥ 6 cuisines
- every Tier A cuisine has ≥ 3 food formats (`drink` not counted), and dishes at price ≤ 2 and ≥ 3

### Dish

This table gives what each field means. The record shape the app decodes, with types and optional fields, has one statement: the Catalogue `README.md` section "Record shape", which the lint self-test holds to the data.

| Field | Values |
|---|---|
| `id` | slug `^[a-z0-9-]+$`, unique, stable |
| `name`, `aliases[]` | display text |
| `cuisines[]` | 1–2 of the `Cuisine` enum |
| `course` | main · side · snack · dessert · drink |
| `format` | bowl · noodles · noodle_soup · soup · rice · handheld · plate · salad · bread · shareable · pastry · drink (course `drink` ⇔ format `drink`) |
| `slots` | weight 0…1 per breakfast, brunch, lunch, afternoon, dinner, late; at least one ≥ 0.5 |
| `attr` | integers 0–4: `temp`, `spice`, `rich`, `fresh`, `familiar`, `speed`, `comfort`; `price` 1–4 |
| `textures[]`, `proteins[]` | enums. `other_meat` is any land-animal meat that is not beef, pork, chicken, duck, turkey, lamb or goat (rabbit, venison, bison, camel). A question may count it in a meat or land group, and every group that names both beef and pork must name it. A question must not single it out as one animal, and it never counts as veggie. |
| `seasons` | multiplier 0.5–1.5 per season, default 1 |
| `popularity` | 0…1 |
| `availability` | 1–5, how easy to find nearby in the US |
| `ingredients[]` | ids from `ingredients.json`; the typical restaurant recipe |
| `mayContain[]` | classes the recipe sometimes carries (some kitchens add it) |
| `crossContact[]` | classes reached through shared equipment (fryer, grill, wok, tandoor, scoop, tray) |
| `adaptable[]` | `{remove: [String], ask, note, sources?: [String]}`: items a diner can ask the kitchen to go without; each `remove` id is a listed or `sometimes` id; `ask` is `leave_off` or `kitchen_version` (`enums.json` → `asks`); `leave_off` removes exactly one id; `sources`, named US restaurants, only and always with `kitchen_version`. `remove` is a list for both asks, so the record has one shape. See "Ask without" |
| `absentChecked[]` | ingredient ids the author confirms are not in the typical recipe, or, for kitchen practice (the fat, the stock), judges so |
| `claims[]` | double entry: exactly the preset ids the dish passes, no more and no fewer; lint fails on any difference |
| `search` | `{term, alt[], fallback}`; `term` ≤ 4 words and specific; `fallback` a cuisine or category |
| `imageKey` | `dish/<id>` |
| `blurb` | ≤ 80 characters |
| `review` | `{status: draft|approved, commit, fingerprint, allergenReview, panel}`; the last four are null on a new draft, and an approved dish has `commit` and `fingerprint` |
| `sometimes[]` | ingredient ids some kitchens add; their classes and their own `mayContain` give **mayContain**, or **adaptable** when one `adaptable` entry removes every item that brings the class (the status order below). Optional |
| `sources[]` | `{kind, for: [id], source}`: pages the editor read for a side plated with the dish; `kind` from `enums.json` → `sourceKinds` (`us_menu`: a US restaurant's own menu); `for` names listed or `sometimes` ids. A `sometimes` id whose ingredient record names a dish (`dish`) needs an entry of a kind with `provesSide`. Read by lint only. Optional |
| `equipment[]` | equipment rule ids (`hidden-ingredients.json` → `equipmentRules`) the dish is cooked on, besides those an ingredient's `equipment` brings (lint rejects a repeat); required, may be empty. For each such rule the dish carries every class it `shares` for the dish's cuisines in its recipe or in `crossContact`, or names the rule in `crossContactChecked`; a rule's name keywords cross-check the list |
| `crossContactChecked` | `{equipmentId: [class]}`: the author checked that the recipe already carries every class the rule shares. The list must equal the rule's current shares for the dish's cuisines, so widening a rule reopens the check; not allowed when `crossContact` holds any of them. Optional |
| `alcoholic` | drinks only, and every drink: `true` exactly when a listed ingredient (removable ones included) has `beverageAlcohol: true`, else `false`; lint rule `drink`. A `sometimes` spirit does not make it `true`, on purpose: the field says what the drink is as typically served, and the diet side is already covered, since that spirit's `alcohol` class reaches mayContain and filters |

```json
{"id":"pho-bo","name":"Pho bo","aliases":["beef pho"],"cuisines":["vietnamese"],"course":"main","format":"noodle_soup",
 "slots":{"breakfast":0.6,"lunch":1,"dinner":0.8,"late":0.4},
 "attr":{"temp":4,"spice":1,"rich":2,"price":2,"fresh":3,"familiar":3,"speed":3,"comfort":4},
 "textures":["soupy"],"proteins":["beef"],
 "ingredients":["rice_noodle","beef","beef_bone_broth","fish_sauce","thai_basil","lime","bean_sprout"],
 "mayContain":[],"crossContact":[],"equipment":[],"adaptable":[],"absentChecked":["pork_bone_broth","pork","pork_stock","vietnamese_pork_stock"],"claims":["egg_free","shellfish_free","sesame_free","halal"],
 "seasons":{"winter":1.3,"summer":0.8},"popularity":0.8,"availability":4,
 "search":{"term":"pho","alt":["vietnamese noodle soup"],"fallback":"vietnamese"},
 "imageKey":"dish/pho-bo","blurb":"Fragrant beef broth over rice noodles",
 "review":{"status":"approved","commit":"<commit>","fingerprint":"<sha256>","allergenReview":"<round id>","panel":"<run id>"}}
```

### Diet and allergen model

The vocabulary files under `Packages/WSIEKit/Catalogue/` are the source of truth; `README.md` there holds the full rules. This section states what the engine and lint must do with them.

**What the catalogue promises.** A dish's defining ingredients and their plain classes are right: steak is meat, a shrimp dish has shellfish, a cheese dish has dairy, a wheat bun has gluten. Lint holds that (`proteins`, the `sentinels.json` words, `claims` and `claims-unclaimed`), and two checks hold it apart from the preset rules: a dish whose ingredients or protein give meat, poultry, fish or shellfish never passes or claims vegetarian or vegan (`obvious-flesh`), and a name or alias that says a `synonyms.json` term carries what the term promises, as contains (adaptable counts) or may-contain (`name-term`): every class all its ingredients share, and one of its own classes. A longer term that holds it wins ("cow milk" is not "cow"), and a declared miss goes in `sentinels.json` `nameTermExceptions`. A second script, `tools/obvious_check.py`, shares no code or word list with the checker: it reads only names, aliases, proteins and claims, and CI fails when a dish named for meat, poultry, fish or shellfish claims vegetarian or vegan, or one named for cheese, egg, tofu, sesame, peanut, fish or shellfish claims the matching free-from preset. What one kitchen does that another does not (lard in a tortilla, beef fat in the fryer, a stock cube in the rice, which brand of base) is not promised: a quick judgment sets it, it never blocks a diet claim, and the standing line "typical recipe; confirm with the restaurant" covers it (owner direction 2026-12-11). By the same direction, approval rests on a model review: the allergen review a dish is approved on is a model's audit of these obvious facts, no human checks each dish, and the user confirms with the restaurant.

Authors never set diet flags. Each vocabulary ingredient carries classes, e.g. `fish_sauce → [fish]`, `ghee → [dairy]`, `worcestershire → [fish, gluten]`, `honey → [animal_product]`. An ingredient may also carry `base: true` (stocks, broths, sauces, pastes, fats, doughs, batters): a cook cannot leave it off the plate; only a kitchen that makes the dish without it can (`kitchen_version`).

Classes (21, from `enums.json` → `allergenClasses`): `gluten, dairy, egg, peanut, tree_nut, soy, fish, shellfish, sesame, meat, poultry, pork, beef, alcohol, animal_product, blood, nonkosher_fish, nonkosher_meat, animal_rennet, animal_fining, other_animal`. Each ingredient record already carries the parent classes `classImplies` names (pork → meat → animal_product; animal_rennet → dairy); lint checks it, and the engine adds nothing. `meat` = flesh of any land animal other than poultry, including reptiles, amphibians and insects. Alcohol from natural fermentation (soy sauce, miso, vinegar) is not counted.

Per dish and class the status is the first that applies: **adaptable** (every item that brings the class, as one of its classes or its own `mayContain`, listed or `sometimes`, is named in the `remove` of one single `adaptable` entry, and neither the dish's `mayContain` nor its cuisine defaults hold the class) → **contains** (derived from ingredients) → **mayContain** (authored, plus `cuisineMayContain` in `enums.json`, plus any `mayContain` an ingredient carries, plus the classes of `sometimes` ingredients) → **crossContact** (authored) → **absent** (only when `review.status == approved`) → **unknown**. A dish with `course: drink` takes no `cuisineMayContain` defaults: they stand for the nuts and seeds a cuisine cooks with. A drink's own ingredients still count.

**mayContain** fails every restriction that excludes the class. **crossContact** fails only restrictions with `allergy: true`; the others pass, and the result carries the `crossContactNotice` from `enums.json` with the class filled in. A class may not sit in both fields of one dish, and neither field may name a class the dish already gets from an ingredient, a `sometimes` ingredient, an ingredient's `mayContain` or a cuisine default; lint enforces both. For `excludesTogether` pairs, crossContact counts as absent under non-allergy restrictions (notice only). **unknown** fails every restriction. `crossContactNotice` is a top-level string in `enums.json` with a `{class}` placeholder, filled with the class label.

Restrictions are data (`enums.json` → `restrictions`), 12 presets. The engine hard-codes none of them. Fields:

| Field | Meaning |
|---|---|
| `excludes[]` | classes; the dish passes only when each is **absent**, or **crossContact** for a restriction without `allergy: true` |
| `excludesTogether[][]` | class pairs; the dish fails when both classes of a pair are anything but **absent** (kosher: meat+dairy, poultry+dairy, meat+fish, poultry+fish) |
| `allergy` | true → the dish is never *adaptable* for it |
| `adaptableAllowed` | true (vegetarian, vegan) → a dish that fails may be *adaptable* ("Ask without"); false for every other preset |
| `searchQualifier` | word added to the place search |
| `disclosure` | text shown with every result while the restriction is active |
| `note` | settings-screen text on what is not counted |
| `notices[]` | `{class, text}`; shown when that class has any status other than absent on the picked dish; never filters (vegetarian, halal and kosher + `animal_rennet`; vegetarian and vegan + `animal_fining`; kosher + `alcohol`). It also shows on `unknown`, the status of every class on a draft dish; that is acceptable only because the bundle holds approved dishes only (`dish_check.py --ship`) |

Presets: vegetarian, vegan, gluten_free, dairy_free, egg_free, soy_free, fish_free, shellfish_free, sesame_free, nut_free, halal, kosher.

**Certification.** The catalogue never states or denies certification. A `halal` or `kosher` claim means only that the typical recipe passes that preset's classes. No name, alias, blurb or search term says "certified", "halal" or "kosher" (lint `copy`), and a review finding that asks for certification is rejected (`certification_outside_catalogue` in `reviews/findings.json`). Halal and kosher exclude by class only, like every preset, and carry standing text: halal's `disclosure` says meat is halal only if the restaurant says so, kosher's says meat, wine and cheese are kosher only if certified, and kosher's `alcohol` notice says wine and grape products need certification.

An ingredient's `beverageAlcohol: true` marks alcohol sold and drunk as a drink and needs the class `alcohol`; flavourings and cooking products (extracts, cocktail bitters such as angostura, mirin, salted cooking wine) leave it off.

**Ask without.** The status `adaptable` never passes a restriction, and claims ignore it. For a restriction with `adaptableAllowed` (vegetarian, vegan), a dish that fails is *adaptable* when removing the items of one `adaptable` entry (from `ingredients` and `sometimes`) makes it pass, judged as above while every other entry's classes still fail. The result carries the first such entry in record order. Vegetarian and vegan show *adaptable* dishes by default, with the ask line. The app shows, beside the standing "typical recipe; confirm with the restaurant": for `leave_off`, "Usually made with {item}. Ask for it without." ("Sometimes made with" when the item is a `sometimes` id); for `kitchen_version`, "Ask for the {restriction} version." No output calls an *adaptable* dish vegetarian or vegan. A dish that needs two entries is not *adaptable* (lint keeps that from the data); a class that two entries bring between them takes its usual status. Allergy presets, halal and kosher never ask, nor does a custom class, ingredient or miss. A custom entry result that resolves to a preset term with no peel is that preset (step 5 of "Custom free-text entries"), asks included: typed "vegan" asks as the switch does. With several restrictions active, the dish shows as *adaptable* only when every one it fails can ask and one entry answers them all; otherwise it is not shown.

Lint: an ask with `atPlating` (`leave_off`) answers no hidden-ingredient rule; an ask without `allowsBase` (`leave_off`) never names a `base` ingredient (the ingredient's flag, not a list of names); an ask without `manyItems` removes one id; `kitchen_version` needs at least `minSources` (2) sources, each a different US restaurant with its city and its own menu address; each entry alone makes the dish pass vegetarian or vegan; every id of an entry is needed for that; no restriction has both `adaptableAllowed` and `allergy`.

#### Custom free-text entries

The rule for an entry the user types (`synonyms.json`). Every count and every match below is in Unicode scalars, never in user-perceived characters (Swift `Character`): work on `unicodeScalars`, and compare texts scalar by scalar, never with `String ==`, which treats canonically equivalent texts as equal. The fold uses the Unicode data of the runtime (case folding, decomposition, general categories, White_Space). The truth-table rows pin the results, and they use only characters whose relevant properties are the same from Unicode 15.0 on: the truth-table validator fails a row that holds a character assigned after 15.0.

0. Before anything else, remove every format character (general category Cf, such as U+200B zero-width space and U+FEFF) from the entry. In the steps below, "the entry as typed" means the entry after this removal. The session keeps the entry as the user stored it, and `failedBy` uses that stored form.
1. Normalize (the **fold**), in this order: full Unicode case folding (CaseFolding.txt statuses C and F, never T; so "ß" becomes "ss" and "İ" becomes "i" plus a dot mark); Unicode NFKD; remove every nonspacing mark (general category Mn), which folds accents ("jalapeño" → "jalapeno"), and every format character (general category Cf), anywhere in the text (step 0 already removed them from an entry; dish names in step 6 still need it); the **trim**: remove every scalar at either end that is White_Space or punctuation (general category P: Pc, Pd, Ps, Pe, Pi, Pf, Po), then replace each inner run of White_Space with one space (the Unicode property only: U+001C to U+001F are not White_Space, though some platforms' split treats them so). The trim tests each scalar alone. Symbols (category S), enclosing and spacing marks (Me, Mc) and inner punctuation stay: "Peanuts:" and "(peanuts)" fold to "peanuts"; "peanuts+", "pea.nuts" and "peanuts." followed by U+20DD keep their "+", "." and "." (each then misses whole); "cow's milk" keeps its apostrophe and "-free" folds to "free". Case folding is not lower-casing: "Weißwurst" folds to "weisswurst", not "weißwurst". Implement these four operations as written rather than trusting a platform's built-in case- or accent-insensitive option, which may treat "ß" or "İ" differently; the truth table pins "ß" and "é".
2. Look up the folded text in the `synonyms.json` terms (a lookup on text under 2 scalars is a miss without a search; see step 4). Only on a miss, peel wrapper words one at a time and look up again after each peel. The words come from `wrappers` in `synonyms.json` (`prefixes` and `suffixes`), never from code or this text; a new phrasing is a data change. Each peel removes the longest prefix that the text starts with, followed by a space; when no prefix matches, the longest suffix that the text ends with, preceded by a space unless the suffix starts with "-". A wrapper matches only with text beside it, so no peel leaves nothing. Apply the trim after each peel. A term that carries `preset` is a hit only on the text before any peel: a peel never stops at it, so after a peel (a wrapper here, or a separator word in step 3.2; every peel counts, on purpose) it counts as a miss and peeling goes on. A term that carries `preset` carries no non-empty `classes` or `ingredients` (a term may carry both of those); the truth-table validator checks this, since they would be lost with the preset term after a peel. Stop at a hit or when no wrapper matches; the text left is the **peeled text**. So a term that holds a wrapper word ("nut allergy", "no pork") is never peeled; "allergic to peanuts" resolves at "peanuts" and "dairy-free allergy" at "dairy" (after a miss on "dairy-free"); "peanutallergy" and "-free" miss. A wrapper negates and a preset names a diet to keep, so "no vegan", "no veg", "veg free", "no halal" and "no kosher" never apply a preset: each ends as a miss on its peeled text ("vegan", "veg", "halal", "kosher"), shown as not recognised; "vegan and" and "and vegan" miss too; "vegan" typed alone still applies the vegan preset.
3. Lists, only when steps 1 and 2 miss on the whole entry. Otherwise the entry has one result, from steps 1 and 2 on the whole entry. The separators come from `separators` in `synonyms.json`, never from code or this text. Each separator is one ASCII punctuation scalar, or one lower-case ASCII word with one space before it and one after (a **separator word** is that word without its spaces, such as "and"); the catalogue lint and the truth-table validator check this shape, and it means that at most one separator can match at any place.
    1. Cut. Scan the entry as typed from its first scalar. At each place, a separator matches when its scalars match the entry's scalars from that place on, one by one: a separator letter matches the same letter in the entry, or its upper-case form A to Z; a separator space matches a run of one or more White_Space scalars and uses up the whole run; any other scalar matches only itself. Where a separator matches, the text before the place ends a part, the next part starts where the match ends, and the scan goes on from there; elsewhere, move on one scalar. Each part is a range of the entry as typed. An entry with no separator is one part.
    2. Check each part as its own entry through steps 1 and 2, where the peel in step 2 also takes each separator word as both a prefix and a suffix. A wrapper peeled from one part does not carry to any other part: a part looked up with no peel resolves to a preset term whatever the other parts peeled or dropped.
    3. Drop each part whose fold is empty, a wrapper (a suffix's leading "-" removed) or a separator word. If no part is left, the entry has one result, from steps 1 and 2 on the whole entry.
    4. A kept part is **short** when step 2 ends in a miss and its peeled text has fewer than 3 scalars. Join each run of consecutive short parts (consecutive among the kept parts) into one part: the range of the entry as typed from the start of the run's first part to the end of its last part, with the separators and dropped parts between them. Check the joined part through steps 1 and 2 with the separator-word peel, as in 3.2, and never cut it again.
    5. The entry's results are the kept parts in entry order, each joined run in the place of its parts. A result resolves to a term that carries `preset` only when its own lookup peeled nothing (step 2); peels in other parts and dropped parts do not matter. Applying a preset only hides more dishes, so a negation meant for the whole list errs to hiding, never to showing. Each result goes through steps 4 to 6. So "allergic to peanuts and tree nuts" gives "peanuts" and "tree nuts"; "peanuts and/or tree nuts" gives "peanuts" and "tree nuts"; "peanuts and" gives "peanuts"; "allergic to: peanuts" gives "peanuts" (the part "allergic to" is dropped); "dairy, eggs" gives "dairy" and "eggs"; "PB&J" cuts into "PB" and "J", both short, which join into "PB&J", a miss; "PB&J, durian" gives the misses "PB&J" and "durian"; "PB&J and" joins into "PB&J and", which peels to the miss "pb&j"; "peanuts, ox" gives "peanuts" and a rejected "ox"; "ox, PB, peanuts" gives the miss "ox, pb" and "peanuts"; "dairy，eggs", with a full-width comma, is not cut and misses whole; "no: vegan", "no, kosher", "avoid: halal" and "veg/free" apply the vegan, kosher, halal and vegetarian presets; "no halal or kosher" gives the miss "no halal" and applies kosher; "no peanuts, vegan", "gluten free and vegan", "gluten-free, vegan", "vegan/-free", "sesame allergy, vegan" and "vegan, peanuts and" apply the vegan preset beside their other results; "no vegan or vegetarian" gives the miss "no vegan" and applies vegetarian; "no: peanuts" and "no beef or pork" resolve every part.
    6. The catalogue lint keeps separators out of every term and wrapper and keeps every term from being a separator word or a wrapper, so a term is never cut apart or dropped inside a list. Every result acts under its entry's label: `failedBy` names `custom:<entry as stored>` once.
4. Two length floors, in scalars. A lookup (step 2, before or after a peel) searches only text of at least 2; shorter text is a miss without a search. A miss becomes a substring exclusion only when its peeled text has at least 3. So a known entry of 2 or more scalars resolves at any lookup ("gf" resolves), while "no", "ox" and "no ox" miss and are rejected. A rejected result never becomes an exclusion, shows no notice and does nothing. An entry whose results are all rejected is rejected: it is refused at input and counts as not active.
5. A hit yields any of: `ingredients` (ids; exclude every dish that lists any of them, removable or not, or carries one in `sometimes`), `classes` (one or more; exclude like an allergy preset, so mayContain, adaptable, crossContact and unknown fail), `preset` (apply that preset whole, so "kosher" gets `excludesTogether`). A preset hit counts as that preset for notices, cross-contact notices, disclosures and the ask ("Ask without"): typed "vegan" asks, typed "peanuts" never does. It keeps its own label: when it fails a dish, `failedBy` names the entry (`custom:<entry as stored>`), not the preset id, so the user sees what they typed.
6. Any other miss (a peeled text of 3 scalars or more) becomes a substring exclusion with the peeled text on the dish name, its aliases, and the names of every listed ingredient (kept or removable) and every `sometimes` ingredient, each folded as in step 1.
7. The restrictions screen follows this step. It checks each entry when the user enters it, with `Engine.checkEntry` (§9), which runs steps 0 to 4 without a session and returns one `EntryPart` per result of step 3, in order, so the screen shows which results it recognised. A hit shows as recognised, with the term it matched. A miss whose peeled text has 3 scalars or more shows at once as not recognised, with the custom miss text ("We can't check 'X'. Confirm with the restaurant.", X being the result's range of the entry as typed, with White_Space trimmed at both ends). That result stays active and still works as in step 6, and every passing dish still carries its notice. A rejected result shows as rejected; a rejected entry is refused at input. The screenshot tour has the state `restrictions.customNotRecognised`. The filter resolves entries exactly as `checkEntry` does: a result it calls recognised never gives a custom miss notice, and one it calls not recognised always gives one on a passing dish.

The test for any future change to these steps: a new edge case gets a new rule only if, without one, an entry would be silently weaker than its pieces typed alone, or would silently resolve to the wrong class. Anything that ends as a loud miss (shown as not recognised at entry) is pinned as a truth-table row and left as it is. A part dropped in step 3.3 (a bare wrapper or separator word) is not a piece for this test.

#### Notices and disclosures

A shown dish carries `notices`: a dish that passes, and a dish shown as adaptable ("Ask without"), by the same rules, where a status of **adaptable** counts as anything but **absent**. In this order:

1. Restriction notices: for each active preset in preset order, each `notices[]` entry whose class is anything but **absent**. Each distinct text appears once, at its first place.
2. Cross-contact notices: one per class, in `allergenClasses` order, for each class that an active preset names in `excludes` or in an `excludesTogether` pair and that the dish lists in `crossContact`, whatever status ranks first: a class that is **adaptable** and also in `crossContact` keeps its notice, since leaving the item off does not clean the shared grill or fryer. Custom class entries never add one: they fail every class they name that is not **absent**, so the dish does not pass. The text is `crossContactNotice` from `enums.json` with `{class}` filled by that class's `sentenceLabel` (the lower-case form for use mid-sentence), not its display `label`. A class no active restriction names gets no notice.
3. Custom miss notices: one per distinct X, at its first place, in entry order and then result order: "We can't check 'X'. Confirm with the restaurant.", X being the result's text as in custom entries step 7. X values are compared scalar by scalar: two results with the same X give one notice; "Durian" and "durian" give two, and so do "café" typed with U+00E9 and with "e" plus U+0301.

`disclosures` is a separate list: each active preset's `disclosure` once per distinct text, in preset order (a custom entry that resolves to a preset counts as that preset); then, when any custom class, ingredient or miss result is active, `customDisclosure` from `enums.json`, once. With nothing active the list is empty. No API has a boolean "safe".

An ingredient id missing from `ingredients.json` is a catalogue load error, never a filter case.

Name matching for sentinels and hidden-ingredient `nameKeywords` (lint): fold accents; whole words; plurals `s`, `es`, `y → ies`; past forms `ed`, `d`, `y → ied`; exception phrases win. Sentinel, hidden-rule, equipment-rule and counter-choice keyword and exception lists store each entry in normal form, once, and never a plural or past form of another entry in the same list (lint).

### `catalogue-lint` (any error fails the build)

The catalogue checker (`Catalogue/tools/dish_check.py`, a stand-in until the Swift `catalogue-lint` exists) and the READMEs beside it own the lint rules. Where this list and the checker differ, the checker wins and this list is fixed. Rule ids in parentheses are the checker's; each error prints as `file: dish id: rule id: message`. The diet truth table runs every row dish through the checker, and a row that expects a lint failure names the rule ids it must see.

1. Schema, enums, ranges, unique ids.
2. Every ingredient id exists.
3. Every `claims` entry matches the derived status ("vegan" + `fish_sauce` is an error).
4. Sentinel words: if name, aliases or blurb contains shrimp, prawn, bacon, anchovy, paneer, butter, cheese, satay, katsuobushi, lard, ghee and the other words in `sentinels.json`, the matching class must be present.
5. Hidden-ingredient table (`hidden-ingredients.json`): Thai curry → fish sauce or shrimp paste; Japanese broth → dashi; kimchi → fish; Caesar → anchovy; refried beans → lard; etc. Each `require` group passes when the dish lists one of its ids as an ingredient, or when every id in the group is accounted for: named in `absentChecked` or `sometimes`, or every class the id contains or may contain (its `classes` and its own `mayContain`; `animal_product` included, since the implied-class lint makes every animal class bring it) is a contains or may-contain status of the dish from any source (ingredients, `sometimes`, the dish's `mayContain`, an ingredient's own `mayContain`, cuisine defaults), less classes an `adaptable` entry removes. An id with no classes is accounted for only by name. An item an ask with `atPlating` removes (`leave_off`) answers no rule, in `ingredients` or `sometimes`. `accountingExceptions` lists, per record, dishes held past the classes a twin stock, a coarse record or a pending review ruling adds, with owner and removal condition; an entry that accounts for nothing fails lint. A rule with `noAbsentCheck: true` names an ingredient that defines the dish (gazpacho's bread, pho's broth): `absentChecked` accounts for none of its ids; put the ingredient in `sometimes` when some kitchens leave it out. Full rule: Catalogue `README.md`, `hidden-ingredients.json`.
6. Shipped dishes have `review.status == approved`.
7. Search term rules.
8. Sanity: soups `temp ≥ 3`; frozen desserts `temp == 0`; a drink has course and format `drink`, and nothing else does (`drink`).
9. Warnings: near-duplicates (similarity > 0.95 in a cuisine); questions with P(yes) < 5% over the catalogue.
10. Coverage tests above.
11. Diet fields, read as if the dish were approved:
    - `sometimes` ids are distinct, exist, and are in neither `ingredients` nor `absentChecked` (`sometimes`).
    - `mayContain` never names `meat`, `poultry`, `pork`, `beef`, `fish`, `shellfish`, `nonkosher_fish`, `nonkosher_meat` or `other_animal` (`may-contain-named`); the dish names the ingredient in `sometimes` instead, so a typed ingredient can exclude it.
    - Neither `mayContain` (`may-contain`) nor `crossContact` (`cross-contact`) repeats a class the dish already gets, implied parents included, from a kept ingredient, an ingredient's own `mayContain`, a `sometimes` ingredient or a cuisine default; and no class sits in both fields.
    - Wherever a class appears (an ingredient's `classes` or `mayContain`, a dish's derived status), every class it implies is there at the same status or a higher one (`implied-class`).
    - `adaptable` entries follow the lint in "Ask without" above (`adaptable` and the `adaptable-*` rule ids).
    - A dish whose name or alias names a `base` ingredient lists it, unless the dish already carries every class it brings (`composite`).

Authoring: a drafter writes one cuisine; lint runs; a second, adversarial reviewer checks every allergen field and writes a diff; the owner spot-checks a sheet at the TestFlight checkpoint.

## 2. Questions

About 40 in `questions.json`: `id`, `kind`, `axis`, `stage` (broad · mid · specific), `prompt`, `options[]` each with a match table, `imageKey`, `reasonPhrase` per answer, `reliability` ε (default 0.12). The file's `heldBack` [course] lists the courses the pick leaves out until the diner chooses an option whose `admits` [course] names them: today `drink`, admitted only by `meal_or_bite` "Just a bite". The lint rules for both are in the Catalogue `questions.README.md`.

Each option has a match m(d) ∈ [0,1], usually a lookup on an ordinal attribute (spicy: `[0, .1, .5, .9, 1]`).

**Ternary** (yes / no / not sure), normalised over the three:

- u_yes = ε + (1−2ε)·m
- u_no = ε + (1−2ε)·(1−m)
- u_ns = ν·(1 + β·4m(1−m)), ν = 0.15, β = 0.5

After "not sure" the axis is marked indifferent: never asked again, never cited.

**Pair** (A / B / either): P(A|d) ∝ ε + m_A; P(B|d) ∝ ε + m_B; P(either|d) ∝ ν + γ·min(m_A, m_B), γ = 0.5.

**Multi-choice** (cuisine family, protein, format, plus "surprise me"): P(oᵢ|d) ∝ ε + mᵢ(d); "surprise me" is constant. Cuisine options are built at run time: greedily pick 4 groups that maximise expected information gain, each with posterior mass ≥ 3%.

Seed the pair axes from the prototype's swipe deck: Light/Hearty, Warm/Cold, Mild/Spicy, Soft/Crunchy, Affordable/Treat, Healthy/Comfort, Classic/Adventurous, Fast/Don't mind waiting.

## 3. Engine

All in log space over D′ = hardFilter(D).

**Prior**

log π(d) = log pop(d) + α·log(avail(d)/5) + log slot(d,t) + w_dow·dow(d) + log season(d) + weather(d) + personal(d) − rep(d)

- Slot from local time: breakfast 05–10, brunch 10–12 (weekends), lunch 11–14:30, afternoon 14:30–17, dinner 17–21:30, late 21:30–05. Blend linearly within ±45 min of a boundary; floor 0.05.
- dow: weekend boosts brunch and price ≥ 3.
- Season: month + hemisphere from the region (default northern).
- weather(d) = w_wx·(temp(d)/4 − 0.5)·clamp((15 − T°C)/15, ±1); zero when temperature is nil (P0 always passes nil).
- rep(d) = λ_rep·e^(−Δdays/10)·(1 − 0.6·fav(d)) for the same dish, half that for the same family (cuisine + format); plus a 12-hour decaying penalty for dishes shown and not acted on.

**Update:** log w(d) += τ·log P(a | q, d); normalise with log-sum-exp. τ = 1.

**Next question:** score(q) = EIG(q) / seconds(q) × pacing(q); EIG(q) = H(p) − Σₐ P(a)·H(p|a). Seconds: pair 2.0, ternary 2.5, multi-choice 4.0. Ties within 5% break by the seeded RNG.

**Pacing:** first question is a broad pair; no axis twice; at most 2 of the same kind in a row; at most 1 cuisine question; × 0.7 for repeating last session's opener.

**Stop** (after at least 2 questions) when any holds: p₁ ≥ 0.35 and p₁/p₂ ≥ 1.5 · mass of the diverse top-4 ≥ 0.70 · best score < 0.05 bits/s · 6 questions asked.

**Alternatives:** primary = argmax p. Three more by maximal marginal relevance: argmax λ·p̃(d) − (1−λ)·max_s sim(d,s), λ = 0.7. sim = weighted cosine over `attr` + Jaccard on cuisine, format, protein. None with sim > 0.85 to a chosen dish; none in the primary's family. One slot is a **wildcard**: a cuisine not accepted in 30 days whose match with every answer is ≥ 0.5.

**Reason:** contribution cₖ = log P(aₖ|d*) − log Σ p_prev·P(aₖ|·). Cite at most 2 answers with c > 0 and m ≥ 0.6, plus the strongest context factor (slot, favourite, "not had in a while"). Templates only: "Warm and spicy, and quick enough for a Tuesday lunch." Each alternative gets a contrast line from its attribute difference ("Lighter", "Same feel, Korean").

**Tunable** (one `EngineConfig` struct): ε, ν, β, γ, τ, α, w_dow, w_wx, λ_rep, λ, stop thresholds, question cap.

## 4. Instant mode

Take the prior; temper to p^(1/T), T = 0.7; keep the top 30; sample with the seed (production seed = hash of day + counter). Hard rules: none of the last 3 dishes shown; no family repeat within 24 hours. Reason from context factors ("Lunchtime, and you liked Thai last week").

## 5. Refinement

Acts on the live posterior; keeps an undo stack.

- **Not this:** exclude d* for the session; log w += −1.0·sim(d, d*).
- **Lighter / cheaper / less spicy / warmer:** virtual ternary "yes" with m(d) = σ(s·(x* − x(d))), ε = 0.05, and × 0.1 on dishes with x ≥ x*. If nothing is strictly better, return `.noStrictImprovement` with the closest dish.
- **More like this:** log w += η·sim(d, d*); exclude d* and sim > 0.95.

The reason cites the operator ("Lighter than the ramen").

## 6. Learning

Stored by the app (the engine takes the log as input): append-only events `{dishId, type, timestamp, slot, mode}`, at most 1,000 or one year.

Signals: confirmedEaten +1.0 · saved +0.8 · directions +0.7 · accepted +0.5 · rejected −0.6 · impression 0. Impressions count only after the dish is on screen; accepted = explicit tap.

Recomputed from the log at session start:

θ̂_f = Σ rₑ·x_f(dₑ)·e^(−age/90d) / (n₀ + Σ e^(−age/90d)·x_f(dₑ)), n₀ = 3

for features (cuisine, format, protein, attribute buckets) and per dish. A rejection weighs 1.0 on the dish, 0.3 on its features.

personal(d) = clip(w_p·mean_f θ̂_f + w_d·θ̂_d, ±1.2), w_p = 1.0, w_d = 1.2. Favourite = eaten ≥ 2 times, no rejection.

Cold start: personal = 0. Bubble guards: the clip, decay, the wildcard slot, instant-mode sampling. Reset taste = delete the log (restrictions stay). Forget dish = delete that dish's events.

**P1 hook (define, do not wire up):** `CravingIntent` plain struct; each field becomes a virtual answer with ε = 0.15; a keyword parser stub using question synonyms, negation within 2 tokens.

## 7. Offline evaluation — `swift run wsie-sim --seed 42`

2,000 simulated users, each with a hidden target t drawn from the context prior at a random local time. Acceptable set A(t) = {d : sim(d,t) ≥ 0.8}. The simulator's answer noise differs from the engine's model: ε_sim ∈ {.05, .15, .25}, "not sure" 10–20%, perceived attributes off by ±1 with probability 0.2. Users have a latent taste vector for the learning tests.

Gates live in `eval-thresholds.json`. Starred values are set from the first baseline run, then ratcheted (no regression > 2 points).

| Check | Gate |
|---|---|
| Restriction violations: all 2¹² preset combinations × random custom entries × every mode and refinement | **exactly 0** |
| Median questions / 90th percentile | ≤ 5 / ≤ 6 |
| Primary in A(t) at ε = .15 | ≥ 55%* |
| Primary or an alternative in A(t) | ≥ 80%* |
| Instant: same dish within 3 picks; same family within 24 h | 0; 0 |
| Instant: distinct dishes per 20 picks; picks with slot fit ≥ 0.5 | ≥ 15; ≥ 90% |
| Alternatives: near-duplicate pairs; mean pairwise similarity | 0; ≤ 0.6 |
| Learning: lift after 10 sessions with feedback | ≥ 10 points* |
| Learning: an off-top-3 cuisine is shown | ≥ 1 in 5 sessions |
| Refinement: strictly better when possible; "not this" dish re-shown | 100%; 0 |
| Reasons cite only answers with m ≥ 0.6 | 100% |
| Same seed → byte-identical trace | required |
| One engine step, 1,000 dishes, Linux | < 5 ms |

## 8. Build stages and tests

0. **Skeleton:** RNG, injected clock. *Same seed → same stream.*
1. **Catalogue + lint** with a 40-dish test catalogue. *Vegan + fish sauce fails; "shrimp" in a name without shellfish fails; unknown ingredient fails; duplicate id fails; Thai curry without `absentChecked` fails.*
2. **Hard filter.** *Property test over all restriction combinations; mayContain excluded for every restriction that excludes the class; crossContact excluded for allergies only, with the notice for the others (pairs too: kosher passes chicken that shares a fryer with fish, with the notice); unknown excluded for every restriction; kosher fails chicken with fish sauce; "coriander" → cilantro; unmapped custom entry yields the notice; halal excludes pork and alcohol; kosher fails beef with cheese and beef with Worcestershire; "kosher" typed as custom equals the preset; "peanut allergy" → class `peanut`; vegetarian + parmesan passes with the rennet notice; `leave_off` naming a `base` ingredient fails lint; ask without: bacon marked `leave_off` makes the dish *adaptable* for vegetarian (never vegetarian, never for halal or an allergy), a `kitchen_version` of fish sauce and butter answers both vegetarian and vegan, and two entries needed together give no ask.*
3. **Prior.** *07:30 Tuesday → ≥ 7 breakfast dishes in the top 10; the same instant in Tokyo and New York gives different slots; weekend brunch boost; recent-meal penalty; smaller penalty for favourites.*
4. **Likelihoods, update, EIG, stop, pacing.** *Two-dish toy case has EIG = 1 bit; identical likelihoods → 0; β = 0 "not sure" leaves the posterior unchanged; no axis repeats; stops at the cap.*
5. **Alternatives + reasons.** *No near-duplicates; disclosures present when a restriction is active; the primary and every alternative carry the notices the hard filter gives that dish (an alternative from a shared fryer shows its cross-contact notice even when the primary has none).*
6. **Refinement**, then a first sim run.
7. **Instant mode.**
8. **Learning.** *Reset equals cold start; decay works; one rejection does not sink a cuisine.*
9. **Full sim gates.**
10. **Full catalogue** (drafted in parallel from stage 1) + coverage tests.
11. **P1 parser stub.**

## 9. Public API (what the app calls)

```swift
public struct Engine {
    public init(catalogue: Catalogue, config: EngineConfig = .default)
    public func startSession(context: SessionContext) -> Session   // restrictions, now, timeZone, region, history, seed
    public func checkEntry(_ typed: String) -> [EntryPart]          // custom entry steps 0–4, no session (custom entries step 7)
}
public struct EntryPart: Equatable, Sendable {
    public let text: String                   // the result's range of the entry as typed (format characters removed), White_Space trimmed
    public let check: EntryCheck
}
public enum EntryCheck: Equatable, Sendable {
    case recognised(term: String)             // the synonyms.json term the part resolved to
    case notRecognised(notice: String)        // a substring exclusion (step 6); notice is the custom miss text for the part
    case rejected                             // under the length floors; never active
}
public struct Session {                       // value type; every step returns a new Session
    public var nextStep: Step                 // .ask(Question) | .recommend(Recommendation)
    public func answering(_ answer: Answer) -> Session
    public func undoing() -> Session?
    public func refining(_ op: Refinement) -> RefineResult
    public func recommendNow() -> Session     // instant mode, or "skip the rest"
}
public struct Recommendation {
    public let primary: DishPick              // dish, reason, searchTerms (with diet qualifier), notices
    public let alternatives: [DishPick]       // contrast line each; one flagged wildcard; each with its own notices
    public let disclosures: [String]          // one per distinct active-preset disclosure, preset order, then customDisclosure (see Diet and allergen model)
}
```

Every `DishPick`, primary or alternative, carries `notices`: the list the hard filter returned for that dish (restriction notices, cross-contact notices, custom miss notices; see Diet and allergen model). An alternative never borrows the primary's notices or goes without its own. The diet truth table states notices per dish; the stage 5 test owns the rule that every shown dish carries them.

`Session` is `Sendable` and `Codable` so the app can restore a session after a relaunch.

## Risks

- **Allergen errors in the data** — the largest. Guards: derived classes, double-entry claims, sentinels, hidden-ingredient table, adversarial review, the standing wording.
- The simulator shares attributes with the engine, so it flatters the engine. A small human "think of a dish" test is needed in beta.
- "Light" and "cheap" mean different things to different people.
- Foundation on Linux differs on time zones: test both platforms.
- Dish names Yelp search cannot find: `availability` and the fallback term.

## Open items

- **A grape-product class for the kosher wine notice.** The notice "Wine and grape products need kosher certification." fires on `alcohol`. So it shows on beer and sake, and it does not show on grape juice, wine vinegar or balsamic, which carry no class. The kosher disclosure names wine on every kosher result, so no dish passes kosher without a word about wine. A class such as `grape_product` that only fires this notice would make it exact; it would not change what kosher excludes. Owner: the diet-rules spec owner. Reopen it on a kosher user report or a review finding that the notice is wrong on beer or sake, or missing on grape juice, wine vinegar or balsamic.
