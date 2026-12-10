# Drafting dishes

This guide is for the person or agent who drafts one cuisine file. Read it all once. The vocabulary rules behind it live in `README.md`; you only need the parts this guide points to.

## Your job

Drafters do not write in the repo. Two folders matter (the commands below are for Git Bash, which expands `$USERPROFILE` and `$LOCALAPPDATA`):

- the vocabulary and checker: `$USERPROFILE/Documents/projects/what-should-i-eat-ios/.claude/worktrees/catalogue-foundations/Packages/WSIEKit/Catalogue` (read only for you);
- your drafts folder: `$LOCALAPPDATA/Temp/claude/s/736670965750/scratchpad/drafts`.

1. Open `dishes/_allocation.json` in the vocabulary folder. Your cuisine's list gives the id and name of every dish you draft. Draft those and no others. To add, drop or move a dish, ask; do not edit the allocation yourself.
2. Write `<cuisine>.json` in your drafts folder:

   ```json
   {"cuisine": "thai", "dishes": [ {...}, {...} ]}
   ```

   The file name and `"cuisine"` are the cuisine id from `enums.json`. Every dish has `"review": {"status": "draft", "allergenReviewer": null, "date": "<today, YYYY-MM-DD>"}`. Only the allergen reviewer sets `approved`.
3. Run the checker until it prints `0 errors` (replace `thai` with your cuisine id):

   ```
   python -I "$USERPROFILE/Documents/projects/what-should-i-eat-ios/.claude/worktrees/catalogue-foundations/Packages/WSIEKit/Catalogue/tools/dish_check.py" "$LOCALAPPDATA/Temp/claude/s/736670965750/scratchpad/drafts/thai.json"
   ```

   The checker reads the vocabulary and `_allocation.json` from the folder above its own file, so it works on files anywhere. Each error is one line: file, dish id, rule id, message. Fix the dish, not the rule.
4. If a dish needs an ingredient that `ingredients.json` lacks, leave that dish out and report it in `<cuisine>.missing.json` in your drafts folder (see "Missing ingredients").

## The one rule above the rest

**Write the typical US restaurant recipe.** Describe what a mid-range restaurant in a mid-size US city serves under that name, not the home version, the authentic version or the healthiest version. If half the places use lard, list lard. If most serve it with a side of rice, the rice is not part of the dish unless the menu price includes it on the same plate.

**When in doubt, list the ingredient.** A missing ingredient can hurt someone with an allergy. An extra one only hides a dish from a few users. Over-blocking is the safe direction.

## Fields

| Field | What to write |
|---|---|
| `id` | from the allocation, unchanged |
| `name` | from the allocation; the name a US menu prints |
| `aliases` | other names people use, 0–4 (e.g. "beef pho"). No diet words. |
| `cuisines` | your cuisine first; add a second only for a real fusion or shared dish |
| `course` | `main`, `side`, `snack`, `dessert`, `drink` |
| `format` | `bowl`, `noodles`, `noodle_soup`, `soup`, `rice`, `handheld`, `plate`, `salad`, `bread`, `shareable`, `pastry`, `drink`. A drink has course `drink` and format `drink`; nothing else uses either (rule `drink`). |
| `slots`, `attr`, `seasons`, `popularity`, `availability` | see below |
| `textures` | 1–3 from `enums.json` that a diner would name first |
| `proteins` | the main protein(s); `none` alone for dishes without one. Each protein must come from a listed ingredient. |
| `ingredients`, `mayContain`, `crossContact`, `adaptable`, `absentChecked`, `claims` | see "Ingredients and allergens" |
| `search` | see "Search terms" |
| `imageKey` | `dish/<id>` |
| `blurb` | one plain line, 80 characters at most, about what is in it and how it eats. No diet words, no "safe", "free of", "-free", "certified", "halal" or "kosher". |

Unknown fields are errors. There is no `vegan`, `contains` or similar field: diet facts come only from ingredients.

## Attributes (`attr`)

Whole numbers. Score the typical restaurant plate against these anchors, then compare with dishes already in your file so the scale stays the same across the file.

**temp** (0 frozen or iced, 4 piping hot)

