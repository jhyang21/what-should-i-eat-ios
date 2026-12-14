"""Tests for scripts/gen_dish_art.py. Each rule runs on a small catalogue built here."""

import contextlib
import copy
import io
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import gen_dish_art as gen  # noqa: E402
import lint_design  # noqa: E402

SLOTS = [{"x": 100, "y": 100, "scale": 1, "rotation": 0, "role": "main"}] * 3


def vessel(*formats, fills=("plain",)):
    return {"formats": list(formats), "fills": list(fills), "slots": SLOTS}


def dish(did, fmt="plate", course="main", proteins=("none",), name=None, temp=1, cuisine="thai", claims=()):
    return {"id": did, "name": name or did.replace("-", " ").capitalize(), "format": fmt, "course": course,
            "proteins": list(proteins), "cuisines": [cuisine], "attr": {"temp": temp}, "claims": list(claims)}


def fixture(*dishes):
    return {
        "catalogue": {"dishes": list(dishes), "vocabulary": {
            "formats": ["plate", "handheld", "shareable"], "proteins": ["beef", "pork", "none"],
            "allergenClasses": [{"id": "dairy"}, {"id": "egg"}],
            "restrictions": [{"id": "dairy_free", "excludes": ["dairy"]}, {"id": "vegan", "excludes": ["beef", "dairy", "egg"]},
                             {"id": "halal", "excludes": ["pork"]}]}},
        "glyphs": {
            "vessels": {
                "plate": vessel("plate"),
                "wrap": vessel("handheld", fills=("flour",)),
                "taco": vessel("handheld", fills=("corn", "flour")),
                "burger": vessel("handheld"),
                "slice": vessel("handheld", "plate"),
                "board": vessel("shareable"),
                "cup": vessel(fills=("ice",)),
            },
            "toppings": {"beef_slices": {"group": "protein"}, "bacon": {"group": "protein"},
                         "tomato": {"group": "vegetable"}, "feta": {"group": "dairy"}},
        },
        "examples": [],
        "schema": {"properties": {"placemat": {"enum": ["neutral", "thai"]}}},
        "rules": {
            "cupCourses": ["drink"],
            "cupFrozenDessert": {"course": "dessert", "maxTemp": 0},
            "nameWords": {"burger": "burger", "cheeseburger": "burger", "pizza": "slice", "taco": "taco"},
            "noToppingCourses": ["dessert", "drink"],
            "proteins": {"beef": ["beef_slices"], "pork": ["bacon"], "none": []},
            "toppingClasses": {"feta": ["dairy"]},
        },
    }


def art_of(data, did):
    doc, problems = gen.build(data)
    return doc["dishes"].get(did), problems


