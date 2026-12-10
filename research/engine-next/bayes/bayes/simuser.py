"""Prototype simulated users. A port of wsie-sim's SimUser (flat error rate,
"not sure" 10–20%, each attribute seen off by one with probability 0.2), plus
answers to the new question kinds (dish cards, grids).

Prototype only: final numbers come from the shared harness's user families.
"""
from __future__ import annotations

import datetime
import random

from .catalogue import Catalogue, Dish, evaluate
from .context import Context

ACCEPT = 0.8


def perceived(d: Dish, attributes: list[dict], rng: random.Random) -> Dish:
    attr = dict(d.attr)
    for a in attributes:
        v = attr.get(a["id"])
        if v is None:
            continue
        if rng.random() < 0.2:
            step = -1 if rng.random() < 0.5 else 1
            attr[a["id"]] = min(a["max"], max(a["min"], v + step))
    return Dish(d.id, d.name, d.cuisines, d.course, d.format, d.slots, attr, d.textures, d.proteins,
                d.seasons, d.popularity, d.availability, d.ingredients, d.claims, d.raw)


class SimUser:
    def __init__(self, cat: Catalogue, target: int, eps: float, rng: random.Random, sim: list[list[float]]):
        self.cat = cat
        self.t = target
        self.eps = eps
        self.not_sure = 0.10 + 0.10 * rng.random()
        self.seen = perceived(cat.dishes[target], cat.attributes, rng)
        self.rng = random.Random(rng.getrandbits(64))
        self.sim = sim

    def _m(self, q, k: int) -> float:
        expr = q.exprs[k]
        return 0.0 if expr is None else evaluate(expr, self.seen, self.cat.families)

    def answer(self, asked) -> int:
        """Index into asked.options (or into cards + [none])."""
        r = self.rng
        if asked.kind == "cards":
            return self._cards(asked.cards)
        q = asked.cq
        opts = asked.options
        roles = [q.roles[k] for k in opts]
        if q.kind == "pair":
            ia, ib, ie = roles.index("a"), roles.index("b"), roles.index("either")
            if r.random() < self.not_sure:
                return ie
            if r.random() < self.eps:
                return ia if r.random() < 0.5 else ib
            ma, mb = self._m(q, opts[ia]), self._m(q, opts[ib])
            return ia if ma > mb else ib if mb > ma else ie
        if q.kind == "ternary":
            iy, ino, ins = roles.index("yes"), roles.index("no"), roles.index("not_sure")
            if r.random() < self.not_sure:
                return ins
            yes = self._m(q, opts[iy]) >= 0.5
            if r.random() < self.eps:
                yes = not yes
            return iy if yes else ino
        # multi / grid
        choices = [j for j, ro in enumerate(roles) if ro == "choice"]
        sur = roles.index("surprise") if "surprise" in roles else None
        if sur is not None and r.random() < self.not_sure:
            return sur
        if choices and r.random() < self.eps:
            return choices[r.randrange(len(choices))]
        best = None
        for j in choices:
            m = self._m(q, opts[j])
            if best is None or m > best[1]:
                best = (j, m)
        if best is not None and best[1] >= 0.5:
            return best[0]
        return sur if sur is not None else (best[0] if best else 0)

    def _cards(self, cards: list[int]) -> int:
        """Pick the card closest to the craving, or "none" (index len(cards))
        when none is close. Same noise budget as the other kinds."""
        r = self.rng
        n = len(cards)
        if r.random() < self.not_sure:
            return n
        if r.random() < self.eps:
            return r.randrange(n + 1)
        s = [self.sim[self.t][c] for c in cards]
        j = max(range(n), key=lambda k: s[k])
        return j if s[j] >= 0.55 else n

    def accepts(self, d: int) -> bool:
        return self.sim[self.t][d] >= ACCEPT


def random_context(rng: random.Random, presets: tuple[str, ...] = ()) -> Context:
    day = rng.randrange(365)
    minute = rng.randrange(1440)
    date = datetime.date(2026, 1, 1) + datetime.timedelta(days=day)
    weekday = (date.isoweekday() % 7) + 1          # 1 = Sunday
    hemi = "south" if rng.random() < 0.15 else "north"
    return Context(minute=minute, weekday=weekday, month=date.month, hemisphere=hemi, presets=presets)
