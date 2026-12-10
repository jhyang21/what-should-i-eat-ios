"""Budget frontier (PROVISIONAL quick sim): hit rate against the number of
questions for the current question rule (EIG per second) and the VOI rule,
both with the current MMR slate, plus a pacing ablation and the cost stop.

Usage: frontier.py [FAMILY] [USERS] [SEED]
Writes results/frontier/frontier_<family>_s<seed>.{txt,json}.
"""
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
from wsie_policy import quicksim as Q  # noqa: E402
from wsie_policy.catalogue import DEFAULT_ROOT  # noqa: E402
from wsie_policy.engine import EngineConfig  # noqa: E402
from wsie_policy.personas import TASTE, TASTE_NOISY, TASTE_PICKY  # noqa: E402
from wsie_policy.users import TRAIN  # noqa: E402

FAMILIES = {p.name: p for p in [TRAIN, TASTE, TASTE_NOISY, TASTE_PICKY]}


def main():
    fam = FAMILIES[sys.argv[1] if len(sys.argv) > 1 else "taste"]
    users = int(sys.argv[2]) if len(sys.argv) > 2 else 400
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    b = dict(stop="budget", min_questions=0)
    cfgs = [EngineConfig(name="baseline (spec stop, cap 6)")]
    for n in range(1, 7):
        cfgs.append(EngineConfig(name=f"eig+mmr b{n}", budget=n, **b))
        cfgs.append(EngineConfig(name=f"voi+mmr b{n}", selector="voi", budget=n, **b))
        cfgs.append(EngineConfig(name=f"voi+mmr nopace b{n}", selector="voi", budget=n, pacing=False, **b))
    for c in (0.005, 0.01):
        cfgs.append(EngineConfig(name=f"voi+mmr cost{c}", selector="voi", stop="cost", cost_per_second=c,
                                 min_questions=1))
    t0 = time.time()
    res = Q.run(DEFAULT_ROOT, cfgs, users=users, seed=seed, params=fam)
    lines = [f"PROVISIONAL quick sim | frontier | family {fam.name} | users {users} | seed {seed} | "
             f"{time.time() - t0:.0f}s"]
    out = {}
    for c, r in zip(cfgs, res):
        s = Q.summarise(r)
        d = Q.paired_diff(res[0], r)
        out[c.name] = {**s, "d_any_vs_baseline": d}
        lines.append(f"{c.name:28s} top {s['top']:.3f} any {s['any']:.3f} q {s['q_mean']:.2f} "
                     f"sec {s['sec_bench']:5.1f}  d_any {d[0]:+.3f} [{d[1]:+.3f},{d[2]:+.3f}]")
    print("\n".join(lines))
    od = os.path.join(HERE, "results", "frontier")
    os.makedirs(od, exist_ok=True)
    with open(os.path.join(od, f"frontier_{fam.name}_s{seed}.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    with open(os.path.join(od, f"frontier_{fam.name}_s{seed}.json"), "w") as f:
        json.dump(out, f, indent=1)


if __name__ == "__main__":
    main()
