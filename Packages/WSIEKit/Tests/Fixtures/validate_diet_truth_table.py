"""Check the shape of diet-truth-table.json, its ids, and its fixtures against the catalogue.

Usage:
    python -I -B validate_diet_truth_table.py TABLE ENUMS INGREDIENTS SYNONYMS

TABLE is diet-truth-table.json; ENUMS, INGREDIENTS and SYNONYMS are the
catalogue's shipped enums.json, ingredients.json and synonyms.json. The rule
ids a row may name come from the rule-id list in the README.md beside ENUMS.
The script checks shape and vocabulary only; recompute_diet_truth_table.py
checks the expected results and lint_diet_truth_table.py the lint rules.

ingredientsFixture and synonymsFixture must equal the shipped records. Each
difference is an error unless deliberateDifferences lists the id or term with
a reason; a listed entry that equals the shipped record is an error too.
wrappersFixture and separatorsFixture must equal the shipped synonyms.json
wrappers and separators, with no listed differences. Entry-check rows (an
entry, no dish) are derived again here from the custom-entry steps, as the
app's checkEntry must answer them.

The script never raises: a missing file, broken JSON or a malformed row or
entry prints as ERROR and the run exits 1.
"""

import json
import os
import re
import sys
import unicodedata
from collections import Counter
from itertools import groupby

# This script imports nothing from recompute_diet_truth_table.py, and that
# script imports nothing from this one: each carries its own reading of the
# custom-entry steps, so one misreading cannot agree with itself in both.
# test_diet_truth_table_scripts.py fails if either imports the other.

STATUSES = {"contains", "mayContain", "adaptable", "crossContact", "absent", "unknown"}
TOP_KEYS = {"version": int, "derivedFrom": dict, "statusValues": list, "dishDefaults": dict,
            "sessionDefaults": dict, "texts": dict, "textsFromVocabulary": dict,
            "specSections": dict, "readings": list, "synonymsFixture": dict,
            "wrappersFixture": dict, "separatorsFixture": list, "ingredientsFixture": dict, "deliberateDifferences": dict, "rows": list,
            "decisions": list, "openQuestions": list}
STR, STRS, BOOL, DICT, LIST = "a string", "a list of strings", "a boolean", "an object", "a list"
ROW_KEYS = {"id": STR, "area": STR, "spec": STRS, "about": STR, "dish": DICT, "session": DICT,
            "expect": DICT, "assumes": STRS, "lintInvalid": STRS, "openQuestion": STR,
            "unknownIdOnPurpose": STRS, "entry": STR}
CASE_KEYS = {"dish": DICT, "session": DICT, "unknownIdOnPurpose": STRS}
ROW_REQUIRED = {"id", "area", "spec", "about", "dish", "expect"}
# An entry-check row (spec custom entries step 7) has an entry instead of a dish.
ENTRY_ROW_KEYS = {"id", "area", "spec", "about", "entry", "expect", "assumes"}
ENTRY_ROW_REQUIRED = ENTRY_ROW_KEYS - {"assumes"}
# Its expect is {"parts": [...]}, one item per part, each one of these shapes.
ENTRY_EXPECT = {"recognised": {"part", "entryCheck", "term"},
                "notRecognised": {"part", "entryCheck", "notice"},
                "rejected": {"part", "entryCheck"}}
WRAPPER_LISTS = ("prefixes", "suffixes")
DISH_KEYS = {"name": STR, "aliases": STRS, "cuisines": STRS, "course": STR, "format": STR,
             "alcoholic": BOOL, "ingredients": STRS, "sometimes": STRS, "mayContain": STRS,
             "crossContact": STRS, "crossContactChecked": DICT, "absentChecked": STRS,
             "adaptable": LIST, "review": DICT, "claims": STRS}
ADAPTABLE_KEYS = {"remove": STRS, "ask": STR, "note": STR, "sources": STRS}
DEFAULT_DISH_KEYS = {"name", "aliases", "cuisines", "ingredients", "sometimes", "mayContain",
                     "crossContact", "adaptable", "review"}
REVIEW_KEYS = {"status", "commit", "fingerprint", "allergenReview", "panel"}
SESSION_KEYS = {"presets": STRS, "custom": STRS}
FILTER_EXPECT_KEYS = {"passes", "failedBy", "statuses", "otherClasses", "notices",
                      "disclosures", "customRejected", "status", "ask"}
OPTIONAL_EXPECT_KEYS = {"customRejected", "status", "ask"}
CUSTOM_DISCLOSURE = "customDisclosure"
DISCLOSURE_ORDER = ["disclosure.typical", "disclosure.soy_free", "disclosure.halal",
                    "disclosure.kosher", CUSTOM_DISCLOSURE]
PRESET_TEXTS = (("vegetarian", "disclosure.typical"), ("soy_free", "disclosure.soy_free"),
                ("halal", "disclosure.halal"), ("kosher", "disclosure.kosher"))
# Restriction notices (texts keys "notice.*", one per enums.json notice text) come first, group 0.
NOTICE_PREFIX = "notice."
NOTICE_GROUP = {"crossContact": 1, "customMiss": 2}
INGREDIENT_FIELDS = ("name", "classes", "mayContain", "base")
DIFFERENCE_LISTS = {"ingredients": "id", "synonyms": "term", "synonymRows": "row",
                    "checkerRows": "row"}
