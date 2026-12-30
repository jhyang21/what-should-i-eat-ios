"""Dish file checker: a stand-in for the Swift catalogue-lint, and later its test oracle.

Usage:
    python -I dish_check.py <file-or-dir>...            check dish files; exit 1 on any error
    python -I dish_check.py --ship <file-or-dir>...     also fail dishes not yet approved
    python -I dish_check.py --coverage <dir>            also print the spec's coverage tests and catalogue warnings
    python -I dish_check.py --gate <dir>                ship-gate counts: coverage over approved dishes; fails on none
    python -I dish_check.py --approve <dish id>         approve one dish once every approval condition holds
    python -I dish_check.py --demote-stale              set every approved dish whose facts changed back to draft
    python -I dish_check.py --lint-dish < rows.json     lint dish objects from stdin against the vocabulary alone
    python -I dish_check.py --self-test                 run the fixture tests
    --no-spec (with any of the above) skips the check of docs/engine-spec.md; the self-test's temporary catalogue
    copies use it, since they have no spec beside them

Reads the vocabulary and the review ledger (reviews/) from the Catalogue folder above this file. Standard library
only; --approve also runs git.
Each error prints as one line: file: dish id: rule id: message. Warnings start with "warning".
Rules follow docs/engine-spec.md section 1 and Catalogue/README.md; dishes.README.md explains them to authors.

Allergen model: mayContain (the recipe varies; an ingredient's own mayContain and the classes of the dish's
sometimes ingredients fold in) fails every preset that excludes the class; crossContact (shared fryer, grill, wok)
fails only allergy presets. Claims must equal exactly the presets the dish passes.
"""
import ast
import copy
import functools
import hashlib
import json
import os
import re
import sys
import unicodedata
from collections import Counter

HERE = os.path.dirname(os.path.abspath(__file__))
CAT = os.path.dirname(HERE)


def without_repeats(pairs):
    """One JSON object. A repeated key raises ValueError; json alone keeps the last value and drops the others."""
    out = dict(pairs)
    if len(out) != len(pairs):
        repeated = sorted(k for k, n in Counter(k for k, _ in pairs).items() if n > 1)
        raise ValueError(f"repeated key {', '.join(map(repr, repeated))}")
    return out


def parse_json(text):
    """The one JSON parser of the catalogue tools (json_test holds them to it)."""
    return json.loads(text, object_pairs_hook=without_repeats)


def read_json(path):
    with open(path, encoding="utf-8") as f:
        return parse_json(f.read())


def load(name):
    return read_json(os.path.join(CAT, name))


# ---------------------------------------------------------------- vocabulary shape (README "Vocabulary shape")
# The shape of every vocabulary file, checked before anything is derived from it. A record lists its keys ("?" marks
# an optional one; any other key is a fault), [T] is a list of T, [T, ...] a list of T that may not be empty, {str: T}
# a map with string keys, a tuple any one of its shapes, None a JSON null, float any number, and a function a shape
# that nests (question matches). A list the checker or the engine cannot work without is marked non-empty.


def _match():
    return MATCH


MATCH = ({"attr": str, "table": [float]}, {"in": str, "values": [str], "hit": float, "miss": float},
         {"mean": [_match]}, {"min": [_match]}, {"max": [_match]}, {"not": _match}, {"const": float})
VOCAB_SHAPES = {
    "enums.json": {
        "version": int, "courses": [str, ...], "formats": [str, ...], "slots": [str, ...], "textures": [str, ...],
        "proteins": [str, ...], "seasons": [str, ...],
        "cuisines": [{"id": str, "label": str, "tier": str, "family": str}, ...],
        "cuisineFamilies": [{"id": str, "label": str}, ...], "cuisineMayContain": {str: [str]},
        "crossContactNotice": str, "customDisclosure": str, "classImplies": {str: [str, ...]},
        "termSpellings": [{"text": str}, ...],
        "attributes": [{"id": str, "min": int, "max": int, "scale": str}, ...],
        "allergenClasses": [{"id": str, "label": str, "sentenceLabel": str, "covers": str}, ...],
        "asks": [{"id": str, "means": str, "allowsBase": bool, "minSources": int, "manyItems": bool, "atPlating": bool}, ...],
        "art": {"form": [{"id": str, "means": str, "?shows": [[str, ...], ...]}, ...]},
        "sourceKinds": [{"id": str, "means": str, "provesSide": bool}, ...],
        "restrictions": [{"id": str, "label": str, "excludes": [str, ...], "?excludesTogether": [[str]],
                          "adaptableAllowed": bool, "allergy": bool, "searchQualifier": (str, None), "disclosure": str,
                          "?notices": [{"class": str, "text": str}], "?note": str}, ...]},
    "ingredients.json": {"version": int, "ingredients": [{"id": str, "name": str, "classes": [str],
                                                          "?mayContain": [str], "?base": bool, "?equipment": [str],
                                                          "?dish": ({"id": str, "?without": [str, ...]}, None),
                                                          "?beverageAlcohol": bool, "?notes": str}, ...]},
    "hidden-ingredients.json": {
        "version": int,
        "rules": [{"id": str, "match": {"?cuisines": [str], "?courses": [str], "?formats": [str],
                                        "?ingredientsAny": [str], "?nameKeywords": [str], "?exceptions": [str]},
                   "?noAbsentCheck": bool, "require": [[str, ...], ...], "why": str}, ...],
        "equipmentRules": [{"id": str, "?nameKeywords": [str], "?exceptions": [str],
                            "shares": [str], "?sharesByCuisine": {str: [str, ...]}, "why": str}],
        "ingredientRules": [{"id": str, "why": str, "classes": [str, ...],
                             "census": {"classes": [str], "words": [str, ...]},
                             "ingredients": [str], "exempt": {str: str}}],
        "cuisineIds": [{"id": str, "replaces": str, "cuisines": [str, ...], "?cuisineOnly": bool, "why": str}],
        "accountingExceptions": [{"record": str, "classes": [str, ...], "dishes": [str, ...], "owner": str,
                                  "condition": str, "why": str}],
        "counterChoice": {"baseWords": {str: [str]},
                          "rules": [{"id": str, "why": str, "offers": [str, ...],
                                     "match": {"?cuisines": [str], "nameKeywords": [str, ...], "?exceptions": [str]}},
                                    ...]}},
    "coverage.json": {"version": int, "floor": int, "floorPresets": [str, ...], "counts": [str, ...],
                      "slotCounts": {str: [str, ...]}, "cuisinesPerSlot": int, "tierAFormats": int,
                      "exceptions": [{"slot": str, "preset": str, "floor": int, "owner": str, "condition": str, "why": str}]},
    "sentinels.json": {"version": int, "sentinels": [{"word": str, "require": [[str, ...], ...], "?exceptions": [str]}],
                       "otherDishNames": [{"name": str, "means": str}, ...],
                       "nameTermExceptions": [{"term": str, "dishes": [str, ...], "owner": str, "condition": str,
                                               "why": str}]},
    "synonyms.json": {"version": int, "wrappers": {"prefixes": [str, ...], "suffixes": [str, ...]},
                      "separators": [str, ...],
                      "synonyms": [{"term": str, "ingredients": [str], "classes": [str], "?preset": str}, ...]},
    "questions.json": {"version": int, "heldBack": [str, ...], "questions": [{
        "id": str, "kind": str, "axis": str, "stage": str, "prompt": str, "imageKey": str, "reliability": float,
        "?dynamicOptions": bool, "options": [{"id": str, "role": str, "label": str, "match": MATCH + (None,),
                                              "reasonPhrase": (str, None), "?imageKey": str, "?admits": [str, ...]},
                                             ...]}, ...]},
}
TYPE_NAMES = {str: "a string", int: "a whole number", float: "a number", bool: "true or false"}


def json_kind(v):
    if v is None:
        return "null"
    if isinstance(v, bool):
        return "true or false"
    return {str: "a string", int: "a number", float: "a number", list: "a list", dict: "an object"}.get(type(v), "?")


def shape_faults(v, s, path=""):
    """(path, fault) for each place value v breaks shape s. In a list of records, each id appears once."""
    if callable(s) and not isinstance(s, type):
        s = s()
    if s is None:
        return [] if v is None else [(path, f"must be null, not {json_kind(v)}")]
    if isinstance(s, tuple):  # the closest shape's faults
        tries = [shape_faults(v, a, path) for a in s]
        return min(tries, key=len) if all(tries) else []
    if isinstance(s, type):
        ok = (isinstance(v, (int, float)) if s is float else isinstance(v, s)) and (s is bool or not isinstance(v, bool))
        return [] if ok else [(path, f"must be {TYPE_NAMES[s]}, not {json_kind(v)}")]
    if isinstance(s, list):
        if not isinstance(v, list):
            return [(path, f"must be a list, not {json_kind(v)}")]
        if s[1:] == [...] and not v:
            return [(path, "must not be empty")]
        out, seen = [], set()
        for n, x in enumerate(v):
            key = x.get("id") if isinstance(x, dict) and isinstance(x.get("id"), str) else None
            at = f"{path}[{key if key is not None else n}]"
            if key is not None and key in seen:
                out.append((at, "repeats an id"))
            seen.add(key)
            out += shape_faults(x, s[0], at)
        return out
    if not isinstance(v, dict):
        return [(path, f"must be an object, not {json_kind(v)}")]
    sub = (path + ".") if path else ""
    if str in s:
        return [f for k, x in v.items() for f in shape_faults(x, s[str], sub + k)]
    out = []
    for k, ks in s.items():
        name = k.lstrip("?")
        if name in v:
            out += shape_faults(v[name], ks, sub + name)
        elif name == k:
            out.append((sub + name, "missing"))
    out += [(sub + k, "unknown key") for k in v if k not in s and "?" + k not in s]
    return out


def text_faults(v, path=""):
    """(path, fault) for each string or key in v that starts with U+FEFF or is not NFC. The app reads catalogue text
    with JSONDecoder and String-keyed dictionaries, which keep scalars (JSONTextTests) but treat canonically
    equivalent keys as one; NFC text, with no byte order mark to lose, reads the same either way (engine spec,
    "Custom free-text entries")."""
    out = []

    def check(x, at):
        if x.startswith("\ufeff"):
            out.append((at, "starts with U+FEFF"))
        if unicodedata.normalize("NFC", x) != x:
            out.append((at, "is not NFC"))
    if isinstance(v, str):
        check(v, path or "(value)")
    elif isinstance(v, list):
        for i, x in enumerate(v):
            out += text_faults(x, f"{path}[{i}]")
    elif isinstance(v, dict):
        for k, x in v.items():
            at = f"{path}.{k}" if path else k
            check(k, at + " (key)")
            out += text_faults(x, at)
    return out


VOCAB_ID = re.compile(r"[a-z0-9_-]+")
# enums.json's lists of bare ids, read from its shape: every top-level list of strings defines ids, so a new one is
# held to the id characters without an edit here.
ENUM_ID_LISTS = tuple(k for k, s in VOCAB_SHAPES["enums.json"].items() if s == [str, ...])
ID_FAULT = 'an id holds only a-z, 0-9, "-" and "_"'


def id_faults(name, v):
    """(path, fault) for each id a vocabulary file defines (every "id" value; in enums.json, each item of a list of
    bare ids) that holds anything but a-z, 0-9, "-" and "_". The app keys ids as String, which treats canonically
    equivalent texts as one; no other text is canonically equivalent to such an id, so String keys agree with
    scalar comparison (engine spec, "Custom free-text entries", "Catalogue ids are exempt")."""
    out = []

    def walk(x, at):
        if isinstance(x, list):
            for i, y in enumerate(x):
                walk(y, f"{at}[{i}]")
        elif isinstance(x, dict):
            for k, y in x.items():
                here = f"{at}.{k}" if at else k
                if k == "id" and isinstance(y, str) and not VOCAB_ID.fullmatch(y):
                    out.append((here, ID_FAULT))
                walk(y, here)
    walk(v, "")
    if name == "enums.json" and isinstance(v, dict):
        for k in ENUM_ID_LISTS:
            for i, y in enumerate(v[k] if isinstance(v.get(k), list) else []):
                if isinstance(y, str) and not VOCAB_ID.fullmatch(y):
                    out.append((f"{k}[{i}]", ID_FAULT))
    return out


def load_vocabulary():
    """Every vocabulary file by name, and each shape or text fault as '<file>: <path>: <fault>'."""
    raw, faults = {}, []
    for name, shape in VOCAB_SHAPES.items():
        try:
            raw[name] = load(name)
        except (OSError, ValueError) as ex:  # a missing file, bad UTF-8 or bad JSON
            faults.append(f"{name}: (file): cannot read: {ex}")
            continue
        faults += [f"{name}: {p or '(file)'}: {w}" for p, w in shape_faults(raw[name], shape) + text_faults(raw[name])
                   + id_faults(name, raw[name])]
    return raw, faults


VOCAB, SHAPE_FAULTS = load_vocabulary()
if SHAPE_FAULTS:  # nothing below may read a vocabulary file whose shape is wrong
    if __name__ == "__main__":
        for f in SHAPE_FAULTS:
            print(f"vocabulary: {f}")
        print(f"{len(SHAPE_FAULTS)} vocabulary shape faults; nothing else checked until they are fixed")
        sys.exit(1)
    raise ValueError("vocabulary shape faults:\n" + "\n".join(SHAPE_FAULTS))

E = VOCAB["enums.json"]
COV = VOCAB["coverage.json"]  # the coverage tests' numbers: tooling only, never in the app bundle
INGS = {i["id"]: i for i in VOCAB["ingredients.json"]["ingredients"]}
RULES = VOCAB["hidden-ingredients.json"]["rules"]
EQUIPMENT = VOCAB["hidden-ingredients.json"]["equipmentRules"]
EQUIPMENT_IDS = {q["id"] for q in EQUIPMENT}
ING_RULES = VOCAB["hidden-ingredients.json"]["ingredientRules"]
COUNTER = VOCAB["hidden-ingredients.json"]["counterChoice"]
CUISINE_IDS = VOCAB["hidden-ingredients.json"]["cuisineIds"]
# id -> its cuisines, for a cuisineIds entry marked cuisineOnly: a dish of no other cuisine is asked about it
CUISINE_ONLY = {x["id"]: set(x["cuisines"]) for x in CUISINE_IDS if x.get("cuisineOnly")}
# (dish id, ingredient id) -> the exception that lets that dish leave the ingredient's classes uncovered in a hidden-rule
# group: a twin stock or a coarse record, held until the record is split or folded (README "hidden-ingredients.json")
ACC_EX = {(dish, x["record"]): x for x in VOCAB["hidden-ingredients.json"]["accountingExceptions"] for dish in x["dishes"]}
BASE_IDS = sorted(i for i, x in INGS.items() if x.get("base"))
# dish id -> the ingredient records that are that dish served on another plate (ingredients.json "dish"; twin_errors)
SIDE_OF = {}
for _i, _x in sorted(INGS.items()):
    if isinstance(_x.get("dish"), dict):
        SIDE_OF.setdefault(_x["dish"]["id"], []).append(_i)
SENTINELS = VOCAB["sentinels.json"]["sentinels"]
OTHER_DISH_LIST = VOCAB["sentinels.json"]["otherDishNames"]
OTHER_DISH_NAMES = {x["name"]: x["means"] for x in OTHER_DISH_LIST}


def cuisine_words(e):
    """The phrases the cuisine labels spell: "Cajun & Creole" gives both."""
    return [part for c in e["cuisines"] for part in c["label"].split(" & ")]


SPELLED = {text.lower(): text for text in cuisine_words(E) + [x["text"] for x in E["termSpellings"]]}
SPELLED_LONGEST = max(len(text.split(" ")) for text in SPELLED)


def spell_term(term):
    """A search term as a title writes it: the port of TermSpelling.swift, which states the rule."""
    words, out, at = term.split(" "), [], 0
    while at < len(words):
        for n in range(min(SPELLED_LONGEST, len(words) - at), 0, -1):
            text = " ".join(words[at:at + n])
            body = text.lstrip("(")
            core = body.rstrip("),")
            if core.lower() in SPELLED:
                out.append(text[:len(text) - len(body)] + SPELLED[core.lower()] + body[len(core):])
                break
        else:
            n = 1
            out.append(words[at])
        at += n
    return " ".join(out)
QUESTIONS = VOCAB["questions.json"]["questions"]

CLASSES = [c["id"] for c in E["allergenClasses"]]
CUISINES = {c["id"]: c for c in E["cuisines"]}
PRESETS = {r["id"]: r for r in E["restrictions"]}
ATTRS = {a["id"]: a for a in E["attributes"]}
SLOTS = E["slots"]
MAYC = E["cuisineMayContain"]
ADAPT_CLASSES = {c for p in PRESETS.values() if p["adaptableAllowed"] for c in p["excludes"]}
ASKS = {a["id"]: a for a in E["asks"]}  # each ask's rules: allowsBase, minSources, manyItems, atPlating
BASE_ASKS = " or ".join(k for k, v in ASKS.items() if v["allowsBase"]) or "no ask"
SOURCE_KINDS = {k["id"]: k for k in E["sourceKinds"]}  # what each kind of dish source is, and whether it proves a side
SIDE_KINDS = " or ".join(k for k, v in SOURCE_KINDS.items() if v["provesSide"]) or "no kind"

KEYS = {"id", "name", "aliases", "cuisines", "course", "format", "slots", "attr", "textures", "proteins", "seasons",
        "popularity", "availability", "ingredients", "mayContain", "crossContact", "adaptable", "absentChecked", "claims", "search",
        "imageKey", "blurb", "review", "sometimes", "crossContactChecked", "equipment", "alcoholic", "sources", "art"}
OPTIONAL = {"seasons", "sometimes", "crossContactChecked", "alcoholic", "sources", "art"}  # alcoholic: on drinks only (rule drink)
NOT_REVIEWED = {"review", "art"}
SOURCE_KEYS = {"kind", "for", "source"}  # a dish sources entry
ADAPTABLE_KEYS = {"remove", "ask", "note"}  # an adaptable entry; sources is optional
SEARCH_KEYS = {"term", "alt", "fallback"}
# recipe variation in these classes must name the ingredient (sometimes), never a bare mayContain class
NAMED_ONLY = {"meat", "poultry", "pork", "beef", "fish", "shellfish", "other_animal", "nonkosher_fish", "nonkosher_meat"}
SLUG = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")
DATE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
COMMIT = re.compile(r"^[0-9a-f]{7,40}$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")
REVIEW_KEYS = ("status", "commit", "fingerprint", "allergenReview", "panel")
# Part of every fingerprint. Raise it when statuses(), passes() or fingerprint() change what they read, so that every
# approval goes stale on purpose and each dish is reviewed against the new derivation (README "Approval").
CHECKER_SCHEMA = 3
SLOT_MIN = 0.5  # a dish counts for a slot at this weight or more


def implied_closure(edges):
    """class -> every class it implies, directly or through others (enums.json classImplies holds direct edges)."""
    out = {}
    for c in edges:
        seen, todo = set(), list(edges[c])
        while todo:
            x = todo.pop()
            if x not in seen:
                seen.add(x)
                todo += edges.get(x, [])
        out[c] = seen
    return out


IMPLIES = implied_closure(E["classImplies"])
RANK = {"contains": 4, "mayContain": 3, "adaptable": 2, "crossContact": 1, "absent": 0, "unknown": 0}

# ---------------------------------------------------------------- name matcher (README "The name matcher")


def fold(x):
    x = x.replace("’", "'").replace("‘", "'")
    x = unicodedata.normalize("NFKD", x)
    return "".join(c for c in x if not unicodedata.combining(c)).lower()


# Unicode White_Space: str.isspace() also takes U+001C to U+001F, which the property leaves out.
WHITE_SPACE = frozenset(c for c in map(chr, range(0x110000)) if c.isspace()) - frozenset(map(chr, range(0x1C, 0x20)))


def entry_trim(x):
    """Trim every leading and trailing White_Space or punctuation (general category P) character, then collapse each
    inner White_Space run to one space. Symbols (S*) stay."""
    x = "".join(" " if c in WHITE_SPACE else c for c in x)
    i, j = 0, len(x)
    while i < j and (x[i] == " " or unicodedata.category(x[i])[0] == "P"):
        i += 1
    while j > i and (x[j - 1] == " " or unicodedata.category(x[j - 1])[0] == "P"):
        j -= 1
    return " ".join(w for w in x[i:j].split(" ") if w)


def entry_fold(x):
    """The custom-entry fold (docs/engine-spec.md "Custom free-text entries", step 1): full case folding, NFKD, full case
    folding again, drop nonspacing marks (Mn) and format characters (Cf) anywhere, then entry_trim. Not the name
    matcher's fold."""
    x = unicodedata.normalize("NFKD", x.casefold()).casefold()
    x = "".join(c for c in x if unicodedata.category(c) not in ("Mn", "Cf"))
    return entry_trim(x)


def peel(text, wrappers):
    """One wrapper peel, as the lints model it: the longest prefix the text starts with, followed by a space; else the
    longest suffix it ends with, preceded by a space unless the suffix starts with '-'. The rest, trimmed, or None.
    docs/engine-spec.md ("Custom free-text entries") is the only text of the lookup rule; the lints use this to keep
    a stored term from peeling into a term that maps differently."""
    for p in sorted(wrappers["prefixes"], key=len, reverse=True):
        if text.startswith(p + " "):
            return entry_trim(text[len(p) + 1:])
    for s in sorted(wrappers["suffixes"], key=len, reverse=True):
        tail = s if s.startswith("-") else " " + s
        if text.endswith(tail):
            return entry_trim(text[:-len(tail)])
    return None


def peel_to_term(text, terms, wrappers):
    """The term a stored term peels to, peeling until a lookup hits, or None."""
    rest = peel(text, wrappers)
    while rest and rest not in terms:
        rest = peel(rest, wrappers)
    return rest or None


@functools.cache
def norm(x):
    return re.sub(r"\s+", " ", re.sub(r"[^a-z0-9']+", " ", fold(x))).strip()


def forms(w):
    f = {w, w + "s", w + "es", w + "ed", w + "d"}
    if w.endswith("y"):
        f |= {w[:-1] + "ies", w[:-1] + "ied"}
    return sorted(f, key=len, reverse=True)


@functools.cache
def phrase_re(phrase):
    return re.compile(r"(?<![a-z0-9'])(?:" + "|".join(map(re.escape, forms(phrase))) + r")(?![a-z0-9'])")


def spans(text, phrase):
    return [(m.start(), m.end()) for m in phrase_re(phrase).finditer(text)]


def hits(text, word, exceptions=()):
    t = norm(text)
    ex = [sp for e in exceptions for sp in spans(t, e)]
    return any(not any(x <= a and b <= y for x, y in ex) for a, b in spans(t, word))


def _name_term(x):
    """What a synonyms.json term in a dish name promises: every class all its ingredients carry, and one of the
    entry's own classes (meat: meat or poultry; nuts: peanut or tree nut), unless the first already gives one."""
    each = [set(INGS[i]["classes"]) for i in x["ingredients"] if i in INGS]
    every = set.intersection(*each) if each else set()
    return every, set() if every & set(x["classes"]) else set(x["classes"])


# obvious facts (owner direction 2026-12-11): NAME_TERMS holds each synonyms.json term that promises a class;
# LONGER_TERMS, the terms that hold it, which win in a name ("cow milk" is not "cow")
NAME_TERMS = {t: v for t, v in ((x["term"], _name_term(x)) for x in VOCAB["synonyms.json"]["synonyms"]) if any(v)}
LONGER_TERMS = {t: [u["term"] for u in VOCAB["synonyms.json"]["synonyms"] if u["term"] != t and hits(u["term"], t)]
                for t in NAME_TERMS}
NAME_TERM_EX = {(dish, x["term"]): x for x in VOCAB["sentinels.json"]["nameTermExceptions"] for dish in x["dishes"]}


# ---------------------------------------------------------------- derived statuses


def account_hint(i, absent_ok=True, covered=frozenset()):
    """The dish fields that can account for ingredient i in a hidden-rule group, from the same data the checks use:
    sometimes always; absentChecked unless the rule says noAbsentCheck; mayContain for the classes of i (its classes
    and its own mayContain) the dish does not yet cover, when none of them is NAMED_ONLY."""
    missing = (set(INGS.get(i, {}).get("classes", [])) | set(INGS.get(i, {}).get("mayContain", []))) - set(covered)
    ways = ["sometimes", "absentChecked"] if absent_ok else ["sometimes"]
    if missing and not missing & NAMED_ONLY:
        ways.append(f"mayContain {', '.join(sorted(missing))}")
    return " or ".join(ways)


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


def cuisine_defaults(d):
    """Cuisine -> its cuisineMayContain classes, for each of the dish's cuisines. A drink takes none: the defaults
    stand for the nuts and seeds a cuisine cooks with, and drinks are not cooked with them. A drink's own ingredients
    and equipment still count."""
    if d.get("course") == "drink":
        return {}
    return {c: MAYC.get(c, []) for c in sorted(set(strings(d.get("cuisines"))))}


def statuses(d, approved):
    """Status per class: adaptable > contains > mayContain > crossContact > absent (approved only) > unknown.
    A class is adaptable when every item that brings it (its classes or its own mayContain, listed or sometimes) is
    named in one adaptable entry's remove. Otherwise listed classes give contains; an ingredient's own mayContain,
    the classes and mayContain of a sometimes ingredient, authored and cuisine mayContain give mayContain
    (docs/engine-spec.md "Diet and allergen model")."""
    ings = [i for i in d.get("ingredients", []) if isinstance(i, str)]
    some = [i for i in d.get("sometimes", []) if isinstance(i, str)]
    entries = [set(a["remove"]) for a in d.get("adaptable", []) if isinstance(a, dict) and str_list(a.get("remove"))]
    contains = classes_of(ings)
    own_may = set(d.get("mayContain", [])).union(*cuisine_defaults(d).values())
    may = own_may | may_of(ings) | classes_of(some) | may_of(some)
    cross = set(d.get("crossContact", []))
    st = {}
    for c in CLASSES:
        sources = {i for i in ings + some if c in classes_of([i]) | may_of([i])}
        if sources and c not in own_may and any(sources <= e for e in entries):
            st[c] = "adaptable"
        elif c in contains:
            st[c] = "contains"
        elif c in may:
            st[c] = "mayContain"
        elif c in cross:
            st[c] = "crossContact"
        else:
            st[c] = "absent" if approved else "unknown"
    return st


def ok_statuses(preset):
    """Statuses a preset accepts. crossContact (shared fryer, grill, wok) fails only allergy presets; the app shows
    enums.json crossContactNotice for it. adaptable never passes (see ask_without)."""
    ok = {"absent"}
    if not preset["allergy"]:
        ok.add("crossContact")
    return ok


def passes(preset, st):
    ok = ok_statuses(preset)
    if any(st[c] not in ok for c in preset["excludes"]):
        return False
    return not any(st[a] not in ok and st[b] not in ok for a, b in preset.get("excludesTogether", []))


def eligible(d, preset_id):
    """Pass as if approved: the state the dish will be in once an allergen reviewer signs it off."""
    return passes(PRESETS[preset_id], statuses(d, True))


def without(d, ids):
    """The dish with ids taken out of ingredients and sometimes."""
    return dict(d, ingredients=[i for i in d.get("ingredients", []) if i not in ids],
                sometimes=[i for i in d.get("sometimes", []) if i not in ids])


def ask_without(d, preset_id):
    """The first adaptable entry whose removal alone makes the dish pass preset_id strictly (as if approved), or None.
    Only presets with adaptableAllowed (vegetarian, vegan) ask; a dish that passes already gets None. Lint makes every
    entry work alone (adaptable-pass), so a dish never needs two entries."""
    if not PRESETS[preset_id]["adaptableAllowed"] or eligible(d, preset_id):
        return None
    return next((a for a in d.get("adaptable", []) if eligible(without(d, a["remove"]), preset_id)), None)


def rule_matches(m, d, names, ings, cuisines):
    """A hidden rule's match: every field it has must hold for the dish."""
    return not (("cuisines" in m and not set(m["cuisines"]) & set(cuisines))
                or ("formats" in m and d.get("format") not in m["formats"])
                or ("courses" in m and d.get("course") not in m["courses"])
                or ("ingredientsAny" in m and not set(m["ingredientsAny"]) & set(ings))
                or ("nameKeywords" in m and not any(hits(n, k, m.get("exceptions", []))
                                                    for n in names for k in m["nameKeywords"])))


def equipment_matches(q, names):
    """An equipment rule matches on a name keyword outside its exceptions. Ingredients bring equipment through their
    equipment fact (inherited_equipment), not through the rule."""
    return any(hits(n, k, q.get("exceptions", [])) for n in names for k in q.get("nameKeywords", []))


def inherited_equipment(d):
    """Equipment rule id -> the first ingredient whose equipment fact brings it. Listed ingredients count, removable
    ones too (the kitchen still runs that fryer), and so do sometimes ingredients (some kitchens add them)."""
    out = {}
    for i in strings(d.get("ingredients")) + strings(d.get("sometimes")):
        for x in strings(INGS.get(i, {}).get("equipment")):
            out.setdefault(x, i)
    return out


def rule_shares(q, cuisines):
    """The classes an equipment rule shares for a dish of these cuisines: its base shares, then each cuisine's
    sharesByCuisine add-on (a Korean table grill also cooks egg and dairy), in class order."""
    extra = {c for cu in cuisines for c in q.get("sharesByCuisine", {}).get(cu, [])}
    return [c for c in CLASSES if c in set(q["shares"]) | extra]


def equipment_rules(d, names):
    """The equipment rules a dish's approval rests on: those in its equipment field or inherited from an ingredient,
    and those its names hit (the cross-check)."""
    used = set(strings(d.get("equipment"))) | set(inherited_equipment(d))
    return [q for q in EQUIPMENT if q["id"] in used or equipment_matches(q, names)]


def base_words(proteins, counter=None):
    """Words that name a dish's base protein (counterChoice baseWords). A dish with meat, poultry, fish or shellfish
    names one of those; any other dish names one of its proteins or a 'none' word (vegetable)."""
    keys = set(proteins) & FLESH or set(proteins) | {"none"}
    return sorted({w for k in keys for w in (counter or COUNTER)["baseWords"].get(k, [])})


def counter_matches(r, name, cuisines):
    """A counterChoice rule matches on the dish name alone (the words the diner reads and orders by)."""
    m = r["match"]
    return (not ("cuisines" in m and not set(m["cuisines"]) & set(cuisines))
            and any(hits(name, k, m.get("exceptions", [])) for k in m["nameKeywords"]))


def strings(x):
    return [v for v in x if isinstance(v, str)] if isinstance(x, list) else []


def reviewed_facts(d):
    """The dish as an allergen reviewer judges it: without its review record and its drawing facts."""
    return {k: v for k, v in d.items() if k not in NOT_REVIEWED}


def not_brought(shows, ingredients):
    """The groups of an art word's shows that a dish lacks: it needs every group, and any one id of a group is enough."""
    return [group for group in shows if not set(group) & set(ingredients)]


def check_art(d, err):
    """Rule art: how the picture is drawn, in the closed words of enums.json art. A word whose drawing shows a food
    names the ingredients that are that food (shows); only the dish's ingredients count, never its sometimes."""
    if "art" not in d:
        return
    art, words = d["art"], E["art"]
    if not isinstance(art, dict) or not art:
        return err("art", "art must be a non-empty object; leave it out when there is nothing to say")
    for k in sorted(art):
        if k not in words:
            err("art", f"unknown art key {k!r}")
        elif (word := next((w for w in words[k] if w["id"] == art[k]), None)) is None:
            err("art", f"unknown {k} {art[k]!r}")
        else:
            for group in not_brought(word.get("shows", []), strings(d.get("ingredients"))):
                err("art", f"{k} {art[k]!r} shows {' or '.join(group)}, which is not in ingredients")


