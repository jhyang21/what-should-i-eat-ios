"""The policy prototype behind the bench's engine interface (bench/interface.py v1).

`make_engine(catalogue)` returns the design this study bets on:
VOI on the slate objective to pick questions, a coverage slate of four,
5 questions at most, the catalogue's own question bank. Variants for
ablations: `make_engine(catalogue, variant=...)` with a key of VARIANTS.

The diet filter stays in front: the session only ever holds `context.allowed`.
History enters as a prior shift (accepted cuisines up, rejected dishes down);
it is a plain stand-in, not tuned.
"""
from __future__ import annotations

import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
BENCH = os.path.dirname(HERE)
for p in (HERE, BENCH):
    if p not in sys.path:
        sys.path.insert(0, p)

from bench.interface import (Ask, NoDishes, NoImprovement, Option, Pick, Question,  # noqa: E402
                             Recommendation)
from wsie_policy import questions_gen as G  # noqa: E402
from wsie_policy.catalogue import Catalogue, Context as PContext, log_prior, normalise  # noqa: E402
from wsie_policy.engine import Engine, EngineConfig  # noqa: E402

VARIANTS = {
    "voi_cov_b5": dict(selector="voi", slate="coverage", stop="budget", budget=5),
    "voi_cov_b5_flat": dict(selector="voi", slate="coverage", stop="budget", budget=5, time_model="flat"),
    "voi_cov_gen_b5": dict(selector="voi", slate="coverage", stop="budget", budget=5, questions="gen"),
    "eig_cov_b5": dict(selector="eig", slate="coverage", stop="budget", budget=5, min_questions=0),
    "baseline_port": dict(),
}
DEFAULT = "voi_cov_b5"

# History as prior shifts (log weight). Owner: this prototype; removal
# condition: a fitted history model from beta data.
ACCEPTED_CUISINE_BOOST = 0.3
REJECTED_DISH_PENALTY = 1.5
DIRECTIONS = {"lighter": ("rich", -1), "cheaper": ("price", -1), "less_spicy": ("spice", -1),
              "warmer": ("temp", +1)}


