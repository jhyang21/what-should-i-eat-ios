"""Exports the oracle's self-test fixtures, with the rules the oracle reports and the diet truth table of the good
ones (eligible, and the adaptable entry an ask names), and the question match fields, as JSON for the Swift tests.

Usage: python -I export_lint_cases.py <dir holding dish_check.py> <output json>
The oracle is Catalogue/tools/dish_check.py on the catalogue branch.
"""
import copy
import json
import os
import sys

sys.path.insert(0, os.path.abspath(sys.argv[1]))
import dish_check as dc  # noqa: E402

# Rules only dish_check.py runs (CI runs it on every dish file): the picture words (art), editor evidence
# (side-source) and the obvious-facts guards (obvious-flesh, name-term). The Swift lint does not port them, so the cases leave them out. The ledger rules
# (review-findings, review-panel) never fire here: rules_of passes an empty ledger.
PYTHON_ONLY = {"art", "side-source", "obvious-flesh", "name-term"}


def rules_of(d):
    """Error rule ids for one dish. Calls check_dish directly: run() lines cannot be split on ": " when the id
    itself is a repr that holds ": "."""
    got = set()

    def err(rule, msg):
        got.add(rule)
    dc.check_dish(d, "american", False, err, dc.EMPTY_LEDGER)
    return sorted(got - PYTHON_ONLY)


# matchFields: the dish fields a question match may name, so the Swift MatchField enum is held to the oracle's list.
out = {"matchFields": sorted(dc.MATCH_FIELDS), "good": [], "diets": [], "bad": [], "junk": []}
out["good"].append(copy.deepcopy(dc.GOOD))
for _, f in sorted(dc.GOOD_EXTRA.items()):
    d = copy.deepcopy(dc.GOOD)
    f(d)
    d["claims"] = [p for p in dc.PRESETS if dc.eligible(d, p)]  # as the oracle's self-test does
    out["good"].append(d)
# The diet truth table for every good dish and preset: eligibility as approved, and the entry an ask names.
for n, d in enumerate(out["good"]):
    for p in dc.PRESETS:
        ask = dc.ask_without(d, p)
        out["diets"].append({"good": n, "preset": p, "eligible": dc.eligible(d, p),
                             "ask": ask["remove"] if ask else None})
for want, f in dc.BAD:
    if want in PYTHON_ONLY:
        continue
    d = copy.deepcopy(dc.GOOD)
    f(d)
    out["bad"].append({"want": want, "rules": rules_of(d), "dish": d})
for key in sorted(dc.GOOD):
    for junk in (None, 5, "x", [["x"]], {"a": 1}, [None]):
        d = copy.deepcopy(dc.GOOD)
        d[key] = junk
        out["junk"].append({"rules": rules_of(d), "dish": d})
with open(sys.argv[2], "w", encoding="utf-8", newline="\n") as f:
    json.dump(out, f, indent=1, ensure_ascii=False)
print(len(out["good"]), len(out["diets"]), len(out["bad"]), len(out["junk"]))
