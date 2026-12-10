"""Prototype simulation loop (before the shared harness). Paired seeds:
user u gets the same context, target and answer noise stream under every
engine, so differences are paired.
"""
from __future__ import annotations

import math
import random
import statistics
import sys
import time
from concurrent.futures import ProcessPoolExecutor

from .context import allowed, log_prior, normalise_log, slot_fit, slot_weights
from .persona import PersonaUser
from .questions import NEUTRAL
from .simuser import SimUser, random_context

# Time models for the person's real seconds (the engine always plans with
# bench/costs.py). A ranking that flips between them is not trusted.
TIME_MODELS = {
    "bench": {"pair": (2.0, 0), "ternary": (2.5, 0), "multi": (2.0, 0.5), "free_choice": (2.0, 0.4),
              "dish_pick": (1.0, 0.8)},
    "flat": {"pair": (2.0, 0), "ternary": (2.5, 0), "multi": (4.0, 0), "free_choice": (4.0, 0),
             "dish_pick": (4.0, 0)},
    "slow_lists": {"pair": (2.0, 0), "ternary": (2.5, 0), "multi": (2.0, 0.9), "free_choice": (2.0, 0.8),
                   "dish_pick": (1.0, 1.5)},
}


def _words(text) -> int:
    return len([w for w in str(text or "").replace("_", " ").split() if w])


def harness_seconds(asked, model: str) -> float:
    """Approximation of the harness word-count time model (bench/costs.py, fast/middle/slow):
    tap + seconds per word read + Hick-Hyman choice. Prompts are not kept here,
    so a prompt counts as 6 words and a neutral option as 2."""
    import math
    from bench.costs import TIME_MODELS as HT
    m = HT[model]
    if asked.kind == "cards":
        dishes = _G["shared"].cat.dishes
        words = 6 + 2 + sum(_words(dishes[i].name) for i in asked.cards)
        weighed = len(asked.cards)
    else:
        cq = asked.cq
        words, weighed = 6, 0
        for k in asked.options:
            if cq.roles[k] in NEUTRAL:
                words += 2
            else:
                words += _words(cq.phrases[k] or cq.option_ids[k])
                weighed += 1
        if cq.kind == "ternary":
            weighed = 2
    return m["tap"] + m["word"] * words + m["bit"] * math.log2(max(weighed, 1) + 1)


def true_seconds(asked, model: str) -> float:
    if model.startswith("h_"):
        return harness_seconds(asked, model[2:])
    if asked.kind == "cards":
        kind, shown = "dish_pick", len(asked.cards)
    else:
        kind, shown = asked.cq.kind, sum(asked.cq.roles[k] not in NEUTRAL for k in asked.options)
    fixed, per = TIME_MODELS[model][kind]
    return fixed + per * shown

_G: dict = {}


def _init(factory, cat_source, presets, family="kernel", time_model="bench"):
    from .catalogue import Catalogue
    from .baseline import Shared
    cat = Catalogue.load(cat_source)
    sh = Shared(cat)
    _G["shared"] = sh
    _G["engines"] = factory(sh)
    _G["presets"] = presets
    _G["family"] = family
    _G["time_model"] = time_model


def run_user(u: int, seed: int) -> list[tuple]:
    sh = _G["shared"]
    cat = sh.cat
    out = []
    base = random.Random((seed << 20) ^ u)
    ctx = random_context(base, _G["presets"])
    eps = [0.05, 0.15, 0.25][u % 3]
    lp = log_prior(cat, ctx)
    ok = allowed(cat, ctx.presets)
    p = normalise_log([lp[i] if ok[i] else -math.inf for i in range(cat.n)])
    if sum(p) == 0:
        return out
    r = base.random()
    acc, t = 0.0, None
    for i in range(cat.n):
        acc += p[i]
        if r < acc:
            t = i
            break
    if t is None:
        t = max(i for i in range(cat.n) if ok[i])
    user_seed = base.getrandbits(64)
    eng_seed = base.getrandbits(64)
    family = _G["family"]
    sw = slot_weights(ctx)
    for eng in _G["engines"]:
        if family == "kernel":
            user = SimUser(cat, t, eps, random.Random(user_seed), sh.sim)
        else:
            user = PersonaUser(cat, ok, family, eps, random.Random(user_seed), lambda d: slot_fit(d, sw))
        t0 = time.perf_counter()
        st = eng.start(ctx, eng_seed)
        step_ms = [(time.perf_counter() - t0) * 1000]
        n_q, secs = 0, 0.0
        while st.pending is not None:
            k = user.answer(st.pending)
            secs += true_seconds(st.pending, _G["time_model"])
            n_q += 1
            t0 = time.perf_counter()
            st = eng.answer(st, k)
            step_ms.append((time.perf_counter() - t0) * 1000)
            if n_q > 20:
                break
        slate = eng.recommend(st)
        hit1 = user.accepts(slate[0])
        hit4 = any(user.accepts(d) for d in slate)
        out.append((eng.name, u % 3, n_q, secs, hit1, hit4, max(step_ms)))
    return out