ID_RE = re.compile(r"^[A-Z]{2}(?:[0-9]{2}|[1-9][0-9]{2})$")  # two letters, then two digits or 100 to 999
RULE_LIST = re.compile(r"<!-- rule-ids -->(.*?)<!-- /rule-ids -->", re.S)
# Rows use only characters assigned by Unicode 15.0 (spec, custom entries step 1), so the
# fold gives the same results on every runtime from 15.0 on. Python names no character's
# age, so each known runtime version lists what it assigned after 15.0: the code points that
# are not Cn under that version's unicodedata but Cn under 15.0's.
ASSIGNED_AFTER_15 = {
    "15.0.0": [],
    "15.1.0": [(0x2FFC, 0x2FFF), (0x31EF, 0x31EF), (0x2EBF0, 0x2EE5D)],
    "16.0.0": [
        (0x0897, 0x0897), (0x1B4E, 0x1B4F), (0x1B7F, 0x1B7F), (0x1C89, 0x1C8A), (0x2427, 0x2429),
        (0x2FFC, 0x2FFF), (0x31E4, 0x31E5), (0x31EF, 0x31EF), (0xA7CB, 0xA7CD), (0xA7DA, 0xA7DC),
        (0x105C0, 0x105F3), (0x10D40, 0x10D65), (0x10D69, 0x10D85), (0x10D8E, 0x10D8F),
        (0x10EC2, 0x10EC4), (0x10EFC, 0x10EFC), (0x11380, 0x11389), (0x1138B, 0x1138B),
        (0x1138E, 0x1138E), (0x11390, 0x113B5), (0x113B7, 0x113C0), (0x113C2, 0x113C2),
        (0x113C5, 0x113C5), (0x113C7, 0x113CA), (0x113CC, 0x113D5), (0x113D7, 0x113D8),
        (0x113E1, 0x113E2), (0x116D0, 0x116E3), (0x11BC0, 0x11BE1), (0x11BF0, 0x11BF9),
        (0x11F5A, 0x11F5A), (0x13460, 0x143FA), (0x16100, 0x16139), (0x16D40, 0x16D79),
        (0x18CFF, 0x18CFF), (0x1CC00, 0x1CCF9), (0x1CD00, 0x1CEB3), (0x1E5D0, 0x1E5FA),
        (0x1E5FF, 0x1E5FF), (0x1F8B2, 0x1F8BB), (0x1F8C0, 0x1F8C1), (0x1FA89, 0x1FA89),
        (0x1FA8F, 0x1FA8F), (0x1FABE, 0x1FABE), (0x1FAC6, 0x1FAC6), (0x1FADC, 0x1FADC),
        (0x1FADF, 0x1FADF), (0x1FAE9, 0x1FAE9), (0x1FBCB, 0x1FBEF), (0x2EBF0, 0x2EE5D),
    ],
}

errors = []


def err(where, msg):
    errors.append(f"{where}: {msg}")


def load(path):
    """Return (data, error); never raises."""
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f), None
    except (OSError, ValueError) as e:
        return None, f"cannot read {path}: {e}"


# A run of Unicode White_Space (PropList.txt); not Python's str.split(), which
# also splits on U+001C-U+001F.
WS_RUN = re.compile("[\t\n\v\f\r \x85\xa0  -     　]+")


def trim(text):
    """Spec step 1's trim: White_Space and punctuation (category P) off both ends, each inner run one space."""
    chars = list(WS_RUN.sub(" ", text))
    for end in (-1, 0):
        while chars and (chars[end] == " " or unicodedata.category(chars[end]).startswith("P")):
            chars.pop(end)
    return "".join(chars)


def trim_ends(text):
    """The entry as typed with White_Space off both ends only (the miss notice)."""
    return re.sub(f"^{WS_RUN.pattern}|{WS_RUN.pattern}$", "", text)


def fold(text):
    """Spec custom entries step 1: case-fold, NFKD, drop Mn marks and Cf format characters, trim, one space inside."""
    text = unicodedata.normalize("NFKD", text.casefold())
    text = "".join(ch for ch in text if unicodedata.category(ch) not in ("Mn", "Cf"))
    return trim(text)


def peel_once(text, wrappers, removed=None):
    """Spec step 2, one peel: text without its longest prefix, else its longest suffix; None if none fits.

    A word wrapper needs a space beside it; a suffix starting with "-" needs
    none. Either needs text beside it, so a peel never leaves nothing. The
    word peeled off is added to removed, when given."""
    for prefix in sorted(wrappers["prefixes"], key=len, reverse=True):
        if text.startswith(prefix + " "):
            if removed is not None:
                removed.append(prefix)
            return trim(text[len(prefix) + 1:])
    for suffix in sorted(wrappers["suffixes"], key=len, reverse=True):
        tail = suffix if suffix.startswith("-") else " " + suffix
        if text.endswith(tail) and len(text) > len(tail):
            if removed is not None:
                removed.append(suffix)
            return trim(text[:-len(tail)])
    return None


def lookup(synonyms, wrappers, typed, after_peel=False, removed=None):
    """Spec steps 1, 2 and 4 on one entry or part: (entry, text). entry is the synonym hit or None; text is the term hit
    or, on a miss, where the lookups stopped. A preset term is a hit only before any peel; after_peel says typed is
    already the result of one. Each word peeled off is added to removed, when given."""
    text = fold(typed)
    while True:
        if len(text) >= 2 and text in synonyms and not (after_peel and "preset" in synonyms[text]):
            return synonyms[text], text
        peeled = peel_once(text, wrappers, removed)
        if peeled is None:
            return None, text
        text, after_peel = peeled, True


def entry_parts(synonyms, wrappers, separators, typed):
    """Spec steps 0 to 3: [(part, entry, text)], part as the notice quotes it, entry and text as lookup gives them.

    Format characters (Cf) leave the entry first. The whole entry is looked up
    first; only on a miss is it cut at the separators (ASCII case ignored, a
    space matching any White_Space run). A part also peels the word separators
    ("and", "or") as prefixes and suffixes. Parts that fold to nothing, to a
    bare wrapper word or to a bare separator word are dropped; with none left
    the entry stays whole. A part is short when it misses with a peeled text
    under 3 scalars; each run of consecutive short parts is put back together
    as typed, separators and all, and looked up again uncut. When a part
    lookup peeled a wrapper word, or a part was dropped as a bare wrapper
    word, every result that hit a preset term becomes a miss on that term."""
    typed = "".join(ch for ch in typed if unicodedata.category(ch) != "Cf")
    entry, text = lookup(synonyms, wrappers, typed)
    if entry is None:
        alternatives = [re.escape(s).replace(r"\ ", WS_RUN.pattern)
                        for s in separators]
        separator_words = [s.strip(" ") for s in separators if s.startswith(" ")]
        part_wrappers = {"prefixes": wrappers["prefixes"] + separator_words,
                         "suffixes": wrappers["suffixes"] + separator_words}
        bare_wrappers = set(wrappers["prefixes"]) | {w.removeprefix("-") for w in wrappers["suffixes"]}
        bare = {""} | bare_wrappers | set(separator_words)
        cuts = [m.span() for m in re.finditer("|".join(alternatives), typed, flags=re.ASCII | re.IGNORECASE)]
        edges = [0, *(x for cut in cuts for x in cut), len(typed)]
        folded = [(s, fold(typed[s[0]:s[1]])) for s in zip(edges[0::2], edges[1::2])]
        spans = [s for s, f in folded if f not in bare]
        removed = []

        def look(start, end):
            return (trim_ends(typed[start:end]), *lookup(synonyms, part_wrappers, typed[start:end], removed=removed))

        out = []
        looked = [(span, look(*span)) for span in spans]
        for short, group in groupby(looked, key=lambda x: x[1][1] is None and len(x[1][2]) < 3):
            group = list(group)
            out += [look(group[0][0][0], group[-1][0][1])] if short else [result for _, result in group]
        negated = (any(f in bare_wrappers for _, f in folded)
                   or any(w in wrappers["prefixes"] or w in wrappers["suffixes"] for w in removed))
        if negated:
            out = [(part, None, term) if hit is not None and "preset" in hit else (part, hit, term)
                   for part, hit, term in out]
        if out:
            return out
    return [(trim_ends(typed), entry, text)]


