"""Tests for scripts/gen_dish_art.py. Each rule and check runs on a small catalogue built here."""

import contextlib
import io
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import gen_dish_art as gen  # noqa: E402
import lint_design  # noqa: E402

CLASSES = {
    "beef": ["animal_product", "beef"], "pork": ["animal_product", "pork"], "egg": ["animal_product", "egg"],
    "feta": ["animal_product", "dairy"], "paneer": ["animal_product", "dairy"], "tofu": ["soy"], "flour": ["gluten"],
    "rice": [], "tomato": [], "basil": [], "mint": [], "onion": [], "salt": [], "kale": [], "bun": ["gluten"],
}
SPECS = {"plate": ["plain"], "rice_plate": ["white"], "bowl": ["plain"], "burger": ["sesame"], "cup": ["ice"]}


def dish(did, *ingredients, fmt="plate", course="main", proteins=("none",), name=None, temp=3, claims=(), adaptable=()):
    return {"id": did, "name": name or did.replace("-", " ").capitalize(), "format": fmt, "course": course,
            "ingredients": list(ingredients), "proteins": list(proteins), "cuisines": ["thai"], "attr": {"temp": temp},
            "claims": list(claims), "adaptable": [{"remove": list(adaptable)}] if adaptable else []}


def topping(rank, *draws, likeness=(), depicts=()):
    return {"rank": rank, "draws": list(draws), "likeness": list(likeness), "depicts": list(depicts)}


def fixture(*dishes):
    """A whole data set whose own dishes use every row, plus `dishes`."""
    base = [
        dish("beef-rice", "beef", "rice", "tomato", "basil", proteins=("beef",)),
        dish("egg-plate", "egg", "feta", proteins=("egg",)),
        dish("burger", "bun", "beef", "onion", fmt="handheld", proteins=("beef",)),
        dish("mint-water", "mint", fmt="drink", course="drink", temp=0),
        dish("tomato-bowl", "tomato", fmt="bowl"),
        dish("egg-salad", "egg", "salt", proteins=("egg",), temp=1),
    ]
    rules = {
        "noDish": "plate.plain", "maxGarnishes": 1, "courseToppings": {"drink": ["mint"]}, "notNames": ["rice"],
        "sets": {"grains": ["rice"]}, "nameWords": {"burger": "burger"},
        "bases": [
            {"vessel": "rice_plate", "fill": "white", "formats": ["plate"], "shows": [["@grains"]]},
            {"vessel": "burger", "fill": "sesame", "formats": ["handheld"], "shows": [["bun"]], "when": {"named": True}},
            {"vessel": "cup", "fill": "ice", "formats": ["drink"], "shows": []},
        ],
        "fallbacks": {"plate": "plate.plain", "handheld": "plate.plain", "bowl": "bowl.plain"},
        "fillClasses": {"rice_plate.white": [], "burger.sesame": ["gluten"], "cup.ice": [], "plate.plain": [], "bowl.plain": []},
        "toppings": {
            "beef_slices": topping("main", "beef", depicts=("animal_product", "beef")),
            "fried_egg": topping("part", depicts=("animal_product", "egg")),
            "soft_egg": topping("part", depicts=("animal_product", "egg")),
            "tomato": topping("part", "tomato"),
            "feta": topping("part", "feta", likeness=("paneer",), depicts=("animal_product", "dairy")),
            "basil": topping("garnish", "basil"),
            "mint": topping("garnish", "mint"),
            "red_onion": topping("filler", "onion"),
        },
        "cases": {"egg": [
            {"name": "hot", "when": {"firstProtein": "egg", "minTemp": 3, "lacks": ["flour"]}, "topping": "fried_egg", "rank": "main"},
            {"name": "cool", "when": {"firstProtein": "egg", "lacks": ["flour"]}, "topping": "soft_egg", "rank": "main"},
        ]},
        "undrawn": ["kale"], "unseen": ["salt", "flour"],
    }
    return {
        "catalogue": {"dishes": base + list(dishes), "vocabulary": {
            "formats": ["plate", "handheld", "bowl", "drink"], "courses": ["main", "drink"], "proteins": ["none", "beef", "egg"],
            "ingredients": [{"id": i, "classes": c} for i, c in CLASSES.items()],
            "restrictions": [{"id": "vegan", "excludes": ["animal_product"]}, {"id": "gluten_free", "excludes": ["gluten"]}]}},
        "glyphs": {"vessels": {v: {"fills": list(fills), "slots": [{}] * 3} for v, fills in SPECS.items()},
                   "toppings": {t: {} for t in rules["toppings"]}},
        "schema": {"properties": {"placemat": {"enum": ["neutral", "thai"]}}},
        "rules": rules,
    }


