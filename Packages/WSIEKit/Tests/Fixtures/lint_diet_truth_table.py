"""Run every diet-truth-table row dish through the catalogue checker's one-dish lint.

Usage:
    python -I -B lint_diet_truth_table.py TABLE CHECKER

CHECKER is Packages/WSIEKit/Catalogue/tools/dish_check.py, run as a black box
with --lint-dish (Catalogue/README.md, "Linting one dish"). Each row dish goes
in with its name, aliases and diet fields, labelled with the row id, so the
name rules (hidden ingredients, sentinels, equipment) run too; the checker
prints one line per error, "<row id>: <rule id>: <message>". The review record
is not sent: one-dish lint treats every dish as a draft (Catalogue/README.md).

What each row must get, exactly:
    - a lint row (expect.lint): expect.rules when "error", nothing when "ok";
    - the load row (expect.load == "error"): ingredient-unknown;
    - every other row: its lintInvalid list, or nothing.

Every row is sent with claims. A row dish without claims gets the claims
recompute_diet_truth_table.py derives from the shipped vocabulary, so the
checker's claims rules cross-check the two derivations. A row listed in
deliberateDifferences.checkerRows must get exactly the rule ids its entry
lists; the script fails when a listed row would in fact agree.

Exit status 0 when every row agrees, 1 otherwise.
"""

import json
import os
import re
import subprocess
import sys

# -I leaves the script's own folder off the path; the sibling module is ours.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
# The one allowed edge between the scripts (the import test enforces it). The
# recompute builds only the claims this harness sends; the checker judges those
# claims itself (claims, claims-unclaimed), so a wrong recompute cannot agree
# with itself here.
from recompute_diet_truth_table import Vocab, claims, load, table_shape  # noqa: E402

DIET_FIELDS = ("name", "aliases", "cuisines", "course", "format", "alcoholic", "ingredients", "sometimes",
               "mayContain", "crossContact", "crossContactChecked", "adaptable", "absentChecked", "claims")
LINE = re.compile(r"^(?P<label>[^:]+): (?P<rule>\S+?): ")


def lint_input(dish, rid, vocab):
    row = {"row": rid, **{k: dish[k] for k in DIET_FIELDS if k in dish}}
    row.setdefault("claims", claims(vocab, dish))
    return row


def expected_rules(row):
    want = row["expect"]
    if "lint" in want:
        return set(want.get("rules", [])) if want["lint"] == "error" else set()
    if want.get("load") == "error":
        return {"ingredient-unknown"}
    return set(row.get("lintInvalid", []))


def main(argv):
    if len(argv) != 3:
        print(__doc__)
        return 2
    table, e1 = load(argv[1])
    catalogue = os.path.dirname(os.path.dirname(os.path.abspath(argv[2])))
    enums, e2 = load(os.path.join(catalogue, "enums.json"))
    ingredients, e3 = load(os.path.join(catalogue, "ingredients.json"))
    faults = [e for e in (e1, e2, e3) if e] or table_shape(table)
    if faults:
        for f in faults:
            print("ERROR", f)
        return 1
    vocab = Vocab(enums, {i["id"]: i for i in ingredients["ingredients"]})
    listed = {d["row"]: d for d in table["deliberateDifferences"].get("checkerRows", [])
              if isinstance(d, dict) and isinstance(d.get("row"), str)}

    rows = [r for r in table["rows"] if isinstance(r, dict) and isinstance(r.get("dish"), dict)]
    batch = [lint_input({**table["dishDefaults"], **r["dish"]}, r["id"], vocab) for r in rows]
    run = subprocess.run([sys.executable, "-I", "-B", argv[2], "--lint-dish"],
                         input=json.dumps(batch), capture_output=True, text=True, encoding="utf-8")
    got = {r["id"]: set() for r in rows}
    problems = []
    for line in (run.stdout + run.stderr).splitlines():
        m = LINE.match(line)
        if m and m["label"] in got:
            got[m["label"]].add(m["rule"])
        elif line.strip():
            problems.append(f"checker: {line}")
    if run.returncode == 2:
        problems.append("checker: exit 2, bad input")

    for row in rows:
        rid, want, have = row["id"], expected_rules(row), got[row["id"]]
        if rid in listed:
            entry = listed[rid]
            if have == want:
                problems.append(f"{rid}: listed in deliberateDifferences.checkerRows "
                                f"({entry.get('reason')}) but the checker agrees; drop the entry")
            elif have != set(entry.get("rules") or []):
                problems.append(f"{rid}: checker rules {sorted(have)}, deliberateDifferences.checkerRows "
                                f"lists {sorted(entry.get('rules') or [])}")
        elif have != want:
            problems.append(f"{rid}: checker rules {sorted(have)}, table expects {sorted(want)}")
    for p in problems:
        print("MISMATCH", p)
    print(f"{len(rows)} row dishes linted ({len(listed)} listed as deliberate differences), "
          f"{len(problems)} mismatch(es)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
