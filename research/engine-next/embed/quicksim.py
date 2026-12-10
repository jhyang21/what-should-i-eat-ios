"""PROVISIONAL stand-in runner, until the bench's runner and personas land.

Drives any bench-interface engine with personas.py users. Every number it
prints is provisional: the final comparison comes from the shared bench.

A session: a random context (slot, weekday, season, sometimes a diet
preset), the engine asks, the persona answers from its own ratings and its
own perception, and a patience budget of seconds stops the questions: when
the next question would pass the budget the user taps "skip the rest"
(recommend_now). Score: does the slate of four hold a dish the persona
rates >= 2 for this slot ("hit@4"); also the primary alone ("top"), time
spent and questions asked. Three time models price the questions; the
engines never see which one is in use.
"""
import math
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
for p in (HERE, ROOT):
    if p not in sys.path:
        sys.path.insert(0, p)

from bench.costs import question_seconds  # noqa: E402
from bench.diet import AllowedCache  # noqa: E402
from bench.interface import Answer, Ask, Context, HistoryEvent, Recommendation  # noqa: E402
from bench.match import evaluate  # noqa: E402

import personas  # noqa: E402

SLOT_MINUTES = {"breakfast": 8 * 60, "brunch": 11 * 60, "lunch": 12 * 60 + 30, "afternoon": 15 * 60 + 30,
                "dinner": 19 * 60, "late": 23 * 60}
SEASON_MONTH = {"winter": 1, "spring": 4, "summer": 7, "autumn": 10}
PRESETS = ("vegetarian", "vegan", "gluten_free", "dairy_free", "halal", "kosher", "shellfish_free", "nut_free")
NEUTRAL = ("either", "not_sure", "none", "surprise")


def time_model(name):
    """Seconds for a question under one of three time models."""
    def bench(q):
        return question_seconds(q)

    def slow_cards(q):   # pictures take longer to read than the bench assumes
        if q.kind == "dish_pick":
            n = sum(1 for o in q.options if o.role not in NEUTRAL)
            return 1.5 + 1.6 * n
        return question_seconds(q)

    def slow_words(q):   # sentences take longer, pictures are quick
        if q.kind == "dish_pick":
            n = sum(1 for o in q.options if o.role not in NEUTRAL)
            return 0.8 + 0.5 * n
        return 1.3 * question_seconds(q)
    return {"bench": bench, "slow_cards": slow_cards, "slow_words": slow_words}[name]


class SimUser:
    def __init__(self, persona, cat, fam, rng, lapse=0.1, answer_noise=0.6):
        self.p, self.cat, self.fam, self.rng = persona, cat, fam, rng
        self.lapse, self.answer_noise = lapse, answer_noise
        self.index = {d["id"]: k for k, d in enumerate(cat.dishes)}

    def _gumbel(self):
        return -math.log(-math.log(max(self.rng.random(), 1e-12)))

    def answer(self, q, rating, allowed_idx):
        r = self.rng
        opts = q.options
        if r.random() < self.lapse:
            return opts[r.randrange(len(opts))].id
        if q.kind == "dish_pick":
            best, bv = None, -1e9
            for o in opts:
                if o.role in NEUTRAL:
                    continue
                k = self.index[o.match["dishes"][0]]
                v = rating[k] + self.answer_noise * self._gumbel()
                if v > bv:
                    best, bv = o, v
            if bv < 1.5:
                none = next((o for o in opts if o.role == "none"), None)
                if none is not None:
                    return none.id
            return best.id
        # Attribute questions: read through this user's own perception of
        # the dishes they would accept right now.
        good = [k for k in allowed_idx if rating[k] >= 2] or [k for k in allowed_idx if rating[k] >= 1] or allowed_idx
        views = []
        for k in good:
            d = self.cat.dishes[k]
            v = {"id": d["id"], "attr": self.p.perceived[k], "format": d["format"], "course": d["course"],
                 "proteins": d["proteins"], "textures": d["textures"], "cuisines": d["cuisines"],
                 "ingredients": d["ingredients"]}
            views.append(v)

        def fit(o):
            return sum(evaluate(o.match, v, self.fam) for v in views) / len(views)
        if q.kind == "ternary":
            f = fit(next(o for o in opts if o.role == "yes"))
            role = "yes" if f >= 0.6 else "no" if f <= 0.4 else "not_sure"
            o = next((o for o in opts if o.role == role), None)
            return (o or next(o for o in opts if o.role == "no")).id
        described = [o for o in opts if o.role not in NEUTRAL]
        scores = {o.id: fit(o) + 0.1 * self._gumbel() for o in described}
        best = max(described, key=lambda o: scores[o.id])
        if q.kind == "pair":
            a, b = described[0], described[1]
            if abs(fit(a) - fit(b)) < 0.1:
                o = next((o for o in opts if o.role == "either"), None)
                if o is not None:
                    return o.id
        if q.kind == "multi" and fit(best) < 0.3:
            o = next((o for o in opts if o.role in ("surprise", "none")), None)
            if o is not None:
                return o.id
        return best.id