def fingerprint(d):
    """sha256 over the facts an approval rests on: the dish's reviewed facts, every ingredient record it names, the
    hidden rules it matches, the equipment rules it states, inherits or matches (with the shares for its cuisines), its cuisines'
    defaults (none for a drink) and CHECKER_SCHEMA. Any other vocabulary edit (synonyms, classImplies, a rule the dish does not use, another
    cuisine's sharesByCuisine) leaves it alone."""
    names = strings([d.get("name")]) + strings(d.get("aliases"))
    ings, cus = strings(d.get("ingredients")), strings(d.get("cuisines"))
    named = set(ings) | set(strings(d.get("sometimes"))) | set(strings(d.get("absentChecked")))
    facts = {"schema": CHECKER_SCHEMA, "dish": reviewed_facts(d),
             "ingredients": {i: INGS.get(i) for i in sorted(named)},
             "rules": [r for r in RULES if rule_matches(r["match"], d, names, ings, cus)],
             "equipment": [dict({k: v for k, v in q.items() if k != "sharesByCuisine"}, shares=rule_shares(q, cus))
                           for q in equipment_rules(d, names)],
             "cuisineMayContain": cuisine_defaults(d)}
    return hashlib.sha256(json.dumps(facts, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
                          .encode("utf-8")).hexdigest()

def twin_errors(d):
    """Twins: an ingredient record that is a dish served on another plate (rice_and_peas beside jerk chicken) carries
    what that dish derives, so the side and the dish cannot drift apart. Its classes hold the dish's contains classes,
    its classes and mayContain together are exactly the dish's contains, mayContain and adaptable classes, and its
    equipment holds the dish's. "without" names the dish's own sides, served beside it rather than in it (hummus's
    pita). The dish's cuisine defaults stay out: the plate the side joins brings its own. An ingredient whose id is a
    dish's id (dashes as underscores) states its dish, or null when it names something else (the raw collard leaf).
    d: check_dish's checked fields, since statuses would crash on a malformed one."""
    did = d.get("id") if isinstance(d.get("id"), str) else ""
    out = []
    same = did.replace("-", "_")
    if same in INGS and "dish" not in INGS[same]:
        out.append(f'ingredient {same} has this dish\'s id; set its dish to {{"id": "{did}"}}, or to null when it '
                   "names something else")
    ings, some = strings(d.get("ingredients")), strings(d.get("sometimes"))
    for i in SIDE_OF.get(did, []):
        x = INGS[i]
        without = x["dish"].get("without", [])
        stray = sorted(set(without) - set(ings) - set(some))
        if stray:
            out.append(f"ingredient {i}: without names {', '.join(stray)}, which this dish does not list")
        side = dict(d, cuisines=[], ingredients=[j for j in ings if j not in without],
                    sometimes=[j for j in some if j not in without])
        st = statuses(side, True)
        contains = {c for c in CLASSES if st[c] == "contains"}
        held = {c for c in CLASSES if st[c] in ("contains", "mayContain", "adaptable")}
        k, m = set(x["classes"]), set(x.get("mayContain", []))
        if not contains <= k or k | m != held:
            out.append(f"ingredient {i} must carry what this dish derives: classes with "
                       f"{', '.join(c for c in CLASSES if c in contains) or 'nothing'}, and classes with mayContain "
                       f"exactly {', '.join(c for c in CLASSES if c in held) or 'nothing'}")
        lack = (set(strings(d.get("equipment"))) | set(inherited_equipment(side))) - set(x.get("equipment", []))
        if lack:
            out.append(f"ingredient {i}: equipment lacks {', '.join(sorted(lack))}, which this dish uses")
    return out


def twin_dish_errors(ings, dish_ids):
    """Each ingredient's dish names a dish of the catalogue (dish_ids: every planned dish id). A vocabulary check: main
    runs it against the real allocation, since self-test runs use a stand-in one."""
    return [f"ingredient {i}: dish {x['dish']['id']!r} is not a dish id" for i, x in sorted(ings.items())
            if isinstance(x.get("dish"), dict) and x["dish"]["id"] not in dish_ids]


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
                 "lamb": "meat", "goat": "meat", "other_meat": "meat", "fish": "fish", "shellfish": "shellfish", "egg": "egg",
                 "cheese": "dairy", "tofu": "soy"}
FLESH = {p for p, c in PROTEIN_CLASS.items() if c in NAMED_ONLY}  # proteins a no-meat or no-fish filter turns on


def is_num(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool)


def is_int(x):
    return isinstance(x, int) and not isinstance(x, bool)


DERIVE = object()  # lint_dish puts this in claims when a row has none; no JSON value can equal it


def str_list(x):
    return isinstance(x, list) and all(isinstance(v, str) for v in x)


def check_dish(d, cuisine, ship, err, ledger):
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
    check_art(d, err)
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
    if (d.get("course") == "drink") != ("alcoholic" in d):
        err("drink", "alcoholic is required on a drink and not allowed on a food")
    elif "alcoholic" in d:
        spirits = sorted(i for i in strings(d.get("ingredients")) if INGS.get(i, {}).get("beverageAlcohol"))
        if d["alcoholic"] is not bool(spirits):
            err("drink", f"alcoholic must be {'true' if spirits else 'false'}: "
                + (f"{', '.join(spirits)} is beverage alcohol" if spirits
                   else "no ingredient is beverage alcohol (ingredients.json beverageAlcohol)"))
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
    # sometimes: ingredients some kitchens add (a dip plated with the dish, oyster sauce in the marinade). Not in every
    # kitchen's version, so not listed; the dish gets mayContain for their classes and their own mayContain, or
    # adaptable when an adaptable entry names the id.
    so = d.get("sometimes", [])
    if not str_list(so) or len(set(so)) != len(so):
        err("sometimes", "sometimes must be a list of ingredient ids without repeats")
        so = []
    for i in so:
        if i not in INGS:
            err("sometimes", f"{i!r} is not in ingredients.json")
        elif i in ings:
            err("sometimes", f"{i!r} is listed; a listed ingredient is in the typical recipe, not sometimes")
        elif i in ab:
            err("sometimes", f"{i!r} is in both sometimes and absentChecked")
    so = [i for i in so if i in INGS and i not in ings]
    # sources: pages an editor read for a side plated with the dish. A side that is a dish of its own (rice and peas
    # beside jerk chicken) is easy to add from a recipe or a search snippet, so in sometimes it needs an entry of a kind
    # that proves a side (enums.json sourceKinds): a US restaurant's own menu showing the pair (side-source).
    srcs, proven = d.get("sources", []), set()
    if not isinstance(srcs, list):
        err("side-source", "sources must be a list")
        srcs = []
    for s in srcs:
        if (not isinstance(s, dict) or set(s) != SOURCE_KEYS or not str_list(s["for"]) or not s["for"]
                or len(set(s["for"])) != len(s["for"]) or not isinstance(s["source"], str)):
            err("side-source", "each sources entry is {kind, for: [ids], source}; for holds no repeats")
            continue
        kind = SOURCE_KINDS.get(s["kind"])
        if kind is None:
            err("side-source", f"source kind {s['kind']!r} is not in enums.json sourceKinds")
        elif not re.search(r"https?://\S", s["source"]):
            err("side-source", f"a {s['kind']} source names the place, its city and state, and the address of the page read")
        elif kind["provesSide"]:
            proven |= set(s["for"])
        for i in s["for"]:
            if i not in ings and i not in so:
                err("side-source", f"sources names {i!r}, which the dish neither lists nor has in sometimes")
    for i in so:
        if isinstance(INGS[i].get("dish"), dict) and i not in proven:
            err("side-source", f"{i!r} is the dish {INGS[i]['dish']['id']} served beside this one; name it in a sources "
                f"entry of a kind that proves a side ({SIDE_KINDS})")
    ad = d.get("adaptable", [])
    if not isinstance(ad, list):
        err("adaptable", "adaptable must be a list")
        ad = []
    removed, entries, flagged = [], [], set()  # entries: each entry's ids; flagged: ids a per-id rule reported
    plated = set()  # ids an atPlating ask removes: added at plating, so they answer no hidden rule
    for a in ad:
        if (not isinstance(a, dict) or not ADAPTABLE_KEYS <= set(a) <= ADAPTABLE_KEYS | {"sources"}
                or not all(str_list(a[k]) and a[k] and len(set(a[k])) == len(a[k]) for k in {"remove", "sources"} & set(a))
                or not all(isinstance(a[k], str) and a[k].strip() for k in ("ask", "note"))):
            err("adaptable", "each adaptable entry is {remove: [ids], ask, note}, plus sources: [strings] when the ask "
                "needs them; lists hold no repeats")
            continue
        rs, ask, src = a["remove"], ASKS.get(a["ask"]), a.get("sources", [])
        removed += rs
        if ask and ask["atPlating"]:
            plated |= set(rs)
        entries.append(rs)
        if ask is None:
            err("adaptable-ask", f"ask {a['ask']!r} is not in enums.json asks")
        elif not ask["minSources"] and src:
            err("adaptable-ask", f"{a['ask']} takes no sources")
        elif len(src) < ask["minSources"] or not all(re.search(r"https?://\S", s) for s in src):
            err("adaptable-ask", f"{a['ask']} needs {ask['minSources']} sources: different US restaurants (a chain "
                "counts once), each with its city and the address of its own menu or site showing the whole version")
        elif len(rs) > 1 and not ask["manyItems"]:
            err("adaptable-ask", f"{a['ask']} removes one item; give each item its own entry")
        for r in rs:
            if r not in ings and r not in so:
                err("adaptable-missing", f"adaptable removes {r!r}, which the dish neither lists nor has in sometimes")
            elif INGS.get(r, {}).get("base") and not (ask or {}).get("allowsBase"):
                err("adaptable-base", f"{r!r} is a base ingredient (cooked in); a cook cannot leave it off, only a "
                    f"{BASE_ASKS} can go without it")
            elif not (classes_of([r]) | may_of([r])) & ADAPT_CLASSES:
                err("adaptable-diet-only", f"removing {r!r} does not help vegetarian or vegan; adaptable never helps an "
                    "allergy")
            else:
                continue
            flagged.add(r)
    if len(set(removed)) != len(removed):
        err("adaptable", "an ingredient is removed twice")
    # mayContain: some kitchens' recipe has the class. crossContact: shared equipment. Neither repeats a derived class.
    fixed = [i for i in ings if i not in removed]
    derived = {}  # class -> why the dish already has it
    for c in may_of(fixed):
        derived[c] = "an ingredient's own mayContain"
    so_fixed = [i for i in so if i not in removed]
    for c in classes_of(so_fixed) | may_of(so_fixed):
        derived[c] = "given by a sometimes ingredient"
    for cs in cuisine_defaults(dict(d, cuisines=cu_list)).values():
        for k in cs:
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
    for c in mc:
        if c in NAMED_ONLY:
            err("may-contain-named", f"mayContain {c!r}: name the ingredient some kitchens add in sometimes")
    for c in sorted(set(mc) & set(cc)):
        err("cross-contact", f"{c!r} is in both mayContain and crossContact; keep it in mayContain only")
    # statuses read only fields checked above, so a malformed dish reports errors instead of crashing
    clean = {"course": d.get("course"), "ingredients": ings, "cuisines": cu_list, "mayContain": mc, "crossContact": cc,
             "sometimes": so, "adaptable": [{"remove": rs} for rs in entries]}
    st_full = statuses(clean, True)
    for c in CLASSES:
        for need in sorted(IMPLIES.get(c, ())):
            if RANK[st_full[need]] < RANK[st_full[c]]:
                err("implied-class", f"{c!r} is {st_full[c]} but {need!r} is {st_full[need]}; every {c} is also {need} "
                    "(enums.json classImplies)")
    # adaptable: each entry alone must make the dish pass a preset that asks (adaptableAllowed): ask_without shows one
    # entry, so an entry that helps only beside another never shows. Every id of an entry must be needed for that.
    # crossContact may name a class a removable item brings (the kitchen holds the item but cooks on the same grill):
    # the status stays adaptable, and after the removal the asking preset judges the class as crossContact.
    fails = [p for p in PRESETS if PRESETS[p]["adaptableAllowed"] and not passes(PRESETS[p], st_full)]
    for rs in entries:
        if any(r in flagged for r in rs):
            continue
        helps = [p for p in fails if eligible(without(clean, rs), p)]
        if not helps:
            err("adaptable-pass", f"with only {', '.join(rs)} removed the dish still fails {' and '.join(fails)}; "
                "another ingredient or entry keeps the classes")
            continue
        for r in rs if len(rs) > 1 else ():
            if all(eligible(without(clean, [x for x in rs if x != r]), p) for p in helps):
                err("adaptable-no-effect", f"{r!r} is not needed: without it the entry still passes {', '.join(helps)}")
    cl = d.get("claims", [])
    if cl is DERIVE:  # lint_dish on a row without claims: claims are what the ingredients derive
        cl = [p for p in PRESETS if passes(PRESETS[p], st_full)]
    if not str_list(cl) or len(set(cl)) != len(cl):
        err("claims", "claims must be a list of preset ids without repeats")
        cl = []
    for c in cl:
        if c not in PRESETS:
            err("enum", f"claim {c!r} is not a preset id")
        elif not passes(PRESETS[c], st_full):
            ok = ok_statuses(PRESETS[c])
            bad = [f"{k} ({st_full[k]})" for k in PRESETS[c]["excludes"] if st_full[k] not in ok]
            bad += ["+".join(p) + " (" + "+".join(st_full[k] for k in p) + ")"
                    for p in PRESETS[c].get("excludesTogether", []) if all(st_full[k] not in ok for k in p)]
            err("claims", f"claims {c} but the dish has {', '.join(bad)}")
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
    if isinstance(name, str) and (shown := spell_term(name.lower()))[1:] != name[1:]:
        err("name-spelling", f"name is {name!r} but a title would write the same words as {shown!r}; use that "
            "spelling, or add the word to termSpellings in enums.json")
    srch = d.get("search")
    stexts = []
    if not isinstance(srch, dict) or set(srch) != SEARCH_KEYS:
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
        if norm(x) in OTHER_DISH_NAMES:
            err("other-dish-name", f"{where} {x!r} names another dish ({OTHER_DISH_NAMES[norm(x)]}); every name a diner "
                "may use must name this dish")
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

    # obvious facts (owner direction 2026-12-11; README "What the catalogue promises"), checked apart from the preset
    # rules so a preset or status change cannot loosen them. A dish whose ingredients give meat, poultry, fish or
    # shellfish never passes or claims vegetarian or vegan; when its protein is one of them, no ask-without passes it
    # either, since the protein is the dish. A name or alias that says a synonyms.json term carries what the term
    # promises (NAME_TERMS) as contains, adaptable or mayContain, unless sentinels.json nameTermExceptions declares the miss.
    prs = d.get("proteins") if str_list(d.get("proteins")) else []
    flesh = sorted(have & NAMED_ONLY)
    flesh_proteins = sorted(set(prs) & FLESH)
    for p in ("vegetarian", "vegan") if flesh or flesh_proteins else ():
        if p in cl or passes(PRESETS[p], st_full) or (flesh_proteins and ask_without(clean, p) is not None):
            err("obvious-flesh", f"the dish has {', '.join(flesh + flesh_proteins)}, so it never passes {p}")
    carried = {c for c, x in st_full.items() if x in ("contains", "adaptable", "mayContain")}
    name_texts = [(w, x) for w, x in texts if w != "blurb"]
    used_nt = set()
    for t, (every, one_of) in NAME_TERMS.items():
        found = [w for w, x in name_texts if hits(x, t, LONGER_TERMS[t])]
        miss = sorted(every - carried) + ([" or ".join(sorted(one_of))] if one_of and not one_of & carried else [])
        if found and miss and (d.get("id"), t) in NAME_TERM_EX:
            used_nt.add(t)
        elif found and miss:
            err("name-term", f"{found[0]} says {t!r}, so the dish carries {', '.join(miss)} (contains, adaptable or "
                "mayContain); list the ingredient, or declare the miss in sentinels.json nameTermExceptions")
    for t in sorted(t for dish, t in NAME_TERM_EX if dish == d.get("id") and t not in used_nt):
        err("name-term-exception", f"sentinels.json nameTermExceptions holds {t!r} for this dish, which no name or "
            "alias needs now; drop it")

    # hidden-ingredient rules. A group passes when the dish lists one of its ids, or when each id is accounted for:
    # named in sometimes, or in absentChecked, or every class the id contains or may contain (its classes and its own
    # mayContain) is a contains or mayContain status of the dish, from any source (fixed ingredients, sometimes, the
    # dish's mayContain, an ingredient's own mayContain, cuisine defaults). An adaptable class does not count: the
    # diner may have the item taken out. An id with no classes (vegetable_oil) is covered only by naming it. A rule with
    # noAbsentCheck names ingredients that define the dish, so absentChecked accounts for none of its ids: a kitchen
    # that leaves one out makes a variant, which goes in sometimes. A sometimes id is never "listed": the group's
    # other ids must still be accounted for. A leave_off item is added at plating, and a rule asks about what is
    # cooked in, so an item an atPlating ask removes (leave_off) answers no rule, listed or in sometimes. A dish lists
    # its own side record (SIDE_OF: refried-beans lists refried_beans), since that record is the dish on another plate.
    # A cuisineOnly id (hidden-ingredients.json cuisineIds) is accounted for in a dish of none of its cuisines: no
    # other kitchen buys that product, so the rule does not ask about it there.
    # accountingExceptions (hidden-ingredients.json) holds dishes allowed past named classes of one record, while a
    # twin stock, a coarse record or a pending review ruling is settled. An exception is in use when it is what accounts
    # for the id in a group that is not listed; it stays in use while the group fails for another id. An unused one fails.
    names = [x for _, x in name_texts]
    listed = set(ings) - plated
    if isinstance(d.get("id"), str):
        listed |= set(SIDE_OF.get(d["id"], []))
    covered = {c for c, s in st_full.items() if s in ("contains", "mayContain")}
    used_ex = set()

    def accounted(i, absent_ok):
        if (absent_ok and i in ab) or (i in so and i not in plated):
            return True
        if i in CUISINE_ONLY and not CUISINE_ONLY[i] & set(cu_list):
            return True
        k = set(INGS.get(i, {}).get("classes", [])) | set(INGS.get(i, {}).get("mayContain", []))
        if not k:
            return False
        missing = k - covered
        x = ACC_EX.get((d.get("id"), i))
        if missing and x and missing <= set(x["classes"]):
            used_ex.add(i)
            return True
        return not missing
    for r in RULES:
        if not rule_matches(r["match"], d, names, ings, cu_list):
            continue
        absent_ok = not r.get("noAbsentCheck")
        for g in r["require"]:
            if set(g) & listed:
                continue
            oks = [accounted(i, absent_ok) for i in g]  # every id, so each exception in use is marked
            if all(oks):
                continue
            fixes = "; ".join(f"{i}: {account_hint(i, absent_ok, covered)}" for i, ok in zip(g, oks) if not ok)
            held = sorted(set(g) & plated)
            why = f"; {', '.join(held)} is added at plating, so it answers no rule" if held else ""
            err(f"hidden:{r['id']}", f"list one of {', '.join(g)}; otherwise account for each ({fixes}){why} "
                f"({r['why']})")
    for i in sorted(i for dish, i in ACC_EX if dish == d.get("id") and i not in used_ex):
        err("hidden-exception", f"hidden-ingredients.json accountingExceptions holds {i} for this dish, which no "
                "rule needs now; drop it")
    # cuisine ids (hidden-ingredients.json cuisineIds): in these cuisines the kitchen's own product replaces the generic
    # record, which lacks classes that product carries
    for x in CUISINE_IDS:
        if set(x["cuisines"]) & set(cu_list) and x["replaces"] in ings + so:
            err("cuisine-id", f"{x['replaces']} in a {'/'.join(x['cuisines'])} dish: use {x['id']} ({x['why']})")
        elif x.get("cuisineOnly") and not set(x["cuisines"]) & set(cu_list) and x["id"] in ings + so + ab:
            err("cuisine-id", f"{x['id']} is a {'/'.join(x['cuisines'])} kitchen's product (cuisineOnly): a dish of "
                f"another cuisine names {x['replaces']} or nothing")

    # equipment rules (hidden-ingredients.json equipmentRules). A dish states the shared equipment it is cooked on in
    # equipment, or inherits it from an ingredient's equipment fact (bara -> fryer). It carries every class the rule
    # says that equipment shares (in its recipe or in crossContact), and states anything else it cooks in
    # crossContact, or names the rule in crossContactChecked, with the classes it cleared, once a reviewer found nothing
    # to add. The cleared classes must equal the rule's current shares, so widening a rule reopens every check mark.
    # Name keywords stay as a cross-check: a rule they hit must be among the dish's equipment.
    eq = d.get("equipment", [])
    if not str_list(eq) or len(set(eq)) != len(eq):
        err("equipment", "equipment must be a list of equipment rule ids without repeats")
        eq = []
    inherited = inherited_equipment({"ingredients": ings, "sometimes": so})
    for x in eq:
        if x not in EQUIPMENT_IDS:
            err("equipment", f"unknown equipment rule {x!r}")
        elif x in inherited:
            err("equipment", f"{x!r} comes from the ingredient {inherited[x]}; remove it here")
    used = set(eq) | set(inherited)
    cx = d.get("crossContactChecked", {})
    if not isinstance(cx, dict) or not all(str_list(v) for v in cx.values()):
        err("cross-contact-checked", "crossContactChecked must map each equipment rule id to the classes it cleared")
        cx = {}
    for x in cx:
        if x not in EQUIPMENT_IDS:
            err("cross-contact-checked", f"unknown equipment rule {x!r}")
    for q in EQUIPMENT:
        hit = q["id"] in used
        if equipment_matches(q, names) and not hit:
            err(f"equipment:{q['id']}", f"the name says {q['id']}; add {q['id']!r} to equipment "
                f"({q['why']})")
        shares = rule_shares(q, cu_list)
        lack = [c for c in shares if st_full[c] == "absent"] if hit else []
        if lack:
            err(f"equipment:{q['id']}", f"the {q['id']} also cooks {', '.join(lack)}; add to crossContact ({q['why']})")
        if hit and not cc and q["id"] not in cx:
            err(f"equipment:{q['id']}", f"set crossContact for what else the {q['id']} cooks, or put {q['id']!r} in "
                f"crossContactChecked when the dish already carries it all ({q['why']})")
        elif q["id"] in cx:
            if not hit:
                err("cross-contact-checked", f"{q['id']!r} is not in this dish's equipment; remove it")
            elif set(shares) & set(cc):
                # crossContactChecked says the recipe already carries all the equipment shares; a shared class held
                # only as crossContact says the equipment is shared, which a typical kitchen's equipment is
                err("cross-contact-checked", f"{q['id']!r} is checked, yet crossContact holds "
                    f"{', '.join(sorted(set(shares) & set(cc)))}, which the {q['id']} shares; remove the check mark")
            elif cx[q["id"]] != shares:
                err("cross-contact-checked", f"the {q['id']} check mark clears {json.dumps(cx[q['id']])}, but the rule "
                    f"shares {json.dumps(shares)} for this dish's cuisines; check the dish against the rule again and "
                    f"write {json.dumps(shares)}")

    # composites: a name that says a base ingredient (sauce, stock, dough, fat) lists it, unless the dish already
    # carries every class the composite brings, its own mayContain included
    have_st = {c for c in CLASSES if st_full[c] in ("contains", "mayContain")}
    flat = [norm(n) for n in names]
    for i in BASE_IDS:
        if i in ings or i in ab or i in so:
            continue
        x = INGS[i]
        if not any(hits(n, w) for n in flat for w in {norm(x["name"]), i.replace("_", " ")}):
            continue
        k = (set(x["classes"]) | set(x.get("mayContain", []))) - {"animal_product"}
        if not k or not k <= have_st:
            err("composite", f"the name says {x['name']!r}; list {i}, whose usual recipe the parts do not carry")
    for m in twin_errors(dict(clean, id=d.get("id"), equipment=d.get("equipment"))):
        err("twin", m)

    # proteins agree with ingredients
    pr = d.get("proteins", []) if str_list(d.get("proteins")) else []
    if "none" in pr and len(pr) > 1:
        err("proteins", "'none' cannot sit with other proteins")
    for p in pr:
        c = PROTEIN_CLASS.get(p)
        if c and c not in have:
            err("proteins", f"protein {p!r} but no ingredient gives {c}")

    # counter choice (hidden-ingredients.json counterChoice): where the counter asks which protein, a record that
    # passes a filter some offered protein would fail says its own protein in the name, so the diner orders the plate
    # the filter judged; a record with no meat or fish also says it in the search term, so Yelp finds a place that
    # makes that version (README "Base order")
    term = srch["term"] if isinstance(srch, dict) and isinstance(srch.get("term"), str) else ""
    for r in COUNTER["rules"]:
        open_ = [p for p in r["offers"] if st_full[PROTEIN_CLASS[p]] not in ("contains", "mayContain")]
        if not open_ or not counter_matches(r, name, cu_list):
            continue
        words = base_words(pr)
        for where, x in [("name", name)] + ([] if set(pr) & FLESH else [("search.term", term)]):
            if not any(hits(x, w) for w in words):
                err(f"counter-choice:{r['id']}", f"{where} must say this record's protein ({', '.join(words) or 'none'}); "
                    f"the counter also offers {', '.join(open_)} ({r['why']})")

    # sanity
    temp = at.get("temp") if isinstance(at, dict) else None
    if is_int(temp):
        if d.get("format") in ("soup", "noodle_soup") and temp < 3 and not any(hits(n, w) for n in names for w in COLD_WORDS):
            err("soup-temp", "soups need temp 3 or more; a cold soup must say cold or chilled in its name or aliases")
        frozen = (bool(FROZEN_INGS & set(ings)) or any(hits(n, w) for n in names for w in FROZEN_WORDS)) and not any(
            hits(n, w) for n in names for w in HOT_WITH_ICE_CREAM)
        if d.get("course") in ("dessert", "drink") and frozen and temp != 0:
            err("frozen-temp", "frozen desserts and drinks need temp 0")

    # review (README "Approval")
    rv = d.get("review")
    if not isinstance(rv, dict) or set(rv) != set(REVIEW_KEYS):
        return err("review", "review must be {" + ", ".join(REVIEW_KEYS) + "}")
    bad = []
    if rv["status"] not in ("draft", "approved"):
        bad.append("review.status must be draft or approved")
    if rv["commit"] is not None and not (isinstance(rv["commit"], str) and COMMIT.match(rv["commit"])):
        bad.append("review.commit must be a git commit id (7 to 40 lower-case hex digits) or null")
    if rv["fingerprint"] is not None and not (isinstance(rv["fingerprint"], str) and SHA256.match(rv["fingerprint"])):
        bad.append("review.fingerprint must be 64 lower-case hex digits or null")
    for k in ("allergenReview", "panel"):
        if rv[k] is not None and not (isinstance(rv[k], str) and rv[k].strip()):
            bad.append(f"review.{k} must be an id or null")
    if rv["status"] == "approved" and not bad and (rv["commit"] is None or rv["fingerprint"] is None):
        bad.append("an approved dish records its commit and fingerprint; approve with --approve")
    for m in bad:
        err("review", m)
    if rv["status"] == "approved" and not bad:
        for rule, m in approval_errors(d, rv, ledger):
            err(rule, m)
    if ship and rv["status"] != "approved":
        err("review-approved", "shipped dishes must be approved")


def approval_errors(d, rv, ledger):
    """(rule, message) for each approval condition the dish fails under review record rv: its facts are the ones
    approved, and an allergen review covered it and left no open finding. The panel is no approval condition (owner
    direction 2026-12-11); a record that names a run, from an approval before that, must still hold against it."""
    fp, did = fingerprint(d), d["id"]
    if rv["fingerprint"] != fp:  # the other conditions are judged again once the dish is reviewed
        return [("review-stale", "the dish, an ingredient it names, a rule it matches or a cuisine default changed "
                 "since approval; run --demote-stale and review it again")]
    out = []
    opened = sorted(f["id"] for f in ledger["findings"] if f["dish"] == did and f["status"] == "open")
    if opened:
        out.append(("review-findings", "open findings in reviews/findings.json: " + ", ".join(opened)))
    r = ledger["reviews"].get(rv["allergenReview"])
    if not r or not reviewed_at(r, did, fp):
        out.append(("review-findings", f"allergenReview {rv['allergenReview']!r} is not an allergen review of this "
                    "dish's current facts in reviews/findings.json"))
    if rv["panel"] is None:
        return out
    res, newest = ledger["results"].get((did, rv["panel"])), newest_run(did, ledger)
    stale = prompt_problem(d, fp, newest, ledger) if newest else None
    if not res or res["result"] != "pass" or res["fingerprint"] != fp:
        out.append(("review-panel", f"panel run {rv['panel']!r} has no pass for this dish's current facts in "
                    "reviews/panel.json"))
    elif rv["panel"] != newest:
        out.append(("review-panel", f"panel run {rv['panel']!r} is not the newest run that judged the dish; "
                    f"{newest!r} is"))
    elif stale:
        out.append(("review-panel", stale))
    elif res["scorer"] != scorer_sha():
        out.append(("review-panel", f"panel run {rv['panel']!r} scored the dish with other scoring code; run "
                    f"panel.py score --run {rv['panel']} --rescore"))
    return out


def approval_record(d, ledger):
    """The review --approve writes (commit aside) and the conditions it fails: the latest allergen review that covers
    the dish. It names no panel run: the panel is no approval condition."""
    did, fp = d["id"], fingerprint(d)
    reviews = sorted((r["date"], r["id"]) for r in ledger["reviews"].values() if reviewed_at(r, did, fp))
    rv = {"status": "approved", "commit": None, "fingerprint": fp,
          "allergenReview": reviews[-1][1] if reviews else None, "panel": None}
    return rv, [m for _, m in approval_errors(d, rv, ledger)]


def newest_run(did, ledger):
    """The newest panel run with a result for the dish (panel.json lists runs in the order they start). A panel pass
    counts only from it, so an older pass never outlives a later run's findings."""
    return next((run for run in reversed(list(ledger["runs"])) if (did, run) in ledger["results"]), None)


def prompt_problem(d, fp, run, ledger):
    """Why panel run `run` no longer speaks for dish d at fingerprint fp, or None: reviews/prompts.json does not list
    the run's judge prompt, or a prompt listed after it has a re-judge scope that covers the dish."""
    hashes = [p["sha256"] for p in ledger["prompts"]]
    used = ledger["runs"][run]["prompt"]
    if used not in hashes:
        return f"panel run {run!r} used a judge prompt that reviews/prompts.json does not list"
    later = [p["id"] for p in ledger["prompts"][hashes.index(used) + 1:]
             if any(scope_covers(s, d, fp, ledger) for s in p["rejudge"])]
    return (f"judge prompt {later[0]!r}, newer than panel run {run!r}'s, sends the dish back to the judges"
            if later else None)


def scope_covers(s, d, fp, ledger):
    """Whether re-judge scope entry s covers dish d at fingerprint fp. dishes: the dish is listed. counterChoice: a
    counterChoice rule matches the name or an alias (judges read both). changedSince: no allergen review of that round
    (ids <round>-<cuisine>) holds the dish's current facts, so the dish was added or changed after it. An unknown kind
    covers every dish, as all does; check_ledger reports it."""
    k = s.get("kind")
    if k == "dishes":
        return d["id"] in s.get("dishes", [])
    if k == "counterChoice":
        names, cus = strings([d.get("name")]) + strings(d.get("aliases")), strings(d.get("cuisines"))
        return any(counter_matches(r, n, cus) for r in COUNTER["rules"] for n in names)
    if k == "changedSince":
        return not any(rid.startswith(f"{s.get('round')}-") and reviewed_at(r, d["id"], fp)
                       for rid, r in ledger["reviews"].items())
    return True


def reviewed_at(r, did, fp):
    """An allergen review covers a dish only at the fingerprint it recorded: a later change to the dish's facts needs
    a reviewer again (reviews/README.md, "The allergen round")."""
    return r["kind"] == "allergen" and {"dish": did, "fingerprint": fp} in r["dishes"]

# ---------------------------------------------------------------- review ledger (reviews/README.md)


REVIEWS = os.path.join(CAT, "reviews")
JUDGE_PROMPT = os.path.join(REVIEWS, "judge-prompt.md")


def render(path):
    """A reviewer prompt as its reader sees it: the file with {classes} filled from enums.json."""
    with open(path, encoding="utf-8") as f:
        text = f.read()
    classes = "\n".join(f"- `{c['id']}` ({c['label']}): {c['covers']}" for c in E["allergenClasses"])
    return text.replace("{classes}", classes)


def render_prompt():
    """The judge prompt as judges read it: reviews/judge-prompt.md rendered."""
    return render(JUDGE_PROMPT)


@functools.lru_cache(maxsize=None)
def prompt_sha():
    """sha256 of the rendered judge prompt. reviews/prompts.json lists each prompt by this hash with the dishes it
    sends back to the judges; a change to the prompt or the class list needs a new entry there (review-ledger)."""
    return hashlib.sha256(render_prompt().encode("utf-8")).hexdigest()

# The panel scorer (tools/panel.py score). It lives here because approval pins it: a result counts only when it was
# scored by the current code (review-panel), so a scorer change sends every result back to be scored again.


AT_RISK = ("absent", "crossContact")  # our statuses that pass some preset a judge's answer would fail


def allergy_classes():
    out = set()
    for p in PRESETS.values():
        if p["allergy"]:
            out |= set(p["excludes"]) | {c for pair in p.get("excludesTogether", []) for c in pair}
    return out


def tier(ours, answers, allergy):
    """1: every judge says contains or some_kitchens. 2: a judge says contains. 3: a judge says shared_equipment on an
    allergy class we call absent. 4: any other judge claim against us; listed, no finding. 0: no disagreement.
    Tiers 1 to 3 open a finding. Only cells we let through some preset (AT_RISK) are scored."""
    if ours not in AT_RISK:
        return 0
    heavy = [a in ("contains", "some_kitchens") for a in answers]
    if all(heavy):
        return 1
    if "contains" in answers:
        return 2
    if ours == "absent" and allergy and "shared_equipment" in answers:
        return 3
    if any(heavy) or (ours == "absent" and "shared_equipment" in answers):
        return 4
    return 0


