"""Main comparison on the quick sim (PROVISIONAL: not the bench's numbers).

Engines (all start from the same prior and the same diet filter):
  baseline        the current engine: EIG/s, spec pacing, spec stop (cap 6), MMR slate
  baseline-b5     the same rule held to 5 questions
  eig+cov-b5      current question rule, coverage slate
  voi+cov-b5      VOI on the slate objective, coverage slate, 5 questions
  voi+cov-b5-flat the same, but the engine prices every screen alike
  voi+cov+gen-b5  plus the generated questions (cuisine list, field yes/no)
  voi+cov+gen-b4  the same at 4 questions (a 5th interaction left for "none of these")
Every engine also gets one "none of these" round after a miss (any2).

Usage: compare.py FAMILY [PRESET|-] [USERS] [SEED] [OUT_PREFIX] [SET]
SET: main (default), slate (`slate_ablation`) or refine (`refine_trade`).
FAMILY: spec-e15 spec-e05 spec-e25 noisy strict-accept loose-accept taste taste-noisy taste-picky
"""
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from wsie_policy import quicksim as Q  # noqa: E402
from wsie_policy import questions_gen as G  # noqa: E402
from wsie_policy.catalogue import DEFAULT_ROOT, Catalogue  # noqa: E402
from wsie_policy.engine import EngineConfig  # noqa: E402
from wsie_policy.personas import TASTE, TASTE_NOISY, TASTE_PICKY  # noqa: E402
from wsie_policy.users import TEST, TRAIN  # noqa: E402

FAMILIES = {p.name: p for p in [TRAIN, *TEST, TASTE, TASTE_NOISY, TASTE_PICKY]}


def slate_ablation(cat):
    """Separate the question rule from the slate rule, and the engine's
    hard similarity kernel (sim >= 0.8) from a soft one (logistic, width .03)."""
    b5 = dict(stop="budget", budget=5, min_questions=0)
    return [
        EngineConfig(name="baseline"),
        EngineConfig(name="baseline-b5", **b5),
        EngineConfig(name="voi+mmr-b5", selector="voi", slate="mmr", **b5),
        EngineConfig(name="voi+cov-b5", selector="voi", slate="coverage", **b5),
        EngineConfig(name="voi(soft)+mmr-b5", selector="voi", slate="mmr", kernel="soft", **b5),
        EngineConfig(name="voi(soft)+cov(soft)-b5", selector="voi", slate="coverage", kernel="soft", **b5),
        EngineConfig(name="eig+cov(soft)-b5", slate="coverage", kernel="soft", **b5),
    ]


def refine_trade(cat):
    """Questions versus a "none of these" round: is a 4th or 5th question
    worth more than a second slate after a rejection? Read `any` at budget k
    against `any2` at budget k - 1."""
    b = dict(stop="budget", min_questions=0)
    out = [EngineConfig(name="baseline"), EngineConfig(name="baseline-b5", budget=5, **b)]
    for n in (3, 4, 5):
        out.append(EngineConfig(name=f"eig+mmr-b{n}", budget=n, **b))
        out.append(EngineConfig(name=f"voi+mmr-b{n}", selector="voi", budget=n, **b))
    return out


SETS = {"main": None, "slate": slate_ablation, "refine": refine_trade}


def configs(cat):
    gen = cat.questions + G.candidates(cat)
    voi = dict(selector="voi", slate="coverage", stop="budget")
    return [
        EngineConfig(name="baseline"),
        EngineConfig(name="baseline-b5", stop="budget", budget=5, min_questions=0),
        EngineConfig(name="eig+cov-b5", slate="coverage", stop="budget", budget=5, min_questions=0),
        EngineConfig(name="voi+cov-b5", budget=5, **voi),
        EngineConfig(name="voi+cov-b5-flat", budget=5, time_model="flat", **voi),
        EngineConfig(name="voi+cov+gen-b5", budget=5, questions=gen, **voi),
        EngineConfig(name="voi+cov+gen-b4", budget=4, questions=gen, **voi),
    ]


def main():
    fam = FAMILIES[sys.argv[1]]
    presets = () if len(sys.argv) < 3 or sys.argv[2] == "-" else tuple(sys.argv[2].split("+"))
    users = int(sys.argv[3]) if len(sys.argv) > 3 else 400
    seed = int(sys.argv[4]) if len(sys.argv) > 4 else 1
    cat = Catalogue(DEFAULT_ROOT)
    build = SETS.get(sys.argv[6]) if len(sys.argv) > 6 else None
    cfgs = (build or configs)(cat)   # every set keeps baseline, baseline-b5 first
    t0 = time.time()
    res = Q.run(DEFAULT_ROOT, cfgs, users=users, seed=seed, params=fam, presets=presets, second_slate=True)
    print(f"PROVISIONAL quick sim | family {fam.name} | presets {presets or 'none'} | users {users} | "
          f"seed {seed} | {time.time() - t0:.0f}s")
    print(f"{'engine':18s} {'top':>5s} {'any':>5s} {'any2':>5s} {'q':>4s} {'med':>3s} "
          f"{'s.bench':>7s} {'s.flat':>6s} {'s.hick':>6s} {'hit<=12.5s b/f/h':>16s}  d_any vs baseline [95% CI]")
    out = {"family": fam.name, "presets": presets, "users": users, "seed": seed, "engines": {}}
    for c, r in zip(cfgs, res):
        s = Q.summarise(r)
        d = Q.paired_diff(res[0], r)
        d2 = Q.paired_diff(res[0], r, "any2")
        d5 = Q.paired_diff(res[1], r)   # equal budget: against baseline-b5
        out["engines"][c.name] = {**s, "d_any": d, "d_any2": d2, "d_any_vs_b5": d5}
        print(f"{c.name:18s} {s['top']:5.3f} {s['any']:5.3f} {s['any2']:5.3f} {s['q_mean']:4.2f} {s['q_median']:3d} "
              f"{s['sec_bench']:7.1f} {s['sec_flat']:6.1f} {s['sec_hick']:6.1f} "
              f"{s['hit12_bench']:.2f}/{s['hit12_flat']:.2f}/{s['hit12_hick']:.2f}  "
              f"{d[0]:+.3f} [{d[1]:+.3f},{d[2]:+.3f}]")
    if len(sys.argv) > 5:
        with open(sys.argv[5] + ".json", "w") as f:
            json.dump(out, f, indent=1)


if __name__ == "__main__":
    main()
