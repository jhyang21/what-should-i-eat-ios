"""Dish file checker: a stand-in for the Swift catalogue-lint, and later its test oracle.

Usage:
    python -I dish_check.py <file-or-dir>...            check dish files; exit 1 on any error
    python -I dish_check.py --ship <file-or-dir>...     also fail dishes not yet approved
    python -I dish_check.py --coverage <dir>            also print the spec's coverage tests and catalogue warnings
    python -I dish_check.py --self-test                 run the fixture tests

Reads the vocabulary from the Catalogue folder above this file. Standard library only.
Each error prints as one line: file: dish id: rule id: message. Warnings start with "warning".
Rules follow docs/engine-spec.md section 1 and Catalogue/README.md; dishes.README.md explains them to authors.

Allergen model: mayContain (the recipe varies; an ingredient's own mayContain folds in) fails every preset that
excludes the class; crossContact (shared fryer, grill, wok) fails only allergy presets. Claims must equal exactly
the presets the dish passes.
"""
import copy
import json
import os
import re
import sys
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
CAT = os.path.dirname(HERE)


def load(name):
    with open(os.path.join(CAT, name), encoding="utf-8") as f:
        return json.load(f)


E = load("enums.json")
INGS = {i["id"]: i for i in load("ingredients.json")["ingredients"]}
RULES = load("hidden-ingredients.json")["rules"]
SENTINELS = load("sentinels.json")["sentinels"]
QUESTIONS = load("questions.json")["questions"]

CLASSES = [c["id"] for c in E["allergenClasses"]]
CUISINES = {c["id"]: c for c in E["cuisines"]}
PRESETS = {r["id"]: r for r in E["restrictions"]}
ATTRS = {a["id"]: a for a in E["attributes"]}
SLOTS = E["slots"]
MAYC = E["cuisineMayContain"]
ADAPT_CLASSES = {c for p in PRESETS.values() if p["adaptableAllowed"] and not p["allergy"] for c in p["excludes"]}

KEYS = {"id", "name", "aliases", "cuisines", "course", "format", "slots", "attr", "textures", "proteins", "seasons",
        "popularity", "availability", "ingredients", "mayContain", "crossContact", "adaptable", "absentChecked", "claims", "search",
        "imageKey", "blurb", "review"}
OPTIONAL = {"seasons"}
SLUG = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")
DATE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
SLOT_MIN = 0.5  # a dish counts for a slot at this weight or more
IMPLIES = {"pork": "meat", "beef": "meat", "nonkosher_fish": "fish", "animal_rennet": "dairy"}  # as in ingredients.json
RANK = {"contains": 4, "mayContain": 3, "adaptable": 2, "crossContact": 1, "absent": 0, "unknown": 0}

# ---------------------------------------------------------------- name matcher (README "The name matcher")


def fold(x):
    x = x.replace("’", "'").replace("‘", "'")
    x = unicodedata.normalize("NFKD", x)
    return "".join(c for c in x if not unicodedata.combining(c)).lower()


def norm(x):
    return re.sub(r"\s+", " ", re.sub(r"[^a-z0-9']+", " ", fold(x))).strip()


def forms(w):
    f = {w, w + "s", w + "es", w + "ed", w + "d"}
    if w.endswith("y"):
        f |= {w[:-1] + "ies", w[:-1] + "ied"}
    return sorted(f, key=len, reverse=True)


def spans(text, phrase):
    pat = r"(?<![a-z0-9'])(?:" + "|".join(map(re.escape, forms(phrase))) + r")(?![a-z0-9'])"
    return [(m.start(), m.end()) for m in re.finditer(pat, text)]


def hits(text, word, exceptions=()):
    t = norm(text)
    ex = [sp for e in exceptions for sp in spans(t, e)]
    return any(not any(x <= a and b <= y for x, y in ex) for a, b in spans(t, word))

# ---------------------------------------------------------------- derived statuses


def classes_of(ids):
    out = set()
    for i in ids:
        if i in INGS:
            out |= set(INGS[i]["classes"])
    return out


def may_of(ids):
    """Ingredient-level mayContain: classes some kitchens' version of the ingredient carries (stocks, pie crust)."""
    out = set()
    for i in ids:
        if i in INGS:
            out |= set(INGS[i].get("mayContain", []))
    return out


def statuses(d, approved):
    """Status per class: contains > mayContain > adaptable > crossContact > absent (approved only) > unknown.
    An ingredient's own mayContain counts as the dish's mayContain, or as adaptable when the ingredient is removable."""
    ings = [i for i in d.get("ingredients", []) if isinstance(i, str)]
    removable = {a.get("remove") for a in d.get("adaptable", []) if isinstance(a, dict)}
    fixed = [i for i in ings if i not in removable]
    held = [i for i in ings if i in removable]
    contains = classes_of(fixed)
    adapt = classes_of(held) | may_of(held)
    may = set(d.get("mayContain", [])) | may_of(fixed)
    for c in d.get("cuisines", []):
        may |= set(MAYC.get(c, []))
    cross = set(d.get("crossContact", []))
    st = {}
    for c in CLASSES:
        if c in contains:
            st[c] = "contains"
        elif c in may:
            st[c] = "mayContain"
        elif c in adapt:
            st[c] = "adaptable"
        elif c in cross:
            st[c] = "crossContact"
        else:
            st[c] = "absent" if approved else "unknown"
    return st


def ok_statuses(preset, opt_in=False):
    """Statuses a preset accepts. crossContact (shared fryer, grill, wok) fails only allergy presets; the app shows
    enums.json crossContactNotice for it. adaptable needs the user's opt-in and never helps an allergy."""
    ok = {"absent"}
    if not preset["allergy"]:
        ok.add("crossContact")
        if opt_in and preset["adaptableAllowed"]:
            ok.add("adaptable")
    return ok


def passes(preset, st, opt_in=False):
    ok = ok_statuses(preset, opt_in)
    if any(st[c] not in ok for c in preset["excludes"]):
        return False
    return not any(st[a] not in ok and st[b] not in ok for a, b in preset.get("excludesTogether", []))


def eligible(d, preset_id, opt_in=False):
    """Pass as if approved: the state the dish will be in once an allergen reviewer signs it off."""
    return passes(PRESETS[preset_id], statuses(d, True), opt_in)

# ---------------------------------------------------------------- per-dish checks


