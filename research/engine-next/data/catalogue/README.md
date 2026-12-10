# Catalogue foundation data

These files are the shared vocabulary for every dish file. `docs/engine-spec.md` sections 1 and 2 are the contract; this folder fills it in. The diet filter trusts these files, so every mistake here goes the unsafe way. When in doubt, a class is marked and a `notes` line says why: blocking a safe dish costs less than passing an unsafe one.

## Files

**`enums.json`** holds every closed list a dish may use: 24 cuisines (each with a tier, A or B, and a family), the 8 cuisine families, courses, formats (12; `drink` is the format of every `drink`-course dish and of nothing else), slots, textures, proteins, seasons, the 8 attributes with their ranges, the 18 allergen classes, and the 12 restriction presets. `cuisineMayContain` gives the classes that every dish of a cuisine gets in `mayContain` by default. `crossContactNotice` is the text the app shows for each `crossContact` class on a dish; `{class}` stands for the class name.

Each preset lists the classes it `excludes`, whether `adaptable` may pass it, whether it is an `allergy`, its search qualifier, and a `disclosure`: the line the app shows with every result for that preset. Some presets add fields:

- `note` is settings-screen text on what the preset does not count.
- `notices` is a list of `{class, text}`. When a dish contains that class, the app shows the text next to the dish. It never filters on a notice. Vegetarian, halal and kosher use it for `animal_rennet`: "Often made with animal rennet." Kosher also uses it for `alcohol`: "Wine and grape products need kosher certification."
- `excludesTogether` (kosher only) lists class pairs. A dish fails when both classes of a pair have any status other than absent: meat with dairy, poultry with dairy, meat with fish, and poultry with fish.

Halal and kosher never claim certification; their disclosures say so, and both say the meat needs it.

**`ingredients.json`** is the only place classes come from. Each entry has a snake_case `id`, a display `name`, its `classes`, `base: true` where it applies (see rule 8), `notes` where a class is not obvious, and `mayContain` where many kitchens' version holds a class that others' does not (see rule 5). Classes describe the ingredient as a typical US restaurant buys or makes it, not the purest form. These conventions hold everywhere:

- Any `pork` or `beef` ingredient also carries `meat`. `meat` is the flesh or fat of any land animal other than poultry, including reptiles, amphibians and insects (alligator, frog, snails, grasshoppers). `poultry` is separate.
- Every animal-derived ingredient carries `animal_product`.
- `shellfish` covers crustaceans and molluscs. Sea urchin, sea cucumber, snails and insects also carry it, to be safe; insects cross-react with crustacean allergy.
- `nonkosher_fish` marks fish without both fins and scales (catfish, eel, sturgeon caviar, swordfish, shark, monkfish) and products made from them. It always comes with `fish`.
- `animal_rennet` marks cheese made with animal rennet by rule or custom (parmesan, pecorino, gruyère, grana padano, gorgonzola, manchego) and products made with it. It always comes with `dairy`. No preset excludes it.
- Composite items (sauces, pastes, doughs, breads, stocks) carry the classes of their usual recipe, so listing the composite is safe by default.

Some things are deliberately not counted:

- Ethanol from fermentation or added as a preservative in naturally fermented sauces (soy sauce, miso, vinegar) is not `alcohol`. Extracts, wines, mirin and sake in a recipe are.
- Highly refined soybean oil is not `soy`.
- Bone-char sugar and wine or beer fining agents (gelatin, isinglass, egg white, casein) are out of scope for vegan and vegetarian.

**`synonyms.json`** maps words a user types in the custom-restriction box. Each entry is one lower-case `term` with accents folded; plurals and common misspellings are separate entries. An entry names `ingredients` (the engine excludes dishes that list them), `classes` (excluded like an allergy preset), or both. A typed class is an allergy: `mayContain`, `crossContact` and unknown fail. A diet name instead carries `preset` with a restriction id and empty lists, and the engine applies that preset whole, so "kosher" gets `excludesTogether` and "vegan" keeps its `adaptableAllowed` setting. "vegetarian", "veggie", "veg", "meatless", "vegan", "plant based", "halal" and "kosher" (with their hyphen variants) use `preset`; "pescatarian" keeps classes because no preset matches it.

The engine looks up a typed entry this way (`docs/engine-spec.md`, "Diet and allergen model"):

1. Normalize: lower-case, fold accents (é → e), collapse spaces.
2. Look up the result as typed. On a miss, strip a leading "no " and a trailing " allergy", " intolerance", "-free" or " free", then look up again.
3. A term that still matches nothing becomes a case-insensitive substring exclusion on dish names, aliases and ingredient names, with the standing notice "We can't check 'X'. Confirm with the restaurant."

**`hidden-ingredients.json`** holds lint rules for ingredients that a dish name hides (Thai curry has fish sauce; refried beans have lard). A rule's `match` uses the fields `cuisines`, `formats`, `courses`, `nameKeywords` and `ingredientsAny`; fields combine with AND, values inside a field with OR. `nameKeywords` use the name matcher below against the dish name and aliases. A rule may also list `exceptions`, phrases that hold a keyword; a keyword hit that lies wholly inside an exception does not count, as with sentinels ("scallion pancake" does not trigger the pancake rule). `require` is a list of groups. A group passes when the dish lists any id in the group as an ingredient, or when every id in the group is accounted for: it is in `absentChecked`, or every class it carries (leaving out `animal_product`) is already in the dish through its ingredients or its own `mayContain`. An id with no classes is accounted for only in `absentChecked`. Every group must pass, or the dish fails lint.

**`sentinels.json`** holds words that, when found in a dish name, alias or blurb, demand a class. `require` is a list of class groups; each group passes when the dish contains (derives from its ingredients) any class in it. A hit that lies inside one of the `exceptions` phrases is skipped ("cauliflower wings", "wine vinegar"). A sentinel failure means the ingredient list is wrong, not that the sentinel is.

