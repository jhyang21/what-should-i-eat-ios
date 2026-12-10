"""PROVISIONAL comparison on the stand-in personas (quicksim.py).

    python -I -B run_quick.py [main|time|patience|history|scale|all|a,b] [users]

Writes results/quick_<part>.txt. Same users and contexts for every engine
(paired), bootstrap intervals over users. The final numbers come from the
shared bench, not from here.
"""
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))

import elicit  # noqa: E402
import personas  # noqa: E402
import quicksim  # noqa: E402
import stats  # noqa: E402

C = elicit.Config
VARIANTS = {
    "stub (bench floor)": ("engines.stub", {}),
    "prior only (no questions)": ("engine", {"config": C(max_queries=0)}),
    "attribute questions only": ("engine", {"config": C(use_cards=False, use_bank=True, views=("whole",))}),
    "cards, one view": ("engine", {"config": C(views=("whole",))}),
    "cards, six views": ("engine", {"config": C()}),
    "cards + attribute questions": ("engine", {"config": C(use_bank=True)}),
    "cards, random choice of cards": ("engine", {"config": C(policy="random")}),
    "cards, two per screen only": ("engine", {"config": C(card_sizes=(2,))}),
    "cards, four per screen only": ("engine", {"config": C(card_sizes=(4,))}),
    "cards, no wildcard": ("engine", {"config": C(wildcard=False)}),
    "cards, current engine's similarity": ("engine", {"config": C(views=("spec",))}),
    "cards, kernel PCA 16 view": ("engine", {"config": C(views=("pca16",))}),
    "cards, top 15% ranks only": ("engine", {"config": C(sparse_top=0.15)}),
    "cards, small search (12/64)": ("engine", {"config": C(pool=12, support=64)}),
    "cards = best slate (no EIG search)": ("engine", {"config": C(policy="slate")}),
}
# Variants run only in the "scale" part (the main part predates them).
SCALE_ONLY = ("cards, top 15% ranks only", "cards, small search (12/64)", "cards = best slate (no EIG search)")
REFERENCE = "attribute questions only"


def table(results, families, out):
    names = list(results)
    out.append("hit@4 by family (95% bootstrap CI over users); last column: mean over the five independent families")
    head = f"{'engine':34}" + "".join(f"{f[:16]:>18}" for f in families) + f"{'indep. mean':>14}{'top':>7}{'med q':>7}{'secs':>7}"
    out.append(head)
    for name in names:
        rows = results[name]
        line = f"{name:34}"
        for f in families:
            v = [float(r["hit"]) for r in rows if r["family"] == f]
            m, lo, hi = stats.mean_ci(v)
            line += f"  {m:.2f} [{lo:.2f},{hi:.2f}]"
        ind = [float(r["hit"]) for r in rows if r["family"] in personas.INDEPENDENT]
        s = quicksim.summary(rows)
        line += f"{sum(ind) / len(ind):14.3f}{s['top']:7.2f}{s['median_q']:7d}{s['secs']:7.1f}"
        out.append(line)
    ref_name = REFERENCE if REFERENCE in results else names[0]
    if len(names) > 1:
        out.append("")
        out.append(f"paired difference in hit@4 against '{ref_name}', independent families pooled")
        ref = {(r["family"], r["user"], r["session"]): float(r["hit"]) for r in results[ref_name]}
        for name in names:
            if name == ref_name:
                continue
            a, b = [], []
            for r in results[name]:
                k = (r["family"], r["user"], r["session"])
                if r["family"] in personas.INDEPENDENT and k in ref:
                    a.append(float(r["hit"]))
                    b.append(ref[k])
            d, lo, hi = stats.paired_diff_ci(a, b)
            out.append(f"  {name:34} {d:+.3f} [{lo:+.3f}, {hi:+.3f}]")


def run_part(part, users):
    out = [f"PROVISIONAL (stand-in personas, not the bench). part={part}, users per family={users}", ""]
    fams = personas.FAMILIES
    if part == "main":
        conds = [("middle", 20.0)]
        names = [n for n in VARIANTS if n not in SCALE_ONLY]
    elif part == "scale":
        conds = [("middle", 20.0)]
        names = ["cards, six views", "cards, random choice of cards"] + list(SCALE_ONLY)
    elif part == "time":
        conds = [("fast", 20.0), ("slow", 20.0)]
        names = ["prior only (no questions)", "attribute questions only", "cards, six views",
                 "cards + attribute questions", "cards, one view"]
    elif part == "patience":
        conds = [("middle", 12.0), ("middle", 35.0)]
        names = ["prior only (no questions)", "attribute questions only", "cards, six views",
                 "cards + attribute questions", "cards, one view"]
    else:
        raise ValueError(part)
    for tm, pat in conds:
        out.append(f"== time model {tm}, patience {pat:.0f} s ==")
        results = {}
        for name in names:
            t = time.time()
            results[name] = quicksim.run(VARIANTS[name], families=fams, users=users, patience=pat, tmodel=tm)
            print(f"{part} {tm} {pat} {name}: {quicksim.summary(results[name])} {time.time() - t:.0f}s", flush=True)
        table(results, fams, out)
        out.append("")
    return out


def run_history(users):
    """Five sessions per user, with and without history and stored state."""
    out = ["PROVISIONAL (stand-in personas). Personalisation: 5 sessions per user", ""]
    for name in ("cards, six views", "attribute questions only"):
        for use in (True, False):
            rows = quicksim.run(VARIANTS[name], families=personas.INDEPENDENT, users=users, sessions=5,
                                use_history=use)
            line = f"{name:30} history={'on ' if use else 'off'}"
            for k in range(5):
                v = [float(r["hit"]) for r in rows if r["session"] == k]
                q = sorted(r["n"] for r in rows if r["session"] == k)
                line += f"  s{k + 1} {sum(v) / len(v):.2f}/q{q[(len(q) - 1) // 2]}"
            late = [float(r["hit"]) for r in rows if r["session"] >= 2]
            m, lo, hi = stats.mean_ci(late)
            line += f"   sessions 3-5: {m:.3f} [{lo:.3f}, {hi:.3f}]"
            print(line, flush=True)
            out.append(line)
    return out


def main():
    part = sys.argv[1] if len(sys.argv) > 1 else "main"
    users = int(sys.argv[2]) if len(sys.argv) > 2 else 40
    parts = ["main", "time", "patience", "history", "scale"] if part == "all" else part.split(",")
    os.makedirs(os.path.join(HERE, "results"), exist_ok=True)
    for p in parts:
        out = run_history(max(users // 2, 10)) if p == "history" else run_part(p, users)
        with open(os.path.join(HERE, "results", f"quick_{p}.txt"), "w", encoding="utf-8") as f:
            f.write("\n".join(out) + "\n")


if __name__ == "__main__":
    main()