| | Anchors |
|---|---|
| 0 | gelato, shave ice, iced coffee |
| 1 | sushi roll, Caesar salad, ceviche |
| 2 | bánh mì, croissant, hummus with pita |
| 3 | cheeseburger, pad thai, chicken tikka masala |
| 4 | pho, French onion soup, sizzling fajitas |

Soups need 3 or more unless the name or an alias says cold, chilled or iced, or names a cold soup (gazpacho, naengmyeon, salmorejo, vichyssoise).

A dessert or drink is frozen, and needs temp 0, when it lists `ice_cream`, `sorbet`, `gelato`, `fruit_ice`, `shaved_ice` or `shaved_snow`, or its name or an alias contains one of: ice cream, gelato, sorbet, sherbet, shave ice, shaved ice, halo halo, bingsu, kakigori, paleta, popsicle, granita, frozen, affogato, mochi ice cream, raspado, slushie, frappe. Mains and sides are never judged frozen. A hot dessert served over ice cream is not frozen either: a name or alias with bananas foster, a la mode or cherries jubilee takes the temp of the hot part.

**spice** (0 no heat, 4 very hot), at the heat the kitchen serves by default

| | Anchors |
|---|---|
| 0 | mac and cheese, pancakes, fettuccine Alfredo |
| 1 | butter chicken, pho, carne asada tacos |
| 2 | kung pao chicken, tteokbokki, spicy tuna roll |
| 3 | Thai green curry, jerk chicken, mapo tofu |
| 4 | lamb vindaloo, Sichuan mala hot pot, Nashville hot chicken (hot) |

**rich** (0 very light, 4 very rich or heavy)

| | Anchors |
|---|---|
| 0 | sashimi, green papaya salad, gazpacho |
| 1 | fresh spring rolls, pho, chicken souvlaki |
| 2 | pad thai, bibimbap, margherita pizza |
| 3 | cheeseburger, chicken tikka masala, tonkotsu ramen |
| 4 | fettuccine Alfredo, biscuits and gravy, mac and cheese |

**fresh** (0 cooked down and dense, 4 raw, crisp, bright)

| | Anchors |
|---|---|
| 0 | lasagna, chili con carne, dal makhani |
| 1 | fried chicken, pepperoni pizza, chicken tikka masala |
| 2 | pad thai, carne asada burrito, chicken teriyaki |
| 3 | pho, bánh mì, poke bowl |
| 4 | ceviche, green papaya salad, Greek salad |

**familiar** (0 unfamiliar to most US diners, 4 an everyday staple)

| | Anchors |
|---|---|
| 0 | kitfo, bún riêu, kare-kare |
| 1 | khao soi, doro wat, ackee and saltfish |
| 2 | bibimbap, pupusas, shakshuka |
| 3 | pho, pad thai, chicken tikka masala |
| 4 | cheeseburger, pepperoni pizza, tacos |

**speed** (0 slow to make or eat, sit-down; 4 grab and go)

| | Anchors |
|---|---|
| 0 | Korean BBQ, hot pot, Peking duck |
| 1 | paella, ribeye steak, moules frites |
| 2 | pad thai, chicken parmesan, bibimbap |
| 3 | pho, burrito, poke bowl |
| 4 | bánh mì, breakfast burrito, Jamaican beef patty |

**comfort** (0 not a comfort food, 4 classic comfort food)

| | Anchors |
|---|---|
| 0 | sashimi, ceviche, green papaya salad |
| 1 | Caesar salad, poke bowl, fresh spring rolls |
| 2 | pad thai, tacos al pastor, gyro |
| 3 | pho, butter chicken, fried rice |
| 4 | mac and cheese, biscuits and gravy, grilled cheese and tomato soup |

**price** (per person for the dish itself, US 2026)

| | Range | Anchors |
|---|---|---|
| 1 | under $12 | tacos al pastor, bánh mì, pupusas |
| 2 | $12–20 | pho, pad thai, chicken tikka masala |
| 3 | $20–35 | steak frites, paella, galbi |
| 4 | over $35 | ribeye steak, sashimi platter, churrascaria picanha |