class Rules(unittest.TestCase):
    def test_format_picks_the_first_vessel_whose_first_format_it_is(self):
        art, problems = art_of(fixture(dish("roll", "handheld")), "roll")
        self.assertEqual(problems, [])
        # wrap and taco both start with handheld; slice lists plate but not first.
        self.assertEqual(art["vessel"], "wrap")
        art, _ = art_of(fixture(dish("stew")), "stew")
        self.assertEqual(art["vessel"], "plate")

    def test_a_name_word_picks_its_vessel_when_the_vessel_takes_the_format(self):
        data = fixture(dish("cheeseburger", "handheld"), dish("margherita-pizza", "plate"),
                       dish("burger-steak", "plate"), dish("taco-salad", "shareable"))
        doc, problems = gen.build(data)
        self.assertEqual(problems, [])
        vessels = {did: art["vessel"] for did, art in doc["dishes"].items()}
        self.assertEqual(vessels, {"cheeseburger": "burger", "margherita-pizza": "slice",
                                   "burger-steak": "plate", "taco-salad": "board"})

    def test_a_name_word_matches_whole_words_only(self):
        art, _ = art_of(fixture(dish("hamburgers", "handheld", name="Hamburgers")), "hamburgers")
        self.assertEqual(art["vessel"], "wrap")

    def test_drinks_and_frozen_desserts_are_cups(self):
        data = fixture(dish("tea", "plate", "drink"), dish("shave-ice", "plate", "dessert", temp=0),
                       dish("cake", "plate", "dessert", temp=1))
        doc, _ = gen.build(data)
        self.assertEqual({d: a["vessel"] for d, a in doc["dishes"].items()},
                         {"tea": "cup", "shave-ice": "cup", "cake": "plate"})

    def test_the_first_protein_gives_the_one_topping_and_the_cuisine_the_placemat(self):
        art, _ = art_of(fixture(dish("bulgogi", proteins=("beef", "pork"))), "bulgogi")
        self.assertEqual(art, {"vessel": "plate", "toppings": ["beef_slices"], "placemat": "thai"})

    def test_desserts_and_drinks_get_no_topping(self):
        art, _ = art_of(fixture(dish("flan", course="dessert", proteins=("beef",))), "flan")
        self.assertEqual(art["toppings"], [])

    def test_a_hand_map_wins(self):
        data = fixture(dish("pho"))
        data["examples"] = [{"dish": "Pho", "id": "pho", "map": {"vessel": "board", "toppings": ["tomato"], "placemat": "thai"}},
                            {"dish": "Tapas", "map": {"vessel": "board"}}]
        art, problems = art_of(data, "pho")
        self.assertEqual(problems, [])
        self.assertEqual(art["vessel"], "board")

    def test_format_samples_prefer_a_dish_the_rules_draw(self):
        data = fixture(dish("a-plate"), dish("b-plate"), dish("roll", "handheld"))
        data["examples"] = [{"dish": "A", "id": "a-plate", "map": {"vessel": "plate", "placemat": "thai"}}]
        doc, _ = gen.build(data)
        self.assertEqual([(s["format"], s["dish"]) for s in doc["formatSamples"]], [("plate", "b-plate"), ("handheld", "roll")])