def shipped_synonym_entries(data):
    """synonyms.json as {term: entry}; an empty list means the same as a missing key."""
    return {e["term"]: {k: v for k, v in e.items() if k != "term" and v != []}
            for e in data["synonyms"]}


def kind_ok(value, kind):
    if kind == STRS:
        return isinstance(value, list) and all(isinstance(x, str) for x in value)
    return isinstance(value, {STR: str, BOOL: bool, DICT: dict, LIST: list}[kind])


def check_keys(where, obj, shape, required=()):
    """Unknown, missing and wrongly typed keys. True when the object is safe to read."""
    if not isinstance(obj, dict):
        err(where, "not an object")
        return False
    ok = True
    for k, v in obj.items():
        if k not in shape:
            err(where, f"unknown key {k!r}")
            ok = False
        elif not kind_ok(v, shape[k]):
            err(where, f"{k} must be {shape[k]}")
            ok = False
    for k in sorted(set(required) - set(obj)):
        err(where, f"missing {k!r}")
        ok = False
    return ok


def read_rule_ids(enums_path):
    """(rule ids, id prefixes) from the checker README's rule-id list, full-run-only ids left out."""
    path = os.path.join(os.path.dirname(os.path.abspath(enums_path)), "README.md")
    try:
        with open(path, encoding="utf-8") as f:
            block = RULE_LIST.search(f.read())
    except OSError as e:
        return None, f"cannot read {path}: {e}"
    if not block:
        return None, f"{path} has no rule-id list"
    ids, prefixes = set(), set()
    for line in block.group(1).splitlines():
        if "Full run only" in line:
            continue
        for rule in re.findall(r"`([^`]+)`", line):
            if rule.endswith(":<…>"):
                prefixes.add(rule[:-3])
            else:
                ids.add(rule)
    return (ids, prefixes), None


def known_rule(rule, rules):
    ids, prefixes = rules
    return rule in ids or any(rule.startswith(p) and len(rule) > len(p) for p in prefixes)


class Vocab:
    def __init__(self, enums, fixture_ids, shipped_ids):
        self.class_order = [c["id"] for c in enums["allergenClasses"]]
        self.classes = set(self.class_order)
        self.presets = [r["id"] for r in enums["restrictions"]]
        self.preset_by_id = {r["id"]: r for r in enums["restrictions"]}
        self.cuisines = {c["id"] for c in enums["cuisines"]}
        self.asks = {a["id"] for a in enums["asks"]}
        self.courses = set(enums["courses"])
        self.formats = set(enums["formats"])
        self.ingredients = set(fixture_ids)
        self.shipped_ids = set(shipped_ids)

    def named(self, pid):
        """Classes a preset names in excludes or a pair."""
        rule = self.preset_by_id[pid]
        out = set(rule.get("excludes", []))
        for pair in rule.get("excludesTogether") or []:
            out |= set(pair)
        return out


def enums_faults(enums):
    """Shape faults in the enums fields this script reads; empty when it is safe to read."""
    if not isinstance(enums, dict):
        return ["enums.json is not an object"]
    faults = []
    for key in ("allergenClasses", "restrictions", "cuisines", "asks"):
        items = enums.get(key)
        if not (isinstance(items, list) and items
                and all(isinstance(i, dict) and isinstance(i.get("id"), str) for i in items)):
            faults.append(f"enums.json {key} must be a non-empty list of objects with an id")
    for key in ("courses", "formats"):
        if not kind_ok(enums.get(key), STRS):
            faults.append(f"enums.json {key} must be a list of strings")
    for key in ("crossContactNotice", CUSTOM_DISCLOSURE):
        if not isinstance(enums.get(key), str) or not enums[key]:
            faults.append(f"enums.json lacks {key}")
    if faults:
        return faults
    for r in enums["restrictions"]:
        if not (kind_ok(r.get("excludes", []), STRS) and isinstance(r.get("disclosure"), str)
                and isinstance(r.get("notices", []), list)
                and all(isinstance(n, dict) and isinstance(n.get("text"), str)
                        for n in r.get("notices", []))):
            faults.append(f"enums.json restrictions[{r['id']}] has a malformed excludes, "
                          "disclosure or notices")
        pairs = r.get("excludesTogether") or []
        if not (isinstance(pairs, list) and all(kind_ok(p, STRS) for p in pairs)):
            faults.append(f"enums.json restrictions[{r['id']}].excludesTogether is malformed")
    for c in enums["allergenClasses"]:
        if not isinstance(c.get("sentenceLabel"), str) or not c["sentenceLabel"]:
            faults.append(f"enums.json allergenClasses[{c['id']}] lacks sentenceLabel")
    return faults


def shipped_ingredients(data):
    if not (isinstance(data, dict) and isinstance(data.get("ingredients"), list)
            and all(isinstance(i, dict) and isinstance(i.get("id"), str) for i in data["ingredients"])):
        return None
    return {i["id"]: i for i in data["ingredients"]}