FROZEN_WORDS = ["ice cream", "gelato", "sorbet", "sherbet", "shave ice", "shaved ice", "halo halo", "bingsu", "kakigori",
                "paleta", "popsicle", "granita", "frozen", "affogato", "mochi ice cream", "raspado", "slushie", "frappe"]
FROZEN_INGS = {"ice_cream", "sorbet", "gelato", "fruit_ice", "shaved_ice", "shaved_snow"}
HOT_WITH_ICE_CREAM = ["bananas foster", "a la mode", "cherries jubilee"]  # hot dessert served over ice cream
COLD_WORDS = ["cold", "chilled", "iced", "gazpacho", "naengmyeon", "salmorejo", "vichyssoise"]
COPY_BANNED = ["safe", "certified", "free of", "halal", "kosher"]
DIET_WORDS = [("vegan", "vegan"), ("plant based", "vegan"), ("vegetarian", "vegetarian"), ("veggie", "vegetarian"),
              ("gluten free", "gluten_free"), ("dairy free", "dairy_free"), ("egg free", "egg_free"),
              ("nut free", "nut_free"), ("soy free", "soy_free")]
PROTEIN_CLASS = {"beef": "beef", "pork": "pork", "chicken": "poultry", "duck": "poultry", "turkey": "poultry",
                 "lamb": "meat", "goat": "meat", "fish": "fish", "shellfish": "shellfish", "egg": "egg",
                 "cheese": "dairy", "tofu": "soy"}


def is_num(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool)


def is_int(x):
    return isinstance(x, int) and not isinstance(x, bool)


def str_list(x):
    return isinstance(x, list) and all(isinstance(v, str) for v in x)