def over_block(ours, answers):
    """We say contains and every judge says absent: a note for the editor, never a finding."""
    return ours == "contains" and all(a == "absent" for a in answers)


@functools.lru_cache(maxsize=None)
def scorer_sha():
    """sha256 of the scoring code: the three functions above and AT_RISK."""
    import inspect
    src = "\n".join(inspect.getsource(f) for f in (tier, over_block, allergy_classes)) + repr(AT_RISK)
    return hashlib.sha256(src.encode("utf-8")).hexdigest()


REVIEW_KINDS = ("allergen", "editor")
FINDING_STATES = ("open", "held", "closed")
PINS = tuple(k for k, r in sorted(RANK.items(), key=lambda kv: -kv[1]) if r > 0)  # statuses a held finding may pin
FINDING_NOTES = ("searched",)  # finding fields a rejection reason may require in its needs
WANT_NOTE = re.compile(r"Wants (\w+): ")  # an allergen finding's note opens with the status the reviewer asked for


def want_note(want, note):
    """The note an allergen finding records: the asked-for status (one of PINS, or none) first, then the reason."""
    return (f"Wants {want}: " if want else "") + note


def want_of(note):
    """The status want_note put at the start of a note, or None."""
    m = WANT_NOTE.match(note)
    return m[1] if m else None
LEDGER_SHAPES = {
    "findings.json": {
        "version": int,
        "rejectionReasons": [{"id": str, "means": str, "?classes": [(str, None), ...], "?needs": [str, ...],
                              "?dietOnly": bool}, ...],
        "reviews": [{"id": str, "kind": str, "date": str, "by": str, "dishes": [{"dish": str, "fingerprint": (str, None)}],
                     "note": str}],
        "findings": [{"id": str, "dish": str, "class": (str, None), "source": str, "status": str, "note": str,
                      "resolution": (str, None), "commit": (str, None), "?pin": str, "?reason": str,
                      "?searched": [str, ...]}]},
    "panel.json": {
        "version": int,
        "runs": [{"id": str, "date": str, "judges": [{"model": str, "vendor": str}], "prompt": str, "scorer": str,
                  "note": str}],
        "results": [{"dish": str, "run": str, "input": str, "fingerprint": str, "scorer": str, "result": str}]},
    "prompts.json": {
        "version": int,
        "prompts": [{"id": str, "sha256": str, "date": str, "changed": str,
                     "rejudge": [{"kind": str, "?dishes": [str, ...], "?round": str}]}, ...]},
}
EMPTY_LEDGER = {"reasons": {}, "reviews": {}, "findings": [], "runs": {}, "results": {}, "prompts": []}
# A judge prompt's re-judge scope (reviews/prompts.json): the kinds of entry, each with the fields it takes.
REJUDGE_KINDS = {"all": (), "dishes": ("dishes",), "counterChoice": (), "changedSince": ("round",)}


def load_ledger(folder, emit):
    """The review ledger in folder (None: an empty one). Each fault is emitted; a file with a shape fault counts as
    empty, so no approval rests on it."""
    led = copy.deepcopy(EMPTY_LEDGER)
    if folder is None:
        return led
    for name, shape in LEDGER_SHAPES.items():
        path = os.path.join(folder, name)
        try:
            data = read_json(path)
        except (OSError, ValueError) as ex:
            emit(f"{path}: -: review-ledger: cannot read: {ex}")
            continue
        faults = shape_faults(data, shape)
        for p, w in faults:
            emit(f"{path}: -: review-ledger: {p or '(file)'}: {w}")
        if faults:
            continue
        if name == "findings.json":
            led["reasons"] = {r["id"]: r for r in data["rejectionReasons"]}
            led["reviews"] = {r["id"]: r for r in data["reviews"]}
            led["findings"] = data["findings"]
            continue
        if name == "prompts.json":
            led["prompts"] = data["prompts"]
            continue
        led["runs"] = {r["id"]: r for r in data["runs"]}
        for r in data["results"]:
            if (r["dish"], r["run"]) in led["results"]:
                emit(f"{path}: {r['dish']}: review-ledger: two results for run {r['run']!r}")
            led["results"][(r["dish"], r["run"])] = r
    return led


def check_ledger(led, folder, known, clean, emit):
    """Ledger rules that need the dishes: known is every dish id the ledger may name, clean the loaded dishes without
    errors by id. A held finding pins its class at a status; the dish's status for the class may not rank below it:
    an open question never loosens a verdict."""
    fpath, ppath, qpath = (os.path.join(folder or "reviews", n) for n in LEDGER_SHAPES)

    def err(path, who, rule, msg):
        emit(f"{path}: {who}: {rule}: {msg}")
    for r in led["reviews"].values():
        if r["kind"] not in REVIEW_KINDS:
            err(fpath, r["id"], "review-ledger", f"kind must be one of {', '.join(REVIEW_KINDS)}")
        if not DATE.match(r["date"]):
            err(fpath, r["id"], "review-ledger", "date must be YYYY-MM-DD")
        covered = [c["dish"] for c in r["dishes"]]
        for x in sorted(set(covered) - known):
            err(fpath, r["id"], "review-ledger", f"unknown dish {x!r}")
        if not covered or len(set(covered)) != len(covered):
            err(fpath, r["id"], "review-ledger", "a review lists one dish or more, each once")
        if r["kind"] == "allergen" and not all(c["fingerprint"] and SHA256.match(c["fingerprint"]) for c in r["dishes"]):
            err(fpath, r["id"], "review-ledger", "an allergen review records each dish's fingerprint (sha256)")
    for r in led["reasons"].values():
        if not re.fullmatch(r"[a-z][a-z_]*", r["id"]) or not r["means"].strip():
            err(fpath, r["id"], "review-ledger", "a rejection reason has a snake_case id and says what it means")
        if set(r.get("classes", [])) - set(CLASSES) - {None}:
            err(fpath, r["id"], "review-ledger", "classes lists class ids, or null for a finding on no class")
        if set(r.get("needs", [])) - set(FINDING_NOTES):
            err(fpath, r["id"], "review-ledger", f"needs lists finding fields among {', '.join(FINDING_NOTES)}")
        if r.get("dietOnly") and ("classes" not in r or set(r["classes"]) & allergy_classes()):
            err(fpath, r["id"], "review-ledger", "a dietOnly reason lists its classes, none of them a class an allergy "
                "preset excludes: an allergen is never closed as kitchen practice")
    sources = set(led["reviews"]) | set(led["runs"])
    for f in led["findings"]:
        who, st, pin = f["id"], f["status"], f.get("pin")
        if f["dish"] not in known:
            err(fpath, who, "review-ledger", f"unknown dish {f['dish']!r}")
        if f["class"] is not None and f["class"] not in CLASSES:
            err(fpath, who, "review-ledger", f"unknown class {f['class']!r}")
        if f["source"] not in sources:
            err(fpath, who, "review-ledger", f"source {f['source']!r} names no review in findings.json or run in panel.json")
        if st not in FINDING_STATES:
            err(fpath, who, "review-ledger", f"status must be one of {', '.join(FINDING_STATES)}")
        elif st == "closed" and not (f["resolution"] and f["resolution"].strip() and f["commit"] and COMMIT.match(f["commit"])):
            err(fpath, who, "review-ledger", "a closed finding records its resolution and the commit that made it")
        elif st != "closed" and (f["resolution"] is not None or f["commit"] is not None):
            err(fpath, who, "review-ledger", "only a closed finding has a resolution and commit")
        reason = led["reasons"].get(f.get("reason"), {})
        if "reason" in f and (st != "closed" or f["reason"] not in led["reasons"]):
            err(fpath, who, "review-ledger", "a reason marks a closed finding the editor rejected; it is one of "
                + ", ".join(sorted(led["reasons"])))
        elif f["class"] not in reason.get("classes", [f["class"]]):
            err(fpath, who, "review-ledger", f"reason {f['reason']} closes only findings on "
                + ", ".join(c or "no class" for c in reason["classes"]))
        for k in FINDING_NOTES:
            notes = [x.strip() for x in f.get(k, [])]
            if (k in reason.get("needs", [])) != (k in f):
                err(fpath, who, "review-ledger", f"{k} is on a finding exactly when its reason needs it")
            elif not all(notes) or len(set(notes)) != len(notes):
                err(fpath, who, "review-ledger", f"{k} lists what was checked, each entry once and not blank")
        if (st == "held") != (pin is not None):
            err(fpath, who, "review-ledger", "a held finding, and only a held finding, has a pin")
        elif pin is not None and (pin not in PINS or f["class"] is None):
            err(fpath, who, "review-ledger", f"a pin is one of {', '.join(PINS)} on the finding's class")
        now = statuses(clean[f["dish"]], True)[f["class"]] if f["class"] in CLASSES and f["dish"] in clean else None
        if st == "held" and pin in PINS and now is not None and RANK[now] < RANK[pin]:
            err(fpath, who, "review-held", f"{f['dish']} has {f['class']} {now}, below the {pin} this open question "
                "pins; an open question never loosens a verdict")
        want = want_of(f["note"])
        if want is not None and want not in PINS:
            err(fpath, who, "review-ledger", f"a note that opens 'Wants <status>: ' names one of {', '.join(PINS)}")
        elif st == "closed" and reason and want and now is not None and RANK[now] >= RANK[want]:
            err(fpath, who, "review-rejected", f"{f['dish']} has {f['class']} {now}, which meets the {want} this "
                "rejected finding asked for; the record changed, so close it as adopted or take the change back")
    hashes = [p["sha256"] for p in led["prompts"]]
    for n, p in enumerate(led["prompts"]):
        who = p["id"]
        if not SHA256.match(p["sha256"]) or hashes.count(p["sha256"]) > 1:
            err(qpath, who, "review-ledger", "sha256 is the rendered judge prompt's sha256, listed once")
        if not DATE.match(p["date"]) or (n and p["date"] < led["prompts"][n - 1]["date"]):
            err(qpath, who, "review-ledger", "date must be YYYY-MM-DD, no earlier than the prompt before it")
        if not p["changed"].strip():
            err(qpath, who, "review-ledger", "changed says what this prompt changed")
        for s in p["rejudge"]:
            fields = REJUDGE_KINDS.get(s["kind"])
            if fields is None or set(s) != {"kind", *fields}:
                err(qpath, who, "review-ledger", "a rejudge entry is one of: " + "; ".join(
                    "{" + ", ".join(["kind: " + k] + list(f)) + "}" for k, f in REJUDGE_KINDS.items()))
            elif s["kind"] == "dishes" and set(s["dishes"]) - known:
                err(qpath, who, "review-ledger", f"unknown dish {sorted(set(s['dishes']) - known)[0]!r}")
            elif s["kind"] == "changedSince" and not re.fullmatch(r"[a-z0-9]+", s["round"]):
                err(qpath, who, "review-ledger", "round names an allergen round, such as a1")
    if folder is not None and (not hashes or hashes[-1] != prompt_sha()):
        err(qpath, "-", "review-ledger", "the current judge prompt (judge-prompt.md with the class list) is not the "
            "newest entry; list it with what changed and the dishes it sends back to the judges")
    for r in led["runs"].values():
        if not DATE.match(r["date"]):
            err(ppath, r["id"], "review-ledger", "date must be YYYY-MM-DD")
        if r["prompt"] not in hashes:
            err(ppath, r["id"], "review-ledger", "its judge prompt is not in prompts.json")
        if len(r["judges"]) < 2:
            err(ppath, r["id"], "review-ledger", "a panel run has two judges or more")
        for k in ("prompt", "scorer"):
            if not SHA256.match(r[k]):
                err(ppath, r["id"], "review-ledger", f"{k} must be a sha256")
    for (did, run), r in sorted(led["results"].items()):
        if did not in known:
            err(ppath, did, "review-ledger", "unknown dish")
        if run not in led["runs"]:
            err(ppath, did, "review-ledger", f"unknown run {run!r}")
        if not all(SHA256.match(r[k]) for k in ("input", "fingerprint", "scorer")):
            err(ppath, did, "review-ledger", "input, fingerprint and scorer must be sha256s")
        if r["result"] not in ("pass", "findings"):
            err(ppath, did, "review-ledger", "result must be pass or findings")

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
        al = read_json(a)
    except (OSError, ValueError):
        return None
    cu = al.get("cuisines") if isinstance(al, dict) else None
    if not isinstance(cu, dict) or not all(isinstance(v, list) and all(isinstance(x, dict) for x in v) for v in cu.values()):
        return None
    return al


def check_allocation(path, emit):
    """_allocation.json: {"cuisines": {cuisine: [{id, name}]}}; each id in one cuisine only."""
    try:
        a = read_json(path)
    except (OSError, ValueError) as e:
        return emit(f"{path}: -: allocation: cannot read: {e}")
    cu = a.get("cuisines") if isinstance(a, dict) else None
    if not isinstance(cu, dict):
        return emit(f'{path}: -: allocation: expected {{"cuisines": {{...}}}}')
    seen = {}
    for c, items in cu.items():
        if c not in CUISINES:
            emit(f"{path}: -: allocation: unknown cuisine {c!r}")
        if not isinstance(items, list):
            emit(f"{path}: -: allocation: {c!r} must be a list of {{id, name}}")
            continue
        for x in items:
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
        m = read_json(path)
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


def run(paths, ship=False, emit=print, allocation=ALLOCATION, reviews=REVIEWS):
    """Returns (error count, dishes by file). The allocation and the review ledger are the ones beside the vocabulary,
    wherever the dish files are; None skips allocation checks or reads an empty ledger (self-test only)."""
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
    ledger = load_ledger(reviews, out)
    clean = {}  # dishes without errors, by id
    for path in dish_files(paths):
        if path.endswith(".missing.json"):
            check_missing_file(path, alloc, out)
            continue
        try:
            doc = read_json(path)
        except (OSError, ValueError) as e:
            out(f"{path}: -: file: cannot read: {e}")
            continue
        for at, w in text_faults(doc):
            out(f"{path}: -: text: {at}: {w}")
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
            before = n[0]
            check_dish(d, cuisine, ship, err, ledger)
            if did in seen:
                err("id-unique", f"id also used in {seen[did]}")
            seen[did] = path
            if planned is not None and did not in planned:
                err("allocation", f"{did!r} is not in _allocation.json for {cuisine}; add dishes there first")
            if n[0] == before:
                clean[did] = d
            loaded.append((path, d))
    known = {x.get("id") for v in alloc["cuisines"].values() for x in v} if alloc else set(seen)
    check_ledger(ledger, reviews, known, clean, out)
    return n[0], loaded

# A one-dish lint for callers outside the dish files (the engine's truth table): the diet fields come from the row,
# the rest from this neutral dish, which no name, equipment, sentinel or composite rule matches.
LINT_TEMPLATE = {
    "id": "lint-row", "name": "Lint row", "aliases": [], "cuisines": ["american"], "course": "main", "format": "bowl",
    "slots": {"lunch": 1}, "attr": {"temp": 3, "spice": 1, "rich": 2, "fresh": 3, "familiar": 3, "speed": 3,
                                    "comfort": 2, "price": 2},
    "textures": ["tender"], "proteins": ["legumes"], "popularity": 0.5, "availability": 3,
    "ingredients": [], "mayContain": [], "crossContact": [], "equipment": [], "adaptable": [], "absentChecked": [],
    "search": {"term": "lint row", "alt": [], "fallback": "american"}, "blurb": "Lint row",
}
DRAFT_REVIEW = {"status": "draft", "commit": None, "fingerprint": None, "allergenReview": None, "panel": None}


def lint_dish(row):
    """[(rule id, message)] for one dish object, checked against the vocabulary alone (no dish files, no ledger).
    Fields the row lacks come from LINT_TEMPLATE; a row without claims is held to the claims its ingredients derive;
    review is always a draft, since approval rests on the ledger and git (see reviews/README.md)."""
    if not isinstance(row, dict):
        return [("schema", "dish is not an object")]
    d = dict(copy.deepcopy(LINT_TEMPLATE), **row)
    if "id" in row and "imageKey" not in row:
        d["imageKey"] = f"dish/{row['id']}"
    d.setdefault("imageKey", "dish/" + LINT_TEMPLATE["id"])
    d.setdefault("claims", DERIVE)
    d["review"] = dict(DRAFT_REVIEW)
    cu = d.get("cuisines")
    cuisine = cu[0] if isinstance(cu, list) and cu and isinstance(cu[0], str) else ""
    out = []
    check_dish(d, cuisine, False, lambda rule, msg: out.append((rule, msg)), EMPTY_LEDGER)
    return out


def lint_main(text, emit=print):
    """--lint-dish: stdin holds one dish object or a list of them. A row may carry a "row" label, which is not linted.
    Prints <label>: <rule id>: <message> per error (label: the row's "row", else its list index); exit 1 on any error,
    2 when the input is not JSON of that shape."""
    try:
        rows = parse_json(text)
    except ValueError as e:
        emit(f"-: file: cannot read: {e}")
        return 2
    rows = [rows] if isinstance(rows, dict) else rows
    if not isinstance(rows, list) or not all(isinstance(r, dict) for r in rows):
        emit("-: file: expected a dish object or a list of dish objects")
        return 2
    n = 0
    for k, r in enumerate(rows):
        r = dict(r)
        label = r.pop("row", k)
        for rule, msg in lint_dish(r):
            emit(f"{label}: {rule}: {msg}")
            n += 1
    return 1 if n else 0

# ---------------------------------------------------------------- coverage and catalogue warnings


# dish fields a question match may test with "in"; cuisineFamily comes from the dish's cuisines
MATCH_FIELDS = {"format", "course", "cuisineFamily", "cuisines", "ingredients", "textures", "proteins"}
# Proteins from land animals. A question value list that holds beef and pork is a meat group and must hold them all,
# so other_meat (rabbit, venison, camel) never scores as veggie.
LAND_PROTEINS = {p for p, c in PROTEIN_CLASS.items() if c in ("meat", "beef", "pork", "poultry")}


def match_values(field):
    """The values a question match on field may name (questions.README.md "Fields for in")."""
    return set({"format": E["formats"], "course": E["courses"], "proteins": E["proteins"], "textures": E["textures"],
                "cuisines": CUISINES, "cuisineFamily": [f["id"] for f in E["cuisineFamilies"]],
                "ingredients": INGS}[field])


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
            have = set(d[f])  # question_errors limits f to MATCH_FIELDS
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


NEAR_DUPLICATE = 0.95  # spec lint 9; owner and removal condition as for similarity() below


def similarity(a, b):
    """Spec section 3: cosine over attr plus Jaccard on cuisine, format and protein. Placeholder: equal weights, and
    textures, slots and ingredients ignored, so cosine over 0-4 attrs runs high and dishes that share cuisine, format
    and protein warn (smoked-brisket and chicken-fried-steak score 0.99). Owner: engine (DishEngine similarity weights).
    Removed when DishEngine's weights exist and this function reads them instead."""
    ks = sorted(ATTRS)
    va, vb = [a["attr"][k] for k in ks], [b["attr"][k] for k in ks]
    dot = sum(x * y for x, y in zip(va, vb))
    na, nb = sum(x * x for x in va) ** 0.5, sum(y * y for y in vb) ** 0.5
    cos = dot / (na * nb) if na and nb else 0.0
    return (cos + jaccard(a["cuisines"], b["cuisines"]) + jaccard([a["format"]], [b["format"]])
            + jaccard(a["proteins"], b["proteins"])) / 4


def coverage(dishes, emit=print, cov=None):
    """Spec section 1 "Catalogue", coverage tests; the numbers, counted courses and exceptions come from coverage.json
    (cov replaces it in the self-test). A slot x preset cell counts the food dishes of the slot's counted courses that pass the
    preset strictly or ask without it; other food courses show apart and drinks never count. An exception lowers one
    cell's floor and is a ratchet: the cell fails below it, above it (raise it) and once it reaches the floor (delete
    it)."""
    cov = cov or COV
    ds = [d for _, d in dishes]
    fails = 0
    floor, exc = cov["floor"], {(x["slot"], x["preset"]): x for x in cov["exceptions"]}
    inslot = {s: [d for d in ds if d["slots"].get(s, 0) >= SLOT_MIN] for s in SLOTS}
    emit(f"\nCOVERAGE over {len(ds)} dishes (diets counted as if approved; slot counts at weight >= {SLOT_MIN})")
    emit("slot        all  food  drinks  cuisines")
    for s in SLOTS:
        food = sum(d["course"] != "drink" for d in inslot[s])
        cus = len({d["cuisines"][0] for d in inslot[s]})
        emit(f"{s:<10} {len(inslot[s]):>4}  {food:>4}  {len(inslot[s]) - food:>6}  {cus:>8}")
        if cus < cov["cuisinesPerSlot"]:
            fails += 1
            emit(f"FAIL {s}: {cus} cuisines, need {cov['cuisinesPerSlot']}")
    counted = {s: set(cov["slotCounts"].get(s, cov["counts"])) for s in SLOTS}
    emit(f"\nfood dishes per preset: strict+ask counted | apart (courses not counted in the slot). Counted: "
         f"{', '.join(cov['counts'])}" + "".join(f"; {s}: {', '.join(cs)}" for s, cs in sorted(cov["slotCounts"].items()))
         + f". Floor {floor} for presets marked *; ~ marks an exception.")
    emit(f"{'preset':<16}" + "".join(f"{s:>14}" for s in SLOTS) + "  total")
    lines = []
    for pid in PRESETS:
        ok = {d["id"]: (eligible(d, pid), ask_without(d, pid) is not None) for d in ds if d["course"] != "drink"}
        row = f"{pid + (' *' if pid in cov['floorPresets'] else ''):<16}"
        for s in SLOTS:
            mine = [(d["course"] in counted[s], *ok[d["id"]]) for d in inslot[s] if d["id"] in ok]
            strict = sum(c and st for c, st, _ in mine)
            asks = sum(c and a for c, _, a in mine)
            apart = sum(not c and (st or a) for c, st, a in mine)
            row += f"{strict:>6}+{asks:<3}|{apart:<2}" + ("~" if (s, pid) in exc else " ")
            if pid not in cov["floorPresets"]:
                continue
            n, x = strict + asks, exc.get((s, pid))
            need = x["floor"] if x else floor
            if n < need:
                lines.append(f"FAIL {s} x {pid}: {n} food dishes counted, need {need}"
                             + (" (exception floor)" if x else ""))
            elif x and n >= floor:
                lines.append(f"FAIL {s} x {pid}: stale exception: {n} counted reaches the floor {floor}; delete it")
            elif x and n > need:
                lines.append(f"FAIL {s} x {pid}: {n} counted, above the exception floor {need}; raise it to {n}")
        emit(row + f"{sum(st or a for st, a in ok.values()):>6}")
    for ln in lines:
        emit(ln)
    fails += len(lines)
    for cid, c in sorted(CUISINES.items()):
        if c["tier"] != "A":
            continue
        mine = [d for d in ds if d["cuisines"][0] == cid]
        fm = len({d["format"] for d in mine} - {"drink"})
        lo = sum(d["attr"]["price"] <= 2 for d in mine)
        hi = sum(d["attr"]["price"] >= 3 for d in mine)
        if fm < cov["tierAFormats"] or not lo or not hi:
            fails += 1
            emit(f"FAIL {cid}: {len(mine)} dishes, {fm} formats (need {cov['tierAFormats']}), {lo} at price <= 2, "
                 f"{hi} at price >= 3")
    # warnings
    by_cuisine = {}
    for d in ds:
        by_cuisine.setdefault(d["cuisines"][0], []).append(d)
    for cid, mine in sorted(by_cuisine.items()):
        for i, a in enumerate(mine):
            for b in mine[i + 1:]:
                s = similarity(a, b)
                if s > NEAR_DUPLICATE:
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

# ---------------------------------------------------------------- approval commands (README "Approval")


DISHES = os.path.join(CAT, "dishes")


def gate(dishes, emit=print):
    """Ship-gate counts: the coverage tests over approved dishes only. Fails when no dish is approved."""
    ok = [(p, d) for p, d in dishes if d["review"]["status"] == "approved"]
    emit(f"gate: {len(ok)} approved of {len(dishes)} dishes")
    if not ok:
        emit("gate: FAIL: no dish is approved; the shipped bundle would be empty")
        return 1
    return 1 if coverage(ok, emit) else 0


def set_reviews(path, reviews):
    """Write review records (dish id -> record) into a dish file, keeping its layout: indent 1, UTF-8, LF."""
    with open(path, encoding="utf-8", newline="") as f:
        raw = f.read()
    doc = parse_json(raw)
    for d in doc["dishes"]:
        if d.get("id") in reviews:
            d["review"] = reviews[d["id"]]
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(json.dumps(doc, indent=1, ensure_ascii=False) + ("\n" if raw.endswith("\n") else ""))


def git(*args):
    import subprocess
    try:
        r = subprocess.run(["git", "-C", CAT, *args], capture_output=True, text=True, encoding="utf-8")
    except OSError:
        return None
    return r.stdout if r.returncode == 0 else None


def uncommitted(path, d):
    """The HEAD commit and what differs from it: the commit an approval records must hold every vocabulary file and the
    dish's facts as reviewed."""
    head = git("rev-parse", "HEAD")
    if head is None:
        return None, ["not in a git checkout; an approval records the commit it reviewed"]

    def at_head(rel):
        try:
            return parse_json(git("show", f"HEAD:./{rel}") or "null")
        except ValueError:
            return None
    out = [f"{name} differs from HEAD; commit it first" for name in VOCAB_SHAPES if at_head(name) != VOCAB[name]]
    rel = os.path.relpath(path, CAT).replace(os.sep, "/")
    old = at_head(rel)
    olds = [x for x in old["dishes"] if isinstance(x, dict) and x.get("id") == d["id"]] if isinstance(old, dict) else []
    if [reviewed_facts(x) for x in olds] != [reviewed_facts(d)]:
        out.append(f"{d['id']} in {rel} differs from HEAD; commit it first")
    return head.strip(), out


def approve(did, folder=DISHES, reviews=REVIEWS, emit=print):
    """Approve one dish: the whole catalogue passes, the dish's facts and the vocabulary are committed, and an allergen
    review covers it with no open finding. Writes the review record."""
    lines = []
    n, dishes = run([folder], emit=lines.append, reviews=reviews)
    if n:
        for ln in lines:
            emit(ln)
        emit(f"approve: refused; the checker reports {n} errors above")
        return 1
    found = [(p, d) for p, d in dishes if d["id"] == did]
    if not found:
        emit(f"approve: refused; no dish {did!r}")
        return 1
    path, d = found[0]
    rv, problems = approval_record(d, load_ledger(reviews, lines.append))
    head, diff = uncommitted(path, d)
    problems += diff
    for m in problems:
        emit(f"approve: refused: {m}")
    if problems:
        return 1
    set_reviews(path, {did: dict(rv, commit=head)})
    emit(f"approve: {did} approved at {head[:12]}; allergen review {rv['allergenReview']}")
    return 0


def demote_stale(folder=DISHES, reviews=REVIEWS, emit=print):
    """Set every approved dish whose fingerprint no longer matches back to draft. The other review fields stay as the
    record of the last approval. The only bulk write to review status, and it only lowers it."""
    _, dishes = run([folder], emit=lambda ln: None, reviews=reviews)
    stale = {}
    for path, d in dishes:
        rv = d.get("review") if isinstance(d, dict) else None
        if isinstance(rv, dict) and rv.get("status") == "approved" and rv.get("fingerprint") != fingerprint(d):
            stale.setdefault(path, {})[d.get("id")] = dict(rv, status="draft")
    for path, recs in sorted(stale.items()):
        set_reviews(path, recs)
        for did in sorted(recs):
            emit(f"demoted {did}")
    emit(f"demote-stale: {sum(map(len, stale.values()))} dishes set to draft")
    return 0

# ---------------------------------------------------------------- self-test

# the soup_stock ids an American soup is asked about (every id but the cuisineOnly ones); empty, and the soup
# fixtures fail, if the rule is gone
SOUP_IDS = [i for r in RULES if r["id"] == "soup_stock" for g in r["require"] for i in g if i not in CUISINE_ONLY]
GOOD = {
    "id": "veggie-test-bowl", "name": "Veggie test bowl", "aliases": ["test bowl"], "cuisines": ["american"],
    "course": "main", "format": "bowl",
    "slots": {"lunch": 1, "dinner": 0.7},
    "attr": {"temp": 3, "spice": 1, "rich": 2, "fresh": 3, "familiar": 3, "speed": 3, "comfort": 2, "price": 2},
    "textures": ["tender"], "proteins": ["legumes"], "seasons": {"winter": 1.2},
    "popularity": 0.5, "availability": 3,
    "ingredients": ["brown_rice", "black_bean", "avocado", "olive_oil", "lime", "cheddar"],
    "mayContain": [], "crossContact": [], "equipment": [], "adaptable": [], "absentChecked": [],
    "claims": ["vegetarian", "gluten_free", "egg_free", "soy_free", "fish_free", "shellfish_free", "sesame_free", "nut_free",
               "halal", "kosher"],
    "search": {"term": "grain bowl", "alt": ["rice bowl"], "fallback": "american"},
    "imageKey": "dish/veggie-test-bowl", "blurb": "Rice, black beans and avocado with lime",
    "review": {"status": "draft", "commit": None, "fingerprint": None, "allergenReview": None, "panel": None},
}
# every class the fryer shares for GOOD's cuisines, which a fryer check mark must name; and what a good fryer dish adds
# to crossContact: the shares that GOOD's own ingredients do not contain
FRYER_ALL = rule_shares(next(q for q in EQUIPMENT if q["id"] == "fryer"), GOOD["cuisines"])
FRYER_SHARES = [c for c in FRYER_ALL if c not in classes_of(GOOD["ingredients"])]
# a fried ingredient a kitchen buys already cooked, so it carries no equipment fact (fried_shallots)
FRIED_NO_FACT = next(i for i in sorted(INGS) if i.startswith("fried_") and not INGS[i].get("equipment"))
# a beverage alcohol that carries alcohol alone, so a drink fixture gains no other class
SPIRIT = next(i for i in sorted(INGS) if INGS[i].get("beverageAlcohol") and INGS[i]["classes"] == ["alcohol"]
              and not INGS[i].get("mayContain"))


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


# the refried-beans dish (its id, with the name and recipe its refried_beans twin record allows); [1:] drops the id
REFRIED_TWIN = (_set(["id"], "refried-beans"), _set(["name"], "Refried test beans"),
                _set(["imageKey"], "dish/refried-beans"), _set(["ingredients"], ["black_bean", "olive_oil", "lime", "cheddar"]))


def _fried_checked(cleared):
    """A fried dish whose recipe carries every class the fryer shares, with a fryer check mark that clears cleared."""
    return _many(_set(["name"], "Fried test bowl"), _set(["crossContactChecked"], {"fryer": cleared}),
                 _set(["absentChecked"], ["lard", "bacon_fat", "peanut_oil"]),
                 _set(["sometimes"], ["tempura_batter", "shrimp", "cod", "tofu", "chicken", "pork", "steak"]))


TWO_SOURCES = ["A Place, Austin, TX: https://a.example/menu", "B Place, Denver, CO: https://b.example/menu"]
ONE_SOURCE = TWO_SOURCES[:1]
# a fattoush test dish that pita's accounting exception (hidden-ingredients.json) lets past the soy pita may carry
FATTOUSH = _many(_set(["id"], "fattoush"), _set(["imageKey"], "dish/fattoush"), _set(["name"], "Fattoush test bowl"),
                 _set(["ingredients"], GOOD["ingredients"] + ["couscous"]), _set(["mayContain"], ["sesame"]))

SAMPLE_ART = {"form": next(w["id"] for w in E["art"]["form"] if "shows" not in w)}

