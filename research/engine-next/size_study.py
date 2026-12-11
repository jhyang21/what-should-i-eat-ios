"""Pick the run size for the final runs (PREREGISTRATION amendment 9, ruling 2).

    python -I -B size_study.py UNITS_FILE [--sizes 300x3,300x10,...] [--tolerance 0.05]

UNITS_FILE is what `run.py --units` wrote for one large dev run (one-shot or
lives). Every user (or life) is keyed by world and index alone, so the rows of
world < W and index < N in that run are exactly the run of N users (lives) by
W worlds. For each smaller size and each prototype comparison with the
baseline, this prints the effective SD (the conservative figure of
stats.power_report) and its ratio to the effective SD of the whole run, and
names the smallest size at which every ratio is within the tolerance. Dev
data only: the size is chosen before any test run and is the same for every
arm.
"""
import argparse
import gzip
import os
import pickle
import sys

import numpy as np

ROOT = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, ROOT)

from bench import life_stats, stats  # noqa: E402

BENCH_ARMS = ("baseline", "floor:", "broken:", "ceiling:", life_stats.AA_ARM)


def subset(cols, n, w):
    """Rows of units with world index < w and user (life) index < n."""
    parts = np.array([k.split("|") for k in cols["key"].astype(str)])
    keep = (parts[:, 0].astype(int) < w) & (parts[:, 2].astype(int) < n)
    return {c: v[keep] for c, v in cols.items() if c not in ("steps", "late_steps")}


def full_size(cols):
    parts = np.array([k.split("|") for k in cols["key"].astype(str)])
    return int(parts[:, 2].astype(int).max()) + 1, int(parts[:, 0].astype(int).max()) + 1


def one_shot_sds(arm, base):
    """{label: effective SD} for a one-shot comparison: success vs the baseline."""
    def draws(a, b):
        ia, ib = stats.pair(a, b)
        return ia, ib, stats.cluster_ratio_bootstrap(a["success"][ia], b["success"][ib], a["family"][ia],
                                                     a["cluster"][ia])[1]
    ia, ib, d = draws(arm, base)
    pd = draws(stats.persona_only(arm), stats.persona_only(base))[2]
    pp = stats.power_report(d, arm["success"][ia] - base["success"][ib], arm["cluster"][ia], stats.TEST_PERSONAS, pd)
    return {"success": pp["effective_sd"]}


def lives_sds(arm, base):
    """{label: effective SD} for the 8.6 comparisons: guided hit rate vs the baseline, late buckets."""
    res = life_stats.bucket_diffs(arm, base, "guided")
    names = life_stats.bucket_names()
    return {f"sessions {names[i]}": res[i]["persona_power"]["effective_sd"] for i in life_stats.LEARN_BUCKETS}


def study(units, sizes, tol, run_name=None, arms=None):
    runs = units["runs"]
    run_name = run_name or ("memoryless/flip" if "memoryless/flip" in runs else "flip")
    res = runs[run_name]
    is_lives = "/" in run_name
    protos = arms or [a for a in res if not a.startswith(BENCH_ARMS) and "dq" not in res[a]]
    if not protos:
        raise SystemExit("no prototype arm in the units file (name some with --arms)")
    base = res["baseline"]
    big = full_size(base)
    measure = lives_sds if is_lives else one_shot_sds
    ref = {p: measure(res[p], base) for p in protos}
    rows = []
    for n, w in sorted(sizes, key=lambda s: (s[0] * s[1], -s[1])):
        if n > big[0] or w > big[1] or (n, w) == big:
            continue
        b = subset(base, n, w)
        got = {p: measure(subset(res[p], n, w), b) for p in protos}
        ratios = {(p, k): got[p][k] / ref[p][k] for p in protos for k in ref[p]}
        rows.append({"size": (n, w), "sds": got, "ratios": ratios,
                     "within": all(abs(r - 1) <= tol for r in ratios.values())})
    pick = next((r["size"] for r in rows if r["within"]), None)
    return {"run": run_name, "unit": "lives" if is_lives else "users", "largest": big, "reference": ref,
            "rows": rows, "tolerance": tol, "pick": pick}


def report(s):
    unit = s["unit"]
    out = [f"# Size study ({s['run']}; largest run {s['largest'][0]} {unit} x {s['largest'][1]} worlds)", "",
           f"Effective SD (conservative figure) per prototype comparison with the baseline, and its ratio to "
           f"the largest run. A size passes when every ratio is within {100 * s['tolerance']:g}%.", ""]
    for r in s["rows"]:
        n, w = r["size"]
        cells = "; ".join(f"{p} {k} {r['sds'][p][k]:.3f} (x{r['ratios'][(p, k)]:.3f})"
                          for p in r["sds"] for k in r["sds"][p])
        out.append(f"- {n} {unit} x {w} worlds: {'pass' if r['within'] else 'fail'}: {cells}")
    ref = "; ".join(f"{p} {k} {v:.3f}" for p, d in s["reference"].items() for k, v in d.items())
    out += ["", f"Largest run: {ref}", "",
            f"Pick: {s['pick'][0]} {unit} x {s['pick'][1]} worlds" if s["pick"] else
            "Pick: none of the sizes passes; use a larger run"]
    return "\n".join(out) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0], allow_abbrev=False)
    ap.add_argument("units")
    ap.add_argument("--sizes", required=True, help="comma-separated NxW (users or lives x worlds)")
    ap.add_argument("--tolerance", type=float, default=0.05)
    ap.add_argument("--run", help="run name in the units file (default memoryless/flip or flip)")
    ap.add_argument("--arms", help="comma-separated arms to measure (default: every prototype)")
    args = ap.parse_args(argv)
    with gzip.open(args.units, "rb") as f:
        units = pickle.load(f)
    sizes = [tuple(int(x) for x in s.split("x")) for s in args.sizes.split(",")]
    s = study(units, sizes, args.tolerance, args.run, args.arms and args.arms.split(","))
    print(report(s), end="")
    return s


if __name__ == "__main__":
    main()
