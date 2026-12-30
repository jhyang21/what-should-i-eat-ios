"""Tests for the diet truth table scripts: each fault must fail its script, cleanly.

Usage:
    python -I -B test_diet_truth_table_scripts.py

One case checks that validate's and recompute's folds give every result in
entry-fold-cases.json. Each other case changes the table in memory, writes
it to a temporary file and runs one script on it as a subprocess; a
synonyms fault case changes a copy of the shipped synonyms.json instead. A
fault case passes when the script exits 1 and prints no Python traceback
and no "validator fault" line (the validator's last guard); a good case
passes when it exits 0. The scripts and the shipped catalogue files are
found from this file's folder.

Exit status 0 when every case passes, 1 otherwise.
"""

import ast
import copy
import importlib
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
CATALOGUE = os.path.normpath(os.path.join(HERE, "..", "..", "Catalogue"))
TABLE = os.path.join(HERE, "diet-truth-table.json")
FOLD_CASES = os.path.join(HERE, "entry-fold-cases.json")
ENUMS = os.path.join(CATALOGUE, "enums.json")
INGREDIENTS = os.path.join(CATALOGUE, "ingredients.json")
SYNONYMS = os.path.join(CATALOGUE, "synonyms.json")
CHECKER = os.path.join(CATALOGUE, "tools", "dish_check.py")
SCRIPTS = {
    "validate": ("validate_diet_truth_table.py", [ENUMS, INGREDIENTS, SYNONYMS]),
    "recompute": ("recompute_diet_truth_table.py", [ENUMS, SYNONYMS]),
    "lint": ("lint_diet_truth_table.py", [CHECKER]),
}
ALLOWED_EDGES = {("lint", "recompute")}


def run(script, table_path, synonyms=SYNONYMS):
    name, rest = SCRIPTS[script]
    rest = [synonyms if p == SYNONYMS else p for p in rest]
    return subprocess.run([sys.executable, "-I", "-B", os.path.join(HERE, name), table_path, *rest],
                          capture_output=True, text=True, encoding="utf-8")


def row(t, rid):
    return next(r for r in t["rows"] if r["id"] == rid)


def part(t, rid):
    """The first part an entry-check row expects."""
    return row(t, rid)["expect"]["parts"][0]


def first(t, test):
    return next(r for r in t["rows"] if test(r))


def passing(r):
    return r["expect"].get("passes") is True


def two_notice_groups(r):
    keys = [n["key"] for n in r["expect"].get("notices") or []]
    return len(keys) >= 2 and keys[0] != keys[-1]


def add_unused_fixture_ingredient(t):
    with open(INGREDIENTS, encoding="utf-8") as f:
        shipped = json.load(f)["ingredients"]
    rec = next(i for i in shipped if i["id"] not in t["ingredientsFixture"])
    t["ingredientsFixture"][rec["id"]] = {k: rec[k] for k in ("name", "classes", "mayContain", "base")
                                          if k in rec}
    t["ingredientsFixture"] = dict(sorted(t["ingredientsFixture"].items()))


def fixture_only_ingredient(t):
    """A fixture ingredient the shipped ingredients.json lacks, used by a row, listed nowhere."""
    t["ingredientsFixture"]["zz_fixture_only"] = {"name": "Fixture only", "classes": []}
    row(t, "SC01")["dish"]["ingredients"].append("zz_fixture_only")


def custom_kosher(t):
    """NT03 with the custom entry "kosher" in place of the kosher preset."""
    row(t, "NT03")["session"] = {"custom": ["kosher"]}