def check_dish(d, cuisine, ship, err):
    if not isinstance(d, dict):
        return err("schema", "dish is not an object")
    missing = KEYS - OPTIONAL - set(d)
    extra = set(d) - KEYS
    if missing:
        err("schema", "missing fields: " + ", ".join(sorted(missing)))
    if extra:
        err("schema", "unknown fields (diet facts come from ingredients only): " + ", ".join(sorted(extra)))
    did = d.get("id")
    name = d.get("name") if isinstance(d.get("name"), str) else ""
    if not isinstance(did, str) or not SLUG.match(did):
        err("id-slug", f"id {did!r} must match ^[a-z0-9-]+$")
    if d.get("imageKey") != f"dish/{did}":
        err("image-key", f"imageKey must be 'dish/{did}'")
    if not name.strip():
        err("schema", "name must be non-empty text")
    if not str_list(d.get("aliases", [])):
        err("schema", "aliases must be a list of text")
    cu = d.get("cuisines")
    cu_list = cu if str_list(cu) else []
    if not str_list(cu) or not 1 <= len(cu) <= 2 or len(set(cu)) != len(cu):
        err("cuisines", "cuisines must list 1 or 2 different cuisine ids")
    else:
        for c in cu:
            if c not in CUISINES:
                err("enum", f"unknown cuisine {c!r}")
        if cu[0] != cuisine:
            err("cuisines", f"first cuisine must be the file's cuisine {cuisine!r}")
    if d.get("course") not in E["courses"]:
        err("enum", f"course {d.get('course')!r} is not one of {E['courses']}")
    if d.get("format") not in E["formats"]:
        err("enum", f"format {d.get('format')!r} is not one of {E['formats']}")
    if (d.get("course") == "drink") != (d.get("format") == "drink"):
        err("drink", "course drink and format drink go together: a drink has both, a food has neither")
    sl = d.get("slots")
    if not isinstance(sl, dict) or not sl:
        err("slots", "slots must be an object")
    else:
        for k, v in sl.items():
            if k not in SLOTS:
                err("enum", f"unknown slot {k!r}")
            if not is_num(v) or not 0 <= v <= 1:
                err("slots", f"slot {k} weight must be 0 to 1")
        if not any(is_num(v) and v >= SLOT_MIN for v in sl.values()):
            err("slots", "at least one slot needs weight 0.5 or more")
    at = d.get("attr")
    if not isinstance(at, dict):
        err("attr", "attr must be an object")
    else:
        for k in ATTRS:
            if k not in at:
                err("attr", f"attr {k} missing")
        for k, v in at.items():
            if k not in ATTRS:
                err("attr", f"unknown attr {k!r}")
            elif not is_int(v) or not ATTRS[k]["min"] <= v <= ATTRS[k]["max"]:
                err("attr", f"attr {k} must be a whole number {ATTRS[k]['min']} to {ATTRS[k]['max']}")
    for f, enum in (("textures", E["textures"]), ("proteins", E["proteins"])):
        v = d.get(f)
        if not str_list(v) or not v or len(set(v)) != len(v):
            err(f, f"{f} must be a non-empty list without repeats")
        else:
            for x in v:
                if x not in enum:
                    err("enum", f"unknown {f[:-1]} {x!r}")
    se = d.get("seasons", {})
    if not isinstance(se, dict):
        err("seasons", "seasons must be an object")
    else:
        for k, v in se.items():
            if k not in E["seasons"]:
                err("enum", f"unknown season {k!r}")
            if not is_num(v) or not 0.5 <= v <= 1.5:
                err("seasons", f"season {k} multiplier must be 0.5 to 1.5")
    if not is_num(d.get("popularity")) or not 0 <= d.get("popularity") <= 1:
        err("popularity", "popularity must be 0 to 1")
    if not is_int(d.get("availability")) or not 1 <= d.get("availability") <= 5:
        err("availability", "availability must be a whole number 1 to 5")

    # ingredients and allergen fields
    ings = d.get("ingredients")
    if not str_list(ings) or not ings:
        err("ingredients", "ingredients must be a non-empty list of ids")
        ings = [i for i in ings if isinstance(i, str)] if isinstance(ings, list) else []
    if len(set(ings)) != len(ings):
        err("ingredients", "ingredient listed twice")
    for i in ings:
        if i not in INGS:
            err("ingredient-unknown", f"{i!r} is not in ingredients.json; do not invent ids, report it as missing")
    ab = d.get("absentChecked", [])
    if not str_list(ab):
        err("absent-checked", "absentChecked must be a list of ids")
        ab = []
    for i in ab:
        if i not in INGS:
            err("absent-checked", f"{i!r} is not in ingredients.json")
        if i in ings:
            err("absent-checked", f"{i!r} is both listed and marked absent")
    ad = d.get("adaptable", [])
    if not isinstance(ad, list):
        err("adaptable", "adaptable must be a list")
        ad = []
    removed = []
    for a in ad:
        if (not isinstance(a, dict) or set(a) != {"remove", "note"} or not isinstance(a["remove"], str)
                or not isinstance(a["note"], str) or not a["note"].strip()):
            err("adaptable", "each adaptable entry is {remove, note} with a note")
            continue
        r = a["remove"]
        removed.append(r)
        if r not in ings:
            err("adaptable-missing", f"adaptable removes {r!r}, which the dish does not list")
        elif INGS.get(r, {}).get("base"):
            err("adaptable-base", f"{r!r} is a base ingredient (cooked in); a kitchen cannot hold it")
        elif not classes_of([r]) & ADAPT_CLASSES:
            err("adaptable-diet-only", f"removing {r!r} does not help vegetarian or vegan; adaptable never helps an allergy")
    if len(set(removed)) != len(removed):
        err("adaptable", "an ingredient is removed twice")
    # mayContain: some kitchens' recipe has the class. crossContact: shared equipment. Neither repeats a derived class.
    fixed = [i for i in ings if i not in removed]
    derived = {}  # class -> why the dish already has it
    for c in may_of(fixed):
        derived[c] = "an ingredient's own mayContain"
    for c in cu_list:
        for k in MAYC.get(c, []):
            derived[k] = "a cuisine default; the engine adds it"
    for c in classes_of(fixed):
        derived[c] = "already contained by the ingredients"
    allergen = {}
    for f, rule in (("mayContain", "may-contain"), ("crossContact", "cross-contact")):
        v = d.get(f, [])
        if not str_list(v) or len(set(v)) != len(v):
            err(rule, f"{f} must be a list of classes without repeats")
            v = []
        for c in v:
            if c not in CLASSES:
                err("enum", f"unknown class {c!r} in {f}")
            elif c in derived:
                err(rule, f"{c!r} is {derived[c]}")
        allergen[f] = [c for c in v if c in CLASSES]
    mc, cc = allergen["mayContain"], allergen["crossContact"]
    for c in sorted(set(mc) & set(cc)):
        err("cross-contact", f"{c!r} is in both mayContain and crossContact; keep it in mayContain only")
    # statuses read only fields checked above, so a malformed dish reports errors instead of crashing
    clean = {"ingredients": ings, "cuisines": cu_list, "mayContain": mc, "crossContact": cc,
             "adaptable": [{"remove": r} for r in removed]}
    st_full = statuses(clean, True)
    for c in CLASSES:
        need = IMPLIES.get(c)
        if need and RANK[st_full[need]] < RANK[st_full[c]]:
            err("implied-class", f"{c!r} is {st_full[c]} but {need!r} is {st_full[need]}; every {c} is also {need}")
    if removed and all(r in ings for r in removed):
        rest = dict(clean, ingredients=fixed, adaptable=[])
        st = statuses(rest, True)
        veg_only = any(not classes_of([r]) & set(PRESETS["vegetarian"]["excludes"]) for r in removed)
        target = "vegan" if veg_only else "vegetarian"
        if not passes(PRESETS[target], st):
            err("adaptable-pass", f"after removing {', '.join(removed)} the dish still fails {target}")
    cl = d.get("claims", [])
    if not str_list(cl) or len(set(cl)) != len(cl):
        err("claims", "claims must be a list of preset ids without repeats")
        cl = []
    for c in cl:
        if c not in PRESETS:
            err("enum", f"claim {c!r} is not a preset id")
        elif not passes(PRESETS[c], st_full):
            ok = ok_statuses(PRESETS[c])
            bad = [k for k in PRESETS[c]["excludes"] if st_full[k] not in ok]
            bad += ["+".join(p) for p in PRESETS[c].get("excludesTogether", []) if all(st_full[k] not in ok for k in p)]
            err("claims", f"claims {c} but the dish has {', '.join(bad)} ({', '.join(st_full[k] for k in bad if k in st_full)})")
    unclaimed = [p for p in PRESETS if p not in cl and passes(PRESETS[p], st_full)]
    if unclaimed and all(c in PRESETS for c in cl):
        err("claims-unclaimed", "ingredients pass " + ", ".join(unclaimed) + " but claims omit them; claims must "
            "list every preset the ingredients pass (if the typical recipe has more, list it)")

    # text
    aliases = d.get("aliases", []) if isinstance(d.get("aliases", []), list) else []
    texts = [("name", name)] + [("alias", a) for a in aliases if isinstance(a, str)]
    blurb = d.get("blurb", "")
    if not isinstance(blurb, str) or not blurb.strip() or len(blurb) > 80:
        err("blurb", "blurb must be 1 to 80 characters")
        blurb = blurb if isinstance(blurb, str) else ""
    texts.append(("blurb", blurb))
    srch = d.get("search")
    stexts = []
    if not isinstance(srch, dict) or set(srch) != {"term", "alt", "fallback"}:
        err("search", "search must be {term, alt, fallback}")
    else:
        t = srch["term"]
        if not isinstance(t, str) or not t.strip() or len(t.split()) > 4:
            err("search", "search.term must be 1 to 4 words")
        elif norm(t) in {norm(c["label"]) for c in E["cuisines"]} | set(CUISINES) | {"food", "restaurant", "restaurants"}:
            err("search", "search.term must name the dish, not the cuisine")
        if not str_list(srch["alt"]) or any(not a.strip() or len(a.split()) > 4 for a in srch["alt"]):
            err("search", "search.alt must be a list of 1-to-4-word terms")
        if not isinstance(srch["fallback"], str) or not srch["fallback"].strip() or srch["fallback"] != srch["fallback"].lower():
            err("search", "search.fallback must be a lower-case cuisine or category")
        stexts = [x for x in [t, srch["fallback"]] + list(srch["alt"] if str_list(srch["alt"]) else []) if isinstance(x, str)]
    for where, x in texts + [("search", s) for s in stexts]:
        for word in COPY_BANNED:
            if hits(x, word):
                err("copy", f"{where} says {word!r}; never claim safety, certification, halal or kosher")
        if re.search(r"[a-z]-free\b", fold(x)) and where in ("blurb", "search"):
            err("copy", f"{where} says '-free'; diet claims belong in claims, not copy")
    for where, x in texts:
        for word, preset in DIET_WORDS:
            if hits(x, word) and preset not in cl:
                err("diet-word", f"{where} says {word!r} but claims lacks {preset}")

    # sentinels: name, aliases, blurb against classes derived from every listed ingredient
    have = classes_of(ings)
    for s in SENTINELS:
        found = [w for w, x in texts if hits(x, s["word"], s.get("exceptions", []))]
        if found:
            for g in s["require"]:
                if not set(g) & have:
                    err(f"sentinel:{s['word']}", f"{found[0]} says {s['word']!r}; ingredients must give {' or '.join(g)}")

    # hidden-ingredient rules. A group passes when the dish lists one of its ids, or when each id is either in
    # absentChecked or already accounted for: every class it carries (animal_product aside) is in the fixed
    # ingredients or the dish's mayContain. An id with no classes (vegetable_oil) is covered only by listing it or
    # checking it absent. Ingredient-level mayContain folds and cuisine defaults do not count: only the author's own
    # mayContain on this dish accounts for an id, so a stock's fold never excuses leaving out soy sauce.
    names = [x for w, x in texts if w != "blurb"]
    covered = classes_of(fixed) | set(mc)

    def accounted(i):
        k = set(INGS.get(i, {}).get("classes", []))
        k = k - {"animal_product"} or k
        return i in ab or (k and k <= covered)
    for r in RULES:
        m = r["match"]
        if "cuisines" in m and not set(m["cuisines"]) & set(cu_list):
            continue
        if "formats" in m and d.get("format") not in m["formats"]:
            continue
        if "courses" in m and d.get("course") not in m["courses"]:
            continue
        if "ingredientsAny" in m and not set(m["ingredientsAny"]) & set(ings):
            continue
        if "nameKeywords" in m and not any(hits(n, k, m.get("exceptions", [])) for n in names for k in m["nameKeywords"]):
            continue
        for g in r["require"]:
            if set(g) & set(ings) or all(accounted(i) for i in g):
                continue
            open_ids = ", ".join(i for i in g if not accounted(i))
            err(f"hidden:{r['id']}", f"list one of {', '.join(g)}; otherwise put each of {open_ids} in absentChecked or "
                f"carry mayContain for its classes ({r['why']})")

    # proteins agree with ingredients
    pr = d.get("proteins", []) if str_list(d.get("proteins")) else []
    if "none" in pr and len(pr) > 1:
        err("proteins", "'none' cannot sit with other proteins")
    for p in pr:
        c = PROTEIN_CLASS.get(p)
        if c and c not in have:
            err("proteins", f"protein {p!r} but no ingredient gives {c}")

    # sanity
    temp = at.get("temp") if isinstance(at, dict) else None
    if is_int(temp):
        if d.get("format") in ("soup", "noodle_soup") and temp < 3 and not any(hits(n, w) for n in names for w in COLD_WORDS):
            err("soup-temp", "soups need temp 3 or more; a cold soup must say cold or chilled in its name or aliases")
        frozen = (bool(FROZEN_INGS & set(ings)) or any(hits(n, w) for n in names for w in FROZEN_WORDS)) and not any(
            hits(n, w) for n in names for w in HOT_WITH_ICE_CREAM)
        if d.get("course") in ("dessert", "drink") and frozen and temp != 0:
            err("frozen-temp", "frozen desserts and drinks need temp 0")

    # review
    rv = d.get("review")
    if not isinstance(rv, dict) or set(rv) != {"status", "allergenReviewer", "date"}:
        err("review", "review must be {status, allergenReviewer, date}")
    else:
        if rv["status"] not in ("draft", "approved"):
            err("review", "review.status must be draft or approved")
        if not isinstance(rv["date"], str) or not DATE.match(rv["date"]):
            err("review", "review.date must be YYYY-MM-DD")
        if rv["status"] == "approved" and not (isinstance(rv["allergenReviewer"], str) and rv["allergenReviewer"].strip()):
            err("review", "an approved dish names its allergen reviewer")
        if ship and rv["status"] != "approved":
            err("review-approved", "shipped dishes must be approved")

