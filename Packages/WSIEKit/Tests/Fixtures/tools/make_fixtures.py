"""Writes the 40-dish test catalogue. Claims are derived with the oracle so they stay exact.

Usage: python -I make_fixtures.py <dir holding dish_check.py> <output dir>
The oracle is Catalogue/tools/dish_check.py on the catalogue branch.
The fixtures carry review records with no ledger behind them, so the oracle's ledger rules (review-findings,
review-panel) fail on them by design; every other rule passes. The Swift lint has no ledger rules.
"""
import json, os, sys
sys.path.insert(0, os.path.abspath(sys.argv[1]))
import dish_check as dc

OUT = sys.argv[2]
A = ["temp", "spice", "rich", "fresh", "familiar", "speed", "comfort", "price"]

def dish(cuisine, id, name, course, fmt, slots, attr, textures, proteins, ings, pop, avail,
         aliases=(), may=(), cross=(), some=(), adapt=(), absent=(), seasons=None, term=None, alt=(), blurb="", cuisines=None,
         equipment=(), checked=None):
    d = {"id": id, "name": name, "aliases": list(aliases), "cuisines": cuisines or [cuisine], "course": course,
         "format": fmt, "slots": slots, "attr": dict(zip(A, attr)), "textures": textures, "proteins": proteins,
         "popularity": pop, "availability": avail, "ingredients": ings, "mayContain": list(may),
         "adaptable": [a if isinstance(a, dict) else {"remove": [a[0]], "ask": "leave_off", "note": a[1]} for a in adapt], "absentChecked": list(absent), "claims": [],
         "search": {"term": term or name.lower(), "alt": list(alt), "fallback": cuisine.replace("_", " ")},
         "imageKey": "dish/" + id, "blurb": blurb,
         "review": None}
    if seasons:
        d["seasons"] = seasons
    d["crossContact"] = list(cross)
    d["equipment"] = list(equipment)
    if checked:
        d["crossContactChecked"] = checked
    if some:
        d["sometimes"] = list(some)
    d["claims"] = [p for p in dc.PRESETS if dc.passes(dc.PRESETS[p], dc.statuses(d, True))]
    # Test fixtures never ship and have no review ledger: the record has the shape an approved dish needs, with a
    # placeholder commit and the oracle's fingerprint of the finished dish.
    d["review"] = {"status": "approved", "commit": "0000000", "fingerprint": dc.fingerprint(d),
                   "allergenReview": "test-fixture", "panel": "test-fixture"}
    return cuisine, d

