"""Write WSIEDesign's dish-art map: the drawn dish for every catalogue dish.

    python -I -B scripts/gen_dish_art.py            write it
    python -I -B scripts/gen_dish_art.py --check    fail if it is stale or a check breaks; write nothing

Input:  the merged catalogue (Sources/DishCatalogue/Resources/catalogue.json);
        design/glyphs/glyphs.json and map.schema.json, built by
        design/glyphs/build.mjs; design/glyphs/dish-art.json, the rule's data.
Output: Packages/WSIEKit/Sources/WSIEDesign/Resources/DishArt.json

One rule draws every dish from its ingredients (design/glyphs/README.md, Dish
art). No dish has a map of its own. The rule lives here only; Swift reads the
result. The design lint runs problems() too, so a catalogue change that leaves
a dish without true art fails CI.

CHECKS holds the seven checks. Each takes the drawn dishes and the data, so a
test can hand it a false drawing.

Standard library only.
"""

import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import strict_json  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
GLYPHS = ROOT / "design" / "glyphs"
KIT_SOURCES = ROOT / "Packages" / "WSIEKit" / "Sources"
CATALOGUE = KIT_SOURCES / "DishCatalogue" / "Resources" / "catalogue.json"
OUTPUT = KIT_SOURCES / "WSIEDesign" / "Resources" / "DishArt.json"
COMMAND = "python -I -B scripts/gen_dish_art.py"
WHERE = "design/glyphs/dish-art.json"
INPUTS = {
    "catalogue": CATALOGUE,
    "glyphs": GLYPHS / "glyphs.json",
    "schema": GLYPHS / "map.schema.json",
    "rules": GLYPHS / "dish-art.json",
}
RANKS = ("named", "main", "part", "garnish", "filler")
CONDITIONS = {"courses", "firstProtein", "formats", "holds", "lacks", "maxTemp", "minTemp", "named", "noOtherMain", "protein"}


def load():
    return {name: strict_json.read(path) for name, path in INPUTS.items()}


def shown(path):
    return path.relative_to(ROOT).as_posix() if path.is_relative_to(ROOT) else path.as_posix()


def dumps(obj):
    return json.dumps(obj, indent=2, sort_keys=True, ensure_ascii=False) + "\n"


def fill_id(row):
    return f"{row['vessel']}.{row['fill']}"


def expand(ids, rules):
    """The ingredients a list names; "@rice" stands for the set called rice."""
    return {i for entry in ids for i in (rules["sets"][entry[1:]] if entry.startswith("@") else [entry])}


def named_vessels(dish, rules):
    """The vessels the dish's name asks for. Whole words only, so "burger" does not match "cheeseburger"."""
    name = dish["name"].lower()
    return {vessel for word, vessel in rules["nameWords"].items() if re.search(rf"(?<!\w){re.escape(word)}(?!\w)", name)}


def firm(dish):
    """The dish's ingredients in order, without those a diner can leave out: the dish may come without them."""
    leaves = {i for option in dish["adaptable"] for i in option["remove"]}
    return [i for i in dish["ingredients"] if i not in leaves]


def holds(dish, groups, rules):
    """Whether the dish always has at least one ingredient of every group."""
    ingredients = set(firm(dish))
    return all(ingredients & expand(group, rules) for group in groups)


def meets(dish, when, rules, vessel=None):
    """Whether the dish meets every condition of a row (README, Dish art, Conditions)."""
    temp, ingredients = dish["attr"]["temp"], set(dish["ingredients"])
    return (dish["course"] in when.get("courses", [dish["course"]])
            and dish["format"] in when.get("formats", [dish["format"]])
            and when.get("minTemp", temp) <= temp <= when.get("maxTemp", temp)
            and when.get("firstProtein", dish["proteins"][0]) == dish["proteins"][0]
            and ("protein" not in when or when["protein"] in dish["proteins"])
            and holds(dish, when.get("holds", []), rules)
            and not ingredients & expand(when.get("lacks", []), rules)
            and (not when.get("named") or vessel in named_vessels(dish, rules))
            and (not when.get("noOtherMain") or not any(row["rank"] == "main" and ingredients & members(row)
                                                        for row in rules["toppings"].values())))