def make_context(rng, cat, allowed_cache, history=(), user_state=None, now=1.8e9, preset_rate=0.3, seed=0,
                 mode="guided"):
    slot = rng.choice(sorted(SLOT_MINUTES))
    weekday = rng.randrange(7)
    if slot == "brunch":
        weekday = rng.choice((0, 6))
    season = rng.choice(sorted(SEASON_MONTH))
    presets = ()
    if rng.random() < preset_rate:
        presets = (rng.choice(PRESETS),)
        if rng.random() < 0.25:
            extra = rng.choice(PRESETS)
            if extra not in presets:
                presets = tuple(sorted(presets + (extra,)))
    ctx = Context(now=now, local_minutes=SLOT_MINUTES[slot], weekday=weekday, month=SEASON_MONTH[season],
                  hemisphere="north", season=season, presets=presets, allowed=allowed_cache(presets),
                  history=tuple(history), seed=seed, mode=mode, user_state=user_state)
    return ctx, slot


def run_session(engine, ctx, slot, user, rating, patience, tmodel, index):
    s = engine.start(ctx)
    step = s.step()
    spent, n = 0.0, 0
    allowed_idx = sorted(index[i] for i in ctx.allowed)
    while isinstance(step, Ask):
        cost = tmodel(step.question)
        if spent + cost > patience:
            step = s.recommend_now()
            break
        spent += cost
        n += 1
        step = s.answer(Answer(step.question.id, (user.answer(step.question, rating, allowed_idx),)))
    out = {"n": n, "secs": spent, "hit": False, "top": False, "best": 0, "slot": slot,
           "presets": ctx.presets, "nallowed": len(ctx.allowed), "slate": []}
    if isinstance(step, Recommendation):
        ids = [step.primary.dish_id] + [a.dish_id for a in step.alternatives]
        assert set(ids) <= set(ctx.allowed), "engine returned a dish outside the diet filter"
        rs = [rating[index[i]] for i in ids]
        out.update(hit=max(rs) >= 2, top=rs[0] >= 2, best=max(rs), slate=ids)
    return s, step, out


def _worker(args):
    (engine_spec, family, user_seed, sessions, patience, tmodel_name, use_history) = args
    bcat, cat, engine = _setup(engine_spec)
    spec_S = _spec_cache(cat) if family == "spec_world" else None
    persona = personas.Persona(family, cat, user_seed, spec_S=spec_S)
    rng = random.Random(user_seed * 7919 + 17)
    user = SimUser(persona, cat, bcat.cuisine_family, random.Random(user_seed * 104729 + 3))
    allowed = AllowedCache(bcat)
    index = {d["id"]: k for k, d in enumerate(cat.dishes)}
    history, state, now, rows = [], None, 1.8e9, []
    for k in range(sessions):
        ctx, slot = make_context(rng, cat, allowed, history if use_history else (),
                                 state if use_history else None, now=now, seed=user_seed * 1000 + k)
        rating = persona.ratings(slot)
        s, step, out = run_session(engine, ctx, slot, user, rating, patience, time_model(tmodel_name), index)
        out.update(family=family, user=user_seed, session=k)
        rows.append(out)
        # The user takes the first acceptable dish on the slate, else rejects all.
        if out["slate"]:
            taken = next((i for i in out["slate"] if rating[index[i]] >= 2), None)
            for i in out["slate"]:
                ev = "accepted" if i == taken else "impression"
                history.append(HistoryEvent(i, ev, now, slot))
                s.feedback(HistoryEvent(i, ev, now, slot))
                if i == taken:
                    break
            if taken is None:
                history.append(HistoryEvent(out["slate"][0], "rejected", now, slot))
        state = s.close()
        now += 86400 * (0.5 + rng.random())
    return rows


_SPEC = {}
_PROC = {}


def _setup(engine_spec):
    """Catalogue and engine, built once per worker process and engine spec."""
    import importlib
    from bench.catalogue import load_catalogue
    import catalogue as catmod
    key = repr(engine_spec)
    if key not in _PROC:
        bcat = load_catalogue()
        mod_name, kwargs = engine_spec
        mod = importlib.import_module(mod_name)
        engine = mod.make_engine(bcat, **kwargs) if kwargs else mod.make_engine(bcat)
        _PROC[key] = (bcat, catmod.from_bench(bcat), engine)
    return _PROC[key]


def _spec_cache(cat):
    if "S" not in _SPEC:
        import space
        _SPEC["S"] = space.spec_space(cat).S
    return _SPEC["S"]


def run(engine_spec, families=personas.FAMILIES, users=40, sessions=1, patience=20.0, tmodel="bench",
        use_history=True, seed=1, workers=None):
    from concurrent.futures import ProcessPoolExecutor
    jobs = [(engine_spec, f, seed * 100_000 + fi * 1000 + u, sessions, patience, tmodel, use_history)
            for fi, f in enumerate(families) for u in range(users)]
    rows = []
    with ProcessPoolExecutor(max_workers=workers or max(1, (os.cpu_count() or 2) - 2)) as ex:
        for r in ex.map(_worker, jobs, chunksize=4):
            rows.extend(r)
    return rows


def summary(rows):
    n = len(rows)
    ns = sorted(r["n"] for r in rows)
    return {"n": n, "hit": sum(r["hit"] for r in rows) / n, "top": sum(r["top"] for r in rows) / n,
            "median_q": ns[(n - 1) // 2], "secs": sum(r["secs"] for r in rows) / n}