def check_differences(table, row_ids, rules):
    """deliberateDifferences: known lists, one entry per id, each with a reason. Returns {list: ids}.

    A checkerRows entry also names the exact rule ids the checker prints for
    that row, so a new error on a listed row still fails the lint script.
    """
    out = {name: set() for name in DIFFERENCE_LISTS}
    diffs = table["deliberateDifferences"]
    for name in diffs:
        if name not in DIFFERENCE_LISTS:
            err("deliberateDifferences", f"unknown list {name!r}")
    for name, key in DIFFERENCE_LISTS.items():
        entries = diffs.get(name, [])
        if not isinstance(entries, list):
            err(f"deliberateDifferences.{name}", "must be a list")
            continue
        for n, e in enumerate(entries):
            where = f"deliberateDifferences.{name}[{n}]"
            shape = {key: STR, "reason": STR, **({"rules": STRS} if name == "checkerRows" else {})}
            if not check_keys(where, e, shape, tuple(shape)):
                continue
            for rule in e.get("rules", []):
                if not known_rule(rule, rules):
                    err(where, f"rule id {rule!r} is not in the checker's one-dish rule-id list")
            if "rules" in e and not e["rules"]:
                err(where, "a checker row lists the rule ids it gets; none is listed")
            if not e["reason"].strip():
                err(where, "reason is empty")
            if e[key] in out[name]:
                err(where, f"{e[key]!r} listed twice")
            out[name].add(e[key])
            if key == "row" and e[key] not in row_ids:
                err(where, f"row {e[key]!r} does not exist")
    return out


def check_ingredients_fixture(table, vocab, shipped, listed, used):
    fixture = table["ingredientsFixture"]
    if list(fixture) != sorted(fixture):
        err("ingredientsFixture", "ids not sorted")
    shape = {"name": STR, "classes": STRS, "mayContain": STRS, "base": BOOL}
    for iid, rec in fixture.items():
        where = f"ingredientsFixture[{iid}]"
        if not check_keys(where, rec, shape, ("name", "classes")):
            continue
        for field in ("classes", "mayContain"):
            for c in rec.get(field, []):
                if c not in vocab.classes:
                    err(where, f"{field} class {c!r} not in vocabulary")
        mine = {k: rec[k] for k in INGREDIENT_FIELDS if k in rec}
        theirs = {k: shipped[iid][k] for k in INGREDIENT_FIELDS if k in shipped.get(iid, {})}
        if iid in listed and iid in shipped and mine == theirs:
            err(where, "listed in deliberateDifferences.ingredients but equals the shipped "
                       "record; drop the entry")
        elif iid not in listed and iid not in shipped:
            err(where, "not in the shipped ingredients.json and not listed in "
                       "deliberateDifferences.ingredients")
        elif iid not in listed and mine != theirs:
            for field in INGREDIENT_FIELDS:
                if mine.get(field) != theirs.get(field):
                    err(where, f"{field} is {json.dumps(mine.get(field))}, shipped "
                               f"{json.dumps(theirs.get(field))}; refresh the fixture or list it")
    for iid in sorted(set(fixture) - used):
        err(f"ingredientsFixture[{iid}]", "no row, case or synonym uses it")
    for iid in sorted(listed - set(fixture)):
        err("deliberateDifferences.ingredients", f"{iid!r} is not in ingredientsFixture")


def check_preset_terms(where, synonyms):
    """A preset term carries no classes or ingredients: after a peel a preset term is a miss (spec step 2), and
    they would go with it. A term may carry both classes and ingredients ("shrimp")."""
    for term, entry in sorted(synonyms.items()):
        for key in ("classes", "ingredients"):
            if isinstance(entry, dict) and "preset" in entry and entry.get(key):
                err(where, f"term {term!r} carries both preset and {key}")


def check_synonyms_fixture(table, vocab, shipped, listed):
    synonyms = table["synonymsFixture"]
    if list(synonyms) != sorted(synonyms):
        err("synonymsFixture", "keys not sorted")
    shape = {"ingredients": STRS, "classes": STRS, "preset": STR}
    for term, entry in synonyms.items():
        where = f"synonymsFixture[{term}]"
        if not check_keys(where, entry, shape):
            continue
        if term != fold(term):
            err(where, "key is not folded")
        if len(term) < 2:
            err(where, "key is shorter than the 2-character lookup floor, so it never matches")
        for ing in entry.get("ingredients", []):
            if ing not in vocab.ingredients:
                err(where, f"ingredient {ing!r} not in ingredientsFixture")
        classes = entry.get("classes", [])
        for c in classes:
            if c not in vocab.classes:
                err(where, f"class {c!r} not in vocabulary")
        if classes != [c for c in vocab.class_order if c in classes]:
            err(where, "classes not in class order")
        if "preset" in entry and entry["preset"] not in vocab.presets:
            err(where, f"preset {entry['preset']!r} not in vocabulary")
        if term in listed and shipped.get(term) == entry:
            err(where, "listed in deliberateDifferences.synonyms but equals the shipped entry; "
                       "drop the entry")
        elif term not in listed and shipped.get(term) != entry:
            err(where, f"differs from the shipped entry {json.dumps(shipped.get(term))}; "
                       "refresh the fixture or list it")
    for term in sorted(listed - set(synonyms)):
        err("deliberateDifferences.synonyms", f"{term!r} is not in synonymsFixture")


def check_wrappers_fixture(table, vocab, shipped_data):
    """wrappersFixture: well formed and equal to the shipped synonyms.json wrappers (no listed differences).

    Returns True when the wrappers are safe for lookups."""
    fixture = table["wrappersFixture"]
    if not check_keys("wrappersFixture", fixture, {k: STRS for k in WRAPPER_LISTS}, WRAPPER_LISTS):
        return False
    terms = {e["term"] for e in shipped_data["synonyms"]}
    ok = True
    for name in WRAPPER_LISTS:
        where = f"wrappersFixture.{name}"
        words = fixture[name]
        if not words:
            err(where, "is empty")
        if words != sorted(words):
            err(where, "not sorted")
        for w, count in Counter(words).items():
            if count > 1:
                err(where, f"{w!r} listed twice")
        for w in words:
            # The fold trims punctuation, so a suffix's leading "-" is judged apart.
            core = w[1:] if name == "suffixes" and w.startswith("-") else w
            if core != fold(core) or len(w) < 2:
                err(where, f"{w!r} must be folded and 2 or more characters; it may not end in a "
                           "hyphen, and only a suffix may start with one")
                ok = False
            if w in terms or w in vocab.classes:
                err(where, f"{w!r} is also a synonym term or class id")
        # Spec step 2 peels the longest match first. No row can pin that order
        # while no two wrappers overlap, so an overlap fails until a row does.
        for a in words:
            for b in words:
                if name == "prefixes":
                    inner = (b + " ").startswith(a + " ")
                else:
                    inner = (" " + b).endswith(a if a.startswith("-") else " " + a)
                if a != b and inner:
                    err(where, f"{a!r} overlaps {b!r}; add rows that pin the longest-first peel "
                               "before allowing it")
    shipped = shipped_data.get("wrappers")
    if not (isinstance(shipped, dict) and all(kind_ok(shipped.get(k), STRS) for k in WRAPPER_LISTS)):
        err("wrappersFixture", "the shipped synonyms.json has no wrappers {prefixes, suffixes}")
        return False
    for name in WRAPPER_LISTS:
        if sorted(fixture[name]) != sorted(shipped[name]):
            err(f"wrappersFixture.{name}", f"differs from the shipped {sorted(shipped[name])}; "
                                           "refresh the fixture")
    return ok