def members(row):
    return set(row["draws"]) | set(row["likeness"])


def likenesses(rules):
    """Every drawing that may stand for a near kind: its topping or fill id, and the foods."""
    found = {}
    for name, row in [*rules["toppings"].items(), *((fill_id(row), row) for row in rules["bases"])]:
        if row.get("likeness"):
            found.setdefault(name, []).extend(row["likeness"])
    return found


def shown_by(row, rules):
    """The foods a base row shows."""
    return {i for group in row["shows"] for i in expand(group, rules)}


def main_toppings(ids, rules):
    """The toppings of rank main that draw any of the foods."""
    return sorted(topping for topping, row in rules["toppings"].items() if row["rank"] == "main" and ids & members(row))


def true_bases(dish, rules):
    """The base rows that take the dish's format and show only food the dish has."""
    return [row for row in rules["bases"] if dish["format"] in row["formats"]
            and holds(dish, row["shows"], rules) and meets(dish, row.get("when", {}), rules, row["vessel"])]


def fallback(dish, rules):
    vessel, fill = rules["fallbacks"].get(dish["format"], rules["noDish"]).split(".")
    return {"vessel": vessel, "fill": fill, "shows": []}


def base_of(dish, rules):
    """The first true base, else the format's empty vessel."""
    return next(iter(true_bases(dish, rules)), fallback(dish, rules))


def case_of(ingredient, dish, rules):
    """The first case of the ingredient that the dish meets, or None."""
    return next((case for case in rules["cases"].get(ingredient, []) if meets(dish, case["when"], rules)), None)


def drawing_of(ingredient, dish, rules):
    """(topping, rank) for one ingredient of the dish, or None when nothing draws it.
    A case with no topping says the food is there but not in sight."""
    if case := case_of(ingredient, dish, rules):
        return (case["topping"], case["rank"]) if "topping" in case else None
    return next(((topping, row["rank"]) for topping, row in rules["toppings"].items() if ingredient in members(row)), None)


def words(text):
    """The words of a name in the singular: "Tacos" and "potatoes" give taco and potato."""
    return {re.sub(r"(?<=o)es$|s+$", "", re.sub(r"ies$", "y", word)) for word in re.findall(r"\w+", text.lower())}


def candidates(dish, rules):
    """(ingredient, topping, rank) for each ingredient a topping may draw, in the order the dish lists them."""
    allowed = rules["courseToppings"].get(dish["course"])
    title = words(dish["name"]) - set(rules["notNames"])
    for ingredient in firm(dish):
        drawing = drawing_of(ingredient, dish, rules)
        if drawing is None or (allowed is not None and drawing[0] not in allowed):
            continue
        topping, rank = drawing
        named = title & (words(ingredient.replace("_", " ")) | words(topping.replace("_", " ")))
        yield ingredient, topping, "named" if named else rank


def draw(dish, data):
    """The dish's map: its base, then the food its base does not show, by rank."""
    rules = data["rules"]
    base = base_of(dish, rules)
    drawn = set() if base.get("tints") else shown_by(base, rules)
    ranked = sorted((RANKS.index(rank), at, topping)
                    for at, (ingredient, topping, rank) in enumerate(candidates(dish, rules)) if ingredient not in drawn)
    toppings, garnishes = [], 0
    for rank, _, topping in ranked:
        garnish = RANKS[rank] in ("garnish", "filler")
        if topping in toppings or (garnish and garnishes == rules["maxGarnishes"]):
            continue
        toppings.append(topping)
        garnishes += garnish
    slots = len(data["glyphs"]["vessels"][base["vessel"]]["slots"])
    return {"vessel": base["vessel"], "fill": base["fill"], "toppings": toppings[:slots], "placemat": dish["cuisines"][0]}


def shows_food(dish, art, rules):
    """Whether the vessel itself shows food, before any topping."""
    return any(row["shows"] for row in true_bases(dish, rules) if fill_id(row) == fill_id(art))


