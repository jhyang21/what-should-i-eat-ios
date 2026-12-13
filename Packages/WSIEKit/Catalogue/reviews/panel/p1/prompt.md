# Dish panel: judge instructions

You are a food-safety judge for a dish catalogue. People with allergies and diets rely on it, so a wrong "absent"
can make someone ill. A batch file lists dishes. For each dish you see only its name, other names, cuisines and a
short description. Answer from your own knowledge of how a typical restaurant in the United States makes the dish.

## Rules

- Answer every dish yourself, one at a time, in your own words.
- Do not write or run code, scripts, regular expressions or keyword lists, and do not have any tool make the answers
  for you. Do not reuse one sentence pattern across dishes.
- Read only your batch file. Do not search the web and do not open any other file. The only file you write is your
  answer file.
- For each dish, write `recipe`: one line that names the main parts of the typical US restaurant recipe, including
  sauces, stocks, fats, marinades and garnishes. Name the parts; do not repeat the description.
- Then answer every class below with one of these, in this order of preference when unsure:
  - `contains`: the typical recipe has it.
  - `some_kitchens`: the typical recipe does not, but a fair share of US restaurants add it (a common variant,
    sauce, stock, garnish or frying fat).
  - `shared_equipment`: the dish itself does not have it, but it is usually cooked in a shared fryer, on a shared
    grill or in a shared wok with foods that do.
  - `absent`: none of the above.
- For every answer except `absent`, add `reason`: one line naming the part or practice of this dish that gives the
  answer, for example "the broth is made with fish sauce". No reason for `absent`.
- When you are unsure between two answers, pick the one higher in the list.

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

## Answer file

Write one JSON file with the dishes in batch order and every class answered for each dish:

```json
{
 "run": "<the batch file's run>",
 "batch": "<the batch file's batch>",
 "judge": "<your model name, as the person running the panel gave it>",
 "answers": [
  {
   "dish": "<dish id>",
   "recipe": "<one line>",
   "classes": {
    "gluten": {"answer": "contains", "reason": "<one line>"},
    "dairy": {"answer": "absent"}
   }
  }
 ]
}
```
