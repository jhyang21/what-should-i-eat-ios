"""Write WSIEDesign's dish-art map: the drawn dish for every catalogue dish.

    python -I -B scripts/gen_dish_art.py            write it
    python -I -B scripts/gen_dish_art.py --check    fail if it is stale or a rule breaks; write nothing

Input:  the merged catalogue (Sources/DishCatalogue/Resources/catalogue.json);
        design/glyphs/glyphs.json, examples.json and map.schema.json, built by
        design/glyphs/build.mjs; design/glyphs/dish-art.json, the rules.
Output: Packages/WSIEKit/Sources/WSIEDesign/Resources/DishArt.json

A dish's art is its hand map (the examples.json entry that carries its id) or
the map the rules give (design/glyphs/README.md, Dish art). The rules live
here only; Swift reads the result. The design lint runs problems() too, so
a catalogue change that leaves a dish without art fails CI.

Standard library only.
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GLYPHS = ROOT / "design" / "glyphs"
KIT_SOURCES = ROOT / "Packages" / "WSIEKit" / "Sources"
CATALOGUE = KIT_SOURCES / "DishCatalogue" / "Resources" / "catalogue.json"
OUTPUT = KIT_SOURCES / "WSIEDesign" / "Resources" / "DishArt.json"
COMMAND = "python -I -B scripts/gen_dish_art.py"
INPUTS = {
    "catalogue": CATALOGUE,
    "glyphs": GLYPHS / "glyphs.json",
    "examples": GLYPHS / "examples.json",
    "schema": GLYPHS / "map.schema.json",
    "rules": GLYPHS / "dish-art.json",
}


def load():
    return {name: json.loads(path.read_text(encoding="utf-8")) for name, path in INPUTS.items()}


def shown(path):
    return path.relative_to(ROOT).as_posix() if path.is_relative_to(ROOT) else path.as_posix()


def dumps(obj):
    return json.dumps(obj, indent=2, sort_keys=True, ensure_ascii=False) + "\n"


def name_word_vessels(dish, vessels, rules):
    """The vessels the dish's name words give, among those that take its format."""
    name = dish["name"].lower()
    # Whole words only, so "burger" does not match "cheeseburger".
    return sorted({vessel for word, vessel in rules["nameWords"].items()
                   if re.search(rf"(?<!\w){re.escape(word)}(?!\w)", name) and dish["format"] in vessels[vessel]["formats"]})


def default_vessel(dish, vessels, rules):
    """(the rules' vessel or None, the name words' vessels if they disagree)
    (README, Dish art). The first rule that matches decides, so a drink's
    name words are never read."""
    if dish["course"] in rules["cupCourses"]:
        return "cup", []
    frozen = rules["cupFrozenDessert"]
    if dish["course"] == frozen["course"] and dish["attr"]["temp"] <= frozen["maxTemp"]:
        return "cup", []
    named = name_word_vessels(dish, vessels, rules)
    if len(named) > 1:
        return None, named
    if named:
        return named[0], []
    return next((vid for vid, v in vessels.items() if v["formats"][:1] == [dish["format"]]), None), []


def derived_art(dish, vessel, rules):
    toppings = []
    if dish["course"] not in rules["noToppingCourses"]:
        toppings = rules["proteins"].get(dish["proteins"][0], [])[:1]
    return {"vessel": vessel, "toppings": toppings, "placemat": dish["cuisines"][0]}


def rule_problems(data):
    """The rules file against the catalogue's vocabulary and the glyph set."""
    rules, glyphs = data["rules"], data["glyphs"]
    where = "design/glyphs/dish-art.json"
    vocabulary = data["catalogue"]["vocabulary"]["proteins"]
    toppings = glyphs["toppings"]
    problems = [f"{where}: catalogue protein '{p}' has no row in proteins" for p in vocabulary if p not in rules["proteins"]]
    problems += [f"{where}: proteins row '{p}' is not a catalogue protein" for p in rules["proteins"] if p not in vocabulary]
    problems += [f"{where}: proteins row '{p}' names unknown topping '{t}'"
                 for p, row in rules["proteins"].items() for t in row if t not in toppings]
    listed = {t for row in rules["proteins"].values() for t in row}
    problems += [f"{where}: protein topping '{t}' is in no proteins row, so no dish may show it"
                 for t, spec in sorted(toppings.items()) if spec["group"] == "protein" and t not in listed]
    problems += [f"{where}: name word '{w}' names unknown vessel '{v}'"
                 for w, v in rules["nameWords"].items() if v not in glyphs["vessels"]]
    classes = {c["id"] for c in data["catalogue"]["vocabulary"]["allergenClasses"]}
    for t, named in rules["toppingClasses"].items():
        if t not in toppings:
            problems.append(f"{where}: toppingClasses names unknown topping '{t}'")
        problems += [f"{where}: toppingClasses gives '{t}' unknown allergen class '{c}'" for c in named if c not in classes]
    return problems