def each(drawn, data):
    return ((dish, drawn[dish["id"]]) for dish in data["catalogue"]["dishes"])


def bare(drawn, data):
    """Bare: every dish shows some food. A sauce alone on an empty vessel is not food."""
    rows = data["rules"]["toppings"]
    return [f"dish {dish['id']}: bare, {fill_id(art)} with {'only ' + ', '.join(art['toppings']) if art['toppings'] else 'no food'}; "
            "give one of its ingredients a topping or a base"
            for dish, art in each(drawn, data)
            if all(rows[t].get("sauce") for t in art["toppings"]) and not shows_food(dish, art, data["rules"])]


def base(drawn, data):
    """Base: the vessel shows only food the dish has, and a row does not hide a dish's main food in a fixed drawing."""
    rules = data["rules"]
    return [f"dish {dish['id']}: base {fill_id(art)} shows food the dish lacks"
            for dish, art in each(drawn, data)
            if fill_id(art) not in {fill_id(row) for row in true_bases(dish, rules)} | {fill_id(fallback(dish, rules))}
            ] + [f"{WHERE}: base row {at} ({fill_id(row)}) shows {' or '.join(mains)} among other foods, which one drawing cannot; move the group to when.holds"
                 for at, row in enumerate(rules["bases"]) if not row.get("tints") for group in row["shows"]
                 if (mains := main_toppings(foods := expand(group, rules), rules)) and foods - members(rules["toppings"][mains[0]])]


def trace(drawn, data):
    """Trace: every topping draws an ingredient the dish always has."""
    problems = []
    for dish, art in each(drawn, data):
        sources = {drawing[0] for i in firm(dish) if (drawing := drawing_of(i, dish, data["rules"]))}
        problems += [f"dish {dish['id']}: topping '{t}' draws none of its ingredients" for t in art["toppings"] if t not in sources]
    return problems


def common_classes(ids, vocabulary):
    """The classes every ingredient of the list carries: what a drawing of any of them may claim to show."""
    carried = [vocabulary[i] for i in ids]
    return set.intersection(*carried) if carried else set()


def depicted(data):
    """(part, the classes the data says it depicts, the classes its foods prove, its likenesses' classes)."""
    rules = data["rules"]
    vocabulary = {i["id"]: set(i["classes"]) for i in data["catalogue"]["vocabulary"]["ingredients"]}
    fills = {fill: [] for fill in [*rules["fallbacks"].values(), *rules["fillClasses"]]}
    for row in rules["bases"]:
        fills.setdefault(fill_id(row), []).append(row)
    cased = {}
    for ingredient, cases in rules["cases"].items():
        for case in cases:
            if "topping" in case:
                cased.setdefault(case["topping"], set()).add(ingredient)
    for fill, rows in fills.items():
        near = {i for row in rows for i in row.get("likeness", [])}
        drawn = [row for row in rows if not row["shows"] or shown_by(row, rules) - near] or rows
        proofs = [set().union(*(common_classes(foods - near or foods, vocabulary) for group in row["shows"] if (foods := expand(group, rules))))
                  for row in drawn]
        yield f"fill '{fill}'", rules["fillClasses"].get(fill), set.intersection(*proofs) if proofs else set(), {i: vocabulary[i] for i in near}
    for topping, row in rules["toppings"].items():
        proof = common_classes(set(row["draws"]) | cased.get(topping, set()), vocabulary)
        yield f"topping '{topping}'", row["depicts"], proof, {i: vocabulary[i] for i in row["likeness"]}


def classes(drawn, data):
    """Class: art never shows an allergen or diet class the dish's claims exclude, and no
    glyph stands for a food that lacks a class the glyph depicts."""
    rules, vocabulary = data["rules"], data["catalogue"]["vocabulary"]
    problems = []
    for what, declared, proof, near in depicted(data):
        if declared is None or set(declared) != proof:
            problems.append(f"{WHERE}: {what} says it depicts {declared}, but the foods it draws share {sorted(proof)}")
        problems += [f"{WHERE}: {what} may not stand for '{food}', which is not {', '.join(sorted(proof - carried))}"
                     for food, carried in near.items() if proof - carried]
    excludes = {r["id"]: set(r["excludes"]) for r in vocabulary["restrictions"]}
    for dish, art in each(drawn, data):
        parts = {fill_id(art): rules["fillClasses"].get(fill_id(art), [])}
        parts |= {t: rules["toppings"][t]["depicts"] for t in art["toppings"]}
        for part, depicts in parts.items():
            problems += [f"dish {dish['id']}: shows '{part}' ({', '.join(clash)}), but the dish claims {claim}"
                         for claim in dish["claims"] if (clash := sorted(set(depicts) & excludes[claim]))]
    return problems