## Slots

A weight from 0 to 1 for each time of day: how natural it is for a US diner to order this dish then. 1 = a first choice at that time; 0.5 = a normal choice; 0.2 = possible but odd. Leave out a slot or write 0 when it would be strange. At least one slot must be 0.5 or more.

The engine's hours: breakfast 05–10, brunch 10–12 on weekends, lunch 11–14:30, afternoon 14:30–17 (snacks, coffee, dessert, boba), dinner 17–21:30, late 21:30–05 (after bars, night shifts, late-night spots).

Example: pho is `{"breakfast": 0.6, "lunch": 1, "dinner": 0.8, "late": 0.4}`. Pancakes are `{"breakfast": 1, "brunch": 1, "lunch": 0.3}`. Churros are `{"afternoon": 0.8, "dinner": 0.4, "late": 0.6}`.

Score how US diners eat the dish, not its home country: congee is breakfast in Guangzhou, and also in US Cantonese cafés, so it gets breakfast; pho is breakfast in Hanoi but mostly lunch here, so breakfast stays at 0.6.

## Popularity, availability, seasons

- `popularity` (0–1): how often US diners pick this dish when they eat this cuisine. 0.9 = the cuisine's best seller (pad thai, chicken tikka masala); 0.5 = a common order; 0.2 = a specialty a few people seek out.
- `availability` (1–5): how easy it is to find nearby in a mid-size US city. 5 = almost any restaurant of the cuisine, or many kinds of places, serve it (cheeseburger, pad thai); 4 = most restaurants of the cuisine; 3 = about half of them; 2 = only some, or only in larger cities; 1 = rare, a specialty shop.
- `seasons`: multipliers 0.5–1.5 for `spring`, `summer`, `autumn`, `winter`; leave a season out for 1. Use them only when the pull clearly changes: hot soups and stews `{"winter": 1.3, "summer": 0.8}`; frozen desserts and cold noodles `{"summer": 1.4, "winter": 0.6}`; pumpkin and apple desserts `{"autumn": 1.3}`. Most dishes need `{}`.

## Search terms

`search` decides what we send to Yelp to find a place.

- `term`: what a person would type into Yelp to find this dish, 1–4 words, specific to the dish: `"pho"`, `"breakfast burrito"`, `"xiao long bao"`, `"chicken tikka masala"`. Not the cuisine (`"thai"` is wrong for pad thai). Prefer the name on US menus; drop words like "authentic" or "the best".
- `alt`: 0–3 other terms people type (`"vietnamese noodle soup"`, a plural, a common spelling).
- `fallback`: a lower-case cuisine or category to search when the dish finds nothing nearby: `"vietnamese"`, `"breakfast"`, `"bakery"`, `"bubble tea"`, `"dim sum"`.

## Ingredients and allergens

The engine derives every diet and allergen fact from these fields. Read rules 1–10 in `README.md` ("Rules for dish authors") before you start; the points below are the ones drafters miss most.

### `ingredients`

- Ids from `ingredients.json`, the typical recipe, including the cooking fat, the stock, the sauce, the wrapper and the garnish that comes on the plate.
- Use the composite when it exists (`soy_sauce`, `chicken_stock`, `red_curry_paste`, `flour_tortilla`), not its parts. The composite carries hidden classes, such as the wheat in soy sauce.
- Leave out condiments served on the side unless most diners add them (lime wedge, yes; table hot sauce, no).

### `mayContain`

Allergen classes (not ingredients) that some kitchens put in the recipe and others do not: bouillon in the rice, a nut garnish some places add, beef tallow at the chains that fry in it. Any of the 18 classes. It fails every preset that excludes the class, allergy or not.

Do not repeat a class the dish already gets another way; the checker rejects it. Classes come in three other ways:

- `enums.json` → `cuisineMayContain` adds them for your cuisine.
- A listed ingredient contains them.
- A listed ingredient carries its own `mayContain` (see below).

