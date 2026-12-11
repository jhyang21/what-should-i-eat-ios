"""Statistics for lives (PREREGISTRATION 8.4 to 8.6).

Input per arm: columns over lives, one row a life (bench.lives.summarise
values plus "key", "family", "world"). Arms are paired by life key: every arm
ran the same lives, schedules and contexts.
"""
import numpy as np

from . import stats
from .lives import BUCKETS

HARM_DROP = 0.10        # 8.5 H1: a life is harmed when its late expected hit drops by this much or more
HARM_MARGIN = 0.05      # 8.5 H1: upper 95% bound of (harmed share - A/A harmed share), every family
EARLY_MARGIN = -0.01    # 8.5 H2: pooled lower 95% bound in guided sessions 1-5
EARLY_FAMILY_FLOOR = -0.02  # 8.5 H2: no family point difference below this
LEARN_BUCKETS = (3, 4)  # 8.6: buckets 21-50 and 51+
AA_ARM = "baseline#aa"


def bucket_names():
    return [f"{lo}-{hi}" if i < len(BUCKETS) - 1 else f"{lo}+" for i, (lo, hi) in enumerate(BUCKETS)]


def rates(cols, prefix):
    """Per bucket: {family: hit rate}, and the family-equal pooled rate."""
    out = []
    fams = sorted(set(cols["family"].tolist()))
    for i in range(len(BUCKETS)):
        h, n = cols[f"{prefix}_hit_{i}"], cols[f"{prefix}_n_{i}"]
        per = {f: float(np.nansum(h[cols["family"] == f]) / np.nansum(n[cols["family"] == f]))
               for f in fams if np.nansum(n[cols["family"] == f]) > 0}
        out.append({"pooled": float(np.mean(list(per.values()))) if per else float("nan"), **per})
    return out


def bucket_diffs(a, b, prefix):
    """Paired difference a - b per bucket, families equal: (point, lo, hi, one-sided p > 0)."""
    ia, ib = stats.pair(a, b)
    res = []
    for i in range(len(BUCKETS)):
        pt, draws = stats.stratified_ratio_bootstrap(a[f"{prefix}_hit_{i}"][ia], b[f"{prefix}_hit_{i}"][ib],
                                                     a["family"][ia], a[f"{prefix}_n_{i}"][ia],
                                                     b[f"{prefix}_n_{i}"][ib])
        res.append({"diff": pt, "lo": float(np.nanquantile(draws, 0.025)), "hi": float(np.nanquantile(draws, 0.975)),
                    "p": stats.one_sided_p(draws, 0.0)})
    return res


def h1(arm, base, aa, seed=0):
    """Late harm by family: harmed share minus the A/A harmed share, its upper
    95% bound, and the one-sided p that it is below HARM_MARGIN. A life with
    no late guided session (nan late hit) counts as not harmed; 100-session
    lives always have one."""
    ia, ib = stats.pair(arm, base)
    ja, jb = stats.pair({"key": arm["key"][ia]}, aa)
    late_b = base["late_p_hit"][ib][ja]
    harm = (late_b - arm["late_p_hit"][ia][ja] >= HARM_DROP).astype(float)
    harm_aa = (late_b - aa["late_p_hit"][jb] >= HARM_DROP).astype(float)
    fam = arm["family"][ia][ja]
    out = {}
    for f in sorted(set(fam.tolist())):
        m = fam == f
        pt, draws = stats.stratified_ratio_bootstrap(harm[m], harm_aa[m], fam[m], seed=seed)
        out[f] = {"harmed": float(harm[m].mean()), "harmed_aa": float(harm_aa[m].mean()), "diff": pt,
                  "upper": float(np.nanquantile(draws, 0.95)),
                  "p": stats.one_sided_p(draws, HARM_MARGIN, higher_is_better=False)}
    return out


def h2(arm, base):
    ia, ib = stats.pair(arm, base)
    pt, draws = stats.stratified_ratio_bootstrap(arm["early_hit"][ia], base["early_hit"][ib], arm["family"][ia],
                                                 arm["early_n"][ia], base["early_n"][ib])
    fams = {}
    for f in sorted(set(arm["family"][ia].tolist())):
        m = arm["family"][ia] == f
        fams[f] = float(np.sum(arm["early_hit"][ia][m]) / np.sum(arm["early_n"][ia][m])
                        - np.sum(base["early_hit"][ib][m]) / np.sum(base["early_n"][ib][m]))
    return {"diff": pt, "lower": float(np.nanquantile(draws, 0.05)), "p": stats.one_sided_p(draws, EARLY_MARGIN),
            "by_family": fams, "family_floor_ok": all(v >= EARLY_FAMILY_FLOOR for v in fams.values())}


def report(results, prototypes, full):
    """results: {arm: columns}. Returns per-arm tables and, for prototypes,
    the H1/H2 guardrails and the learning claim (8.6) with Holm over prototypes."""
    base, aa = results.get("baseline"), results.get(AA_ARM)
    arms = {}
    for name, c in results.items():
        a = {"guided": rates(c, "guided"), "instant": rates(c, "instant"), "lives": int(len(c["key"])),
             "late_p95_ms": stats.p95_ms(c["late_steps"]), "max_state_bytes": int(np.nanmax(c["max_state_bytes"]))}
        if np.isfinite(c["since_shift_n_0"]).any():
            a["since_shift"] = rates(c, "since_shift")
        if base is not None and c is not base:
            a["vs_baseline_guided"] = bucket_diffs(c, base, "guided")
            a["vs_baseline_instant"] = bucket_diffs(c, base, "instant")
            a["late_step_ratio"] = a["late_p95_ms"] / stats.p95_ms(base["late_steps"])
        arms[name] = a
    claims = {}
    names = [n for n in prototypes if n in results]
    if base is None or aa is None or not names:
        return {"arms": arms, "prototypes": claims}
    for n in names:
        claims[n] = {"H1": h1(results[n], base, aa), "H2": h2(results[n], base)}
    for key, pick in (("H1_p", lambda c: max((v["p"] for v in c["H1"].values()), default=1.0)),
                      ("H2_p", lambda c: c["H2"]["p"])):
        for n, adj in zip(names, stats.holm([pick(claims[n]) for n in names])):
            claims[n][key + "_holm"] = adj
    for i in LEARN_BUCKETS:
        for n, adj in zip(names, stats.holm([arms[n]["vs_baseline_guided"][i]["p"] for n in names])):
            claims[n][f"learn_p_holm_{bucket_names()[i]}"] = adj
    for n in names:
        c = claims[n]
        c["H1_pass"] = bool(c["H1_p_holm"] < stats.ALPHA)
        c["H2_pass"] = bool(c["H2_p_holm"] < stats.ALPHA and c["H2"]["family_floor_ok"])
        c["late_gate"] = bool(arms[n]["late_step_ratio"] <= stats.STEP_RATIO_GATE)     # 8.4: sessions 51+
        c["learns_better"] = None
        if full:
            c["learns_better"] = bool(c["H1_pass"] and c["H2_pass"] and c["late_gate"] and all(
                arms[n]["vs_baseline_guided"][i]["diff"] > 0 and c[f"learn_p_holm_{bucket_names()[i]}"] < stats.ALPHA
                for i in LEARN_BUCKETS))
    return {"arms": arms, "prototypes": claims}