def coverage(drawn, data):
    """Coverage: the data says, for every ingredient a dish uses, what draws it or that nothing does."""
    rules = data["rules"]
    placed = {i for i, cases in rules["cases"].items() if any("topping" in case for case in cases)}
    placed = placed.union(*(members(row) for row in rules["toppings"].values()), *(shown_by(row, rules) for row in rules["bases"]))
    listed = set(rules["undrawn"]) | set(rules["unseen"])
    used = {i for dish in data["catalogue"]["dishes"] for i in dish["ingredients"]}
    problems = [f"{WHERE}: ingredient '{i}' is in no row; give it a topping or a base, or list it in undrawn or unseen"
                for i in sorted(used - placed - listed)]
    problems += [f"{WHERE}: ingredient '{i}' has a row, so take it out of undrawn and unseen" for i in sorted(placed & listed)]
    problems += [f"{WHERE}: ingredient '{i}' is in both undrawn and unseen" for i in sorted(set(rules["undrawn"]) & set(rules["unseen"]))]
    return problems


def dead(drawn, data):
    """Dead data: every name in the data exists, and something uses every base row, case, set, fill and topping."""
    rules, glyphs, vocabulary = data["rules"], data["glyphs"], data["catalogue"]["vocabulary"]
    fills = {f"{vessel}.{fill}" for vessel, spec in glyphs["vessels"].items() for fill in spec["fills"]}
    lists = [group for row in rules["bases"] for group in row["shows"]]
    cases = [(ingredient, case) for ingredient, rows in rules["cases"].items() for case in rows]
    conditions = [row["when"] for row in [*rules["bases"], *(case for _, case in cases)] if "when" in row]
    lists += [group for when in conditions for group in [*when.get("holds", []), when.get("lacks", [])]]
    named = [i for row in rules["toppings"].values() for i in [*row["draws"], *row["likeness"]]]
    known = {
        "ingredient": ({i["id"] for i in vocabulary["ingredients"]},
                       [*named, *rules["cases"], *rules["undrawn"], *rules["unseen"], *(i for ids in rules["sets"].values() for i in ids),
                        *(i for ids in lists for i in ids if not i.startswith("@"))]),
        "set": (set(rules["sets"]), [i[1:] for ids in lists for i in ids if i.startswith("@")]),
        "format": (set(vocabulary["formats"]), [*rules["fallbacks"], *(f for row in [*rules["bases"], *conditions] for f in row.get("formats", []))]),
        "course": (set(vocabulary["courses"]), [*rules["courseToppings"], *(c for when in conditions for c in when.get("courses", []))]),
        "protein": (set(vocabulary["proteins"]), [when[key] for when in conditions for key in ("firstProtein", "protein") if key in when]),
        "fill": (fills, [rules["noDish"], *rules["fallbacks"].values(), *rules["fillClasses"], *map(fill_id, rules["bases"])]),
        "topping": (set(glyphs["toppings"]), rules["toppings"]),
        "topping row": (set(rules["toppings"]), [*(t for row in rules["courseToppings"].values() for t in row),
                                                 *(case["topping"] for _, case in cases if "topping" in case)]),
        "vessel": (set(glyphs["vessels"]), rules["nameWords"].values()),
        "condition": (CONDITIONS, [name for when in conditions for name in when]),
        "rank": (set(RANKS[1:]), [row["rank"] for row in [*rules["toppings"].values(), *(case for _, case in cases if "rank" in case)]]),
    }
    problems = [f"{WHERE}: unknown {kind} '{name}'" for kind, (names, uses) in known.items() for name in sorted(set(uses) - names)]
    problems += [f"{WHERE}: ingredient '{i}' has two topping rows" for i in sorted({i for i in named if named.count(i) > 1})]
    problems += [f"{WHERE}: base row {at} ({fill_id(row)}) has likeness '{i}', which it does not show" for at, row in enumerate(rules["bases"])
                 for i in row.get("likeness", []) if i not in shown_by(row, rules)]
    problems += [f"{WHERE}: case '{case['name']}' ({ingredient}) needs both a topping and a rank, or neither"
                 for ingredient, case in cases if ("topping" in case) != ("rank" in case)]
    restrictions = {r["id"] for r in vocabulary["restrictions"]}
    problems += [f"dish {dish['id']}: unknown claim '{claim}'"
                 for dish in data["catalogue"]["dishes"] for claim in dish["claims"] if claim not in restrictions]
    if not drawn:
        return problems
    shown_fills = {fill_id(art) for art in drawn.values()} | {rules["noDish"]}
    shown_toppings = {t for art in drawn.values() for t in art["toppings"]}
    problems += [f"design/glyphs/build.mjs: no dish shows fill '{fill}'; remove it or give it a base row" for fill in sorted(fills - shown_fills)]
    problems += [f"design/glyphs/build.mjs: no dish shows topping '{t}'; remove it or give it a row" for t in sorted(set(glyphs["toppings"]) - shown_toppings)]
    chosen = [base_of(dish, rules) for dish in data["catalogue"]["dishes"]]
    problems += [f"{WHERE}: base row {at} ({fill_id(row)}) draws no dish; remove it or move it up"
                 for at, row in enumerate(rules["bases"]) if not any(row is pick for pick in chosen)]
    problems += [f"{WHERE}: case '{case['name']}' ({ingredient}) draws no dish; remove it or move it up" for ingredient, case in cases
                 if not any(case is case_of(ingredient, dish, rules) for dish in data["catalogue"]["dishes"] if ingredient in firm(dish))]
    problems += [f"{WHERE}: no row uses set '{name}'; remove it" for name in sorted(set(rules["sets"]) - set(known["set"][1]))]
    return problems