class Rule(unittest.TestCase):
    def art(self, *args, **kwargs):
        doc, problems = gen.build(fixture(dish("it", *args, **kwargs)))
        self.assertEqual(problems, [])
        return doc["dishes"]["it"]

    def test_the_fixture_is_clean(self):
        self.assertEqual(gen.build(fixture())[1], [])

    def test_the_base_shows_food_the_dish_has_and_a_topping_does_not_repeat_it(self):
        self.assertEqual(self.art("rice", "tomato"),
                         {"vessel": "rice_plate", "fill": "white", "toppings": ["tomato"], "placemat": "thai"})
        self.assertEqual(self.art("tomato")["vessel"], "plate")

    def test_a_named_base_waits_for_its_word_in_the_name(self):
        self.assertEqual(self.art("bun", "beef", fmt="handheld", name="Big burger")["vessel"], "burger")
        self.assertEqual(self.art("bun", "beef", fmt="handheld", name="Hamburgers")["vessel"], "plate")

    def test_toppings_run_main_part_garnish_and_fill_the_slots(self):
        self.assertEqual(self.art("basil", "feta", "tomato", "beef")["toppings"], ["beef_slices", "feta", "tomato"])

    def test_a_named_food_comes_first_unless_the_word_is_no_food(self):
        self.assertEqual(self.art("beef", "basil", name="Basil thing")["toppings"], ["basil", "beef_slices"])
        self.assertEqual(self.art("beef", "tomato", name="Fried tomatoes")["toppings"], ["tomato", "beef_slices"])
        self.assertEqual(self.art("beef", "tomato", name="Rice thing")["toppings"], ["beef_slices", "tomato"])

    def test_names_are_compared_in_the_singular(self):
        self.assertEqual(gen.words("Potatoes, tacos & berries"), {"potato", "taco", "berry"})

    def test_one_garnish_and_a_filler_counts_as_one(self):
        self.assertEqual(self.art("onion", "basil", "mint", "beef")["toppings"], ["beef_slices", "basil"])

    def test_a_garnish_the_dish_is_named_for_is_outside_the_garnish_cap(self):
        self.assertEqual(self.art("beef", "mint", "basil", name="Basil beef")["toppings"], ["beef_slices", "basil", "mint"])
        self.assertEqual(self.art("beef", "mint", "basil", name="Plain beef")["toppings"], ["beef_slices", "mint"])

    def test_a_drink_shows_only_the_toppings_its_course_allows(self):
        self.assertEqual(self.art("tomato", "mint", fmt="drink", course="drink")["toppings"], ["mint"])

    def test_a_food_the_diner_can_leave_out_is_not_drawn(self):
        self.assertEqual(self.art("beef", "feta", adaptable=("feta",))["toppings"], ["beef_slices"])
        self.assertEqual(self.art("beef", "rice", adaptable=("rice",))["vessel"], "plate")

    def test_the_first_case_that_holds_draws_the_egg(self):
        self.assertEqual(self.art("egg", proteins=("egg",), temp=3)["toppings"], ["fried_egg"])
        self.assertEqual(self.art("egg", proteins=("egg",), temp=1)["toppings"], ["soft_egg"])
        self.assertEqual(self.art("egg", "flour", "beef", proteins=("egg",))["toppings"], ["beef_slices"])

    def test_a_case_with_no_topping_leaves_the_food_out(self):
        data = fixture(dish("marinated", "beef", "feta", proteins=("beef",)))
        data["rules"]["cases"]["feta"] = [{"name": "marinade", "when": {"holds": [["beef"]]}}]
        doc, problems = gen.build(data)
        self.assertEqual(problems, [])
        self.assertEqual(doc["dishes"]["marinated"]["toppings"], ["beef_slices"])
        self.assertEqual(doc["dishes"]["egg-plate"]["toppings"], ["fried_egg", "feta"])

    def test_each_condition_can_refuse_a_dish(self):
        plate = dish("it", "beef", "tomato", proteins=("beef", "egg"), temp=2, name="Big burger")
        rules = fixture()["rules"]
        for when, vessel in (({"courses": ["main"]}, None), ({"formats": ["plate"]}, None), ({"minTemp": 2, "maxTemp": 2}, None),
                             ({"firstProtein": "beef"}, None), ({"protein": "egg"}, None), ({"holds": [["beef"], ["rice", "tomato"]]}, None),
                             ({"lacks": ["rice"]}, None), ({"named": True}, "burger")):
            with self.subTest(when=when):
                self.assertTrue(gen.meets(plate, when, rules, vessel))
        for when in ({"courses": ["drink"]}, {"formats": ["bowl"]}, {"minTemp": 3}, {"maxTemp": 1}, {"firstProtein": "egg"}, {"protein": "none"},
                     {"holds": [["beef"], ["rice"]]}, {"lacks": ["tomato"]}, {"named": True}, {"noOtherMain": True}):
            with self.subTest(when=when):
                self.assertFalse(gen.meets(plate, when, rules, "cup"))
        self.assertTrue(gen.meets(dish("it", "tomato"), {"noOtherMain": True}, rules))
        self.assertFalse(gen.meets(dish("it", "beef", adaptable=("beef",)), {"lacks": ["beef"]}, rules))

    def test_a_base_that_tints_leaves_its_food_to_be_drawn(self):
        data = fixture(dish("soup", "tomato", fmt="bowl", temp=1))
        data["rules"]["bases"].append({"vessel": "bowl", "fill": "plain", "formats": ["bowl"], "shows": [["tomato"]]})
        self.assertEqual(gen.draw(data["catalogue"]["dishes"][-1], data)["toppings"], [])
        data["rules"]["bases"][-1]["tints"] = True
        self.assertEqual(gen.draw(data["catalogue"]["dishes"][-1], data)["toppings"], ["tomato"])

    def test_two_foods_with_one_drawing_are_drawn_once(self):
        self.assertEqual(self.art("feta", "paneer")["toppings"], ["feta"])

    def test_the_placemat_is_the_first_cuisine(self):
        data = fixture()
        data["catalogue"]["dishes"][0]["cuisines"] = ["thai", "martian"]
        self.assertEqual(gen.build(data)[0]["dishes"]["beef-rice"]["placemat"], "thai")

    def test_format_samples_are_the_first_dish_of_each_format(self):
        doc, _ = gen.build(fixture())
        self.assertEqual([(s["format"], s["dish"]) for s in doc["formatSamples"]],
                         [("plate", "beef-rice"), ("handheld", "burger"), ("bowl", "tomato-bowl"), ("drink", "mint-water")])


