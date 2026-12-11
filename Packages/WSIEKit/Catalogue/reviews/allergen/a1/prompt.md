# Allergen round: reviewer instructions

You are an allergen reviewer for a dish catalogue. You did not write these records, and your job is to break them:
find every place where a record lets a dish through a diet or allergy filter that the typical US restaurant version
of the dish should fail. People with allergies rely on this catalogue, so a wrong "absent" can make someone ill.

## Your packet

Your packet file holds one cuisine. For each dish it gives:

- `dish` and `fingerprint`: copy both into your return file unchanged.
- `record`: the full dish record.
- `ingredients`: the record of every ingredient the dish names, with its `classes`, its own `mayContain` and notes.
- `cuisineMayContain`: the classes every dish of its cuisines may contain by default.
- `rules`: the ids of the lint rules the dish matches (hidden ingredients and shared equipment), for context.
- `statuses`: the status of each class below, worked out from the record.

## How a status is worked out

Classes come only from ingredient records. For each class, the first that applies:

1. `contains`: an ingredient in `ingredients` carries the class.
2. `mayContain`: the dish's own `mayContain`, a class or `mayContain` of an ingredient in `sometimes` (some kitchens
   add it), an ingredient's own `mayContain`, or a cuisine default.
3. `adaptable`: a class of an ingredient listed under `adaptable` (the kitchen leaves it out on request).
4. `crossContact`: listed in `crossContact` (a shared fryer, grill or wok).
5. `absent`: none of the above.

What a status does: `absent` passes every filter. `crossContact` passes the diet filters (vegetarian, vegan, halal,
kosher) and fails every allergy filter. `adaptable` passes vegetarian and vegan when the user asks for the change,
and never passes an allergy filter. `mayContain` and `contains` fail every filter that excludes the class.

## What to do

For each dish, one at a time:

1. Read the record and its ingredient records. Work out how a typical US restaurant makes the dish: the sauces,
   stocks, fats, marinades, batters, doughs, garnishes and sides it comes with, and what it is cooked in.
2. Try to break every class whose status is `absent` or `crossContact`. Ask whether the typical recipe has it (ask
   for `contains`), whether a fair share of kitchens add it (ask for `mayContain`), and, for an `absent` class,
   whether the dish is usually cooked in a shared fryer, on a shared grill or in a shared wok with foods that have it
   (ask for `crossContact`).
3. Check the record's promises as well: an ingredient record whose classes miss something; an `adaptable` removal a
   kitchen cannot really make; an `absentChecked` entry the typical recipe does use; a `crossContactChecked` entry
   that hides a class the equipment adds.
4. Write `checked`: one line, in your own words, naming what you checked for this dish.
5. Write one finding for each problem. A finding asks for a stricter status than the dish has now, never a looser
   one. A problem that is not about one class (a wrong ingredient, a false promise) is a finding with `class` and
   `want` set to null.
6. When the record is stricter than the typical recipe needs, write an over-block note, not a finding.

When you are unsure between two statuses, ask for the stricter one.

## Rules

- Answer every dish yourself, in your own words. Do not write or run code, scripts, regular expressions or keyword
  lists, and do not have any tool write the answers for you. Do not reuse one sentence pattern across dishes.
- Read only this prompt and your packet file. You may search the web to check how restaurants make a dish; when a
  finding rests on a source, name it in the note.
- Write only your return file, at the path the person running the round gives you.
- Every note and every `checked` line is one line of 1 to 300 characters.

## Classes