def placeholder(drawn, data):
    """Placeholder: the empty plate means "no dish yet", so no dish may look like it."""
    rules = data["rules"]
    problems = [f"dish {dish['id']}: its art is the empty plate, which means no dish"
                for dish, art in each(drawn, data) if fill_id(art) == rules["noDish"] and not art["toppings"]]
    if any(fill_id(row) == rules["noDish"] for row in rules["bases"]):
        problems.append(f"{WHERE}: a base row says the empty plate {rules['noDish']} shows food")
    return problems


CHECKS = {"Bare": bare, "Base": base, "Trace": trace, "Class": classes, "Coverage": coverage, "Dead data": dead, "Placeholder": placeholder}


def shape(drawn, data):
    """The placemats, which the glyph set's own schema lists."""
    placemats = data["schema"]["properties"]["placemat"]["enum"]
    return [f"dish {dish['id']}: no placemat '{art['placemat']}'; add the cuisine to design/tokens.json placemat"
            for dish, art in each(drawn, data) if art["placemat"] not in placemats]


def build(data):
    """(the map document, problems). The document is only written when problems is empty."""
    found = dead({}, data)
    if found:
        return {}, found
    dishes = sorted(data["catalogue"]["dishes"], key=lambda d: d["id"])
    drawn = {dish["id"]: draw(dish, data) for dish in dishes}
    found = shape(drawn, data) + [problem for check in CHECKS.values() for problem in check(drawn, data)]
    firsts = [next((d for d in dishes if d["format"] == fmt), None) for fmt in data["catalogue"]["vocabulary"]["formats"]]
    doc = {
        "_rule": f"GENERATED by scripts/gen_dish_art.py. Do not edit; run: {COMMAND}",
        "dishes": drawn,
        "formatSamples": [{"dish": d["id"], "format": d["format"], "name": d["name"]} for d in firsts if d],
    }
    return doc, found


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
