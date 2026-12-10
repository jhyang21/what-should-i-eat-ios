"""Exports the oracle's self-test fixtures, with the rules the oracle reports, as JSON for the Swift tests.

Usage: python -I export_lint_cases.py <dir holding dish_check.py> <output json>
The oracle is Catalogue/tools/dish_check.py on the catalogue branch.
"""
import copy
import json
import os
import sys

sys.path.insert(0, os.path.abspath(sys.argv[1]))
import dish_check as dc  # noqa: E402


def rules_of(d):
    """Error rule ids for one dish. Calls check_dish directly: run() lines cannot be split on ": " when the id
    itself is a repr that holds ": "."""
    got = set()

    def err(rule, msg, warn=False):
        if not warn:
            got.add(rule)
    dc.check_dish(d, "american", False, err)
    return sorted(got)


out = {"good": [], "bad": [], "junk": []}
out["good"].append(copy.deepcopy(dc.GOOD))
for f in dc.GOOD_EXTRA:
    d = copy.deepcopy(dc.GOOD)
    f(d)
    d["claims"] = [p for p in dc.PRESETS if dc.eligible(d, p)]  # as the oracle's self-test does
    out["good"].append(d)
for want, f in dc.BAD:
    d = copy.deepcopy(dc.GOOD)
    f(d)
    out["bad"].append({"want": want, "rules": rules_of(d), "dish": d})
for key in sorted(dc.GOOD):
    for junk in (None, 5, "x", [["x"]], {"a": 1}, [None]):
        d = copy.deepcopy(dc.GOOD)
        d[key] = junk
        out["junk"].append({"rules": rules_of(d), "dish": d})
with open(sys.argv[2], "w", encoding="utf-8") as f:
    json.dump(out, f, indent=1, ensure_ascii=False)
print(len(out["good"]), len(out["bad"]), len(out["junk"]))