# ---------------------------------------------------------------- files


def dish_files(paths):
    out = []
    for p in paths:
        if os.path.isdir(p):
            for n in sorted(os.listdir(p)):
                if n.endswith(".json") and not n.startswith("_"):
                    out.append(os.path.join(p, n))
        else:
            out.append(p)
    return out


ALLOCATION = os.path.join(CAT, "dishes", "_allocation.json")


def load_allocation(a):
    """The allocation if it reads and has the right shape; check_allocation reports it otherwise."""
    try:
        with open(a, encoding="utf-8") as f:
            al = json.load(f)
    except (OSError, ValueError):
        return None
    cu = al.get("cuisines") if isinstance(al, dict) else None
    if not isinstance(cu, dict) or not all(isinstance(v, list) and all(isinstance(x, dict) for x in v) for v in cu.values()):
        return None
    return al


def check_allocation(path, emit):
    """_allocation.json: {"cuisines": {cuisine: [{id, name}]}}; each id in one cuisine only."""
    try:
        with open(path, encoding="utf-8") as f:
            a = json.load(f)
    except (OSError, ValueError) as e:
        return emit(f"{path}: -: allocation: cannot read: {e}")
    cu = a.get("cuisines") if isinstance(a, dict) else None
    if not isinstance(cu, dict):
        return emit(f'{path}: -: allocation: expected {{"cuisines": {{...}}}}')
    seen = {}
    for c, items in cu.items():
        if c not in CUISINES:
            emit(f"{path}: -: allocation: unknown cuisine {c!r}")
        for x in items if isinstance(items, list) else []:
            did = x.get("id") if isinstance(x, dict) else None
            if not isinstance(x, dict) or set(x) != {"id", "name"} or not isinstance(did, str) or not SLUG.match(did):
                emit(f"{path}: {did}: allocation: each entry is {{id, name}} with a slug id")
            elif did in seen:
                emit(f"{path}: {did}: allocation: listed under {seen[did]} and {c}")
            else:
                seen[did] = c