**The name matcher** (sentinels, their exceptions, and `nameKeywords`):

1. Normalize the text: lower-case, fold accents (flambé → flambe, jamón → jamon), turn every character other than a–z, 0–9 and the apostrophe into a space, and collapse spaces. Hyphens become spaces, so "chicken-fried" reads "chicken fried". Words, exceptions and keywords in these files are stored already normalized.
2. A word or phrase `w` matches when one of its forms appears with no letter, digit or apostrophe on either side. The forms are `w`, `w` + s, `w` + es, `w` + ed and `w` + d; when `w` ends in y, also `w` minus y + ies and + ied (anchovy → anchovies, curry → curries). For a phrase the forms apply to its last word.
3. Exceptions match with the same forms. A word hit is skipped only when it lies wholly inside an exception hit.

**`questions.json`** is the question bank. `questions.README.md` states the match grammar, the option roles and the price-table rule.

**`dishes/`** holds one file per cuisine, `<cuisine>.json` = `{"cuisine": id, "dishes": [...]}`, drafted from the list in `dishes/_allocation.json`. `dishes.README.md` is the drafting guide. `tools/dish_check.py` checks dish files against these rules until the Swift `catalogue-lint` exists (`python -I tools/dish_check.py dishes`, `--coverage` for the coverage tests, `--self-test` for its own tests).

## Rules for dish authors

1. **Write the typical restaurant recipe.** List what a typical US restaurant puts in the dish, not the best or the healthiest version. If half the restaurants use lard, the dish has lard.
2. **Use the composite when one exists.** Write `soy_sauce`, `chicken_stock`, `red_curry_paste`, `flour_tortilla`, not their parts. The composite already carries its hidden classes.
3. **Never set diet facts by hand.** No `vegan`, `contains` or class field on a dish. Classes come only from ingredients. `claims` must match what the ingredients derive.
4. **`absentChecked` is a promise.** Put an id there only when you have confirmed the typical recipe does not use it (vegetable stock instead of chicken stock, oil instead of lard). It satisfies a hidden-ingredient group only if every id in that group is accounted for (see `hidden-ingredients.json` above). Never use it to silence lint.
5. **Stock and bouillon.** Soups, braises, rice and sauces made "with stock" use a named stock. If the typical kitchen uses a base or cube, list `chicken_bouillon` or `beef_bouillon`, which carry gluten, soy and dairy. Many kitchens make even "stock" from a base, so the Western stocks (`chicken_stock`, `beef_stock`, `vegetable_stock`, `fish_stock`, `seafood_stock`) carry `gluten`, `soy` and `dairy` in their own `mayContain`, which the checker folds into the dish: a dish with stock never claims gluten_free, soy_free or dairy_free. Chinese, Southeast Asian, Korean, Japanese and Filipino kitchens make chicken stock with chicken powder, and common powders list milk and egg (sources in the `asian_chicken_stock` note), so those dishes list `asian_chicken_stock`, which carries `gluten`, `soy`, `dairy` and `egg`. Use `vegetable_stock` only when the dish is known to use it. Mexican and Salvadoran rice, beans, salsa-led dishes and soups must list `chicken_bouillon` or name it in `absentChecked`. Use `dashi` (instant, carries dairy) unless the kitchen is known to make dashi from kombu and bonito; then use `dashi_scratch`.
6. **Shared fryers and other equipment go in `crossContact`.** `mayContain` means the recipe varies: some kitchens put the class in the dish. `crossContact` means shared equipment: a fryer, grill, wok, tandoor, scoop or tray. `crossContact` fails only the allergy presets; the others pass and the app shows `crossContactNotice`. The fryer rule: a deep-fried dish from a kind of kitchen that also fries seafood gets `crossContact` `fish` and `shellfish`; one that shares the fryer with breaded or battered items gets `gluten`; one that shares it with pork (egg rolls, katsu, lumpia) gets `pork` and `meat`. Wok dishes from kitchens that use soy sauce get `soy` and `gluten`. A class may not be in both fields; a class the dish contains beats both.
7. **Cuisine defaults are automatic.** Do not repeat `cuisineMayContain` classes by hand; the engine adds them. Do not repeat classes an ingredient contains or carries in its own `mayContain` either. Add other `mayContain` and `crossContact` classes the dish itself needs. Peanut is not a cuisine default for Peruvian or Mexican food; rules such as `ocopa` and `salvadoran_horchata` catch the dishes that use it.
8. **`adaptable` is for vegetarian and vegan only.** Use it when a typical restaurant will drop the item on request ("hold the bacon"). It never helps an allergy. `adaptable.remove` may name only ingredients without `base: true`. Stocks, broths, sauces, pastes, fats, doughs and batters are `base`: they are cooked into the dish and cannot be held. Lint fails a dish whose `adaptable.remove` names a `base` ingredient.
9. **Unknown ingredient means stop.** If an ingredient is not in `ingredients.json`, do not pick a near match and do not invent an id. A drafter leaves the dish out and reports the ingredient in `<cuisine>.missing.json` beside the draft (see `dishes.README.md`); the vocabulary owner adds it, with classes and a note, in its own change.
10. **Copy.** Any text shown to the user about diet says "typical recipe; confirm with the restaurant". Never write "safe", "free of" or "certified". Each preset's `disclosure` is the approved wording.

## Changing these files

The ids are referenced by every dish file, so never rename or delete an id without updating every reference. Adding a class to an ingredient is always allowed. Removing one needs a note on why the typical recipe does not use it. A new ingredient that is a stock, broth, sauce, paste, fat, dough or batter gets `base: true`.
