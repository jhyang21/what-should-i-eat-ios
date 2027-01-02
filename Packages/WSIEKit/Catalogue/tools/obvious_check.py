#!/usr/bin/env python3
"""A second guard on the catalogue's obvious facts, apart from tools/dish_check.py.

dish_check.py derives every claim from ingredient records and lints names through the vocabulary files. This
script shares none of that: it reads only each dish's own name, aliases, proteins and claims, against the short word
lists below, so a fault in a record, a derivation or a vocabulary file cannot hide a dish that says one thing and
claims the other. It fails when:

- a protein, or a word in the name or an alias, is meat, poultry, fish or shellfish and the dish claims vegetarian
  or vegan;
- a protein or a name or alias word names cheese, egg, tofu, sesame, peanut, fish or shellfish and the dish claims
  the matching free-from preset (or vegan, for cheese and egg).

Words match whole, after the custom-entry fold of docs/engine-spec.md ("Jamón" is "jamon"); a plural matches its
singular ("sausages", "anchovies"); a word that starts with "cheese" counts as cheese ("cheesecake") and one that
ends in "fish" as fish ("catfish"). The lists hold the Spanish words the catalogue's names use (pollo, camarones, queso).

The self-test also checks the fold against Tests/Fixtures/entry-fold-cases.json, the cases every implementation of
the fold shares; that file is test data, and the only file outside the dishes this script reads. It shares
only the JSON reader (scripts/strict_json.py) with dish_check.py: that decides nothing about a dish.

The word lists are this script's own on purpose (owner direction 2026-12-11: obvious facts held by lint); owner:
catalogue. A word that is wrong for one dish goes in EXCEPTIONS with its reason; an exception no dish needs fails.

Usage: obvious_check.py [dish files or folders]   (default: dishes/)
       obvious_check.py --self-test
"""
import json
import os
import re
import sys
import tempfile
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "..", "..", "scripts"))
import strict_json  # noqa: E402

DISHES = os.path.join(HERE, "..", "dishes")
FOLD_CASES = os.path.join(HERE, "..", "..", "Tests", "Fixtures", "entry-fold-cases.json")

MEAT = {"meat", "beef", "steak", "brisket", "veal", "pork", "bacon", "ham", "sausage", "chorizo", "pepperoni",
        "prosciutto", "pancetta", "carnitas", "lamb", "mutton", "goat", "chicken", "duck", "turkey", "meatball",
        "oxtail", "tripe", "liver", "pollo", "carne", "cerdo", "jamon", "lechon", "chicharron"}
FISH = {"fish", "salmon", "tuna", "cod", "anchovy", "eel", "pescado"}
SHELLFISH = {"shrimp", "prawn", "crab", "lobster", "crawfish", "shellfish", "clam", "mussel", "oyster", "scallop",
             "squid", "calamari", "octopus", "camaron", "camarones"}
FLESH_WORDS = MEAT | FISH | SHELLFISH
# word or protein -> the presets the dish cannot claim
ALLERGEN_WORDS = {"cheese": ("dairy_free", "vegan"), "queso": ("dairy_free", "vegan"), "egg": ("egg_free", "vegan"),
                  "huevo": ("egg_free", "vegan"), "tofu": ("soy_free",), "sesame": ("sesame_free",),
                  "peanut": ("nut_free",), **{w: ("fish_free",) for w in FISH},
                  **{w: ("shellfish_free",) for w in SHELLFISH}}
FLESH_PROTEINS = {"beef", "pork", "chicken", "duck", "turkey", "lamb", "goat", "other_meat", "fish", "shellfish"}
PROTEIN_ALLERGENS = {"egg": ("egg_free", "vegan"), "tofu": ("soy_free",), "cheese": ("dairy_free", "vegan"),
                     "fish": ("fish_free",), "shellfish": ("shellfish_free",)}
VEG = ("vegetarian", "vegan")
# (dish id, list word) -> why the word does not mean what the lists say in that dish. Key on the list word ("sausage"
# for "sausages"). An exception that stops a real error from no dish fails the run.
EXCEPTIONS = {}