class PolicySession:
    def __init__(self, eng, ctx):
        self.e = eng
        self.ctx = ctx
        cat = eng.cat
        allowed = [cat.index[i] for i in sorted(ctx.allowed) if i in cat.index]
        pctx = PContext(minute=ctx.local_minutes, weekend=ctx.weekday in (0, 6), month=ctx.month,
                        south=ctx.hemisphere == "south")
        lp = _history_shift(log_prior(cat, pctx), cat, ctx.history)
        self.s = eng.engine.session(pctx, allowed, ctx.seed, lp)
        self.number = 0
        self.current = None
        self.step_cache = None
        self.instant = ctx.mode == "instant"
        self.stopped = self.instant

    # -- steps ---------------------------------------------------------------
    def step(self):
        if self.step_cache is None:
            self.step_cache = self._advance()
        return self.step_cache

    def _advance(self):
        if not self.s.live():
            return NoDishes("No dish passes the active diet settings.")
        if not self.stopped:
            kind, x = self.s.next()
            if kind == "ask":
                self.number += 1
                self.plan = x
                return Ask(_question(x), self.number)
        return self._recommend()

    def answer(self, a):
        pl = self.s.pending
        ids = [pl.cq.q.options[k].id for k in pl.options]
        self.s.answer(ids.index(a.option_ids[0]))
        self.step_cache = None
        return self.step()

    def recommend_now(self):
        self.stopped = True
        self.s.pending = None
        self.step_cache = None
        return self.step()

    def _recommend(self, slate=None):
        s = self.s
        p, sup = s.posterior(), s.live()
        if not sup:
            return NoDishes("Nothing left to show.")
        slate = slate or s.slate(p, sup)
        for i in sorted(sup, key=lambda i: (-p[i], i)):   # fill when the near-duplicate gate leaves gaps
            if len(slate) >= min(4, len(sup)):
                break
            if i not in slate:
                slate.append(i)
        ids = [self.e.cat.dishes[i].id for i in slate]
        picks = [Pick(d, self._reason(i)) for d, i in zip(ids, slate)]
        self.current = Recommendation(picks[0], tuple(picks[1:4]))
        self.stopped = True
        self.step_cache = self.current
        return self.current

    def _reason(self, i):
        """One line from the answers this dish fits (catalogue reason phrases)."""
        phrases = []
        for pl, k in self.s.asked:
            o = pl.cq.q.options[pl.options[k]]
            m = pl.cq.match[pl.options[k]]
            if o.phrase and m and m[i] >= 0.5:
                phrases.append(o.phrase)
        if phrases:
            return "Fits " + ", ".join(phrases[:2]) + "."
        return "A good fit for right now."

    # -- refinement --------------------------------------------------------------
    def refine(self, r):
        if self.current is None:
            return NoImprovement(None)
        cat = self.e.cat
        did = r.dish_id or self.current.primary.dish_id
        if did not in cat.index:
            return NoImprovement(None)
        d = cat.index[did]
        s = self.s
        if r.kind == "not_this":
            s.excluded.add(d)
            s.seconds += 1.5
            return self._recommend()
        if r.kind == "more_like":
            for t, k in self.e.engine.kernel.cover[d]:
                if s.logw[t] > -math.inf:
                    s.logw[t] += 2.0 * k
            return self._recommend()
        if r.kind in DIRECTIONS:
            attr, sign = DIRECTIONS[r.kind]
            base = cat.dishes[d].attr.get(attr, 0)
            better = [i for i in s.live() if sign * (cat.dishes[i].attr.get(attr, 0) - base) > 0]
            if not better:
                return NoImprovement(did)
            sim = self.e.engine.sim
            p = s.posterior()
            ranked = sorted(better, key=lambda i: (-(sim[d][i] + 0.5 * math.sqrt(p[i])), i))
            return self._recommend(ranked[:4])
        return NoImprovement(did)

    def feedback(self, event):
        if event.type == "rejected" and event.dish_id in self.e.cat.index:
            self.s.excluded.add(self.e.cat.index[event.dish_id])

    def close(self):
        return None


def _history_shift(lp, cat, history):
    if not history:
        return lp
    out = list(lp)
    liked, rejected = set(), set()
    for ev in history:
        if ev.dish_id not in cat.index:
            continue
        if ev.type in ("accepted", "confirmedEaten", "saved", "directions"):
            liked.update(cat.dishes[cat.index[ev.dish_id]].cuisines[:1])
        elif ev.type == "rejected":
            rejected.add(cat.index[ev.dish_id])
    for i, d in enumerate(cat.dishes):
        if d.cuisines and d.cuisines[0] in liked:
            out[i] += ACCEPTED_CUISINE_BOOST
        if i in rejected:
            out[i] -= REJECTED_DISH_PENALTY
    return out


def _question(pl):
    q = pl.cq.q
    opts = tuple(Option(q.options[k].id, q.options[k].label or q.options[k].id, q.options[k].role,
                        q.options[k].match) for k in pl.options)
    return Question(q.id, q.kind, q.prompt or q.id, opts, q.axis)


class PolicyEngine:
    def __init__(self, catalogue, variant=DEFAULT):
        self.name = f"policy:{variant}"
        cat = Catalogue(catalogue.directory, dishes=catalogue.dishes)
        cfg = dict(VARIANTS[variant])
        if cfg.get("questions") == "gen":
            cfg["questions"] = cat.questions + G.candidates(cat)
        self.cat = cat
        self.engine = Engine(cat, EngineConfig(name=variant, **cfg))

    def start(self, ctx):
        return PolicySession(self, ctx)


def make_engine(catalogue, variant=DEFAULT):
    return PolicyEngine(catalogue, variant)
