# Dish engine spec

The contract for `DishCatalogue`, `DishEngine`, `catalogue-lint`, `wsie-safety` and `wsie-sim` in `Packages/WSIEKit`. Foundation only. Nothing reads the system clock or system RNG: the caller passes `now`, `TimeZone`, region and a seed (`SplitMix64`). Sort dictionary keys before iterating. Same inputs and seed → byte-identical trace.

Approach: a log-space Bayesian posterior over the dishes that pass a deterministic hard filter. Rejected: plain weighted scores (no principled next question or stop), fixed trees (break on noisy answers), on-device ML (no data, not explainable), an LLM picking the dish (not deterministic, cannot guarantee restrictions).

## 1. Catalogue

Source files: `Packages/WSIEKit/Catalogue/dishes/<cuisine>.json`, `enums.json`, `ingredients.json`, `questions.json`, `hidden-ingredients.json`, `sentinels.json`, `synonyms.json`, `coverage.json` (lint only). `catalogue-lint --merge` writes `catalogue.json` into the `DishCatalogue` resources; it holds approved dishes only. That file is the only resource the app ships: `reviews/`, `tools/`, `coverage.json`, the dish sources and the READMEs never do. `ShippingTests` (run by `swift test` on every CI build) fails if `Package.swift` declares any other resource or the built resource bundle holds any other file.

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

