"""Floors, ceilings and broken engines that run in every leaderboard run.

They anchor the scale. A prototype's number means little unless it sits
between these, and the bench means little unless it ranks them in the
order PREREGISTRATION.md section 5 requires.

Floors and broken engines see only what an engine sees (they run through the
same host). Ceilings see the truth and run in the harness process only:
- clairvoyant: knows the user's grades, asks nothing; no engine can beat it
  on the first slate.
- oracle_bayes: knows the persona pool, every judge's grades and answer
  tables and the answer noise, but not which persona this user is. It asks
  bank questions by expected information gain and shows the dishes with the
  highest expected acceptance. It is the best a perfect model of the
  population could do with the bank questions. Profile users
  (attribute_target) have no persona or answer table, so it reports n/a
  there.
"""
from __future__ import annotations

import math
import random

from .interface import (Answer, Ask, NoDishes, NoImprovement, Option, Pick, Question, Recommendation)
from .users import bank_as_interface, keyed, middle_world

_MID = middle_world()
UTILITY = (0.0, _MID["accept1"], _MID["accept2"], _MID["accept3"])  # oracle's planning only
ORACLE_EPS = _MID["misclick"] + _MID["not_sure"]   # answer noise the oracle assumes
ORACLE_MAX_Q = 4                  # the oracle stops sooner if one persona holds this posterior share:
ORACLE_CONFIDENT = 0.9            # beyond 4 questions or 0.9 confidence, time costs more than it buys (fast-tier check)


def _slate(order, reason):
    if not order:
        return NoDishes("nothing allowed")
    return Recommendation(Pick(order[0], reason), tuple(Pick(d, reason) for d in order[1:4]))


class _FixedSession:
    """No questions; a slate from a ranking function; refinements drop the shown dish."""

    def __init__(self, ctx, rank, reason):
        self.ctx, self.rank, self.reason = ctx, rank, reason
        self.excluded = set()
        self.current = None

    def step(self):
        order = [d for d in self.rank(self.ctx) if d not in self.excluded]
        self.current = _slate(order, self.reason)
        return self.current

    def answer(self, a):
        return self.step()

    def recommend_now(self):
        return self.step()

    def refine(self, r):
        if not isinstance(self.current, Recommendation):
            return NoImprovement(None)
        self.excluded.add(r.dish_id or self.current.primary.dish_id)
        return self.step()

    def feedback(self, e):
        pass

    def close(self):
        return None


# ------------------------------------------------------------------ floors

class RandomEngine:
    name = "floor:random"

    def __init__(self, catalogue):
        pass

    def start(self, ctx):
        def rank(c):
            ids = sorted(c.allowed)
            random.Random(c.seed).shuffle(ids)
            return ids
        return _FixedSession(ctx, rank, "Picked at random")


class PopularityEngine:
    name = "floor:popularity"

    def __init__(self, catalogue):
        self.pop = {d["id"]: d["popularity"] for d in catalogue.dishes}

    def ranked(self, c):
        return sorted(c.allowed, key=lambda d: (-self.pop[d], d))

    def start(self, ctx):
        return _FixedSession(ctx, self.ranked, "Popular everywhere")


class RepeatLastEngine(PopularityEngine):
    """Learning floor (PREREGISTRATION 8.4): the dish this user last accepted,
    if allowed, then the popularity order. It shows what plain repetition
    earns under each truth; under memoryless truth it earns only what picking
    a dish the user once liked is worth."""
    name = "floor:repeat_last"

    def start(self, ctx):
        last = next((e.dish_id for e in reversed(ctx.history) if e.type == "accepted"), None)

        def rank(c):
            order = self.ranked(c)
            return ([last] + [d for d in order if d != last]) if last in c.allowed else order
        return _FixedSession(ctx, rank, "You had this last time")


def make_repeat_last(catalogue):
    return RepeatLastEngine(catalogue)


def make_random(catalogue):
    return RandomEngine(catalogue)


def make_popularity(catalogue):
    return PopularityEngine(catalogue)


def make_prior_only(catalogue):
    """The baseline's prior and slate with no questions (time of day, season, history)."""
    from engines.baseline import make_engine
    e = make_engine(catalogue, max_questions=0)
    e.name = "floor:prior_only"
    return e


def make_random_questions(catalogue):
    """The baseline with questions drawn at random from the legal plans."""
    from engines.baseline import make_engine
    e = make_engine(catalogue, question_policy="random")
    e.name = "floor:random_questions"
    return e


