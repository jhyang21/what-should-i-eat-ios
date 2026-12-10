# Catalogue foundation data

These files are the shared vocabulary for every dish file. `docs/engine-spec.md` sections 1 and 2 are the contract; this folder fills it in. The diet filter trusts these files, so every mistake here goes the unsafe way. When in doubt, a class is marked and a `notes` line says why: blocking a safe dish costs less than passing an unsafe one.

## Files

**`enums.json`** holds every closed list a dish may use: 24 cuisines (each with a tier, A or B, and a family), the 8 cuisine families, courses, formats, slots, textures, proteins, seasons, the 8 attributes with their ranges, the 16 allergen classes, and the 10 restriction presets. Each preset lists the classes it excludes, whether `adaptable` may pass it, whether it is an allergy, and its search qualifier. Kosher adds two fields beyond the class list: `excludesTogether` (a dish fails if it contains meat or poultry together with dairy) and `excludesIngredients` (catfish, eel, gelatin, marshmallow; finned fish without scales and gelatin of unknown source). Halal and kosher never claim certification. `cuisineMayContain` gives the classes that every dish of a cuisine gets in `mayContain` by default.

**`ingredients.json`** is the only place classes come from. Each entry has a snake_case `id`, a display `name`, its `classes`, and `notes` where a class is not obvious. Classes describe the ingredient as a typical US restaurant buys or makes it, not the purest form. Two conventions hold everywhere: any `pork` or `beef` ingredient also carries `meat` (`meat` means mammal meat; `poultry` is separate), and every animal-derived ingredient carries `animal_product`. `shellfish` covers crustaceans and molluscs. Composite items (sauces, pastes, doughs, breads, stocks) carry the classes of their usual recipe, so listing the composite is safe by default.

**`synonyms.json`** maps words a user types in the custom-restriction box to ingredient ids and classes. Each entry is one lower-case `term`; plurals and common misspellings are separate entries. An entry may name ingredients, classes, or both. A term that maps to nothing here produces the "we could not match this" notice.

**`hidden-ingredients.json`** holds lint rules for ingredients that a dish name hides (Thai curry has fish sauce; refried beans have lard). A rule's `match` uses the fields `cuisines`, `formats`, `courses`, `nameKeywords` and `ingredientsAny`; fields combine with AND, values inside a field with OR. `nameKeywords` match case-insensitively as whole words or phrases against the dish name and aliases. `require` is a list of groups. A group passes when the dish lists any id in the group as an ingredient, or when every id in the group is in `absentChecked`. Every group must pass, or the dish fails lint.

**`sentinels.json`** holds words that, when found in a dish name or alias, demand a class. Matching is case-insensitive and whole-word, with an optional plural `s` or `es`. `require` is a list of class groups; each group passes when the dish contains (derives from its ingredients) any class in it. A hit inside one of the `exceptions` phrases is skipped ("cauliflower wings", "wine vinegar"). A sentinel failure means the ingredient list is wrong, not that the sentinel is.

**`questions.json`** is the question bank. `questions.README.md` states the match grammar, the option roles and the price-table rule.

## Rules for dish authors

1. **Write the typical restaurant recipe.** List what a typical US restaurant puts in the dish, not the best or the healthiest version. If half the restaurants use lard, the dish has lard.
2. **Use the composite when one exists.** Write `soy_sauce`, `chicken_stock`, `red_curry_paste`, `flour_tortilla`, not their parts. The composite already carries its hidden classes.
3. **Never set diet facts by hand.** No `vegan`, `contains` or class field on a dish. Classes come only from ingredients. `claims` must match what the ingredients derive.
4. **`absentChecked` is a promise.** Put an id there only when you have confirmed the typical recipe does not use it (vegetable stock instead of chicken stock, oil instead of lard). It satisfies a hidden-ingredient group only if every id in that group is listed. Never use it to silence lint.
5. **Stock and bouillon.** Soups, braises, rice and sauces made "with stock" use a named stock. If the typical kitchen uses a base or cube, list `chicken_bouillon` or `beef_bouillon`, which carry gluten, soy and dairy. Use `vegetable_stock` only when the dish is known to use it.
6. **Shared fryers and woks.** Deep-fried dishes from places that also fry breaded items add `gluten` to `mayContain`. Wok dishes from kitchens that use soy sauce add `soy` and `gluten` to `mayContain`. Use the same rule for other shared equipment you know of.
7. **Cuisine defaults are automatic.** Do not repeat `cuisineMayContain` classes by hand; the engine adds them. Add other `mayContain` classes the dish itself needs.
8. **`adaptable` is for vegetarian and vegan only.** Use it when a typical restaurant will drop the item on request ("hold the bacon"). It never helps an allergy.
9. **Unknown ingredient means stop.** If an ingredient is not in `ingredients.json`, add it there first, with classes and a note, in its own change. Do not pick a near match.
10. **Copy.** Any text shown to the user about diet says "typical recipe; confirm with the restaurant". Never write "safe", "free of" or "certified".

## Changing these files

The ids are referenced by every dish file, so never rename or delete an id without updating every reference. Adding a class to an ingredient is always allowed. Removing one needs a note on why the typical recipe does not use it.