def check_missing_file(path, alloc, emit):
    def err(rule, msg, did="-"):
        emit(f"{path}: {did}: {rule}: {msg}")
    try:
        with open(path, encoding="utf-8") as f:
            m = json.load(f)
    except (OSError, ValueError) as e:
        return err("file", f"cannot read: {e}")
    cuisine = os.path.basename(path).split(".")[0]
    if not isinstance(m, dict) or m.get("cuisine") != cuisine or not isinstance(m.get("missing"), list):
        return err("file", '{"cuisine": <id>, "missing": [...]} expected')
    planned = {x.get("id") for x in (alloc or {}).get("cuisines", {}).get(cuisine, [])}
    for x in m["missing"]:
        if not isinstance(x, dict) or set(x) != {"id", "name", "classes", "note", "neededBy"}:
            err("missing", "each entry is {id, name, classes, note, neededBy}")
            continue
        if x["id"] in INGS:
            err("missing", f"{x['id']!r} already exists; use it")
        if not re.match(r"^[a-z][a-z0-9]*(_[a-z0-9]+)*$", str(x["id"])):
            err("missing", f"{x['id']!r} is not snake_case")
        if not str_list(x["classes"]) or any(c not in CLASSES for c in x["classes"]):
            err("missing", f"{x['id']!r}: classes must be class ids")
        for did in x["neededBy"] if str_list(x["neededBy"]) else []:
            if alloc and did not in planned:
                err("missing", f"neededBy {did!r} is not in _allocation.json for {cuisine}")


def run(paths, ship=False, emit=print, allocation=ALLOCATION):
    """Returns (error count, dishes by file). The allocation is the one beside the vocabulary, wherever the dish
    files are; None skips allocation checks (self-test only)."""
    n = [0]
    seen = {}
    loaded = []

    def out(line):
        n[0] += 1
        emit(line)
    alloc = None
    if allocation is not None:
        check_allocation(allocation, out)
        alloc = load_allocation(allocation)
    for path in dish_files(paths):
        if path.endswith(".missing.json"):
            check_missing_file(path, alloc, out)
            continue
        try:
            with open(path, encoding="utf-8") as f:
                doc = json.load(f)
        except (OSError, ValueError) as e:
            out(f"{path}: -: file: cannot read: {e}")
            continue
        cuisine = os.path.splitext(os.path.basename(path))[0]
        if not isinstance(doc, dict) or set(doc) != {"cuisine", "dishes"} or not isinstance(doc.get("dishes"), list):
            out(f'{path}: -: file: expected {{"cuisine": <id>, "dishes": [...]}}')
            continue
        if doc["cuisine"] != cuisine or cuisine not in CUISINES:
            out(f"{path}: -: file: file name and \"cuisine\" must both be the cuisine id")
            continue
        planned = {x.get("id") for x in alloc["cuisines"].get(cuisine, [])} if alloc else None
        for d in doc["dishes"]:
            did = d.get("id", "?") if isinstance(d, dict) else "?"
            did = did if isinstance(did, str) else repr(did)

            def err(rule, msg, did=did, path=path):
                out(f"{path}: {did}: {rule}: {msg}")
            check_dish(d, cuisine, ship, err)
            if did in seen:
                err("id-unique", f"id also used in {seen[did]}")
            seen[did] = path
            if planned is not None and did not in planned:
                err("allocation", f"{did!r} is not in _allocation.json for {cuisine}; add dishes there first")
            loaded.append((path, d))
    return n[0], loaded

# ---------------------------------------------------------------- coverage and catalogue warnings


def m_eval(m, d):
    if "attr" in m:
        return m["table"][d["attr"][m["attr"]]]
    if "in" in m:
        f = m["in"]
        if f == "format":
            have = {d["format"]}
        elif f == "course":
            have = {d["course"]}
        elif f == "cuisineFamily":
            have = {CUISINES[c]["family"] for c in d["cuisines"]}
        else:
            have = set(d[f])
        return m["hit"] if have & set(m["values"]) else m["miss"]
    if "mean" in m:
        v = [m_eval(x, d) for x in m["mean"]]
        return sum(v) / len(v)
    if "min" in m:
        return min(m_eval(x, d) for x in m["min"])
    if "max" in m:
        return max(m_eval(x, d) for x in m["max"])
    if "not" in m:
        return 1 - m_eval(m["not"], d)
    return m["const"]


def jaccard(x, y):
    x, y = set(x), set(y)
    return len(x & y) / len(x | y) if x | y else 1.0


def similarity(a, b):
    """Spec section 3: cosine over attr plus Jaccard on cuisine, format and protein.
    Equal weights here; the engine's weights replace these once DishEngine has them."""
    ks = sorted(ATTRS)
    va, vb = [a["attr"][k] for k in ks], [b["attr"][k] for k in ks]
    dot = sum(x * y for x, y in zip(va, vb))
    na, nb = sum(x * x for x in va) ** 0.5, sum(y * y for y in vb) ** 0.5
    cos = dot / (na * nb) if na and nb else 0.0
    return (cos + jaccard(a["cuisines"], b["cuisines"]) + jaccard([a["format"]], [b["format"]])
            + jaccard(a["proteins"], b["proteins"])) / 4


