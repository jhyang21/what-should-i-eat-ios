"""Summaries of exp_life.py result files: learning curves by session index,
paired differences against a reference engine, harm counts, step time.

    python -I -B analyse.py <result-name> [reference-engine]

Record fields (exp_life.py): sess, instant, slate_hit, primary_hit, seconds,
questions, wildcard_hit, wildcard_shown, prior_mass, n_acceptable, day.
"""

from __future__ import annotations

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from wsie_personal.stats import mean_ci

BUCKETS = ((1, 5), (6, 10), (11, 20), (21, 50), (51, 200))
F = {"sess": 0, "instant": 1, "slate": 2, "primary": 3, "seconds": 4, "questions": 5,
     "wild_hit": 6, "wild_shown": 7, "mass": 8, "nacc": 9, "day": 10}


def per_user(rs, field, lo, hi, mode=None):
    out = []
    for r in rs:
        xs = [x[F[field]] for x in r["recs"] if lo <= x[0] <= hi and (mode is None or x[1] == mode)]
        out.append(sum(xs) / len(xs) if xs else None)
    return out


def paired(a, b):
    return [x - y for x, y in zip(a, b) if x is not None and y is not None]


def table(data, ref, field, mode=None, scale=100.0):
    engines = [k for k in data if k != "meta"]
    head = "%-34s" % field + "".join("%17s" % ("%d-%d" % b) for b in BUCKETS)
    lines = [head]
    for e in engines:
        row = "%-34s" % e
        for lo, hi in BUCKETS:
            m, h, n = mean_ci(per_user(data[e], field, lo, hi, mode))
            row += "%17s" % ("%.1f ± %.1f" % (m * scale, h * scale))
        lines.append(row)
    if ref in data:
        lines.append("paired difference against %s:" % ref)
        for e in engines:
            if e == ref:
                continue
            row = "%-34s" % ("  " + e)
            for lo, hi in BUCKETS:
                d = paired(per_user(data[e], field, lo, hi, mode), per_user(data[ref], field, lo, hi, mode))
                m, h, n = mean_ci(d)
                row += "%17s" % ("%+.1f ± %.1f" % (m * scale, h * scale))
            lines.append(row)
    return lines


def harm(data, ref, field="slate", lo=21, hi=200):
    """Share of people for whom the engine is worse than `ref` over sessions
    lo..hi, and by how much at the 10th percentile."""
    lines = ["do-no-harm, %s, sessions %d-%d (share of people worse than %s; 10th percentile difference):"
             % (field, lo, hi, ref)]
    for e in data:
        if e in ("meta", ref):
            continue
        d = sorted(paired(per_user(data[e], field, lo, hi), per_user(data[ref], field, lo, hi)))
        if not d:
            continue
        worse = sum(1 for x in d if x < 0) / len(d)
        better = sum(1 for x in d if x > 0) / len(d)
        lines.append("  %-32s worse %4.0f%%  better %4.0f%%  p10 %+.1f  p50 %+.1f" % (
            e, 100 * worse, 100 * better, 100 * d[len(d) // 10], 100 * d[len(d) // 2]))
    return lines


DRIFT_WINDOWS = ((-30, 0), (0, 10), (10, 30), (30, 90))


def per_user_days(rs, field, lo, hi):
    """Mean of `field` over days drift_day+lo .. drift_day+hi−1, per person
    who drifted (None for the others)."""
    out = []
    for r in rs:
        dd = r.get("drift_day")
        xs = [x[F[field]] for x in r["recs"] if dd is not None and dd + lo <= x[F["day"]] < dd + hi]
        out.append(sum(xs) / len(xs) if xs else None)
    return out


def drift(data, ref):
    """Slate hit around the day each person's taste shifted."""
    engines = [k for k in data if k != "meta"]
    if not any(r.get("drift_day") is not None for r in data[engines[0]]):
        return []
    lines = ["Slate hit around the taste shift (days from the shift; %)",
             "%-34s" % "days" + "".join("%17s" % ("%d..%d" % w) for w in DRIFT_WINDOWS)]
    for e in engines:
        row = "%-34s" % e
        for lo, hi in DRIFT_WINDOWS:
            m, h, n = mean_ci(per_user_days(data[e], "slate", lo, hi))
            row += "%17s" % ("%.1f ± %.1f" % (100 * m, 100 * h))
        lines.append(row)
    lines.append("paired difference against %s:" % ref)
    for e in engines:
        if e == ref:
            continue
        row = "%-34s" % ("  " + e)
        for lo, hi in DRIFT_WINDOWS:
            m, h, n = mean_ci(paired(per_user_days(data[e], "slate", lo, hi),
                                     per_user_days(data[ref], "slate", lo, hi)))
            row += "%17s" % ("%+.1f ± %.1f" % (100 * m, 100 * h))
        lines.append(row)
    return lines


def provenance_lines(name, meta):
    """How to reproduce this file: the command behind each engine's runs."""
    out = ["# %s  users %s, days %s, user family %s, seed %s" % (
        name, meta.get("users"), meta.get("days"), meta.get("params"), meta.get("seed"))]
    for spec, st in sorted(meta.get("runs", {}).items()):
        out.append("#   %s: code %s%s, python %s: %s" % (
            spec, st.get("code"), " (uncommitted changes)" if st.get("dirty") else "",
            st.get("python"), st.get("command")))
        if st.get("note"):
            out.append("#     " + st["note"])
    out.append("# then: python -I -B analyse.py %s baseline" % name)
    return out


def report(name, ref="baseline"):
    with open(os.path.join("results", name + ".json"), encoding="utf-8") as f:
        data = json.load(f)
    out = provenance_lines(name, data.get("meta", {}))
    out += ["", "Slate hit, all sessions (%)"] + table(data, ref, "slate")
    out += ["", "Slate hit, instant sessions (%)"] + table(data, ref, "slate", 1)
    out += ["", "Slate hit, guided sessions (%)"] + table(data, ref, "slate", 0)
    out += ["", "Primary hit, instant sessions (%)"] + table(data, ref, "primary", 1)
    out += ["", "Prior mass on the acceptable set (%)"] + table(data, ref, "mass")
    out += ["", "Seconds of questions, guided sessions"] + table(data, ref, "seconds", 0, 1.0)
    out += ["", "Wildcard hit when shown (%)"]
    for e in data:
        if e == "meta":
            continue
        hits = sum(x[6] for r in data[e] for x in r["recs"])
        shown = sum(x[7] for r in data[e] for x in r["recs"])
        out.append("  %-32s %.1f%% of %d" % (e, 100 * hits / max(1, shown), shown))
    out += [""] + harm(data, ref)
    out += [""] + harm(data, ref, lo=1, hi=10)
    dl = drift(data, ref)
    if dl:
        out += [""] + dl
    out += ["", "Step time (ms, Python; median of per-person medians / worst):"]
    for e in data:
        if e == "meta":
            continue
        ms = sorted(r["ms"] for r in data[e])
        out.append("  %-32s %.1f / %.1f" % (e, ms[len(ms) // 2], max(r["ms_max"] for r in data[e])))
    n_sess = sorted(len(r["recs"]) for r in next(v for k, v in data.items() if k != "meta"))
    out.append("Sessions per person: median %d, min %d, max %d" % (n_sess[len(n_sess) // 2], n_sess[0], n_sess[-1]))
    text = "\n".join(out)
    with open(os.path.join("results", name + ".txt"), "w", encoding="utf-8") as f:
        f.write(text + "\n")
    return text


if __name__ == "__main__":
    print(report(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "baseline"))
