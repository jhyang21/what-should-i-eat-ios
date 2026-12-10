"""Diet parity: the Swift hard filter against the harness filter and the oracle.

Reads the JSONL that `wsie-parity diet` writes (see README.md): one record
per preset combination (4,096 combinations of the 12 presets), with opt-in
off and on, and the Swift allowed set as a bit string over the sorted dish
ids. Compares it with

- `bench.diet.allowed_ids(catalogue, presets, as_approved=True, opt_in=...)`
  for both halves, and
- `bench.safety_oracle.SafetyOracle(catalogue_dir).allowed_set(presets)`
  for the opt-in-off half only (the oracle has no opt-in switch).

Every disagreement is listed by (dish, preset combination, which side allows
it), then grouped by dish and by the smallest preset set that shows it.

    python -I -B parity/check_diet.py DUMP.jsonl [--summary parity/results/diet_summary.json]
"""
from __future__ import annotations

import argparse
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

from bench.catalogue import DEFAULT_DIR, load_catalogue          # noqa: E402
from bench.diet import allowed_ids                                # noqa: E402
from bench.safety_oracle import SafetyOracle                      # noqa: E402

# Disagreements printed in full before the output switches to counts.
PRINT_LIMIT = 40


def compare(name, swift, other, rec, out):
    only_swift = sorted(swift - other)
    only_other = sorted(other - swift)
    if not only_swift and not only_other:
        return True
    for d in only_swift:
        out.append({"against": name, "dish": d, "presets": rec["presets"], "optIn": rec["optIn"],
                    "allowedBy": "swift"})
    for d in only_other:
        out.append({"against": name, "dish": d, "presets": rec["presets"], "optIn": rec["optIn"],
                    "allowedBy": name})
    return False


def minimal(rows):
    """Per (against, dish, allowedBy, optIn): the preset sets that show the
    difference and contain no smaller set that also shows it."""
    groups = {}
    for r in rows:
        k = (r["against"], r["dish"], r["allowedBy"], r["optIn"])
        groups.setdefault(k, []).append(frozenset(r["presets"]))
    out = []
    for k, sets in sorted(groups.items()):
        sets.sort(key=lambda s: (len(s), sorted(s)))
        keep = []
        for s in sets:
            if not any(m <= s for m in keep):
                keep.append(s)
        out.append({"against": k[0], "dish": k[1], "allowedBy": k[2], "optIn": k[3],
                    "combos": len(sets), "minimalPresets": [sorted(s) for s in keep]})
    return out


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("dump")
    ap.add_argument("--summary")
    args = ap.parse_args(argv)
    catalogue = load_catalogue()
    oracle = SafetyOracle(catalogue.directory or DEFAULT_DIR)
    with open(args.dump, encoding="utf-8") as f:
        header = json.loads(f.readline())
        records = [json.loads(line) for line in f if line.strip()]
    ids = [d["id"] for d in header["dishes"]]
    if sorted(ids) != sorted(d["id"] for d in catalogue.dishes):
        print("dish id lists differ between the dump and the catalogue")
        return 1

    rows = []
    counts = {"diet.allowed_ids optIn=false": [0, 0], "diet.allowed_ids optIn=true": [0, 0],
              "safety_oracle optIn=false": [0, 0]}
    sizes = []
    for rec in records:
        swift = frozenset(i for i, bit in zip(ids, rec["allowed"]) if bit == "1")
        sizes.append(len(swift))
        key = f"diet.allowed_ids optIn={'true' if rec['optIn'] else 'false'}"
        counts[key][1] += 1
        if compare("diet", swift, allowed_ids(catalogue, rec["presets"], as_approved=True, opt_in=rec["optIn"]),
                   rec, rows):
            counts[key][0] += 1
        if not rec["optIn"]:
            counts["safety_oracle optIn=false"][1] += 1
            if compare("oracle", swift, oracle.allowed_set(rec["presets"]), rec, rows):
                counts["safety_oracle optIn=false"][0] += 1

    for k, (same, total) in counts.items():
        print(f"{k}: {same} / {total} sets identical")
    print(f"Swift allowed-set size: min {min(sizes)}, max {max(sizes)}")
    groups = minimal(rows)
    for g in groups[:PRINT_LIMIT]:
        print(json.dumps(g))
    if len(groups) > PRINT_LIMIT:
        print(f"... {len(groups) - PRINT_LIMIT} more groups")
    if args.summary:
        summary = {"records": len(records), "sets_identical": {k: {"identical": v[0], "total": v[1]}
                                                               for k, v in counts.items()},
                   "swift_allowed_size": {"min": min(sizes), "max": max(sizes)},
                   "disagreement_rows": len(rows), "disagreements": groups}
        with open(args.summary, "w", encoding="utf-8") as f:
            json.dump(summary, f, indent=1, sort_keys=True)
            f.write("\n")
    return 0 if not rows else 1


if __name__ == "__main__":
    sys.exit(main())