def check_separators_fixture(table, shipped_data):
    """separatorsFixture: well formed, kept out of every shipped term and wrapper, equal to the shipped list.

    Returns True when the separators are safe for lookups."""
    fixture, where = table["separatorsFixture"], "separatorsFixture"
    if not kind_ok(fixture, STRS) or not fixture:
        err(where, "must be a non-empty list of strings")
        return False
    if fixture != sorted(fixture) or len(set(fixture)) != len(fixture):
        err(where, "must be sorted, with no separator twice")
    ok = True
    for s in fixture:
        word = re.fullmatch(" [a-z]+ ", s)
        mark = len(s) == 1 and s.isascii() and unicodedata.category(s).startswith("P")
        if not (word or mark):
            err(where, f"{s!r} is neither one ASCII punctuation character nor a lower-case word "
                       "with one space each side")
            ok = False
    shipped = shipped_data.get("separators")
    if not kind_ok(shipped, STRS):
        err(where, "the shipped synonyms.json has no separators list")
        return False
    if sorted(fixture) != sorted(shipped):
        err(where, f"differs from the shipped {sorted(shipped)}; refresh the fixture")
    # Spec step 3 cuts only after the whole text misses, so a term holding a
    # separator would still resolve whole; but each part of a longer list
    # would cut it apart. The catalogue lint keeps separators out; so does this.
    wrappers = shipped_data.get("wrappers") if isinstance(shipped_data.get("wrappers"), dict) else {}
    terms = [e["term"] for e in shipped_data["synonyms"]]
    wrapper_words = [w for k in WRAPPER_LISTS if kind_ok(wrappers.get(k), STRS) for w in wrappers[k]]
    for text in terms + wrapper_words:
        for s in fixture:
            if s in text:
                err("synonyms.json", f"{text!r} holds the separator {s!r}")
    # A list part that folds to a bare wrapper or separator word is dropped
    # before any lookup, so a term equal to one would do nothing inside a list.
    bare = {s.strip(" ") for s in fixture} | {w.removeprefix("-") for w in wrapper_words}
    for term in terms:
        if term in bare:
            err("synonyms.json", f"term {term!r} is a bare wrapper or separator word")
    return ok


def check_peeled_terms(shipped, wrappers):
    """A shipped term with a wrapper word must mean what its peeled form means.

    The full text is looked up first, so such a term never peels; but if its
    entry differed from the term it would peel to, "nut allergy" and "nut"
    (say) would filter differently, and a later data edit could make a typed
    phrase change meaning with no error anywhere. A peel only shortens the
    text, so the lookup below never comes back to the term itself. The peeled
    form is looked up as after a peel, so a term such as "veg free" may mean
    something other than the preset term it peels to."""
    for term, entry in sorted(shipped.items()):
        peeled = peel_once(term, wrappers)
        if peeled is None:
            continue
        hit, target = lookup(shipped, wrappers, peeled, after_peel=True)
        if hit is not None and hit != entry:
            err("synonyms.json", f"term {term!r} {json.dumps(entry)} peels to {target!r} "
                                 f"{json.dumps(hit)}; a wrapper word must not change the meaning")


def check_entry_row(where, row, texts, words):
    """An entry-check row: what checkEntry returns for the entry, derived again here."""
    expect, typed = row["expect"], row["entry"]
    parts = expect.get("parts") if set(expect) == {"parts"} else None
    if not (isinstance(parts, list) and parts and all(
            isinstance(p, dict) and set(p) == ENTRY_EXPECT.get(p.get("entryCheck"))
            and all(isinstance(v, str) for v in p.values()) for p in parts)):
        err(where, "entry expect is {parts: [...]}, each part {part, entryCheck: recognised, term} | "
                   "{part, entryCheck: notRecognised, notice} | {part, entryCheck: rejected}")
        return
    want = []
    for part, hit, text in entry_parts(*words, typed):
        if hit is not None:
            want.append({"part": part, "entryCheck": "recognised", "term": text})
        elif len(text) < 3:
            want.append({"part": part, "entryCheck": "rejected"})
        else:
            want.append({"part": part, "entryCheck": "notRecognised",
                         "notice": texts["customMiss"].replace("{entry}", part)})
    if parts != want:
        err(where, f"entry check {json.dumps(parts)}, the spec steps give {json.dumps(want)}")


def check_dish(where, dish, vocab, on_purpose, lint_row):
    """dish is the row dish over dishDefaults; its keys are already shape-checked.

    Returns True when review is well formed, so a filter check may read its status."""
    for field in ("ingredients", "sometimes"):
        for ing in dish.get(field, []):
            if ing not in vocab.ingredients and ing not in on_purpose:
                err(where, f"{field} id {ing!r} not in ingredientsFixture")
    # absentChecked is read by lint only, which reads the shipped records.
    for ing in dish.get("absentChecked", []):
        if ing not in vocab.shipped_ids:
            err(where, f"absentChecked id {ing!r} not in the shipped ingredients.json")
    for ing in on_purpose:
        if ing in vocab.ingredients:
            err(where, f"{ing!r} is listed as unknownIdOnPurpose, so it must stay out of the fixture")
    for field in ("mayContain", "crossContact"):
        for c in dish.get(field, []):
            if c not in vocab.classes:
                err(where, f"{field} class {c!r} not in vocabulary")
    for c in dish.get("cuisines", []):
        if c not in vocab.cuisines:
            err(where, f"cuisine {c!r} not in vocabulary")
    for p in dish.get("claims", []):
        if p not in vocab.presets:
            err(where, f"claim {p!r} not a preset")
    for key, known in (("course", vocab.courses), ("format", vocab.formats)):
        if key in dish and dish[key] not in known:
            err(where, f"{key} {dish[key]!r} not in vocabulary")
    ok = True
    for a in dish.get("adaptable", []):
        if not check_keys(f"{where} adaptable", a, ADAPTABLE_KEYS, ("remove", "ask", "note")):
            ok = False
            continue
        if a["ask"] not in vocab.asks:
            err(where, f"adaptable ask {a['ask']!r} not in enums.json asks")
        if not lint_row:  # a lint row may break this on purpose; the checker judges it there
            listed = dish.get("ingredients", []) + dish.get("sometimes", [])
            for i in a["remove"]:
                if i not in listed:
                    err(where, f"adaptable remove {i!r} not in the dish's ingredients or sometimes")
    review = dish.get("review")
    if not check_keys(f"{where} review", review, {k: STR for k in REVIEW_KEYS}, ("status",)):
        return False
    if review["status"] not in {"approved", "draft"}:
        err(where, f"review status {review['status']!r}")
        return False
    return ok


