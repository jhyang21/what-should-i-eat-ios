"""Offline question policy tables: build per meal slot, then test against
the online rule (PROVISIONAL quick sim).

Build: for each slot, mix the priors of 32 random moments in that slot and
expand every answer path the mixture reaches with probability >= 0.1%, up
to 5 questions, recording the online VOI rule's choice. One table for the
full catalogue, one for the vegan filter.

Test, per slot, user family and case:
  none     no diet preset, prior as built
  vegan    the vegan filter (50 dishes) with the full-catalogue table
  shift    history moves the prior (one cuisine x e, one x 1/e)
Engines: baseline, online VOI + MMR slate (5 questions), table + online VOI
fallback, table + EIG fallback (phone-cheap), and in the vegan case a table
built for vegan.

Usage: policy_exp.py [USERS] [SEED] [SLOTS] [FAMILIES] [GATE bits] [CASES]   (lists: comma separated)
"""
import json
import os
import random
import sys
import time
from concurrent.futures import ProcessPoolExecutor

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
from wsie_policy import policy_table as PT  # noqa: E402
from wsie_policy import quicksim as Q  # noqa: E402
from wsie_policy.catalogue import DEFAULT_ROOT, Catalogue, log_prior  # noqa: E402
from wsie_policy.engine import Engine, EngineConfig  # noqa: E402
from wsie_policy.personas import TASTE  # noqa: E402
from wsie_policy.users import TRAIN  # noqa: E402

OUT = os.path.join(HERE, "results", "policy")
FAMILIES = {"spec-e15": TRAIN, "taste": TASTE}
# Optional gate (bits): a stored question whose EIG on the live posterior is
# below this falls back to the online rule. Set by the 5th argument.
GATE = 0.0
# The slate rule is the current MMR one: the slate ablation showed the
# coverage slate loses on the independent truth view. Tables only pick questions.
ONLINE = dict(selector="voi", slate="mmr", stop="budget", budget=5, min_questions=0)


def build_one(args):
    slot, presets, min_reach = args
    cat = Catalogue(DEFAULT_ROOT)
    cat.sim_matrix()
    rng = random.Random(sum(map(ord, slot)) + 17)   # str hash is salted per process
    lps = [log_prior(cat, Q.random_context(rng, slot)) for _ in range(32)]
    eng = Engine(cat, EngineConfig(**ONLINE))
    t0 = time.time()
    table = PT.build(eng, lps, cat.allowed(presets), selector="voi", budget=5, min_reach=min_reach)
    blob = table.to_json()
    return slot, presets, blob, time.time() - t0


def table_cfgs(tables, slot, preset_tag):
    t = PT.PolicyTable.from_json(tables[(slot, "none")], fallback="online", online_cfg="voi")
    te = PT.PolicyTable.from_json(tables[(slot, "none")], fallback="online", online_cfg="eig")
    out = [EngineConfig(name="baseline"),
           EngineConfig(name="online voi+mmr", **ONLINE),
           EngineConfig(name="table, voi fallback", policy=t, **{**ONLINE, "selector": "policy"}),
           EngineConfig(name="table, eig fallback", policy=te, **{**ONLINE, "selector": "policy"})]
    if preset_tag == "vegan":
        tv = PT.PolicyTable.from_json(tables[(slot, "vegan")], fallback="online", online_cfg="voi")
        out.append(EngineConfig(name="vegan table, voi fb", policy=tv, **{**ONLINE, "selector": "policy"}))
    if GATE:
        tg = PT.PolicyTable.from_json(tables[(slot, "none")], fallback="online", online_cfg="voi", min_eig=GATE)
        out.append(EngineConfig(name=f"table+gate{GATE}, voi fb", policy=tg, **{**ONLINE, "selector": "policy"}))
    return out


def main():
    users = int(sys.argv[1]) if len(sys.argv) > 1 else 400
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 3
    slots = (sys.argv[3] if len(sys.argv) > 3 else "lunch,dinner").split(",")
    fams = (sys.argv[4] if len(sys.argv) > 4 else "spec-e15,taste").split(",")
    global GATE
    GATE = float(sys.argv[5]) if len(sys.argv) > 5 else 0.0
    cases = (sys.argv[6] if len(sys.argv) > 6 else "none,vegan,shift").split(",")
    os.makedirs(OUT, exist_ok=True)
    jobs = [(s, p, 0.001) for s in slots for p in ((), ("vegan",))]
    tables, meta = {}, {}
    with ProcessPoolExecutor(len(jobs)) as ex:
        for slot, presets, blob, secs in ex.map(build_one, jobs):
            tag = "+".join(presets) or "none"
            tables[(slot, tag)] = blob
            meta[f"{slot}/{tag}"] = {"bytes": len(blob.encode()), "nodes": json.loads(blob)["meta"]["nodes"],
                                     "build_s": round(secs, 1)}
            with open(os.path.join(OUT, f"table_{slot}_{tag}.json"), "w") as f:
                f.write(blob)
            print(f"built {slot}/{tag}: {meta[f'{slot}/{tag}']}", flush=True)
    results = {"tables": meta, "runs": {}}
    for slot in slots:
        for fam in fams:
            for case in cases:
                presets = ("vegan",) if case == "vegan" else ()
                opts = {"slot": slot, "prior_shift": 1.0 if case == "shift" else 0.0}
                cfgs = table_cfgs(tables, slot, case)
                t0 = time.time()
                res = Q.run(DEFAULT_ROOT, cfgs, users=users, seed=seed, params=FAMILIES[fam], presets=presets,
                            opts=opts)
                print(f"\nPROVISIONAL | slot {slot} | family {fam} | case {case} | users {users} | "
                      f"{time.time() - t0:.0f}s", flush=True)
                key = f"{slot}/{fam}/{case}"
                results["runs"][key] = {}
                for c, r in zip(cfgs, res):
                    s = Q.summarise(r)
                    d = Q.paired_diff(res[1], r)
                    hits = sum(x["table_hits"] for x in r)
                    miss = sum(x["table_misses"] for x in r)
                    served = hits / (hits + miss) if hits + miss else None
                    ms = sorted(x["ms_step"] for x in r)
                    results["runs"][key][c.name] = {**s, "d_any_vs_online": d, "table_served": served,
                                                    "ms_step_median": ms[len(ms) // 2]}
                    print(f"  {c.name:22s} any {s['any']:.3f} top {s['top']:.3f} q {s['q_mean']:.2f} "
                          f"served {'-' if served is None else f'{served:.2f}'} "
                          f"ms/step {ms[len(ms) // 2]:7.2f}  d_any vs online {d[0]:+.3f} [{d[1]:+.3f},{d[2]:+.3f}]",
                          flush=True)
    tag = f"_gate{GATE}" if GATE else ""
    with open(os.path.join(OUT, f"policy_exp_s{seed}{tag}.json"), "w") as f:
        json.dump(results, f, indent=1)


if __name__ == "__main__":
    main()