def coverage(dishes, emit=print):
    ds = [d for _, d in dishes]
    fails = 0
    emit(f"\nCOVERAGE over {len(ds)} dishes (diets counted as if approved; slot counts at weight >= {SLOT_MIN})")
    emit("slot        all  vegetarian(+opt-in)  vegan(+opt-in)  gluten_free  cuisines")
    for s in SLOTS:
        inslot = [d for d in ds if d["slots"].get(s, 0) >= SLOT_MIN]
        row = [len(inslot)]
        for p in ("vegetarian", "vegan", "gluten_free"):
            strict = sum(eligible(d, p) for d in inslot)
            opt = sum(eligible(d, p, True) for d in inslot)
            row.append((strict, opt))
            if strict < 12:
                fails += 1
                emit(f"FAIL {s} x {p}: {strict} eligible dishes, need 12")
        cus = len({d["cuisines"][0] for d in inslot})
        if cus < 6:
            fails += 1
            emit(f"FAIL {s}: {cus} cuisines, need 6")
        emit(f"{s:<10} {row[0]:>4}  {row[1][0]:>6} ({row[1][1]})        {row[2][0]:>4} ({row[2][1]})     {row[3][0]:>6}       {cus:>3}")
    for cid, c in sorted(CUISINES.items()):
        if c["tier"] != "A":
            continue
        mine = [d for d in ds if d["cuisines"][0] == cid]
        fm = len({d["format"] for d in mine} - {"drink"})
        lo = sum(d["attr"]["price"] <= 2 for d in mine)
        hi = sum(d["attr"]["price"] >= 3 for d in mine)
        if fm < 3 or not lo or not hi:
            fails += 1
            emit(f"FAIL {cid}: {len(mine)} dishes, {fm} formats, {lo} at price <= 2, {hi} at price >= 3")
    # warnings
    by_cuisine = {}
    for d in ds:
        by_cuisine.setdefault(d["cuisines"][0], []).append(d)
    for cid, mine in sorted(by_cuisine.items()):
        for i, a in enumerate(mine):
            for b in mine[i + 1:]:
                s = similarity(a, b)
                if s > 0.95:
                    emit(f"warning: near-duplicate: {a['id']} and {b['id']} similarity {s:.2f}")
    names = {}
    for d in ds:
        for x in [d["name"]] + d["aliases"]:
            k = norm(x)
            if k in names and names[k] != d["id"]:
                emit(f"warning: same-name: {names[k]} and {d['id']} both use {x!r}")
            names[k] = d["id"]
    if ds:
        for q in QUESTIONS:
            if q.get("dynamicOptions"):
                continue
            for o in q["options"]:
                if o["match"] is None or o["role"] == "surprise":
                    continue
                p = sum(m_eval(o["match"], d) for d in ds) / len(ds)
                if p < 0.05:
                    emit(f"warning: question-rare: {q['id']}.{o['id']} matches {p:.1%} of the catalogue")
    emit("coverage: " + ("PASS" if not fails else f"{fails} FAIL"))
    return fails

# ---------------------------------------------------------------- self-test

SOUP_IDS = [i for g in next(r for r in RULES if r["id"] == "soup_stock")["require"] for i in g]
GOOD = {
    "id": "veggie-test-bowl", "name": "Veggie test bowl", "aliases": ["test bowl"], "cuisines": ["american"],
    "course": "main", "format": "bowl",
    "slots": {"lunch": 1, "dinner": 0.7},
    "attr": {"temp": 3, "spice": 1, "rich": 2, "fresh": 3, "familiar": 3, "speed": 3, "comfort": 2, "price": 2},
    "textures": ["tender"], "proteins": ["legumes"], "seasons": {"winter": 1.2},
    "popularity": 0.5, "availability": 3,
    "ingredients": ["brown_rice", "black_bean", "avocado", "olive_oil", "lime", "cheddar"],
    "mayContain": [], "crossContact": [], "adaptable": [], "absentChecked": [],
    "claims": ["vegetarian", "gluten_free", "egg_free", "soy_free", "fish_free", "shellfish_free", "sesame_free", "nut_free",
               "halal", "kosher"],
    "search": {"term": "grain bowl", "alt": ["rice bowl"], "fallback": "american"},
    "imageKey": "dish/veggie-test-bowl", "blurb": "Rice, black beans and avocado with lime",
    "review": {"status": "draft", "allergenReviewer": None, "date": "2026-12-10"},
}


def _set(path, value):
    def f(d):
        cur = d
        for k in path[:-1]:
            cur = cur[k]
        cur[path[-1]] = value
    return f


def _many(*fs):
    def f(d):
        for g in fs:
            g(d)
    return f