def check_session(where, session, vocab):
    if not check_keys(where, session, SESSION_KEYS):
        return False
    for p in session.get("presets", []):
        if p not in vocab.presets:
            err(where, f"preset {p!r} not in vocabulary")
    return True


def check_notices(where, dish, expect, session, vocab, texts, words):
    if not isinstance(expect["notices"], list):
        err(where, "notices must be a list or null")
        return
    if not expect["passes"] and "ask" not in expect:
        err(where, "a failing row that is not adaptable asserts no notices (use null)")
    reachable, missing_parts = set(session["presets"]), []
    for typed in session["custom"]:
        for part, hit, text in entry_parts(*words, typed):
            if hit and "preset" in hit:
                reachable.add(hit["preset"])
            if hit is None and len(text) >= 3:
                missing_parts.append(part)
    reachable &= set(vocab.presets)
    named = set().union(*(vocab.named(p) for p in reachable))
    order_keys = []
    for n in expect["notices"]:
        if not (isinstance(n, dict) and all(isinstance(v, str) for v in n.values())):
            err(where, f"a notice is an object of strings, not {n!r}")
            continue
        key = n.get("key")
        preset_notice = isinstance(key, str) and key.startswith(NOTICE_PREFIX) and key in texts
        if key not in NOTICE_GROUP and not preset_notice:
            err(where, f"unknown notice {n!r}")
            continue
        group = 0 if preset_notice else NOTICE_GROUP[key]
        if key == "crossContact":
            c = n.get("class")
            if set(n) != {"key", "class"} or c not in vocab.classes:
                err(where, "a crossContact notice is {key, class} with a known class")
                continue
            if expect["statuses"].get(c) != "crossContact":
                err(where, f"crossContact notice for {c!r}, which is not crossContact")
            if c not in named:
                err(where, f"crossContact notice for {c!r}, which no active preset names")
            order_keys.append((group, vocab.class_order.index(c)))
        elif key == "customMiss":
            entry = n.get("entry")
            if set(n) != {"key", "entry", "text"} or entry not in missing_parts:
                err(where, "customMiss entry is not a missing part of a session entry, trimmed")
            elif n.get("text") != texts["customMiss"].replace("{entry}", entry):
                err(where, "customMiss text is wrong")
            order_keys.append((group, 0))
        else:
            if set(n) != {"key", "from", "class"} or n.get("from") not in reachable:
                err(where, f"notice {key} is not {{key, from, class}} from an active preset")
                continue
            if expect["statuses"].get(n.get("class")) is None:
                err(where, f"notice {key} for a class the row leaves absent")
            order_keys.append((group, vocab.presets.index(n["from"])))
    if order_keys != sorted(order_keys):
        err(where, "notices out of order (restriction, cross-contact, miss)")
    quoted = [n.get("entry") for n in expect["notices"] if isinstance(n, dict) and n.get("key") == "customMiss"]
    if quoted != list(dict.fromkeys(missing_parts)):
        err(where, "customMiss notices are not one per distinct missing part, in entry and part order")


def check_filter_row(where, dish, row, vocab, texts, words, session):
    expect = row["expect"]
    if set(expect) - FILTER_EXPECT_KEYS or not (FILTER_EXPECT_KEYS - OPTIONAL_EXPECT_KEYS) <= set(expect):
        err(where, f"expect keys {sorted(expect)}")
        return
    shapes = {"passes": BOOL, "failedBy": STRS, "statuses": DICT, "otherClasses": STR,
              "disclosures": STRS, "customRejected": STRS, "status": STR, "ask": STR}
    bad = [k for k, kind in shapes.items() if k in expect and not kind_ok(expect[k], kind)]
    for k in bad:
        err(where, f"expect.{k} must be {shapes[k]}")
    if bad:
        return
    if expect["passes"] != (expect["failedBy"] == []):
        err(where, "passes and failedBy disagree")
    # An adaptable result (spec "Ask without") fails and names the ask of one of the dish's entries.
    if ("status" in expect) != ("ask" in expect) or expect.get("status", "adaptable") != "adaptable":
        err(where, "an adaptable result states status: adaptable and its ask together")
    elif "ask" in expect and (expect["passes"]
                              or expect["ask"] not in {a["ask"] for a in dish["adaptable"]}):
        err(where, "an adaptable result fails and names the ask of one of the dish's adaptable entries")
    active = set(session["presets"]) | {f"custom:{c}" for c in session["custom"]}
    for f in expect["failedBy"]:
        if f not in active:
            err(where, f"failedBy {f!r} is not an active restriction or entry")
    fb_presets = [f for f in expect["failedBy"] if not f.startswith("custom:")]
    if fb_presets != [p for p in vocab.presets if p in fb_presets]:
        err(where, "failedBy presets not in preset order")
    if expect["failedBy"] != fb_presets + [f for f in expect["failedBy"] if f.startswith("custom:")]:
        err(where, "failedBy: presets first, then custom entries")
    for c, s in expect["statuses"].items():
        if c not in vocab.classes:
            err(where, f"status class {c!r} not in vocabulary")
        if not isinstance(s, str) or s not in STATUSES - {"absent", "unknown"}:
            err(where, f"status {s!r} must be a non-default status")
    if expect["otherClasses"] not in {"absent", "unknown"}:
        err(where, "otherClasses must be absent or unknown")
    if (expect["otherClasses"] == "unknown") != (dish["review"]["status"] == "draft"):
        err(where, "otherClasses must be unknown exactly for draft dishes")
    for c in expect.get("customRejected", []):
        if c not in session["custom"]:
            err(where, f"customRejected {c!r} is not a session entry")
    if expect["notices"] is not None:
        check_notices(where, dish, expect, session, vocab, texts, words)
    elif expect["passes"] or "ask" in expect:
        err(where, "a shown row (passing, or adaptable with its ask) must state its notices")
    for d in expect["disclosures"]:
        if d not in DISCLOSURE_ORDER:
            err(where, f"disclosure {d!r} unknown")
    if expect["disclosures"] != [k for k in DISCLOSURE_ORDER if k in expect["disclosures"]]:
        err(where, "disclosures out of order")