# (name, script, change): the script must exit 1 with no traceback.
FAULTS = [
    # Shape and ids (validator).
    ("unknown_top", "validate", lambda t: t.update(extra=1)),
    ("row_order", "validate", lambda t: row(t, "SC02").update(id="SC99"), "row SC03: not numbered after SC99"),
    ("bad_rowref", "validate", lambda t: t["decisions"][0]["rows"].append("ZZ99")),
    ("dup_decision", "validate", lambda t: t["decisions"].append(copy.deepcopy(t["decisions"][0]))),
    ("extra_fixture", "validate", add_unused_fixture_ingredient),
    ("bad_notice_key", "validate", lambda t: row(t, "NT03")["expect"]["notices"][0].update(key="notice.nope")),
    ("notice_order", "validate", lambda t: first(t, two_notice_groups)["expect"]["notices"].reverse()),
    ("cc_text", "validate", lambda t: t["texts"].update(crossContact=t["texts"]["crossContact"] + " x")),
    ("failedby_extra", "validate",
     lambda t: first(t, lambda r: r["expect"].get("passes") is False)["expect"]["failedBy"].append("vegan")),
    ("flip_pass", "validate", lambda t: first(t, passing)["expect"].update(passes=False)),
    ("draft_passes_with_nothing_active", "validate", lambda t: row(t, "SU14")["expect"].update(passes=True, notices=[]),
     "passes must hold exactly when the dish is approved"),
    ("draft_passes_with_nothing_active_recompute", "recompute",
     lambda t: row(t, "SU14")["expect"].update(passes=True, notices=[]), "SU14: passes"),
    ("otherclasses", "validate", lambda t: first(t, passing)["expect"].update(otherClasses="unknown")),
    ("lint_rule_id", "validate", lambda t: row(t, "LT01")["expect"].update(rules=["not-a-rule"])),
    ("cc_notice_not_named", "validate",
     lambda t: row(t, "NT25")["session"].update(presets=["dairy_free"]), "which no active preset names"),
    # Fixture drift (validator).
    ("d1_ingredient_drift", "validate",
     lambda t: t["ingredientsFixture"]["pasta"].update(classes=["gluten", "egg", "animal_product"])),
    ("d2_synonym_drift", "validate", lambda t: t["synonymsFixture"].update(kosher={"preset": "halal"})),
    ("d3_listed_ingredient_agrees", "validate",
     lambda t: t["deliberateDifferences"]["ingredients"].append({"id": "pasta", "reason": "x"})),
    ("d4_listed_synonym_agrees", "validate",
     lambda t: t["deliberateDifferences"]["synonyms"].append({"term": "kosher", "reason": "x"})),
    ("d5_fixture_only_unlisted", "validate", fixture_only_ingredient, "not in the shipped ingredients.json"),
    # Malformed input: an ERROR line, never a traceback (validator).
    ("row_not_object", "validate", lambda t: t["rows"].__setitem__(0, "oops")),
    ("dish_not_object", "validate", lambda t: t["rows"][1].update(dish=[])),
    ("review_string", "validate", lambda t: t["rows"][2]["dish"].update(review="approved")),
    ("notices_string", "validate", lambda t: first(t, passing)["expect"].update(notices="none")),
    ("presets_string", "validate", lambda t: first(t, lambda r: "session" in r)["session"].update(presets="vegan")),
    ("differences_string", "validate", lambda t: t["deliberateDifferences"].update(ingredients="x")),
    ("synonym_not_object", "validate", lambda t: t["synonymsFixture"].update(x="y")),
    ("fixture_record_list", "validate", lambda t: t["ingredientsFixture"].update(pasta=[])),
    ("texts_empty", "validate", lambda t: t.update(texts={})),
    ("adaptable_string", "validate", lambda t: first(t, lambda r: r["dish"].get("adaptable"))["dish"]
     .update(adaptable=["bacon"])),
    ("unknown_preset", "validate", lambda t: row(t, "NT03")["session"].update(presets=["nope"])),
    ("question_case_string", "validate",
     lambda t: t["openQuestions"].append({"id": "Q99", "question": "x", "case": "x"})),
    ("notice_class_list", "validate", lambda t: row(t, "NT25")["expect"]["notices"][0].update({"class": ["x"]})),
    ("notice_classes_string", "validate", lambda t: row(t, "NT25")["expect"]["notices"][1].update(classes="fish"),
     "a notice is an object of strings"),
    ("notice_classes_unknown", "validate", lambda t: row(t, "NT25")["expect"]["notices"][1].update(classes=["x"]),
     "with known classes"),
    ("notice_classes_order", "validate", lambda t: row(t, "SX21")["expect"]["notices"][0]["classes"].reverse(),
     "crossContact classes out of order or repeated"),
    ("notice_classes_repeated", "validate", lambda t: row(t, "NT25")["expect"]["notices"][1].update(classes=["fish", "fish"]),
     "crossContact classes out of order or repeated"),
    ("notice_cross_twice", "validate", lambda t: row(t, "NT25")["expect"]["notices"].insert(
        2, {"key": "crossContact", "classes": ["fish"]}), "more than one crossContact notice"),
    ("status_value_list", "validate", lambda t: row(t, "NT03")["expect"]["statuses"].update(gluten=["x"])),
    ("failedby_item_list", "validate",
     lambda t: first(t, lambda r: r["expect"].get("passes") is False)["expect"]["failedBy"].append(["x"])),
    # Results (recompute).
    ("statuses", "recompute", lambda t: row(t, "NT03")["expect"]["statuses"].update(gluten="mayContain")),
    ("custom_rejected", "recompute",
     lambda t: first(t, lambda r: "customRejected" in r["expect"])["expect"].pop("customRejected")),
    ("notice_dropped", "recompute", lambda t: row(t, "NT25")["expect"]["notices"].pop(1), "NT25: notices"),
    # Ask without: an adaptable result fails and names its ask; drinks take no cuisine defaults.
    ("adaptable_result_passes", "validate", lambda t: row(t, "SA01")["expect"].update(passes=True, failedBy=[]),
     "an adaptable result fails"),
    ("adaptable_notices_null", "validate", lambda t: row(t, "SA33")["expect"].update(notices=None),
     "a shown row (passing, or adaptable with its ask) must state its notices"),
    ("adaptable_notice_dropped", "recompute", lambda t: row(t, "SA33")["expect"]["notices"].pop(0), "SA33: notices"),
    ("adaptable_status_alone", "validate", lambda t: row(t, "SA01")["expect"].pop("ask"),
     "states status: adaptable and its ask together"),
    ("adaptable_unknown_ask", "validate", lambda t: row(t, "SA01")["dish"]["adaptable"][0].update(ask="nope"),
     "not in enums.json asks"),
    ("adaptable_ask_dropped", "recompute",
     lambda t: [row(t, "SA01")["expect"].pop(k) for k in ("status", "ask")], "SA01: ask"),
    ("adaptable_opt_in", "validate", lambda t: row(t, "SA01")["session"].update(adaptableOptIn=True),
     "unknown key 'adaptableOptIn'"),
    ("drink_takes_cuisine_defaults", "recompute", lambda t: row(t, "SC21")["dish"].pop("course"), "SC21: passes"),
    ("character_after_15", "validate", lambda t: row(t, "SC01").update(about="\u2ffc"),
     "U+2FFC is not assigned in Unicode 15.0"),
    ("python_split_reading", "recompute",
     lambda t: row(t, "CU70")["expect"].update(notices=[], disclosures=[], customRejected=["no\u001f"])),
    # Lint rules (checker harness).
    ("lint_rules", "lint", lambda t: row(t, "LT01")["expect"].update(rules=["claims"])),
    ("lint_reads_name", "lint", lambda t: row(t, "SS01")["dish"].update(name="Home fries")),
    ("checker_row_rules", "lint", lambda t: t["deliberateDifferences"]["checkerRows"].append(
        {"row": "LT01", "rules": ["claims"], "reason": "x"}), "LT01: listed in deliberateDifferences.checkerRows"),
    ("checker_row_no_rules", "validate", lambda t: t["deliberateDifferences"]["checkerRows"].append(
        {"row": "LT01", "reason": "x"}), "missing 'rules'"),
    # Wrapper words and entry-check rows.
    ("wrapper_drift", "validate", lambda t: t["wrappersFixture"]["prefixes"].remove("avoid")),
    ("wrapper_not_folded", "validate", lambda t: t["wrappersFixture"]["suffixes"].append("Zz"),
     "'Zz' must be folded"),
    ("wrapper_is_term", "validate", lambda t: t["wrappersFixture"]["prefixes"].append("pork"),
     "'pork' is also a synonym term"),
    ("wrappers_read_from_fixture", "recompute",
     lambda t: t["wrappersFixture"]["prefixes"].remove("allergic to")),
    ("entry_term", "validate", lambda t: part(t, "EC01").update(term="peanut")),
    ("entry_term", "recompute", lambda t: part(t, "EC01").update(term="peanut")),
    ("entry_kind", "recompute", lambda t: row(t, "EC14").update(expect={"parts": [
        {"part": "no x", "entryCheck": "notRecognised", "notice": "x"}]})),
    ("entry_notice_peeled", "validate", lambda t: part(t, "EC13").update(
        notice=t["texts"]["customMiss"].replace("{entry}", "durian"))),
    ("entry_row_with_dish", "validate", lambda t: row(t, "EC01").update(dish={})),
    ("entry_expect_shape", "validate", lambda t: part(t, "EC10").pop("notice")),
    ("entry_expect_flat", "validate", lambda t: row(t, "EC01").update(expect=part(t, "EC01")),
     "entry expect is {parts"),
    # Lists and separators (custom entries step 3).
    ("separator_drift", "validate", lambda t: t["separatorsFixture"].remove(","),
     "separatorsFixture: differs from the shipped"),
    ("separator_shape", "validate", lambda t: t["separatorsFixture"].append("~"), "'~' is neither"),
    ("separators_read_from_fixture", "recompute", lambda t: t["separatorsFixture"].remove(","),
     "CU85: passes"),
    ("part_order", "validate", lambda t: row(t, "EC20")["expect"]["parts"].reverse(), "row EC20: entry check"),
    ("part_order", "recompute", lambda t: row(t, "EC20")["expect"]["parts"].reverse(), "EC20: parts"),
    ("part_notice_quotes_entry", "validate", lambda t: row(t, "CU86")["expect"]["notices"][0].update(
        entry="peanuts, durian", text=t["texts"]["customMiss"].replace("{entry}", "peanuts, durian")),
     "customMiss entry is not a missing part"),
    ("part_notice_quotes_entry", "recompute", lambda t: row(t, "CU86")["expect"]["notices"][0].update(
        entry="peanuts, durian", text=t["texts"]["customMiss"].replace("{entry}", "peanuts, durian")),
     "CU86: notices"),
    ("rejected_part_rejects_entry", "recompute",
     lambda t: row(t, "CU91")["expect"].update(customRejected=["peanuts, ox"]), "CU91: customRejected"),
    # Separator words, all-rejected entries, format characters (custom entries steps 1 and 3).
    ("separator_word_kept", "validate", lambda t: row(t, "EC28").update(expect={"parts": [
        {"part": p, "entryCheck": "notRecognised", "notice": t["texts"]["customMiss"].replace("{entry}", p)}
        for p in ("peanuts and", "or tree nuts")]}), "row EC28: entry check"),
    ("separator_word_kept", "recompute", lambda t: row(t, "CU96")["expect"].update(
        passes=True, failedBy=[], statuses={}, notices=[]), "CU96: passes"),
    ("all_rejected_refused", "validate", lambda t: row(t, "EC33").update(expect={"parts": [
        {"part": "PB", "entryCheck": "rejected"}, {"part": "J", "entryCheck": "rejected"}]}),
     "row EC33: entry check"),
    ("all_rejected_refused", "recompute", lambda t: row(t, "CU101")["expect"].update(
        notices=[], disclosures=[], customRejected=["PB&J"]), "CU101: notices"),
    ("format_char_kept", "validate", lambda t: row(t, "EC37").update(expect={"parts": [
        {"part": "pea\u200bnuts", "entryCheck": "notRecognised",
         "notice": t["texts"]["customMiss"].replace("{entry}", "pea\u200bnuts")}]}), "row EC37: entry check"),
    ("format_char_kept", "recompute", lambda t: row(t, "CU108")["expect"].update(
        passes=True, failedBy=[], statuses={}, notices=[{"key": "customMiss", "entry": "pea\u200bnuts",
        "text": t["texts"]["customMiss"].replace("{entry}", "pea\u200bnuts")}]), "CU108: passes"),
    # Short runs join, format characters leave first, one notice per text (custom entries steps 0 and 3).
    ("short_run_not_joined", "validate", lambda t: row(t, "EC39").update(expect={"parts": [
        {"part": "PB", "entryCheck": "rejected"}, {"part": "J", "entryCheck": "rejected"},
        {"part": "durian", "entryCheck": "notRecognised",
         "notice": t["texts"]["customMiss"].replace("{entry}", "durian")}]}), "row EC39: entry check"),
    ("short_run_not_joined", "recompute", lambda t: row(t, "CU110")["expect"].update(
        passes=True, failedBy=[], notices=[{"key": "customMiss", "entry": "durian",
        "text": t["texts"]["customMiss"].replace("{entry}", "durian")}]), "CU110: passes"),
    ("format_char_cut_late", "validate", lambda t: row(t, "EC45").update(expect={"parts": [
        {"part": "peanuts and eggs", "entryCheck": "notRecognised",
         "notice": t["texts"]["customMiss"].replace("{entry}", "peanuts and eggs")}]}), "row EC45: entry check"),
    ("format_char_cut_late", "recompute", lambda t: row(t, "CU113")["expect"].update(
        passes=True, failedBy=[], notices=[{"key": "customMiss", "entry": "peanuts and eggs",
        "text": t["texts"]["customMiss"].replace("{entry}", "peanuts and eggs")}]), "CU113: passes"),
    ("repeated_notice", "validate", lambda t: row(t, "CU114")["expect"]["notices"].append(
        dict(row(t, "CU114")["expect"]["notices"][0])), "not one per distinct missing part"),
    ("repeated_notice", "recompute", lambda t: row(t, "CU114")["expect"]["notices"].append(
        dict(row(t, "CU114")["expect"]["notices"][0])), "CU114: notices"),
    # A peel never stops at a preset term (custom entries step 2, A36).
    ("preset_after_peel", "validate", lambda t: row(t, "EC26").update(expect={"parts": [
        {"part": "no vegan", "entryCheck": "recognised", "term": "vegan"}]}), "row EC26: entry check"),
    ("preset_after_peel", "recompute", lambda t: row(t, "CU125")["expect"].update(
        passes=False, failedBy=["custom:no veg"], notices=None, disclosures=["disclosure.typical"]),
     "CU125: passes"),
    # A38: the preset block is per part; the old whole-entry block must fail.
    ("preset_beside_dropped_wrapper", "validate", lambda t: row(t, "EC59").update(expect={"parts": [
        {"part": "vegan", "entryCheck": "notRecognised",
         "notice": t["texts"]["customMiss"].replace("{entry}", "vegan")}]}), "row EC59: entry check"),
    ("preset_beside_peeled_wrapper", "recompute", lambda t: row(t, "CU136")["expect"].update(
        passes=True, failedBy=[], notices=[
            {"key": "customMiss", "entry": e, "text": t["texts"]["customMiss"].replace("{entry}", e)}
            for e in ("no halal", "kosher")],
        disclosures=["customDisclosure"]), "CU136: passes"),
    ("preset_part_peeled", "validate", lambda t: row(t, "EC64")["expect"]["parts"].__setitem__(
        0, {"part": "no vegan", "entryCheck": "recognised", "term": "vegan"}), "row EC64: entry check"),
    # A40: typed "vegan" asks; a failing custom class or allergy preset stops the ask.
    ("typed_preset_ask_dropped", "recompute", lambda t: [row(t, "SA38")["expect"].pop(k) for k in ("status", "ask")],
     "SA38: status"),
    ("custom_class_asks", "recompute", lambda t: row(t, "SA34")["expect"].update(
        status="adaptable", ask="leave_off", notices=[]), "SA34: status"),
    # A41: a class only one entry's items bring is adaptable, sometimes ids too.
    ("sometimes_removable_maycontain", "recompute", lambda t: row(t, "SS04")["expect"].update(
        statuses={"meat": "mayContain", "pork": "mayContain", "animal_product": "mayContain"}), "SS04: statuses"),
    ("two_entries_ask", "recompute", lambda t: row(t, "SA40")["expect"].update(
        status="adaptable", ask="leave_off", notices=[]), "SA40: status"),
    ("preset_with_classes_fixture", "validate", lambda t: t["synonymsFixture"]["vegan"].update(classes=["dairy"]),
     "term 'vegan' carries both preset and classes"),
    ("preset_with_ingredients_fixture", "validate",
     lambda t: t["synonymsFixture"]["halal"].update(ingredients=["ham"]), "term 'halal' carries both preset and ingredients"),
]