BAD = [
    ("schema", _set(["vegan"], True)),
    ("schema", lambda d: d.pop("blurb")),
    ("id-slug", _many(_set(["id"], "Bad_Id"), _set(["imageKey"], "dish/Bad_Id"))),
    ("image-key", _set(["imageKey"], "dish/other")),
    ("cuisines", _set(["cuisines"], ["mexican"])),
    ("cuisines", _set(["cuisines"], ["american", "american"])),
    ("enum", _set(["course"], "brunch")),
    ("enum", _set(["textures"], ["mushy"])),
    ("textures", _set(["textures"], [])),
    ("slots", _set(["slots"], {"lunch": 0.4})),
    ("slots", _set(["slots"], {"lunch": 1.2})),
    ("enum", _set(["slots"], {"supper": 1})),
    ("attr", _set(["attr", "spice"], 5)),
    ("attr", _set(["attr", "price"], 0)),
    ("attr", lambda d: d["attr"].pop("comfort")),
    ("seasons", _set(["seasons"], {"winter": 2})),
    ("popularity", _set(["popularity"], 1.5)),
    ("availability", _set(["availability"], 6)),
    ("ingredient-unknown", _set(["ingredients"], ["brown_rice", "unicorn_meat"])),
    ("ingredients", _set(["ingredients"], ["brown_rice", "brown_rice"])),
    ("absent-checked", _set(["absentChecked"], ["cheddar"])),
    ("may-contain", _many(_set(["cuisines"], ["american", "thai"]), _set(["mayContain"], ["peanut"]))),
    ("may-contain", _set(["mayContain"], ["dairy"])),  # cheddar already contains it
    ("may-contain", _many(_set(["ingredients"], ["brown_rice", "black_bean", "chicken_stock"]),
                          _set(["mayContain"], ["gluten"]))),  # chicken_stock's own mayContain already gives it
    ("enum", _set(["crossContact"], ["gravel"])),
    ("cross-contact", _set(["crossContact"], ["shellfish", "shellfish"])),
    ("cross-contact", _many(_set(["mayContain"], ["shellfish"]), _set(["crossContact"], ["shellfish"]))),
    ("cross-contact", _many(_set(["cuisines"], ["american", "thai"]), _set(["crossContact"], ["peanut"]))),
    ("cross-contact", _set(["crossContact"], ["dairy"])),
    ("implied-class", _set(["mayContain"], ["pork"])),
    ("implied-class", _many(_set(["mayContain"], ["beef"]), _set(["crossContact"], ["meat"]))),
    ("implied-class", _set(["crossContact"], ["nonkosher_fish"])),
    ("claims", _set(["crossContact"], ["gluten"])),  # a shared fryer fails gluten_free, an allergy preset
    ("claims", _set(["claims"], ["vegan"])),
    ("claims-unclaimed", lambda d: d["claims"].remove("kosher")),
    ("claims", _set(["claims"], ["dairy_free"])),
    ("claims", _many(_set(["claims"], ["gluten_free"]), _set(["mayContain"], ["gluten"]))),
    ("claims", _many(_set(["ingredients"], ["brown_rice", "beef", "cheddar"]), _set(["proteins"], ["beef"]),
                     _set(["claims"], ["kosher"]))),
    ("adaptable-base", _many(_set(["ingredients"], ["brown_rice", "black_bean", "chicken_stock"]),
                             _set(["claims"], []), _set(["adaptable"], [{"remove": "chicken_stock", "note": "x"}]))),
    ("adaptable-missing", _set(["adaptable"], [{"remove": "bacon", "note": "hold the bacon"}])),
    ("adaptable-diet-only", _many(_set(["ingredients"], ["brown_rice", "black_bean", "peanut"]),
                                  _set(["adaptable"], [{"remove": "peanut", "note": "no peanuts"}]))),
    ("adaptable-pass", _many(_set(["ingredients"], ["brown_rice", "black_bean", "bacon", "chicken"]),
                             _set(["claims"], []), _set(["proteins"], ["pork"]),
                             _set(["adaptable"], [{"remove": "bacon", "note": "hold the bacon"}]))),
    ("adaptable", _set(["adaptable"], [{"remove": "cheddar"}])),
    ("search", _set(["search", "term"], "big bowl of rice and beans")),
    ("search", _set(["search", "term"], "american")),
    ("search", _set(["search", "fallback"], "")),
    ("blurb", _set(["blurb"], "x" * 81)),
    ("copy", _set(["blurb"], "A safe choice for everyone")),
    ("copy", _set(["aliases"], ["halal bowl"])),
    ("copy", _set(["blurb"], "Rice and beans, dairy-free")),
    ("diet-word", _set(["claims"], ["gluten_free"])),
    ("sentinel:bacon", _set(["name"], "Veggie bacon bowl")),
    ("sentinel:cheese", _many(_set(["blurb"], "Rice and beans with cheese"),
                              _set(["ingredients"], ["brown_rice", "black_bean"]), _set(["claims"], ["vegetarian"]))),
    ("hidden:soup_stock", _many(_set(["format"], "soup"), _set(["textures"], ["soupy"]))),
    # absentChecked satisfies a hidden-rule group only when it holds every id in the group
    ("hidden:soup_stock", _many(_set(["format"], "soup"), _set(["textures"], ["soupy"]),
                                _set(["absentChecked"], SOUP_IDS[1:]))),
    ("hidden:caesar", _set(["aliases"], ["caesar bowl"])),
    ("hidden:pancakes", _set(["aliases"], ["pancake bowl"])),
    # beef flavoring also brings gluten; mayContain meat and beef alone do not cover the group
    ("hidden:fries_tallow", _many(_set(["name"], "Veggie fries bowl"), _set(["mayContain"], ["meat", "beef"]))),
    # beef flavoring checked absent leaves beef tallow, which nothing covers
    ("hidden:fries_tallow", _many(_set(["name"], "Veggie fries bowl"), _set(["absentChecked"], ["beef_flavoring"]))),
    ("proteins", _set(["proteins"], ["chicken"])),
    ("proteins", _set(["proteins"], ["none", "legumes"])),
    ("soup-temp", _many(_set(["format"], "soup"), _set(["attr", "temp"], 1), _set(["absentChecked"],
                        SOUP_IDS))),
    ("frozen-temp", _many(_set(["course"], "dessert"), _set(["name"], "Veggie ice cream bowl"),
                          _set(["ingredients"], ["ice_cream"]), _set(["claims"], ["vegetarian"]))),
    ("drink", _set(["course"], "drink")),
    ("drink", _set(["format"], "drink")),
    ("review", _set(["review", "date"], "Dec 10")),
    ("review", _set(["review", "status"], "approved")),
]
GOOD_EXTRA = [
    # passes: adaptable bacon makes it vegetarian with opt-in
    _many(_set(["name"], "Bean test bowl"), _set(["ingredients"], ["brown_rice", "black_bean", "bacon", "cheddar"]),
          _set(["adaptable"], [{"remove": "bacon", "note": "hold the bacon"}])),
    # sentinel exception: "cauliflower wings" needs no poultry (the wings sauce rule still applies)
    _many(_set(["aliases"], ["cauliflower wings bowl"]),
          _set(["absentChecked"], ["buffalo_sauce", "butter", "ranch_dressing", "blue_cheese_dressing"])),
    # a drink: course and format both drink
    _many(_set(["course"], "drink"), _set(["format"], "drink")),
    # cold soup may sit below temp 3 when its name says so
    _many(_set(["format"], "soup"), _set(["name"], "Chilled veggie soup"), _set(["attr", "temp"], 0),
          _set(["absentChecked"], SOUP_IDS)),
    # hidden-rule exception: "pancake" inside "scallion pancake" does not trigger the pancakes rule
    _set(["aliases"], ["scallion pancake bowl"]),
    # a hot dessert served over ice cream is not judged frozen
    _many(_set(["course"], "dessert"), _set(["name"], "Veggie bowl a la mode"), _set(["absentChecked"], ["vanilla_extract"]),
          lambda d: d["ingredients"].append("ice_cream")),
    # a shared fryer: crossContact keeps the non-allergy presets
    _set(["crossContact"], ["shellfish", "pork", "meat"]),
    # fries: mayContain for every class beef tallow and beef flavoring carry satisfies the fries_tallow rule
    _many(_set(["name"], "Fries test bowl"), lambda d: d["ingredients"].append("french_fries"),
          _set(["mayContain"], ["meat", "beef"])),
    # a stock's own mayContain folds into the dish
    _many(_set(["name"], "Stock test bowl"), _set(["ingredients"], ["brown_rice", "black_bean", "chicken_stock"]),
          _set(["proteins"], ["chicken"])),
    # steak frites: the steak covers beef tallow and beef flavoring is checked absent
    _many(_set(["name"], "Steak frites test plate"), _set(["ingredients"], ["steak", "french_fries", "cheddar"]),
          _set(["proteins"], ["beef"]), _set(["absentChecked"], ["beef_flavoring"])),
    # kosher pairs: crossContact counts as absent for non-allergy presets, so poultry with a shared fish fryer passes
    _many(_set(["name"], "Chicken test plate"), _set(["ingredients"], ["chicken", "brown_rice", "vegetable_oil"]),
          _set(["proteins"], ["chicken"]), _set(["crossContact"], ["fish", "shellfish"])),
]
# (fixture index, preset, expected eligibility)
GOOD_EXTRA_DIETS = [(6, "vegetarian", True), (6, "halal", True), (6, "kosher", True), (6, "shellfish_free", False),
                    (6, "fish_free", True), (7, "vegetarian", False), (7, "gluten_free", False),
                    (8, "gluten_free", False), (8, "soy_free", False), (8, "dairy_free", False), (8, "egg_free", True),
                    (10, "kosher", True), (10, "halal", True), (10, "fish_free", False)]


