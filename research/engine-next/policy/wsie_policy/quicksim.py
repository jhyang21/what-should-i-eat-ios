"""Quick paired simulation for prototyping (not the final numbers).

User u gets the same context, target and user seed under every engine, so
engine differences are paired. Runs in a process pool.
"""
from __future__ import annotations

import math
import os
import random
from concurrent.futures import ProcessPoolExecutor

from .catalogue import Catalogue, Context, log_prior, normalise
from .engine import Engine, EngineConfig
from .users import TRAIN, SpecUser, UserParams, draw

_G: dict = {}


def random_context(rng: random.Random) -> Context:
    day = rng.randrange(365)
    minute = rng.randrange(1440)
    weekday = (day + 4) % 7  # 0 = Sunday for day 0 = Thursday offset
    month = min(12, day // 31 + 1)
    return Context(minute=minute, weekend=weekday in (0, 6), month=month, south=rng.random() < 0.15)


def _init(root: str, cfgs: list, presets: tuple, catalogue_dishes):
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


def run_one(u: int, seed: int, params: UserParams, second_slate: bool = False) -> list:
    cat = _G["cat"]
    allowed = _G["allowed"]
    rng = random.Random(seed * 1_000_003 + u)
    ctx = random_context(rng)
    lp = log_prior(cat, ctx)
    p0 = normalise(lp, allowed)
    t = draw(p0, rng)
    user_seed = rng.getrandbits(64)
    sess_seed = rng.getrandbits(64)
    out = []
    for eng in _G["engines"]:
        user = SpecUser(cat, t, params, random.Random(user_seed))
        s = eng.session(ctx, allowed, sess_seed, lp)
        while True:
            kind, x = s.next()
            if kind == "ask":
                s.answer(user.answer(x.cq.q, x.options))
            else:
                slate = x
                break
        top = user.accepts(slate[0])
        hit = user.reacts_to_slate(slate) is not None
        rec = {"q": len(s.asked), "sec": s.seconds, "top": top, "any": hit, "t": t,
               "slate": slate, "path": s.path}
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
        dishes=None) -> list:
    """Per engine: list of per-user records, user-aligned."""
    workers = workers or max(1, (os.cpu_count() or 2) - 2)
    step = max(1, math.ceil(users / (workers * 4)))
    chunks = [(lo, min(users, lo + step), seed, params, second_slate) for lo in range(0, users, step)]
    rows = []
    with ProcessPoolExecutor(workers, initializer=_init, initargs=(root, cfgs, presets, dishes)) as ex:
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
    return out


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