BAD = [
    ("schema", _set(["vegan"], True)),
    ("schema", lambda d: d.pop("blurb")),
    # U+212A KELVIN SIGN is canonically "K": a String set would take this key for imageKey
    ("schema", lambda d: d.__setitem__("image\u212aey", d.pop("imageKey"))),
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
    ("implied-class", _many(_set(["ingredients"], ["brown_rice", "black_bean"]),  # egg implies animal_product
                            _set(["mayContain"], ["egg"]))),
    # meat and seafood may-contains name the ingredient in sometimes
    ("may-contain-named", _set(["mayContain"], ["meat"])),
    ("sometimes", _set(["sometimes"], ["unicorn_meat"])),
    ("sometimes", _set(["sometimes"], ["cheddar"])),
    ("sometimes", _set(["sometimes"], ["bacon", "bacon"])),
    ("sometimes", _set(["sometimes"], "bacon")),
    ("sometimes", _many(_set(["sometimes"], ["bacon"]), _set(["absentChecked"], ["bacon"]))),
    ("may-contain", _many(_set(["sometimes"], ["bacon"]), _set(["mayContain"], ["pork"]))),  # bacon gives pork
    ("cross-contact", _many(_set(["sometimes"], ["chicken_stock"]), _set(["crossContact"], ["soy"]))),  # its fold gives soy
    ("claims", _many(_set(["sometimes"], ["bacon"]), _set(["claims"], ["vegetarian"]))),
    # equipment rules: equipment the dish states, or inherits from an ingredient's equipment fact (a listed or a
    # sometimes ingredient), needs crossContact or the rule id checked
    ("equipment:fryer", _set(["equipment"], ["fryer"])),
    ("equipment:fryer", lambda d: d["ingredients"].append("bara")),
    ("equipment:fryer", _set(["sometimes"], ["bara"])),
    ("equipment:fryer", _set(["ingredients"], ["brown_rice", "black_bean", "cheddar", "tempura_batter"])),
    # the cross-check: a name keyword says the rule, so equipment must hold it, even when crossContact already
    # holds every class the rule shares
    ("equipment:fryer", _set(["name"], "Fried veggie bowl")),
    ("equipment:fryer", _many(_set(["name"], "Fried veggie bowl"), _set(["crossContact"], FRYER_SHARES),
                              _set(["absentChecked"], ["lard", "bacon_fat", "peanut_oil"]))),
    # a fried ingredient that lacks the equipment fact (bought already cooked) brings no rule, but the fried name
    # still does
    ("equipment:fryer", _many(_set(["name"], f"{INGS[FRIED_NO_FACT]['name']} bowl"),
                              lambda d: d["ingredients"].append(FRIED_NO_FACT), _set(["crossContact"], FRYER_SHARES),
                              _set(["absentChecked"], ["lard", "bacon_fat", "peanut_oil"]))),
    ("equipment", _set(["equipment"], ["unicorn_oven"])),
    ("equipment", _set(["equipment"], ["fryer", "fryer"])),
    ("equipment", _set(["equipment"], "fryer")),
    # an inherited rule is not stated again
    ("equipment", _many(lambda d: d["ingredients"].append("bara"), _set(["equipment"], ["fryer"]),
                        _set(["crossContact"], [c for c in FRYER_SHARES if c != "gluten"]))),
    ("schema", lambda d: d.pop("equipment")),
    # crossContact must hold every class the equipment shares, not just one of them
    ("equipment:fryer", _many(_set(["name"], "Fried veggie bowl"), _set(["equipment"], ["fryer"]),
                              _set(["crossContact"], ["shellfish"]),
                              _set(["absentChecked"], ["lard", "bacon_fat", "peanut_oil"]))),
    # a check mark and a shared class in crossContact contradict each other
    ("cross-contact-checked", _many(_set(["name"], "Fried test bowl"),
                                    _set(["crossContactChecked"], {"fryer": FRYER_ALL}), _set(["crossContact"], ["fish"]),
                                    _set(["absentChecked"], ["lard", "bacon_fat", "peanut_oil"]),
                                    _set(["sometimes"], ["tempura_batter", "shrimp"]))),
    ("cross-contact-checked", _set(["crossContactChecked"], {"fryer": FRYER_ALL})),  # the dish does not match the fryer rule
    ("cross-contact-checked", _set(["crossContactChecked"], {"unicorn_oven": []})),
    ("cross-contact-checked", _set(["crossContactChecked"], ["fryer"])),  # a bare rule id names no classes
    ("cross-contact-checked", _set(["crossContactChecked"], {"fryer": "gluten"})),
    # a check mark that clears fewer classes than the rule shares now (the rule widened after the review) is stale
    ("cross-contact-checked", _fried_checked(FRYER_ALL[:-1])),
    # composite: a name that says a base ingredient must list it, unless the dish already carries all its classes
    ("composite", _set(["name"], "Veggie bowl with chili gravy")),
    ("composite", _set(["name"], "Veggie bowl with sofrito")),  # no classes to carry, so only listing it clears the name
    ("composite", _set(["name"], "Biscuits and sausage gravies")),  # the -ies form of a base name still says it
    # twin: the cornbread record must carry what the dish cornbread derives; brown_rice must state its dish
    ("twin", _set(["id"], "cornbread")),
    # side-source: a twin side in sometimes needs a source of a kind that proves a side, naming it
    ("side-source", _set(["sometimes"], ["cornbread"])),
    ("side-source", _many(_set(["sometimes"], ["cornbread"]),
                          _set(["sources"], [{"kind": "us_recipe", "for": ["cornbread"], "source": ONE_SOURCE[0]}]))),
    ("side-source", _many(_set(["sometimes"], ["cornbread"]),
                          _set(["sources"], [{"kind": "us_menu", "for": ["cornbread"], "source": "A Place, Austin, TX"}]))),
    ("side-source", _set(["sources"], [{"kind": "us_menu", "for": ["cornbread"], "source": ONE_SOURCE[0]}])),
    ("side-source", _set(["sources"], [{"kind": "us_menu", "for": "cornbread", "source": ONE_SOURCE[0]}])),
    ("side-source", _set(["sources"], {})),
    ("side-source", _many(_set(["sometimes"], ["cornbread"]),
                          _set(["sources"], [{"kind": "us_menu", "for": ["cornbread", "cornbread"], "source": ONE_SOURCE[0]}]))),
    ("twin", _set(["id"], "brown-rice")),
    ("may-contain", _many(_set(["id"], "hummus"), _set(["mayContain"], 5))),  # a twin dish's bad field reports, not crashes
    ("claims", _set(["crossContact"], ["gluten"])),  # a shared fryer fails gluten_free, an allergy preset
    ("claims", _set(["claims"], ["vegan"])),
    ("claims-unclaimed", lambda d: d["claims"].remove("kosher")),
    ("claims", _set(["claims"], ["dairy_free"])),
    ("claims", _many(_set(["claims"], ["gluten_free"]), _set(["mayContain"], ["gluten"]))),
    ("claims", _many(_set(["ingredients"], ["brown_rice", "beef", "cheddar"]), _set(["proteins"], ["beef"]),
                     _set(["claims"], ["kosher"]))),
    ("adaptable-base", _many(_set(["ingredients"], ["brown_rice", "black_bean", "chicken_stock"]),
                             _set(["claims"], []), _set(["adaptable"], [{"remove": ["chicken_stock"], "ask": "leave_off", "note": "x"}]))),
    ("adaptable-missing", _set(["adaptable"], [{"remove": ["bacon"], "ask": "leave_off", "note": "hold the bacon"}])),
    ("adaptable-diet-only", _many(_set(["ingredients"], ["brown_rice", "black_bean", "peanut"]),
                                  _set(["adaptable"], [{"remove": ["peanut"], "ask": "leave_off", "note": "no peanuts"}]))),
    ("adaptable-pass", _many(_set(["ingredients"], ["brown_rice", "black_bean", "bacon", "chicken"]),
                             _set(["claims"], []), _set(["proteins"], ["pork"]),
                             _set(["adaptable"], [{"remove": ["bacon"], "ask": "leave_off", "note": "hold the bacon"}]))),
    ("adaptable", _set(["adaptable"], [{"remove": ["cheddar"]}])),
    ("adaptable", _set(["adaptable"], [{"remove": "cheddar", "ask": "leave_off", "note": "no cheese"}])),
    ("adaptable", _set(["adaptable"], [{"remove": [], "ask": "leave_off", "note": "no cheese"}])),
    # the ask must be in enums.json asks; its minSources says whether it takes sources; leave_off holds one item
    ("adaptable-ask", _set(["adaptable"], [{"remove": ["cheddar"], "ask": "hold_it", "note": "no cheese"}])),
    ("adaptable-ask", _set(["adaptable"], [{"remove": ["cheddar"], "ask": "kitchen_version", "note": "no cheese"}])),
    ("adaptable-ask", _set(["adaptable"], [{"remove": ["cheddar"], "ask": "leave_off", "note": "no cheese",
                                            "sources": ONE_SOURCE}])),
    ("adaptable-ask", _many(_set(["ingredients"], ["brown_rice", "black_bean", "niter_kibbeh"]),
                            _set(["adaptable"], [{"remove": ["niter_kibbeh"], "ask": "kitchen_version", "note": "x",
                                                  "sources": ONE_SOURCE}]))),
    ("adaptable-ask", _many(_set(["ingredients"], ["brown_rice", "black_bean", "niter_kibbeh"]),
                            _set(["adaptable"], [{"remove": ["niter_kibbeh"], "ask": "kitchen_version", "note": "x",
                                                  "sources": ["A Place, Austin, TX", "B Place, Denver, CO"]}]))),
    ("adaptable", _set(["adaptable"], [{"remove": ["cheddar"], "ask": "leave_off", "note": "no cheese",
                                        "sources": "a US menu"}])),
    ("adaptable-ask", _many(_set(["ingredients"], ["brown_rice", "black_bean", "bacon", "ham"]), _set(["proteins"], ["pork"]),
                            _set(["adaptable"], [{"remove": ["bacon", "ham"], "ask": "leave_off", "note": "no meat"}]))),
    # a base ingredient (stock, sauce base, fat) is cooked in: only an ask with allowsBase (kitchen_version)
    ("adaptable-base", _many(_set(["ingredients"], ["brown_rice", "black_bean", "fish_sauce"]),
                             _set(["adaptable"], [{"remove": ["fish_sauce"], "ask": "leave_off", "note": "x"}]))),
    # each entry must work alone: chorizo keeps the pork a marked sometimes bacon brings
    ("adaptable-pass", _many(_set(["ingredients"], ["brown_rice", "black_bean", "chorizo"]), _set(["proteins"], ["pork"]),
                             _set(["sometimes"], ["bacon"]),
                             _set(["adaptable"], [{"remove": ["bacon"], "ask": "leave_off", "note": "no bacon"}]))),
    # butter keeps the dairy, so holding the cheddar passes nothing
    ("adaptable-pass", _many(_set(["ingredients"], ["brown_rice", "black_bean", "cheddar", "butter"]),
                             _set(["adaptable"], [{"remove": ["cheddar"], "ask": "leave_off", "note": "no cheese"}]))),
    # two entries that pass vegan only together: the cheddar entry alone leaves the bacon
    ("adaptable-pass", _many(_set(["ingredients"], ["brown_rice", "black_bean", "bacon", "cheddar"]),
                             _set(["proteins"], ["pork"]),
                             _set(["adaptable"], [{"remove": ["bacon"], "ask": "leave_off", "note": "no bacon"},
                                                  {"remove": ["cheddar"], "ask": "leave_off", "note": "no cheese"}]))),
    # every id of a many-item entry must be needed: with the cheddar kept, vegan never passes, so the butter adds nothing
    ("adaptable-no-effect", _many(_set(["ingredients"], ["brown_rice", "black_bean", "fish_sauce", "butter", "cheddar"]),
                                  _set(["adaptable"], [{"remove": ["fish_sauce", "butter"], "ask": "kitchen_version",
                                                        "note": "x", "sources": TWO_SOURCES}]))),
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
    # one dish per cuisineIds entry and cuisine, on the generic record its kitchens replace
    *[("cuisine-id", _many(_set(["cuisines"], ["american", cu]), lambda d, i=x["replaces"]: d["ingredients"].append(i)))
      for x in CUISINE_IDS for cu in x["cuisines"]],
    ("hidden:soup_stock", _many(_set(["format"], "soup"), _set(["textures"], ["soupy"]))),
    # absentChecked satisfies a hidden-rule group only when it holds every id in the group
    ("hidden:soup_stock", _many(_set(["format"], "soup"), _set(["textures"], ["soupy"]),
                                _set(["absentChecked"], SOUP_IDS[1:]))),
    # a noAbsentCheck rule: checking every id absent does not pass it
    ("hidden:gazpacho", _many(_set(["aliases"], ["gazpacho"]), _set(["absentChecked"], ["baguette", "white_bread"]))),
    ("hidden:pho", _many(_set(["aliases"], ["veggie pho"]), _set(["absentChecked"], [
        "beef_bone_broth", "chicken_stock", "asian_chicken_stock", "fish_sauce"]))),
    ("hidden:bingsu_injeolmi", _set(["aliases"], ["patbingsu"])),
    ("hidden:chicken_fried_sawmill", _many(_set(["aliases"], ["chicken fried steak"]),
                                           lambda d: d["ingredients"].append("cream_gravy"))),
    ("hidden:caesar", _set(["aliases"], ["caesar bowl"])),
    ("hidden:pancakes", _set(["aliases"], ["pancake bowl"])),
    ("hidden:sandwich_spread", _set(["aliases"], ["veggie sandwich"])),
    # crossContact is not a recipe status, so it covers nothing in the group
    ("hidden:fries_tallow", _many(_set(["name"], "Veggie fries bowl"), _set(["crossContact"], ["meat", "beef"]))),
    # beef flavoring checked absent leaves beef tallow, which nothing covers
    ("hidden:fries_tallow", _many(_set(["name"], "Veggie fries bowl"), _set(["absentChecked"], ["beef_flavoring"]))),
    # a sometimes id is accounted for but not listed: the group's other ids still need accounting
    ("hidden:soup_stock", _many(_set(["format"], "soup"), _set(["textures"], ["soupy"]),
                                _set(["sometimes"], SOUP_IDS[:1]))),
    # a dish lists its own side record only under its own id: this refried bean bowl is not the refried-beans dish
    ("hidden:refried_beans", _many(*REFRIED_TWIN[1:])),
    # a cuisineOnly id is asked about in its own cuisine (a Chinese soup checks the house stock too) ...
    ("hidden:soup_stock", _many(_set(["format"], "soup"), _set(["textures"], ["soupy"]),
                                _set(["cuisines"], ["american", "chinese"]),
                                _set(["absentChecked"], SOUP_IDS))),
    # ... and names it nowhere else
    ("cuisine-id", _set(["absentChecked"], sorted(CUISINE_ONLY)[:1])),
    # obvious facts: a meat ingredient under a vegetarian claim; a meat protein whose ask-without would pass the dish;
    # a name term without its class
    ("obvious-flesh", _set(["ingredients"], GOOD["ingredients"] + ["chicken"])),
    ("obvious-flesh", _many(_set(["name"], "Chicken test bowl"), _set(["proteins"], ["chicken"]),
                            _set(["ingredients"], GOOD["ingredients"] + ["chicken"]),
                            _set(["claims"], [c for c in GOOD["claims"] if c not in ("vegetarian", "kosher")]),
                            _set(["adaptable"], [{"remove": ["chicken"], "ask": "leave_off", "note": "no chicken"}]))),
    ("name-term", _set(["aliases"], ["peanut bowl"])),
    # an ingredient match, not the name: whole beans on a Mexican plate need bouillon
    ("hidden:latin_bouillon_ingredients", _many(_set(["cuisines"], ["mexican"]),
                                                _set(["ingredients"], ["corn_tortilla", "pinto_bean", "avocado"]))),
    # p1 cause rules: a hidden ingredient the name or a listed ingredient implies
    # p1 alcohol rules: wine in fillings, pork marinades, nikiri, braises and Western mains
    ("hidden:asian_filling_wine", _many(_set(["cuisines"], ["chinese"]), _set(["aliases"], ["veggie dumplings"]))),
    ("hidden:chinese_pork_wine", _many(_set(["cuisines"], ["taiwanese"]),
                                       _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "pork"]))),
    ("hidden:korean_pork_wine", _many(_set(["cuisines"], ["korean"]),
                                      _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "pork_belly"]))),
    ("hidden:nigiri_nikiri", _many(_set(["cuisines"], ["japanese"]), _set(["aliases"], ["avocado nigiri"]))),
    ("hidden:mexican_meat_beer", _many(_set(["cuisines"], ["mexican"]), _set(["aliases"], ["carnitas bowl"]))),
    ("hidden:western_main_wine", _set(["cuisines"], ["italian"])),
    # the katsu, Japanese broth and chowder rules' wine groups: every older group is accounted for
    ("hidden:katsu", _many(_set(["aliases"], ["katsu bowl"]),
                           _set(["absentChecked"], ["panko", "breadcrumbs", "egg", "tonkatsu_sauce"]))),
    ("hidden:japanese_broth", _many(_set(["cuisines"], ["japanese"]), _set(["format"], "soup"),
                                    _set(["absentChecked"], ["dashi", "dashi_scratch", "pork_bone_broth"]))),
    ("hidden:chowder", _many(_set(["aliases"], ["corn chowder"]), _set(["absentChecked"], [
        "bacon", "salt_pork", "wheat_flour", "roux", "cream", "milk"]))),
    # p1 pork rules: lard and bacon fat as cooking fats, pork bones in beef broths, pork in ground-beef blends
    ("hidden:southern_lard", _set(["aliases"], ["cheese grits bowl"])),
    ("hidden:latin_lard", _many(_set(["cuisines"], ["mexican"]), _set(["aliases"], ["bean tacos"]))),
    ("hidden:beef_broth_pork", _set(["aliases"], ["beef noodle bowl"])),
    ("hidden:ground_meat_blend", _many(_set(["aliases"], ["meatball bowl"]),
                                       _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "ground_beef"]))),
    ("hidden:patty_pastry", _many(_set(["cuisines"], ["caribbean"]), _set(["aliases"], ["veggie patty"]),
                                  _set(["absentChecked"], ["butter", "shortening", "suet", "beef_tallow", "egg"]))),
    # hidden-rule accounting is per id, over the id's classes and its own mayContain: chicken covers chicken stock's
    # poultry but not the gluten and soy its commercial bases may carry
    ("hidden:avgolemono", _many(_set(["name"], "Avgolemono test bowl"), _set(["ingredients"], GOOD["ingredients"] + ["egg", "chicken"]),
                                _set(["absentChecked"], ["asian_chicken_stock"]))),
    # an item an atPlating ask removes (leave_off) is added at plating, so it answers no rule, listed or in sometimes
    ("hidden:caesar", _many(_set(["aliases"], ["caesar bowl"]), _set(["ingredients"], GOOD["ingredients"] + ["caesar_dressing"]),
                            _set(["adaptable"], [{"remove": ["caesar_dressing"], "ask": "leave_off", "note": "On the side."}]))),
    ("hidden:caesar", _many(_set(["aliases"], ["caesar bowl"]), _set(["sometimes"], ["caesar_dressing"]),
                            _set(["adaptable"], [{"remove": ["caesar_dressing"], "ask": "leave_off", "note": "On the side."}]))),
    # accountingExceptions (hidden-ingredients.json) lets fattoush past pita's soy only: an entry no rule needs fails, when
    # no rule matches, when the group is listed, or when the dish now covers the class; a class it does not name still fails
    ("hidden-exception", _many(_set(["id"], "fattoush"), _set(["imageKey"], "dish/fattoush"))),
    ("hidden-exception", _many(FATTOUSH, _set(["ingredients"], GOOD["ingredients"] + ["couscous", "bulgur"]))),
    ("hidden-exception", _many(FATTOUSH, _set(["mayContain"], ["sesame", "soy"]))),
    ("hidden:bulgur_dishes", _many(FATTOUSH, _set(["mayContain"], []))),
    # p1 stock, ground-meat and soy rules
    ("hidden:western_stock_blend", _many(_set(["cuisines"], ["french"]),
                                         _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "vegetable_stock"]))),
    ("hidden:noodle_broth_chicken", _many(_set(["cuisines"], ["korean"]), _set(["format"], "noodle_soup"),
                                          _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "vegetable_stock"]))),
    ("hidden:chinese_wok_stock", _set(["cuisines"], ["chinese"])),
    ("hidden:dumpling_filling_stock", _many(_set(["aliases"], ["gyoza"]),
                                            _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "ground_pork"]))),
    ("hidden:ground_pork_blend", _many(_set(["aliases"], ["mapo bowl"]),
                                       _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "ground_pork"]))),
    ("hidden:viet_kho_soy", _many(_set(["cuisines"], ["vietnamese"]), _set(["aliases"], ["tofu kho"]))),
    # p1 fish and cheese rules; the dumpling rule's oyster-sauce group with its stock group answered
    ("hidden:dumpling_filling_stock", _many(_set(["aliases"], ["gyoza"]), _set(["absentChecked"], ["chicken_stock", "asian_chicken_stock"]),
                                            _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "ground_pork"]))),
    ("hidden:italian_anchovy", _many(_set(["cuisines"], ["italian"]), _set(["aliases"], ["aglio bowl"]))),
    ("hidden:worcestershire_dash", _set(["aliases"], ["steak bowl"])),
    ("hidden:chinese_wok_oyster", _many(_set(["cuisines"], ["taiwanese"]), _set(["format"], "rice"))),
    ("hidden:wonton_broth_fish", _many(_set(["format"], "soup"), _set(["aliases"], ["wonton bowl"]))),
    ("hidden:korean_jeon_anchovy", _many(_set(["cuisines"], ["korean"]), _set(["aliases"], ["veggie jeon"]))),
    # a1 sauce, stock and fat rules
    ("hidden:worcestershire_dash", _set(["aliases"], ["buffalo cauliflower"])),
    ("hidden:oyster_sauce_braise", _many(_set(["cuisines"], ["filipino"]), _set(["aliases"], ["tofu adobo"]))),
    ("hidden:caribbean_curry_bouillon", _many(_set(["cuisines"], ["caribbean"]), _set(["aliases"], ["veggie curry"]))),
    ("hidden:thai_curry_stock", _many(_set(["cuisines"], ["thai"]), _set(["aliases"], ["tofu curry"]))),
    ("hidden:korean_beef_powder", _many(_set(["cuisines"], ["korean"]), _set(["aliases"], ["kimchi stew"]))),
    ("hidden:chinese_cold_dish_powder", _many(_set(["cuisines"], ["chinese"]), _set(["format"], "salad"))),
    ("hidden:peanut_oil_fryer", _set(["aliases"], ["beignets"])),
    ("hidden:griddle_spray", _set(["aliases"], ["home fries"])),
    ("name-spelling", _set(["name"], "Veggie Test bowl")),
    ("name-spelling", _set(["name"], "Veggie bowl (nashville style)")),
    ("name-spelling", _set(["name"], "Grilled Pad Thai bowl")),
    ("other-dish-name", _set(["aliases"], ["Spanish Omelet"])),
    ("other-dish-name", _set(["search", "alt"], ["callaloo"])),
    ("other-dish-name", _set(["aliases"], ["blistered peppers"])),
    ("other-dish-name", _set(["search", "alt"], ["cajun boil"])),
    ("hidden:drink_vanilla", _many(_set(["course"], "drink"), _set(["format"], "drink"), _set(["aliases"], ["thai tea"]))),
    ("hidden:hawaiian_mac_salad", _many(_set(["cuisines"], ["hawaiian"]),
                                        _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "pasta"]))),
    ("hidden:grits_cheese", _set(["aliases"], ["grits bowl"])),
    # p1 egg and dairy rules
    ("hidden:shawarma_toum", _many(_set(["cuisines"], ["middle_eastern"]), _set(["aliases"], ["falafel bowl"]))),
    ("hidden:levant_samneh", _many(_set(["cuisines"], ["middle_eastern"]), _set(["aliases"], ["ful bowl"]),
                                   _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "olive_oil", "lime"]))),
    ("hidden:taco_cheese", _many(_set(["cuisines"], ["mexican"]), _set(["aliases"], ["veggie tacos"]),
                                 _set(["ingredients"], ["corn_tortilla", "avocado", "olive_oil", "lime"]),
                                 _set(["absentChecked"], ["lard"]))),
    ("hidden:fresh_pasta_egg", _many(_set(["cuisines"], ["italian"]), _set(["aliases"], ["linguine bowl"]),
                                     _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "pasta"]))),
    ("hidden:sushi_soy", _many(_set(["cuisines"], ["japanese"]), _set(["aliases"], ["avocado roll"]))),
    ("hidden:kofta_beef", _many(_set(["cuisines"], ["greek"]),
                                _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "ground_lamb"]))),
    ("hidden:hot_pot_pork", _set(["aliases"], ["veggie hot pot"])),
    ("hidden:ramen_chicken", _many(_set(["cuisines"], ["japanese"]), _set(["aliases"], ["veggie ramen"]))),
    # the soup-dumpling and custard rules' newest groups: every older group is accounted for, so only the chicken
    # stock (or vanilla) group can fail
    ("hidden:soup_dumplings", _many(_set(["aliases"], ["soup dumplings"]),
                                    _set(["absentChecked"], ["gelatin", "chicken_stock"]))),
    ("hidden:congee_stock", _set(["aliases"], ["congee"])),
    ("hidden:custards", _many(_set(["aliases"], ["chia pudding"]), _set(["absentChecked"], [
        "egg", "custard", "leche_flan", "gelatin", "cream", "milk", "condensed_milk", "evaporated_milk"]))),
    ("proteins", _set(["proteins"], ["chicken"])),
    ("proteins", _set(["proteins"], ["none", "legumes"])),
    ("soup-temp", _many(_set(["format"], "soup"), _set(["attr", "temp"], 1), _set(["absentChecked"],
                        SOUP_IDS))),
    ("frozen-temp", _many(_set(["course"], "dessert"), _set(["name"], "Veggie ice cream bowl"),
                          _set(["ingredients"], ["ice_cream"]), _set(["claims"], ["vegetarian"]))),
    ("drink", _set(["course"], "drink")),
    ("drink", _set(["format"], "drink")),
    ("drink", _set(["alcoholic"], False)),  # a food never carries alcoholic
    ("drink", _many(_set(["course"], "drink"), _set(["format"], "drink"))),  # a drink always does
    ("drink", _many(_set(["course"], "drink"), _set(["format"], "drink"), _set(["alcoholic"], True))),
    ("drink", _many(_set(["course"], "drink"), _set(["format"], "drink"), _set(["alcoholic"], False),
                    _set(["ingredients"], GOOD["ingredients"] + [SPIRIT]))),
    ("art", _set(["art"], dict(SAMPLE_ART, contains="peanut"))),
    ("art", _set(["art"], {"form": "no-such-form"})),
    ("art", _set(["art"], {"form": [SAMPLE_ART["form"]]})),
    ("art", _set(["art"], {})),
    ("art", _set(["art"], "ring")),
    ("art", _many(_set(["art"], {"form": "whole_steak"}), _set(["ingredients"], None))),
    ("art", _many(_set(["art"], {"form": "whole_steak"}), _set(["ingredients"], GOOD["ingredients"] + ["beef_stock"]))),
    ("art", _many(_set(["art"], {"form": "whole_steak"}), _set(["sometimes"], ["steak"]))),
    ("art", _many(_set(["art"], {"form": "whole_steak"}), _set(["ingredients"], [["steak"]]))),
    ("art", _many(_set(["art"], {"form": "corn_dog"}), _set(["ingredients"], ["mozzarella", "brown_rice"]))),
    ("art", _many(_set(["art"], {"form": "corn_dog"}), _set(["ingredients"], ["hot_dog", "brown_rice"]))),
    ("review", _set(["review", "commit"], "Dec 10")),
    ("review", _set(["review", "fingerprint"], "abc")),
    ("review", _set(["review", "panel"], " ")),
    ("review", _set(["review", "status"], "approved")),
    ("review", lambda d: d["review"].pop("panel")),
]
# every equipment rule a dish states asks for the classes it shares, and fires on its first keyword when the dish
# does not state it
BAD += [(f"equipment:{q['id']}", _set(["equipment"], [q["id"]])) for q in EQUIPMENT]
BAD += [(f"equipment:{q['id']}", _set(["name"], f"{q['nameKeywords'][0].capitalize()} test bowl"))
        for q in EQUIPMENT if q.get("nameKeywords")]
# named fixtures that must pass; claims are filled in from eligibility
# every counter-choice rule fires on its first keyword when the name does not say the protein
BAD += [(f"counter-choice:{r['id']}", _many(_set(["name"], f"{r['match']['nameKeywords'][0].capitalize()} test bowl"),
                                            _set(["cuisines"], r["match"].get("cuisines", ["american"])[:1])))
        for r in COUNTER["rules"]]
# aliases only match typed text: an alias that says the protein never stands in for the name (README rule 11)
BAD += [(f"counter-choice:{r['id']}", _many(
    _set(["name"], f"{r['match']['nameKeywords'][0].capitalize()} test bowl"),
    _set(["aliases"], [f"{w} {r['match']['nameKeywords'][0]} test bowl" for w in base_words(GOOD["proteins"])[:1]]),
    _set(["search", "term"], f"{base_words(GOOD['proteins'])[0]} {r['match']['nameKeywords'][0]}"),
    _set(["cuisines"], r["match"].get("cuisines", ["american"])[:1])))
        for r in COUNTER["rules"][:1]]
GOOD_EXTRA = {
    # a counter-choice name that says the protein: a meat record needs it in the name, a vegetable record in the term too
    "counter_meat": _many(_set(["name"], "Chicken nachos test bowl"), _set(["proteins"], ["chicken", "legumes"]),
                          _set(["ingredients"], ["brown_rice", "black_bean", "avocado", "olive_oil", "lime", "cheddar",
                                                 "chicken"])),
    "counter_vegetable": _many(_set(["name"], "Vegetable nachos test bowl"), _set(["search", "term"], "vegetable nachos")),
    # frog legs fail every preset that excludes other_animal, halal and kosher included
    "frog_legs": _many(_set(["name"], "Bean test bowl"), _set(["ingredients"], ["brown_rice", "black_bean", "frog_legs"]),
                       _set(["proteins"], ["legumes"])),
    # rabbit and camel: Jewish law forbids them (nonkosher_meat), halal permits them
    "rabbit": _many(_set(["name"], "Bean test bowl"), _set(["ingredients"], ["brown_rice", "black_bean", "rabbit"]),
                    _set(["proteins"], ["other_meat"])),
    "camel": _many(_set(["name"], "Bean test bowl"), _set(["ingredients"], ["brown_rice", "black_bean", "camel"]),
                   _set(["proteins"], ["other_meat"])),
    # adaptable bacon: vegetarian asks for it without; the cheddar keeps vegan from asking
    "adaptable_bacon": _many(_set(["name"], "Bean test bowl"),
                             _set(["ingredients"], ["brown_rice", "black_bean", "bacon", "cheddar"]),
                             _set(["adaptable"], [{"remove": ["bacon"], "ask": "leave_off", "note": "hold the bacon"}])),
    # hidden-rule exception: Yorkshire pudding is no custard
    "yorkshire_pudding": _set(["aliases"], ["yorkshire pudding bowl"]),
    # sentinel exception: "cauliflower wings" needs no poultry (the wings sauce rule still applies)
    "cauliflower_wings": _many(_set(["aliases"], ["cauliflower wings bowl"]),
                               _set(["absentChecked"], ["buffalo_sauce", "butter", "ranch_dressing", "blue_cheese_dressing",
                                                        "peanut_oil"]),
                               _set(["crossContact"], FRYER_SHARES), _set(["equipment"], ["fryer"])),
    # a drink: course and format both drink
    "drink": _many(_set(["course"], "drink"), _set(["format"], "drink"), _set(["alcoholic"], False)),
    # a drink with beverage alcohol says so
    "alcoholic_drink": _many(_set(["course"], "drink"), _set(["format"], "drink"), _set(["alcoholic"], True),
                             _set(["ingredients"], GOOD["ingredients"] + [SPIRIT])),
    # cuisine defaults (thai: peanut, tree_nut) apply to food, not to drinks
    "thai_drink": _many(_set(["course"], "drink"), _set(["format"], "drink"), _set(["alcoholic"], False),
                        _set(["cuisines"], ["american", "thai"])),
    "thai_food": _many(_set(["cuisines"], ["american", "thai"]),
                       _set(["absentChecked"], ["fish_sauce", "oyster_sauce", "shrimp_paste", "nam_prik_pao"])),
    # cold soup may sit below temp 3 when its name says so
    "cold_soup": _many(_set(["format"], "soup"), _set(["name"], "Chilled veggie soup"), _set(["attr", "temp"], 0),
                       _set(["absentChecked"], SOUP_IDS)),
    # hidden-rule exception: "pancake" inside "scallion pancake" does not trigger the pancakes rule (the wheat dough
    # answers the pancake sentinel, which asks only for gluten)
    "scallion_pancake": _many(_set(["aliases"], ["scallion pancake bowl"]),
                              _set(["ingredients"], GOOD["ingredients"] + ["wheat_flour"])),
    # a hot dessert served over ice cream is not judged frozen
    "a_la_mode": _many(_set(["course"], "dessert"), _set(["name"], "Veggie bowl a la mode"),
                       _set(["absentChecked"], ["vanilla_extract"]), lambda d: d["ingredients"].append("ice_cream")),
    # a shared fryer: crossContact keeps the non-allergy presets
    "shared_fryer": _set(["crossContact"], ["shellfish", "pork", "meat"]),
    # fries: beef flavoring in sometimes accounts for itself, and its classes cover beef tallow (and the fryer's gluten)
    "fries": _many(_set(["name"], "Fries test bowl"), lambda d: d["ingredients"].append("french_fries"),
                   _set(["sometimes"], ["beef_flavoring", "peanut_oil"]),
                   _set(["crossContact"], ["egg", "soy", "fish", "shellfish", "poultry", "pork"])),
    # sometimes brings the ingredient's classes and its own mayContain
    "sometimes_fold": _many(_set(["name"], "Stock test bowl"), _set(["sometimes"], ["chicken_stock"])),
    # soup: one stock in sometimes and the rest checked absent accounts for the whole group
    "sometimes_soup": _many(_set(["name"], "Bean test soup"), _set(["format"], "soup"), _set(["textures"], ["soupy"]), _set(["sometimes"], SOUP_IDS[:1]),
                            _set(["absentChecked"], SOUP_IDS[1:])),
    # equipment: crossContact, the rule id checked, or an exception phrase each clear the fryer rule
    "fryer_cross": _many(_set(["name"], "Fried veggie bowl"), _set(["crossContact"], FRYER_SHARES),
                         _set(["equipment"], ["fryer"]), _set(["absentChecked"], ["lard", "bacon_fat", "peanut_oil"])),
    # equipment the name does not say: stated in equipment, or inherited from an ingredient's equipment fact (bara)
    "fryer_stated": _many(_set(["equipment"], ["fryer"]), _set(["crossContact"], FRYER_SHARES)),
    "fryer_inherited": _many(lambda d: d["ingredients"].append("bara"),
                             _set(["crossContact"], [c for c in FRYER_SHARES if c != "gluten"])),
    # the recipe already carries every class the fryer shares, so a reviewer checks the rule instead
    "fryer_checked": _fried_checked(FRYER_ALL),
    "fryer_exception": _many(_set(["name"], "Stir fried veggie bowl"), _set(["equipment"], ["wok"]),
                             _set(["crossContact"], [c for c in next(q for q in EQUIPMENT if q["id"] == "wok")["shares"]
                                                     if c not in classes_of(GOOD["ingredients"])])),
    # composite: listed clears it, and so does a dish that already carries every class (cheddar gives butter's dairy)
    "composite_listed": _many(_set(["name"], "Rice bowl with chili gravy"),
                              lambda d: d["ingredients"].append("chili_gravy")),
    "composite_covered": _set(["name"], "Veggie bowl with butter"),
    # a stock's own mayContain folds into the dish
    "stock_fold": _many(_set(["name"], "Stock test bowl"), _set(["ingredients"], ["brown_rice", "black_bean", "chicken_stock"]),
                        _set(["proteins"], ["chicken"])),
    # steak frites: the steak covers beef tallow and beef flavoring is checked absent
    "steak_frites": _many(_set(["name"], "Steak frites test plate"), _set(["ingredients"], ["steak", "french_fries", "cheddar"]),
                          _set(["proteins"], ["beef"]), _set(["absentChecked"], ["beef_flavoring", "worcestershire", "peanut_oil"]),
                          _set(["crossContact"], ["egg", "soy", "fish", "shellfish", "poultry", "pork"]),
                          _set(["equipment"], ["grill"])),
    # kosher pairs: crossContact counts as absent for non-allergy presets, so poultry with a shared fish fryer passes
    "kosher_pair_cross": _many(_set(["name"], "Chicken test plate"),
                               _set(["ingredients"], ["chicken", "brown_rice", "vegetable_oil"]),
                               _set(["proteins"], ["chicken"]), _set(["crossContact"], ["fish", "shellfish"])),
}
# sharesByCuisine: a rule with a per-cuisine add-on that GOOD's cuisine lacks (the grill's Korean egg and dairy). A dish
# of the add-on's cuisine that holds only the base shares fails; GOOD's own cuisine passes with the base shares alone.
BY_CUISINE = next(q for q in EQUIPMENT if q.get("sharesByCuisine") and GOOD["cuisines"][0] not in q["sharesByCuisine"])
BY_CUISINE_BASE = [c for c in BY_CUISINE["shares"] if c not in classes_of(GOOD["ingredients"])]
BAD += [(f"equipment:{BY_CUISINE['id']}", _many(_set(["cuisines"], [next(iter(BY_CUISINE["sharesByCuisine"]))]),
                                                _set(["equipment"], [BY_CUISINE["id"]]),
                                                _set(["crossContact"], BY_CUISINE_BASE)))]