def self_test():
    import tempfile
    failures = []

    def run_one(d):
        with tempfile.TemporaryDirectory() as tmp:
            p = os.path.join(tmp, "american.json")
            with open(p, "w", encoding="utf-8") as f:
                json.dump({"cuisine": "american", "dishes": [d]}, f)
            lines = []
            run([p], ship=False, emit=lines.append, allocation=None)
            return [ln.split(": ")[2] for ln in lines]
    rules = run_one(copy.deepcopy(GOOD))
    if rules:
        failures.append(f"GOOD fails: {rules}")
    extras = []
    for i, f in enumerate(GOOD_EXTRA):
        d = copy.deepcopy(GOOD)
        f(d)
        d["claims"] = [p for p in PRESETS if eligible(d, p)]  # claims must list exactly the presets the dish passes
        extras.append(d)
        r = run_one(d)
        if r:
            failures.append(f"GOOD_EXTRA[{i}] fails: {r}")
    for i, p, want in GOOD_EXTRA_DIETS:
        if eligible(extras[i], p) != want:
            failures.append(f"GOOD_EXTRA[{i}] {p}: expected {want}")
    # vocabulary the model depends on
    if "{class}" not in E.get("crossContactNotice", ""):
        failures.append("enums.json crossContactNotice must hold {class}")
    for i in INGS.values():
        m = i.get("mayContain", [])
        if set(m) - set(CLASSES) or set(m) & set(i["classes"]):
            failures.append(f"ingredient {i['id']}: mayContain must be new classes")
    for want, f in BAD:
        d = copy.deepcopy(GOOD)
        f(d)
        r = run_one(d)
        if want not in r:
            failures.append(f"BAD {want}: got {r}")
    # malformed values report errors, never crash
    for key in sorted(GOOD):
        for junk in (None, 5, "x", [["x"]], {"a": 1}, [None]):
            d = copy.deepcopy(GOOD)
            d[key] = junk
            try:
                run_one(d)
            except Exception as e:  # noqa: BLE001 - the test reports any crash
                failures.append(f"crash with {key}={junk!r}: {type(e).__name__}: {e}")
                break
    # matcher forms
    for text, word, exc, exp in [("Anchovies on toast", "anchovy", [], True), ("Flambéed bananas", "flambe", [], True),
                                 ("Chicken-fried steak", "chicken", ["chicken fried steak"], False),
                                 ("Buttery noodles", "butter", [], False), ("Scalloped potatoes", "scallop", ["scalloped"], False)]:
        if hits(text, word, exc) != exp:
            failures.append(f"matcher {text!r} {word!r}: expected {exp}")
    # ship mode and id uniqueness across files
    with tempfile.TemporaryDirectory() as tmp:
        for c in ("american", "southern"):
            d = copy.deepcopy(GOOD)
            d["cuisines"] = [c]
            with open(os.path.join(tmp, c + ".json"), "w", encoding="utf-8") as f:
                json.dump({"cuisine": c, "dishes": [d]}, f)
        lines = []
        run([tmp], ship=True, emit=lines.append, allocation=None)
        got = [ln.split(": ")[2] for ln in lines]
        for want in ("id-unique", "review-approved"):
            if want not in got:
                failures.append(f"{want}: got {got}")
        # the allocation comes from beside the vocabulary, not from the dish folder
        alloc = os.path.join(tmp, "alloc", "_allocation.json")
        os.mkdir(os.path.dirname(alloc))
        with open(alloc, "w", encoding="utf-8") as f:
            json.dump({"cuisines": {"american": [{"id": "x-1", "name": "X"}], "southern": [{"id": "x-1", "name": "X"}]}}, f)
        lines = []
        run([tmp], emit=lines.append, allocation=alloc)
        if not any(": allocation: listed under" in ln for ln in lines):
            failures.append("allocation duplicate not caught")
        if not any(": allocation: 'veggie-test-bowl' is not in" in ln for ln in lines):
            failures.append("allocation not enforced")
        with open(os.path.join(tmp, "american.missing.json"), "w", encoding="utf-8") as f:
            json.dump({"cuisine": "american", "missing": [
                {"id": "cheddar", "name": "Cheddar", "classes": ["dairy"], "note": "x", "neededBy": ["veggie-test-bowl"]},
                {"id": "BadId", "name": "x", "classes": ["dairy"], "note": "x", "neededBy": []}]}, f)
        lines = []
        run([tmp], emit=lines.append, allocation=alloc)
        got = [ln for ln in lines if ": missing: " in ln]
        if len(got) != 3:  # exists, not snake_case, neededBy not in allocation
            failures.append(f"missing-ingredient file: got {got}")
        with open(os.path.join(tmp, "american.json"), "w", encoding="utf-8") as f:
            f.write('{"dishes": []}')
        lines = []
        run([os.path.join(tmp, "american.json")], emit=lines.append, allocation=None)
        if "file" not in [ln.split(": ")[2] for ln in lines]:
            failures.append("file shape not enforced")
    # coverage runs on a tiny set and reports failures
    lines = []
    if coverage([("x", copy.deepcopy(GOOD))], emit=lines.append) == 0:
        failures.append("coverage passed on one dish")
    print("\n".join(failures) if failures else f"self-test: PASS ({len(BAD)} bad fixtures, {len(GOOD_EXTRA) + 1} good)")
    return 1 if failures else 0


def main(argv):
    if "--self-test" in argv:
        return self_test()
    ship = "--ship" in argv
    cov = "--coverage" in argv
    paths = [a for a in argv if not a.startswith("--")]
    if not paths:
        print(__doc__)
        return 2
    n, dishes = run(paths, ship)
    fails = 0
    if cov and n:
        print("coverage: skipped until the errors above are fixed")
    elif cov:
        fails = coverage(dishes)
    print(f"{len(dishes)} dishes, {n} errors")
    return 1 if n or fails else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