class Checks(unittest.TestCase):
    """One planted fault per check: it fails, and it is the only check that does unless said."""

    def failing(self, data, drawn=None):
        if drawn is None:
            drawn = gen.build(data)[0]["dishes"]
        return {name: found for name, check in gen.CHECKS.items() if (found := check(drawn, data))}

    def drawn_with(self, data, did, **changes):
        drawn = gen.build(data)[0]["dishes"]
        drawn[did] = {**drawn[did], **changes}
        return drawn

    def test_every_check_has_a_planted_fault_here(self):
        planted = {name.removeprefix("test_planted_").replace("_", " ") for name in dir(self) if name.startswith("test_planted_")}
        self.assertEqual(planted, {name.lower() for name in gen.CHECKS})

    def test_planted_bare(self):
        found = self.failing(fixture(dish("kale-bowl", "kale", fmt="bowl")))
        self.assertEqual(found, {"Bare": ["dish kale-bowl: bare, bowl.plain with no food; give one of its ingredients a topping or a base"]})

    def test_a_sauce_alone_is_bare(self):
        data = fixture(dish("dip", "basil"), dish("rice-dip", "rice", "basil"), dish("dip-bowl", "basil", "tomato", fmt="bowl"))
        data["rules"]["toppings"]["basil"]["sauce"] = True
        self.assertEqual(self.failing(data), {"Bare": [
            "dish dip: bare, plate.plain with only basil; give one of its ingredients a topping or a base"]})

    def test_a_base_that_shows_nothing_is_an_empty_vessel(self):
        self.assertEqual(self.failing(fixture(dish("cold-kale", "kale", fmt="drink", course="drink"))), {"Bare": [
            "dish cold-kale: bare, cup.ice with no food; give one of its ingredients a topping or a base"]})

    def test_planted_base(self):
        data = fixture()
        found = self.failing(data, self.drawn_with(data, "egg-plate", vessel="rice_plate", fill="white"))
        self.assertEqual(found, {"Base": ["dish egg-plate: base rice_plate.white shows food the dish lacks"]})

    def test_the_fallback_of_another_format_is_no_base(self):
        data = fixture()
        found = self.failing(data, self.drawn_with(data, "egg-plate", vessel="bowl", fill="plain"))
        self.assertEqual(found, {"Base": ["dish egg-plate: base bowl.plain shows food the dish lacks"]})

    def test_a_base_may_not_hide_the_main_food(self):
        data = fixture()
        data["rules"]["toppings"]["tomato"]["rank"] = "main"
        data["rules"]["bases"][1]["shows"].append(["beef", "tomato"])
        self.assertEqual(self.failing(data), {"Base": [
            "design/glyphs/dish-art.json: base row 1 (burger.sesame) shows beef_slices or tomato among other foods, which one drawing cannot; move the group to when.holds"]})

    def test_a_base_may_not_hide_a_near_kind_of_a_main_food(self):
        data = fixture()
        data["rules"]["toppings"]["beef_slices"]["likeness"] = ["pork"]
        data["rules"]["bases"][1]["shows"].append(["pork", "tomato"])
        self.assertIn("Base", self.failing(data))

    def test_a_base_that_tints_may_name_two_main_foods(self):
        data = fixture()
        data["rules"]["toppings"]["tomato"]["rank"] = "main"
        data["rules"]["bases"][1] |= {"shows": [["bun"], ["beef", "tomato"]], "tints": True}
        self.assertNotIn("Base", self.failing(data))

    def test_planted_trace(self):
        data = fixture()
        found = self.failing(data, self.drawn_with(data, "tomato-bowl", toppings=["tomato", "basil"]))
        self.assertEqual(found, {"Trace": ["dish tomato-bowl: topping 'basil' draws none of its ingredients"]})

    def test_a_topping_may_not_draw_a_food_the_diner_can_leave_out(self):
        data = fixture(dish("it", "beef", "feta", adaptable=("feta",)))
        found = self.failing(data, self.drawn_with(data, "it", toppings=["beef_slices", "feta"]))
        self.assertEqual(found, {"Trace": ["dish it: topping 'feta' draws none of its ingredients"]})

    def test_planted_class(self):
        found = self.failing(fixture(dish("odd-vegan", "feta", claims=("vegan",))))
        self.assertEqual(found, {"Class": ["dish odd-vegan: shows 'feta' (animal_product), but the dish claims vegan"]})

    def test_a_fill_is_held_to_the_claims_too(self):
        found = self.failing(fixture(dish("burger-two", "bun", "tomato", fmt="handheld", claims=("gluten_free",), name="Burger")))
        self.assertEqual(found, {"Class": ["dish burger-two: shows 'burger.sesame' (gluten), but the dish claims gluten_free"]})

    def test_a_fill_or_topping_must_own_up_to_its_classes(self):
        data = fixture()
        data["rules"]["fillClasses"]["burger.sesame"] = []
        data["rules"]["toppings"]["feta"]["depicts"] = []
        self.assertEqual(self.failing(data), {"Class": [
            "design/glyphs/dish-art.json: fill 'burger.sesame' says it depicts [], but the foods it draws share ['gluten']",
            "design/glyphs/dish-art.json: topping 'feta' says it depicts [], but the foods it draws share ['animal_product', 'dairy']"]})

    def test_a_likeness_may_not_cross_a_diet_class(self):
        data = fixture()
        data["rules"]["toppings"]["feta"]["likeness"].append("tofu")
        self.assertEqual(self.failing(data), {"Class": [
            "design/glyphs/dish-art.json: topping 'feta' may not stand for 'tofu', which is not animal_product, dairy"]})

    def test_a_fill_likeness_may_not_cross_a_diet_class(self):
        data = fixture()
        data["rules"]["bases"][1]["shows"][0].append("rice")
        data["rules"]["bases"][1]["likeness"] = ["rice"]
        self.assertEqual(self.failing(data), {"Class": [
            "design/glyphs/dish-art.json: fill 'burger.sesame' may not stand for 'rice', which is not gluten"]})

    def test_a_fill_claims_only_what_all_its_rows_share(self):
        data = fixture(dish("beef-roll", "flour", "beef", fmt="handheld"), dish("rice-roll", "rice", "tomato", fmt="handheld"))
        data["rules"]["bases"] += [{"vessel": "burger", "fill": "sesame", "formats": ["handheld"], "shows": [[food]]} for food in ("rice", "flour")]
        data["rules"]["unseen"].remove("flour")
        self.assertEqual(self.failing(data), {"Class": [
            "design/glyphs/dish-art.json: fill 'burger.sesame' says it depicts ['gluten'], but the foods it draws share []"]})

    def two_rows(self, *rows, claims):
        data = fixture(dish("roll", "flour", "tomato", fmt="handheld"), dish("rice-roll", "rice", "tomato", fmt="handheld"))
        data["rules"]["unseen"].remove("flour")
        data["rules"]["bases"] += [{"vessel": "burger", "fill": "sesame", "formats": ["handheld"], **row} for row in rows]
        data["rules"]["fillClasses"]["burger.sesame"] = claims
        return self.failing(data)

    def test_a_row_of_near_kinds_only_does_not_loosen_the_fill(self):
        self.assertEqual(self.two_rows({"shows": [["flour"]]}, {"shows": [["rice"]], "likeness": ["rice"]}, claims=["gluten"]), {"Class": [
            "design/glyphs/dish-art.json: fill 'burger.sesame' may not stand for 'rice', which is not gluten"]})

    def test_a_row_that_shows_nothing_clears_the_fill(self):
        self.assertEqual(self.two_rows({"shows": [["flour"]]}, {"shows": []}, claims=[]), {})

    def test_a_fill_with_only_near_kinds_claims_what_they_share(self):
        data = fixture()
        data["rules"]["bases"][1]["likeness"] = ["bun"]
        self.assertEqual(self.failing(data), {})

    def test_planted_coverage(self):
        data = fixture(dish("paneer-plate", "paneer", "pork"))
        self.assertEqual(self.failing(data), {"Coverage": [
            "design/glyphs/dish-art.json: ingredient 'pork' is in no row; give it a topping or a base, or list it in undrawn or unseen"]})
        data = fixture()
        data["rules"]["undrawn"] += ["beef", "salt"]
        self.assertEqual(self.failing(data), {"Coverage": [
            "design/glyphs/dish-art.json: ingredient 'beef' has a row, so take it out of undrawn and unseen",
            "design/glyphs/dish-art.json: ingredient 'salt' is in both undrawn and unseen"]})

    def test_a_case_with_no_topping_does_not_place_its_food(self):
        data = fixture(dish("kale-beef", "beef", "kale", proteins=("beef",)))
        data["rules"]["undrawn"].remove("kale")
        data["rules"]["cases"]["kale"] = [{"name": "hidden", "when": {"holds": [["beef"]]}}]
        self.assertEqual(self.failing(data), {"Coverage": [
            "design/glyphs/dish-art.json: ingredient 'kale' is in no row; give it a topping or a base, or list it in undrawn or unseen"]})

    def test_planted_dead_data(self):
        data = fixture()
        data["glyphs"]["toppings"]["stew"] = {}
        data["glyphs"]["vessels"]["bowl"]["fills"].append("green")
        data["rules"]["bases"].append({"vessel": "cup", "fill": "ice", "formats": ["bowl"], "shows": [["kale"]]})
        data["rules"]["undrawn"].remove("kale")
        data["rules"]["cases"]["egg"].append({"name": "late", "when": {"firstProtein": "egg", "lacks": ["flour"]},
                                              "topping": "soft_egg", "rank": "main"})
        data["rules"]["sets"]["dough"] = ["flour"]
        self.assertEqual(self.failing(data), {"Dead data": [
            "design/glyphs/build.mjs: no dish shows fill 'bowl.green'; remove it or give it a base row",
            "design/glyphs/build.mjs: no dish shows topping 'stew'; remove it or give it a row",
            "design/glyphs/dish-art.json: base row 3 (cup.ice) draws no dish; remove it or move it up",
            "design/glyphs/dish-art.json: case 'late' (egg) draws no dish; remove it or move it up",
            "design/glyphs/dish-art.json: no row uses set 'dough'; remove it"]})

    def test_an_unknown_name_stops_the_build(self):
        data = fixture()
        rules = data["rules"]
        rules["undrawn"].append("ghost")
        rules["nameWords"]["bao"] = "steamer"
        rules["bases"][0]["when"] = {"minTmp": 3}
        rules["bases"][0]["shows"] = [["@pasta"]]
        rules["fallbacks"]["soup"] = "bowl.red"
        rules["cases"]["egg"][0]["topping"] = "poached"
        rules["cases"]["egg"][0]["when"]["firstProtein"] = "eggs"
        rules["courseToppings"]["drinks"] = ["mint"]
        rules["cases"]["egg"][0]["rank"] = "hero"
        doc, problems = gen.build(data)
        self.assertEqual(doc, {})
        self.assertEqual(problems, [f"design/glyphs/dish-art.json: unknown {what}" for what in (
            "ingredient 'ghost'", "set 'pasta'", "format 'soup'", "course 'drinks'", "protein 'eggs'", "fill 'bowl.red'", "topping row 'poached'",
            "vessel 'steamer'", "condition 'minTmp'", "rank 'hero'")])

    def test_a_case_has_a_topping_and_a_rank_or_neither(self):
        data = fixture()
        del data["rules"]["cases"]["egg"][0]["topping"]
        self.assertEqual(gen.build(data), ({}, ["design/glyphs/dish-art.json: case 'hot' (egg) needs both a topping and a rank, or neither"]))

    def test_a_fill_likeness_is_a_food_its_row_shows(self):
        data = fixture()
        data["rules"]["bases"][0]["likeness"] = ["rice", "tofu"]
        self.assertEqual(gen.build(data), ({}, [
            "design/glyphs/dish-art.json: base row 0 (rice_plate.white) has likeness 'tofu', which it does not show"]))

    def test_an_unknown_claim_stops_the_build(self):
        self.assertEqual(gen.build(fixture(dish("it", "tomato", claims=("veggan",)))), ({}, ["dish it: unknown claim 'veggan'"]))

    def test_a_case_may_not_draw_a_topping_with_no_row(self):
        data = fixture(dish("odd-vegan", "egg", proteins=("egg",), claims=("vegan",)))
        del data["rules"]["toppings"]["fried_egg"]
        self.assertEqual(gen.build(data), ({}, ["design/glyphs/dish-art.json: unknown topping row 'fried_egg'"]))

    def test_an_ingredient_has_one_topping_row(self):
        data = fixture()
        data["rules"]["toppings"]["basil"]["draws"].append("tomato")
        self.assertEqual(gen.build(data), ({}, ["design/glyphs/dish-art.json: ingredient 'tomato' has two topping rows"]))

    def test_planted_placeholder(self):
        data = fixture(dish("plain-rice", "salt", "rice"))
        data["rules"]["bases"].insert(0, {"vessel": "plate", "fill": "plain", "formats": ["plate"], "shows": [["salt"]],
                                          "when": {"holds": [["rice"]]}})
        data["rules"]["unseen"].remove("salt")
        self.assertEqual(self.failing(data), {"Placeholder": [
            "dish plain-rice: its art is the empty plate, which means no dish",
            "design/glyphs/dish-art.json: a base row says the empty plate plate.plain shows food"]})

    def test_a_cuisine_needs_a_placemat(self):
        data = fixture()
        data["catalogue"]["dishes"][0]["cuisines"] = ["martian"]
        self.assertEqual(gen.build(data)[1], ["dish beef-rice: no placemat 'martian'; add the cuisine to design/tokens.json placemat"])

    def test_a_stale_or_missing_file(self):
        data = fixture()
        doc, _ = gen.build(data)
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "DishArt.json"
            self.assertIn("is stale; run: python -I -B scripts/gen_dish_art.py", gen.problems(data, out)[0])
            out.write_text(gen.dumps(doc), encoding="utf-8", newline="\n")
            self.assertEqual(gen.problems(data, out), [])
            self.assertEqual(len(gen.problems(fixture(dish("new-dish", "tomato")), out)), 1)