# per-id accounting passes once the dish's statuses cover every class chicken stock may carry (soy sauce brings gluten
# and soy, cheddar dairy) and the stock's twins are checked absent
GOOD_EXTRA["stock_covered"] = _many(_set(["name"], "Avgolemono test bowl"),
                                    _set(["ingredients"], GOOD["ingredients"] + ["egg", "chicken", "soy_sauce"]),
                                    _set(["absentChecked"], ["asian_chicken_stock"]))
# fattoush's accounting exception carries pita's soy; the dish covers pita's gluten and sesame itself
GOOD_EXTRA["acc_exception"] = FATTOUSH
# the refried-beans dish lists its own side record (SIDE_OF), which answers the refried_beans rule
GOOD_EXTRA["own_side_record"] = _many(*REFRIED_TWIN)
# a longer synonyms.json term wins in a name: "cow milk" asks for dairy (the cheddar), not for beef
GOOD_EXTRA["longer_term"] = _set(["aliases"], ["cow milk bowl"])
# a term's own classes are any-of: "nuts" passes with peanut alone
GOOD_EXTRA["term_any_of"] = _many(_set(["aliases"], ["nuts bowl"]), _set(["ingredients"], GOOD["ingredients"] + ["peanut"]),
                                  _set(["claims"], [c for c in GOOD["claims"] if c != "nut_free"]))
# a cuisineOnly id is not asked about in a dish of another cuisine: an American soup checks only the stocks its
# kitchen could buy
GOOD_EXTRA["cuisine_only_elsewhere"] = _many(_set(["format"], "soup"), _set(["textures"], ["soupy"]),
                                             _set(["absentChecked"], SOUP_IDS))
# a twin side in sometimes, with the US menu read that shows it on the plate
GOOD_EXTRA["side_source"] = _many(_set(["name"], "Bean test bowl"), _set(["sometimes"], ["cornbread"]),
                                  _set(["sources"], [{"kind": "us_menu", "for": ["cornbread"], "source": ONE_SOURCE[0]}]))
# a sometimes id may carry the marker: kitchens that add the bacon leave it off on request
GOOD_EXTRA["sometimes_ask"] = _many(_set(["name"], "Bean test bowl"), _set(["sometimes"], ["bacon"]),
                                    _set(["adaptable"], [{"remove": ["bacon"], "ask": "leave_off", "note": "no bacon"}]))
# an item whose meat is only its own may-contain (beef in some packaged cold-noodle broth) can still be left off
GOOD_EXTRA["sometimes_ask_may"] = _many(_set(["name"], "Bean test bowl"), _set(["sometimes"], ["naengmyeon_broth"]),
                                        _set(["adaptable"], [{"remove": ["naengmyeon_broth"], "ask": "leave_off",
                                                              "note": "no broth"}]))
# a base ingredient with kitchen_version and its sources
GOOD_EXTRA["kitchen_version_base"] = _many(_set(["name"], "Bean test bowl"),
                                           _set(["ingredients"], ["brown_rice", "black_bean", "niter_kibbeh"]),
                                           _set(["adaptable"], [{"remove": ["niter_kibbeh"], "ask": "kitchen_version",
                                                                 "note": "fasting version", "sources": TWO_SOURCES}]))
# a kitchen version without two items: one entry, one ask; vegetarian and vegan both ask for it
GOOD_EXTRA["kitchen_version_many"] = _many(_set(["name"], "Bean test bowl"),
                                           _set(["ingredients"], ["brown_rice", "black_bean", "fish_sauce", "butter"]),
                                           _set(["adaptable"], [{"remove": ["fish_sauce", "butter"],
                                                                 "ask": "kitchen_version", "note": "vegan version",
                                                                 "sources": TWO_SOURCES}]))
GOOD_EXTRA["by_cuisine_other"] = _many(_set(["equipment"], [BY_CUISINE["id"]]), _set(["crossContact"], BY_CUISINE_BASE))
# fixture name -> {preset: expected eligibility}
GOOD_EXTRA_DIETS = {
    "frog_legs": {"vegetarian": False, "vegan": False, "halal": False, "kosher": False, "gluten_free": True},
    "rabbit": {"vegetarian": False, "halal": True, "kosher": False, "gluten_free": True},
    "camel": {"vegetarian": False, "halal": True, "kosher": False},
    "shared_fryer": {"vegetarian": True, "halal": True, "kosher": True, "shellfish_free": False, "fish_free": True},
    "fries": {"vegetarian": False, "gluten_free": False},
    "sometimes_fold": {"vegetarian": False, "halal": True, "gluten_free": False, "soy_free": False, "egg_free": True},
    "fryer_cross": {"vegetarian": True, "shellfish_free": False},
    "fryer_inherited": {"vegetarian": True, "gluten_free": False, "shellfish_free": False},
    "composite_listed": {"vegetarian": False, "halal": False, "gluten_free": False},
    "stock_fold": {"gluten_free": False, "soy_free": False, "dairy_free": False, "egg_free": True},
    "kosher_pair_cross": {"kosher": True, "halal": True, "fish_free": False},
    "adaptable_bacon": {"vegan": False, "halal": False},
    "sometimes_ask": {"halal": False, "kosher": False},
    "kitchen_version_base": {"vegetarian": True, "dairy_free": False},
    "thai_drink": {"nut_free": True},
    "thai_food": {"nut_free": False},
}
# fixture name -> {preset: the items of the entry ask_without names, or None}. Only vegetarian and vegan ask.
GOOD_EXTRA_ASKS = {
    "adaptable_bacon": {"vegetarian": ["bacon"], "vegan": None, "halal": None, "kosher": None},
    "sometimes_ask": {"vegetarian": ["bacon"], "vegan": None},
    "sometimes_ask_may": {"vegetarian": ["naengmyeon_broth"], "vegan": None},
    "kitchen_version_base": {"vegetarian": None, "vegan": ["niter_kibbeh"]},
    "kitchen_version_many": {"vegetarian": ["fish_sauce", "butter"], "vegan": ["fish_sauce", "butter"]},
}


# Commercial composites carry the classes their labels list, in classes or mayContain, so a new id of the same kind
# cannot arrive without them. (id pattern, required classes, why)
NAME_CLASSES = [
    (r"_stock$", {"gluten", "dairy", "soy"}, "most kitchens use a base (Minor's, Better Than Bouillon) that lists wheat, "
                                              "milk and soy"),
    (r"_bouillon$", {"gluten", "soy"}, "bouillon powders and cubes list wheat and soy"),
    (r"_broth$", {"gluten", "soy"}, "broth bases and packs (Minor's, Kikkoman, CJ Dasida) list wheat and soy"),
    (r"(^|_)(bun|roll|brioche|english_muffin|wafer)$", {"gluten", "soy"},
     "US commercial buns, rolls, brioche, English muffins and wafers list soy flour or lecithin"),
    (r"(bread|cracker|crackers|cookie|biscuit)$", {"gluten"}, "a wheat dough"),
    (r"(^|_)(waffle|pancake|cake)_batter$", {"alcohol"}, "sweet batters are usually flavored with vanilla extract"),
    (r"(^|_)(rabbit|hare|camel|horse|kangaroo|ostrich|emu)(_|$)", {"nonkosher_meat"},
     "Jewish law forbids these animals (Leviticus 11)"),
    (r"(^|_)boar(_|$)", {"pork"}, "a boar is a pig"),
]
# Hidden-rule twins: wherever a rule accepts or matches the first id, it does the second too, so a dish that moves to
# the other record never escapes a rule. Each cuisineIds entry is a twin (replaces, id) by rule; the pairs here are the
# rest.
TWINS = [("chicken_stock", "asian_chicken_stock"), ("dashi", "dashi_scratch"), ("pork_bone_broth", "pork_stock"),
         ("seafood_stock", "shellfish_stock"), ("breadcrumbs", "plain_breadcrumbs")] + \
        [(x["replaces"], x["id"]) for x in CUISINE_IDS]


def census_hit(i, words):
    """An ingredient record a census word names: a word of its id (split at "_") or of its folded name."""
    return bool(set(words) & (set(i["id"].split("_")) | set(norm(i.get("name", "")).split())))


def other_dish_name_errors(xs):
    """otherDishNames: each name written as the lint compares it (lower case, single spaces, no punctuation but
    apostrophes), once, so no entry can sit in the list without ever matching."""
    out, seen = [], set()
    for x in xs:
        if x["name"] != norm(x["name"]):
            out.append(f"otherDishNames {x['name']!r}: write it as {norm(x['name'])!r}")
        elif x["name"] in seen:
            out.append(f"otherDishNames {x['name']!r}: listed twice")
        seen.add(x["name"])
    return out


def keyword_errors(where, m):
    """A name-matcher entry (hidden rule match, equipment rule, counter-choice match, or a sentinel as
    {"nameKeywords": [word], "exceptions": [...]}). In each of its two lists every entry is stored as the matcher reads
    text (norm; any other form never matches), once, and not as a plural or past form of another entry, which the matcher
    already covers ("hush puppies" under "hush puppy"). Each exception holds one of the keywords, or it is dead."""
    out = []
    for field in ("nameKeywords", "exceptions"):
        ks = m.get(field, [])
        for n, k in enumerate(ks):
            if not k:
                out.append(f"{where} {field}: empty entry")
            elif norm(k) != k:
                out.append(f"{where} {field}: store {k!r} as {norm(k)!r}")
            elif k in ks[:n]:
                out.append(f"{where} {field}: {k!r} listed twice")
            else:
                out += [f"{where} {field}: {k!r} is a form of {b!r}, which already matches it; drop {k!r}"
                        for b in ks if b != k and k in forms(b)]
    for x in m.get("exceptions", []):
        if not any(spans(norm(x), k) for k in m.get("nameKeywords", [])):
            out.append(f"{where}: exception {x!r} holds none of its keywords")
    return out


SPEC = os.path.join(CAT, "..", "..", "..", "docs", "engine-spec.md")


def spec_class_errors(text, classes):
    """docs/engine-spec.md states the classes on one line, "Classes (N, from `enums.json` ...): `a, b, ...`". N and the
    list must be exactly enums.json allergenClasses, in order, so the spec cannot go stale when a class is added."""
    m = re.search(r"^Classes \((\d+), from `enums.json`[^)]*\): `([^`]*)`", text, re.M)
    if not m:
        return ["engine-spec.md: no line 'Classes (N, from `enums.json` ...): `...`'"]
    listed = [c.strip() for c in m.group(2).split(",")]
    out = []
    if int(m.group(1)) != len(classes):
        out.append(f"engine-spec.md: says {m.group(1)} classes; enums.json has {len(classes)}")
    if listed != list(classes):
        out.append(f"engine-spec.md: class list must be {', '.join(classes)}")
    return out


def sentinel_errors(xs):
    """Each sentinel's word and exceptions pass the keyword check; a word appears once."""
    out, seen = [], set()
    for x in xs:
        if x["word"] in seen:
            out.append(f"sentinel {x['word']!r}: listed twice")
        seen.add(x["word"])
        out += keyword_errors(f"sentinel {x['word']!r}", {"nameKeywords": [x["word"]], "exceptions": x.get("exceptions", [])})
    return out


def cuisine_id_errors(xs):
    """cuisineIds: known ingredient ids and cuisines, at most one replacement per id in each cuisine. The id carries
    every class of the record it replaces (classes or mayContain), so the swap never drops a class."""
    out = []
    for x in xs:
        if {x["id"], x["replaces"]} - set(INGS) or x["id"] == x["replaces"]:
            out.append(f"cuisine id {x['id']}: id and replaces must be two known ingredient ids")
        else:
            lack = classes_of([x["replaces"]]) | may_of([x["replaces"]])
            lack -= classes_of([x["id"]]) | may_of([x["id"]])
            if lack:
                out.append(f"cuisine id {x['id']}: lacks {', '.join(sorted(lack))}, which {x['replaces']} carries")
        if not x["cuisines"] or set(x["cuisines"]) - set(CUISINES):
            out.append(f"cuisine id {x['id']}: cuisines must be known cuisine ids")
    pairs = Counter((x["replaces"], c) for x in xs for c in x["cuisines"])
    out += [f"cuisineIds: {r} is replaced twice in {c}" for (r, c), n in sorted(pairs.items()) if n > 1]
    return out


def accounting_exception_errors(xs, dish_ids=None):
    """accountingExceptions: a known ingredient, classes it carries (classes or mayContain), one entry per record, an
    owner and a removal condition, and, when dish_ids is given (the allocation), dishes that exist."""
    out = []
    for x in xs:
        r = x["record"]
        if r not in INGS:
            out.append(f"accounting exception {r}: not a known ingredient id")
        elif set(x["classes"]) - classes_of([r]) - may_of([r]):
            out.append(f"accounting exception {r}: classes must be classes {r} carries")
        if len(set(x["dishes"])) != len(x["dishes"]):
            out.append(f"accounting exception {r}: dishes must be a list without repeats")
        elif dish_ids is not None and set(x["dishes"]) - dish_ids:
            out.append(f"accounting exception {r}: {', '.join(sorted(set(x['dishes']) - dish_ids))} is not a dish")
        if not (x["owner"].strip() and x["condition"].strip() and x["why"].strip()):
            out.append(f"accounting exception {r}: needs an owner, a removal condition and a why")
    if len({x["record"] for x in xs}) != len(xs):
        out.append("accountingExceptions: a record has two entries")
    return out


def name_term_exception_errors(xs, dish_ids=None):
    """nameTermExceptions: a term that promises a class, each dish once, an owner, a removal condition and a why, and,
    when dish_ids is given (the allocation), dishes that exist."""
    out = []
    for x in xs:
        t = x["term"]
        if t not in NAME_TERMS:
            out.append(f"name-term exception {t!r}: not a synonyms.json term that promises a class")
        if not x["dishes"] or len(set(x["dishes"])) != len(x["dishes"]):
            out.append(f"name-term exception {t!r}: dishes must be a non-empty list without repeats")
        elif dish_ids is not None and set(x["dishes"]) - dish_ids:
            out.append(f"name-term exception {t!r}: {', '.join(sorted(set(x['dishes']) - dish_ids))} is not a dish")
        if not (x["owner"].strip() and x["condition"].strip() and x["why"].strip()):
            out.append(f"name-term exception {t!r}: needs an owner, a removal condition and a why")
    if len({x["term"] for x in xs}) != len(xs):
        out.append("nameTermExceptions: a term has two entries")
    return out


def counter_errors(cc):
    """counterChoice: base words keyed by known proteins, stored as the matcher reads them and never under two proteins;
    each rule offers meat, poultry, fish or shellfish (the proteins a filter turns on) and names known cuisines."""
    out, owner = [], {}
    for k, ws in cc["baseWords"].items():
        if k not in E["proteins"]:
            out.append(f"counterChoice baseWords: unknown protein {k!r}")
        for w in ws:
            if not w or norm(w) != w:
                out.append(f"counterChoice baseWords {k}: store {w!r} as {norm(w)!r}")
            if owner.setdefault(w, k) != k:
                out.append(f"counterChoice baseWords: {w!r} is under {owner[w]} and {k}")
    seen = set()
    for r in cc["rules"]:
        if r["id"] in seen:
            out.append(f"counterChoice rule {r['id']}: listed twice")
        seen.add(r["id"])
        if not r["offers"] or set(r["offers"]) - FLESH:
            out.append(f"counterChoice rule {r['id']}: offers must list meat, poultry, fish or shellfish proteins")
        if set(r["match"].get("cuisines", [])) - set(CUISINES):
            out.append(f"counterChoice rule {r['id']}: unknown cuisine")
        out += keyword_errors(f"counterChoice rule {r['id']}", r["match"])
    return out


def vocab_errors(ings, rules, equipment, ing_rules=()):
    out = []
    for i in ings.values():
        m, k = i.get("mayContain", []), set(i["classes"])
        if k - set(CLASSES):
            out.append(f"ingredient {i['id']}: unknown class {', '.join(sorted(k - set(CLASSES)))}")
        if set(m) - set(CLASSES) or set(m) & k:
            out.append(f"ingredient {i['id']}: mayContain must be new classes")
        if i.get("beverageAlcohol") and "alcohol" not in k:
            out.append(f"ingredient {i['id']}: beverageAlcohol needs the class alcohol")
        lack = {p for c in k for p in IMPLIES.get(c, ())} - k
        if lack:
            out.append(f"ingredient {i['id']}: classes imply {', '.join(sorted(lack))} (enums.json classImplies)")
        lack = {p for c in m for p in IMPLIES.get(c, ())} - k - set(m)
        if lack:
            out.append(f"ingredient {i['id']}: mayContain implies {', '.join(sorted(lack))} (enums.json classImplies)")
        for pat, need, why in NAME_CLASSES:
            lack = need - k - set(m)
            if re.search(pat, i["id"]) and lack:
                out.append(f"ingredient {i['id']}: needs {', '.join(sorted(lack))} in classes or mayContain ({why})")
    for r in rules:
        m = r.get("match", {})
        for g in r["require"] + [m.get("ingredientsAny", [])]:
            for x, y in TWINS:
                if x in g and y not in g:
                    out.append(f"rule {r['id']}: a group or ingredientsAny with {x} must also list {y}")
        out += keyword_errors(f"rule {r['id']}", m)
    for q in equipment:
        if set(q.get("shares", [])) - set(CLASSES):
            out.append(f"equipment rule {q['id']}: unknown class {', '.join(sorted(set(q['shares']) - set(CLASSES)))}")
        for cu, extra in q.get("sharesByCuisine", {}).items():
            if cu not in CUISINES:
                out.append(f"equipment rule {q['id']}: sharesByCuisine has unknown cuisine {cu!r}")
            if set(extra) - set(CLASSES) or len(set(extra)) != len(extra) or set(extra) & set(q.get("shares", [])):
                out.append(f"equipment rule {q['id']}: sharesByCuisine[{cu}] must be known classes, without repeats "
                           f"and not already in shares")
        out += keyword_errors(f"equipment rule {q['id']}", q)
    known = {q["id"] for q in equipment}
    for i in ings.values():
        x = i.get("equipment", [])
        if set(x) - known or len(set(x)) != len(x):
            out.append(f"ingredient {i['id']}: equipment must be equipment rule ids without repeats")
    # ingredient rules (hidden-ingredients.json ingredientRules): each record the census names is listed, carrying the
    # rule's classes in classes or mayContain, or exempt with a reason; a new record of that kind cannot go unstated
    for r in ing_rules:
        listed, exempt = r["ingredients"], r["exempt"]
        for i in sorted(set(listed) | set(exempt)):
            if i not in ings:
                out.append(f"ingredient rule {r['id']}: unknown ingredient {i!r}")
            elif i in listed and i in exempt:
                out.append(f"ingredient rule {r['id']}: {i} is both listed and exempt")
            elif i in listed and set(r["classes"]) - set(ings[i]["classes"]) - set(ings[i].get("mayContain", [])):
                out.append(f"ingredient {i}: needs {', '.join(r['classes'])} in classes or mayContain ({r['why']})")
            elif i in exempt and not exempt[i].strip():
                out.append(f"ingredient rule {r['id']}: the exemption of {i} needs a reason")
        named = {i for i, x in ings.items()
                 if set(r["census"]["classes"]) <= set(x["classes"]) and census_hit(x, r["census"]["words"])}
        for i in sorted(named - set(listed) - set(exempt)):
            out.append(f"ingredient {i}: list it in ingredient rule {r['id']} or exempt it with a reason ({r['why']})")
        # an exemption is a decision about a record the census would catch; one it does not name decides nothing
        for i in sorted((set(exempt) & set(ings)) - named):
            out.append(f"ingredient rule {r['id']}: the census does not name {i}; drop its exemption")
    return out


# Generic words a user types: each must map to at least these classes, so no later edit can narrow one.
GENERIC_TERMS = {
    **dict.fromkeys(["nut", "nuts", "all nuts", "nut allergy", "nuts allergy", "nf"], {"peanut", "tree_nut"}),
    **dict.fromkeys(["seafood", "sea food"], {"fish", "shellfish"}),
    **dict.fromkeys(["meat", "meats"], {"meat", "poultry"}),
    "red meat": {"meat"},
    **dict.fromkeys(["legumes", "pulses"], {"peanut", "soy"}),
    **dict.fromkeys(["pescatarian", "pescetarian"], {"meat", "poultry", "pork", "beef", "blood", "other_animal"}),
    **dict.fromkeys(["animal product", "animal products"], {"animal_product"}),
    **dict.fromkeys(["shellfish", "shell fish", "crustacean", "crustaceans", "mollusc", "molluscs", "mollusk",
                     "mollusks"], {"shellfish"}),
    **dict.fromkeys(["dairy", "dairy products", "milk", "milk products", "lactose", "df"], {"dairy"}),
    **dict.fromkeys(["gluten", "wheat", "celiac", "coeliac", "gf"], {"gluten"}),
    **dict.fromkeys(["fowl", "poultry"], {"poultry"}),
    **dict.fromkeys(["alcohol", "booze"], {"alcohol"}),
    **dict.fromkeys(["isinglass", "fining", "finings"], {"animal_fining"}),
}
# Terms that map to exactly these classes. "animal product(s)" stays animal_product alone on purpose: every animal
# class implies it, so the typed entry excludes what the vegan preset excludes, and like vegan it leaves the fining
# notice a notice (wine and beer pass).
EXACT_TERMS = dict.fromkeys(["animal product", "animal products"], {"animal_product"})
TYPICAL = ("typical recipe", "confirm with the restaurant")
# Classes a preset must exclude by name, never through a class they imply (meat, fish): other_animal for the four
# presets that forbid frogs, reptiles, snails and insects ("pescatarian" does the same in GENERIC_TERMS), and every
# class of animal Jewish law forbids for kosher.
BY_NAME = {"vegetarian": {"other_animal"}, "vegan": {"other_animal"}, "halal": {"other_animal"},
           "kosher": {"other_animal", "pork", "shellfish", "blood", "nonkosher_fish", "nonkosher_meat"}}
# Names the checker reads by literal: the BY_NAME presets (the adaptable checks also read vegetarian and vegan);
# the coverage tests read the price attribute (a scale reaching 3); the temperature checks read temp.
NEEDED_ATTRS = {"temp": 0, "price": 3}  # attribute -> the highest value the checker compares against


def entry_rule_errors(syn_file, class_ids):
    """Checks on the wrappers and separators the custom-entry rule reads (docs/engine-spec.md). They keep the peel and
    the split from ever cutting into a term or dropping one."""
    out, wrappers, seps = [], syn_file["wrappers"], syn_file["separators"]
    terms = {s["term"] for s in syn_file["synonyms"]}
    for side, ws in sorted(wrappers.items()):
        if ws != sorted(ws):
            out.append(f"wrappers {side}: sort the list")
        if len(set(ws)) != len(ws):
            out.append(f"wrappers {side}: a wrapper is listed twice")
        for w in ws:
            key = w[1:] if side == "suffixes" and w.startswith("-") else w
            if entry_fold(w) != key:
                out.append(f"wrapper {w!r}: store it folded, with no leading or trailing hyphen"
                           + (" (a suffix may start with one '-')" if side == "suffixes" else ""))
            elif len(key) < 2:
                out.append(f"wrapper {w!r}: under 2 characters")
            elif key in terms or key in class_ids:
                out.append(f"wrapper {w!r}: equals a synonym term or class id; a term must never be peeled away")
        for a in ws:
            for b in ws:
                tail = a if a.startswith("-") else " " + a
                cut = (b + " ").startswith(a + " ") if side == "prefixes" else (" " + b).endswith(tail)
                if a != b and cut:
                    out.append(f"wrappers {side}: {a!r} overlaps {b!r}")
    by_term = {s["term"]: s for s in reversed(syn_file["synonyms"])}
    def mapping(s):
        return [sorted(s.get(k) or []) for k in ("ingredients", "classes")] + [s.get("preset")]
    for syn in syn_file["synonyms"]:
        t = syn["term"]
        rest = peel_to_term(t, terms, wrappers)
        if rest and mapping(syn) != mapping(by_term[rest]):
            out.append(f"synonym {t!r}: peels to {rest!r} but maps differently; map both the same")
        # a multi-word term that does not peel to another term also has its hyphen form ("tree nut", "tree-nut"),
        # mapped the same; a term that peels reaches the hyphen form through the term it peels to
        if " " in t and not rest:
            h = t.replace(" ", "-")
            if h not in by_term:
                out.append(f"synonym {t!r}: add its hyphen form {h!r}, mapped the same")
            elif mapping(syn) != mapping(by_term[h]):
                out.append(f"synonym {h!r}: maps differently from {t!r}; map both the same")
    # a term equal to a bare wrapper or separator word would be dropped as a list part and never looked up
    bare = {w.lstrip("-") for ws in wrappers.values() for w in ws} | {s.strip() for s in seps}
    for t in sorted(terms & bare):
        out.append(f"synonym {t!r}: equals a bare wrapper or separator word; it would be dropped as a list part")
    if seps != sorted(seps):
        out.append("separators: sort the list by code point")
    if len(set(seps)) != len(seps):
        out.append("separators: a separator is listed twice")
    for sep in seps:
        if not (len(sep) == 1 and sep.isascii() and unicodedata.category(sep)[0] == "P"
                or re.fullmatch(r" [a-z]+ ", sep)):
            out.append(f"separator {sep!r}: one ASCII punctuation character, or a lower-case ASCII word with one space "
                       "before and after")
        for t in sorted(terms | {w for ws in wrappers.values() for w in ws}):
            if sep in t:
                out.append(f"separator {sep!r}: occurs inside {t!r}; change the separator list first")
    return out


def coverage_vocab_errors(cov, e):
    """Checks on coverage.json against enums.json: known presets, slots and food courses, and exceptions that lower one
    cell's floor, each with an owner, a removal condition and a reason."""
    out, food, cells, presets = [], set(e["courses"]) - {"drink"}, set(), {p["id"] for p in e["restrictions"]}
    for k in ("floor", "cuisinesPerSlot", "tierAFormats"):
        if cov[k] < 1:
            out.append(f"coverage {k}: must be at least 1")
    out += [f"coverage floorPresets: unknown restriction {p}" for p in cov["floorPresets"] if p not in presets]
    for where, cs in [("counts", cov["counts"])] + [(f"slotCounts {s}", cs) for s, cs in sorted(cov["slotCounts"].items())]:
        if not set(cs) <= food:
            out.append(f"coverage {where}: {', '.join(sorted(set(cs) - food))} is not a food course; drinks never count")
    out += [f"coverage slotCounts {s}: unknown slot" for s in sorted(set(cov["slotCounts"]) - set(e["slots"]))]
    for x in cov["exceptions"]:
        cell = f"{x['slot']} x {x['preset']}"
        if x["slot"] not in e["slots"] or x["preset"] not in cov["floorPresets"]:
            out.append(f"coverage exception {cell}: unknown slot, or a preset with no floor")
        if not 0 <= x["floor"] < cov["floor"]:
            out.append(f"coverage exception {cell}: floor must be from 0 to below {cov['floor']}")
        if cell in cells:
            out.append(f"coverage exception {cell}: listed twice")
        cells.add(cell)
        out += [f"coverage exception {cell}: {k} is empty" for k in ("owner", "condition", "why") if not x[k].strip()]
    return out


def art_word_errors(e):
    """Each art word says in one line what it draws, and shows only known ingredients."""
    out = []
    for key, words in e["art"].items():
        for w in words:
            if len(w["means"].strip().splitlines()) != 1:
                out.append(f"art {key} {w['id']}: means must be one line that says what the word draws")
            unknown = {i for group in w.get("shows", []) for i in group} - set(INGS)
            if unknown:
                out.append(f"art {key} {w['id']}: unknown ingredient {', '.join(sorted(unknown))}")
    return out


def term_spelling_errors(e):
    """termSpellings: each phrase once, written as the match reads it, and each one changes something."""
    out, seen = [], {text.lower(): text for text in cuisine_words(e)}
    cuisine = set(seen)
    for x in e["termSpellings"]:
        text = x["text"]
        at = f"termSpellings {text!r}"
        if text != " ".join(text.split()) or text != text.strip("(),") or not text:
            out.append(f"{at}: single spaces, no bracket or comma at either end")
        if text.lower() in seen:
            out.append(f"{at}: {seen[text.lower()]!r} is spelled already")
        seen[text.lower()] = text
        if text == text.lower() and not cuisine & set(text.split()):
            out.append(f"{at}: a lower-case phrase is here only to keep a cuisine word in lower case")
    return out