def _chunk(args):
    lo, hi, seed = args
    rows = []
    for u in range(lo, hi):
        rows.extend(run_user(u, seed))
    return rows


def run(factory, users: int = 600, seed: int = 42, cat_source=None, presets=(), workers: int = 12,
        family: str = "kernel", time_model: str = "bench"):
    step = max(1, users // (workers * 4))
    chunks = [(lo, min(users, lo + step), seed) for lo in range(0, users, step)]
    rows = []
    with ProcessPoolExecutor(workers, initializer=_init, initargs=(factory, cat_source, presets, family, time_model)) as ex:
        for r in ex.map(_chunk, chunks):
            rows.extend(r)
    return rows


def summarise(rows) -> dict:
    by: dict = {}
    for name, e, nq, secs, h1, h4, ms in rows:
        by.setdefault(name, []).append((e, nq, secs, h1, h4, ms))
    out = {}
    for name, xs in by.items():
        n = len(xs)
        h1 = sum(x[3] for x in xs) / n
        h4 = sum(x[4] for x in xs) / n
        qs = sorted(x[1] for x in xs)
        out[name] = {
            "n": n, "top1": h1, "top4": h4,
            "top1_ci": 1.96 * math.sqrt(h1 * (1 - h1) / n), "top4_ci": 1.96 * math.sqrt(h4 * (1 - h4) / n),
            "q_median": qs[(n - 1) // 2], "q_p90": qs[min(n - 1, int(n * 0.9))],
            "secs_mean": statistics.mean(x[2] for x in xs),
            "cap_share": sum(1 for x in xs if x[1] >= 6) / n,
            "ms_p50": sorted(x[5] for x in xs)[(n - 1) // 2],
            "top4_15s": sum(1 for x in xs if x[4] and x[2] <= 15.0) / n,
            # patience curve: success when patience is 8 / 30 s (no "show me now" fallback)
            "top4_8s": sum(1 for x in xs if x[4] and x[2] <= 8.0) / n,
            "top4_30s": sum(1 for x in xs if x[4] and x[2] <= 30.0) / n,
        }
    return out


def paired_diff(rows, a: str, b: str, key: int = 4) -> tuple[float, float]:
    """Mean paired difference (b − a) in hit rate and its 95% half-width."""
    ra = [r for r in rows if r[0] == a]
    rb = [r for r in rows if r[0] == b]
    d = [int(y[key]) - int(x[key]) for x, y in zip(ra, rb)]
    m = statistics.mean(d)
    s = statistics.pstdev(d) / math.sqrt(len(d))
    return m, 1.96 * s


def show(summary: dict, file=sys.stdout):
    print(f"{'engine':28s} {'n':>5s} {'top1':>12s} {'top4':>12s} {'q_med':>5s} {'q_p90':>5s} {'cap%':>5s} {'secs':>5s} {'ms':>6s} {'t4@15s':>6s} {'t4@8s':>6s} {'t4@30s':>6s}", file=file)
    for name, s in summary.items():
        print(f"{name:28s} {s['n']:5d} {s['top1']*100:6.1f}+-{s['top1_ci']*100:4.1f} {s['top4']*100:6.1f}+-{s['top4_ci']*100:4.1f} "
              f"{s['q_median']:5d} {s['q_p90']:5d} {s['cap_share']*100:5.0f} {s['secs_mean']:5.1f} {s['ms_p50']:6.1f} {s['top4_15s']*100:6.1f} {s['top4_8s']*100:6.1f} {s['top4_30s']*100:6.1f}", file=file)