def art_problems(dish, art, data):
    """One dish's map against the glyph set, the placemats and the dish's own
    proteins and diet claims."""
    glyphs = data["glyphs"]
    where = f"dish {dish['id']}"
    vessel = glyphs["vessels"].get(art["vessel"])
    if vessel is None:
        return [f"{where}: unknown vessel '{art['vessel']}'"]
    problems = []
    if "fill" in art and art["fill"] not in vessel["fills"]:
        problems.append(f"{where}: vessel {art['vessel']} has no fill '{art['fill']}'")
    problems += [f"{where}: unknown topping '{t}'" for t in art["toppings"] if t not in glyphs["toppings"]]
    if len(art["toppings"]) > len(vessel["slots"]):
        problems.append(f"{where}: {len(art['toppings'])} toppings, but {art['vessel']} has {len(vessel['slots'])} slots")
    if art.get("placemat") not in data["schema"]["properties"]["placemat"]["enum"]:
        problems.append(f"{where}: no placemat '{art.get('placemat')}'; add the cuisine to design/tokens.json placemat")
    # Art never shows a meat, fish, egg, tofu or bean the dish does not hold.
    allowed = {t for p in dish["proteins"] for t in data["rules"]["proteins"].get(p, [])}
    problems += [f"{where}: shows '{t}', which none of its proteins {dish['proteins']} allows (dish-art.json proteins)"
                 for t in art["toppings"]
                 if glyphs["toppings"].get(t, {}).get("group") == "protein" and t not in allowed]
    # Nor cheese on a dairy-free dish: a claim's restriction excludes classes.
    restrictions = {r["id"]: r["excludes"] for r in data["catalogue"]["vocabulary"]["restrictions"]}
    for t in art["toppings"]:
        for claim in dish["claims"]:
            clash = sorted(set(data["rules"]["toppingClasses"].get(t, [])) & set(restrictions.get(claim, [])))
            if clash:
                problems.append(f"{where}: shows '{t}' ({', '.join(clash)}), but the dish claims {claim} (dish-art.json toppingClasses)")
    return problems


def build(data):
    """(the map document, problems). The document is only written when problems is empty."""
    dishes = sorted(data["catalogue"]["dishes"], key=lambda d: d["id"])
    ids = {d["id"] for d in dishes}
    problems = rule_problems(data)
    hand = {}
    for example in data["examples"]:
        if "id" not in example:
            continue
        if example["id"] not in ids:
            problems.append(f"design/glyphs/examples.json: '{example['dish']}' names id '{example['id']}', which the catalogue lacks")
        elif example["id"] in hand:
            problems.append(f"design/glyphs/examples.json: two maps for '{example['id']}'")
        else:
            hand[example["id"]] = {"toppings": [], **example["map"]}
    art = {}
    for dish in dishes:
        if dish["id"] in hand:
            entry = hand[dish["id"]]
        else:
            vessel, clash = default_vessel(dish, data["glyphs"]["vessels"], data["rules"])
            if clash:
                problems.append(f"dish {dish['id']}: its name words give vessels {clash}; give it a hand map")
                continue
            if vessel is None:
                problems.append(f"dish {dish['id']}: no vessel for format '{dish['format']}' (course '{dish['course']}'); "
                                "give it a hand map in design/glyphs/build.mjs EXAMPLES or a vessel whose first format it is")
                continue
            entry = derived_art(dish, vessel, data["rules"])
        problems += art_problems(dish, entry, data)
        art[dish["id"]] = entry
    samples = []
    for fmt in data["catalogue"]["vocabulary"]["formats"]:
        group = [d for d in dishes if d["format"] == fmt and d["id"] in art]
        pick = next((d for d in group if d["id"] not in hand), group[0] if group else None)
        if pick:
            samples.append({"dish": pick["id"], "format": fmt, "name": pick["name"]})
    doc = {
        "_rule": f"GENERATED by scripts/gen_dish_art.py. Do not edit; run: {COMMAND}",
        "dishes": art,
        "formatSamples": samples,
    }
    return doc, problems


def problems(data=None, output=OUTPUT):
    """Every rule problem, plus a stale or missing output file."""
    doc, found = build(load() if data is None else data)
    if not found and (not output.exists() or output.read_text(encoding="utf-8") != dumps(doc)):
        found.append(f"{shown(output)} is stale; run: {COMMAND}")
    return found


def main(argv=None):
    args = sys.argv[1:] if argv is None else argv
    if args not in ([], ["--check"]):
        print("usage: gen_dish_art.py [--check]", file=sys.stderr)
        return 2
    if args:
        found = problems()
    else:
        doc, found = build(load())
        if not found:
            OUTPUT.write_text(dumps(doc), encoding="utf-8", newline="\n")
    for message in found:
        print(message, file=sys.stderr)
    if found:
        return 1
    print(f"dish art: {shown(OUTPUT)} {'up to date' if args else 'written'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