def words(text):
    """The a-z runs of text after the custom-entry fold's letter steps (docs/engine-spec.md "Custom free-text
    entries", step 1): full case folding, NFKD, full case folding again, drop Mn and Cf. The fold is closed, so
    "\U0001d40fork" (bold P) is "pork" and "chick\u00aden" (soft hyphen) is "chicken"."""
    text = unicodedata.normalize("NFKD", text.casefold()).casefold()
    return re.findall(r"[a-z]+", "".join(c for c in text if unicodedata.category(c) not in ("Mn", "Cf")))


def list_word(w):
    """The list word w stands for, or None: w itself, its singular, cheese* as cheese, *fish as fish."""
    known = FLESH_WORDS | set(ALLERGEN_WORDS)
    single = w[:-3] + "y" if w.endswith("ies") else w[:-1] if w.endswith("s") and not w.endswith("ss") else w
    for x in (w, single):
        if x in known:
            return x
    if w.startswith("cheese"):
        return "cheese"
    if w.endswith("fish"):
        return "fish"
    return None


def word_bans(w):
    return [("flesh-word", p) for p in VEG if w in FLESH_WORDS] + [("allergen-word", p) for p in ALLERGEN_WORDS.get(w, ())]


def protein_bans(pr):
    return ([("flesh-protein", p) for p in VEG if pr in FLESH_PROTEINS]
            + [("allergen-protein", p) for p in PROTEIN_ALLERGENS.get(pr, ())])


def dish_errors(d, exceptions):
    """[(rule, preset, message)] for one dish, and the set of exception keys that stopped an error."""
    out, used = [], set()
    claims = set(d.get("claims", []))
    said = {list_word(w) for t in [d.get("name", "")] + list(d.get("aliases", [])) for w in words(t)} - {None}
    for w in sorted(said):
        hits = [(rule, p) for rule, p in word_bans(w) if p in claims]
        if hits and (d.get("id"), w) in exceptions:
            used.add((d.get("id"), w))
            continue
        out += [(rule, p, f"name or alias says {w!r} but the dish claims {p}") for rule, p in hits]
    out += [(rule, p, f"protein {pr} but the dish claims {p}")
            for pr in d.get("proteins", []) for rule, p in protein_bans(pr) if p in claims]
    return out, used


def dish_files(paths):
    for p in paths:
        if os.path.isdir(p):
            for f in sorted(os.listdir(p)):
                if f.endswith(".json") and not f.startswith("_") and not f.endswith(".missing.json"):
                    yield os.path.join(p, f)
        else:
            yield p


def run(paths, emit=print, exceptions=None):
    exceptions = EXCEPTIONS if exceptions is None else exceptions
    errors, dishes, used = 0, 0, set()
    for path in dish_files(paths):
        doc = strict_json.read(path)
        for d in doc.get("dishes", []):
            dishes += 1
            errs, dish_used = dish_errors(d, exceptions)
            used |= dish_used
            for rule, _, msg in errs:
                emit(f"{path}: {d.get('id')}: {rule}: {msg}")
                errors += 1
    for dish, w in sorted(set(exceptions) - used):
        emit(f"obvious_check.py: {dish}: exception: {w!r} stops no error in that dish; drop it")
        errors += 1
    emit(f"obvious check: {dishes} dishes, {errors} errors")
    return errors


