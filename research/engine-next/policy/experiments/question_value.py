"""Value of each question, existing and generated, at the states real
sessions reach.

States: the posteriors met by the VOI + coverage engine (budget 5, bank
questions only) on simulated users, at every step. At each state every
question whose axis is still open is scored by
- VOI: gain in P(slate of 4 holds an acceptable dish), and VOI per second;
- EIG: information about the single dish, in bits.
A question's value is its mean over the states where it could be asked,
plus how often it would be the best choice by VOI per second.

Usage: question_value.py [users] [seed] [out.json]
"""
import json
import os
import random
import sys
import time
from concurrent.futures import ProcessPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from wsie_policy import model as M  # noqa: E402
from wsie_policy import questions_gen as G  # noqa: E402
from wsie_policy.catalogue import DEFAULT_ROOT, Catalogue, log_prior, normalise  # noqa: E402
from wsie_policy.engine import Engine, EngineConfig  # noqa: E402
from wsie_policy.quicksim import random_context  # noqa: E402
from wsie_policy.slate import Kernel  # noqa: E402
from wsie_policy.users import TRAIN, SpecUser, draw  # noqa: E402

_G = {}


def _init():
    cat = Catalogue(DEFAULT_ROOT)
    cat.sim_matrix()
    k = Kernel(cat, "hard")
    _G["cat"] = cat
    _G["run"] = Engine(cat, EngineConfig(selector="voi", slate="coverage", stop="budget", budget=5), k)
    _G["all"] = Engine(cat, EngineConfig(questions=cat.questions + G.candidates(cat)), k)


def one(args):
    u, seed = args
    cat, eng, big = _G["cat"], _G["run"], _G["all"]
    rng = random.Random(seed * 1_000_003 + u)
    ctx = random_context(rng)
    lp = log_prior(cat, ctx)
    allowed = list(range(len(cat)))
    t = draw(normalise(lp, allowed), rng)
    user = SpecUser(cat, t, TRAIN, random.Random(rng.getrandbits(64)))
    s = eng.session(ctx, allowed, rng.getrandbits(64), lp)
    out = []
    while True:
        p, sup = s.posterior(), s.live()
        base = s.value(p, sup)
        row = {"step": len(s.asked), "base": base, "q": {}}
        for cq in big.bank:
            if cq.axis in s.spent:
                continue
            pl = M.dynamic_plan(cq, p, sup, big.n) if cq.q.dynamic else M.static_plan(cq)
            if pl is None:
                continue
            v = s.voi(pl, p, sup, base)
            row["q"][cq.id] = (v, v / pl.seconds, M.eig(p, sup, pl.rows, pl.ent), pl.seconds)
        out.append(row)
        kind, x = s.next()
        if kind != "ask":
            break
        s.answer(user.answer(x.cq.q, x.options))
    return out


def main():
    users = int(sys.argv[1]) if len(sys.argv) > 1 else 120
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 11
    t0 = time.time()
    with ProcessPoolExecutor(max(1, (os.cpu_count() or 2) - 2), initializer=_init) as ex:
        states = [r for part in ex.map(one, [(u, seed) for u in range(users)]) for r in part]
    cat = Catalogue(DEFAULT_ROOT)
    bank_ids = {q.id for q in cat.questions}
    agg = {}
    for st in states:
        best = max(st["q"].items(), key=lambda kv: kv[1][1])[0] if st["q"] else None
        best_bank = max(((k, v) for k, v in st["q"].items() if k in bank_ids), key=lambda kv: kv[1][1])[0]
        for qid, (v, vs, e, sec) in st["q"].items():
            a = agg.setdefault(qid, {"n": 0, "voi": 0.0, "voi_s": 0.0, "eig": 0.0, "best": 0, "best_bank": 0,
                                     "sec": sec})
            a["n"] += 1
            a["voi"] += v
            a["voi_s"] += vs
            a["eig"] += e
            a["best"] += qid == best
            a["best_bank"] += qid == best_bank
    rows = []
    for qid, a in agg.items():
        n = a["n"]
        rows.append({"id": qid, "bank": qid in bank_ids, "states": n, "voi": a["voi"] / n,
                     "voi_per_s": a["voi_s"] / n, "eig_bits": a["eig"] / n, "best_all": a["best"] / len(states),
                     "best_in_bank": a["best_bank"] / len(states), "sec": a["sec"]})
    rows.sort(key=lambda r: -r["voi_per_s"])
    print(f"states {len(states)} time {time.time() - t0:.0f}s")
    print(f"{'question':34s} bank  states  VOI(pp)  VOI/s(pp)  EIG(bit)  best%all  best%bank")
    for r in rows:
        print(f"{r['id']:34s} {'Y' if r['bank'] else ' '}   {r['states']:5d}  {100 * r['voi']:6.2f}  "
              f"{100 * r['voi_per_s']:8.3f}  {r['eig_bits']:7.3f}  {100 * r['best_all']:7.1f}  "
              f"{100 * r['best_in_bank']:7.1f}")
    if len(sys.argv) > 3:
        with open(sys.argv[3], "w") as f:
            json.dump(rows, f, indent=1)


if __name__ == "__main__":
    main()
