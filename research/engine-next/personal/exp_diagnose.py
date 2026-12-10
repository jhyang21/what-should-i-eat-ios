"""Experiment 1: why the current taste model shows no lift.

Reproduces `runLearning` from `Sim.swift` (spec section 7, "Learning: lift
after 10 sessions") on the full 419-dish catalogue, then flips one part of
the engine at a time. Each user plays 10 guided sessions with feedback, then
5 paired trials: the same moment, target and answer stream, once with the
history and once cold. Lift = with − cold, primary in A(t).

    python -B exp_diagnose.py [users] [variant ...]
"""

from __future__ import annotations

import math
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # `python -I` drops the script folder

from wsie_personal import catalogue
from wsie_personal import events as ev
from wsie_personal.baseline import BaselineEngine, context_logprior
from wsie_personal.personal import PersonalEngine
from wsie_personal.rng import SplitMix64, derive
from wsie_personal.simuser import ACCEPT_SIM, Answerer, softmax
from wsie_personal.stats import fmt, mean_ci, pool_map
from wsie_personal.timectx import LocalTime

SEED = 42
OUT = "results/diagnose_spec.txt"

VARIANTS = {
    "shipped": {},
    "rep_off": {"rep_off": True},
    "taste_off": {"taste_off": True},
    "sum": {"feature_sum": True},
    "no_impr_den": {"impressions_in_den": False},
    "x3": {"taste_scale": 3.0, "clip": 3.6},
    "sum_rep_off": {"feature_sum": True, "rep_off": True},
    "oracle": {"oracle": 1.0},
    "oracle_rep_off": {"oracle": 1.0, "rep_off": True},
    "oracle_half": {"oracle": 0.5},
    # The personal engine (personal.py) on the same users.
    "personal": {"personal": {}},
    "personal_no_rf": {"personal": {"use_rf": False}},
    "personal_shown": {"personal": {"choice_set_guided": "shown"}},
    "personal_reject_state": {"personal": {"reject_mode": "state"}},
}


class Engine(BaselineEngine):
    """The baseline, optionally with the user's true taste added (oracle)."""

    def __init__(self, cat, oracle=None, **kw):
        eng = BaselineEngine(cat).with_config(**kw) if kw else BaselineEngine(cat)
        super().__init__(cat, eng.cfg)
        self.oracle = oracle

    def prior(self, now, history, south=False):
        lp, h = super().prior(now, history, south)
        if self.oracle is not None and history:
            lp = [x + o for x, o in zip(lp, self.oracle)]
        return lp, h


def cold_probs(cat, now):
    lp, _, _ = context_logprior(cat, LocalTime(now))
    return softmax(lp)


def run_user(args):
    u, variant, users_seed = args
    cat = catalogue.load()
    spec = dict(VARIANTS[variant])
    o_scale = spec.pop("oracle", None)
    pers = spec.pop("personal", None)
    rng = SplitMix64(derive(users_seed, 3_000_000 + u))
    taste = {c: (rng.next_double() * 2 - 1) * 1.5 for c in cat.cuisine_ids}
    liking = [sum(taste[c] for c in cat.cuisines_of[i]) / max(1, len(cat.cuisines_of[i])) for i in range(cat.n)]
    if pers is not None:
        eng = PersonalEngine(cat).with_config(**pers)
        cold_eng = PersonalEngine(cat).with_config(**pers)
    else:
        eng = Engine(cat, [o_scale * x for x in liking] if o_scale is not None else None, **spec)
        cold_eng = eng
    allowed = [True] * cat.n
    day = rng.next_int(365)
    now = day * 1440 + rng.next_int(1440)
    history = []
    sess = 0
    prev = None
    for k in range(10):
        now_k = (now // 1440) * 1440 + rng.next_int(1440)
        p = cold_probs(cat, now_k)
        w = [pi * math.exp(l) for pi, l in zip(p, liking)]
        t = rng.choice_weighted(w)
        ans = Answerer(cat, t, 0.15, rng)
        res = eng.guided(now_k, history, allowed, ans, rng.next(), prev)
        prev = res.opener
        shown = res.shown
        sess += 1
        for d in shown:
            history.append(ev.Event(d, ev.IMPRESSION, now_k, None, "guided", sess))
        later = now_k + 60
        liked = next((d for d in shown if cat.sim[d][t] >= ACCEPT_SIM), None)
        if liked is not None:
            if liked != shown[0]:
                history.append(ev.Event(shown[0], ev.REJECTED, later, None, "guided", sess))
            history.append(ev.Event(liked, ev.ACCEPTED, later, None, "guided", sess))
            history.append(ev.Event(liked, ev.EATEN, later + 60, None, "guided", sess))
        else:
            history.append(ev.Event(shown[0], ev.REJECTED, later, None, "guided", sess))
        now = now_k + 1440 + rng.next_int(1440)
    with_hits, cold_hits, plift = [], [], []
    for _ in range(5):
        now_t = now + rng.next_int(1440)
        p = cold_probs(cat, now_t)
        w = [pi * math.exp(l) for pi, l in zip(p, liking)]
        t = rng.choice_weighted(w)
        useed = rng.next()
        gseed = rng.next()
        a = Answerer(cat, t, 0.15, SplitMix64(useed))
        b = Answerer(cat, t, 0.15, SplitMix64(useed))
        rw = eng.guided(now_t, history, allowed, a, gseed, prev)
        rc = cold_eng.guided(now_t, [], allowed, b, gseed, prev)
        with_hits.append(1.0 if cat.sim[rw.primary][t] >= ACCEPT_SIM else 0.0)
        cold_hits.append(1.0 if cat.sim[rc.primary][t] >= ACCEPT_SIM else 0.0)
        lw, _ = eng.prior(now_t, history)
        lc, _ = cold_eng.prior(now_t, [])
        pw = softmax(lw)[t]
        pc = softmax(lc)[t]
        plift.append(math.log(max(pw, 1e-12)) - math.log(max(pc, 1e-12)))
    n = len(with_hits)
    return {
        "lift": (sum(with_hits) - sum(cold_hits)) / n,
        "with": sum(with_hits) / n,
        "cold": sum(cold_hits) / n,
        "plift": sum(plift) / n,
    }


def main():
    users = int(sys.argv[1]) if len(sys.argv) > 1 else 200
    variants = sys.argv[2:] or list(VARIANTS)
    lines = []
    for v in variants:
        t0 = time.time()
        rs = pool_map(run_user, [(u, v, SEED) for u in range(users)])
        line = "%-16s lift %s  with %s  cold %s  prior log-lift %.3f ± %.3f  (%d users, %.0fs)" % (
            v, fmt(mean_ci([r["lift"] for r in rs])), fmt(mean_ci([r["with"] for r in rs])),
            fmt(mean_ci([r["cold"] for r in rs])), mean_ci([r["plift"] for r in rs])[0],
            mean_ci([r["plift"] for r in rs])[1], users, time.time() - t0)
        print(line, flush=True)
        with open(OUT, "a", encoding="utf-8") as f:
            f.write(line + "\n")
        lines.append(line)
    return lines


if __name__ == "__main__":
    main()