B, BR, L, AF, DN, LT = "breakfast", "brunch", "lunch", "afternoon", "dinner", "late"
# A kitchen_version needs two sources; fixtures never ship, so these addresses only satisfy the shape.
SOURCES = ["https://example.com/one-restaurant-menu", "https://example.org/another-restaurant-menu"]
# The stocks a dish of most cuisines checks absent. chinese_house_stock is a Chinese and Taiwanese kitchen's own
# product (hidden-ingredients.json cuisineIds, cuisineOnly), so only those dishes name it.
STOCKS = ["chicken_stock", "asian_chicken_stock"]
CHINESE_STOCKS = STOCKS + ["chinese_house_stock"]
D = [
 dish("american", "buttermilk-pancakes", "Buttermilk pancakes", "main", "plate", {B: 1, BR: 1, L: 0.3},
      [3, 0, 3, 1, 4, 2, 4, 2], ["fluffy", "soft"], ["none"], ["pancake_batter", "butter", "maple_syrup"], 0.8, 5,
      absent=["cooking_spray"], cross=["peanut", "meat", "poultry", "pork", "beef"],
      aliases=["pancake stack"], term="pancakes", alt=["breakfast diner"], blurb="A tall stack with butter and maple syrup"),
 dish("american", "breakfast-burrito", "Bacon breakfast burrito", "main", "handheld", {B: 1, BR: 0.9, L: 0.4},
      [3, 1, 3, 1, 4, 4, 3, 2], ["soft", "tender"], ["egg", "pork"],
      ["flour_tortilla", "shortening", "egg", "potato", "bacon", "cheddar", "salsa"], 0.7, 4,
      absent=["cooking_spray"], equipment=["plancha"], cross=["fish", "shellfish", "beef"], alt=["breakfast wrap"],
      blurb="Eggs, potato, bacon and cheddar rolled in a warm tortilla"),
 dish("american", "classic-cheeseburger", "Classic cheeseburger", "main", "handheld", {L: 1, DN: 0.9, LT: 0.7},
      [3, 0, 4, 1, 4, 3, 4, 2], ["juicy", "soft"], ["beef", "cheese"],
      ["burger_bun", "ground_beef", "american_cheese", "lettuce", "tomato", "onion", "pickle", "worcestershire"], 0.9, 5,
      aliases=["burger"], term="cheeseburger", alt=["burger"], blurb="A griddled beef patty with melted cheese"),
 dish("american", "caesar-salad", "Caesar salad", "main", "salad", {L: 1, DN: 0.5},
      [1, 0, 2, 4, 4, 3, 1, 2], ["crunchy", "creamy"], ["cheese"],
      ["romaine", "caesar_dressing", "croutons", "parmesan"], 0.6, 5, term="caesar salad", alt=["salad"],
      blurb="Crisp romaine, croutons and a sharp creamy dressing"),
 dish("american", "avocado-toast", "Avocado toast", "main", "bread", {B: 0.9, BR: 1, L: 0.5},
      [2, 1, 1, 4, 3, 4, 2, 2], ["crunchy", "creamy"], ["none"],
      ["sourdough", "avocado", "olive_oil", "lemon", "chili_pepper", "salt", "bacon"], 0.6, 4, alt=["brunch cafe"],
      adapt=[("bacon", "Most places will leave out the bacon")],
      blurb="Smashed avocado on toasted sourdough with lemon, chili and bacon"),
 dish("american", "eggs-benedict", "Eggs Benedict", "main", "plate", {B: 0.7, BR: 1, L: 0.3},
      [3, 0, 4, 1, 3, 1, 3, 3], ["soft", "creamy"], ["egg"],
      ["english_muffin", "egg", "ham", "hollandaise"], 0.6, 4,
      adapt=[("ham", "Most brunch spots will swap the ham for spinach")], alt=["brunch"],
      blurb="Poached eggs and ham on an English muffin under hollandaise"),
 dish("american", "buffalo-wings", "Buffalo wings", "main", "shareable", {AF: 0.5, DN: 0.7, LT: 1},
      [4, 3, 3, 1, 4, 3, 4, 2], ["crispy", "saucy"], ["chicken"],
      ["chicken", "buffalo_sauce", "butter", "blue_cheese_dressing", "celery"], 0.8, 5, may=["gluten"],
      absent=["worcestershire", "peanut_oil"], equipment=["fryer"],
      cross=["fish", "shellfish", "meat", "pork", "beef"],
      term="chicken wings", alt=["wings"], blurb="Crisp wings tossed in hot sauce with blue cheese dip"),
 dish("american", "oatmeal", "Oatmeal", "main", "bowl", {B: 1, BR: 0.4},
      [3, 0, 2, 2, 4, 3, 3, 1], ["soft", "creamy"], ["none"],
      ["oats", "brown_sugar", "blueberry", "cinnamon"], 0.4, 3, alt=["oatmeal cafe"],
      seasons={"winter": 1.3, "summer": 0.7}, blurb="Warm oats with blueberries, cinnamon and brown sugar"),
 dish("american", "hot-fudge-sundae", "Hot fudge sundae", "dessert", "bowl", {AF: 1, DN: 0.4, LT: 0.8},
      [0, 0, 4, 1, 4, 4, 4, 2], ["creamy", "soft"], ["none"],
      ["ice_cream", "dark_chocolate", "cream", "sugar", "vanilla_extract"], 0.6, 4, term="ice cream sundae",
      some=["peanut"], equipment=["scoop_well"], cross=["sesame"],
      alt=["ice cream"], seasons={"summer": 1.4, "winter": 0.7}, blurb="Vanilla ice cream under warm chocolate sauce"),
 dish("southern", "biscuits-and-gravy", "Biscuits and gravy", "main", "plate", {B: 1, BR: 0.8, L: 0.3},
      [4, 1, 4, 0, 4, 2, 4, 1], ["fluffy", "saucy"], ["pork"],
      ["biscuit", "butter", "sausage_gravy"], 0.6, 4, alt=["southern breakfast"],
      blurb="Flaky biscuits smothered in peppery sausage gravy"),
 dish("southern", "southern-fried-chicken", "Southern fried chicken", "main", "plate", {L: 0.8, DN: 1, LT: 0.4},
      [4, 1, 4, 0, 4, 2, 4, 2], ["crispy", "juicy"], ["chicken"],
      ["chicken", "wheat_flour", "buttermilk", "vegetable_oil", "hot_sauce"], 0.8, 5, cross=["fish", "shellfish", "egg", "soy", "meat", "pork", "beef"], term="fried chicken",
      absent=["lard", "bacon_fat", "peanut_oil"], equipment=["fryer"],
      alt=["chicken shack"], blurb="Buttermilk-brined chicken fried crisp"),
 dish("mexican", "chilaquiles", "Chilaquiles", "main", "plate", {B: 1, BR: 1, L: 0.5},
      [3, 2, 3, 2, 2, 2, 3, 2], ["crunchy", "saucy"], ["egg", "cheese"],
      ["tortilla_chips", "salsa_verde", "chicken_bouillon", "egg", "queso_fresco", "crema", "onion", "cilantro"], 0.5, 3,
      alt=["mexican breakfast"], absent=["lard"], cross=["fish", "shellfish", "meat", "pork", "beef"], blurb="Tortilla chips simmered in green salsa, topped with a fried egg"),
 dish("mexican", "al-pastor-tacos", "Tacos al pastor", "main", "handheld", {L: 0.7, DN: 0.8, LT: 1},
      [3, 2, 2, 3, 3, 4, 3, 1], ["juicy", "tender"], ["pork"],
      ["corn_tortilla", "pork_shoulder", "pineapple", "onion", "cilantro", "chili_pepper"], 0.8, 4,
      term="al pastor tacos", alt=["taco truck"], absent=["cotija", "queso_fresco", "crema"],
      equipment=["plancha"], cross=["gluten", "egg", "fish", "shellfish", "beef"], blurb="Spit-roasted pork with pineapple on corn tortillas"),
 dish("mexican", "bean-and-cheese-burrito", "Bean and cheese burrito", "main", "handheld", {L: 1, DN: 0.6, LT: 0.8},
      [3, 1, 3, 1, 4, 4, 4, 1], ["soft", "creamy"], ["legumes", "cheese"],
      ["flour_tortilla", "lard", "refried_beans", "cheddar"], 0.5, 4, alt=["burrito"], equipment=["plancha"], cross=["egg", "fish", "shellfish", "beef"],
      blurb="Refried beans and melted cheese in a flour tortilla"),
 dish("mexican", "chips-and-guacamole", "Chips and guacamole", "snack", "shareable", {L: 0.5, AF: 1, LT: 0.6},
      [1, 1, 2, 4, 4, 4, 3, 1], ["crunchy", "creamy"], ["none"],
      ["tortilla_chips", "avocado", "lime", "onion", "cilantro", "tomato", "chili_pepper"], 0.6, 4,
      cross=["gluten", "dairy", "egg", "soy", "fish", "shellfish", "meat", "poultry", "pork", "beef", "animal_product"],
      term="guacamole", alt=["chips and guac"], blurb="Fresh mashed avocado with lime and warm chips"),
 dish("italian", "margherita-pizza", "Margherita pizza", "main", "shareable", {L: 0.8, DN: 1, LT: 0.8},
      [4, 0, 3, 2, 4, 3, 4, 2], ["chewy", "crispy"], ["cheese"],
      ["pizza_dough", "pizza_sauce", "mozzarella", "basil", "olive_oil"], 0.9, 5, term="margherita pizza",
      alt=["pizza"], absent=["white_wine", "red_wine"], equipment=["pizza_deck"], cross=["tree_nut", "fish"], blurb="Tomato, mozzarella and basil on a blistered crust"),
 dish("italian", "spaghetti-carbonara", "Spaghetti carbonara", "main", "noodles", {L: 0.7, DN: 1},
      [4, 0, 4, 0, 3, 2, 4, 3], ["creamy", "chewy"], ["pork", "egg"],
      ["pasta", "guanciale", "egg", "pecorino", "black_pepper"], 0.7, 4, term="carbonara", alt=["pasta"], absent=["white_wine", "red_wine"],
      blurb="Spaghetti with egg, crisp pork and sharp sheep cheese"),
 dish("italian", "mushroom-risotto", "Mushroom risotto", "main", "rice", {L: 0.5, DN: 1},
      [4, 0, 4, 1, 2, 1, 4, 3], ["creamy", "soft"], ["none"],
      ["arborio_rice", "mushroom", "butter", "parmesan", "white_wine", "vegetable_stock", "onion"], 0.5, 3,
      seasons={"autumn": 1.3, "summer": 0.8}, term="risotto", alt=["italian restaurant"], absent=STOCKS,
      blurb="Slow-stirred rice with mushrooms and grated cheese"),
 dish("italian", "tiramisu", "Tiramisu", "dessert", "plate", {AF: 0.8, DN: 0.7, LT: 0.5},
      [1, 0, 4, 1, 3, 4, 3, 2], ["creamy", "soft"], ["none"],
      ["ladyfinger", "mascarpone", "egg", "espresso", "marsala", "cocoa_powder", "sugar", "vanilla_extract"], 0.6, 4,
      alt=["italian dessert"], blurb="Espresso-soaked biscuits layered with mascarpone cream"),
 dish("chinese", "mapo-tofu", "Mapo tofu", "main", "bowl", {L: 0.8, DN: 1},
      [4, 4, 3, 1, 2, 3, 3, 2], ["soft", "saucy"], ["tofu", "pork"],
      ["tofu", "ground_pork", "doubanjiang", "sichuan_peppercorn", "scallion", "soy_sauce", "shaoxing_wine",
       "oyster_sauce", "white_rice"], 0.5, 3, alt=["sichuan restaurant"], absent=CHINESE_STOCKS + ["ground_beef", "beef"],
      equipment=["wok"], cross=["egg", "fish", "poultry", "beef"], blurb="Silken tofu and pork in a numbing chili sauce"),
 dish("chinese", "pork-dumplings", "Pork dumplings", "main", "shareable", {L: 0.9, DN: 0.8, LT: 0.5},
      [4, 1, 3, 2, 3, 3, 4, 1], ["chewy", "juicy"], ["pork"],
      ["dumpling_wrapper", "ground_pork", "napa_cabbage", "scallion", "ginger", "soy_sauce", "black_vinegar", "sesame_oil"],
      0.7, 4, aliases=["potstickers"], term="dumplings", alt=["dumpling house"],
      absent=["shaoxing_wine", "rice_wine", "sake", "mirin", "oyster_sauce"] + CHINESE_STOCKS,
      blurb="Pan-fried pork and cabbage dumplings with black vinegar"),
 dish("japanese", "tonkotsu-ramen", "Tonkotsu ramen", "main", "noodle_soup", {L: 0.9, DN: 1, LT: 0.9},
      [4, 1, 4, 1, 3, 2, 4, 2], ["soupy", "chewy"], ["pork", "egg"],
      ["ramen_noodle", "pork_bone_broth", "dashi", "tare", "chashu", "ajitama", "scallion", "nori"], 0.8, 4,
      seasons={"winter": 1.3, "summer": 0.8}, term="ramen", alt=["tonkotsu"], absent=STOCKS + ["chicken"],
      blurb="Rich pork broth, springy noodles and a soft-boiled egg"),
 dish("japanese", "salmon-nigiri", "Salmon nigiri", "main", "plate", {L: 1, DN: 0.9},
      [1, 0, 2, 4, 3, 3, 2, 3], ["soft", "tender"], ["fish"],
      ["sushi_rice", "salmon", "soy_sauce", "wasabi"], 0.7, 4, term="sushi", alt=["salmon sushi"],
      absent=["mirin", "sake"], equipment=["sushi_bar"], cross=["dairy", "egg", "shellfish"],
      blurb="Slices of raw salmon over seasoned rice"),
 dish("japanese", "unagi-don", "Unagi don", "main", "rice", {L: 0.8, DN: 1},
      [3, 0, 3, 1, 1, 2, 3, 4], ["tender", "sticky"], ["fish"],
      ["white_rice", "eel", "eel_sauce", "mirin", "soy_sauce"], 0.3, 2, aliases=["unadon"], term="unagi",
      alt=["eel rice bowl"], blurb="Glazed grilled eel over steamed rice"),
 dish("korean", "bibimbap", "Beef bibimbap", "main", "bowl", {L: 1, DN: 0.9},
      [3, 2, 2, 3, 2, 3, 3, 2], ["crispy", "tender"], ["beef", "egg"],
      ["white_rice", "gochujang", "egg", "sesame_oil", "beef", "spinach", "bean_sprout", "carrot", "zucchini"], 0.6, 3,
      alt=["korean rice bowl"], blurb="Rice topped with vegetables, beef, egg and chili paste"),
 dish("korean", "kimchi-jjigae", "Kimchi jjigae", "main", "soup", {L: 0.8, DN: 1, LT: 0.5},
      [4, 3, 3, 1, 1, 2, 4, 2], ["soupy", "tender"], ["pork", "tofu"],
      ["kimchi", "pork_belly", "tofu", "gochugaru", "anchovy_broth", "scallion"], 0.4, 2,
      seasons={"winter": 1.3, "summer": 0.8}, alt=["kimchi stew"], absent=["rice_wine", "mirin", "beef_bouillon"],
      blurb="Bubbling sour kimchi stew with pork and tofu"),
 dish("thai", "pad-thai", "Shrimp pad thai", "main", "noodles", {L: 1, DN: 1, LT: 0.6},
      [4, 2, 3, 2, 4, 3, 3, 2], ["chewy", "crunchy"], ["shellfish", "egg", "tofu"],
      ["rice_noodle", "fish_sauce", "tamarind", "egg", "peanut", "dried_shrimp", "bean_sprout", "scallion", "tofu", "lime"],
      0.9, 5, alt=["thai noodles"], term="pad thai", equipment=["wok"], cross=["meat", "poultry", "pork", "beef"], blurb="Stir-fried rice noodles with tamarind, egg and peanuts"),
 dish("thai", "thai-green-curry", "Thai green curry with chicken", "main", "bowl", {L: 0.8, DN: 1},
      [4, 3, 3, 2, 3, 3, 3, 2], ["saucy", "tender"], ["chicken"],
      ["green_curry_paste", "coconut_milk", "chicken", "fish_sauce", "thai_basil", "eggplant", "jasmine_rice"], 0.7, 4,
      term="green curry", alt=["thai curry"], absent=STOCKS, blurb="Chicken and eggplant in a coconut green curry"),
 dish("vietnamese", "pho-bo-house", "Pho bo", "main", "noodle_soup", {B: 0.6, L: 1, DN: 0.8, LT: 0.4},
      [4, 1, 2, 3, 3, 3, 4, 2], ["soupy"], ["beef"],
      ["rice_noodle", "beef", "beef_bone_broth", "fish_sauce", "thai_basil", "lime", "bean_sprout"], 0.8, 4,
      aliases=["beef pho"], seasons={"winter": 1.3, "summer": 0.8}, term="pho", alt=["vietnamese noodle soup"],
      absent=["pork_bone_broth", "pork_stock", "vietnamese_pork_stock", "pork"] + STOCKS,
      blurb="Fragrant beef broth over rice noodles"),
 dish("vietnamese", "banh-mi", "Pork banh mi", "main", "handheld", {L: 1, AF: 0.5},
      [2, 2, 2, 3, 2, 4, 2, 1], ["crunchy", "tender"], ["pork"],
      ["baguette", "pate", "mayonnaise", "maggi_seasoning", "char_siu", "carrot", "cucumber", "cilantro", "chili_pepper",
       "fish_sauce"], 0.6, 3, term="banh mi", alt=["vietnamese sandwich"], blurb="Crusty baguette with roast pork, pate and pickles"),
 dish("indian", "chana-masala", "Chana masala", "main", "bowl", {L: 0.9, DN: 1},
      [4, 2, 2, 2, 2, 3, 3, 2], ["saucy", "tender"], ["legumes"],
      ["chickpea", "onion", "tomato", "ginger", "garlic", "garam_masala", "asafoetida", "ghee"], 0.6, 4,
      alt=["chickpea curry"], blurb="Chickpeas simmered with tomato, ginger and warm spices"),
 dish("indian", "butter-chicken", "Butter chicken", "main", "bowl", {L: 0.8, DN: 1},
      [4, 1, 4, 1, 3, 3, 4, 2], ["creamy", "tender"], ["chicken"],
      ["chicken", "butter", "cream", "tomato", "cashew", "garam_masala", "yogurt", "ginger", "garlic"], 0.8, 4,
      aliases=["murgh makhani"], alt=["indian curry"], equipment=["tandoor"], cross=["fish", "shellfish"], blurb="Tender chicken in a mild, creamy tomato sauce"),
 dish("indian", "masala-dosa", "Masala dosa", "main", "plate", {B: 1, BR: 0.7, L: 0.7},
      [3, 2, 2, 2, 1, 2, 3, 1], ["crispy", "soft"], ["legumes"],
      ["rice_flour", "lentil", "potato", "onion", "curry_leaf", "ghee", "coconut"], 0.4, 2, term="dosa",
      alt=["south indian"], blurb="A crisp rice crepe wrapped around spiced potatoes"),
 dish("greek", "greek-salad", "Greek salad", "main", "salad", {L: 1, DN: 0.6},
      [1, 0, 1, 4, 3, 4, 1, 2], ["crunchy", "juicy"], ["cheese"],
      ["tomato", "cucumber", "onion", "feta", "olive", "olive_oil", "oregano", "bell_pepper"], 0.5, 4,
      aliases=["horiatiki"], seasons={"summer": 1.3, "winter": 0.8}, term="horiatiki salad", alt=["greek salad"],
      blurb="Tomato, cucumber, olives and a slab of feta"),
 dish("greek", "chicken-souvlaki", "Chicken souvlaki", "main", "handheld", {L: 1, DN: 0.8},
      [3, 0, 2, 3, 3, 4, 2, 2], ["tender", "juicy"], ["chicken"],
      ["chicken", "pita", "tzatziki", "tomato", "onion", "lemon", "olive_oil", "oregano"], 0.6, 4,
      term="souvlaki", alt=["greek grill"], equipment=["grill"], cross=["fish", "shellfish", "meat", "pork", "beef"], blurb="Grilled chicken skewers in pita with garlic yogurt"),
 dish("middle_eastern", "falafel-wrap", "Falafel wrap", "main", "handheld", {L: 1, DN: 0.6, LT: 0.6},
      [3, 1, 2, 3, 3, 4, 3, 1], ["crispy", "creamy"], ["legumes"],
      ["chickpea", "wheat_flour", "pita", "tahini_sauce", "tomato", "cucumber", "parsley"], 0.6, 4,
      cross=["fish", "shellfish", "animal_product", "dairy", "egg", "meat", "poultry", "pork", "beef"], absent=["toum", "mayonnaise"], equipment=["fryer"],
      term="falafel", alt=["falafel sandwich"], blurb="Crisp chickpea fritters in pita with sesame sauce"),
 dish("middle_eastern", "shakshuka", "Shakshuka", "main", "plate", {B: 1, BR: 1, L: 0.5},
      [4, 2, 2, 3, 2, 2, 3, 2], ["saucy", "soft"], ["egg"],
      ["egg", "tomato", "bell_pepper", "onion", "garlic", "cumin", "paprika", "olive_oil"], 0.4, 3,
      alt=["brunch"], blurb="Eggs poached in a spiced tomato and pepper sauce"),
 dish("french", "butter-croissant", "Butter croissant", "snack", "pastry", {B: 1, BR: 0.7, AF: 0.6},
      [2, 0, 3, 1, 4, 4, 3, 1], ["flaky"], ["none"], ["croissant", "butter"], 0.7, 5, term="croissant", cross=["peanut", "tree_nut", "sesame"],
      alt=["bakery"], blurb="Flaky, golden layers straight from the oven"),
 dish("french", "onion-soup-gratinee", "French onion soup", "main", "soup", {L: 0.8, DN: 1},
      [4, 0, 4, 1, 3, 2, 4, 2], ["soupy", "chewy"], ["cheese"],
      ["beef_stock", "onion", "butter", "white_wine", "gruyere", "baguette", "thyme"], 0.5, 3,
      seasons={"winter": 1.4, "summer": 0.7}, term="onion soup", alt=["french bistro"],
      absent=STOCKS + ["worcestershire"],
      blurb="Sweet onions in beef broth under bubbling cheese toast"),
 dish("ethiopian", "misir-wot", "Misir wot", "main", "plate", {L: 0.9, DN: 1},
      [4, 3, 2, 2, 1, 2, 3, 2], ["saucy", "soft"], ["legumes"],
      ["lentil", "berbere", "onion", "garlic", "niter_kibbeh", "injera"], 0.3, 2, term="misir wot",
      adapt=[{"remove": ["niter_kibbeh"], "ask": "kitchen_version", "note": "Ethiopian places cook a fasting version with oil",
              "sources": SOURCES}],
      alt=["ethiopian restaurant"], blurb="Red lentils stewed with berbere, served on injera"),
]
assert len(D) == 40, len(D)
by = {}
for c, d in D:
    by.setdefault(c, []).append(d)
os.makedirs(OUT, exist_ok=True)
for c, ds in sorted(by.items()):
    with open(os.path.join(OUT, c + ".json"), "w", encoding="utf-8", newline="\n") as f:
        f.write('{"cuisine": "%s", "dishes": [\n' % c)
        f.write(",\n".join(json.dumps(d, ensure_ascii=False) for d in ds))
        f.write("\n]}\n")
print(len(D), "dishes in", len(by), "files")