Some ingredients in `ingredients.json` carry their own `mayContain`: classes that many kitchens' version holds and others' does not. Restaurant stock is often made from a base, so `chicken_stock`, `beef_stock`, `vegetable_stock`, `fish_stock` and `seafood_stock` carry `gluten`, `soy` and `dairy`, and so does `tamale_dough`, which is beaten with stock. Asian restaurant dishes use `asian_chicken_stock` instead of `chicken_stock`: it is made with chicken powder, so it also carries `egg`. `pie_crust` and `cornbread` carry `pork` and `meat` for lard or bacon fat. The checker folds these into the dish's `mayContain`. A dish that lists a Western stock therefore never claims `gluten_free`, `soy_free` or `dairy_free`. If a kitchen is known to make its stock from scratch, you still list the stock; the fold stays.

### `crossContact`

Allergen classes that reach the dish through shared equipment, not the recipe: a fryer, grill, wok, tandoor, scoop or tray. Any of the 18 classes. It fails the allergy presets (`allergy: true` in `enums.json`); the other presets pass, and the app shows `crossContactNotice` ("May share a fryer, grill or other equipment with {class}."). A class may not be in both `mayContain` and `crossContact` on one dish, and a class the dish contains or already gets in `mayContain` may not be in `crossContact`.

The fryer rule (README rule 6): a deep-fried dish shares its fryer with whatever else that kind of kitchen fries.

- The kitchen also fries seafood (fish fry, seafood shack, Cajun, Southern, Mexican, Japanese tempura, Chinese-American): `crossContact` `fish`, `shellfish`.
- The kitchen also fries breaded or battered items: `crossContact` `gluten`.
- The kitchen also fries pork (egg rolls, katsu, lumpia, Chinese-American): `crossContact` `pork`, `meat`.

Woks seasoned with soy sauce add `soy` and `gluten` the same way. Use the rule for other shared equipment you know of. A pure-vegetarian kitchen (many South Indian places) does not get `pork` or `fish`. Pan-fried dishes are not deep-fried.

### `absentChecked`

Ingredient ids you have checked are **not** in the typical recipe, written so the checker stops asking. The checker asks through hidden-ingredient rules: "Thai curry: list fish sauce or shrimp paste, or put both in absentChecked". A group is satisfied when the dish lists one of its ids, or when every id in the group is accounted for. An id is accounted for when it is in `absentChecked`, or when every class it carries (leaving out `animal_product`) is already in the dish, from its ingredients or its `mayContain`. Fries with `mayContain` `meat`, `beef`, `gluten`, `dairy` account for beef tallow and beef flavoring. Steak frites accounts for beef tallow with its steak and puts `beef_flavoring` in `absentChecked`. An id with no classes, such as `vegetable_oil`, is accounted for only in `absentChecked`. `absentChecked` is a promise to the allergen reviewer: never use it only to quiet the checker. If you are not sure, list the ingredient instead.

### `adaptable`

For vegetarian and vegan only. Use it when a typical restaurant will leave an item off on request: `{"remove": "bacon", "note": "Most places will leave out the bacon."}`. Rules the checker enforces:

- `remove` must be listed in `ingredients`.
- It cannot be a `base` ingredient (stocks, broths, sauces, pastes, fats, doughs, batters): those are cooked in and cannot be held.
- Removing it must matter to vegetarian or vegan. It never helps an allergy: "hold the peanuts" is not adaptable, because the kitchen still handles peanuts.
- After every removal, the rest of the dish must pass vegetarian (or vegan, when what you remove is egg, dairy or honey).

### `claims`

Double entry. Write the preset ids from `enums.json` → `restrictions` that you believe the typical recipe meets, from your own knowledge of the dish, then let the checker compare. Claims must equal exactly the presets the ingredients pass, no more and no fewer:

- A claim the ingredients do not support is an error (`claims`): "vegan" with `fish_sauce` listed. Either the claim or the ingredient list is wrong; find out which.
- A preset the ingredients pass that you did not claim is an error (`claims-unclaimed`). Read it as a question: "the ingredients say this dish has no egg; is that true?" If the typical recipe has egg, you forgot to list it: add it. If it truly has none, add the claim. Never drop an ingredient to make a claim pass, and never leave a claim out to stay careful: the list of ingredients is what keeps people safe, and claims check it.

