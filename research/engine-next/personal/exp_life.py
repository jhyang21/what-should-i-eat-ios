"""Experiment 2: long simulated lives (provisional; quick sim, not the bench).

Each `LifeUser` lives `days` days. At each meal the person forms a utility
over all dishes; their acceptable set is the dishes near their best. With
probability `app_share` the meal goes through the app (instant or guided),
otherwise it is eaten off the app (the engine never sees it). Engines see
only the event log.

All engines meet the same people with the same random streams per (person,
day, slot), so comparisons are paired by person.

    python -I -B exp_life.py <out-name> <users> <days> <params> <engine> [<engine> ...]

engine: baseline | baseline:rep_off=1 | personal | personal:use_rf=0,... | oracle | cold
params: default | key=value,...  (LifeParams fields)
"""

from __future__ import annotations

import json
import math
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # `python -I` drops the script folder

from wsie_personal import catalogue
from wsie_personal import events as ev
from wsie_personal.baseline import BaselineEngine, context_logprior
from wsie_personal import provenance
from wsie_personal.personal import PersonalEngine
from wsie_personal.rng import SplitMix64, derive
from wsie_personal.simuser import MEAL_TIMES, Answerer, LifeParams, LifeUser, softmax
from wsie_personal.stats import pool_map
from wsie_personal.timectx import LocalTime

SEED = 20261210
SLOT_ORDER = ("breakfast", "lunch", "dinner")
ANSWER_EPS = 0.10


def parse_kv(text):
    """key=value,key=value; values are JSON (lists and objects may hold
    commas) or bare strings."""
    out = {}
    if not text or text == "default":
        return out
    parts, depth, cur = [], 0, ""
    for ch in text:
        if ch in "[{":
            depth += 1
        elif ch in "]}":
            depth -= 1
        if ch == "," and depth == 0:
            parts.append(cur)
            cur = ""
        else:
            cur += ch
    parts.append(cur)
    for part in parts:
        k, v = part.split("=", 1)
        try:
            out[k] = json.loads(v)
        except ValueError:
            out[k] = v
    return out


class OracleEngine(BaselineEngine):
    """Knows the person's stable taste, staples, routines, satiation and
    every meal (also off the app); not their mood. The ceiling for any
    learner that reads only the log, and more."""

    name = "oracle"

    def __init__(self, cat):
        super().__init__(cat)
        self.user = None
        self.meals = None
        self.cfg = self.with_config(taste_off=True, rep_off=True).cfg

    def prior(self, now, history, south=False):
        lp, h = super().prior(now, history, south)
        base, _, _ = context_logprior(self.cat, LocalTime(now))
        slot = _slot_of(now)
        u = self.user.utility(base, now, slot, self.meals, _NoNoise())
        s = self.user.P.mood_sd  # the person's choice is softmax(u / mood_sd)
        return [x - b + uu / s for x, b, uu in zip(lp, base, u)], h


class _NoNoise:
    def next_double(self):
        return math.exp(-math.exp(0.0))  # Gumbel quantile 0 -> no noise


def _slot_of(now):
    m = now % 1440
    for s in SLOT_ORDER:
        a, b = MEAL_TIMES[s]
        if a - 60 <= m <= b + 60:
            return s
    return "dinner"


def make_engine(cat, spec):
    name, _, kv = spec.partition(":")
    kw = parse_kv(kv)
    if name == "baseline":
        return BaselineEngine(cat).with_config(**kw) if kw else BaselineEngine(cat)
    if name == "cold":
        return BaselineEngine(cat).with_config(taste_off=True, rep_off=False)
    if name == "personal":
        return PersonalEngine(cat).with_config(**kw) if kw else PersonalEngine(cat)
    if name == "oracle":
        return OracleEngine(cat)
    raise ValueError(spec)