class Command(unittest.TestCase):
    def run_main(self, data, *args):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(gen, "OUTPUT", Path(tmp) / "DishArt.json"), \
                mock.patch.object(gen, "load", return_value=data), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return gen.main(list(args)), gen.OUTPUT.exists()

    def test_a_clean_build_writes_the_file(self):
        self.assertEqual(self.run_main(fixture()), (0, True))

    def test_a_problem_fails_and_writes_nothing(self):
        self.assertEqual(self.run_main(fixture(dish("kale-bowl", "kale", fmt="bowl"))), (1, False))

    def test_check_fails_and_writes_nothing(self):
        self.assertEqual(self.run_main(fixture(), "--check"), (1, False))


class Load(unittest.TestCase):
    def test_a_repeated_key_names_which_input_holds_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "rules.json"
            path.write_text('{"a": 1, "a": 2}', encoding="utf-8")
            with mock.patch.dict(gen.INPUTS, {"rules": path}), self.assertRaises(ValueError) as caught:
                gen.load()
        self.assertIn(str(path), str(caught.exception))


class Repo(unittest.TestCase):
    def test_the_repo_map_is_current_and_whole(self):
        data = gen.load()
        self.assertEqual(gen.problems(data), [])
        doc, _ = gen.build(data)
        self.assertEqual([s["format"] for s in doc["formatSamples"]], data["catalogue"]["vocabulary"]["formats"])

    def test_the_design_doc_lists_every_accepted_likeness(self):
        text = (gen.ROOT / "design" / "DesignDoc.md").read_text(encoding="utf-8")
        table = text.split("**Accepted likenesses.**", 1)[1].split("\n\n", 2)[1]
        rows = re.findall(r"^\| `([\w.]+)` \| (.+) \|$", table, re.M)
        listed = {glyph: re.findall(r"\w+", foods) for glyph, foods in rows}
        self.assertEqual(listed, gen.likenesses(gen.load()["rules"]))

    def test_the_design_lint_fails_on_a_dish_art_problem(self):
        out = io.StringIO()
        with mock.patch.object(gen, "problems", return_value=["dish x: bare"]), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(lint_design.main(), 1)
        self.assertIn("dish x: bare", out.getvalue())


if __name__ == "__main__":
    unittest.main()