class Problems(unittest.TestCase):
    def only(self, data, needle):
        _, problems = gen.build(data)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(needle, problems[0])

    def test_a_dish_with_no_vessel(self):
        self.only(fixture(dish("odd", "soup")), "dish odd: no vessel for format 'soup'")

    def test_a_hand_map_for_an_id_the_catalogue_lacks(self):
        data = fixture(dish("pho"))
        data["examples"] = [{"dish": "Ghost", "id": "ghost", "map": {"vessel": "plate", "placemat": "thai"}}]
        self.only(data, "names id 'ghost', which the catalogue lacks")

    def test_two_hand_maps_for_one_dish(self):
        data = fixture(dish("pho"))
        data["examples"] = [{"dish": "Pho", "id": "pho", "map": {"vessel": "plate", "placemat": "thai"}}] * 2
        self.only(data, "two maps for 'pho'")

    def hand(self, art, proteins=("none",), claims=()):
        data = fixture(dish("pho", proteins=proteins, claims=claims))
        data["examples"] = [{"dish": "Pho", "id": "pho", "map": {"placemat": "thai", **art}}]
        return data

    def test_unknown_vessel_fill_topping_and_placemat(self):
        self.only(self.hand({"vessel": "bowl"}), "unknown vessel 'bowl'")
        self.only(self.hand({"vessel": "taco", "fill": "rice"}), "vessel taco has no fill 'rice'")
        self.only(self.hand({"vessel": "plate", "toppings": ["kale"]}), "unknown topping 'kale'")
        self.only(self.hand({"vessel": "plate", "placemat": "martian"}), "no placemat 'martian'")

    def test_more_toppings_than_slots(self):
        self.only(self.hand({"vessel": "plate", "toppings": ["tomato"] * 4}), "4 toppings, but plate has 3 slots")

    def test_art_never_shows_a_protein_the_dish_lacks(self):
        # The cheeseburger with bacon: beef and cheese in the catalogue, pork on the plate.
        self.only(self.hand({"vessel": "burger", "toppings": ["beef_slices", "bacon"]}, proteins=("beef",)),
                  "shows 'bacon', which none of its proteins ['beef'] allows")
        _, problems = gen.build(self.hand({"vessel": "burger", "toppings": ["beef_slices", "tomato"]}, proteins=("beef",)))
        self.assertEqual(problems, [])

    def test_art_never_shows_what_a_diet_claim_excludes(self):
        self.only(self.hand({"vessel": "plate", "toppings": ["feta"]}, claims=("halal", "dairy_free")),
                  "shows 'feta' (dairy), but the dish claims dairy_free")
        self.only(self.hand({"vessel": "plate", "toppings": ["feta"]}, claims=("vegan",)),
                  "shows 'feta' (dairy), but the dish claims vegan")
        _, problems = gen.build(self.hand({"vessel": "plate", "toppings": ["feta"]}, claims=("halal",)))
        self.assertEqual(problems, [])

    def test_two_name_words_with_different_vessels(self):
        self.only(fixture(dish("taco-pizza", "handheld", name="Taco pizza")),
                  "dish taco-pizza: its name words give vessels ['slice', 'taco']; give it a hand map")
        # Two words that agree are fine.
        art, problems = art_of(fixture(dish("burger", "handheld", name="Cheeseburger burger")), "burger")
        self.assertEqual((art["vessel"], problems), ("burger", []))

    def test_the_rules_cover_the_vocabulary_and_the_glyph_set(self):
        data = fixture(dish("stew"))
        del data["rules"]["proteins"]["pork"]
        _, problems = gen.build(data)
        self.assertIn("design/glyphs/dish-art.json: catalogue protein 'pork' has no row in proteins", problems)
        self.assertIn("design/glyphs/dish-art.json: protein topping 'bacon' is in no proteins row, so no dish may show it", problems)
        data = fixture(dish("stew"))
        data["rules"]["proteins"]["goat"] = ["kid"]
        data["rules"]["nameWords"]["bao"] = "steamer"
        data["rules"]["toppingClasses"]["kale"] = ["fibre"]
        _, problems = gen.build(data)
        self.assertEqual(sorted(problems), [
            "design/glyphs/dish-art.json: name word 'bao' names unknown vessel 'steamer'",
            "design/glyphs/dish-art.json: proteins row 'goat' is not a catalogue protein",
            "design/glyphs/dish-art.json: proteins row 'goat' names unknown topping 'kid'",
            "design/glyphs/dish-art.json: toppingClasses gives 'kale' unknown allergen class 'fibre'",
            "design/glyphs/dish-art.json: toppingClasses names unknown topping 'kale'",
        ])

    def test_a_stale_or_missing_file(self):
        data = fixture(dish("stew"))
        doc, _ = gen.build(data)
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "DishArt.json"
            self.assertIn("is stale; run: python -I -B scripts/gen_dish_art.py", gen.problems(data, out)[0])
            out.write_text(gen.dumps(doc), encoding="utf-8", newline="\n")
            self.assertEqual(gen.problems(data, out), [])
            changed = copy.deepcopy(data)
            changed["catalogue"]["dishes"].append(dish("new-dish"))
            self.assertEqual(len(gen.problems(changed, out)), 1)


class Repo(unittest.TestCase):
    def test_the_repo_map_is_current_and_whole(self):
        data = gen.load()
        self.assertEqual(gen.problems(data), [])
        doc, _ = gen.build(data)
        self.assertEqual([s["format"] for s in doc["formatSamples"]], data["catalogue"]["vocabulary"]["formats"])

    def test_the_design_lint_fails_on_a_dish_art_problem(self):
        out = io.StringIO()
        with mock.patch.object(gen, "problems", return_value=["dish x: no vessel"]), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(lint_design.main([]), 1)
        self.assertIn("dish x: no vessel", out.getvalue())


if __name__ == "__main__":
    unittest.main()