def peel_changes_meaning(s):
    """A shipped term with a wrapper word that means something other than its peeled form."""
    next(e for e in s["synonyms"] if e["term"] == "egg allergy")["classes"] = ["fish"]


def peel_to_preset_term(s):
    """A shipped term that peels to a preset term: the preset term never resolves after a peel (A36), so the
    term may mean something else."""
    s["synonyms"].append({"term": "veg free", "ingredients": [], "classes": ["gluten"]})


def add_prefix_allergic(words):
    """'allergic' overlaps 'allergic to': only a longest-first peel still reads
    'Allergic to Peanuts' (EC01, CU71) as 'peanuts'."""
    words["prefixes"] = sorted(words["prefixes"] + ["allergic"])


# (name, script, change to the table or None, change to a copy of the shipped
# synonyms.json, exit code, text the output must hold, text it must not hold).
# The texts make each case fail or pass for the planted reason.
SYNONYM_CASES = [
    ("peel_changes_meaning", "validate", None, peel_changes_meaning, 1, "must not change the meaning", None),
    ("peel_to_preset_term", "validate", None, peel_to_preset_term, 0, "OK", "must not change the meaning"),
    ("preset_with_classes", "validate", None, lambda s: next(e for e in s["synonyms"] if e["term"] == "vegan").update(
        classes=["dairy"]), 1, "term 'vegan' carries both preset and classes", None),
    ("shipped_without_wrappers", "validate", None, lambda s: s.pop("wrappers", None), 1, "no wrappers", None),
    ("shipped_without_wrappers", "recompute", None, lambda s: s.pop("wrappers", None), 1, "no wrappers", None),
    ("shipped_wrappers_read", "recompute", None, lambda s: s["wrappers"]["prefixes"].remove("allergic to"),
     1, "EC01: with shipped synonyms.json", None),
    # CU78 moves on purpose ("allergic peanuts" now resolves); EC01 must not.
    ("longest_prefix_first", "recompute", lambda t: add_prefix_allergic(t["wrappersFixture"]),
     lambda s: add_prefix_allergic(s["wrappers"]), 1, "MISMATCH CU78", "EC01"),
    ("longest_prefix_first", "validate", lambda t: add_prefix_allergic(t["wrappersFixture"]),
     lambda s: add_prefix_allergic(s["wrappers"]), 1, "'allergic' overlaps 'allergic to'", "row EC01"),
    ("shipped_without_separators", "validate", None, lambda s: s.pop("separators", None), 1,
     "no separators", None),
    ("shipped_without_separators", "recompute", None, lambda s: s.pop("separators", None), 1,
     "no separators", None),
    ("shipped_separators_read", "recompute", None, lambda s: s["separators"].remove(","), 1,
     "CU85: with shipped synonyms.json", None),
    ("separator_in_term", "validate", None, lambda s: s["synonyms"].append(
        {"term": "mac and cheese", "ingredients": [], "classes": ["dairy", "gluten"]}), 1,
     "'mac and cheese' holds the separator ' and '", None),
    ("term_is_separator_word", "validate", None, lambda s: s["synonyms"].append(
        {"term": "or", "ingredients": [], "classes": ["gluten"]}), 1, "term 'or' is a bare wrapper or separator word",
     None),
]

