# Drafting dishes

This guide is for the person or agent who drafts one cuisine file. Read it all once. The vocabulary rules behind it live in `README.md`; you only need the parts this guide points to.

## Your job

Drafters do not write in the repo. Two folders matter (the commands below are for Git Bash, run from the repo root, with `DRAFTS` set to the drafts folder your brief names):

- the vocabulary and checker: `Packages/WSIEKit/Catalogue` (read only for you);
- your drafts folder: `$DRAFTS`.

1. Open `dishes/_allocation.json` in the vocabulary folder. Your cuisine's list gives the id and name of every dish you draft. Draft those and no others. To add, drop or move a dish, ask; do not edit the allocation yourself.
2. Write `<cuisine>.json` in your drafts folder:

   ```json
   {"cuisine": "thai", "dishes": [ {...}, {...} ]}
   ```

   The file name and `"cuisine"` are the cuisine id from `enums.json`. Every dish has `"review": {"status": "draft", "commit": null, "fingerprint": null, "allergenReview": null, "panel": null}`. Never edit it by hand: `--approve <id>` writes an approval once every condition in `reviews/README.md` holds, and `--demote-stale` sets a dish whose facts changed back to draft.
3. Run the checker until it prints `0 errors` (replace `thai` with your cuisine id):

   ```
   python -I "Packages/WSIEKit/Catalogue/tools/dish_check.py" "$DRAFTS/thai.json"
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
| `aliases` | other names people use, 0–4 (e.g. "beef pho"). No diet words. Aliases only match typed text; the app never shows one as the dish name, so an alias may drop the protein word a counter-choice name holds ("pad thai" for "Chicken pad thai"; README rule 11). No brand names in aliases or search terms ("dole whip", "nescafe frappe", "rum and coke"); a dish whose common menu name is the brand keeps it (Spam musubi, Aperol spritz, Nutella crepe). No list can name every brand, so the checker does not test this; the editor checks it before a dish lands. |
| `cuisines` | your cuisine first; add a second only for a real fusion or shared dish |
| `course` | `main`, `side`, `snack`, `dessert`, `drink` |
| `format` | `bowl`, `noodles`, `noodle_soup`, `soup`, `rice`, `handheld`, `plate`, `salad`, `bread`, `shareable`, `pastry`, `drink`. A drink has course `drink` and format `drink`; nothing else uses either (rule `drink`). |
| `alcoholic` | Drinks only, and every drink: `true` when an ingredient is beverage alcohol (`beverageAlcohol` in `ingredients.json`: beer, wine, spirits, liqueurs, sake), else `false`. A drink whose only alcohol is a flavouring (vanilla extract in a milkshake) is `false`; its `alcohol` class still filters as usual. Only listed ingredients count, on purpose: the field says what the drink is as typically served, so rum in `sometimes` leaves it `false`, and its `alcohol` class still reaches mayContain and filters. The checker fails any other value (rule `drink`). |
| `slots`, `attr`, `seasons`, `popularity`, `availability` | see below |
| `textures` | 1–3 from `enums.json` that a diner would name first |
| `proteins` | the main protein(s); `none` alone for dishes without one. Each protein must come from a listed ingredient. `other_meat` is any land-animal meat that is not beef, pork, lamb or goat (rabbit, venison, bison, camel); it needs an ingredient with `meat`. |
| `ingredients`, `sometimes`, `sources`, `mayContain`, `crossContact`, `equipment`, `crossContactChecked`, `adaptable`, `absentChecked`, `claims` | see "Ingredients and allergens". `sometimes`, `sources` and `crossContactChecked` are optional and default to empty. `equipment` is required, even when empty. |
| `search` | see "Search terms" |
| `imageKey` | `dish/<id>` |
| `art` | optional; `form`, the shape of the food in the picture, from `enums.json` `art`, where `means` says what each word draws. A word with `shows` draws a food (`whole_steak`, `corn_dog`), so `ingredients` must hold that food: one id from every group of `shows`. Leave it out when the picture needs no such word. A change costs no approval |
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

- `term`: what a person would type into Yelp to find this dish, 1–4 words, specific to the dish: `"pho"`, `"breakfast burrito"`, `"xiao long bao"`, `"chicken tikka masala"`. Not the cuisine (`"thai"` is wrong for pad thai). Prefer the name on US menus; drop words like "authentic" or "the best". Where the counter asks which protein (pad thai, curries, lo mein, burritos; `counterChoice` in `hidden-ingredients.json`), the dish `name` says the protein the record holds ("Chicken pad thai"), and a vegetable or tofu record says it in `term` as well (`"vegetable lo mein"`), so the place Yelp finds makes that version.
- `alt`: 0–3 other terms people type (`"vietnamese noodle soup"`, a plural, a common spelling).
- `fallback`: a lower-case cuisine or category to search when the dish finds nothing nearby: `"vietnamese"`, `"breakfast"`, `"bakery"`, `"bubble tea"`, `"dim sum"`.
- Write all three in lower case. A title on the places screen shows the term with its capitals ("Places for Thai basil chicken"): cuisine words come from the cuisine labels, other proper nouns from `termSpellings` in `enums.json`. A dish name is held to the same spelling (`name-spelling`), so a proper noun inside a name fails until the list has it. A proper noun that only starts a name, or stands only in a search term, cannot fail: add it by hand.

## Ingredients and allergens

The engine derives every diet and allergen fact from these fields. Read rules 1–11 in `README.md` ("Rules for dish authors") before you start; the points below are the ones drafters miss most.

### `ingredients`

- Ids from `ingredients.json`, the typical recipe, including the cooking fat, the stock, the sauce, the wrapper and the garnish that comes on the plate.
- Use the composite when it exists (`soy_sauce`, `chicken_stock`, `red_curry_paste`, `flour_tortilla`), not its parts. The composite carries hidden classes, such as the wheat in soy sauce.
- A dip or sauce the kitchen plates with the dish by default counts (as `sometimes`); bottles on the table do not. List it in `ingredients` instead when nearly every kitchen plates it (nuoc cham with cha gio, tentsuyu with tempura), or keep it in `sometimes` when only some do (soy dipping sauce with scallion pancakes, tzatziki with a falafel wrap). Table bottles and packets stay out (hot sauce, ketchup for fries), except soy sauce with sushi and sashimi: the dish is eaten dipped in it and some chefs brush the fish with nikiri, so it goes in `sometimes` (hidden rule `sushi_soy`). A lime wedge on the plate is listed.

### `sometimes`

Ingredient ids that some kitchens add and others do not: oyster sauce in the marinade, the shrimp some egg rolls hold, a dip some places plate. Each id must be in `ingredients.json` and may not also be in `ingredients` or `absentChecked`.

- The dish gets `mayContain` for each id's classes and for the id's own `mayContain`, so `sometimes: ["chicken_stock"]` brings `poultry` and `meat` plus `gluten`, `soy` and `dairy`.
- A user who types an ingredient ("no lard") excludes dishes that carry it in `sometimes`, as they would if it were listed.
- An `adaptable` entry may name a `sometimes` id: a kitchen that adds the bacon leaves it off on request, and one that never adds it has nothing to hold. Its classes are then `adaptable`, not `mayContain`. Without an entry, bacon in `sometimes` keeps the dish from vegetarian.
- In a hidden-rule group, a `sometimes` id counts as accounted for, never as listed, unless it is a `leave_off` item, which answers no rule (see `absentChecked`).

Use `sometimes` before a bare class in `mayContain` whenever one ingredient explains the variation.

A variant ordered under another name ("chicken alfredo") or an add-on the diner must ask for (extra bacon, soy milk) is not a `sometimes` ingredient; what some kitchens plate unasked is (README rule 11, base order).

### `sources`

A side some kitchens plate with the dish (cornbread with red beans, salan with biryani, a cookie on the crème brûlée) goes in `sometimes` only when a US restaurant's own menu, opened and read, shows the pair. A recipe, an encyclopedia, an article, a listing or review site, or a search snippet does not count: those say what cooks can serve, not what restaurants plate. Record each menu read:

```json
"sources": [{"kind": "us_menu", "for": ["rice_and_peas"],
             "source": "<US restaurant, city, ST: the address read: the menu line>"}]
