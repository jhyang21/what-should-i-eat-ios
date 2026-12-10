import os, sys, time, json
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from wsie_policy.engine import EngineConfig
from wsie_policy import quicksim as Q
from wsie_policy.catalogue import DEFAULT_ROOT


def main():
    """Usage: frontier.py [catalogue_dir|-] [users] [seed] [out.json]"""
    root = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] != "-" else DEFAULT_ROOT
    users = int(sys.argv[2]) if len(sys.argv) > 2 else 300
    cfgs = [EngineConfig(name="baseline(spec stop)")]
    for b in range(0, 7):
        cfgs.append(EngineConfig(name=f"eig+mmr b{b}", stop="budget", budget=b, min_questions=0))
        cfgs.append(EngineConfig(name=f"eig+cov b{b}", slate="coverage", stop="budget", budget=b, min_questions=0))
        if b:
            cfgs.append(EngineConfig(name=f"voi+cov b{b}", selector="voi", slate="coverage", stop="budget", budget=b))
            cfgs.append(EngineConfig(name=f"voi+cov nopace b{b}", selector="voi", slate="coverage", stop="budget",
                                     budget=b, pacing=False))
    for c in (0.002, 0.005, 0.01, 0.02):
        cfgs.append(EngineConfig(name=f"voi+cov cost{c}", selector="voi", slate="coverage", stop="cost",
                                 cost_per_second=c, min_questions=1))
    t = time.time()
    res = Q.run(root, cfgs, users=users, seed=int(sys.argv[3]) if len(sys.argv) > 3 else 1)
    print('time', time.time() - t)
    out = {}
    for c, r in zip(cfgs, res):
        s = Q.summarise(r)
        d = Q.paired_diff(res[0], r)
        out[c.name] = {**s, "any_vs_base": d}
        print(f"{c.name:28s} top {s['top']:.3f} any {s['any']:.3f} q {s['q_mean']:.2f} med {s['q_median']} "
              f"sec {s['sec_mean']:.1f}  d_any {d[0]:+.3f} [{d[1]:+.3f},{d[2]:+.3f}]")
    if len(sys.argv) > 4:
        with open(sys.argv[4], "w") as f:
            json.dump(out, f, indent=1)


if __name__ == "__main__":
    main()