def self_test():
    base = {"id": "t", "name": "Bean bowl", "aliases": [], "proteins": ["legumes"], "claims": []}
    bad = [  # (change, the exact (rule, preset) pairs it must raise)
        ({"name": "Chicken bowl", "claims": ["vegetarian"]}, {("flesh-word", "vegetarian")}),
        ({"name": "Chicken bowl", "claims": ["vegan"]}, {("flesh-word", "vegan")}),
        ({"name": "Chicken-fried rice", "claims": ["vegetarian"]}, {("flesh-word", "vegetarian")}),
        ({"aliases": ["two sausages"], "claims": ["vegetarian"]}, {("flesh-word", "vegetarian")}),
        ({"name": "Jamón bowl", "claims": ["vegetarian"]}, {("flesh-word", "vegetarian")}),
        ({"name": "Catfish bowl", "claims": ["vegetarian", "fish_free"]},
         {("flesh-word", "vegetarian"), ("allergen-word", "fish_free")}),
        ({"name": "Cheese bowl", "claims": ["vegan"]}, {("allergen-word", "vegan")}),
        ({"name": "Cheesecake", "claims": ["dairy_free"]}, {("allergen-word", "dairy_free")}),
        ({"name": "Eggs benedict", "claims": ["egg_free"]}, {("allergen-word", "egg_free")}),
        ({"name": "Clam soup", "claims": ["shellfish_free"]}, {("allergen-word", "shellfish_free")}),
        ({"name": "Cod cakes", "claims": ["fish_free"]}, {("allergen-word", "fish_free")}),
        ({"name": "Sesame noodles", "claims": ["sesame_free"]}, {("allergen-word", "sesame_free")}),
        ({"name": "Peanut noodles", "claims": ["nut_free"]}, {("allergen-word", "nut_free")}),
        ({"name": "Tofu bowl", "claims": ["soy_free"]}, {("allergen-word", "soy_free")}),
        ({"proteins": ["pork"], "claims": ["vegetarian"]}, {("flesh-protein", "vegetarian")}),
        ({"proteins": ["shellfish"], "claims": ["vegan", "shellfish_free"]},
         {("flesh-protein", "vegan"), ("allergen-protein", "shellfish_free")}),
        ({"proteins": ["egg"], "claims": ["egg_free"]}, {("allergen-protein", "egg_free")}),
        ({"proteins": ["tofu"], "claims": ["soy_free"]}, {("allergen-protein", "soy_free")}),
        ({"proteins": ["cheese"], "claims": ["dairy_free"]}, {("allergen-protein", "dairy_free")}),
        ({"proteins": ["fish"], "claims": ["fish_free"]}, {("allergen-protein", "fish_free")}),
    ]
    every = ["vegetarian", "vegan", "dairy_free", "egg_free", "soy_free", "fish_free", "shellfish_free",
             "sesame_free", "nut_free"]
    good = [{}, {"name": "Eggplant bowl"}, {"name": "Fisherman's bean bowl"}, {"name": "Crème bowl"},
            {"name": "Hummus and asparagus"}, {"name": "Swiss chard"}]
    failures = []
    for change in good:
        got = dish_errors(dict(base, claims=every, **change), {})[0]
        if got:
            failures.append(f"good {change}: {got}")
    for change, want in bad:
        got = {(r, p) for r, p, _ in dish_errors(dict(base, **change), {})[0]}
        if got != want:
            failures.append(f"{change}: want {sorted(want)}, got {sorted(got)}")
    ex = {("t", "chicken"): "test"}
    for claims, want_used in ((["vegetarian"], ex.keys()), ([], set())):  # used only when it stops an error
        errs, used = dish_errors(dict(base, name="Chicken bowl", claims=claims), ex)
        if errs or used != set(want_used):
            failures.append(f"exception, claims {claims}: got {errs}, used {used}")
    with tempfile.TemporaryDirectory() as tmp:  # run: an error per bad dish, and an exception that stops none
        with open(os.path.join(tmp, "x.json"), "w", encoding="utf-8") as f:
            json.dump({"dishes": [dict(base, id="a", name="Tofu bowl", claims=["soy_free"]), base]}, f)
        lines = []
        run([tmp], emit=lines.append, exceptions=ex)
        if (lines[-1] != "obvious check: 2 dishes, 2 errors" or not any(": a: allergen-word:" in x for x in lines)
                or not any(": t: exception:" in x for x in lines)):
            failures.append(f"run: got {lines}")
    folds = strict_json.read(FOLD_CASES)["cases"]
    if len(folds) <= 20:  # the floor EntryFoldTests holds, so a cut file fails
        failures.append(f"entry-fold-cases.json: {len(folds)} cases, want more than 20")
    for c in folds:
        if words(c["typed"]) != re.findall(r"[a-z]+", c["folded"]):
            failures.append(f"words({c['typed']!r}): {words(c['typed'])}, want the a-z runs of {c['folded']!r}")
    print("\n".join(failures) if failures else
          f"obvious_check self-test: PASS ({len(bad)} bad, {len(good)} good, {len(folds)} fold cases)")
    return 1 if failures else 0


def main(argv):
    sys.stdout.reconfigure(encoding="utf-8")
    if "--self-test" in argv:
        return self_test()
    return 1 if run(argv or [DISHES]) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