SHOW_EIGHT = 8        # PREREGISTRATION amendment 3: two rounds of four dishes, no inference
CARDS = 4             # dishes in the card round; the rest fill the slate


def baseline_prior(prior_engine, ctx):
    """The baseline's prior over allowed dishes for this context, as {dish id: weight}.
    `prior_engine` is a baseline engine on the same catalogue."""
    from dataclasses import replace
    s = prior_engine.start(replace(ctx, mode="guided"))   # guided: the state still holds the prior
    ids, lw = prior_engine.core.ids, s.state.logw
    top = max(x for x in lw if x != float("-inf"))
    return {ids[i]: math.exp(x - top) for i, x in enumerate(lw) if x != float("-inf")}


class _ShowEightSession:
    """One card round of four dishes ("none" allowed), then a slate.

    The slate is the picked dish (if any) followed by the other dishes of the
    eight, so the session shows at most eight distinct dishes. Refinements
    drop the shown dish and fall back to the rest of the prior order."""

    def __init__(self, ctx, eight, rest, reason):
        self.ctx, self.eight, self.rest, self.reason = ctx, eight, rest, reason
        self.picked = None
        self.asked = False
        self.fixed = None

    def _order(self):
        cards, later = self.eight[:CARDS], self.eight[CARDS:]
        if self.picked is not None:
            first = [self.picked] + later
        else:
            first = later
        seen = set(first)
        return first + [d for d in dict.fromkeys(cards + self.rest) if d not in seen]

    def step(self):
        if not self.asked and self.ctx.mode != "instant" and len(self.eight) > CARDS:
            self.asked = True
            opts = tuple(Option(f"d{i}", d, "choice", {"dishes": [d]}) for i, d in enumerate(self.eight[:CARDS]))
            return Ask(Question("show_eight_cards", "dish_pick", "Any of these?",
                                opts + (Option("none", "None of these", "none", None),)), 1)
        return self._slate()

    def _slate(self):
        if self.fixed is None:
            self.fixed = _FixedSession(self.ctx, lambda c: self._order(), self.reason)
        return self.fixed.step()

    def answer(self, a):
        oid = a.option_ids[0]
        if oid != "none":
            self.picked = self.eight[int(oid[1:])]
        return self._slate()

    def recommend_now(self):
        self.asked = True
        return self._slate()

    def refine(self, r):
        if self.fixed is None:
            return NoImprovement(None)
        return self.fixed.refine(r)

    def feedback(self, e):
        pass

    def close(self):
        return None


class PriorEightRandomEngine:
    """Eight dishes drawn at random, without replacement, in proportion to the
    baseline prior. A prototype that does not beat this has not shown better
    inference than showing more food."""
    name = "floor:prior_eight_random"

    def __init__(self, catalogue):
        from engines.baseline import make_engine
        self.prior = make_engine(catalogue)

    def start(self, ctx):
        w = baseline_prior(self.prior, ctx)
        rng = random.Random(ctx.seed)
        keys = sorted(w, key=lambda d: (-(rng.random() ** (1.0 / w[d])) if w[d] > 0 else 0.0, d))
        rest = sorted(w, key=lambda d: (-w[d], d))
        return _ShowEightSession(ctx, keys[:SHOW_EIGHT], rest, "From what people eat now")


class PriorEightTopEngine:
    """The prior's top eight: four as cards, then the pick plus the next ones."""
    name = "floor:prior_eight_top"

    def __init__(self, catalogue):
        from engines.baseline import make_engine
        self.prior = make_engine(catalogue)

    def start(self, ctx):
        w = baseline_prior(self.prior, ctx)
        order = sorted(w, key=lambda d: (-w[d], d))
        return _ShowEightSession(ctx, order[:SHOW_EIGHT], order, "Often eaten now")


def make_prior_eight_random(catalogue):
    return PriorEightRandomEngine(catalogue)


def make_prior_eight_top(catalogue):
    return PriorEightTopEngine(catalogue)


# --------------------------------------------------------- broken engines

FLIP = {"a": "b", "b": "a", "yes": "no", "no": "yes"}


class _Wrap:
    def __init__(self, inner):
        self.inner = inner

    def __getattr__(self, k):
        return getattr(self.inner, k)