def run_life(args):
    u_idx, spec, pspec, days = args
    cat = catalogue.load()
    params = LifeParams(**parse_kv(pspec))
    user_seed = derive(SEED, 10_000 + u_idx)
    user = LifeUser(cat, user_seed, params)
    eng = make_engine(cat, spec)
    if isinstance(eng, OracleEngine):
        eng.user = user
    allowed = [True] * cat.n
    history, meals = [], []
    if isinstance(eng, OracleEngine):
        eng.meals = meals
    sess = 0
    prev = None
    recs = []
    step_ms = []
    for day in range(days):
        for si, slot in enumerate(SLOT_ORDER):
            rng = SplitMix64(derive(user_seed, 1_000 + day * 8 + si))
            if rng.next_double() >= params.meals[slot]:
                continue
            a, b = MEAL_TIMES[slot]
            now = day * 1440 + a + rng.next_int(b - a)
            base, _, _ = context_logprior(cat, LocalTime(now))
            mood = SplitMix64(rng.next())
            use_app = rng.next_double() < params.app_share
            instant = rng.next_double() < user.instant_share
            s_seed = rng.next()
            a_seed = rng.next()
            fb = SplitMix64(rng.next())
            u = user.utility(base, now, slot, meals, mood)
            acc = user.acceptable(u, allowed)
            accs = set(acc)
            target = acc[0]
            if not use_app:
                meals.append((target, now))
                continue
            sess += 1
            t0 = time.perf_counter()
            if instant:
                res = eng.instant(now, history, allowed, s_seed)
            else:
                ans = Answerer(cat, target, ANSWER_EPS, SplitMix64(a_seed))
                res = eng.guided(now, history, allowed, ans, s_seed, prev)
                prev = res.opener
            step_ms.append((time.perf_counter() - t0) * 1000)
            shown = res.shown
            hit = next((d for d in shown if d in accs), None)
            # Prior quality: engine probability mass on the acceptable set.
            lp, _ = eng.prior(now, history)
            p = softmax(lp)
            mass = sum(p[i] for i in acc)
            recs.append((sess, 1 if instant else 0, 1 if hit is not None else 0,
                         1 if shown[0] in accs else 0, round(res.seconds, 2), res.questions,
                         1 if (res.wildcard is not None and res.wildcard in accs) else 0,
                         1 if res.wildcard is not None else 0, round(mass, 5), len(acc), day))
            mode = "instant" if instant else "guided"
            for d in shown:
                history.append(ev.Event(d, ev.IMPRESSION, now, slot, mode, sess))
            if hit is not None:
                history.append(ev.Event(hit, ev.ACCEPTED, now + 1, slot, mode, sess))
                if fb.next_double() < 0.6:
                    history.append(ev.Event(hit, ev.DIRECTIONS, now + 2, slot, mode, sess))
                if fb.next_double() < 0.1:
                    history.append(ev.Event(hit, ev.SAVED, now + 2, slot, mode, sess))
                if fb.next_double() < 0.4:
                    history.append(ev.Event(hit, ev.EATEN, now + 90, slot, mode, sess))
                meals.append((hit, now))
            else:
                if fb.next_double() < 0.5:
                    history.append(ev.Event(shown[0], ev.REJECTED, now + 1, slot, mode, sess))
                meals.append((target, now))
    return {"user": u_idx, "recs": recs, "ms": sorted(step_ms)[len(step_ms) // 2] if step_ms else 0,
            "ms_max": max(step_ms) if step_ms else 0, "drift_day": user.drift_day}


def main():
    out, users, days, pspec = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
    engines = sys.argv[5:]
    os.makedirs("results", exist_ok=True)
    path = os.path.join("results", out + ".json")
    data = {}
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    data.setdefault("meta", {"users": users, "days": days, "params": pspec, "seed": SEED})
    meta = data["meta"]
    if (meta["users"], meta["days"], meta["params"], meta["seed"]) != (users, days, pspec, SEED):
        sys.exit("results/%s.json was made with other users, days, family or seed; use a new name" % out)
    stamp = provenance.stamp()
    for spec in engines:
        meta.setdefault("runs", {})[spec] = stamp
        t0 = time.time()
        rs = pool_map(run_life, [(u, spec, pspec, days) for u in range(users)])
        data[spec] = rs
        print("%s: %d users in %.0fs" % (spec, users, time.time() - t0), flush=True)
        with open(path, "w", encoding="utf-8") as f:
            json.dump(data, f, separators=(",", ":"))


if __name__ == "__main__":
    main()