# (name, script, change): the script must exit 0.
GOOD = [
    ("table_as_shipped_validate", "validate", None),
    ("table_as_shipped_recompute", "recompute", None),
    ("table_as_shipped_lint", "lint", None),
    ("nt03_custom_kosher_validate", "validate", custom_kosher),
    ("nt03_custom_kosher_recompute", "recompute", custom_kosher),
]


def file_cases(tmp):
    """Whole-file faults for every script: missing, not JSON, not an object."""
    broken = os.path.join(tmp, "broken.json")
    with open(broken, "w", encoding="utf-8") as f:
        f.write("{not json")
    as_list = os.path.join(tmp, "list.json")
    with open(as_list, "w", encoding="utf-8") as f:
        f.write("[]")
    missing = os.path.join(tmp, "missing.json")
    return [(f"{label}_{script}", script, path) for script in SCRIPTS
            for label, path in (("missing_file", missing), ("broken_json", broken), ("table_list", as_list))]


def imports_of(path):
    with open(path, encoding="utf-8") as f:
        tree = ast.parse(f.read())
    names = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            names |= {a.name for a in node.names}
        elif isinstance(node, ast.ImportFrom) and node.module:
            names.add(node.module)
    return names


def fold_faults():
    """validate's and recompute's fold against the cases every implementation of the custom-entry fold shares."""
    sys.path.insert(0, HERE)  # -I leaves this folder off the path; the scripts are import-safe
    with open(FOLD_CASES, encoding="utf-8") as f:
        cases = json.load(f)["cases"]
    out = [] if len(cases) > 20 else [f"entry-fold-cases.json: {len(cases)} cases, want more than 20 (as EntryFoldTests)"]
    for script in ("validate", "recompute"):
        fold = importlib.import_module(SCRIPTS[script][0][:-3]).fold
        out += [f"fold ({script}): {c['typed']!r} gives {fold(c['typed'])!r}, want {c['folded']!r}"
                for c in cases if fold(c["typed"]) != c["folded"]]
    return out