```

- `kind` comes from `enums.json` `sourceKinds`; each kind says what counts and whether it proves a side (`provesSide`). `us_menu` is the only kind.
- `for` names ids the dish lists or has in `sometimes`.
- `source` names the page read and carries its URL, for every kind.
- The checker requires an entry only for a side that is a dish of its own (its record names the dish in `dish`: rice and peas, cornbread, festival), since that is the side most easily added from a recipe (`side-source`). The rule binds every side; the reviewer checks the rest.
- A side with no menu read stays out of the dish. When a review asked for it, its finding in `reviews/findings.json` stays open until a menu turns up.

### `mayContain`

Allergen classes (not ingredients) that some kitchens put in the recipe and others do not, when no single ingredient explains it: a nut garnish some places add, egg wash on some breads. Any class except `meat`, `poultry`, `pork`, `beef`, `fish`, `shellfish`, `nonkosher_fish`, `nonkosher_meat` and `other_animal`: those name the ingredient in `sometimes`, and the checker rejects them here (`may-contain-named`). It fails every preset that excludes the class, allergy or not.

Do not repeat a class the dish already gets another way; the checker rejects it. Classes come in four other ways:

- `enums.json` → `cuisineMayContain` adds them for your cuisine, unless the dish is a drink.
- A listed ingredient contains them.
- A listed ingredient carries its own `mayContain` (see below).
- A `sometimes` ingredient contains or carries them.

Some ingredients in `ingredients.json` carry their own `mayContain`: classes that many kitchens' version holds and others' does not. Restaurant stock is often made from a base, so `chicken_stock`, `beef_stock`, `vegetable_stock`, `fish_stock` and `seafood_stock` carry `gluten`, `soy` and `dairy`, and so does `tamale_dough`, which is beaten with stock. Asian restaurant dishes use `asian_chicken_stock` instead of `chicken_stock`: it is made with chicken powder, so it also carries `egg`. Chinese and Taiwanese dishes use `chinese_house_stock` instead: the house stock adds pork bones (and often Shaoxing wine), so it also carries `pork`, `meat` and `alcohol`; the checker fails `asian_chicken_stock` in those cuisines (`cuisine-id`). The same check keeps `pork_stock` out of Japanese, Chinese and Taiwanese dishes (`pork_bone_broth`) and out of Vietnamese ones (`vietnamese_pork_stock`), `beef_stock` out of Vietnamese ones (`beef_bone_broth`), `plain_breadcrumbs` out of Italian ones (`breadcrumbs`) and Mexican `chorizo` out of Spanish ones (`spanish_chorizo`). `pie_crust`, `cornbread`, `mojo` and `flour_tortilla` carry no `pork` or `meat`: the fat a kitchen's product uses is kitchen practice (see the catalogue README). The checker folds these into the dish's `mayContain`. A dish that lists a Western stock therefore never claims `gluten_free`, `soy_free` or `dairy_free`. If a kitchen is known to make its stock from scratch, you still list the stock; the fold stays.

### `crossContact`

Allergen classes that reach the dish through shared equipment, not the recipe: a fryer, grill, wok, tandoor, scoop or tray. Any class in `enums.json`. It fails the allergy presets (`allergy: true` in `enums.json`); the other presets pass, and the app shows `crossContactNotice` ("May share a fryer, grill or other equipment with {class}."). A class may not be in both `mayContain` and `crossContact` on one dish, and a class the dish contains or already gets in `mayContain` may not be in `crossContact`.

Write out implied classes in both fields. `classImplies` in `enums.json` says every pork is also meat and every meat, dairy or egg is also an animal product. After the checker works out each class's status, an implied class must stand at the same status or higher (`implied-class`; order: contains, mayContain, adaptable, crossContact). So `crossContact` `pork` on a dish with no animal ingredient also needs `meat` and `animal_product`, and `crossContact` `dairy` on a potato dish needs `animal_product`. A class the dish already holds higher (beef gives `animal_product` as contains) needs nothing more. The engine also takes this closure itself (`docs/engine-spec.md`), as a second guard for a dish that slips past lint; lint still makes the data state every implied class.

The fryer rule (README rule 6): a deep-fried dish shares its fryer with whatever else that kind of kitchen fries.

- The kitchen also fries seafood (fish fry, seafood shack, Cajun, Southern, Mexican, Japanese tempura, Chinese-American): `crossContact` `fish`, `shellfish`.
- The kitchen also fries breaded or battered items: `crossContact` `gluten`, and `soy` from breaded chicken's soy protein.
- The kitchen also fries cheese items (mozzarella sticks, crab rangoon, cheese fritters): `crossContact` `dairy`.
- The kitchen also fries chicken, pork and beef (tenders, wings, katsu, egg rolls, lumpia, kibbeh): `crossContact` `meat`, `poultry`, `pork`, `beef`.

The fryer rule asks for every class in its `shares` on every fried dish; the lines above give the reasons for most of them. Other equipment works the same way, and a rule can add classes for one cuisine's kitchens (`sharesByCuisine`): a Korean barbecue grill also cooks egg and corn cheese, an American diner griddle also cooks bacon, beef and chicken or turkey burgers and peanut-butter pancakes. Each rule's classes live only in its `shares` and `sharesByCuisine` in `hidden-ingredients.json`.

Woks seasoned with soy sauce add `soy` and `gluten` the same way. Use the rule for other shared equipment you know of. A pure-vegetarian kitchen (many South Indian places) does not get `pork` or `fish`. Pan-fried dishes are not deep-fried.

### `equipment`

The shared equipment the typical restaurant cooks this dish on, as equipment rule ids (`equipmentRules` in `hidden-ingredients.json`): `fryer`, `tandoor`, `grill`, `plancha` (taqueria flat-top), `griddle` (breakfast or crêpe flat-top), `wok`, `steamer`, `blender`, `steam_wand`, `sushi_bar`, `bakery_case` (pastry and pie case), `bagel_counter`, `scoop_well` (ice cream dipping well), `pizza_deck` (pizzeria make line and oven), `boba_shaker`. Required on every dish; `[]` when none applies. Fill it in from how the dish is cooked, the way you fill in ingredients, not from its name: enchilada tortillas are flash-fried, so enchiladas get `fryer`; anticuchos are grilled; a dosa cooks on the griddle. Leave out a rule an ingredient already brings: an ingredient with an `equipment` fact (`french_fries`, `tempura_batter`, `tortilla_chips`, `bara`, `fried_pita` in the fryer, `pancake_batter` and `dosa_batter` on the griddle, `bao_bun` on the steamer, `naan` in the tandoor; `ingredients.json` has the full set) gives the dish that rule, whether it is listed, removable or in `sometimes`, and the checker rejects the rule stated twice. When a dish's fried part is its own ingredient, prefer an ingredient with the fact (`fried_pita` for fattoush) to a dish-level entry.

The checker asks for each rule's decision (`equipment:<id>`). Names stay as a cross-check: when the name or an alias says a fried word (fried, tempura, katsu, wings, egg roll; the list is `equipmentRules`, with exceptions such as "fried rice" and "fresh spring roll"), `fryer` must be in its equipment; fryer ingredients such as `french_fries` and `tempura_batter` bring it themselves; the same holds for every rule's keywords. A dish with a rule in its equipment needs `crossContact`, or `"crossContactChecked": {"steamer": ["shellfish", "meat", "poultry", "pork"]}` when it already carries every class the equipment adds for the dish's cuisines (har gow's shrimp, lard and chicken bouillon carry shellfish, pork, meat and poultry). The list names the classes you checked and must equal the rule's shares for the dish's cuisines, in class order; the checker prints the list to write. When a rule widens, its check marks fail until someone checks each dish again. Never use `crossContactChecked` only to quiet the checker; the reviewer reads each one.

### `absentChecked`

Ingredient ids you have checked are **not** in the typical recipe, written so the checker stops asking. The checker asks through hidden-ingredient rules: "Thai curry: list fish sauce or shrimp paste, or put both in absentChecked". A group is satisfied when the dish lists one of its ids, or when every id in the group is accounted for. An id is accounted for when it is in `absentChecked` or `sometimes`, or when every class it contains or may contain (its own `mayContain` too) is already a contains or may-contain status of the dish, from any source: ingredients, `sometimes`, `mayContain`, an ingredient's own `mayContain` or the cuisine defaults. Plain fries put `beef_tallow` and `beef_flavoring` in `absentChecked`: the frying fat is kitchen practice. Steak frites accounts for beef tallow with its steak and puts `beef_flavoring` in `absentChecked`. An id with no classes, such as `vegetable_oil`, is accounted for only in `absentChecked` or `sometimes`. The id's own may-contains must be covered too: a chicken curry's chicken covers the stock's poultry, but not the gluten, soy and dairy a stock base may bring, so the checker asks about the stock until the dish states it, puts it in `sometimes` (the Thai curries and larb do) or confirms it absent. A `leave_off` item (see `adaptable`) answers no rule. Dishes that fail only through a twin stock, a coarse record or a question that waits on a reviewer are held in `hidden-ingredients.json` `accountingExceptions`; do not add one without the catalogue owner. `absentChecked` is a promise to the allergen reviewer: never use it only to quiet the checker. If you are not sure, list the ingredient instead. Kitchen practice that only changes a diet claim (lard, bacon fat or beef tallow as the fat, stock in place of water) is the exception: it goes here by judgment (catalogue README rule 1), and a reviewer finding that asks for it back closes as `restaurant_dependent` (`reviews/README.md`). A product only one cuisine's kitchens buy (`cuisineOnly` in `cuisineIds`, such as `chinese_house_stock`) is accounted for in every other cuisine's dishes without a word, and those dishes may not name it. Some rules refuse the promise for all their ids (`noAbsentCheck`): gazpacho's bread and pho's broth and fish sauce define the dish, so a kitchen that leaves one out goes in `sometimes`.

### `adaptable`

For vegetarian and vegan only. Each entry names the items a diner can ask the kitchen to go without, and how:

```json
"adaptable": [{"remove": ["bacon"], "ask": "leave_off", "note": "Most places will leave out the bacon."},
              {"remove": ["fish_sauce", "oyster_sauce", "asian_chicken_stock"], "ask": "kitchen_version",
               "note": "US pho shops sell vegan pho on a vegetable broth.",
               "sources": ["<US restaurant, city, ST: its own menu address: the menu line>", "<a second one>"]}]
