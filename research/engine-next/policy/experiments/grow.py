"""Robustness to a larger catalogue (PROVISIONAL quick sim).

The harness has no grown catalogue yet, so this makes one: each real dish
gets K-1 variants with the same cuisines, format, proteins and ingredients
(so the diet filter treats them alike), each numeric attribute moved by one
step with probability 1/2, and popularity scaled by U(0.5, 1). This is a
stand-in for "more dishes of the kinds we already have"; it cannot test new
cuisines or new attributes.

Usage: grow.py [K] [USERS] [SEED] [FAMILY]
"""
import copy
import json
import os
import random
import sys
import time

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
from wsie_policy import quicksim as Q  # noqa: E402
from wsie_policy.catalogue import DEFAULT_ROOT, Catalogue  # noqa: E402
from wsie_policy.engine import EngineConfig  # noqa: E402
from wsie_policy.personas import TASTE, TASTE_NOISY, TASTE_PICKY  # noqa: E402
from wsie_policy.users import TRAIN  # noqa: E402

FAMILIES = {p.name: p for p in [TRAIN, TASTE, TASTE_NOISY, TASTE_PICKY]}


def grown(k: int, seed: int = 11) -> list:
    cat = Catalogue(DEFAULT_ROOT)
    rng = random.Random(seed)
    rng_attr = {a["id"]: (a["min"], a["max"]) for a in cat.attributes}
    out = list(cat.raw)
    for v in range(1, k):
        for x in cat.raw:
            y = copy.deepcopy(x)
            y["id"] = f"{x['id']}-v{v}"
            y["name"] = f"{x['name']} {v + 1}"
            for a, val in list(y["attr"].items()):
                lo, hi = rng_attr.get(a, (val, val))
                if rng.random() < 0.5:
                    y["attr"][a] = min(hi, max(lo, val + rng.choice((-1, 1))))
            y["popularity"] = float(x.get("popularity", 0.5)) * rng.uniform(0.5, 1.0)
            out.append(y)
    return out


def main():
    k = int(sys.argv[1]) if len(sys.argv) > 1 else 2
    users = int(sys.argv[2]) if len(sys.argv) > 2 else 200
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    fam = FAMILIES[sys.argv[4] if len(sys.argv) > 4 else "taste"]
    dishes = grown(k)
    b5 = dict(stop="budget", budget=5, min_questions=0)
    cfgs = [EngineConfig(name="baseline"),
            EngineConfig(name="baseline-b5", **b5),
            EngineConfig(name="voi+mmr-b5", selector="voi", slate="mmr", **b5),
            EngineConfig(name="voi+cov-b5", selector="voi", slate="coverage", **b5)]
    t0 = time.time()
    res = Q.run(DEFAULT_ROOT, cfgs, users=users, seed=seed, params=fam, dishes=dishes, second_slate=True)
    print(f"PROVISIONAL quick sim | grown catalogue x{k} ({len(dishes)} dishes) | family {fam.name} | "
          f"users {users} | seed {seed} | {time.time() - t0:.0f}s")
    out = {"k": k, "dishes": len(dishes), "family": fam.name, "users": users, "engines": {}}
    for c, r in zip(cfgs, res):
        s = Q.summarise(r)
        d = Q.paired_diff(res[0], r)
        ms = sorted(x["ms_step"] for x in r)
        out["engines"][c.name] = {**s, "d_any": d, "ms_step_median": ms[len(ms) // 2],
                                  "ms_step_p95": ms[int(len(ms) * .95)]}
        print(f"  {c.name:14s} top {s['top']:.3f} any {s['any']:.3f} any2 {s['any2']:.3f} q {s['q_mean']:.2f} "
              f"ms/step med {ms[len(ms) // 2]:8.1f} p95 {ms[int(len(ms) * .95)]:8.1f}  "
              f"d_any {d[0]:+.3f} [{d[1]:+.3f},{d[2]:+.3f}]", flush=True)
    os.makedirs(os.path.join(HERE, "results", "grow"), exist_ok=True)
    with open(os.path.join(HERE, "results", "grow", f"grow_x{k}_{fam.name}_s{seed}.json"), "w") as f:
        json.dump(out, f, indent=1)


if __name__ == "__main__":
    main()