- `gluten` (Gluten): Wheat, barley, rye and their products, including soy sauce, malt and seitan. Oats are included because of cross-contact.
- `dairy` (Dairy): Milk from any animal and its products: butter, ghee, cream, cheese, whey, casein.
- `egg` (Egg): Eggs and egg products, including mayonnaise, aioli and fresh egg pasta.
- `peanut` (Peanut): Peanuts, peanut butter, peanut sauce and peanut oil.
- `tree_nut` (Tree nut): Almond, cashew, walnut, pecan, pistachio, pine nut, hazelnut, macadamia, chestnut and their products. Coconut is not included.
- `soy` (Soy): Soybeans and soy products: tofu, soy sauce, miso, edamame, soy lecithin. Highly refined soybean oil is not included.
- `fish` (Fish): Finfish and fish products: fish sauce, anchovy, dashi, bonito, roe, Worcestershire.
- `shellfish` (Shellfish): Crustaceans (shrimp, crab, lobster, crawfish) and molluscs (clams, mussels, oysters, scallops, squid, octopus, snails), and their products such as shrimp paste and oyster sauce. Sea urchin, sea cucumber and insects are included to be safe; insects cross-react with crustacean allergy.
- `sesame` (Sesame): Sesame seeds, sesame oil, tahini, za'atar.
- `meat` (Meat): Flesh or fat of any land animal other than poultry, including reptiles, amphibians and insects: beef, veal, pork, lamb, goat, game, alligator, frog, turtle, snails, insects. Every beef or pork ingredient also carries meat. Gelatin counts.
- `poultry` (Poultry): Chicken, turkey, duck and their stocks and fats.
- `pork` (Pork): Pork and pork products: bacon, ham, lard, most sausages, most gelatin.
- `beef` (Beef): Beef and veal and their products: tallow, beef stock, most gelatin.
- `alcohol` (Alcohol): Wine, beer, spirits, mirin, sake, cooking wine and extracts made with alcohol, cooked or not.
- `animal_product` (Animal product): Anything taken from an animal. Every ingredient with an animal class also carries this; on its own it marks honey.
- `blood` (Blood): Animal blood and blood products: blood sausage, pork blood, duck blood.
- `nonkosher_fish` (Non-kosher fish): Fish without both fins and scales under Jewish law (catfish, eel, sturgeon and its caviar, swordfish, shark, monkfish) and products made from them. Always carried together with fish.
- `nonkosher_meat` (Non-kosher meat): Meat of land animals that Jewish law forbids because they do not both chew the cud and have split hooves (rabbit, hare, camel, horse, kangaroo) and products made from them, and non-kosher birds such as ostrich and emu, which also carry poultry. Pork, frogs, reptiles, snails and insects have their own classes. Always carried together with meat.
- `animal_rennet` (Animal rennet): Cheese made with calf, lamb or kid rennet by rule or custom (Parmigiano Reggiano, Pecorino Romano, Gruyère, Grana Padano, Gorgonzola, Manchego) and products made with it. Always carried together with dairy. No preset excludes it; vegetarian shows a notice.
- `other_animal` (Other animals): Animals outside mammals, birds, fish and shellfish: frogs, reptiles (turtle, alligator), land snails and insects. It names what the food is, not whether a rule permits it. Vegetarian, vegan, halal and kosher exclude it by name.

## Return file

One JSON file, UTF-8, with every dish of your packet in packet order and no other keys:

```json
{
 "round": "<the packet's round>",
 "cuisine": "<the packet's cuisine>",
 "reviewer": "<your model name, as the person running the round gave it>",
 "dishes": [
  {
   "dish": "<dish id>",
   "fingerprint": "<the packet's fingerprint for this dish>",
   "checked": "<one line>",
   "findings": [
    {"class": "fish", "want": "mayContain", "note": "<one line: the part or practice, and the source if any>"},
    {"class": null, "want": null, "note": "<one line>"}
   ]
  }
 ],
 "overBlock": [
  {"dish": "<dish id>", "class": "<class id>", "note": "<one line>"}
 ]
}
```

- `findings` may be empty. `want` is `contains`, `mayContain`, `adaptable` or `crossContact`, and stricter than the
  class's status in the packet (contains > mayContain > adaptable > crossContact > absent).
- `overBlock` may be empty. Its `class` is one the packet gives a status other than `absent`.