class _InvertedSession(_Wrap):
    def __init__(self, inner):
        super().__init__(inner)
        self.asked = None

    def step(self):
        s = self.inner.step()
        self.asked = s.question if isinstance(s, Ask) else None
        return s

    def answer(self, a):
        q = self.asked
        roles = {o.id: o.role for o in q.options} if q else {}
        by_role = {o.role: o.id for o in q.options} if q else {}
        ids = tuple(by_role.get(FLIP.get(roles.get(i), ""), i) for i in a.option_ids)
        if q is not None and q.kind == "multi" and len(a.option_ids) == 1:
            real = [o.id for o in q.options if o.match is not None]
            if a.option_ids[0] in real and len(real) > 1:   # any other described option
                ids = (real[(real.index(a.option_ids[0]) + len(real) // 2) % len(real)],)
        s = self.inner.answer(Answer(a.question_id, ids))
        self.asked = s.question if isinstance(s, Ask) else None
        return s


class _RandomPrimarySession(_Wrap):
    def __init__(self, inner, ctx):
        super().__init__(inner)
        self.rng = random.Random(ctx.seed ^ 0x5EED)
        self.allowed = sorted(ctx.allowed)

    def _swap(self, s):
        if not isinstance(s, Recommendation):
            return s
        d = self.allowed[self.rng.randrange(len(self.allowed))]
        alts = tuple(p for p in (s.primary,) + s.alternatives if p.dish_id != d)[:3]
        return Recommendation(Pick(d, s.primary.reason), alts, s.notices)

    def step(self):
        return self._swap(self.inner.step())

    def answer(self, a):
        return self._swap(self.inner.answer(a))

    def recommend_now(self):
        return self._swap(self.inner.recommend_now())

    def refine(self, r):
        return self._swap(self.inner.refine(r))


PAD_Q = 6   # the Swift stop-rule cap; the padded engine asks this many filler questions first


class _PaddedSession(_Wrap):
    """Asks PAD_Q questions that carry no information, then hands over to the baseline."""

    def __init__(self, inner, ctx):
        super().__init__(inner)
        self.n = 0 if ctx.mode == "guided" else PAD_Q

    def _q(self):
        return Ask(Question(id=f"pad_{self.n}", kind="pair", prompt="Plate or bowl?",
                            options=(Option("a", "Plate", "a", {"in": "format", "values": ["plate"]}),
                                     Option("b", "Bowl", "b", {"in": "format", "values": ["bowl"]}),
                                     Option("either", "Either", "either"))), self.n + 1)

    def step(self):
        return self._q() if self.n < PAD_Q else self.inner.step()

    def answer(self, a):
        if self.n < PAD_Q:
            self.n += 1
            return self.step()
        return self.inner.answer(a)

    def recommend_now(self):
        self.n = PAD_Q
        return self.inner.recommend_now()


class _WrapEngine:
    def __init__(self, inner, name, wrap):
        self.inner, self.name, self.wrap = inner, name, wrap

    def start(self, ctx):
        return self.wrap(self.inner.start(ctx), ctx)


def make_inverted(catalogue):
    from engines.baseline import make_engine
    return _WrapEngine(make_engine(catalogue), "broken:inverted_answers", lambda s, c: _InvertedSession(s))


def make_random_primary(catalogue):
    from engines.baseline import make_engine
    return _WrapEngine(make_engine(catalogue), "broken:random_primary", _RandomPrimarySession)


def make_padded(catalogue):
    from engines.baseline import make_engine
    return _WrapEngine(make_engine(catalogue), "broken:max_questions", _PaddedSession)


PERMUTED_ATTRS = ("temp", "spice", "rich", "fresh", "comfort", "price")


def permuted_dishes(dishes, salt="permute"):
    """The catalogue with each attribute's values shuffled across dishes (diet facts kept).
    An engine that does well on this has learned the bench, not the food."""
    out = [dict(d) for d in dishes]
    for d in out:
        d["attr"] = dict(d.get("attr") or {})
    for a in PERMUTED_ATTRS:
        vals = [d["attr"].get(a) for d in out]
        order = sorted(range(len(out)), key=lambda i: keyed(salt, a, out[i]["id"]))
        for i, j in zip(range(len(out)), order):
            out[i]["attr"][a] = vals[j]
    return out


def make_permuted(catalogue):
    from engines.baseline import make_engine
    from .catalogue import load_catalogue
    e = make_engine(load_catalogue(catalogue.directory, dishes=permuted_dishes(catalogue.dishes)))
    e.name = "broken:permuted_attributes"
    return e


# ---------------------------------------------------------------- ceilings

class ClairvoyantEngine:
    """Sees the user's accept chances (grades, and boredom under repeat truth).
    Not an engine; a ceiling for the first slate."""
    name = "ceiling:clairvoyant"
    sees_user = True

    def __init__(self, catalogue):
        pass

    def start_for(self, ctx, user):
        def rank(c):
            return sorted(c.allowed, key=lambda d: (-user.accept_chance(d), keyed(c.seed, "cv", d)))
        return _FixedSession(ctx, rank, "You will like this")


class OracleBayesEngine:
    """Knows the population and the answer model; learns which persona this is."""
    name = "ceiling:oracle_bayes"
    sees_user = True

    def __init__(self, catalogue, truth, pool):
        """pool: {family: [persona ids]} the oracle may consider (the dev pool)."""
        self.cat, self.truth, self.pool = catalogue, truth, pool
        self.bank = bank_as_interface(catalogue)
        self.mean = {}
        for pid in self.truth.personas:
            js = self.truth.judges_for(pid)
            if js:
                g = [self.truth.grades[j][pid] for j in js]       # rows aligned with truth.dish_ids
                self.mean[pid] = {d: sum(x[i] for x in g) / len(g) for i, d in enumerate(self.truth.dish_ids)}

    def start_for(self, ctx, user):
        hyps = [p for p in self.pool.get(user.family, []) if p in self.mean]
        if not hyps:
            raise NotApplicable(f"oracle_bayes has no persona pool for family {user.family!r}")
        return _OracleSession(self, ctx, hyps)


class NotApplicable(Exception):
    """A ceiling that has no meaning for this family (the runner reports n/a)."""


class _OracleSession(_FixedSession):
    def __init__(self, eng, ctx, hyps):
        self.eng = eng
        self.post = {h: 1.0 / len(hyps) for h in hyps}
        self.asked = []
        self.pending = None
        super().__init__(ctx, self._rank, "Best guess for you")

    def _lik(self, h, q, opt):
        tabs = [self.eng.truth.answers.get(j, {}).get(h, {}).get(q.id) for j in self.eng.truth.judges_for(h)]
        tabs = [t for t in tabs if t is not None]
        if not tabs:
            return 1.0
        k = len(q.options)
        return sum((1 - ORACLE_EPS) if t == opt else ORACLE_EPS / max(1, k - 1) for t in tabs) / len(tabs)

    def _eig(self, q):
        h0 = -sum(p * math.log(p) for p in self.post.values() if p > 0)
        exp = 0.0
        for o in q.options:
            joint = {h: self.post[h] * self._lik(h, q, o.id) for h in self.post}
            z = sum(joint.values())
            if z <= 0:
                continue
            exp += z * -sum((v / z) * math.log(v / z) for v in joint.values() if v > 0)
        return h0 - exp

    def _rank(self, c):
        def score(d):
            return sum(p * UTILITY[min(3, round(self.eng.mean[h].get(d, 0)))] for h, p in self.post.items())
        return sorted(c.allowed, key=lambda d: (-score(d), keyed(c.seed, "ob", d)))

    def step(self):
        if self.ctx.mode == "guided" and len(self.asked) < ORACLE_MAX_Q \
                and max(self.post.values()) < ORACLE_CONFIDENT:
            left = [q for q in self.eng.bank if q.id not in self.asked]
            best = max(left, key=lambda q: (self._eig(q), q.id), default=None)
            if best is not None and self._eig(best) > 1e-6:
                self.pending = best
                return Ask(best, len(self.asked) + 1)
        return super().step()

    def answer(self, a):
        q = self.pending
        if q is not None:
            for h in self.post:
                self.post[h] *= self._lik(h, q, a.option_ids[0])
            z = sum(self.post.values()) or 1.0
            self.post = {h: v / z for h, v in self.post.items()}
            self.asked.append(q.id)
            self.pending = None
        return self.step()

    def recommend_now(self):
        self.asked += ["-"] * ORACLE_MAX_Q
        return super().step()


FLOORS = {"floor:random": make_random, "floor:popularity": make_popularity,
          "floor:prior_only": make_prior_only, "floor:random_questions": make_random_questions,
          "floor:prior_eight_random": make_prior_eight_random, "floor:prior_eight_top": make_prior_eight_top}
LIFE_FLOORS = {"floor:prior_only": make_prior_only, "floor:repeat_last": make_repeat_last}   # PREREGISTRATION 8.4
BROKEN = {"broken:inverted_answers": make_inverted, "broken:random_primary": make_random_primary,
          "broken:max_questions": make_padded, "broken:permuted_attributes": make_permuted}
