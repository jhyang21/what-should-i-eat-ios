"""Cost of the personal engine's extra work, in Python, plus an operation
count for the Swift port.

    python -I -B bench_time.py
"""

from __future__ import annotations

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from wsie_personal import catalogue, provenance
from wsie_personal import events as ev
from wsie_personal.baseline import BaselineEngine
from wsie_personal.personal import PersonalEngine

CUISINES = ["thai", "korean", "italian", "mexican", "indian", "japanese"]


def long_log(cat, sessions):
    hist = []
    for s in range(sessions):
        c = CUISINES[s % len(CUISINES)]
        pool = [i for i in range(cat.n) if c in cat.cuisines_of[i]]
        t = 2 * 1440 + s * 1440 + (19 * 60 if s % 2 else 12 * 60 + 30)
        d = pool[(s * 7) % len(pool)]
        for x in [d] + [(d + k * 37) % cat.n for k in (1, 2, 3)]:
            hist.append(ev.Event(x, ev.IMPRESSION, t, None, "instant", s + 1))
        hist.append(ev.Event(d, ev.ACCEPTED, t + 1, None, "instant", s + 1))
        if s % 3 == 0:
            hist.append(ev.Event((d + 37) % cat.n, ev.REJECTED, t + 1, None, "instant", s + 1))
    return hist


def ms(fn, reps=5):
    best = None
    for _ in range(reps):
        t0 = time.perf_counter()
        fn()
        dt = (time.perf_counter() - t0) * 1000
        best = dt if best is None else min(best, dt)
    return best


def main():
    cat = catalogue.load()
    allowed = [True] * cat.n
    lines = ["# bench_time  " + str(provenance.stamp()), "Python 3, best of 5, one process (ms)"]
    for n in (10, 100, 300):
        hist = long_log(cat, n)
        now = hist[-1].t + 1440
        rebuild = ms(lambda: PersonalEngine(cat).prior(now, hist))
        e = PersonalEngine(cat)
        e.prior(now - 1, hist[:-6])
        inc = ms(lambda: (e.prior(now, hist)))
        inst = ms(lambda: e.instant(now, hist, allowed, 1))
        base = ms(lambda: BaselineEngine(cat).prior(now, hist))
        bi = ms(lambda: BaselineEngine(cat).instant(now, hist, allowed, 1))
        m = PersonalEngine(cat).with_config(mix=True, wildcard="baseline")
        m.prior(now - 1, hist[:-6])
        mixed = ms(lambda: m.prior(now, hist))
        lines.append("%3d sessions: personal rebuild %.1f, prior (state cached) %.1f, instant %.1f | "
                     "baseline prior %.1f, instant %.1f | mix prior (state cached) %.1f"
                     % (n, rebuild, inc, inst, base, bi, mixed))
    F = PersonalEngine(cat).F
    nnz = sum(len(x) for x in F.x) + 4 * cat.n
    lines.append("Operation count: one scoring pass = %d multiply-adds (%d dishes x %.1f features); "
                 "one learning step = 2 passes + %d exp; a rebuild = sessions x (1 + rejects) steps."
                 % (nnz, cat.n, nnz / cat.n, cat.n))
    text = "\n".join(lines)
    print(text)
    with open(os.path.join("results", "bench_time.txt"), "w", encoding="utf-8") as f:
        f.write(text + "\n")


if __name__ == "__main__":
    main()