The twelve presets: `vegetarian`, `vegan`, `gluten_free`, `dairy_free`, `egg_free`, `soy_free`, `fish_free`, `shellfish_free`, `sesame_free`, `nut_free`, `halal`, `kosher`. The checker judges claims as if the dish were approved and counts `adaptable` items as present (a burrito with removable bacon does not claim vegetarian). Claims are data only; never write a diet word in `name`, `aliases` or `blurb` unless the dish claims it.

## Missing ingredients

If the typical recipe needs an ingredient that `ingredients.json` lacks:

1. Do not invent an id, and do not pick a near match.
2. Leave the dish out of your cuisine file.
3. Add it to `<cuisine>.missing.json` in your drafts folder:

   ```json
   {"cuisine": "indian", "missing": [
     {"id": "khoya", "name": "Khoya", "classes": ["dairy", "animal_product"],
      "note": "Milk cooked down to solids; the base of many gulab jamun recipes.",
      "neededBy": ["gulab-jamun"]}
   ]}
   ```

   `classes` is your best reading of the allergen classes; when unsure, include the class and say why in `note`. The vocabulary owner adds the ingredient in its own change, and then you draft the dish.

The checker validates this file too: the id must be new and snake_case, the classes must exist, and each `neededBy` must be in your allocation.

## A finished dish

```json
{"id": "breakfast-burrito", "name": "Breakfast burrito", "aliases": ["bacon breakfast burrito"],
 "cuisines": ["american", "mexican"], "course": "main", "format": "handheld",
 "slots": {"breakfast": 1, "brunch": 0.8, "lunch": 0.4, "late": 0.3},
 "attr": {"temp": 3, "spice": 1, "rich": 3, "fresh": 1, "familiar": 4, "speed": 4, "comfort": 3, "price": 1},
 "textures": ["soft", "fluffy"], "proteins": ["egg", "pork"], "seasons": {},
 "popularity": 0.7, "availability": 5,
 "ingredients": ["flour_tortilla", "egg", "bacon", "potato", "cheddar", "salsa", "vegetable_oil"],
 "mayContain": [],
 "crossContact": [],
 "adaptable": [{"remove": "bacon", "note": "Most places will leave out the bacon."}],
 "absentChecked": [],
 "claims": ["soy_free", "fish_free", "shellfish_free", "sesame_free", "nut_free"],
 "search": {"term": "breakfast burrito", "alt": ["breakfast burritos"], "fallback": "breakfast"},
 "imageKey": "dish/breakfast-burrito",
 "blurb": "Eggs, bacon, potato and cheese rolled in a flour tortilla",
 "review": {"status": "draft", "allergenReviewer": null, "date": "2026-12-10"}}
```

## Before you hand in

Your drafts folder holds `<cuisine>.json` and, if needed, `<cuisine>.missing.json`. Nothing else of yours goes anywhere; the vocabulary owner copies the files into `dishes/` and adds the missing ingredients.

1. Check both files together; it must print `0 errors` (replace `thai`; leave out the second path if you have no missing file):

   ```
   python -I "$USERPROFILE/Documents/projects/what-should-i-eat-ios/.claude/worktrees/catalogue-foundations/Packages/WSIEKit/Catalogue/tools/dish_check.py" "$LOCALAPPDATA/Temp/claude/s/736670965750/scratchpad/drafts/thai.json" "$LOCALAPPDATA/Temp/claude/s/736670965750/scratchpad/drafts/thai.missing.json"
   ```

2. Every dish in your allocation is either in your file or named in `neededBy` in your missing file.
3. Run coverage over the whole drafts folder and note any failing line your cuisine could help with. Most lines fail until every cuisine is in; do not add dishes to fix them, report them. Lines that start with `warning` are for the vocabulary owner and do not fail the run.

   ```
   python -I "$USERPROFILE/Documents/projects/what-should-i-eat-ios/.claude/worktrees/catalogue-foundations/Packages/WSIEKit/Catalogue/tools/dish_check.py" --coverage "$LOCALAPPDATA/Temp/claude/s/736670965750/scratchpad/drafts"
   ```