def check_lint_or_load(where, row, rules):
    expect = row["expect"]
    if "session" in row:
        err(where, "lint and load rows take no session")
    if "lint" in expect:
        if expect["lint"] not in {"error", "clean"} or set(expect) - {"lint", "rules"}:
            err(where, "lint expect is {lint: error|clean, rules}")
            return
        listed = expect.get("rules", [])
        if not kind_ok(listed, STRS) or (expect["lint"] == "error") != bool(listed):
            err(where, "an error row lists its rule ids; a clean row lists none")
            return
        for rule in listed:
            if not known_rule(rule, rules):
                err(where, f"rule id {rule!r} is not in the checker's one-dish rule-id list")
    elif expect != {"load": "error"}:
        err(where, "load expect is {load: error}")


def check_texts(table, enums, vocab):
    texts = table["texts"]
    for key in [k for _, k in PRESET_TEXTS] + ["crossContact", "customMiss"]:
        if not isinstance(texts.get(key), str):
            err("texts", f"{key} missing")
    if errors:
        return
    by_id = vocab.preset_by_id
    for pid, key in PRESET_TEXTS:
        if pid not in by_id or by_id[pid]["disclosure"] != texts[key]:
            err("texts", f"{key} differs from enums.json {pid} disclosure")
    # One texts key per enums.json notice text, so a new notice in the vocabulary needs a key here.
    notice_texts = {n["text"] for r in enums["restrictions"] for n in r.get("notices", [])}
    keyed = {k: t for k, t in texts.items() if k.startswith(NOTICE_PREFIX)}
    for key, text in sorted(keyed.items()):
        if text not in notice_texts:
            err("texts", f"{key} not found among enums.json notices")
    for text in sorted(notice_texts - set(keyed.values())):
        err("texts", f"enums.json notice {text!r} has no notice.* key")
    if texts["crossContact"] != enums["crossContactNotice"]:
        err("texts", "crossContact differs from enums.json crossContactNotice")
    if "{entry}" not in texts["customMiss"]:
        err("texts", "customMiss lacks {entry}")


def check_rows(table, vocab, rules, words):
    """Row shape, ids and per-row checks. Returns the row ids in table order.

    words is (synonymsFixture, wrappersFixture), or None when the wrappers are
    unusable; rows that need a lookup are then skipped (already an error)."""
    readings = {r.get("id") for r in table["readings"] if isinstance(r, dict)}
    open_ids = {q.get("id") for q in table["openQuestions"] if isinstance(q, dict)}
    defaults = table["dishDefaults"]
    session_defaults = table["sessionDefaults"]
    order, seen = [], set()
    for n, row in enumerate(table["rows"]):
        rid = row.get("id") if isinstance(row, dict) and isinstance(row.get("id"), str) else f"rows[{n}]"
        where = f"row {rid}"
        entry_row = isinstance(row, dict) and "entry" in row
        shape = {k: ROW_KEYS[k] for k in ENTRY_ROW_KEYS} if entry_row else ROW_KEYS
        if not check_keys(where, row, shape, ENTRY_ROW_REQUIRED if entry_row else ROW_REQUIRED):
            continue
        if not ID_RE.match(rid):
            err(where, "id format")
        if rid in seen:
            err(where, "duplicate id")
        seen.add(rid)
        order.append(rid)
        for s in row["spec"]:
            if s not in table["specSections"]:
                err(where, f"spec key {s!r} not defined")
        for r in row.get("assumes", []):
            if r not in readings:
                err(where, f"reading {r!r} not defined")
        for rule in row.get("lintInvalid", []):
            if not known_rule(rule, rules):
                err(where, f"lintInvalid {rule!r} is not in the checker's one-dish rule-id list")
        if "openQuestion" in row and row["openQuestion"] not in open_ids:
            err(where, f"openQuestion {row['openQuestion']!r} not listed")
        if entry_row:
            if words:
                check_entry_row(where, row, table["texts"], words)
            continue
        if not check_keys(f"{where} dish", row["dish"], DISH_KEYS):
            continue
        dish = {**defaults, **row["dish"]}
        special = "lint" in row["expect"] or "load" in row["expect"]
        review_ok = check_dish(where, dish, vocab, set(row.get("unknownIdOnPurpose", [])), special)
        if special:
            check_lint_or_load(where, row, rules)
            continue
        if not check_session(f"{where} session", row.get("session", {}), vocab) or not review_ok \
                or not words:
            continue
        session = {**session_defaults, **row.get("session", {})}
        check_filter_row(where, dish, row, vocab, table["texts"], words, session)
    # Ids are stable: a cut row leaves a gap, and no id is reused.
    for prev, cur in zip(order, order[1:]):
        if ID_RE.match(prev) and ID_RE.match(cur) and prev[:2] == cur[:2] \
                and int(cur[2:]) <= int(prev[2:]):
            err(f"row {cur}", f"not numbered after {prev}")
    prefixes = [rid[:2] for rid in order]
    blocks = [p for i, p in enumerate(prefixes) if i == 0 or prefixes[i - 1] != p]
    if len(set(blocks)) != len(blocks):
        err("rows", "an area prefix appears in two separate blocks")
    return order


def check_entries(table, vocab, row_ids):
    """decisions, openQuestions and readings: ids unique, rows exist, cases well formed."""
    shapes = {
        "decisions": ({"id": STR, "status": STR, "topic": STR, "decision": STR, "rows": STRS},
                      ("id", "status", "topic", "decision")),
        "openQuestions": ({"id": STR, "status": STR, "topic": STR, "case": DICT, "note": STR,
                           "rows": STRS}, ("id", "status", "topic", "note")),
        "readings": ({"id": STR, "status": STR, "text": STR}, ("id", "text")),
    }
    for name, (shape, required) in shapes.items():
        ids = []
        for n, entry in enumerate(table[name]):
            where = f"{name}[{n}]"
            if not check_keys(where, entry, shape, required):
                continue
            ids.append(entry["id"])
            for rid in entry.get("rows", []):
                if rid not in row_ids:
                    err(entry["id"], f"row {rid!r} does not exist")
            case = entry.get("case", {})
            if not check_keys(f"{entry['id']} case", case, CASE_KEYS):
                continue
            if "dish" in case and check_keys(f"{entry['id']} case dish", case["dish"], DISH_KEYS):
                check_dish(entry["id"], {**table["dishDefaults"], **case["dish"]}, vocab,
                           set(case.get("unknownIdOnPurpose", [])), False)
            if "session" in case:
                check_session(f"{entry['id']} case session", case["session"], vocab)
        for rid, count in Counter(ids).items():
            if count > 1:
                err(name, f"{rid} listed {count} times")


