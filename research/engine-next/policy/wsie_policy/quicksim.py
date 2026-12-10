"""Quick paired simulation for prototyping (not the final numbers).

User u gets the same context, target and user seed under every engine, so
engine differences are paired. Runs in a process pool.
"""
from __future__ import annotations

import math
import os
import random
import time
from concurrent.futures import ProcessPoolExecutor

from .catalogue import SLOTS, Catalogue, Context, log_prior, normalise, question_seconds
from .engine import Engine, EngineConfig
from .personas import TastePersona
from .users import TRAIN, SpecUser, UserParams, draw

_G: dict = {}


def random_context(rng: random.Random, slot: str | None = None) -> Context:
    """A random moment; with `slot`, a moment inside that meal slot."""
    day = rng.randrange(365)
    minute = rng.randrange(1440)
    weekday = (day + 4) % 7  # 0 = Sunday for day 0 = Thursday offset
    month = min(12, day // 31 + 1)
    weekend = weekday in (0, 6)
    if slot is not None:
        _, start, end, wk = next(x for x in SLOTS if x[0] == slot)
        minute = (start + rng.randrange((end - start) % 1440)) % 1440
        weekend = weekend or wk
    return Context(minute=minute, weekend=weekend, month=month, south=rng.random() < 0.15)


def shift_prior(lp: list, cat, rng: random.Random, shift: float) -> list:
    """History as a prior shift: one cuisine the user often picks gains
    `shift` in log weight, one they skip loses it."""
    cs = sorted(cat.cuisine_label)
    up, down = rng.sample(cs, 2)
    out = list(lp)
    for i, d in enumerate(cat.dishes):
        if up in d.cuisines:
            out[i] += shift
        elif down in d.cuisines:
            out[i] -= shift
    return out


def _init(root: str, cfgs: list, presets: tuple, catalogue_dishes, opts: dict | None = None):
    _G["opts"] = opts or {}
    cat = Catalogue(root, catalogue_dishes)
    cat.sim_matrix()
    _G["cat"] = cat
    from .slate import Kernel
    kernels = {}
    engines = []
    for c in cfgs:
        if c.kernel not in kernels:
            kernels[c.kernel] = Kernel(cat, c.kernel)
        engines.append(Engine(cat, c, kernels[c.kernel]))
    _G["engines"] = engines
    _G["allowed"] = cat.allowed(presets)


def screen_seconds(shapes: list, model: str) -> float:
    """Seconds for the screens a session showed, under one time model."""
    if model == "bench":
        return sum(question_seconds(k, ["choice"] * n) for k, n in shapes)
    if model == "flat":
        return 2.5 * len(shapes)
    if model == "hick":     # reading time grows faster with each listed option
        return sum(1.5 + 0.6 * n for _, n in shapes)
    raise ValueError(model)


TIME_MODELS = ("bench", "flat", "hick")


def run_one(u: int, seed: int, params, second_slate: bool = False) -> list:
    cat = _G["cat"]
    allowed = _G["allowed"]
    opts = _G["opts"]
    rng = random.Random(seed * 1_000_003 + u)
    ctx = random_context(rng, opts.get("slot"))
    lp = log_prior(cat, ctx)
    persona_seed = rng.getrandbits(64)
    if opts.get("prior_shift"):
        lp = shift_prior(lp, cat, random.Random(persona_seed ^ 0x5EED), opts["prior_shift"])
    user_seed = rng.getrandbits(64)
    sess_seed = rng.getrandbits(64)
    taste = getattr(params, "family", "spec") == "taste"
    if taste:
        t = None
    else:
        t = draw(normalise(lp, allowed), random.Random(persona_seed))
    out = []
    for eng in _G["engines"]:
        if taste:
            user = TastePersona(cat, ctx, allowed, params, random.Random(persona_seed))
            user.rng = random.Random(user_seed)
        else:
            user = SpecUser(cat, t, params, random.Random(user_seed))
        s = eng.session(ctx, allowed, sess_seed, lp)
        steps, spent = 0, 0.0
        while True:
            t0 = time.perf_counter()
            kind, x = s.next()
            spent += time.perf_counter() - t0
            steps += 1
            if kind == "ask":
                s.answer(user.answer(x.cq.q, x.options))
            else:
                slate = x
                break
        top = user.accepts(slate[0])
        hit = user.reacts_to_slate(slate) is not None
        rec = {"q": len(s.asked), "sec": s.seconds, "top": top, "any": hit, "t": t,
               "slate": slate, "path": s.path, "ms_step": 1000 * spent / steps,
               "table_hits": getattr(s, "table_hits", 0), "table_misses": getattr(s, "table_misses", 0)}
        for m in TIME_MODELS:
            rec["sec_" + m] = screen_seconds(s.shapes, m)
        if second_slate and not hit:
            s.none_of_these(slate)
            p = s.posterior()
            sl2 = s.slate(p, s.live())
            rec["any2"] = user.reacts_to_slate(sl2) is not None
        elif second_slate:
            rec["any2"] = True
        out.append(rec)
    return out


def _chunk(args):
    lo, hi, seed, params, second = args
    return [run_one(u, seed, params, second) for u in range(lo, hi)]


def run(root: str, cfgs: list, users: int = 600, seed: int = 1, params: UserParams = TRAIN,
        presets: tuple = (), workers: int | None = None, second_slate: bool = False,
        dishes=None, opts: dict | None = None) -> list:
    """Per engine: list of per-user records, user-aligned.
    opts: {"slot": meal slot for every context, "prior_shift": log-weight shift}."""
    workers = workers or max(1, (os.cpu_count() or 2) - 2)
    step = max(1, math.ceil(users / (workers * 4)))
    chunks = [(lo, min(users, lo + step), seed, params, second_slate) for lo in range(0, users, step)]
    rows = []
    with ProcessPoolExecutor(workers, initializer=_init, initargs=(root, cfgs, presets, dishes, opts)) as ex:
        for part in ex.map(_chunk, chunks):
            rows.extend(part)
    return [[r[k] for r in rows] for k in range(len(cfgs))]


def summarise(recs: list) -> dict:
    n = len(recs)
    qs = sorted(r["q"] for r in recs)
    out = {
        "n": n,
        "top": sum(r["top"] for r in recs) / n,
        "any": sum(r["any"] for r in recs) / n,
        "q_mean": sum(qs) / n,
        "q_median": qs[(n - 1) // 2],
        "q_p90": qs[min(n - 1, int(n * 0.9))],
        "sec_mean": sum(r["sec"] for r in recs) / n,
    }
    if "any2" in recs[0]:
        out["any2"] = sum(r["any2"] for r in recs) / n
    for m in TIME_MODELS:
        out["sec_" + m] = sum(r["sec_" + m] for r in recs) / n
        out["hit12_" + m] = sum(r["any"] and r["sec_" + m] <= PATIENCE for r in recs) / n
    ms = sorted(r["ms_step"] for r in recs)
    out["ms_step_median"] = ms[n // 2]
    out["ms_step_p95"] = ms[min(n - 1, int(n * .95))]
    return out


# A provisional patience budget for "hit within patience": the bench's
# preregistration file will fix the real one before results.
PATIENCE = 12.5   # five 2.5 s screens


def mark_patience(recs: list, model: str = "bench", budget: float = PATIENCE) -> None:
    for r in recs:
        r["hit_p"] = bool(r["any"]) and r["sec_" + model] <= budget


def paired_diff(a: list, b: list, key: str = "any", boot: int = 2000, seed: int = 7) -> tuple:
    """Mean of b - a and a 95% paired bootstrap interval."""
    d = [float(y[key]) - float(x[key]) for x, y in zip(a, b)]
    n = len(d)
    mean = sum(d) / n
    rng = random.Random(seed)
    ms = []
    for _ in range(boot):
        s = 0.0
        for _ in range(n):
            s += d[rng.randrange(n)]
        ms.append(s / n)
    ms.sort()
    return mean, ms[int(0.025 * boot)], ms[int(0.975 * boot) - 1]