def main():
    with open(TABLE, encoding="utf-8") as f:
        base = json.load(f)
    folds = fold_faults()  # one case
    failures = ["; ".join(folds)] if folds else []

    # Independence: the only import between the scripts is lint -> recompute
    # (the checker judges the claims the harness takes from the recompute).
    modules = {s: name[:-3] for s, (name, _) in SCRIPTS.items()}
    edges = {(a, b) for a, (name, _) in SCRIPTS.items()
             for b in SCRIPTS if b != a and modules[b] in imports_of(os.path.join(HERE, name))}
    if edges != ALLOWED_EDGES:
        failures.append(f"independence: script imports {sorted(edges)}, allowed {sorted(ALLOWED_EDGES)}")

    def check(label, script, table_path, want, synonyms=SYNONYMS, need="", avoid=None):
        got = run(script, table_path, synonyms)
        out = got.stdout + got.stderr
        # The validator's last guard also counts: a fault must be caught by a named check.
        if got.returncode != want or "Traceback" in out or "validator fault" in out or need not in out \
                or (avoid and avoid in out):
            failures.append(f"{label}: exit {got.returncode}, want {want}: {out.strip().splitlines()[-3:]}")

    def write_json(path, data):
        with open(path, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False)

    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "table.json")
        # A fault may carry a fourth item: text its output must hold.
        cases = [(n, s, c, 1, need[0] if need else "") for n, s, c, *need in FAULTS] \
            + [(n, s, c, 0, "") for n, s, c in GOOD]
        for name, script, change, want, need in cases:
            t = copy.deepcopy(base)
            if change:
                change(t)
            write_json(path, t)
            check(f"{name} ({script})", script, path, want, need=need)
        files = file_cases(tmp)
        for name, script, table_path in files:
            check(name, script, table_path, 1)
        with open(SYNONYMS, encoding="utf-8") as f:
            shipped = json.load(f)
        synonyms_path = os.path.join(tmp, "synonyms.json")
        for name, script, table_change, synonyms_change, want, need, avoid in SYNONYM_CASES:
            t, s = copy.deepcopy(base), copy.deepcopy(shipped)
            if table_change:
                table_change(t)
            synonyms_change(s)
            write_json(path, t)
            write_json(synonyms_path, s)
            check(f"{name} ({script})", script, path, want, synonyms_path, need, avoid)

    total = 2 + len(cases) + len(files) + len(SYNONYM_CASES)
    for f in failures:
        print("FAIL", f)
    print(f"{total - len(failures)} of {total} cases passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