```

- `ask` comes from `enums.json` `asks`, and each ask carries its rules there: `allowsBase`, `minSources`, `manyItems`, `atPlating` (the item is added at plating, so it answers no hidden-ingredient rule). `leave_off`: the cook adds the item at plating and leaves it off on request (a garnish, topping or side sauce). `kitchen_version`: kitchens commonly make the dish without the items, under the same name; a version sold under its own name ("veggie burrito") is a separate dish record, not an entry (`adaptable-ask`).
- `remove` is a list. `leave_off` holds exactly one item; give each held item its own entry. `kitchen_version` may hold several, when the version leaves out all of them (pho with vegetable broth and no fish or oyster sauce).
- `sources` (`kitchen_version` only, and required there): at least two different US restaurants, each with its city and the address of its own menu or site, showing the whole version (every removed item gone). A chain counts once. A review site, a listing (HappyCow, Yelp, allmenus) or a search snippet does not count, and neither does a place whose whole menu already meets the restriction (an all-vegan place for a vegan version). Fewer than two: no entry (`adaptable-ask` checks the count and the addresses; the reviewer checks the rest).
- Every item must be listed in `ingredients` or in `sometimes` (`adaptable-missing`).
- `leave_off` cannot name a `base` ingredient (stocks, bouillons, fish and oyster sauce, other sauce bases, fats, doughs, batters): those are cooked in and cannot be held (`adaptable-base`).
- Removing an item must matter to vegetarian or vegan. It never helps an allergy: "hold the peanuts" is not adaptable, because the kitchen still handles peanuts (`adaptable-diet-only`).
- Each entry alone must make the dish pass vegetarian or vegan: the app shows one entry, so an entry that helps only beside another never shows (`adaptable-pass`). Holding the cheese passes nothing while the butter keeps the dairy; holding the tzatziki passes nothing while the toum stays.
- Every item of a many-item entry must be needed: drop it and the entry no longer passes what it passed (`adaptable-no-effect`).
- One error per cause: when a per-item rule (not listed, base, diet-only) reports an item, the entry rules stay quiet about it.
- A class only marked items bring is `adaptable`, never `contains` or `mayContain`. When the kitchen holds the item but still cooks the dish on the same grill or in the same fryer, also put the class in `crossContact` ("hold the bacon" on a shared flat-top): after the removal vegetarian and vegan judge it as `crossContact`, and the app shows both notices.
- Evidence for `leave_off`: a US menu or source showing the item on top or on the side. An entry whose only evidence is a recipe may be drafted but cannot be approved.

Diet presets show an *adaptable* dish by default, with the ask line; the engine works it out (`docs/engine-spec.md`, "Ask without").

### `claims`

Double entry. Claims list only the presets the dish passes as served; an *adaptable* dish does not claim the preset it can ask for. Write the preset ids from `enums.json` → `restrictions` that you believe the typical recipe meets, from your own knowledge of the dish, then let the checker compare. Claims must equal exactly the presets the ingredients pass, no more and no fewer:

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
 "adaptable": [{"remove": ["bacon"], "ask": "leave_off", "note": "Most places will leave out the bacon."}],
 "absentChecked": [],
 "claims": ["soy_free", "fish_free", "shellfish_free", "sesame_free", "nut_free"],
 "search": {"term": "breakfast burrito", "alt": ["breakfast burritos"], "fallback": "breakfast"},
 "imageKey": "dish/breakfast-burrito",
 "blurb": "Eggs, bacon, potato and cheese rolled in a flour tortilla",
 "review": {"status": "draft", "commit": null, "fingerprint": null, "allergenReview": null, "panel": null}}
```

