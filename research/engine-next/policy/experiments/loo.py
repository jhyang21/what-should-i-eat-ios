"""End-to-end value of questions: drop or add questions and measure the hit
rate (PROVISIONAL quick sim). Complements question_value.py, which scores
questions one step ahead under the engine's own model.

Rows: the full bank; each of the five most-chosen bank questions dropped
alone; the twelve "nearly useless" questions dropped together; the three
best generated questions added. Every row runs under the current engine
(baseline, cap 6) and the VOI engine (5 questions, MMR slate).

Usage: loo.py [FAMILY] [USERS] [SEED]
"""
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
from wsie_policy import quicksim as Q  # noqa: E402
from wsie_policy import questions_gen as G  # noqa: E402
from wsie_policy.catalogue import DEFAULT_ROOT, Catalogue  # noqa: E402
from wsie_policy.engine import EngineConfig  # noqa: E402
from wsie_policy.personas import TASTE, TASTE_NOISY, TASTE_PICKY  # noqa: E402
from wsie_policy.users import TRAIN  # noqa: E402

FAMILIES = {p.name: p for p in [TRAIN, TASTE, TASTE_NOISY, TASTE_PICKY]}
TOP5 = ["hands_or_fork", "pick_cuisine", "meat_or_veggie", "meal_or_bite", "sweet_or_savory"]
USELESS = ["want_salad", "want_treat", "fast_or_wait", "affordable_or_treat", "want_new", "want_fast",
           "want_seafood", "want_spicy", "want_share", "want_comfort", "saucy_or_dry", "solo_or_share"]
ADD = ["gen_family5", "gen_cuisineFamily_american", "gen_format_plate"]


def rows(cat):
    bank = cat.questions
    gen = {q.id: q for q in G.candidates(cat)}
    out = [("full bank", bank)]
    out += [(f"- {q}", [x for x in bank if x.id != q]) for q in TOP5]
    out.append(("- 12 weakest", [x for x in bank if x.id not in USELESS]))
    out.append(("+ 3 generated", bank + [gen[q] for q in ADD]))
    out.append(("- 12 weakest + 3 gen", [x for x in bank if x.id not in USELESS] + [gen[q] for q in ADD]))
    return out


def main():
    fam = FAMILIES[sys.argv[1] if len(sys.argv) > 1 else "taste"]
    users = int(sys.argv[2]) if len(sys.argv) > 2 else 400
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    cat = Catalogue(DEFAULT_ROOT)
    ids = {q.id for q in cat.questions}
    assert set(TOP5) <= ids and set(USELESS) <= ids, "question ids drifted from the catalogue"
    b5 = dict(stop="budget", budget=5, min_questions=0, selector="voi", slate="mmr")
    cfgs, labels = [], []
    for label, qs in rows(cat):
        cfgs.append(EngineConfig(name=f"baseline | {label}", questions=qs))
        cfgs.append(EngineConfig(name=f"voi+mmr-b5 | {label}", questions=qs, **b5))
        labels += [("baseline", label), ("voi+mmr-b5", label)]
    t0 = time.time()
    res = Q.run(DEFAULT_ROOT, cfgs, users=users, seed=seed, params=fam, second_slate=True)
    print(f"PROVISIONAL quick sim | question drop/add | family {fam.name} | users {users} | seed {seed} | "
          f"{time.time() - t0:.0f}s")
    out = {"family": fam.name, "users": users, "seed": seed, "rows": {}}
    ref = {"baseline": res[0], "voi+mmr-b5": res[1]}
    for (eng, label), c, r in zip(labels, cfgs, res):
        s = Q.summarise(r)
        d = Q.paired_diff(ref[eng], r)
        out["rows"][c.name] = {**s, "d_any_vs_full": d}
        print(f"  {c.name:38s} any {s['any']:.3f} any2 {s['any2']:.3f} q {s['q_mean']:.2f} "
              f"sec {s['sec_bench']:5.1f}  d_any vs full bank {d[0]:+.3f} [{d[1]:+.3f},{d[2]:+.3f}]", flush=True)
    os.makedirs(os.path.join(HERE, "results", "loo"), exist_ok=True)
    with open(os.path.join(HERE, "results", "loo", f"loo_{fam.name}_s{seed}.json"), "w") as f:
        json.dump(out, f, indent=1)


if __name__ == "__main__":
    main()
