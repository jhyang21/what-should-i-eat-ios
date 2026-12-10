"""Prototype runs before the shared harness. Every number is PROVISIONAL.

    python -I -B run_proto.py [users] [factory] [presets csv] [family] [time model]

family: kernel (the engine's own model run backwards) | structured |
attribute | idiosyncratic (bayes/persona.py). Time model: bench | flat |
slow_lists (bayes/proto_sim.py).
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.dirname(HERE)]   # bayes/ and research/engine-next (bench)

from bayes import factories, proto_sim  # noqa: E402


def arg(i, default):
    return sys.argv[i] if len(sys.argv) > i and sys.argv[i] else default


if __name__ == "__main__":
    users = int(arg(1, "600"))
    fac = getattr(factories, arg(2, "baseline_only"))
    presets = tuple(arg(3, "").split(",")) if arg(3, "") else ()
    family, tm = arg(4, "kernel"), arg(5, "bench")
    print(f"PROVISIONAL prototype sim: family={family} time={tm} presets={','.join(presets) or '-'} users={users}")
    rows = proto_sim.run(fac, users=users, presets=presets, family=family, time_model=tm)
    s = proto_sim.summarise(rows)
    proto_sim.show(s)
    names = list(s)
    for b in names[1:]:
        for key, lab in ((4, "top1"), (5, "top4")):
            m, h = proto_sim.paired_diff(rows, names[0], b, key)
            print(f"  {b} - {names[0]} {lab}: {m*100:+.1f} +- {h*100:.1f}")