## Before you hand in

Your drafts folder holds `<cuisine>.json` and, if needed, `<cuisine>.missing.json`. Nothing else of yours goes anywhere; the vocabulary owner copies the files into `dishes/` and adds the missing ingredients.

1. Check both files together; it must print `0 errors` (replace `thai`; leave out the second path if you have no missing file):

   ```
   python -I "Packages/WSIEKit/Catalogue/tools/dish_check.py" "$DRAFTS/thai.json" "$DRAFTS/thai.missing.json"
   ```

2. Every dish in your allocation is either in your file or named in `neededBy` in your missing file.
3. Run coverage over the whole drafts folder and note any failing line your cuisine could help with. Most lines fail until every cuisine is in; do not add dishes to fix them, report them. Lines that start with `warning` are for the vocabulary owner and do not fail the run. Run it once more over your file alone and state, in your hand-off, your cuisine's food count for each preset (the report's `total` column), so a thin preset shows while drafting rather than after.

   ```
   python -I "Packages/WSIEKit/Catalogue/tools/dish_check.py" --coverage "$DRAFTS"
   ```

## Review log

Five allergen reviews read the first 419 dishes. They came before the review ledger and do not count toward approval; the allergen round in `reviews/README.md` replaces them. Each kind of finding below says whether a check now catches it fully, partly or not at all, and where the reviewer must still look.

