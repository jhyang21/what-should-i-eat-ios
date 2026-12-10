"""A second truth view for the quick sim: taste personas.

`SpecUser` (users.py) is the engine's own model run backwards: its target
comes from the engine's prior, its answers from the engine's match tables,
and "acceptable" is the engine's similarity >= 0.8. Numbers from it are
provisional and flatter any engine that shares those parts.

A `TastePersona` shares none of them:
- random tastes: an ideal level and an importance per attribute (about half
  the attributes do not matter to a given person), a liking per cuisine,
  format and protein, and a private liking per dish that no catalogue field
  explains;
- utility adds the meal-slot fit, so breakfast dishes win at breakfast;
- acceptable = the persona's top 3-10% of allowed dishes (rated 2-3 of
  0-3). Sets hold 12-42 dishes and cross cuisines;
- answers come from how much the persona's own wants favour each option over
  the catalogue's base rate (lift), with a flat error rate, "not sure" or
  "either" when options nearly tie, and "surprise me" when no listed option
  beats the average.

It still reads the catalogue's attribute values. The bench's persona files
(rated from dish names and blurbs by judges who never see attributes)
remove that link; this family is the step between.
"""
from __future__ import annotations

import math
import random
from dataclasses import dataclass

from .catalogue import Catalogue, evaluate, slot_weights

NEUTRAL = ("either", "surprise", "none", "not_sure")


@dataclass(frozen=True)
class PersonaParams:
    name: str = "taste"
    eps: float = 0.15            # flat chance of a random answer
    tie_band: float = 0.15       # options within 15% lift -> either / not sure
    accept_lo: float = 0.03
    accept_hi: float = 0.10
    idio_sd: float = 0.6         # private liking per dish, utility units
    temperature: float = 0.5     # how sharply the persona's wants peak when answering
    family: str = "taste"


TASTE = PersonaParams()
TASTE_NOISY = PersonaParams("taste-noisy", eps=0.25, tie_band=0.25, idio_sd=1.0)
TASTE_PICKY = PersonaParams("taste-picky", accept_lo=0.01, accept_hi=0.03)


class TastePersona:
    def __init__(self, cat: Catalogue, ctx, allowed: list, params: PersonaParams, rng: random.Random):
        self.cat = cat
        self.params = params
        self.allowed = sorted(allowed)
        self.target = None
        r = rng
        attrs = cat.attributes
        ideal = {a["id"]: a["min"] + (a["max"] - a["min"]) * r.random() for a in attrs}
        weight = {a["id"]: (r.expovariate(1.0) if r.random() < 0.5 else 0.0) for a in attrs}
        cuis = {c["id"]: r.gauss(0, 1.0) for c in cat.enums["cuisines"]}
        fmt = {f: r.gauss(0, 0.7) for f in cat.enums["formats"]}
        prot = {p: r.gauss(0, 0.5) for p in cat.enums["proteins"]}
        sw = slot_weights(ctx.minute, ctx.weekend)
        u = {}
        for i in self.allowed:
            d = cat.dishes[i]
            x = 0.0
            for a in attrs:
                span = (a["max"] - a["min"]) or 1
                x -= weight[a["id"]] * abs(d.attr.get(a["id"], a["min"]) - ideal[a["id"]]) / span
            x += max((cuis.get(c, 0.0) for c in d.cuisines), default=0.0)
            x += fmt.get(d.format, 0.0)
            if d.proteins:
                x += sum(prot.get(p, 0.0) for p in d.proteins) / len(d.proteins)
            x += r.gauss(0, params.idio_sd)
            fit = sum(w * d.slots.get(s, 0.0) for s, w in sw.items())
            x += math.log(max(fit, 0.05))
            u[i] = x
        ranked = sorted(self.allowed, key=lambda i: (-u[i], i))
        share = params.accept_lo + (params.accept_hi - params.accept_lo) * r.random()
        self.acceptable = set(ranked[:max(1, round(share * len(self.allowed)))])
        top = u[ranked[0]]
        w = {i: math.exp((u[i] - top) / params.temperature) for i in self.allowed}
        tot = sum(w.values())
        self.want = {i: x / tot for i, x in w.items()}
        self.rng = random.Random(r.getrandbits(64))

    def _want_and_base(self, match: dict) -> tuple:
        want = base = 0.0
        for i in self.allowed:
            m = evaluate(match, self.cat.dishes[i])
            want += self.want[i] * m
            base += m
        return want, base / len(self.allowed)

    def _lift(self, match: dict) -> float:
        want, base = self._want_and_base(match)
        return want / base if base > 1e-9 else 0.0

    def answer(self, q, options: list) -> int:
        opts = [q.options[k] for k in options]
        r = self.rng
        p = self.params

        def first(role):
            return next((j for j, o in enumerate(opts) if o.role == role), None)

        if q.kind == "ternary":
            y, n_, ns = first("yes"), first("no"), first("not_sure")
            want, base = self._want_and_base(opts[y].match)
            yes = want / base if base > 1e-9 else 0.0
            no = (1 - want) / (1 - base) if base < 1 - 1e-9 else 0.0
            if ns is not None and abs(yes - no) <= p.tie_band * max(yes, no):
                return ns
            say_yes = yes > no
            if r.random() < p.eps:
                say_yes = not say_yes
            return y if say_yes else n_
        described = [j for j, o in enumerate(opts) if o.match is not None]
        neutral = next((j for j, o in enumerate(opts) if o.role in NEUTRAL), None)
        if described and r.random() < p.eps:
            return described[r.randrange(len(described))]
        lifts = sorted(((self._lift(opts[j].match), -j) for j in described), reverse=True)
        if not lifts:
            return neutral or 0
        if neutral is not None and len(lifts) >= 2 and lifts[0][0] - lifts[1][0] <= p.tie_band * lifts[0][0]:
            return neutral
        if neutral is not None and q.kind != "pair" and lifts[0][0] < 1.0:
            return neutral
        return -lifts[0][1]

    def accepts(self, d: int) -> bool:
        return d in self.acceptable

    def reacts_to_slate(self, slate: list):
        return next((d for d in slate if d in self.acceptable), None)