def strings(value):
    """Every string in a JSON value, keys included."""
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for k, v in value.items():
            yield k
            yield from strings(v)
    elif isinstance(value, list):
        for v in value:
            yield from strings(v)


def check_unicode_age(table):
    """Rows and word fixtures hold only characters Unicode 15.0 assigns (custom entries step 1).

    A runtime whose version is not listed gets a warning, not a failure, so a
    runner image update with no row change keeps CI green: the rows are then
    checked against the newest listed table.
    """
    version = unicodedata.unidata_version
    print(f"Unicode data of this runtime: {version}")
    newest = max(ASSIGNED_AFTER_15, key=lambda v: tuple(map(int, v.split("."))))
    if version not in ASSIGNED_AFTER_15:
        print(f"WARNING unicode: ASSIGNED_AFTER_15 does not list {version}; checking against {newest}; "
              "add what the new version assigned")
    late = ASSIGNED_AFTER_15.get(version, ASSIGNED_AFTER_15[newest])
    held = [table["rows"], table["synonymsFixture"], table["wrappersFixture"], table["separatorsFixture"]]
    for ch in sorted({ch for text in strings(held) for ch in text}):
        if unicodedata.category(ch) == "Cn" or any(a <= ord(ch) <= b for a, b in late):
            err("unicode", f"U+{ord(ch):04X} is not assigned in Unicode 15.0")


def used_ingredients(table):
    used = set()
    holders = [r for r in table["rows"] if isinstance(r, dict)]
    holders += [q["case"] for q in table["openQuestions"]
                if isinstance(q, dict) and isinstance(q.get("case"), dict)]
    for h in holders:
        dish = h.get("dish") if isinstance(h.get("dish"), dict) else {}
        for field in ("ingredients", "sometimes"):
            if kind_ok(dish.get(field, []), STRS):
                used |= set(dish.get(field, []))
    for entry in table["synonymsFixture"].values():
        if isinstance(entry, dict) and kind_ok(entry.get("ingredients", []), STRS):
            used |= set(entry.get("ingredients", []))
    return used


def validate(argv):
    if len(argv) != 5:
        print(__doc__)
        return 2
    loaded = [load(p) for p in argv[1:5]]
    faults = [e for _, e in loaded if e]
    table, enums, ingredients_data, synonyms_data = (d for d, _ in loaded)
    rules, e = (None, None) if faults else read_rule_ids(argv[2])
    if not faults:
        faults = enums_faults(enums) + ([e] if e else [])
        if not isinstance(table, dict):
            faults.append("the table is not a JSON object")
        else:
            faults += [f"top-level {k!r} missing or not a {kind.__name__}"
                       for k, kind in TOP_KEYS.items() if not isinstance(table.get(k), kind)]
            faults += [f"unknown top-level key {k!r}" for k in table if k not in TOP_KEYS]
        shipped_ings = shipped_ingredients(ingredients_data)
        if shipped_ings is None:
            faults.append("ingredients.json has no list of ingredients with ids")
        if not (isinstance(synonyms_data, dict) and isinstance(synonyms_data.get("synonyms"), list)
                and all(isinstance(s, dict) and isinstance(s.get("term"), str)
                        for s in synonyms_data["synonyms"])):
            faults.append("synonyms.json has no list of entries with terms")
    if faults:
        for f in faults:
            print("ERROR", f)
        return 1

    vocab = Vocab(enums, table["ingredientsFixture"], shipped_ings)
    if set(table["statusValues"]) != STATUSES:
        err("table", "statusValues differ from the six statuses")
    if check_keys("dishDefaults", table["dishDefaults"], DISH_KEYS, DEFAULT_DISH_KEYS):
        check_dish("dishDefaults", table["dishDefaults"], vocab, set(), False)
    check_keys("sessionDefaults", table["sessionDefaults"], SESSION_KEYS, SESSION_KEYS)
    check_texts(table, enums, vocab)
    if errors:
        return report(None)
    row_ids = {r["id"] for r in table["rows"] if isinstance(r, dict) and isinstance(r.get("id"), str)}
    listed = check_differences(table, row_ids, rules)
    check_ingredients_fixture(table, vocab, shipped_ings, listed["ingredients"], used_ingredients(table))
    shipped_synonyms = shipped_synonym_entries(synonyms_data)
    check_synonyms_fixture(table, vocab, shipped_synonyms, listed["synonyms"])
    check_preset_terms("synonymsFixture", table["synonymsFixture"])
    check_preset_terms("synonyms.json", shipped_synonyms)
    words = None
    wrappers_ok = check_wrappers_fixture(table, vocab, synonyms_data)
    separators_ok = check_separators_fixture(table, synonyms_data)
    if wrappers_ok and separators_ok:
        words = (table["synonymsFixture"], table["wrappersFixture"], table["separatorsFixture"])
    if wrappers_ok:
        check_peeled_terms(shipped_synonyms, synonyms_data["wrappers"])
    check_unicode_age(table)
    order = check_rows(table, vocab, rules, words)
    check_entries(table, vocab, set(order))
    return report((table, order))


def report(done):
    if errors:
        for e in errors:
            print("ERROR", e)
        print(f"{len(errors)} error(s)")
        return 1
    table, order = done
    print(f"OK: {len(order)} rows, {len(table['decisions'])} decisions, "
          f"{len(table['openQuestions'])} open questions")
    print(" ".join(f"{k}={v}" for k, v in Counter(rid[:2] for rid in order).items()))
    return 0


def main(argv):
    try:
        return validate(argv)
    except Exception as e:  # last guard: a shape the checks above missed is still an ERROR line
        for line in errors:
            print("ERROR", line)
        print(f"ERROR validator fault, please report: {type(e).__name__}: {e}")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