| Finding | Example | Caught | By |
|---|---|---|---|
| Scratch stock listed where most kitchens use a base | risotto, avgolemono, French onion soup claimed soy_free | Fully | Stock ingredients carry `gluten`, `soy`, `dairy` in their own `mayContain` (rule 5). `NAME_CLASSES` makes every new `*_stock`, `*_bouillon` and `*_broth` carry them. |
| Asian kitchens' chicken powder (milk, egg) | tom kha gai, wonton soup claimed dairy_free | Partly | `asian_chicken_stock`, and `TWINS` makes every hidden-rule group that accepts `chicken_stock` accept it too; `chinese_house_stock` (pork bones) for Chinese and Taiwanese dishes, held by `cuisine-id`. Chicken powder in wok sauces is open (below). |
| Bouillon rule matched the dish name only | pupusas and yuca frita list `salsa` but the name lacks it | Fully | `salvadoran_salsa` and `latin_bouillon_ingredients` match ingredients. Fresh Mexican taqueria salsa is open (below). |
| Commercial composite lacks a label class | buns and wafers without soy; `bao_bun` | Partly | `NAME_CLASSES` for buns, rolls, breads, crackers, wafers, stocks and bouillon. Composites with no name pattern (`imitation_crab` alcohol, liver spread soy, `demi_glace`) have no check: cite the label in the ingredient `note`. |
| Shared fryer not recorded | fried okra, samosa, orange chicken claimed shellfish_free; chole bhature, fattoush, anticuchos with no fryer or grill word | Fully | Every dish states its `equipment` (required), or inherits it from an ingredient's `equipment` fact (bhatura, naan), and `equipment:<id>` requires the classes that equipment `shares`, plus its `sharesByCuisine` entry for each of the dish's cuisines. Name keywords stay as a cross-check: a hit whose rule is not in the dish's equipment fails. |
| Equipment shares too narrow | fries with no poultry from the tenders' oil, an avocado roll with no cream cheese from the Philadelphia rolls, galbi with no egg from the grill rim | Partly | `equipment:<id>` enforces only the classes a rule names. The a1 returns widened the shares and added `sharesByCuisine` for classes only one cuisine's kitchen cooks there. Each `why` cites a US source; the reviewer still judges whether the list is complete. |
| Meat or seafood may-contain written as a bare class | `mayContain` pork for lard; shellfish for shrimp in egg rolls | Fully | `may-contain-named`: these classes come only through `sometimes`, so a typed ingredient ("no lard") finds them. |
| Composite bypassed by listing its parts | yuca con mojo listed olive oil, garlic, orange juice, lime | Partly | `composite`: a name or alias that says a `base` ingredient must list it unless the dish carries all its classes. Composites that are not `base`, or that the name does not say, are the reviewer's. |
| Recipe varies and a common version was left out | lard in Nashville hot paste, oyster sauce in lomo saltado, pisco | Not at all | `sometimes` records it once found; only a reviewer knows the recipe. Where a pattern repeats, it becomes a hidden rule (`fries_tallow`, `pie_crust` lard, `stew_wine`) or an ingredient's own `mayContain` (`fish_cake` shellfish, `french_fries` gluten from wheat-coated fries). The p1 panel's misses became rules: wine in East Asian fillings and pork (`asian_filling_wine`, `chinese_pork_wine`, `korean_pork_wine`), nikiri, braised Mexican meats, Western mains (`western_main_wine`), and the ingredient rules `wine_in_sauces` (marinara, alfredo, BBQ, jerk, seaweed salad) and `rennet_cheese`. A matched dish lists the wine in `sometimes` or checks it absent. The same round added rules for lard in Southern and Latin cooking (`southern_lard`, `latin_lard`), chicken stock in ramen, noodle soups, congee, wok sauces and dumpling fillings, pork in beef broths and ground meat (`beef_broth_pork`, `ground_meat_blend`, `ground_pork_blend`, `sausage_blend`), fish in Italian, wonton and jeon cooking (`italian_anchovy`, `wonton_broth_fish`, `korean_jeon_anchovy`), egg in fresh pasta and macaroni salad, peanut oil in Southern and American fryers (`peanut_oil_fryer`), soy-lecithin pan spray on breakfast griddles (`griddle_spray`, ingredient `cooking_spray`) and the ingredient rule `bought_soy` for ready-made doughs, batters and mixes. The a1 round added Worcestershire in buffalo sauce, ropa vieja, pollo a la brasa and US gazpacho (`worcestershire_dash`), oyster sauce in Filipino adobo and tapa, japchae, Jamaican oxtail and Taiwanese braises and popcorn chicken (`oyster_sauce_braise`), chicken bouillon in Caribbean curries (`caribbean_curry_bouillon`) and Chinese cold dressings (`chinese_cold_dish_powder`), chicken stock in Thai curries and larb (`thai_curry_stock`), beef stock powder in kimchi stew and tteokbokki (`korean_beef_powder`), peanut oil in beignet fryers and as a Cajun roux fat (`cajun_roux` may-contain), pan spray on home fries, and vanilla in house-brewed Thai tea, horchata and milkshakes (`drink_vanilla`); vanilla in ten desserts and horchata moved to `sometimes`, as many kitchens leave it out. The p1 one-offs were then counted by ingredient: one used in three or more is checked for a shared cause. Two had one: dairy in a shared fryer (cheese items; now in the fryer's `shares`) and mayonnaise on sandwiches (`sandwich_spread`). The rest share an ingredient but not a cause, and stay one-offs: egg (an egg wash, a cracked or boiled egg on top, egg in a batter), butter (basting, frying, a buttered side), soy sauce (fillings and marinades in four cuisines whose other savory dishes already carry soy) and peanut cross-contact (peanut-oil fryers, a crepe griddle, a bakery). |
| Dip plated with the dish left out | soy dipping sauce with scallion pancakes; tzatziki with dolmades and falafel wraps | Not at all | The dips rule ("`ingredients`" above). The swept formats (dumplings, spring rolls, tempura, satay, wraps, fritters) are done; a new dish is the reviewer's. |
| Sides that come on the plate left out | kofta plate without its rice pilaf; enchilada plates | Not at all | List the default sides, with `adaptable` where allowed. Once the sides are listed, the hidden rules ask about them. |
| Hidden rule too narrow or too broad | `fries_tallow` missed hash browns; `pie_crust_lard` passed on filling butter; rules forced lard on tamales de elote | Fully, once found | Fixed in `hidden-ingredients.json`; each rule change gets a `hidden:<id>` fixture in the self-test. |
| Kosher and halal facts the model could not see | wine in kosher dishes, rennet, poultry with fish, a pork fryer for halal | Fully | `enums.json` notices, `excludesTogether` poultry + fish, `crossContact` pork; the self-test checks the pair rule (`kosher_pair_cross`). |
| A class repeated or in two fields | `mayContain` egg on a dish whose stock carries egg | Fully | The checker rejects a `mayContain` or `crossContact` class the dish already derives (from ingredients, their `mayContain`, `sometimes` or the cuisine), and a class in both fields. |
| Claims that do not match the ingredients | claims copied from another dish | Fully | `claims` and `claims-unclaimed`; the error names each status, pairs included. |
| `absentChecked` or `crossContactChecked` that is not true | `lard` on a dish whose menu says lard | Only under a `noAbsentCheck` rule | Rule 4. No check can test a promise in general; the reviewer reads every entry. Once a review finds one false, the rule gets `noAbsentCheck` (gazpacho bread, pho broth). |
| Alias names a different dish | "boudin balls" (breaded), "harvest bowl" (a chain's bowl), "tonnarelli" (egg pasta) | Not at all | Reviewer only. Hidden rules, sentinels, the fryer rule and the composite check run over aliases, and the coverage run warns when two dishes share a name, but no check knows what an alias means. Names a review has found to mean another dish sit in `otherDishNames` (`sentinels.json`), and the checker rejects them in a name, alias or search term (`other-dish-name`); a new case still rests on the reviewer, then joins that list. An alias must name the same plate, or the plain name of a counter-choice family whose record the name pins ("pad thai" for "Chicken pad thai"); if it names a variant with other ingredients, drop it. |
| Over-blocking | `shellfish` on pan-fried chiles rellenos | Not at all | An extra class is the safe direction. The reviewer removes it with a reason. |

### Equipment decisions with nothing to add

These dishes carry a check mark because their recipe already holds every class the equipment shares for their cuisines: `acai-bowl` (blender), `har-gow` (steamer), `chirashi-bowl` (sushi_bar), `yachaejeon`, `tortilla-espanola` and `banh-xeo` (griddle), `egg-tarts` (bakery_case) and `patbingsu` (scoop_well); egg tarts hold peanut, tree nut and sesame as `mayContain` through the Chinese `cuisineMayContain` default, and patbingsu holds them through its `sometimes` peanut, its own `mayContain` tree nut and the Korean sesame default. No fried dish keeps a fryer check mark: since the fryer shares soy and the meat classes, every fried dish lacks at least one of them.

`crossContactChecked` asserts one thing: the dish's own recipe, `sometimes` included, already carries every class the equipment shares, so the equipment adds nothing. Each entry names those classes (`{"griddle": ["egg"]}`), so a check mark made against narrower shares fails once the rule widens (a1 findings F-0640, F-0651, F-0655, F-0664, F-0677 and F-0692: bare check marks hid the sushi bar's dairy, the fryer's cutlet meats and the Korean grill's egg and dairy). It never asserts that a kitchen keeps the equipment for this dish alone: a shared fryer, grill or wok is what a typical kitchen has. A dish that holds a shared class only in `crossContact` therefore leaves the check mark off, and lint fails the two together (`cross-contact-checked`). If a dish ever needs a dedicated-equipment claim, that is a new field with its reason, decided with the lead, not a check mark.

Under that rule `steak-frites`, `moules-frites`, `kibbeh` and `soy-milk-and-youtiao` lost their check marks: each holds the fryer's fish or shellfish (and kibbeh its egg) as `crossContact`, which already answers the fryer rule. When the fryer began to share dairy (cheese items: mozzarella sticks, crab rangoon, cheese fritters; three p1 one-offs had found it), `cha-gio`, `lumpia-shanghai` and `crispy-whole-fish` gained `crossContact` dairy and lost theirs too.

When the a1 returns widened the shares (fryer soy and meat classes; grill, wok, plancha and steamer meat classes; sushi bar egg and dairy; blender gluten and soy; per-cuisine grill, wok and griddle classes), 34 check marks lost their footing the same way and were removed, among them `shrimp-tempura`, `tempura-udon` and `fried-green-tomatoes` (fryer), `galbi`, `bulgogi` and `samgyeopsal` (Korean grill egg and dairy), `pad-thai` and the other Thai wok dishes (beef, pork), `california-roll` and `sashimi-platter` (sushi bar dairy), `mango-lassi` (blender gluten, soy), `dan-bing` (Taiwanese griddle fish), and `sisig` and `tapsilog` (Filipino griddle shellfish). Each now holds the missing classes in `crossContact`.

`lobster-roll` carries `crossContact` `fish` of its own, outside any rule: seafood shacks toast the split-top bun on the griddle that sears fish and mix the lobster salad beside it (finding F-0420). No other dish has that cause, so it stays on the dish; if a second seafood-shack griddle dish arrives, the cause becomes a rule. The fryer rule's exceptions cover names that only look fried: "fried rice", "pan fried", "stir fried", fresh spring and summer rolls. Saganaki's alias reads "pan-fried cheese" for that reason.

### Broth label audit

Labels read for the broths and bases. FS is a foodservice product, RT retail. "Snippet, unverified" means only a search-result snippet was read, not the page; the human sample should check those first. Facility-only lines are recorded as nothing (README "Changing these files").

| Id | Result | Sources |
|---|---|---|
| `anchovy_broth` | may contain shellfish, soy, gluten, dairy | CJ Dasida Anchovy, RT: shrimp, oyster, mussel, soy, wheat, milk (https://www.ssg.com/item/itemView.ssg?itemId=0000010535321, snippet, unverified; https://www.kurly.com/goods/1002206787). Chungjungone anchovy coin, RT: crustacean (https://dotasia.eu/en/products/chungjungone-single-coin-stock-anchovy-dipori-60g, snippet, unverified). Yuksu Time coin, RT: may contain soy, wheat, shellfish (https://www.weee.com/en/product/Yuksu-Time-Anchovy-Coin-Broth/3014936). |
| `beef_bone_broth` | may contain soy, gluten, dairy, fish | Minor's Beef Base, FS: soy, wheat (https://www.webstaurantstore.com/documents/nutrition/minors_beef_base-nutrition.pdf). Better Than Bouillon Roasted Beef, RT: milk, soy (https://hannaford.com/groceries/soups-canned-goods/broth-stock-bouillon/better-than-bouillon-premium-roasted-beef-base-8-oz-jar.html). Quoc Viet beef pho base: fish sauce (https://www.glutenfreewatchdog.org/product/quocviet-beef-flavored-pho-base-not-labeled-gf/1052, snippet, unverified). Fish stays a may-contain; a pho dish gets fish from its listed fish sauce. |
| `pork_bone_broth` | may contain dairy, soy, gluten, sesame | Wakou Creamy Tonkotsu base, FS: milk, wheat, soy, sesame (https://www.wakouusa.com/product/tonkotsu-ramen-soup-base-concentrated-chicken-pork-broth-for-ramen/). Custom Culinary Tonkotsu-Style, FS: milk, soy (https://data.attribytes.com/products/sell_sheet/by_distributor_and_sku/springfield/678212.pdf, snippet, unverified). Nippon Shokken Bansankan, FS: wheat, soy (https://argo.webstaurantstore.com/documents/nutrition/125nip630_ramen_soup_tonkotsu.pdf). Kikkoman Tonkotsu mix, FS: wheat, soy, sesame oil (https://kikkomanusa.com/foodservice/products/kikkoman-tonkotsu-ramen-soup-mix/). Lee Kum Kee pork bone base, FS: wheat, soy, sesame oil (https://usa.lkk.com/foodservices/products/japanese-style-pork-bone-soup-base). This closes the tonkotsu dairy question from the sample audit. |
| `vietnamese_pork_stock`, `pork_stock` | Vietnamese id added in this audit: may contain gluten, soy, dairy, fish, shellfish; plain pork stock unchanged | Quoc Viet Cot Sup Heo, RT, made in the USA: lard, shrimp extract, fish sauce, hydrolyzed soy and wheat protein (https://www.weee.com/ko/product/Quoc-Viet-Cot-Sup-Heo-Pork-Flavored-Soup-Base/2918575). Quoc Viet Cot Hu Tieu, RT, made in the USA: contains fish, shrimp, wheat (https://www.weee.com/ko/product/Quoc-Viet-Cot-Hu-Tieu-Pork-Flavored-Soup-Base/2918573). Minor's Pork Base, FS: soy, no gluten (https://minorsfoodservice.com/sites/default/files/downloads/Table-For-Everyone-Guide-to-Dining-Preferences.pdf). Knorr US pork bouillon not read (pages timed out or refused). |
| `demi_glace` | gluten and beef; may contain dairy, soy, alcohol (dairy and wine moved from classes) | Minor's Demi-Glace, FS: soy, wheat (https://argo.webstaurantstore.com/documents/nutrition/minors_demi_glace_sauce_concentrate_136_oz.pdf); a Nestlé page adds milk (snippet, unverified). More Than Gourmet Demi-Glace Gold: wheat, red wine (https://chefshop.com/Demi-Glace-Gold-15-oz-P6422.aspx). Makers disagree on milk, so dairy is a may-contain. |
| `clam_juice` | nothing to add | Cento, RT and FS spec: clams, salt (https://www.cento.com/corp/specs/7079670501.pdf). Bar Harbor lists a shared facility only (snippet, unverified). |
| `dashi` | nothing to add (already contains dairy) | Ajinomoto Hondashi: lactose (https://world.openfoodfacts.org/product/0071757030251/bonito-soup-stock). |
| `tomato_bouillon`, `chicken_bouillon`, `beef_bouillon`, `vegetable_bouillon` | nothing to add; each already carries at least what its labels list | Knorr Tomato Bouillon: barley (https://world.openfoodfacts.org/product/0048001219847/tomato-bouillon-with-chicken-flavor-knorr). Minor's Chicken Base, FS: milk, soy (https://www.nestleprofessional.us/node/953, snippet, unverified). Minor's Vegan Vegetable Base, FS: none (https://sellsheets.syndigo.com/food/769dce1d-e356-4b44-8fa0-c7a8e18ad417). |
| `sinigang_mix`, `naengmyeon_broth`, `fish_cake` | added or extended in this audit | Sources in each ingredient's note. |
| Ramyeon (Shin Ramyun) | `crossContact` fish, shellfish removed | The label's fish and shellfish line names the factory only, so it records nothing. |
| Ramyeon (top sellers) | `sometimes` anchovy, squid, mussel; fish_free and shellfish_free dropped | Shin Ramyun standard, US: wheat and soy only (https://world.openfoodfacts.org/product/0031146022861). Shin Ramyun Black, US: anchovy in the soup base (https://us.openfoodfacts.org/product/0031146013531/shin-ramyun-black-packs-nongshim). Neoguri Spicy Seafood: cuttlefish, mussel, clam, anchovy, tuna (https://world.openfoodfacts.org/product/0031146023042/neoguri-spicy-seafood-nongshim-noodles). The facility lines record nothing; the ingredient lists do. |

Not checked: Custom Culinary bases (no sheets found), Kikkoman dashi, the Japanese foodservice tonkotsu makers (Mizkan, Sun Noodle, Shimaya).

### Non-kosher meat decisions

`nonkosher_meat` arrived with the 20th class. Each land animal a US menu shows was decided here; the self-test (`NAME_CLASSES`) holds the names to it.

| Animal | Decision | Basis |
|---|---|---|
| Rabbit (`rabbit`) | `nonkosher_meat` added | Leviticus 11:6 names the hare as unclean (it does not have split hooves). Halal under all four Sunni schools (the hadith of Anas, Bukhari 5535, Muslim 1953), so halal still passes. |
| Camel (`camel`, new) | added with `meat`, `nonkosher_meat` | Somali restaurants in the US serve it (hilib geel), mainly in Minneapolis, from meat imported from Australia through halal butchers (NPR, 2017). Leviticus 11:4 names the camel as unclean. Halal. |
| Wild boar (`wild_boar`, new) | added with `meat`, `pork` | Cinghiale ragu and sausages on Italian menus. A boar is a pig, so kosher and halal exclude it through `pork`. |
| Horse | not added | No US plant slaughters horses for human food: Congress keeps barring USDA from paying for the inspections (NPR, 2014; AVMA). When a dish needs it, add `horse` with `meat` and `nonkosher_meat`. Halal is disputed for horse (the Hanafi school calls it disliked), so decide halal then; the safe default is to add a note and hold halal back. |
| Kangaroo | not added | Rare on US menus. Add with `meat` and `nonkosher_meat` when a dish needs it. |
| Ostrich, emu | not added | Rare on US menus. Treated as non-kosher birds: the ESV and CSB name the ostrich in Leviticus 11:16 (other versions read owl), and over-blocking is the safe direction. Add with `poultry` and `nonkosher_meat` when a dish needs one; `nonkosher_meat` brings `meat` too, a small over-block, since both are sold as red meat. |
| Venison, bison, goat, lamb | no change | Kosher species. The meat is kosher only when slaughtered and certified, which the kosher disclosure says. |

The synonyms "game", "game meat" and "wild game" now also name `wild_boar`; "camel", "camel meat", "hare", "boar" and "wild boar" are new. The proteins enum gained `other_meat`, and every question meat group lists it, so a rabbit dish never scores as veggie.

### Open items

An open question never loosens a verdict. A record stays at the stricter of its old and new forms until the evidence named here exists. An item that would only tighten a verdict stays out of the data until then.

- **Mexican taqueria salsa and chicken bouillon.** Fresh salsa is left out of `latin_bouillon_*`. Settled by a US taqueria chain's published ingredient statement, or a foodservice salsa base label, that lists chicken bouillon. Leaving it out is fine on the evidence grade.
- **Griddle oil and soy.** Diner flat-tops are often oiled with a liquid butter alternative; one (Crisco Professional) lists soy lecithin, another (Whirl) uses sunflower lecithin. Settled by evidence of which product most diners use.
- **Chicken powder in wok sauces.** Would add dairy and egg to every Chinese wok dish (vegetable lo mein claims dairy_free). US label evidence for the powders used in wok sauces is thin.
- **Butter or saltfish in steamed callaloo.** Some Jamaican cooks finish it with butter or add saltfish; no menu evidence on how common either is at US restaurants.
- **Fish and alcohol in naengmyeon broth.** The two packaged broths found (Nongshim: beef, milk, wheat, soy; DaeRim: squid, oyster, shrimp extracts) list neither, so `naengmyeon_broth` does not carry them. Many restaurants make their own broth from beef stock and dongchimi, and no restaurant source for it was found; home recipes mention fish sauce or anchovy stock as stand-ins. Until a restaurant source settles it, the dish keeps the stricter verdict it had: `fish_sauce` in `sometimes` and `alcohol` in `mayContain`, so it claims neither fish_free nor halal.