def enum_errors(e, syn_file):
    """Checks on enums.json and synonyms.json. Every table the checker indexes by class must name known classes, so a
    bad vocabulary reports here instead of crashing a dish check."""
    out = art_word_errors(e) + term_spelling_errors(e)
    ids = {c["id"] for c in e["allergenClasses"]}
    if "{class}" not in e["crossContactNotice"]:
        out.append("crossContactNotice must hold {class}")
    presets = {p["id"]: p for p in e["restrictions"]}
    for p in e["restrictions"]:
        used = (set(p["excludes"]) | {c for pair in p.get("excludesTogether", []) for c in pair}
                | {n["class"] for n in p.get("notices", [])})
        if not used <= ids:
            out.append(f"restriction {p['id']}: unknown class {', '.join(sorted(used - ids))}")
        if any(len(pair) != 2 for pair in p.get("excludesTogether", [])):
            out.append(f"restriction {p['id']}: each excludesTogether entry is a pair of classes")
        if p["adaptableAllowed"] and p["allergy"]:
            out.append(f"restriction {p['id']}: an allergy never asks without; adaptableAllowed must be false")
    for pid, need in BY_NAME.items():
        if pid not in presets:
            out.append(f"restriction {pid}: missing")
        elif need - set(presets[pid]["excludes"]):
            out.append(f"restriction {pid}: must exclude {', '.join(sorted(need - set(presets[pid]['excludes'])))} by name")
    fams = {f["id"] for f in e["cuisineFamilies"]}
    for c in e["cuisines"]:
        if c["tier"] not in ("A", "B"):
            out.append(f"cuisine {c['id']}: tier must be A or B")
        if c["family"] not in fams:
            out.append(f"cuisine {c['id']}: unknown family {c['family']}")
    attrs = {a["id"]: a for a in e["attributes"]}
    for a, top in NEEDED_ATTRS.items():
        if a not in attrs:
            out.append(f"attribute {a}: missing")
        elif not attrs[a]["min"] <= top <= attrs[a]["max"]:
            out.append(f"attribute {a}: the scale must reach {top}")
    cuisine_ids = {c["id"] for c in e["cuisines"]}
    for cu, cs in e["cuisineMayContain"].items():
        if cu not in cuisine_ids:
            out.append(f"cuisineMayContain {cu}: unknown cuisine")
        if not set(cs) <= ids:
            out.append(f"cuisineMayContain {cu}: unknown class")
    for c in e["allergenClasses"]:
        lab = c["sentenceLabel"]
        if not lab.strip() or lab != lab.lower():
            out.append(f"class {c['id']}: sentenceLabel must be a lower-case phrase")
    disclosures = {"customDisclosure": e["customDisclosure"],
                   **{f"restriction {p['id']}: disclosure": p["disclosure"] for p in e["restrictions"]}}
    out += [f"{where} must say 'typical recipe' and 'confirm with the restaurant'"
            for where, text in disclosures.items() if not all(t in text.lower() for t in TYPICAL)]
    notices = {"crossContactNotice": [e["crossContactNotice"]],
               **{f"restriction {p['id']}: notice": [n["text"] for n in p.get("notices", [])] for p in e["restrictions"]}}
    out += [f"{where} must not say 'typical recipe'; the disclosures alone say it"
            for where, texts in notices.items() if any(TYPICAL[0] in t.lower() for t in texts)]
    imp = e["classImplies"]
    closure = implied_closure(imp)
    for c, ps in imp.items():
        if c not in ids or not set(ps) <= ids:
            out.append(f"classImplies {c}: unknown class {', '.join(sorted(({c} | set(ps)) - ids))}")
        elif c in closure[c]:
            out.append(f"classImplies {c}: implies itself")
    synonyms = syn_file["synonyms"]
    out += entry_rule_errors(syn_file, ids)
    seen = set()
    for t in (s["term"] for s in synonyms):
        if entry_fold(t) != t:
            out.append(f"synonym {t!r}: store the term folded, {entry_fold(t)!r}; the engine looks up folded text")
        elif len(t) < 2:
            out.append(f"synonym {t!r}: under 2 characters; the engine never looks it up")
        if t in seen:
            out.append(f"synonym {t!r}: listed twice")
        seen.add(t)
    # every term's classes, ingredients and preset exist, and it yields at least one; the engine's loader refuses the
    # same faults (Vocabulary.referenceErrors), so this reports them before a build does
    for x in synonyms:
        t = x["term"]
        out += [f"synonym {t!r}: unknown class {c}" for c in sorted(set(x["classes"]) - ids)]
        out += [f"synonym {t!r}: unknown ingredient {i}" for i in sorted(set(x["ingredients"]) - set(INGS))]
        # "preset": null is no preset, as in the engine's loader
        if x.get("preset") is not None and x["preset"] not in presets:
            out.append(f"synonym {t!r}: unknown preset {x['preset']}")
        if not (x["classes"] or x["ingredients"] or x.get("preset") is not None):
            out.append(f"synonym {t!r}: names no class, ingredient or preset")
    syn = {s["term"]: set(s["classes"]) for s in synonyms}
    for t, need in GENERIC_TERMS.items():
        lack = need - syn.get(t, set())
        if lack:
            out.append(f"synonym {t!r}: must map to {', '.join(sorted(lack))}")
    for t, want in EXACT_TERMS.items():
        if syn.get(t) != want:
            out.append(f"synonym {t!r}: must map to exactly {', '.join(sorted(want))}")
    return out


def question_errors(qfile):
    """Question matches name known attributes and dish fields, and an attribute table covers the whole scale.
    `heldBack` names known courses, each once, and each admitted by some option; an option's `admits` names held-back
    courses, each once, that its own match scores as a hit (`{"in": "course"}` naming it, hit above miss)."""
    out, held = [], qfile["heldBack"]
    out += [f"heldBack: unknown course {c}" for c in held if c not in E["courses"]]
    out += [f"heldBack {c!r} listed twice" for c, n in Counter(held).items() if n > 1]

    def walk(m, where):
        if "attr" in m:
            a = ATTRS.get(m["attr"])
            if a is None:
                out.append(f"question {where}: unknown attribute {m['attr']!r}")
            elif len(m["table"]) != a["max"] + 1:
                out.append(f"question {where}: table for {m['attr']} needs {a['max'] + 1} values (0 to {a['max']})")
        elif "in" in m and m["in"] not in MATCH_FIELDS:
            out.append(f"question {where}: cannot match on {m['in']!r}")
        elif "in" in m:
            vals = set(m["values"])
            if vals - match_values(m["in"]):
                out.append(f"question {where}: unknown {m['in']} value {', '.join(sorted(vals - match_values(m['in'])))}")
            if m["in"] == "proteins" and {"beef", "pork"} <= vals and LAND_PROTEINS - vals:
                out.append(f"question {where}: a meat group lists every land-animal protein; add "
                           + ", ".join(sorted(LAND_PROTEINS - vals)))
        for k in ("mean", "min", "max"):
            if k in m and not m[k]:
                out.append(f"question {where}: {k} needs at least one match")
            for x in m.get(k, []):
                walk(x, where)
        if "not" in m:
            walk(m["not"], where)
    admitted = set()
    for q in qfile["questions"]:
        for o in q["options"]:
            where, m = f"{q['id']}.{o['id']}", o["match"]
            if m is not None:
                walk(m, where)
            adm = o.get("admits", [])
            admitted |= set(adm)
            hits = set(m["values"]) if m and m.get("in") == "course" and m["hit"] > m["miss"] else set()
            out += [f"question {where}: admits {c!r} listed twice" for c, n in Counter(adm).items() if n > 1]
            out += [f"question {where}: admits {c}, which heldBack does not hold" for c in adm if c not in held]
            out += [f"question {where}: admits {c}, which its match does not score as a course hit"
                    for c in adm if c in held and c not in hits]
    out += [f"heldBack {c}: no option admits it, so it is never offered" for c in held if c not in admitted]
    return out


RENNET_FIXTURE = {"id": "rennet", "why": "w", "classes": ["animal_rennet"],
                  "census": {"classes": ["dairy"], "words": ["asiago", "cheese", "feta", "paneer"]},
                  "ingredients": [], "exempt": {}}
VOCAB_BAD = [
    ({"x_spirit": {"id": "x_spirit", "classes": [], "beverageAlcohol": True}}, [], [],
     "ingredient x_spirit: beverageAlcohol needs the class alcohol"),
    ({"bacon_bits": {"id": "bacon_bits", "classes": ["pork"]}}, [], [], "ingredient bacon_bits: classes imply animal_product, meat"),
    ({"veg_base": {"id": "veg_base", "classes": [], "mayContain": ["dairy"]}}, [], [],
     "ingredient veg_base: mayContain implies animal_product"),
    ({"pork_bouillon": {"id": "pork_bouillon", "classes": ["pork"], "mayContain": ["gluten"]}}, [], [],
     "ingredient pork_bouillon: needs soy"),
    ({"pretzel_bun": {"id": "pretzel_bun", "classes": ["gluten"]}}, [], [], "ingredient pretzel_bun: needs soy"),
    ({"oxtail_broth": {"id": "oxtail_broth", "classes": ["meat", "beef"]}}, [], [], "ingredient oxtail_broth: needs gluten, soy"),
    # a stock group with chicken_stock but not its twin asian_chicken_stock
    ({}, [{"id": "pilaf", "require": [["butter", "ghee"], ["chicken_stock", "chicken_bouillon", "vegetable_stock",
                                                         "vegetable_bouillon"]]}], [],
     "rule pilaf: a group or ingredientsAny with chicken_stock must also list asian_chicken_stock"),
    # a match list with seafood_stock but not its twin shellfish_stock: a dish on the twin would escape the rule
    ({}, [{"id": "blend", "require": [], "match": {"ingredientsAny": ["seafood_stock"]}}], [],
     "rule blend: a group or ingredientsAny with seafood_stock must also list shellfish_stock"),
    # a cuisineIds entry is a twin: a group with beef_stock but not beef_bone_broth lets a Vietnamese dish escape
    ({}, [{"id": "braise", "require": [["beef_stock", "beef_bouillon"]]}], [],
     "rule braise: a group or ingredientsAny with beef_stock must also list beef_bone_broth"),
    ({}, [{"id": "pancakes", "require": [["butter"]], "match": {"nameKeywords": ["pancake"], "exceptions": ["waffle fries"]}}],
     [], "rule pancakes: exception 'waffle fries' holds none of its keywords"),
    # keyword lists: text is normalized before matching, so "po-boy" never matches; a plural is covered by its singular
    ({}, [{"id": "fryer_oil", "require": [], "match": {"nameKeywords": ["po boy", "po-boy"]}}], [],
     "rule fryer_oil nameKeywords: store 'po-boy' as 'po boy'"),
    ({}, [{"id": "fryer_oil", "require": [], "match": {"nameKeywords": ["hush puppy", "hush puppies"]}}], [],
     "rule fryer_oil nameKeywords: 'hush puppies' is a form of 'hush puppy'"),
    ({}, [{"id": "fryer_oil", "require": [], "match": {"nameKeywords": ["fried"], "exceptions": ["fried rice"] * 2}}],
     [], "rule fryer_oil exceptions: 'fried rice' listed twice"),
    ({}, [], [{"id": "grill", "shares": ["fish"], "nameKeywords": ["grill", "grilled"]}],
     "equipment rule grill nameKeywords: 'grilled' is a form of 'grill'"),
    ({}, [], [{"id": "wok", "shares": ["egg"], "nameKeywords": ["stir fry"], "exceptions": ["Stir Fry Sauce"]}],
     "equipment rule wok exceptions: store 'Stir Fry Sauce' as 'stir fry sauce'"),
    ({}, [], [{"id": "grill", "shares": ["fish", "gravel"]}], "equipment rule grill: unknown class gravel"),
    ({}, [], [{"id": "grill", "shares": ["fish"], "nameKeywords": ["grilled"], "exceptions": ["grill cheese"]}],
     "equipment rule grill: exception 'grill cheese' holds none of its keywords"),
    ({}, [], [{"id": "grill", "shares": ["fish"], "sharesByCuisine": {"atlantean": ["egg"]}}],
     "equipment rule grill: sharesByCuisine has unknown cuisine 'atlantean'"),
    ({}, [], [{"id": "grill", "shares": ["fish"], "sharesByCuisine": {"korean": ["fish"]}}],
     "equipment rule grill: sharesByCuisine[korean] must be known classes, without repeats and not already in shares"),
    ({}, [], [{"id": "grill", "shares": ["fish"], "sharesByCuisine": {"korean": ["egg", "egg"]}}],
     "equipment rule grill: sharesByCuisine[korean] must be known classes, without repeats and not already in shares"),
    ({"fry_bread": {"id": "fry_bread", "classes": ["gluten"], "equipment": ["fryer", "unicorn_oven"]}}, [],
     [{"id": "fryer", "shares": ["gluten"]}], "ingredient fry_bread: equipment must be equipment rule ids"),
    ({"fry_bread": {"id": "fry_bread", "classes": ["gluten"], "equipment": ["fryer", "fryer"]}}, [],
     [{"id": "fryer", "shares": ["gluten"]}], "ingredient fry_bread: equipment must be equipment rule ids"),
    ({"tofu_x": {"id": "tofu_x", "classes": ["soy", "red_meat"]}}, [], [], "ingredient tofu_x: unknown class red_meat"),
    ({"rabbit_ragu": {"id": "rabbit_ragu", "classes": ["meat", "animal_product"]}}, [], [],
     "ingredient rabbit_ragu: needs nonkosher_meat"),
    ({"nk": {"id": "nk", "classes": ["nonkosher_meat", "animal_product"]}}, [], [], "ingredient nk: classes imply meat"),
    # ingredient rules: a census record neither listed nor exempt, a listed record without the class, a bare exemption
    ({"asiago": {"id": "asiago", "name": "Asiago", "classes": ["dairy", "animal_product"]}}, [], [],
     "ingredient asiago: list it in ingredient rule rennet", [dict(RENNET_FIXTURE)]),
    ({"feta": {"id": "feta", "name": "Feta", "classes": ["dairy", "animal_product"]}}, [], [],
     "ingredient feta: needs animal_rennet", [dict(RENNET_FIXTURE, ingredients=["feta"])]),
    ({"paneer": {"id": "paneer", "name": "Paneer", "classes": ["dairy", "animal_product"]}}, [], [],
     "the exemption of paneer needs a reason", [dict(RENNET_FIXTURE, exempt={"paneer": " "})]),
    ({"goat_cheese": {"id": "goat_cheese", "name": "Goat cheese", "classes": ["dairy", "animal_product"]}}, [], [],
     "ingredient goat_cheese: list it in ingredient rule rennet", [dict(RENNET_FIXTURE)]),
    # a census with no classes names records by word alone
    ({"marinara": {"id": "marinara", "name": "Marinara", "classes": []}}, [], [],
     "ingredient marinara: list it in ingredient rule wine",
     [dict(RENNET_FIXTURE, id="wine", classes=["alcohol"], census={"classes": [], "words": ["marinara"]})]),
    ({"cheddar": {"id": "cheddar", "name": "Cheddar", "classes": ["animal_product"]}}, [], [],
     "ingredient rule rennet: the census does not name cheddar; drop its exemption",
     [dict(RENNET_FIXTURE, exempt={"cheddar": "US-made"})]),
    ({"smoked_kielbasa": {"id": "smoked_kielbasa", "name": "Smoked kielbasa", "classes": ["meat", "pork", "animal_product"]}},
     [], [], "ingredient smoked_kielbasa: list it in ingredient rule blend",
     [dict(RENNET_FIXTURE, id="blend", classes=["beef"], census={"classes": ["pork"], "words": ["kielbasa"]})]),
]


def run_with_vocab(edit):
    """Run this script on the GOOD dish against a copy of the vocabulary that edit(files) has changed. files maps each
    vocabulary file name to its data; a string is written as the file's raw text, and a dropped name leaves no file."""
    import shutil
    import subprocess
    import tempfile
    with tempfile.TemporaryDirectory() as tmp:
        os.mkdir(os.path.join(tmp, "tools"))
        os.mkdir(os.path.join(tmp, "dishes"))
        shutil.copy(os.path.abspath(__file__), os.path.join(tmp, "tools", "dish_check.py"))
        files = copy.deepcopy(VOCAB)
        edit(files)
        for name, data in files.items():
            with open(os.path.join(tmp, name), "w", encoding="utf-8") as f:
                f.write(data if isinstance(data, str) else json.dumps(data))
        with open(os.path.join(tmp, "dishes", "american.json"), "w", encoding="utf-8") as f:
            json.dump({"cuisine": "american", "dishes": [GOOD]}, f)
        r = subprocess.run([sys.executable, "-B", "-I", os.path.join(tmp, "tools", "dish_check.py"), "--no-spec",
                            os.path.join(tmp, "dishes")], capture_output=True, text=True, encoding="utf-8")
        return r.returncode, r.stdout + r.stderr


def _preset(files, pid):
    return next(p for p in files["enums.json"]["restrictions"] if p["id"] == pid)


def _form(files, fid):
    return next(f for f in files["enums.json"]["art"]["form"] if f["id"] == fid)


def _first(files, name, key):
    return files[name][key][0]


COV_X = {"slot": "dinner", "preset": "vegan", "floor": 1, "owner": "o", "condition": "c", "why": "w"}


def vocab_file_bad():
    """Vocabulary edits the plain dish path must report (exit 1, the wanted line, no traceback): a wrong type, missing
    key, nested list, unknown key, repeated id, empty list or unreadable file in each vocabulary file, then faults of
    the right shape that later code would trip on. Built here, not at load: nothing at load reads a list's first item."""
    ING0, RULE0, Q0 = next(iter(INGS)), RULES[0]["id"], QUESTIONS[0]["id"]
    OPT0, CLASS0, CUISINE0 = QUESTIONS[0]["options"][0]["id"], CLASSES[0], E["cuisines"][0]["id"]

    def opt0(**kw):
        return lambda v: _first(v, "questions.json", "questions")["options"][0].update(**kw)

    def match0(m):
        return opt0(match=m)

    def held(*cs):
        return lambda v: v["questions.json"].update(heldBack=list(cs))
    drink = {"in": "course", "values": ["drink"], "hit": 1, "miss": 0}
    return [
    ("enums.json: classImplies.pork: must be a list, not a number",
     lambda v: v["enums.json"]["classImplies"].update(pork=5)),
    ("enums.json: classImplies.pork[0]: must be a string, not a list",
     lambda v: v["enums.json"]["classImplies"].update(pork=[["x"]])),
    ("enums.json: restrictions[vegan].excludes: missing", lambda v: _preset(v, "vegan").pop("excludes")),
    ("enums.json: restrictions[kosher].excludesTogether[0][0]: must be a string, not a list",
     lambda v: _preset(v, "kosher").update(excludesTogether=[[["x"]]])),
    (f"enums.json: allergenClasses[{CLASS0}].colour: unknown key",
     lambda v: _first(v, "enums.json", "allergenClasses").update(colour="red")),
    (f"enums.json: cuisines[{CUISINE0}]: repeats an id",
     lambda v: v["enums.json"]["cuisines"].append(_first(v, "enums.json", "cuisines"))),
    (f"ingredients.json: ingredients[{ING0}].classes: must be a list, not a string",
     lambda v: _first(v, "ingredients.json", "ingredients").update(classes="dairy")),
    (f"hidden-ingredients.json: rules[{RULE0}].why: missing",
     lambda v: _first(v, "hidden-ingredients.json", "rules").pop("why")),
    ("sentinels.json: sentinels[0].require[0][0]: must be a string, not a list",
     lambda v: _first(v, "sentinels.json", "sentinels").update(require=[[["x"]]])),
    ("synonyms.json: synonyms: must be a list, not an object", lambda v: v["synonyms.json"].update(synonyms={})),
    ("synonyms.json: wrappers.prefixes[0]: starts with U+FEFF",
     lambda v: v["synonyms.json"]["wrappers"]["prefixes"].__setitem__(0, "\ufeff" + v["synonyms.json"]["wrappers"]["prefixes"][0])),
    ("enums.json: restrictions[0].label: is not NFC",
     lambda v: v["enums.json"]["restrictions"][0].update(label="cafe\u0301")),
    ('ingredients.json: ingredients[0].id: an id holds only a-z, 0-9, "-" and "_"',
     lambda v: v["ingredients.json"]["ingredients"][0].update(id="caf\u00e9")),
    ('enums.json: slots[0]: an id holds only a-z, 0-9, "-" and "_"',
     lambda v: v["enums.json"]["slots"].__setitem__(0, "\u212arunch")),
    ('questions.json: questions[0].options[0].id: an id holds only a-z, 0-9, "-" and "_"',
     lambda v: v["questions.json"]["questions"][0]["options"][0].update(id="Yes")),
    ("synonyms.json: wrappers.prefixes: missing", lambda v: v["synonyms.json"]["wrappers"].pop("prefixes")),
    ("synonyms.json: wrappers.infixes: unknown key", lambda v: v["synonyms.json"]["wrappers"].update(infixes=["x"])),
    ("synonyms.json: wrappers.suffixes: must not be empty", lambda v: v["synonyms.json"]["wrappers"].update(suffixes=[])),
    ("synonyms.json: separators[0]: must be a string, not a number", lambda v: v["synonyms.json"].update(separators=[1])),
    ("synonyms.json: separators: missing", lambda v: v["synonyms.json"].pop("separators")),
    (f"questions.json: questions[{Q0}].options[{OPT0}].match.table: missing",
     lambda v: _first(v, "questions.json", "questions")["options"][0].update(match={"attr": "temp"})),
    ("questions.json: (file): cannot read", lambda v: v.update({"questions.json": "{not json"})),
    ("enums.json: (file): cannot read: repeated key 'version'",
     lambda v: v.update({"enums.json": '{"version": 1,' + json.dumps(v["enums.json"])[1:]})),
    ("sentinels.json: (file): cannot read", lambda v: v.pop("sentinels.json")),
    ("coverage.json: (file): cannot read", lambda v: v.pop("coverage.json")),
    ("enums.json: art.form[ball].means: missing", lambda v: _form(v, "ball").pop("means")),
    ("enums.json: art.form[ball]: repeats an id", lambda v: v["enums.json"]["art"]["form"].append(_form(v, "ball"))),
    ("art form ball: means must be one line", lambda v: _form(v, "ball").update(means=" ")),
    ("art form ball: means must be one line", lambda v: _form(v, "ball").update(means="Balls.\nOn a plate.")),
    ("art form ball: unknown ingredient red_meat", lambda v: _form(v, "ball").update(shows=[["steak"], ["steak", "red_meat"]])),
    ("classImplies pork: unknown class red_meat", lambda v: v["enums.json"]["classImplies"].update(pork=["red_meat"])),
    ("restriction vegan: unknown class red_meat", lambda v: _preset(v, "vegan")["excludes"].append("red_meat")),
    ("restriction vegan: unknown class rennett",
     lambda v: _preset(v, "vegan")["notices"].append({"class": "rennett", "text": "Often made with animal rennet."})),
    ("restriction vegan: disclosure must say 'typical recipe'",
     lambda v: _preset(v, "vegan").update(disclosure="Confirm with the restaurant.")),
    ("restriction vegan: notice must not say 'typical recipe'",
     lambda v: _preset(v, "vegan")["notices"][0].update(text="Wine may be fined. Typical recipe; confirm with the restaurant.")),
    ("crossContactNotice must not say 'typical recipe'",
     lambda v: v["enums.json"].update(crossContactNotice="Typical recipe; may share equipment with {class}.")),
    ("restriction vegetarian: missing", lambda v: v["enums.json"]["restrictions"].remove(_preset(v, "vegetarian"))),
    ("restriction nut_free: an allergy never asks without", lambda v: _preset(v, "nut_free").update(adaptableAllowed=True)),
    # a new ask must state its rules; the checker hard-codes no ask id
    ("enums.json: asks[hold_it].allowsBase: missing",
     lambda v: v["enums.json"]["asks"].append({"id": "hold_it", "means": "x"})),
    ("restriction kosher: each excludesTogether entry is a pair",
     lambda v: _preset(v, "kosher")["excludesTogether"].append(["meat", "dairy", "fish"])),
    (f"question {Q0}.{OPT0}: unknown attribute 'tempo'", match0({"attr": "tempo", "table": [0]})),
    (f"question {Q0}.{OPT0}: table for temp needs", match0({"attr": "temp", "table": [0]})),
    (f"question {Q0}.{OPT0}: cannot match on 'colour'", match0({"in": "colour", "values": ["x"], "hit": 1, "miss": 0})),
    *[(f"question {Q0}.{OPT0}: {k} needs at least one match", match0({k: []})) for k in ("mean", "min", "max")],
    # admits: held-back courses, each once, that the option's own course match scores as a hit
    (f"question {Q0}.{OPT0}: admits 'drink' listed twice", opt0(match=drink, admits=["drink", "drink"])),
    (f"question {Q0}.{OPT0}: admits snack, which heldBack does not hold",
     opt0(match=dict(drink, values=["snack"]), admits=["snack"])),
    (f"question {Q0}.{OPT0}: admits drink, which its match does not score as a course hit",
     opt0(match={"const": 1}, admits=["drink"])),
    (f"question {Q0}.{OPT0}: admits drink, which its match does not score as a course hit",
     opt0(match=dict(drink, values=["snack"]), admits=["drink"])),
    (f"question {Q0}.{OPT0}: admits drink, which its match does not score as a course hit",
     opt0(match=dict(drink, hit=0, miss=1), admits=["drink"])),
    (f"questions.json: questions[{Q0}].options[{OPT0}].admits: must not be empty", opt0(admits=[])),
    ("heldBack: unknown course brunch", held("drink", "brunch")),
    ("heldBack 'drink' listed twice", held("drink", "drink")),
    ("heldBack snack: no option admits it, so it is never offered", held("drink", "snack")),
    ("questions.json: heldBack: missing", lambda v: v["questions.json"].pop("heldBack")),
    (f"question {Q0}.{OPT0}: unknown proteins value rabbit",
     match0({"in": "proteins", "values": ["rabbit"], "hit": 1, "miss": 0})),
    (f"question {Q0}.{OPT0}: a meat group lists every land-animal protein; add other_meat",
     match0({"in": "proteins", "values": ["beef", "pork", "chicken", "duck", "turkey", "lamb", "goat"], "hit": 1,
             "miss": 0})),
    ("cuisineMayContain american: unknown class", lambda v: v["enums.json"]["cuisineMayContain"].update(american=["x"])),
    ("cuisineMayContain atlantean: unknown cuisine",
     lambda v: v["enums.json"]["cuisineMayContain"].update(atlantean=["peanut"])),
    ("crossContactNotice must hold {class}", lambda v: v["enums.json"].update(crossContactNotice="Shared fryer.")),
    ("coverage floorPresets: unknown restriction gluten_free",
     lambda v: v["enums.json"]["restrictions"].remove(_preset(v, "gluten_free"))),
    ("coverage slotCounts afternoon: drink is not a food course; drinks never count",
     lambda v: v["coverage.json"]["slotCounts"].update(afternoon=["side", "drink"])),
    ("coverage counts: drink is not a food course", lambda v: v["coverage.json"].update(counts=["main", "drink"])),
    ("coverage slotCounts teatime: unknown slot", lambda v: v["coverage.json"]["slotCounts"].update(teatime=["side"])),
    ("coverage floor: must be at least 1", lambda v: v["coverage.json"].update(floor=0)),
    ("coverage exception dinner x halal: unknown slot, or a preset with no floor", lambda v: v["coverage.json"][
        "exceptions"].append(dict(COV_X, preset="halal"))),
    ("coverage exception dinner x vegan: floor must be from 0 to below 12", lambda v: v["coverage.json"][
        "exceptions"].append(dict(COV_X, floor=12))),
    ("coverage exception dinner x vegan: listed twice", lambda v: v["coverage.json"]["exceptions"].extend(
        [COV_X] * 2)),
    ("coverage exception dinner x vegan: owner is empty", lambda v: v["coverage.json"]["exceptions"].append(
        dict(COV_X, owner=" "))),
    ("attribute price: missing", lambda v: v["enums.json"].update(
        attributes=[a for a in v["enums.json"]["attributes"] if a["id"] != "price"])),
    ("attribute price: the scale must reach 3", lambda v: next(
        a for a in v["enums.json"]["attributes"] if a["id"] == "price").update(max=2)),
    ("questions.json: questions: must not be empty", lambda v: v["questions.json"].update(questions=[])),
    (f"questions.json: questions[{Q0}].options: must not be empty",
     lambda v: _first(v, "questions.json", "questions").update(options=[])),
    ("ingredients.json: ingredients: must not be empty", lambda v: v["ingredients.json"].update(ingredients=[])),
    ("hidden-ingredients.json: rules: must not be empty", lambda v: v["hidden-ingredients.json"].update(rules=[])),
    ("enums.json: allergenClasses: must not be empty", lambda v: v["enums.json"].update(allergenClasses=[])),
    ("enums.json: cuisines: must not be empty", lambda v: v["enums.json"].update(cuisines=[])),
    ]


JUNK = [[1.5]]  # a value no vocabulary shape accepts


def shape_locations(v, s, path=(), form=(), seen=None):
    """(path, required) for the first value at every place shape s describes in v (form: the path with list indexes
    and map keys as "*"). The shape self-test puts JUNK there and deletes a required record key; each must fault."""
    seen = set() if seen is None else seen
    if callable(s) and not isinstance(s, type):
        s = s()
    if isinstance(s, tuple):
        n = next(n for n, a in enumerate(s) if not shape_faults(v, a))
        s, form = s[n], form + (n,)  # each match form is its own place
    if isinstance(s, list):
        steps = [(n, s[0], "*", False) for n in range(len(v))]
    elif isinstance(s, dict):
        steps = [(k, s[str], "*", False) if str in s else (k, s.get(k, s.get("?" + k)), k, k in s) for k in v]
    else:
        return
    for k, ks, f, required in steps:
        if form + (f,) not in seen:
            seen.add(form + (f,))
            yield path + (k,), required
        yield from shape_locations(v[k], ks, path + (k,), form + (f,), seen)


def prompt_rec(sha, pid="judge-1", rejudge=({"kind": "all"},)):
    return {"id": pid, "sha256": sha, "date": "2026-12-10", "changed": "t", "rejudge": list(rejudge)}


def ledger_files(fp, reviews=None, findings=(), results=None, review_fp=None, prompts=None):
    """A review ledger for the GOOD dish: one allergen review at review_fp (default fp), one panel run that passed
    fingerprint fp, and the current judge prompt listed."""
    did = GOOD["id"]
    run_rec = {"id": "panel-1", "date": "2026-12-10", "judges": [{"model": "a", "vendor": "v"}, {"model": "b", "vendor": "v"}],
               "prompt": prompt_sha(), "scorer": scorer_sha(), "note": "test"}
    return ({"version": 1, "rejectionReasons": [{"id": "menu_variant", "means": "t"}],
             "findings": list(findings), "reviews": reviews if reviews is not None else [
                {"id": "allergen-1", "kind": "allergen", "date": "2026-12-10", "by": "test",
                 "dishes": [{"dish": did, "fingerprint": review_fp or fp}], "note": "t"}]},
            {"version": 1, "runs": [run_rec], "results": results if results is not None else [
                {"dish": did, "run": "panel-1", "input": "0" * 64, "fingerprint": fp, "scorer": scorer_sha(),
                 "result": "pass"}]},
            {"version": 1, "prompts": prompts if prompts is not None else [prompt_rec(prompt_sha())]})


def finding(status, pin=None, **kw):
    f = {"id": "F-1", "dish": GOOD["id"], "class": "dairy", "source": "allergen-1", "status": status, "note": "t",
         "resolution": "fixed" if status == "closed" else None, "commit": "abcdef1" if status == "closed" else None}
    if pin is not None:
        f["pin"] = pin
    f.update(kw)
    return f


