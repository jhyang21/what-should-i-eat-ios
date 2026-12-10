"""Persona users: taste that need not follow the engine's model.

`simuser.SimUser` is the engine's own model run backwards (target drawn from
the prior, acceptable = the engine's similarity >= 0.8). A PersonaUser
instead rates every allowed dish 0-3 from a latent utility with its own
weights on cuisine, format, protein, the hand-set attributes and a per-dish
taste term that no catalogue field explains. Acceptable = rating >= 2 (the
top 3-10% of allowed dishes). It answers a described option by how much of
its acceptable set the option describes, and a dish-picture question by its
own ratings.

Provisional: the harness's persona ratings (judged without attributes)
replace this. The three families exist so a design is not tuned to one view
of taste; no family is the "right" one.
"""
from __future__ import annotations

import math
import random

from .catalogue import Catalogue, evaluate

FAMILIES = {
    #               cuisine format protein attributes per-dish
    "structured":    (1.0, 0.8, 0.4, 0.4, 0.5),
    "attribute":     (0.4, 0.4, 0.2, 1.2, 0.5),
    "idiosyncratic": (0.4, 0.3, 0.2, 0.2, 1.2),
}


class PersonaUser:
    def __init__(self, cat: Catalogue, ok: list[bool], family: str, eps: float, rng: random.Random,
                 slot_fit_of=None):
        sc, sf, sp, sa, sd = FAMILIES[family]
        g = rng.gauss
        cu = {c: g(0, sc) for c in sorted(cat.families)}
        fo = {f: g(0, sf) for f in sorted({d.format for d in cat.dishes})}
        pr = {p: g(0, sp) for p in sorted({p for d in cat.dishes for p in d.proteins})}
        aw = [g(0, sa) for _ in cat.attributes]
        util = []
        for d in cat.dishes:
            u = sum(cu.get(c, 0.0) for c in d.cuisines) / max(1, len(d.cuisines))
            u += fo.get(d.format, 0.0)
            u += sum(pr[p] for p in d.proteins) / max(1, len(d.proteins))
            for k, a in enumerate(cat.attributes):
                mid = (a["min"] + a["max"]) / 2
                span = max(1.0, (a["max"] - a["min"]) / 2)
                u += aw[k] * (d.attr.get(a["id"], mid) - mid) / span
            u += g(0, sd)
            if slot_fit_of is not None:            # people still eat breakfast food at breakfast
                u += math.log(max(slot_fit_of(d), 0.05))
            util.append(u)
        live = sorted((i for i in range(cat.n) if ok[i]), key=lambda i: (-util[i], i))
        k = max(3, round((0.03 + 0.07 * rng.random()) * len(live)))
        self.rating = [0] * cat.n
        for r, i in enumerate(live):
            self.rating[i] = 3 if r < max(1, k // 3) else 2 if r < k else 1 if r < 3 * k else 0
        self.acc = [i for i in live if self.rating[i] >= 2]
        self.util = util
        self.cat = cat
        self.eps = eps
        self.not_sure = 0.10 + 0.10 * rng.random()
        self.rng = random.Random(rng.getrandbits(64))
        self._fits: dict = {}

    def _fit(self, expr) -> float:
        """Share of the acceptable set the option describes."""
        if expr is None:
            return 0.0
        key = repr(expr)
        if key not in self._fits:
            fam = self.cat.families
            self._fits[key] = sum(evaluate(expr, self.cat.dishes[i], fam) for i in self.acc) / len(self.acc)
        return self._fits[key]

    def answer(self, asked) -> int:
        r = self.rng
        if asked.kind == "cards":
            n = len(asked.cards)
            if r.random() < self.eps:
                return r.randrange(n + 1)
            best = max(range(n), key=lambda j: (self.util[asked.cards[j]], -j))
            return best if self.rating[asked.cards[best]] >= 2 else n
        q = asked.cq
        opts = asked.options
        roles = [q.roles[k] for k in opts]
        if q.kind == "pair":
            ia, ib, ie = roles.index("a"), roles.index("b"), roles.index("either")
            fa, fb = self._fit(q.exprs[opts[ia]]), self._fit(q.exprs[opts[ib]])
            if abs(fa - fb) < 0.1 or r.random() < self.not_sure:
                return ie
            if r.random() < self.eps:
                return ia if r.random() < 0.5 else ib
            return ia if fa > fb else ib
        if q.kind == "ternary":
            iy, ino, ins = roles.index("yes"), roles.index("no"), roles.index("not_sure")
            f = self._fit(q.exprs[opts[iy]])
            if 0.35 < f < 0.65 or r.random() < self.not_sure:
                return ins
            yes = f >= 0.5
            if r.random() < self.eps:
                yes = not yes
            return iy if yes else ino
        choices = [j for j, ro in enumerate(roles) if ro == "choice"]
        sur = roles.index("surprise") if "surprise" in roles else None
        if choices and r.random() < self.eps:
            return choices[r.randrange(len(choices))]
        fit, neg = max(((self._fit(q.exprs[opts[j]]), -j) for j in choices), default=(0.0, 0))
        if fit >= 0.3 or sur is None:
            return -neg
        return sur

    def accepts(self, d: int) -> bool:
        return self.rating[d] >= 2