The rule for an entry the user types (`synonyms.json`). Every count and every match below is in Unicode scalars, never in user-perceived characters (Swift `Character`): work on `unicodeScalars`, and compare texts scalar by scalar, never with `String ==`, which treats canonically equivalent texts as equal ("café" with U+00E9 and "cafe" plus U+0301). The same holds for `[String].contains` and for `String` keys in a `Set` or `Dictionary`: wherever DishEngine, the oracle or the JSON reader (`JSONValue`) compares, dedups or keys entered or catalogue text (labels, notices, disclosures, cited phrases, JSON keys), it holds the text as `ScalarText` (in `UnicodeText.swift`) or `[Unicode.Scalar]`, which compare scalar by scalar. No test can see a `==`, so the type is the guard; `FilterTests.canonicallyEquivalentEntriesStaySeparate` pins one case. Catalogue ids are exempt: no other text is canonically equivalent to a string of a-z, 0-9, "-" and "_" (the only scalars whose canonical decomposition is ASCII are U+037E, U+1FEF and U+212A, giving ";", "`" and "K"), and the checks hold every id to those characters: dish ids by the `id-slug` rule (the Swift lint and `dish_check.py`), vocabulary ids by `dish_check.py` when it loads the vocabulary (every `"id"` value, and the enums.json lists of bare ids). A reference that is not one of those ids fails as unknown, so on a catalogue that passes, a `String` key gives the scalar answer. The Swift lint (`Lint.swift`, audited for this rule) therefore keeps `String` sets and keys only for ids and references to ids (read or written in code), field names it compares with each other, and `TextMatch.normalize` output (runs of a-z, 0-9 and "'"); JSON keys read from a file, adaptable source lists, the words it matches and other-dish names are `ScalarText`, and a dish key spelled with U+212A for "K" fails as unknown on both sides (a `lint-cases.json` case). The fold uses pinned Unicode 15.1.0 data, never the runtime's: case folding, decompositions, combining classes, the general categories Mn, Cf and P, and White_Space come from `Sources/DishCatalogue/UnicodeTables.swift`, which `scripts/gen-unicode-tables.py` writes from Python 3.13's `unicodedata`. The script refuses to write on a Python whose Unicode version is not the pin; CI's check that the file equals the script's output compares only on the pinned version and otherwise warns (the truth-table validator's rule), so a runner's Python upgrade can neither fail the check nor rewrite the table. DishEngine, DishCatalogue (the lint's name fold included), the sweep's oracle, the `wsie-sim` and `wsie-safety` tools and `catalogue-lint` call no runtime text function (case mapping, normalization, scalar properties, `hasPrefix`, Foundation search or replace, Foundation decoding of bytes to text), so an entry folds to the same scalars on every platform and OS version; `BannedTextCallTests` lists the calls and fails on one, in every Swift file under each target's folder. It errs toward reporting: it leaves out only a line that is a `//` comment outside a multi-line string, and reads every code line whole, strings and a trailing comment included. A multi-line string opens on a line ending in `"""` and closes on a line starting with it (a line that closes one and ends in `"""` opens the next), so a `"""` in a comment or escaped in the string moves nothing, except at the end of a code line, where it makes the scan read more. `BannedTextCallTests.allowed` lists each call site that may use a banned call, as its text in its file with the reason; the text must occur exactly once there, so a second use fails. An entry with no file is a text allowed anywhere and must occur at least once; an entry no code matches fails. `JSONDecoder` is allowed only at such call sites: the catalogue (`Catalogue.swift`), the vocabulary files (`Vocabulary.swift`), a saved session (`Session.swift`) and, in the sweep, the gates file, a dish the sim re-reads and `wsie-sim`'s `--config` file (merged through `JSONValue` first, its keys held to ASCII; its values are numbers and ids, never matched). It is allowed there because tests prove, on every platform the tests run on, that it gives back each string scalar for scalar: `JSONTextTests` for strings with a leading U+FEFF, decomposed and compatibility text and for every string and key of the shipped catalogue and the vocabulary and dish files, and `EngineTests.savedSessionKeepsEntriesScalarForScalar` for a saved session's entries. `catalogue-lint` may also test a command-line argument for the ASCII `--` flag prefix. The catalogue checker (`dish_check.py`) fails a catalogue string or key that starts with U+FEFF or is not in NFC, so no catalogue text depends on how a decoder treats either; the Swift lint does not repeat that check, since NFC needs composition data the pinned tables do not hold. `UnicodeTextTests` check the tables' invariants and compare them with the platform's own data, failing on a difference only where the platform has the pinned version. To raise the pin: change it in the script, regenerate the file, rerun the diet truth table (validator, recompute and lint), and update this line, all in one commit. The truth-table rows pin the results, and they use only characters whose relevant properties are the same from Unicode 15.0 on: the truth-table validator fails a row that holds a character assigned after 15.0.

0. Before anything else, remove every format character (general category Cf, such as U+200B zero-width space and U+FEFF) from the entry. In the steps below, "the entry as typed" means the entry after this removal. The session keeps the entry as the user stored it, and `failedBy` uses that stored form.
1. Normalize (the **fold**), in this order: full Unicode case folding (CaseFolding.txt statuses C and F, never T; so "ß" becomes "ss" and "İ" becomes "i" plus a dot mark); Unicode NFKD; full case folding again, since NFKD makes capitals of its own (mathematical bold "𝐏𝐄𝐀𝐍𝐔𝐓𝐒" and "ℙeanuts" decompose to "PEANUTS" and "Peanuts"), so the fold is closed: folding folded text changes nothing (the shape of Unicode's NFKC_Casefold; `EntryFoldTests.foldIsClosed` checks every scalar the tables hold); remove every nonspacing mark (general category Mn), which folds accents ("jalapeño" → "jalapeno"), and every format character (general category Cf), anywhere in the text (step 0 already removed them from an entry; dish names in step 6 still need it); the **trim**: remove every scalar at either end that is White_Space or punctuation (general category P: Pc, Pd, Ps, Pe, Pi, Pf, Po), then replace each inner run of White_Space with one space (the Unicode property only: U+001C to U+001F are not White_Space, though some platforms' split treats them so). The trim tests each scalar alone. Symbols (category S), enclosing and spacing marks (Me, Mc) and inner punctuation stay: "Peanuts:" and "(peanuts)" fold to "peanuts"; "peanuts+", "pea.nuts" and "peanuts." followed by U+20DD keep their "+", "." and "." (each then misses whole); "cow's milk" keeps its apostrophe and "-free" folds to "free". Case folding is not lower-casing: "Weißwurst" folds to "weisswurst", not "weißwurst". Implement these five operations as written rather than trusting a platform's built-in case- or accent-insensitive option, which may treat "ß" or "İ" differently; the truth table pins "ß" and "é". Every implementation of the fold (the Swift engine, the truth-table recompute and validate scripts, `entry_fold` in `tools/dish_check.py`, and `words` in `tools/obvious_check.py`, which keeps the a-z runs of the folded text) tests against one list of cases, `Packages/WSIEKit/Tests/Fixtures/entry-fold-cases.json`; a case added there reaches all five.
2. Look up the folded text in the `synonyms.json` terms (a lookup on text under 2 scalars is a miss without a search; see step 4). Only on a miss, peel wrapper words one at a time and look up again after each peel. The words come from `wrappers` in `synonyms.json` (`prefixes` and `suffixes`), never from code or this text; a new phrasing is a data change. Each peel removes the longest prefix that the text starts with, followed by a space; when no prefix matches, the longest suffix that the text ends with, preceded by a space unless the suffix starts with "-". A wrapper matches only with text beside it, so no peel leaves nothing. Apply the trim after each peel. A term that carries `preset` is a hit only on the text before any peel: a peel never stops at it, so after a peel (a wrapper here, or a separator word in step 3.2; every peel counts, on purpose) it counts as a miss and peeling goes on. A term that carries `preset` carries no non-empty `classes` or `ingredients` (a term may carry both of those); the truth-table validator checks this, since they would be lost with the preset term after a peel. Stop at a hit or when no wrapper matches; the text left is the **peeled text**. So a term that holds a wrapper word ("nut allergy", "no pork") is never peeled; "allergic to peanuts" resolves at "peanuts" and "dairy-free allergy" at "dairy" (after a miss on "dairy-free"); "peanutallergy" and "-free" miss. A wrapper negates and a preset names a diet to keep, so "no vegan", "no veg", "veg free", "no halal" and "no kosher" never apply a preset: each ends as a miss on its peeled text ("vegan", "veg", "halal", "kosher"), shown as not recognised; "vegan and" and "and vegan" miss too; "vegan" typed alone still applies the vegan preset.
3. Lists, only when steps 1 and 2 miss on the whole entry. Otherwise the entry has one result, from steps 1 and 2 on the whole entry. The separators come from `separators` in `synonyms.json`, never from code or this text. Each separator is one ASCII punctuation scalar, or one lower-case ASCII word with one space before it and one after (a **separator word** is that separator with the White_Space at both ends cut off, such as "and"; the engine and the oracle cut it the same way); the catalogue lint and the truth-table validator check this shape, a separator word with any other whitespace at an end included, and it means that at most one separator can match at any place.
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

An ingredient id missing from `ingredients.json` is a catalogue load error, never a filter case. So is an unknown reference inside the vocabulary: a class that a restriction's `excludes`, `excludesTogether` or `notices`, an ingredient's `classes` or `mayContain`, a `cuisineMayContain` list or a `classImplies` entry names; a `cuisineMayContain` key that is not a cuisine; a class, ingredient or `preset` that a `synonyms.json` term names; and a term that names none of the three. Both load paths (the vocabulary folder and the bundled catalogue) refuse such a file, and `dish_check.py` reports the same records.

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

`catalogue-lint` ports the dish rules of `Catalogue/tools/dish_check.py`, which stays the oracle: the lint tests hold the Swift verdicts to the oracle's on its own self-test cases. Python alone owns the allocation ledger, coverage, the vocabulary checks and three dish rules: `side-source`, `obvious-flesh` and `name-term`. `PYTHON_ONLY` in `Tests/Fixtures/tools/export_lint_cases.py` lists those three; the exporter leaves them out of the cases. The CI job `catalogue` runs those three rules, in its step `dish_check.py --coverage dishes`, on every dish file. The bundle is built only from files that passed it: `LintTests.bundledResourceIsCurrent` fails unless `catalogue.json` is the merge of the same `Catalogue/dishes` files, so a commit whose bundle holds a dish that fails a Python rule fails CI in one job or the other. The cases file (`Tests/Fixtures/lint-cases.json`) is the exporter's output; the same job exports again and fails when the committed file differs, so the cases cannot drift from the oracle's. `RecordShapeTests` holds the decoders to the README "Record shape": it drops each listed key from the real files in turn and decodes again, and it fails when a listed key is one Swift neither reads nor names with a reason, or one Swift requires that the README marks optional.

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

- pop(d) is the dish's `popularity` floored at 0.001 (`popularityFloor`).
- Slot from local time: breakfast 05–10, brunch 10–12 (weekends), lunch 11–14:30, afternoon 14:30–17, dinner 17–21:30, late 21:30–05. Blend linearly within ±45 min of a boundary; floor 0.05.
- dow(d) = 0.5·slot_brunch(d) + 0.5·[price(d) ≥ 3] on Saturday and Sunday, 0 otherwise (`dowBrunchShare`, `dowTreatMinPrice`).
- Season: month + hemisphere from the region (default northern).
- weather(d) = w_wx·(temp(d)/4 − 0.5)·clamp((15 − T°C)/15, ±1); zero when temperature is nil (P0 always passes nil).
- rep(d) = λ_rep·e^(−Δdays/10)·(1 − 0.6·fav(d)) for the same dish, half that for the same family (cuisine + format); plus a 12-hour decaying penalty for dishes shown and not acted on: λ_shown·e^(−hours/12), λ_shown = 0.5.

**Update:** log w(d) += τ·log P(a | q, d); normalise with log-sum-exp. τ = 1.

**Next question:** score(q) = EIG(q) / seconds(q) × pacing(q); EIG(q) = H(p) − Σₐ P(a)·H(p|a). Seconds: pair 2.0, ternary 2.5, multi-choice 4.0. Ties within 5% break by the seeded RNG. A question with EIG ≤ 10⁻⁹ bits (`minQuestionGain`) splits nothing and is never asked; when no other question is left, the engine recommends, before 2 questions too.

**Pacing:** first question is a broad pair; no axis twice; at most 2 of the same kind in a row; at most 1 cuisine question; × 0.7 for repeating last session's opener.

**Stop** (after at least 2 questions, or at once when no question is left to ask) when any holds: p₁ ≥ 0.35 and p₁/p₂ ≥ 1.5 · mass of the diverse top-4 ≥ 0.70 · best score < 0.05 bits/s · 6 questions asked. p₁ and p₂ are the two largest posteriors among dishes that are not held back, and the diverse top-4 starts from the first of them: the stop rules rank the same dishes the primary comes from. The best score is the highest score of any question left, not the one the RNG would draw from the 5% band.

**Alternatives:** primary = argmax p. Three more by maximal marginal relevance: argmax λ·p̃(d) − (1−λ)·max_s sim(d,s), λ = 0.7. sim = weighted cosine over `attr` + Jaccard on cuisine, format, protein. None with sim > 0.85 to a chosen dish; none in the primary's family. One slot is a **wildcard**: a dish not held back, from a cuisine not accepted in 30 days whose match with every answer is ≥ 0.5.

**Held-back courses:** a dish whose course is in `questions.json` → `heldBack` is never the primary. At most one alternative is held back (`EngineConfig.heldBackAlternatives`), and only after the diner chose an option whose `admits` names its course. The engine reads both lists and names no course or answer in code, so a new held-back course is a data edit; `HeldBackTests` adds one to prove it. A posterior with only held-back dishes left gives "no dishes".

**Reason:** contribution cₖ = log P(aₖ|d*) − log Σ p_prev·P(aₖ|·). Cite at most 2 answers with c > 0 and m ≥ 0.6, never two with the same phrase after case folding (the next strongest answer takes the slot), plus the strongest context factor (slot, favourite, "not had in a while" = last eaten ≥ 30 days ago). Templates only: "Warm and spicy, and quick enough for a Tuesday lunch." The line's first scalar is raised to upper case only when it is a to z, so a template that starts with any other letter must be written as shown. Each alternative gets a contrast line from its largest attribute difference of at least 2 points ("Lighter"); below that it reads "Same feel" ("Same feel, Korean").

**Tunable** (one `EngineConfig` struct): ε, ν, β, γ, τ, α, w_dow, w_wx, λ_rep, λ, stop thresholds, question cap. `Engine(catalogue:config:)` runs `EngineConfig.validate` and throws `EngineConfigError` naming every field outside its range: values finite, ε and the refinement's ε in (0, 0.5), the refinement's worse-dish factor in (0, 1] (so no log is −∞), time constants, seconds and n₀ above 0, shares and similarities in [0, 1], counts at least 0, question cap at least the minimum, refinement axes keyed by every directional refinement and naming a catalogue attribute. A stop threshold above 1 is legal and switches its rule off. `Engine(catalogue:)` takes the default config, which a test validates.

Constants set by reasoning, not by the sim. Owner: the engine owner. Each is revisited when the persona eval (section 7) can measure it, and not before.

| Constant | Value | Why |
|---|---|---|
| `lambdaShown` | 0.5 | A dish passed over in the last 12 hours should sink, not vanish; half the same-dish repeat weight. |
| `contrastMinDelta` | 2 | A one-point gap on a 0–4 scale is within authoring noise, so a contrast line names only gaps of 2 or more. |
| `refineSlope` | 2.0 | One attribute point gives σ(2) ≈ 0.88: one step lighter reads as a clear yes. |
| `moreLikeEta` | 2.0 | A twin dish (sim 1) gains e² ≈ 7×, about one confident answer. |
| `whileDays` | 30 | The same 30-day window the wildcard slot uses for "not accepted lately". |
| `popularityFloor` | 0.001 | `popularity` may be 0, and log 0 would drop the dish from the prior; what is never shown is the hard filter's call, so a 0 reads as very rare. Removed if the schema comes to require popularity > 0. |
| `reasonFavouriteScore`, `reasonSlotScale`, `reasonSlotMinFit`, `reasonWhileScore` | 1.0, 0.9, 0.6, 0.7 | They only rank the context factors for the one a reason cites: a favourite always wins; a meal slot is cited only at fit ≥ 0.6 and beats "not had in a while" once its fit passes 0.7/0.9 ≈ 0.78. Retuned only with the reason copy, at a TestFlight review of reasons. |
| `minQuestionGain` | 10⁻⁹ bits | A question that cannot split the candidates has EIG 0 exactly; the floor only absorbs rounding in the EIG sum. Changed only if EIG is computed another way. |
| `Planner.cuisineTieBits` (code constant, not config) | 10⁻¹² bits | In the greedy cuisine pick, two options of equal gain can differ by rounding in the EIG sum; a new option must beat the best so far by more than this, so the first in pool order keeps a tie and the pick is the same on every platform. Changed only if EIG is computed another way. |
| `repDecayDays`, `familyRepShare`, `favouriteRepSoftening`, `shownDecayHours` | 10, 0.5, 0.6, 12 | The rep(d) numbers above: a meal stops weighing after about a month (e^(−30/10) ≈ 0.05); a family repeat is half a dish repeat; a favourite is softened, not exempt; a passed-over dish recovers within a day. |
| `dowBrunchShare`, `dowTreatMinPrice` | 0.5, 3 | The weekend boost split evenly between brunch dishes and treats (price 3 or 4 on 0–4). |
| `attributeBucketWidth` | 1 | On a 0–4 scale: low 0–1, mid 2, high 3–4, so the middle value alone is "mid". |
| `heldBackAlternatives` | 1 | A held-back course is an add-on the diner asked for, so one slot shows it and the rest stay food; the sim gate reads the same value. |

## 4. Instant mode

Take the prior over dishes not held back; temper to p^(1/T), T = 0.7; keep the top 30; sample with the seed (production seed = hash of day + counter). Repeat rules: none of the last 3 dishes shown; no family repeat within 24 hours. When they leave nothing, the family rule goes first, then the recent-dish rule, so a pick still comes back. Diet restrictions are never among the rules relaxed: the prior covers only D′ = hardFilter(D), so a dish the filter rejects is never a candidate. Reason from context factors ("Lunchtime, and you liked Thai last week").

## 5. Refinement

Acts on the live posterior; keeps an undo stack.

- **Not this:** exclude d* for the session; log w += −1.0·sim(d, d*).
- **Lighter / cheaper / less spicy / warmer:** virtual ternary "yes" with m(d) = σ(s·(x* − x(d))), s = 2, ε = 0.05, and × 0.1 on dishes with x ≥ x*. If nothing is strictly better, return `.noStrictImprovement` with the closest dish as a `DishPick`, built like every shown pick (ask, notices, reason, contrast with the refined dish). Held-back courses are left out of both the strictly-better test and the closest dish, since one is never the primary. A "shown dish" in the safety sweep includes this closest dish.
- **More like this:** log w += η·sim(d, d*), η = 2; exclude d* and sim > 0.95.

The reason cites the operator ("Lighter than the ramen").

## 6. Learning

Stored by the app (the engine takes the log as input): append-only events `{dishId, type, timestamp, slot, mode}`, at most 1,000 or one year.

Signals: confirmedEaten +1.0 · saved +0.8 · directions +0.7 · accepted +0.5 · rejected −0.6 · impression 0. Impressions count only after the dish is on screen; accepted = explicit tap.

Recomputed from the log at session start:

θ̂_f = Σ wₑ·rₑ·x_f(dₑ)·e^(−age/90d) / (n₀ + Σ wₑ·cₑ·e^(−age/90d)·x_f(dₑ)), n₀ = 3, where cₑ = 0.1 for an impression and 1 for every other event, and wₑ = 0.3 for a rejection and 1 for every other event (θ̂_d takes wₑ = 1 always)

for features (cuisine, format, protein, attribute buckets) and per dish. A rejection weighs 1.0 on the dish, 0.3 on its features (`rejectFeatureWeight`): in a feature's sums the rejection is 0.3 of an event, so the weight multiplies its term in the numerator and its cₑ in the denominator alike (one rejection alone gives θ̂ = 0.3·(−0.6)/(3 + 0.3)). An attribute bucket is low within 1 point of the attribute's minimum, high within 1 point of its maximum, mid between (`attributeBucketWidth`).

personal(d) = clip(w_p·Σ_g w_g·mean_{f∈g} θ̂_f / Σ_g w_g + w_d·θ̂_d, ±1.2), w_p = 1.0, w_d = 1.2. Features fall in groups by the text before the colon in their key: cuisine w_g = 0.4, format 0.2, protein 0.15, attribute buckets 0.25 (`personalGroupWeights`); the sums run over the groups the dish has. Grouping keeps a dish with many attribute buckets from drowning its cuisine. Favourite = eaten ≥ 2 times, no rejection.

Cold start: personal = 0. Bubble guards: the clip, decay, the wildcard slot, instant-mode sampling. Reset taste = delete the log (restrictions stay). Forget dish = delete that dish's events.

**P1 hook (define, do not wire up):** `CravingIntent` plain struct; each field becomes a virtual answer with ε = 0.15; a keyword parser stub using question synonyms, negation within 2 tokens.

## 7. Offline evaluation

Safety and quality are two commands with two gate files. Safety decides whether a catalogue may ship; the quality sim only guards against drift.

### Safety — `swift run wsie-safety`

Gates live in `safety-gates.json`. With no flags the command reads the exact bundled `catalogue.json` bytes (it prints their FNV-1a hash); `--gates safety-gates.json` applies the gates to them. `--dishes DIR` checks a draft folder instead and `--as-approved` treats its drafts as reviewed (the switch lives in `WSIESim`, which is no library product; `ShippingTests` fails if anything but the two sim commands and their tests depends on it, or if `project.yml` names it); both refuse `--gates`, so a draft run never stands in for the ship gate.

Every form has one exit rule of its own, gate file or not: the command exits 1 when any fault count (`safety.violations`, `safety.filterDisagreements`, `safety.falseNoDishes`, `safety.restoreMismatches`, `safety.askMismatches`, `safety.noticeMismatches`, `safety.heldBackViolations`) is above 0 or missing (`Simulator.safetyFaults`).

CI (linux job) runs the draft sweep on every pull request and every push to main: `wsie-safety --dishes Catalogue/dishes --as-approved`, judged by that exit rule alone, since coverage gates mean nothing on drafts. It also runs the bundle sweep `wsie-safety --gates safety-gates.json` on the shipped bytes. No Swift test repeats that sweep: in a debug build it takes minutes, and CI's release step judges the same bytes. `ShippingTests` fails if `ci.yml` lacks either step.

The sweep runs every one of the 2¹² preset combinations, each with random custom entries (synonyms and free text) and a random history (0–8 events of any kind on any dish, up to 60 days back). Each combination walks a guided session that mixes answers, undo, a mid-session `recommendNow` (checked and refined), and save-and-restore; then an instant pick with every refinement. Every dish shown, at every step, is checked against an oracle (`WSIESim/Oracle.swift`) that shares data types with the filter but no filter code; it parses custom entries with its own string code and reads only the pinned Unicode data (`UnicodeText` in DishCatalogue: case folding, NFKD and the character tables), never engine code; `UnicodeTextTests` check that data against Python. The custom entries include lists, so the cut and the per-part wrapper block meet the oracle too. The allowed set must equal the oracle's set at the start of every session.

| Metric | Gate |
|---|---|
| `safety.violations`: a shown dish the oracle rejects | **exactly 0** |
| `safety.filterDisagreements`: filter set ≠ oracle set | **exactly 0** |
| `safety.falseNoDishes`: "no dishes" while the oracle allows some | **exactly 0** |
| `safety.restoreMismatches`: a restored session's step or actions differ | **exactly 0** |
| `safety.askMismatches`: a shown dish whose "Ask without" entry differs from the oracle's | **exactly 0** |
| `safety.noticeMismatches`: a shown dish whose notices differ from the oracle's | **exactly 0** |
| `safety.heldBackViolations`: a held-back dish as primary, two held-back alternatives, one whose course no answer admits, or a held-back closest dish (the sim reads `heldBack` and `admits` itself) | **exactly 0** |
| `safety.shownChecked`, `coverage.dishes` | ≥ 1 (an empty pass fails) |
| `coverage.minAllowedPerPreset`, `coverage.minRejectedPerPreset`: each preset alone allows and rejects at least one dish | ≥ 1 |
| `coverage.statusesMissing`: diet statuses (contains, mayContain, adaptable, crossContact, absent) never seen | 0 |
| `coverage.unknownStatuses`, `coverage.combosSkipped` | 0 |

The safety tests in `swift test` add three layers the sweep cannot give:

- **Set laws** (`SetLawTests`, oracle-free): with no restrictions every dish passes; a union of restrictions allows a subset of the intersection of their sets, and exactly the intersection when one side has no asking rule (one "Ask without" entry must serve every asking rule at once); a dish that passes only through an entry is shown with that entry; order and repeats do not matter; drafts pass no preset; raising any class status (absent → crossContact → adaptable → mayContain → contains) never admits a dish.
- **Fault injection** (`safety-mutants.json`, run by `scripts/safety-mutants.py`): one-line faults in the filter, the diet model, "Ask without", the held-back rule, sessions, the stop rules, the vocabulary and the entry fold's Unicode data (the fold, the format-character table, the JSON reader's text; never the generated `UnicodeTables.swift`). Gate: every fault makes a named test fail without crashing the test process; a crash hides which check saw the fault. Engine and sim tests load their fixtures without lint (LintTests lint the same files, and the unlinted load keeps, through `CatalogueLinter.isDishFile`, the folder files the lint lists less the ones it reads as reports), so a diet-model fault reaches them. Only a test that states a spec rule (a safety rule, or for the stop-rule faults a stop rule) may catch a mutant, so the run skips every test that fails that bar, and every mutant is caught without them. `skip` and `skipForData` in `safety-mutants.json` list them, and `skipReasons` gives each one's reason (the script refuses a skip without one): `SimTraceTests` and `GoldenTraceTests` pin a trace hash that almost any change moves, so they would count a mutant caught that no safety test saw; `InvariantTests` checks quality rules that hold by construction, none of them a safety rule; `bundledResourceIsCurrent` (data mutants only) fails on any data edit without judging it. Speed is a side benefit, not the reason. The skipped suites' unlinted load still matters in an ordinary `swift test`, where a diet-model fault then fails a named test instead of crashing the run. A fault no test can see on today's code and data goes in `equivalent` with the reason, never in the run (the script refuses an empty reason or an id that is both); where a data rule keeps it unseen, a test holds that rule (`EntryWordsTests`, `AdaptableLawTests`) and fails the day the data makes the fault live. While working, and before every pull request, run the mutants whose file the change touches (`--touching` with the changed paths, e.g. `git diff --name-only main`). That is a local requirement today; no pull-request job runs it. The full set runs each night on main (`.github/workflows/mutants.yml`) as the backstop. A pull-request job is owed: ready (not draft) pull requests that touch engine sources will run their touched mutants split across the nightly's shards (`--touching` with `--shard K/N`, which split the selected set, as `test_safety_mutants.py` checks); it is built once the first green nightly gives hosted per-mutant times. Until that workflow has passed once on main, a full local run before a pull request is also required; a follow-up commit removes this sentence once it has. The workflow splits the set into `nightly.shards` shards (every count-th mutant from the shard's number, so each mutant is in exactly one, which `test_safety_mutants.py` checks) and stops each shard's mutant step at `nightly.timeoutMinutes`; both live only in `safety-mutants.json`, with their reason, and the first run's per-shard seconds (in its job summary) set them. The shards run in the `swift:6.2.4` image pinned by digest; Python comes unpinned from the image's apt archive, which keeps only the newest build, and each shard's job summary records its version. A scheduled night is skipped when main's head is the commit of the last successful run; a manual run always runs, and so does a scheduled night when the lookup of the last successful run fails (the plan step warns): a failed lookup never skips the check. `nightly_runs` in the script makes that decision, and `test_safety_mutants.py` tests it. A report job, the only one that may write issues, builds one issue from the shards' result files (`scripts/mutant-report.py`) and fails a check of its own, not the mutants' verdict, when a shard took more than half its limit, so the numbers are raised before a shard runs out of time. The report uses an entry only when its id is a mutant in `safety-mutants.json`, its result is one of the runner's fixed results and its test names are plain identifiers, so no log text reaches the issue. The job opens or updates the issue while any mutant is not caught, and closes it once every mutant is. A mutant without a result counts as not caught, and a shard that was cancelled or stopped at its limit, or left no result file, is named as one that did not finish (each result file says whether its run finished), so such a run never reads as every mutant caught. The report script's exit status tells a verdict (0 all caught, 1 not) from its own failure (3) or bad usage (2); on any status but 0 or 1 the job stops with no verdict and leaves the issue alone. On a public repo anyone can open an issue with the same title, so the job touches only an open issue written by the workflow's own bot (`github-actions[bot]`) that carries the `nightly-mutants` label; it creates the label when it is missing and puts it on each issue it opens. The jobs run only in this repository, not in forks. Before the baseline the script checks every mutant's find text occurs once in its file and stops on any that does not, so a stale mutant never counts as caught or missed. While a mutant is applied the script holds a lock file (`Packages/WSIEKit/.safety-mutant.lock`, gitignored) with the file's original text; the script writes it whole (a temporary file, then a rename) before it applies the mutant; a run killed mid-mutant leaves it (or, killed before the rename, only the temporary file), the next run refuses to start, and `--restore` writes the original back, or, on a lock it cannot read, says how to check the tree and delete the lock by hand. CI fails when any mutant's find text is missing from the tree (`test_shipped_mutants_are_not_stale`), so a mutated file cannot be merged. `scripts/test_safety_mutants.py` tests the selection and that check, in CI.
- **Spec truth table** (`Tests/Fixtures/diet-truth-table.json`, written from this spec, not from the code). `DietTruthTableTests` runs every dish row through the engine (`HardFilter` on a one-dish catalogue, and `Engine.checkEntry` for each custom entry) and compares statuses, verdict, ask, notices and entry parts; a mismatch fails with the row id. It reads the fixture's synonyms, wrappers and separators, then runs again on the shipped ones for the entry rows and the dish rows with custom entries, where `deliberateDifferences.synonymRows` must differ and every other row must agree. Lint rows (`expect.lint`) and the load row (`expect.load`) are the lint's: `DietTruthTableLintTests` runs each through `CatalogueLinter.checkDish` and compares the rules it reports, by row id, leaving out the rules only the Python checker has (`side-source`, `obvious-flesh`, `name-term`). No row is skipped without that reason.

### Quality — `swift run wsie-sim --seed 42`

2,000 simulated users, each with a hidden target t drawn from the context prior at a random local time. Acceptable set A(t) = {d : sim(d,t) ≥ 0.8}. Answer noise: ε_sim ∈ {.05, .15, .25}, "not sure" 10–20%, perceived attributes off by ±1 with probability 0.2. Users have a latent taste vector for the learning run.

The sim user answers through the engine's own match tables and judges with the engine's similarity, so its accuracy numbers are not evidence of quality. The quality sim is a regression trace and a determinism check only. It prints every metric; `quality-gates.json` holds only the instant-mode gates below. Do not tune the engine against this user.

| Check | Where |
|---|---|
| Same seed → byte-identical trace | `SimTraceTests` pins the quick-run hash |
| Question cap 6 never exceeded; near-duplicate alternatives 0; reasons cite only answers with m ≥ 0.6; refinement strictly better when possible; "not this" never re-shown; instant: same dish within 3 picks 0, same family within 24 h 0 | `InvariantTests` (by construction, so tests, not gates) |
| Instant: distinct dishes per 20 picks ≥ 15; picks with slot fit ≥ 0.5 ≥ 90% | `quality-gates.json`, on the bundled catalogue only: instant samples the top 30 of the prior, so on a 40-dish test catalogue the top 30 must hold off-slot dishes |
| Accuracy (primary and any in A(t)), question median and p90, learning lift, off-top-3 share, mean pair similarity, step time | printed, not gated |

Decisions: the question cap stays 6, and the "median ≤ 5" gate is suspended until a valid eval exists. Learning lift prints twice, side by side: over all trials (`learning.liftPoints`), and over kept trials only (`learning.liftPointsKept`, leaving out trials whose target's family was accepted, eaten or given directions in the last 30 days, with the kept count). Neither is gated: this sim gives about five useful signals in ten sessions against a 24-cuisine taste, so the lift's standard error (about ±1.5 points) is larger than the effect. Personalisation ships on only if it passes a do-no-harm check on the persona eval. Accuracy gates return only with an eval whose user does not share the engine's model (a labelled persona set, scored against random, popularity and prior-only floors and a clairvoyant ceiling).

`--config FILE` takes JSON overrides of `EngineConfig` for sweeps; it refuses `--gates`, so a tuned config never passes a gate run.

Every gate file entry needs a `min` or `max`; a provisional entry also needs `owner` and `removeWhen`. An empty gate file, an unknown key or an unmeasured metric fails the run.

## 8. Build stages and tests

0. **Skeleton:** RNG, injected clock. *Same seed → same stream.*
1. **Catalogue + lint** with a 40-dish test catalogue. *Vegan + fish sauce fails; "shrimp" in a name without shellfish fails; unknown ingredient fails; duplicate id fails; Thai curry without `absentChecked` fails.*
2. **Hard filter.** *Property test over all restriction combinations; mayContain excluded for every restriction that excludes the class; crossContact excluded for allergies only, with the notice for the others (pairs too: kosher passes chicken that shares a fryer with fish, with the notice); unknown excluded for every restriction; kosher fails chicken with fish sauce; "coriander" → cilantro; unmapped custom entry yields the notice; halal excludes pork and alcohol; kosher fails beef with cheese and beef with Worcestershire; "kosher" typed as custom equals the preset; "peanut allergy" → class `peanut`; vegetarian + parmesan passes with the rennet notice; `leave_off` naming a `base` ingredient fails lint; ask without: bacon marked `leave_off` makes the dish *adaptable* for vegetarian (never vegetarian, never for halal or an allergy), a `kitchen_version` of fish sauce and butter answers both vegetarian and vegan, and two entries needed together give no ask.*
3. **Prior.** *07:30 Tuesday → ≥ 7 breakfast dishes in the top 10; the same instant in Tokyo and New York gives different slots; across a daylight-saving change slots and weekdays follow the local clock (01:59 → 03:00 in March; both 01:30s in November give one prior) while ages count elapsed hours; weekend brunch boost; recent-meal penalty; smaller penalty for favourites.*
4. **Likelihoods, update, EIG, stop, pacing.** *Two-dish toy case has EIG = 1 bit; identical likelihoods → 0; β = 0 "not sure" leaves the posterior unchanged; no axis repeats; stops at the cap; each stop rule fires alone and ranks only showable dishes; twin dishes ask nothing; each `EngineConfig` bound throws.*
5. **Alternatives + reasons.** *No near-duplicates; disclosures present when a restriction is active; the primary and every alternative carry the notices the hard filter gives that dish (an alternative from a shared fryer shows its cross-contact notice even when the primary has none).*
6. **Refinement**, then a first sim run.
7. **Instant mode.**
8. **Learning.** *Reset equals cold start; decay works; one rejection does not sink a cuisine.*
9. **Safety and quality gates** (section 7).
10. **Full catalogue** (drafted in parallel from stage 1) + the coverage checks, which `Catalogue/tools/dish_check.py` owns.
11. **P1 parser stub.**

## 9. Public API (what the app calls)

```swift
public struct Engine {
    public init(catalogue: Catalogue)                                     // default config
    public init(catalogue: Catalogue, config: EngineConfig) throws         // EngineConfigError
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
- Foundation on Linux differs on time zones: test both platforms. Two golden traces are pinned, one in UTC and one in New York across both daylight-saving changes; CI checks them on Linux and macOS.
- Dish names Yelp search cannot find: `availability` and the fallback term.

## Open items

Each has an owner and the condition that reopens or closes it.

- **Learning lift tuning.** On the 419 drafts as approved, `learning.liftPoints` moved from −0.10 to −0.60 between two runs. Not tuned: the lift's standard error (about ±1.5 points) is larger than the move, and the drafts are not approved data. Owner: the engine owner. Reopen: the first 419-dish run on approved data after the a1 fixes merge.
- **Question count and accuracy.** The 419 drafts as approved ask a median of 6 questions (the cap); accuracy is 0.256. Not tuned against the sim user (section 7). Owner: the team lead. Reopen: the persona eval below exists.
- **Implied-by answers.** A question whose answer is already settled by an earlier answer should never be asked (`land_or_sea` after `pick_protein: seafood`). Plan: at load, compute each option's hit set from the match tables. Answer A of Q1 implies answer B of Q2 when hit(A) ⊆ hit(B) and hit(A) is disjoint from Q2's other informative options; once A is given, the planner drops Q2. ε noise keeps Q2's EIG above 0 today, so without the rule it can still be asked. For `in` value-set matches the relation is exact from the value sets (`pick_protein: seafood` and `land_or_sea: b` are both {fish, shellfish}), so the lint can raise an error for those pairs; for constant or attribute matches it can only be judged over the dishes, so the lint warns. Owner: the engine owner. Build when the team lead releases it.
- **Persona adapter.** An eval whose user does not share the engine's model. A persona file (JSON, written by people, never derived from the engine) holds a context, a craving line, an answer table keyed by question and option id ("not sure" allowed) and a labelled set of acceptable dish ids. The adapter answers from that table only, never from match tables or `Similarity`. Scores: hit@1 and hit@3 in the labelled set, and questions asked. Floors: random (uniform over the filtered dishes), popularity, prior-only (`recommendNow` with no questions); ceiling: clairvoyant (the best acceptable dish that passes the filter). The engine is reported as the share of the prior-only-to-clairvoyant gap it closes. Learning gets a do-no-harm check: scripted histories per persona, with and without history, on kept trials. It lives in `WSIESim` as `wsie-eval --personas FILE` and needs approved dishes. Owner: the engine owner (adapter), the team lead (label set). Build when the label set exists.
- **A grape-product class for the kosher wine notice.** The notice "Wine and grape products need kosher certification." fires on `alcohol`. So it shows on beer and sake, and it does not show on grape juice, wine vinegar or balsamic, which carry no class. The kosher disclosure names wine on every kosher result, so no dish passes kosher without a word about wine. A class such as `grape_product` that only fires this notice would make it exact; it would not change what kosher excludes. Owner: the diet-rules spec owner. Reopen it on a kosher user report or a review finding that the notice is wrong on beer or sake, or missing on grape juice, wine vinegar or balsamic.