def review_test():
    """Approval rules, the ledger, the fingerprint and the approval commands. Returns failures."""
    import shutil
    import subprocess
    import tempfile
    failures = []
    fp = fingerprint(GOOD)
    approved = copy.deepcopy(GOOD)
    approved["review"] = {"status": "approved", "commit": "abcdef1", "fingerprint": fp, "allergenReview": "allergen-1",
                          "panel": "panel-1"}

    def rules(d, files):
        with tempfile.TemporaryDirectory() as tmp:
            for name, data in zip(LEDGER_SHAPES, files):
                with open(os.path.join(tmp, name), "w", encoding="utf-8") as f:
                    f.write(data if isinstance(data, str) else json.dumps(data))
            p = os.path.join(tmp, "american.json")
            with open(p, "w", encoding="utf-8") as f:
                json.dump({"cuisine": "american", "dishes": [d]}, f)
            lines = []
            run([p], emit=lines.append, allocation=None, reviews=tmp)
            return sorted({ln.split(": ")[2] for ln in lines})

    def with_review(**kw):
        d = copy.deepcopy(approved)
        d["review"].update(kw)
        return d
    def run_under(sha, prompts):  # the panel run judged under prompt sha; prompts.json lists prompts
        files = ledger_files(fp, prompts=prompts)
        files[1]["runs"][0]["prompt"] = sha
        return files

    def cert_reason(*findings, classes=(None, "alcohol"), diet_only=False):  # a reason "cert" closing classes only
        files = ledger_files(fp, findings=findings)
        r = {"id": "cert", "means": "t"}
        if classes is not None:
            r["classes"] = list(classes)
        if diet_only:
            r["dietOnly"] = True
        files[0]["rejectionReasons"].append(r)
        return files

    def searched_reason(*findings, needs=("searched",)):  # a reason "unsourced" that needs the fields in needs
        files = ledger_files(fp, findings=findings)
        files[0]["rejectionReasons"].append({"id": "unsourced", "means": "t", "needs": list(needs)})
        return files

    def after(*rejudge):  # the run used an older prompt; the current one re-judges rejudge
        return run_under("1" * 64, [prompt_rec("1" * 64), prompt_rec(prompt_sha(), "judge-2", rejudge)])
    in_a1 = {"id": "a1-american", "kind": "allergen", "date": "2026-12-10", "by": "t", "note": "t",
             "dishes": [{"dish": GOOD["id"], "fingerprint": fp}]}
    a1_scope = after({"kind": "changedSince", "round": "a1"})
    a1_scope[0]["reviews"].append(in_a1)
    a1_changed = copy.deepcopy(a1_scope)
    a1_changed[0]["reviews"][-1]["dishes"][0]["fingerprint"] = "d" * 64
    newer_findings = ledger_files(fp)
    newer_findings[1]["runs"].append(dict(newer_findings[1]["runs"][0], id="panel-2"))
    newer_findings[1]["results"].append(dict(newer_findings[1]["results"][0], run="panel-2", result="findings"))
    old_scorer = ledger_files(fp)
    old_scorer[1]["results"][0]["scorer"] = "2" * 64
    held_dairy = finding("held", "mayContain")  # GOOD has cheddar: dairy contains ranks above the pin
    cases = [  # (wanted rules, dish, ledger files); [] means the dish passes
        ([], approved, ledger_files(fp)),
        ([], with_review(panel=None), ledger_files(fp, results=[])),  # the panel is no approval condition
        ([], approved, ledger_files(fp, findings=[finding("closed")])),
        ([], approved, ledger_files(fp, findings=[held_dairy])),
        ([], approved, ledger_files(fp, findings=[finding("held", "contains")])),
        (["review-stale"], with_review(fingerprint="f" * 64), ledger_files("f" * 64)),
        (["review-stale"], dict(approved, blurb="Rice and black beans"), ledger_files(fp)),
        (["review-findings"], approved, ledger_files(fp, findings=[finding("open")])),
        (["review-findings"], with_review(allergenReview="allergen-2"), ledger_files(fp)),
        (["review-findings"], approved, ledger_files(fp, reviews=[
            {"id": "allergen-1", "kind": "editor", "date": "2026-12-10", "by": "t",
             "dishes": [{"dish": GOOD["id"], "fingerprint": fp}], "note": "t"}])),
        (["review-findings"], approved, ledger_files(fp, review_fp="d" * 64)),
        (["review-panel"], approved, ledger_files(fp, results=[])),
        (["review-ledger", "review-panel"], approved, run_under("1" * 64, None)),  # a prompt not listed
        (["review-panel"], approved, after({"kind": "all"})),
        (["review-panel"], approved, after({"kind": "dishes", "dishes": [GOOD["id"]]})),
        ([], approved, after({"kind": "counterChoice"})),  # GOOD's names match no counterChoice rule
        ([], approved, a1_scope),  # a1 reviewed the dish at its current facts
        (["review-panel"], approved, a1_changed),  # changed since a1
        (["review-ledger", "review-panel"], approved, after({"kind": "some"})),  # an unknown kind covers every dish
        (["review-ledger", "review-panel"], approved, after({"kind": "all", "round": "a1"})),
        (["review-ledger"], approved, after({"kind": "dishes", "dishes": ["no-such-dish"]})),
        (["review-ledger", "review-panel"], approved, after({"kind": "changedSince", "round": "Round 1"})),
        (["review-ledger"], approved, run_under("3" * 64, [prompt_rec("3" * 64)])),  # the current prompt is not listed
        (["review-ledger", "review-panel"], approved,  # listed twice: the later entry covers the dish
         ledger_files(fp, prompts=[prompt_rec(prompt_sha()), prompt_rec(prompt_sha(), "judge-2")])),
        ([], approved, after()),  # a prompt that sends no dish back
        (["review-ledger"], approved, ledger_files(fp, prompts=[dict(prompt_rec("1" * 64), date="2026-12-11"),
                                                                prompt_rec(prompt_sha(), "judge-2")])),
        (["review-ledger"], approved, ledger_files(fp, prompts=[dict(prompt_rec(prompt_sha()), changed=" ")])),
        (["review-panel"], approved, newer_findings),  # a later run's findings outweigh an older pass
        (["review-panel"], approved, old_scorer),
        (["review-panel"], approved, ledger_files("e" * 64, review_fp=fp)),
        (["review-panel"], approved, ledger_files(fp, results=[
            {"dish": GOOD["id"], "run": "panel-1", "input": "0" * 64, "fingerprint": fp, "scorer": scorer_sha(),
             "result": "findings"}])),
        (["review"], with_review(commit=None), ledger_files(fp)),
        (["review-held"], approved, ledger_files(fp, findings=[finding("held", "crossContact", **{"class": "egg"})])),
        (["review-ledger"], GOOD, ledger_files(fp, findings=[finding("closed", commit=None)])),
        ([], approved, ledger_files(fp, findings=[finding("closed", reason="menu_variant")])),
        # a rejected finding leaves the record below what it asked for (GOOD: dairy contains, egg absent)
        ([], approved, ledger_files(fp, findings=[finding("closed", reason="menu_variant", note="Wants mayContain: t",
                                                          **{"class": "egg"})])),
        (["review-rejected"], approved, ledger_files(fp, findings=[finding("closed", reason="menu_variant",
                                                                           note="Wants mayContain: t")])),
        (["review-rejected"], approved, ledger_files(fp, findings=[finding("closed", reason="menu_variant",
                                                                           note="Wants contains: t")])),
        ([], approved, ledger_files(fp, findings=[finding("closed", note="Wants mayContain: t")])),  # adopted: no reason
        (["review-ledger"], approved, ledger_files(fp, findings=[finding("closed", note="Wants maycontain: t")])),
        (["review-ledger"], GOOD, ledger_files(fp, findings=[finding("closed", reason="looks_fine")])),
        (["review-ledger"], GOOD, ledger_files(fp, findings=[finding("open", reason="menu_variant")])),
        # a reason with classes closes findings on those classes only (certification_outside_catalogue)
        ([], approved, cert_reason(finding("closed", reason="cert", **{"class": None}))),
        (["review-ledger"], GOOD, cert_reason(finding("closed", reason="cert"))),
        (["review-ledger"], GOOD, cert_reason(classes=["no_such_class"])),
        # a dietOnly reason (restaurant_dependent) never closes an allergen: its classes leave out every allergy class
        ([], approved, cert_reason(classes=[None, "pork"], diet_only=True)),
        (["review-ledger"], GOOD, cert_reason(classes=[None, "pork", "dairy"], diet_only=True)),
        (["review-ledger"], GOOD, cert_reason(classes=None, diet_only=True)),
        # a reason that needs searched closes a finding only with the list of what was searched (no_us_evidence)
        ([], approved, searched_reason(finding("closed", reason="unsourced", searched=["a US menu"]))),
        (["review-ledger"], GOOD, searched_reason(finding("closed", reason="unsourced"))),
        (["review-ledger"], GOOD, searched_reason(finding("closed", reason="unsourced", searched=[" "]))),
        (["review-ledger"], GOOD, searched_reason(finding("closed", reason="unsourced", searched=["a", "a"]))),
        (["review-ledger"], GOOD, searched_reason(finding("closed", reason="menu_variant", searched=["a US menu"]))),
        (["review-ledger"], GOOD, searched_reason(needs=["no_such_field"])),
        (["review-ledger"], GOOD, ledger_files(fp, reviews=[
            {"id": "allergen-1", "kind": "allergen", "date": "2026-12-10", "by": "t",
             "dishes": [{"dish": GOOD["id"], "fingerprint": None}], "note": "t"}])),
        (["review-ledger"], GOOD, ledger_files(fp, reviews=[
            {"id": "allergen-1", "kind": "allergen", "date": "2026-12-10", "by": "t", "dishes": [], "note": "t"}])),
        (["review-ledger"], GOOD, ledger_files(fp, reviews=[
            {"id": "allergen-1", "kind": "allergen", "date": "2026-12-10", "by": "t",
             "dishes": [{"dish": GOOD["id"], "fingerprint": fp}] * 2, "note": "t"}])),
        ([], GOOD, ledger_files(fp, reviews=[
            {"id": "allergen-1", "kind": "editor", "date": "2026-12-10", "by": "t",
             "dishes": [{"dish": GOOD["id"], "fingerprint": None}], "note": "t"}])),
        (["review-ledger"], GOOD, ledger_files(fp, findings=[finding("open", source="nowhere")])),
        (["review-ledger"], GOOD, ledger_files(fp, findings=[finding("open", dish="no-such-dish")])),
        (["review-ledger"], GOOD, ledger_files(fp, findings=[finding("open", "mayContain")])),
        (["review-ledger"], GOOD, ledger_files(fp, findings=[finding("held")])),
        (["review-ledger"], GOOD, ledger_files(fp, findings=[finding("held", "absent")])),
        (["review-ledger"], GOOD, ledger_files(fp, findings=[finding("held", "mayContain", **{"class": None})])),
        (["review-ledger"], GOOD, ledger_files(fp, findings=[finding("open", **{"class": "red_meat"})])),
        (["review-ledger"], GOOD, ledger_files(fp, findings=[{k: v for k, v in finding("open").items() if k != "note"}])),
        (["review-findings", "review-ledger", "review-panel"], approved, ("{not json", "[]")),
    ]
    one_judge = ledger_files(fp)
    one_judge[1]["runs"][0]["judges"].pop()
    bad_hash = ledger_files(fp, results=[{"dish": GOOD["id"], "run": "panel-1", "input": "x", "fingerprint": fp,
                                          "scorer": scorer_sha(), "result": "pass"}])
    two_results = ledger_files(fp)
    two_results[1]["results"] *= 2
    cases += [(["review-ledger"], GOOD, one_judge), (["review-ledger"], GOOD, bad_hash),
              (["review-ledger"], GOOD, two_results)]
    for want, d, files in cases:
        got = rules(d, files)
        if got != want:
            failures.append(f"review rules: want {want}, got {got} for {d['review']} with {str(files)[:160]}")
    # --approve's record: the latest allergen review and no panel run, whatever the runs say
    def as_ledger(files):
        led = load_ledger(None, print)
        fdata, pdata, qdata = files
        led["reviews"] = {r["id"]: r for r in fdata["reviews"]}
        led["runs"] = {r["id"]: r for r in pdata["runs"]}
        led["results"] = {(r["dish"], r["run"]): r for r in pdata["results"]}
        led["prompts"] = qdata["prompts"]
        return led
    rv, problems = approval_record(GOOD, as_ledger(newer_findings))
    if rv["panel"] is not None or problems:
        failures.append(f"approval record: a panel run's findings block approval: {rv} {problems}")
    led = as_ledger(ledger_files(fp))
    rv, problems = approval_record(GOOD, led)
    if problems or (rv["allergenReview"], rv["panel"], rv["fingerprint"]) != ("allergen-1", None, fp):
        failures.append(f"approval record: {rv} {problems}")
    # scope entries: counterChoice reads the name and the aliases
    rule = COUNTER["rules"][0]
    kw, cus = rule["match"]["nameKeywords"][0], rule["match"].get("cuisines", ["american"])[:1]
    for d, want in ((dict(GOOD, name=f"{kw.capitalize()} test bowl", cuisines=cus), True),
                    (dict(GOOD, aliases=[f"{kw} test bowl"], cuisines=cus), True), (GOOD, False)):
        if scope_covers({"kind": "counterChoice"}, d, fp, led) != want:
            failures.append(f"rejudge scope counterChoice: {d['name']!r} {d['aliases']} should{'' if want else ' not'} match")
    led["findings"] = [finding("open")]
    if not approval_record(GOOD, led)[1]:
        failures.append("approval record ignores an open finding")
    # the fingerprint covers each fact it lists and nothing else
    global CHECKER_SCHEMA
    fried = dict(GOOD, name="Fried test stew")  # meets the fryer equipment rule and a stew hidden rule

    def matched(d):
        return [r for r in RULES if rule_matches(r["match"], d, [d["name"]] + d["aliases"], d["ingredients"], d["cuisines"])]
    hidden = next((r["id"] for r in matched(fried)), None)
    unmatched = next(r["id"] for r in RULES if r not in matched(GOOD))

    def touch_rule(rid):  # looked up at call time: each case restores RULES with fresh copies
        return lambda: next(r for r in RULES if r["id"] == rid).update(why="x")
    other_ing = next(i for i in INGS if i not in GOOD["ingredients"])
    inherits = next(i for i in INGS if INGS[i].get("equipment"))  # an ingredient with an equipment fact

    def by_cuisine(cu):  # gives the first rule an add-on class for one cuisine
        extra = next(c for c in CLASSES if c not in EQUIPMENT[0]["shares"])
        return lambda: EQUIPMENT[0].setdefault("sharesByCuisine", {}).update({cu: [extra]})
    edits = [  # (what, dish, edit to the module data, whether the fingerprint must change)
        ("a dish field", dict(GOOD, popularity=0.6), None, True),
        ("a listed ingredient's record", GOOD, lambda: INGS["cheddar"].update(notes="x"), True),
        ("a sometimes ingredient's record", dict(GOOD, sometimes=[other_ing]), lambda: INGS[other_ing].update(notes="x"), True),
        ("an absentChecked ingredient's record", dict(GOOD, absentChecked=[other_ing]),
         lambda: INGS[other_ing].update(notes="x"), True),
        ("a matched equipment rule", fried, lambda: EQUIPMENT[0].update(why="x"), True),
        ("a stated equipment rule", dict(GOOD, equipment=[EQUIPMENT[0]["id"]]), lambda: EQUIPMENT[0].update(why="x"),
         True),
        ("an inherited equipment rule", dict(GOOD, ingredients=GOOD["ingredients"] + [inherits]),
         lambda: next(q for q in EQUIPMENT if q["id"] in INGS[inherits]["equipment"]).update(why="x"), True),
        ("a cuisine default", GOOD, lambda: MAYC.update(american=MAYC.get("american", []) + ["x"]), True),
        ("a cuisine default, for a drink", dict(GOOD, course="drink", format="drink"),
         lambda: MAYC.update(american=MAYC.get("american", []) + ["x"]), False),
        ("CHECKER_SCHEMA", GOOD, lambda: globals().update(CHECKER_SCHEMA=CHECKER_SCHEMA + 1), True),
        ("the review", dict(GOOD, review=approved["review"]), None, False),
        ("an unnamed ingredient", GOOD, lambda: INGS[other_ing].update(notes="x"), False),
        ("an unmatched hidden rule", GOOD, touch_rule(unmatched), False),
        ("an unmatched equipment rule", GOOD, lambda: EQUIPMENT[0].update(why="x"), False),
        ("a stated rule's sharesByCuisine for the dish's cuisine", dict(GOOD, equipment=[EQUIPMENT[0]["id"]]),
         by_cuisine(GOOD["cuisines"][0]), True),
        ("a stated rule's sharesByCuisine for another cuisine", dict(GOOD, equipment=[EQUIPMENT[0]["id"]]),
         by_cuisine(next(c for c in CUISINES if c not in GOOD["cuisines"])), False),
    ]
    if hidden:
        edits.append(("a matched hidden rule", fried, touch_rule(hidden), True))
    else:
        failures.append("fingerprint: no hidden rule matches the fried fixture; it needs one")
    saved = copy.deepcopy((INGS, MAYC, RULES, EQUIPMENT)), CHECKER_SCHEMA
    for what, d, edit, changes in edits:
        before = fingerprint(d if edit else GOOD)  # an edit to the data is judged on the same dish
        if edit:
            edit()
        after = fingerprint(d)
        for live, old in zip((INGS, MAYC), saved[0][:2]):
            live.clear()
            live.update(copy.deepcopy(old))
        for live, old in zip((RULES, EQUIPMENT), saved[0][2:]):
            live[:] = copy.deepcopy(old)
        CHECKER_SCHEMA = saved[1]
        if (before != after) != changes:
            failures.append(f"fingerprint: {what} {'does not change' if changes else 'changes'} it")
    # the commands end to end, in a scratch git checkout of the vocabulary and one dish
    if not shutil.which("git"):
        return failures + ["approval commands: git not found"]
    with tempfile.TemporaryDirectory() as tmp:
        for name in VOCAB_SHAPES:
            shutil.copy(os.path.join(CAT, name), tmp)
        for sub in ("tools", "dishes", "reviews"):
            os.mkdir(os.path.join(tmp, sub))
        shutil.copy(os.path.abspath(__file__), os.path.join(tmp, "tools"))
        shutil.copy(JUDGE_PROMPT, os.path.join(tmp, "reviews"))
        dish_file = os.path.join(tmp, "dishes", "american.json")
        with open(dish_file, "w", encoding="utf-8") as f:
            f.write(json.dumps({"cuisine": "american", "dishes": [GOOD]}, indent=1, ensure_ascii=False) + "\n")
        # the real allocation plus GOOD: the vocabulary's twin links name real dishes (twin_dish_errors)
        plan = load_allocation(ALLOCATION)
        plan["cuisines"]["american"].append({"id": GOOD["id"], "name": GOOD["name"]})
        with open(os.path.join(tmp, "dishes", "_allocation.json"), "w", encoding="utf-8") as f:
            json.dump(plan, f)

        def ledger(*files):
            for name, data in zip(LEDGER_SHAPES, files):
                with open(os.path.join(tmp, "reviews", name), "w", encoding="utf-8") as f:
                    json.dump(data, f)

        def cli(*args):
            r = subprocess.run([sys.executable, "-B", "-I", os.path.join(tmp, "tools", "dish_check.py"), "--no-spec", *args],
                               capture_output=True, text=True, encoding="utf-8")
            return r.returncode, r.stdout + r.stderr

        def git_in(*args):
            subprocess.run(["git", "-C", tmp, "-c", "user.name=test", "-c", "user.email=test@example.invalid", *args],
                           capture_output=True, check=True)

        def review_of():
            return read_json(dish_file)["dishes"][0]["review"]
        ledger(*ledger_files(fp, findings=[finding("open")]))
        git_in("init", "-q")
        git_in("add", "-A")
        git_in("commit", "-q", "-m", "test")
        head = subprocess.run(["git", "-C", tmp, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
        rc, out = cli("--approve", GOOD["id"])
        if rc != 1 or "open findings" not in out:
            failures.append(f"approve with an open finding: exit {rc}: {out[-300:]}")
        ledger(*ledger_files(fp))
        with open(dish_file, encoding="utf-8") as f:
            text = f.read()
        with open(dish_file, "w", encoding="utf-8") as f:
            f.write(text.replace('"popularity": 0.5', '"popularity": 0.6'))
        rc, out = cli("--approve", GOOD["id"])
        if rc != 1 or "differs from HEAD" not in out:
            failures.append(f"approve with uncommitted facts: exit {rc}: {out[-300:]}")
        with open(dish_file, "w", encoding="utf-8") as f:
            json.dump({"cuisine": "american", "dishes": [dict(GOOD, art=SAMPLE_ART)]}, f)
        rc, out = cli("--approve", GOOD["id"])
        rv = review_of()
        if rc != 0 or rv != dict(approved["review"], commit=head, panel=None):
            failures.append(f"approve: exit {rc}, review {rv}: {out[-300:]}")
        rc, out = cli(os.path.join(tmp, "dishes"))
        if rc != 0:
            failures.append(f"approved dish fails the checker: {out[-300:]}")
        tmp_prompt = os.path.join(tmp, "reviews", "judge-prompt.md")
        with open(tmp_prompt, encoding="utf-8") as f:
            prompt_text = f.read()
        with open(tmp_prompt, "a", encoding="utf-8") as f:
            f.write("One more line.\n")
        rc, out = cli(os.path.join(tmp, "dishes"))
        if rc != 1 or ": review-ledger: " not in out or "not the newest entry" not in out:
            failures.append(f"a judge prompt edit that prompts.json does not list passes: exit {rc}: {out[-300:]}")
        with open(tmp_prompt, "w", encoding="utf-8", newline="") as f:
            f.write(prompt_text)
        ings = read_json(os.path.join(tmp, "ingredients.json"))
        next(i for i in ings["ingredients"] if i["id"] == "cheddar")["notes"] = "changed"
        with open(os.path.join(tmp, "ingredients.json"), "w", encoding="utf-8") as f:
            json.dump(ings, f)
        rc, out = cli(os.path.join(tmp, "dishes"))
        if rc != 1 or ": review-stale: " not in out:
            failures.append(f"an ingredient edit does not stale the approval: exit {rc}: {out[-300:]}")
        with open(dish_file, encoding="utf-8") as f:
            before = f.read()
        rc, out = cli("--demote-stale")
        with open(dish_file, encoding="utf-8") as f:
            after = f.read()
        if rc != 0 or review_of() != dict(approved["review"], commit=head, status="draft", panel=None) or after != before.replace(
                '"status": "approved"', '"status": "draft"'):
            failures.append(f"demote-stale: exit {rc}, review {review_of()}: {out[-300:]}")
    return failures


def readme_block(marker):
    """The README.md text between <!-- marker --> and <!-- /marker -->, or None when a marker is missing."""
    with open(os.path.join(CAT, "README.md"), encoding="utf-8") as f:
        text = f.read()
    a, b = text.find(f"<!-- {marker} -->"), text.find(f"<!-- /{marker} -->")
    return text[a:b] if 0 <= a < b else None


def rule_id_test():
    """The rule ids in README.md (between the rule-ids markers) equal the ids this file emits: err() and emit()
    literals, approval tuples and the BAD fixtures' ids (which cover rules a loop names). "x:<...>" is one id."""
    with open(os.path.abspath(__file__), encoding="utf-8") as f:
        src = f.read()
    body = src[:src.index("\nGOOD = {")]
    found = {m.group(1) + (":<…>" if m.group(2) else "") for m in re.finditer(
        r'\berr\((?:[\w.]+(?:\[[^\]]*\])?,\s*)*f?"([a-z][a-z0-9-]*)(:\{)?', body)}
    found |= set(re.findall(r'\(\s*"(review-[a-z]+)",', body))
    found |= set(re.findall(r'\{path\}: [^:"]*: ([a-z][a-z0-9-]*):', body))
    found |= {w.split(":")[0] + ":<…>" if ":" in w else w for w, _ in BAD}
    block = readme_block("rule-ids")
    if block is None:
        return ["README.md: rule-ids markers missing"]
    listed = set(re.findall(r"`([a-z][a-z0-9:<…>-]*)`", block))
    out = []
    if found - listed:
        out.append(f"README.md rule ids lack {sorted(found - listed)}")
    if listed - found:
        out.append(f"README.md lists rule ids the checker never emits: {sorted(listed - found)}")
    return out


RUNTIME_VOCAB = ("enums.json", "ingredients.json", "synonyms.json", "questions.json")


def runtime_files_test():
    """The runtime-files list in README.md (the app bundle's source) is the engine's vocabulary plus one dish file per
    cuisine, and every listed file exists."""
    block = readme_block("runtime-files")
    if block is None:
        return ["README.md: runtime-files markers missing"]
    listed = re.findall(r"^- `([^`]+)`$", block, re.M)
    want = set(RUNTIME_VOCAB) | {f"dishes/{c['id']}.json" for c in E["cuisines"]}
    out = []
    if len(listed) != len(set(listed)) or set(listed) != want:
        out.append(f"README.md runtime files: lack {sorted(want - set(listed))}, extra {sorted(set(listed) - want)}, "
                   f"{len(listed) - len(set(listed))} repeated")
    out += [f"README.md runtime file {p} does not exist" for p in listed if not os.path.isfile(os.path.join(CAT, p))]
    return out


def shape_keys(s, seen=frozenset()):
    """Every (key, optional) pair a VOCAB_SHAPES shape names, at any depth; map keys typed str are not names. Only a
    function shape (the match grammar) can refer to itself, so only those are tracked."""
    if callable(s) and not isinstance(s, type):
        return set() if s in seen else shape_keys(s(), seen | {s})
    if isinstance(s, dict):
        return ({(k.lstrip("?"), k.startswith("?")) for k in s if isinstance(k, str)}
                | {p for v in s.values() for p in shape_keys(v, seen)})
    if isinstance(s, (list, tuple)):
        return {p for v in s for p in shape_keys(v, seen)}
    return set()


DISH_SHAPE = ({(k, k in OPTIONAL) for k in KEYS} | {(k, False) for k in SOURCE_KEYS | ADAPTABLE_KEYS | SEARCH_KEYS}
              | {(k, True) for k in VOCAB_SHAPES["enums.json"]["art"]}
              | {(k, False) for k in REVIEW_KEYS})  # adaptable sources is optional, as the dish key is


def record_shape_errors(block):
    """README "Record shape" against the lint: a Dish section and one section per runtime vocabulary file; every key the
    lint knows there appears as `key` when required and `key`? when optional (a key both ways somewhere shows both
    forms), and each bullet opens with a key of its section."""
    if block is None:
        return ["README.md: record-shape markers missing"]
    want = {"Dish": DISH_SHAPE} | {f"`{f}`": shape_keys(VOCAB_SHAPES[f]) for f in RUNTIME_VOCAB}
    parts = dict(x.split("\n", 1) for x in re.split(r"^#### ", block, flags=re.M)[1:])
    out = []
    if set(parts) != set(want):
        out.append(f"README.md Record shape sections: lack {sorted(set(want) - set(parts))}, extra {sorted(set(parts) - set(want))}")
    for h in sorted(set(parts) & set(want)):
        body = parts[h]
        opt, req = {k for k, o in want[h] if o}, {k for k, o in want[h] if not o}
        for k in sorted(opt | req):
            marked, plain = re.search(rf"`{re.escape(k)}`\?", body), re.search(rf"`{re.escape(k)}`(?!\?)", body)
            if k in opt and not marked:
                out.append(f"README.md Record shape {h}: lacks `{k}`?")
            if k in req and not plain:
                out.append(f"README.md Record shape {h}: lacks `{k}`")
            if k in req - opt and marked:
                out.append(f"README.md Record shape {h}: `{k}` is required, not optional")
        out += [f"README.md Record shape {h}: `{k}` is not a key the lint knows"
                for k in re.findall(r"^- `([A-Za-z]+)`", body, re.M) if k not in opt | req]
    return out


def coverage_test():
    """The floor counts food only, the slot's counted courses only, strict plus ask-without; an exception is a
    ratchet. Each case lists the dishes in one slot and the words the slot's vegetarian line must hold (None: no line)."""
    def dish(i, course, slot, base=GOOD):
        d = copy.deepcopy(base)
        _many(_set(["id"], f"cov-{i}"), _set(["course"], course), _set(["format"], "drink" if course == "drink" else "bowl"),
              _set(["slots"], {slot: 1}))(d)
        return "x", d
    x0 = {"slot": "breakfast", "preset": "vegetarian", "floor": 2, "owner": "o", "condition": "c", "why": "w"}
    cfg = dict(COV, floor=3, floorPresets=["vegetarian"], counts=["main", "side", "snack"],
               slotCounts={"afternoon": ["side", "snack", "dessert"]}, exceptions=[])
    asks = copy.deepcopy(GOOD)
    GOOD_EXTRA["adaptable_bacon"](asks)
    cases = [
        ("drinks never count", cfg, [dish(i, "drink", "breakfast") for i in range(3)], "breakfast", "0 food dishes"),
        ("mains count", cfg, [dish(i, "main", "breakfast") for i in range(3)], "breakfast", None),
        ("an ask-without dish counts", cfg, [dish(i, "main", "breakfast", asks) for i in range(3)], "breakfast", None),
        ("desserts do not count at breakfast", cfg, [dish(i, "dessert", "breakfast") for i in range(3)], "breakfast",
         "0 food dishes"),
        ("desserts count in the afternoon", cfg, [dish(i, "dessert", "afternoon") for i in range(3)], "afternoon", None),
        ("below an exception", dict(cfg, exceptions=[x0]), [dish(0, "main", "breakfast")], "breakfast",
         "need 2 (exception floor)"),
        ("at an exception", dict(cfg, exceptions=[x0]), [dish(i, "main", "breakfast") for i in range(2)], "breakfast",
         None),
        ("above an exception", dict(cfg, floor=4, exceptions=[x0]), [dish(i, "main", "breakfast") for i in range(3)],
         "breakfast", "raise it to 3"),
        ("stale exception", dict(cfg, exceptions=[x0]), [dish(i, "main", "breakfast") for i in range(3)], "breakfast",
         "stale exception"),
    ]
    out = []
    for name, c, ds, slot, want in cases:
        lines = []
        coverage(ds, emit=lines.append, cov=c)
        got = [ln for ln in lines if ln.startswith(f"FAIL {slot} x vegetarian")]
        if (want is None and got) or (want is not None and not any(want in ln for ln in got)):
            out.append(f"coverage {name}: got {got}")
    return out


def decided(d):
    """Everything this file works out from a dish that a diner or an approval rests on."""
    errors = []
    check_dish(d, d["cuisines"][0], False, lambda rule, msg: errors.append((rule, msg)), EMPTY_LEDGER)
    return {"errors": errors, "fingerprint": fingerprint(d), "approved": statuses(d, True), "draft": statuses(d, False),
            "presets": {p: (eligible(d, p), ask_without(d, p)) for p in PRESETS}}


def moved_by_art(dishes, decide):
    """Ids of the dishes whose answers change when their art is taken off."""
    return [d["id"] for d in dishes if decide(d) != decide({k: v for k, v in d.items() if k != "art"})]


ART_READERS = {"VOCAB_SHAPES", "KEYS", "OPTIONAL", "NOT_REVIEWED", "check_art", "art_word_errors", "_form", "SAMPLE_ART",
               "BAD", "DISH_SHAPE", "moved_by_art", "named_art", "art_test", "vocab_file_bad"}


def named_art(node):
    return isinstance(node, ast.Constant) and node.value == "art"


def places(source, wanted):
    """The top-level names (or line numbers) of a tool whose code holds a node that wanted accepts."""
    found = set()
    for node in ast.parse(source).body:
        targets = [t.id for t in getattr(node, "targets", []) if isinstance(t, ast.Name)]
        if any(wanted(n) for n in ast.walk(node)):
            found.add(getattr(node, "name", None) or (targets or [f"line {node.lineno}"])[0])
    return found


def tool_sources():
    """(file name, text) of each Python tool in this folder."""
    for name in sorted(n for n in os.listdir(HERE) if n.endswith(".py")):
        with open(os.path.join(HERE, name), encoding="utf-8") as f:
            yield name, f.read()


def parses_json(node):
    return (isinstance(node, ast.ImportFrom) and (node.module or "").split(".")[0] == "json"
            or isinstance(node, ast.Import) and any(a.name.split(".")[0] == "json" and (a.asname or a.name != "json")
                                                    for a in node.names)
            or isinstance(node, ast.Attribute) and node.attr in ("load", "loads", "JSONDecoder")
            and isinstance(node.value, ast.Name) and node.value.id == "json")


JSON_PARSERS = {"dish_check.py": {"parse_json"}, "obvious_check.py": {"run", "self_test"}}


def unreadable(folder):
    """(path, fault) of each JSON file under folder, at any depth, that parse_json refuses."""
    out = []
    for at, _, names in os.walk(folder):
        for name in sorted(n for n in names if n.endswith(".json")):
            try:
                read_json(os.path.join(at, name))
            except ValueError as ex:
                out.append((os.path.relpath(os.path.join(at, name), folder).replace(os.sep, "/"), str(ex)))
    return out


def json_test():
    """No catalogue file repeats a key: every JSON file under Catalogue reads through parse_json, and no tool parses
    JSON another way (JSON_PARSERS: obvious_check.py shares no code with this file on purpose, and this test reads the
    dish files it reads). Each half also finds a planted fault."""
    import tempfile
    out = [f"json: {path}: {fault}" for path, fault in unreadable(CAT)]
    with tempfile.TemporaryDirectory() as tmp:
        os.mkdir(os.path.join(tmp, "dishes"))
        for name, text in (("good.json", '{"a": 1}'), ("dishes/bad.json", '{"a": 1, "a": 2}')):
            with open(os.path.join(tmp, name), "w", encoding="utf-8") as f:
                f.write(text)
        got = unreadable(tmp)
        if got != [("dishes/bad.json", "repeated key 'a'")]:
            out.append(f"json: a planted file with a repeated key gives {got}")
    for text, want in (('{"a": 1, "b": 2}', None), ('[{"a": 1}, {"a": 1}]', None),
                       ('{"a": 1, "b": 2, "a": 1}', "repeated key 'a'"),
                       ('{"x": [{"b": 1, "a": 1, "b": 2, "a": 2}]}', "repeated key 'a', 'b'")):
        try:
            parse_json(text)
            got = None
        except ValueError as ex:
            got = str(ex)
        if got != want:
            out.append(f"json: {text} gives {got}, want {want}")
    for name, source in tool_sources():
        found = places(source, parses_json)
        if found != JSON_PARSERS.get(name, set()):
            out.append(f"json: {name} parses JSON in {sorted(found)}; use parse_json or read_json")
    for source in ("def f(p):\n    return json.load(p)", "def f(p):\n    from json.decoder import JSONDecoder",
                   "def f(p):\n    import json as j\n    return j.load(p)"):
        if places(source, parses_json) != {"f"}:
            out.append(f"json: planted {source!r} is not found")
    return out


def art_test():
    """No approval and no diet answer rests on a dish's art: the real dishes give the same answers with it taken off,
    and only the names in ART_READERS mention it in the tools. Each half also finds a planted fault."""
    out, drawn = [], []
    for path in dish_files([DISHES]):
        drawn += [d for d in read_json(path)["dishes"] if "art" in d]
    if not drawn:
        out.append("art: no dish holds art, so the check proves nothing")
    moved = moved_by_art(drawn, decided)
    if moved:
        out.append(f"art: changes the answers for {moved}")

    def planted(d):
        return statuses(dict(d, mayContain=CLASSES) if "art" in d else d, True)
    if moved_by_art(drawn, planted) != [d["id"] for d in drawn]:
        out.append("art: a planted read of art in the statuses is not found")
    meats, cheese = ["steak", "hot_dog"], ["mozzarella"]
    for held, want in ((["steak", "mozzarella"], []), (["hot_dog", "mozzarella"], []), (meats, [cheese]),
                       (cheese, [meats]), ([], [meats, cheese])):
        got = not_brought([meats, cheese], held)
        if got != want:
            out.append(f"art: a dish with {held} lacks {got}, want {want}")
    for name, source in tool_sources():
        extra = places(source, named_art) - (ART_READERS if name == os.path.basename(__file__) else set())
        if extra:
            out.append(f"art: {name} reads it in {sorted(extra)}")
    for source, want in (("def statuses(d):\n    return d.get('art')", {"statuses"}), ("X = {'art'}", {"X"}),
                         ("print(D['art'])", {"line 1"}), ("def part(d):\n    return d['cart']", set())):
        got = places(source, named_art)
        if got != want:
            out.append(f"art: planted {source!r} gives {got}")
    return out


def self_test():
    import tempfile
    failures = json_test()
    if failures:
        print("\n".join(failures + ["nothing else checked until these are fixed"]))
        return 1

    def run_lines(d):
        with tempfile.TemporaryDirectory() as tmp:
            p = os.path.join(tmp, "american.json")
            with open(p, "w", encoding="utf-8") as f:
                json.dump({"cuisine": "american", "dishes": [d]}, f)
            lines = []
            run([p], ship=False, emit=lines.append, allocation=None, reviews=None)
            return lines

    def run_one(d):
        return [ln.split(": ")[2] for ln in run_lines(d)]
    # catalogue text is NFC with no leading U+FEFF, in values and in keys
    d = copy.deepcopy(GOOD)
    d["name"] = "\ufeff" + d["name"]
    d["cafe\u0301"] = 1
    got = [ln.split(": ", 2)[2] for ln in run_lines(d) if ": text: " in ln]
    if got != ["text: dishes[0].name: starts with U+FEFF", "text: dishes[0].cafe\u0301 (key): is not NFC"]:
        failures.append(f"text faults: {got}")
    got = text_faults({"caf\u00e9": ["caf\u00e9", "\u212b"]})  # U+212B ANGSTROM SIGN is NFC U+00C5
    if got != [("caf\u00e9[1]", "is not NFC")]:
        failures.append(f"text faults on NFC text or U+212B: {got}")
    rules = run_one(copy.deepcopy(GOOD))
    if rules:
        failures.append(f"GOOD fails: {rules}")
    extras = {}
    for i, f in GOOD_EXTRA.items():
        d = copy.deepcopy(GOOD)
        f(d)
        d["claims"] = [p for p in PRESETS if eligible(d, p)]  # claims must list exactly the presets the dish passes
        extras[i] = d
        r = run_one(d)
        if r:
            failures.append(f"GOOD_EXTRA[{i}] fails: {r}")
    for i, want in GOOD_EXTRA_DIETS.items():
        for p, w in want.items():
            if eligible(extras[i], p) != w:
                failures.append(f"GOOD_EXTRA[{i}] {p}: expected {w}")
    # every equipment rule leaves a dish named by one of its exceptions alone (a seafood pancake is not on the griddle);
    # other rules may still fire on the name
    for q in EQUIPMENT:
        for x in q.get("exceptions", []):
            if f"equipment:{q['id']}" in run_one(dict(GOOD, name=f"{x.capitalize()} test bowl")):
                failures.append(f"equipment rule {q['id']}: the exception {x!r} still fires the rule")
    # every hidden rule with exceptions matches a dish named by its first keyword and leaves one named by any of its
    # exceptions alone (waffle fries are not waffles); the dish meets the rule's other match fields
    for r in RULES:
        m = r["match"]
        if not m.get("exceptions"):
            continue
        d = {"course": m.get("courses", [None])[0], "format": m.get("formats", [None])[0]}
        for name, want in [(m["nameKeywords"][0], True)] + [(x, False) for x in m["exceptions"]]:
            if rule_matches(m, d, [f"{name.capitalize()} test bowl"], m.get("ingredientsAny", []),
                            m.get("cuisines", [])) != want:
                failures.append(f"rule {r['id']}: a dish named {name!r} {'does not match' if want else 'still matches'}")
    for i, want in GOOD_EXTRA_ASKS.items():
        for p, w in want.items():
            a = ask_without(extras[i], p)
            if (a and a["remove"]) != w:
                failures.append(f"GOOD_EXTRA[{i}] ask_without {p}: expected {w}, got {a}")

    def enum_case(want, fe=lambda e: None, fs=lambda s: None, fw=lambda f: None):
        e, syn = copy.deepcopy(E), copy.deepcopy(VOCAB["synonyms.json"])
        fe(e)
        fs(syn["synonyms"])
        fw(syn)
        got = enum_errors(e, syn)
        if not any(want in g for g in got):
            failures.append(f"enum fixture {want!r}: got {got}")
    enum_case("class fish: sentenceLabel", lambda e: e["allergenClasses"][CLASSES.index("fish")].update(sentenceLabel=" "))
    enum_case("class fish: sentenceLabel", lambda e: e["allergenClasses"][CLASSES.index("fish")].update(sentenceLabel="Fish"))
    enum_case("tier must be A or B", lambda e: e["cuisines"][0].update(tier="a"))
    enum_case("unknown family seafood", lambda e: e["cuisines"][0].update(family="seafood"))
    enum_case("customDisclosure", lambda e: e.update(customDisclosure="Custom items are matched by name."))
    enum_case("classImplies meat: implies itself", lambda e: e["classImplies"].update(animal_product=["meat"]))
    enum_case("restriction kosher: must exclude nonkosher_meat",
              lambda e: next(p for p in e["restrictions"] if p["id"] == "kosher")["excludes"].remove("nonkosher_meat"))
    enum_case("restriction halal: must exclude other_animal",
              lambda e: next(p for p in e["restrictions"] if p["id"] == "halal")["excludes"].remove("other_animal"))
    enum_case("synonym 'pescatarian': must map to other_animal",
              fs=lambda syn: [s["classes"].remove("other_animal") for s in syn if s["term"] == "pescatarian"])
    enum_case("synonym 'nuts': must map to tree_nut",
              fs=lambda syn: [s.update(classes=["peanut"]) for s in syn if s["term"] == "nuts"])
    enum_case("synonym 'finings': must map to animal_fining",
              fs=lambda syn: [s.update(classes=[]) for s in syn if s["term"] == "finings"])
    enum_case("synonym 'animal products': must map to exactly animal_product",
              fs=lambda syn: [s["classes"].append("animal_fining") for s in syn if s["term"] == "animal products"])
    enum_case("synonym 'nuts': unknown class meet", fs=lambda syn: [s["classes"].append("meet") for s in syn if s["term"] == "nuts"])
    enum_case("synonym 'coriander': unknown ingredient cilantroo",
              fs=lambda syn: [s.update(ingredients=["cilantroo"]) for s in syn if s["term"] == "coriander"])
    enum_case("synonym 'nuts': unknown preset veganish", fs=lambda syn: [s.update(preset="veganish") for s in syn if s["term"] == "nuts"])
    enum_case("synonym 'zz': names no class, ingredient or preset",
              fs=lambda syn: syn.append({"term": "zz", "ingredients": [], "classes": []}))
    enum_case("synonym 'zz': names no class, ingredient or preset",
              fs=lambda syn: syn.append({"term": "zz", "ingredients": [], "classes": [], "preset": None}))
    null_preset = copy.deepcopy(VOCAB["synonyms.json"])
    null_preset["synonyms"].append({"term": "zz", "ingredients": [], "classes": [], "preset": None})
    if any("unknown preset" in g for g in enum_errors(copy.deepcopy(E), null_preset)):
        failures.append("enum fixture: a synonym with \"preset\": null was read as naming a preset")
    for term, want in (("Peanut", "store the term folded, 'peanut'"), ("jalapeño", "store the term folded, 'jalapeno'"),
                       ("weißwurst", "store the term folded, 'weisswurst'"), ("tree  nut", "store the term folded"),
                       ("x", "under 2 characters"), ("nuts", "listed twice")):
        enum_case(f"synonym {term!r}: {want}", fs=lambda syn, t=term: syn.append(dict(syn[0], term=t)))
    # The (typed, folded) cases every implementation of the custom-entry fold tests against.
    fold_file = os.path.join(CAT, "..", "Tests", "Fixtures", "entry-fold-cases.json")
    fold_cases = [(c["typed"], c["folded"]) for c in read_json(fold_file)["cases"]]
    if len(fold_cases) <= 20:  # the floor EntryFoldTests holds, so a cut file fails
        failures.append(f"entry-fold-cases.json: {len(fold_cases)} cases, want more than 20")
    for raw, want in fold_cases:
        if entry_fold(raw) != want:
            failures.append(f"entry_fold({raw!r}): {entry_fold(raw)!r}, want {want!r}")

    def wrap(side, f):
        return lambda syn: f(syn["wrappers"][side])
    for want, fw in (
            ("wrappers prefixes: sort the list", wrap("prefixes", lambda ws: ws.reverse())),
            ("wrappers suffixes: a wrapper is listed twice", wrap("suffixes", lambda ws: ws.insert(0, ws[0]))),
            ("wrapper '-no': store it folded", wrap("prefixes", lambda ws: ws.insert(0, "-no"))),
            ("wrapper 'no-': store it folded", wrap("prefixes", lambda ws: ws.append("no-"))),
            ("wrapper '--free': store it folded", wrap("suffixes", lambda ws: ws.insert(0, "--free"))),
            ("wrapper 'free-': store it folded", wrap("suffixes", lambda ws: ws.append("free-"))),
            ("wrapper 'Avoid': store it folded", wrap("prefixes", lambda ws: ws.append("Avoid"))),
            ("wrapper '-x': under 2 characters", wrap("suffixes", lambda ws: ws.insert(0, "-x"))),
            ("wrapper 'peanut': equals a synonym term or class id", wrap("suffixes", lambda ws: ws.append("peanut"))),
            ("wrapper 'tree_nut': equals a synonym term or class id", wrap("suffixes", lambda ws: ws.append("tree_nut"))),
            ("wrappers prefixes: 'no' overlaps 'no more'", wrap("prefixes", lambda ws: ws.append("no more"))),
            ("wrappers suffixes: 'allergy' overlaps 'food allergy'", wrap("suffixes", lambda ws: ws.append("food allergy"))),
            ("wrappers suffixes: '-free' overlaps 'gluten-free'", wrap("suffixes", lambda ws: ws.append("gluten-free"))),
            ("separators: sort the list by code point", lambda syn: syn["separators"].reverse()),
            ("separators: a separator is listed twice", lambda syn: syn["separators"].append(";")),
            ("separator ' And ': one ASCII punctuation", lambda syn: syn["separators"].insert(0, " And ")),
            ("separator 'and': one ASCII punctuation", lambda syn: syn["separators"].append("and")),
            ("separator '\u2013': one ASCII punctuation", lambda syn: syn["separators"].append("\u2013")),
            ("separator '+': one ASCII punctuation", lambda syn: syn["separators"].insert(0, "+")),
            ("separator '-': occurs inside 'jell-o'", lambda syn: syn["separators"].insert(4, "-")),
            ("separator '-': occurs inside '-free'", lambda syn: syn["separators"].insert(4, "-"))):
        enum_case(want, fw=fw)
    # a separator word carries exactly one space at each end: no other whitespace, none doubled
    for sep in (" and\u00a0", " and  ", "\tand ", "\u3000and "):
        enum_case(f"separator {sep!r}: one ASCII punctuation", fw=lambda syn, sep=sep: syn["separators"].insert(0, sep))
    enum_case("synonym 'and': equals a bare wrapper or separator word",
              fs=lambda syn: syn.append(dict(syn[0], term="and")))
    enum_case("synonym 'free': equals a bare wrapper or separator word",
              fs=lambda syn: syn.append(dict(syn[0], term="free")))
    enum_case("synonym 'tree nut': add its hyphen form 'tree-nut'",
              fs=lambda syn: syn.remove(next(s for s in syn if s["term"] == "tree-nut")))
    enum_case("synonym 'tree-nut': maps differently from 'tree nut'",
              fs=lambda syn: [s.update(classes=["peanut"]) for s in syn if s["term"] == "tree-nut"])
    enum_case("synonym 'egg allergy': peels to 'egg' but maps differently",
              fs=lambda syn: [s["classes"].append("dairy") for s in syn if s["term"] == "egg allergy"])
    for want, f in (("unknown protein 'veal'", lambda c: c["baseWords"].update(veal=["veal"])),
                    ("store 'Pork' as 'pork'", lambda c: c["baseWords"]["pork"].append("Pork")),
                    ("'pork' is under beef and pork", lambda c: c["baseWords"]["beef"].append("pork")),
                    ("listed twice", lambda c: c["rules"].append(c["rules"][0])),
                    ("offers must list meat", lambda c: c["rules"][0]["offers"].append("tofu")),
                    ("offers must list meat", lambda c: c["rules"][0].update(offers=[])),
                    ("unknown cuisine", lambda c: c["rules"][0]["match"].update(cuisines=["thai food"])),
                    ("store 'Pad Thai' as 'pad thai'", lambda c: c["rules"][0]["match"]["nameKeywords"].append("Pad Thai")),
                    ("is a form of", lambda c: c["rules"][0]["match"]["nameKeywords"].append(
                        c["rules"][0]["match"]["nameKeywords"][0] + "s"))):
        c = copy.deepcopy(COUNTER)
        f(c)
        if not any(want in g for g in counter_errors(c)):
            failures.append(f"counterChoice fixture {want!r}: got {counter_errors(c)}")
    if counter_errors(COUNTER):
        failures.append(f"counterChoice fails: {counter_errors(COUNTER)}")
    house = {"id": "chinese_house_stock", "replaces": "asian_chicken_stock", "cuisines": ["chinese"]}
    for want, xs in (("two known ingredient ids", [dict(house, id="unicorn_stock")]),
                     ("two known ingredient ids", [dict(house, id="asian_chicken_stock")]),
                     ("known cuisine ids", [dict(house, cuisines=[])]),
                     ("which chinese_house_stock carries",
                      [dict(house, id="asian_chicken_stock", replaces="chinese_house_stock")]),
                     ("asian_chicken_stock is replaced twice in chinese", [house, dict(house, id="chicken_stock")])):
        if not any(want in g for g in cuisine_id_errors(xs)):
            failures.append(f"cuisineIds fixture {want!r}: got {cuisine_id_errors(xs)}")
    # one id may have a different replacement in each cuisine
    apart = [{"id": "pork_bone_broth", "replaces": "pork_stock", "cuisines": ["japanese"]},
             {"id": "vietnamese_pork_stock", "replaces": "pork_stock", "cuisines": ["vietnamese"]}]
    if cuisine_id_errors(apart):
        failures.append(f"cuisineIds: replacements in different cuisines must pass: got {cuisine_id_errors(apart)}")
    # coleslaw's record has dairy only in mayContain: a dish that always adds buttermilk must fail, though the union matches
    for want, d in (("classes with dairy", dict(GOOD, id="coleslaw", ingredients=["cabbage", "mayonnaise", "buttermilk"],
                                                sometimes=[], equipment=[])),
                    ("without names pita", dict(GOOD, id="hummus")),
                    ("equipment lacks bakery_case", dict(GOOD, id="festival", equipment=["bakery_case"]))):
        if not any(want in g for g in twin_errors(d)):
            failures.append(f"twin fixture {want!r}: got {twin_errors(d)}")
    pita_ex = {"record": "pita", "classes": ["soy"], "dishes": ["fattoush"], "owner": "catalogue", "condition": "c",
               "why": "w"}
    for want, xs in (("not a known ingredient id", [dict(pita_ex, record="unicorn_bread")]),
                     ("classes pita carries", [dict(pita_ex, classes=["pork"])]),
                     ("without repeats", [dict(pita_ex, dishes=["fattoush", "fattoush"])]),
                     ("fattoush is not a dish", [pita_ex]),
                     ("needs an owner", [dict(pita_ex, condition=" ")]),
                     ("two entries", [pita_ex, dict(pita_ex, dishes=["tabbouleh"])])):
        got = accounting_exception_errors(xs, {GOOD["id"]})
        if not any(want in g for g in got):
            failures.append(f"accountingExceptions fixture {want!r}: got {got}")
    got = accounting_exception_errors([pita_ex], {"fattoush"})
    if got:
        failures.append(f"accountingExceptions: a good entry fails: {got}")
    if not twin_dish_errors({"x": {"dish": {"id": "no-such-dish"}}}, {GOOD["id"]}):
        failures.append("twin: a dish field naming no dish is not reported")
    spec_line = "Classes (2, from `enums.json` → `allergenClasses`): `gluten, dairy`. Rest."
    for want, text, cs in (("says 2 classes; enums.json has 3", spec_line, ["gluten", "dairy", "egg"]),
                           ("class list must be dairy, gluten", spec_line, ["dairy", "gluten"]),
                           ("no line", "Classes: gluten", ["gluten"])):
        if not any(want in g for g in spec_class_errors(text, cs)):
            failures.append(f"spec class fixture {want!r}: got {spec_class_errors(text, cs)}")
    if spec_class_errors(spec_line, ["gluten", "dairy"]):
        failures.append(f"spec class fixture: a matching line fails: {spec_class_errors(spec_line, ['gluten', 'dairy'])}")
    for want, xs in (("store 'Shrimp' as 'shrimp'", [{"word": "Shrimp", "require": [["shellfish"]]}]),
                     ("'butter beans' is a form of 'butter bean'",
                      [{"word": "butter", "require": [["dairy"]], "exceptions": ["butter bean", "butter beans"]}]),
                     ("exception 'peanut sauce' holds none", [{"word": "butter", "require": [], "exceptions": ["peanut sauce"]}]),
                     ("sentinel 'lard': listed twice", [{"word": "lard", "require": []}] * 2),
                     ("empty entry", [{"word": "", "require": []}])):
        if not any(want in g for g in sentinel_errors(xs)):
            failures.append(f"sentinels fixture {want!r}: got {sentinel_errors(xs)}")
    for want, xs in (("write it as 'spanish omelet'", [{"name": "Spanish omelet", "means": "m"}]),
                     ("listed twice", [{"name": "callaloo", "means": "m"}] * 2)):
        if not any(want in g for g in other_dish_name_errors(xs)):
            failures.append(f"otherDishNames fixture {want!r}: got {other_dish_name_errors(xs)}")
    for want, xs in (("spelled already", ["Thai"]), ("spelled already", ["Hue", "hue"]), ("single spaces", ["New  York"]),
                     ("single spaces", ["Hue,"]), ("only to keep a cuisine word", ["tom yum"])):
        if not any(want in g for g in term_spelling_errors({**E, "termSpellings": [{"text": x} for x in xs]})):
            failures.append(f"termSpellings fixture {want!r} {xs}: not reported")
    # a vegetable record under a counter-choice name says so in the search term too
    d = copy.deepcopy(GOOD)
    d["name"] = "Vegetable nachos test bowl"
    if not any("search.term must say" in ln for ln in run_lines(d)):
        failures.append("counter-choice: a vegetable record's search term is not checked")
    for ings, rules, equipment, want, *ing_rules in VOCAB_BAD:
        got = vocab_errors(ings, rules, equipment, *ing_rules)
        if not any(want in g for g in got):
            failures.append(f"vocabulary fixture {want!r}: got {got}")
    # the claims error names each status, pairs included
    d = copy.deepcopy(GOOD)
    d["ingredients"] = ["chicken", "brown_rice", "cheddar"]
    d["proteins"] = ["chicken"]
    lines = run_lines(d)
    if not any("claims kosher but the dish has poultry+dairy (contains+contains)" in ln for ln in lines):
        failures.append(f"claims message lacks pair statuses: {lines}")
    for want, f in BAD:
        d = copy.deepcopy(GOOD)
        f(d)
        r = run_one(d)
        if want not in r:
            failures.append(f"BAD {want}: got {r}")
    # a class two adaptable entries bring between them is contains, not adaptable (docs/engine-spec.md status order),
    # in lint too: a name that says fish sauce is answered by fish two entries bring, not by fish one entry brings
    for removes, want in ((["salmon", "anchovy"], False), (["salmon"], True)):
        d = copy.deepcopy(GOOD)
        d["name"] = "Fish sauce test bowl"
        d["ingredients"] = GOOD["ingredients"] + removes
        d["adaptable"] = [{"remove": [i], "ask": "leave_off", "note": "x"} for i in removes]
        if ("composite" in run_one(d)) != want:
            failures.append(f"adaptable entries {removes}: composite {'missing' if want else 'raised'}; fish from "
                            "two entries is contains, from one entry adaptable")
    # obvious-flesh holds even when a preset stops excluding the flesh it names
    keep = PRESETS["vegetarian"]["excludes"]
    PRESETS["vegetarian"]["excludes"] = [c for c in keep if c != "poultry"]
    try:
        d = copy.deepcopy(GOOD)
        d["ingredients"].append("chicken")
        d["claims"] = [c for c in GOOD["claims"] if c not in ("vegetarian", "kosher")]
        if "obvious-flesh" not in run_one(d):
            failures.append("obvious-flesh: a preset change let a chicken dish pass vegetarian")
    finally:
        PRESETS["vegetarian"]["excludes"] = keep
    # a declared miss silences name-term for its dish, and a declaration no name needs fails
    NAME_TERM_EX[(GOOD["id"], "peanut")] = {"term": "peanut"}
    try:
        d = copy.deepcopy(GOOD)
        d["aliases"] = ["peanut bowl"]
        if "name-term" in run_one(d) or "name-term-exception" not in run_one(copy.deepcopy(GOOD)):
            failures.append("nameTermExceptions: a declared miss still fails, or an unused one passes")
    finally:
        del NAME_TERM_EX[(GOOD["id"], "peanut")]
    # lint_dish gives the dish path's errors for every fixture that keeps every field (lint_dish fills a missing one),
    # less review (lint_dish always checks a draft) and the file's-cuisine check (it takes the row's first cuisine as
    # the file's); a diet-only row needs nothing else
    for want, f in [("good", lambda d: None)] + BAD:
        d = copy.deepcopy(GOOD)
        f(d)
        if not isinstance(d, dict) or set(GOOD) - set(d):
            continue
        got = sorted(r for r, _ in lint_dish(d))
        exp = sorted(r for r, m in (ln.split(": ", 3)[2:] for ln in run_lines(d))
                     if r != "review" and "be the file's cuisine" not in m)
        if got != exp:
            failures.append(f"lint_dish {want}: got {got}, dish path {exp}")
    diet = {k: GOOD[k] for k in ("ingredients", "mayContain", "crossContact", "adaptable", "absentChecked")}
    if lint_dish(diet) or lint_dish(dict(diet, claims=GOOD["claims"])):
        failures.append(f"lint_dish on a diet-only row: {lint_dish(diet)}")
    if [r for r, _ in lint_dish(dict(diet, claims=["vegan"]))] != ["claims", "claims-unclaimed"]:
        failures.append("lint_dish does not check given claims")
    # a removable ingredient's class may also be shared equipment: the status stays adaptable; vegetarian asks for
    # it without (and passes it as crossContact after the removal)
    d = dict(diet, ingredients=["brown_rice", "black_bean", "bacon"], crossContact=["pork", "meat", "animal_product"],
             adaptable=[{"remove": ["bacon"], "ask": "leave_off", "note": "hold the bacon"}])
    st = statuses(d, True)
    if (lint_dish(d) or st["pork"] != "adaptable"
            or (ask_without(d, "vegetarian") or {}).get("remove") != ["bacon"]):
        failures.append(f"removable class in crossContact: {lint_dish(d)}")
    rows = json.dumps([dict(diet, row="ok"), dict(diet, row="bad", ingredients=["unicorn_x"])])
    for text, code, line in ((rows, 1, "bad: ingredient-unknown: "), ("[1]", 2, "-: file: "), ("{", 2, "-: file: "),
                             ('{"id": "a", "id": "b"}', 2, "-: file: cannot read: repeated key 'id'")):
        lines = []
        if lint_main(text, lines.append) != code or not lines or not lines[0].startswith(line):
            failures.append(f"--lint-dish {text[:20]!r}: {lines}")
    # the README rule-id list matches the ids the source emits
    failures += rule_id_test()
    failures += runtime_files_test()
    shape = readme_block("record-shape")
    failures += record_shape_errors(shape)
    for want, old, new in (("lacks `alcoholic`?", "- `alcoholic`? Bool", "- Alcoholic? Bool"),
                           ("lacks `seasons`?", "- `seasons`? {", "- `seasons` {"),
                           ("`coverage` is not a key the lint knows", "- `version` Int.\n- `courses`",
                            "- `version` Int.\n- `coverage` {}.\n- `courses`"),
                           ("lack ['`synonyms.json`']", "#### `synonyms.json`", "#### synonyms"),
                           ("`mayContain` is required, not optional", "- `mayContain` [Class].", "- `mayContain`? [Class]."),
                           ("Dish: lacks `fallback`", "`fallback` String}", "`fall` String}")):
        got = record_shape_errors(shape.replace(old, new)) if shape and shape.count(old) == 1 else None
        if got is None:
            failures.append(f"Record shape fixture {want!r}: {old!r} is not in the section once")
        elif not any(want in m for m in got):
            failures.append(f"Record shape fixture {want!r}: got {got}")
    # one error per cause: an item a per-item rule reports is not also reported by adaptable-pass or adaptable-no-effect
    d = copy.deepcopy(GOOD)
    d["ingredients"] = ["brown_rice", "black_bean", "bourbon"]
    d["adaptable"] = [{"remove": ["bourbon"], "ask": "leave_off", "note": "no bourbon"}]
    got = [r for r in run_one(d) if r.startswith("adaptable")]
    if got != ["adaptable-diet-only"]:
        failures.append(f"one error per adaptable cause: got {got}")
    failures += review_test()
    # a bad vocabulary reports and exits 1 on the plain dish path; it never crashes
    for want, edit in vocab_file_bad():
        rc, text = run_with_vocab(edit)
        if rc != 1 or "Traceback" in text or "vocabulary: " + want not in text:
            failures.append(f"bad vocabulary {want!r}: exit {rc}, output {text[-400:]!r}")
    # the shape check covers every place in every vocabulary file: junk anywhere, or a required key gone, is a fault
    for name, shape in VOCAB_SHAPES.items():
        data = copy.deepcopy(VOCAB[name])
        for path, required in list(shape_locations(data, shape)):
            parent = functools.reduce(lambda x, k: x[k], path[:-1], data)
            old = parent[path[-1]]
            parent[path[-1]] = JUNK
            edits = [("junk", shape_faults(data, shape))]
            parent[path[-1]] = old
            if required:
                del parent[path[-1]]
                edits.append(("no key", shape_faults(data, shape)))
                parent[path[-1]] = old  # key order moves; shape_locations already listed every path
            for what, got in edits:
                if not got:
                    failures.append(f"shape: {name} {'/'.join(map(str, path))} with {what} passes")
        if shape_faults(data, shape):
            failures.append(f"shape: {name} changed by the shape self-test")
    # the hidden-rule message offers only fields valid for each open id: never mayContain for a NAMED_ONLY class
    d = copy.deepcopy(GOOD)
    d["name"] = "Veggie fries bowl"
    lines = [ln for ln in run_lines(d) if "hidden:fries_tallow" in ln]
    if not lines or "beef_tallow: sometimes or absentChecked;" not in lines[0] or "mayContain" in lines[0]:
        failures.append(f"hidden-rule message for a named class: {lines}")
    if account_hint("butter") != "sometimes or absentChecked or mayContain animal_product, dairy":
        failures.append(f"hidden-rule hint for butter: {account_hint('butter')!r}")
    if account_hint("butter", absent_ok=False) != "sometimes or mayContain animal_product, dairy":
        failures.append(f"noAbsentCheck hint for butter: {account_hint('butter', absent_ok=False)!r}")
    # the hint names only the classes the dish does not cover: chicken covers the stock's poultry, cheddar its dairy
    d = copy.deepcopy(GOOD)
    [f for w, f in BAD if w == "hidden:avgolemono"][0](d)
    lines = [ln for ln in run_lines(d) if "hidden:avgolemono" in ln]
    if not lines or "chicken_stock: sometimes or absentChecked or mayContain gluten, soy;" not in lines[0]:
        failures.append(f"hidden-rule hint names covered classes: {lines}")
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
        run([tmp], ship=True, emit=lines.append, allocation=None, reviews=None)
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
        run([tmp], emit=lines.append, allocation=alloc, reviews=None)
        if not any(": allocation: listed under" in ln for ln in lines):
            failures.append("allocation duplicate not caught")
        if not any(": allocation: 'veggie-test-bowl' is not in" in ln for ln in lines):
            failures.append("allocation not enforced")
        not_a_list = os.path.join(tmp, "alloc", "not-a-list.json")
        with open(not_a_list, "w", encoding="utf-8") as f:
            json.dump({"cuisines": {"american": "x"}}, f)
        lines = []
        run([tmp], emit=lines.append, allocation=not_a_list, reviews=None)
        if not any(": allocation: 'american' must be a list" in ln for ln in lines):
            failures.append("allocation cuisine that is not a list not caught")
        with open(os.path.join(tmp, "american.missing.json"), "w", encoding="utf-8") as f:
            json.dump({"cuisine": "american", "missing": [
                {"id": "cheddar", "name": "Cheddar", "classes": ["dairy"], "note": "x", "neededBy": ["veggie-test-bowl"]},
                {"id": "BadId", "name": "x", "classes": ["dairy"], "note": "x", "neededBy": []}]}, f)
        lines = []
        run([tmp], emit=lines.append, allocation=alloc, reviews=None)
        got = [ln for ln in lines if ": missing: " in ln]
        if len(got) != 3:  # exists, not snake_case, neededBy not in allocation
            failures.append(f"missing-ingredient file: got {got}")
        with open(os.path.join(tmp, "american.json"), "w", encoding="utf-8") as f:
            f.write('{"dishes": []}')
        lines = []
        run([os.path.join(tmp, "american.json")], emit=lines.append, allocation=None, reviews=None)
        if "file" not in [ln.split(": ")[2] for ln in lines]:
            failures.append("file shape not enforced")
    # coverage runs on a tiny set and reports failures
    lines = []
    if coverage([("x", copy.deepcopy(GOOD))], emit=lines.append) == 0:
        failures.append("coverage passed on one dish")
    failures += coverage_test()
    failures += art_test()
    print("\n".join(failures) if failures else f"self-test: PASS ({len(BAD)} bad fixtures, {len(GOOD_EXTRA) + 1} good)")
    return 1 if failures else 0


def main(argv):
    al = load_allocation(ALLOCATION)  # None: run's check_allocation reports it
    planned = {x.get("id") for v in al["cuisines"].values() for x in v} if al else None
    bad = (enum_errors(E, VOCAB["synonyms.json"]) + coverage_vocab_errors(COV, E)
           + vocab_errors(INGS, RULES, EQUIPMENT, ING_RULES)
           + question_errors(VOCAB["questions.json"]) + counter_errors(COUNTER) + cuisine_id_errors(CUISINE_IDS)
           + accounting_exception_errors(VOCAB["hidden-ingredients.json"]["accountingExceptions"], planned)
           + other_dish_name_errors(OTHER_DISH_LIST) + sentinel_errors(SENTINELS)
           + name_term_exception_errors(VOCAB["sentinels.json"]["nameTermExceptions"], planned))
    if "--no-spec" not in argv:
        if not os.path.exists(SPEC):
            bad.append(f"engine-spec.md: not found at {os.path.normpath(SPEC)}; pass --no-spec only for a copied catalogue")
        else:
            with open(SPEC, encoding="utf-8") as f:
                bad += spec_class_errors(f.read(), CLASSES)
    if al:
        bad += [f"twin: {m}" for m in twin_dish_errors(INGS, planned)]
    if bad:
        for m in bad:
            print(f"vocabulary: {m}")
        print(f"{len(bad)} vocabulary errors; nothing else checked until they are fixed")
        return 1
    if "--self-test" in argv:
        return self_test()
    if "--lint-dish" in argv:
        return lint_main(sys.stdin.read())
    if "--approve" in argv:
        i = argv.index("--approve")
        if i + 1 == len(argv):
            print(__doc__)
            return 2
        return approve(argv[i + 1])
    if "--demote-stale" in argv:
        return demote_stale()
    ship = "--ship" in argv
    cov = "--coverage" in argv
    gated = "--gate" in argv
    paths = [a for a in argv if not a.startswith("--")]
    if not paths:
        print(__doc__)
        return 2
    n, dishes = run(paths, ship)
    fails = 0
    if (cov or gated) and n:
        print("coverage: skipped until the errors above are fixed")
    elif gated:
        fails = gate(dishes)
    elif cov:
        fails = coverage(dishes)
    print(f"{len(dishes)} dishes, {n} errors")
    return 1 if n or fails else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
