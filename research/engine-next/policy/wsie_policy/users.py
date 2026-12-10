"""Quick simulated users for prototyping (the shared harness replaces these
for the final numbers).

`SpecUser` ports `SimUser.swift`: a hidden target dish, a flat error rate,
"not sure" 10-20% of the time, each attribute seen off by one with
probability 0.2. Acceptable set A(t) = {d : sim(d, t) >= 0.8}.

The parameters are a `UserParams`, so a policy can be trained on one
setting and tested on others.
"""
from __future__ import annotations

import random
from dataclasses import dataclass, replace

from .catalogue import Catalogue, evaluate


@dataclass(frozen=True)
class UserParams:
    name: str = "spec-e15"
    eps: float = 0.15
    not_sure_lo: float = 0.10
    not_sure_hi: float = 0.20
    perceive_flip: float = 0.2
    accept_sim: float = 0.8
    in_flip: float = 0.1       # chance a field option ("in" leaf: cuisine, protein, ingredient) is misread


TRAIN = UserParams()
TEST = [
    UserParams("spec-e05", eps=0.05),
    UserParams("spec-e25", eps=0.25),
    UserParams("noisy", eps=0.25, not_sure_lo=0.25, not_sure_hi=0.35, perceive_flip=0.4, in_flip=0.2),
    UserParams("strict-accept", accept_sim=0.85),
    UserParams("loose-accept", accept_sim=0.75),
]


class SpecUser:
    def __init__(self, cat: Catalogue, target: int, params: UserParams, rng: random.Random):
        self.cat = cat
        self.target = target
        self.params = params
        self.not_sure = params.not_sure_lo + (params.not_sure_hi - params.not_sure_lo) * rng.random()
        d = cat.dishes[target]
        attr = dict(d.attr)
        for a in cat.attributes:
            v = attr.get(a["id"])
            if v is None:
                continue
            if rng.random() < params.perceive_flip:
                step = -1 if rng.random() < 0.5 else 1
                attr[a["id"]] = min(a["max"], max(a["min"], v + step))
        self.perceived = replace(d, attr=attr)
        self.rng = random.Random(rng.getrandbits(64))

    def m(self, opt) -> float:
        if opt.match is None:
            return 0.0
        v = evaluate(opt.match, self.perceived)
        if self.params.in_flip and _has_in(opt.match) and self.rng.random() < self.params.in_flip:
            return 1.0 - v
        return v

    def answer(self, q, options: list) -> int:
        """Index into `options` (indices into q.options) of the answer."""
        opts = [q.options[k] for k in options]
        r = self.rng

        def first(role):
            for j, o in enumerate(opts):
                if o.role == role:
                    return j
            return None

        if q.kind == "pair":
            a, b, e = first("a"), first("b"), first("either")
            if r.random() < self.not_sure and e is not None:
                return e
            if r.random() < self.params.eps and a is not None and b is not None:
                return a if r.random() < 0.5 else b
            ma, mb = self.m(opts[a]), self.m(opts[b])
            if ma > mb:
                return a
            if mb > ma:
                return b
            return e if e is not None else a
        if q.kind == "ternary":
            y, n, ns = first("yes"), first("no"), first("not_sure")
            if r.random() < self.not_sure and ns is not None:
                return ns
            say_yes = self.m(opts[y]) >= 0.5
            if r.random() < self.params.eps:
                say_yes = not say_yes
            return y if say_yes else n
        choices = [j for j, o in enumerate(opts) if o.role == "choice"]
        s = first("surprise")
        if r.random() < self.not_sure and s is not None:
            return s
        if r.random() < self.params.eps and choices:
            return choices[r.randrange(len(choices))]
        best = None
        for j in choices:
            v = self.m(opts[j])
            if best is None or v > best[1]:
                best = (j, v)
        if best is not None and best[1] >= 0.5:
            return best[0]
        return s if s is not None else (best[0] if best else 0)

    def accepts(self, d: int) -> bool:
        return self.cat.similarity(d, self.target) >= self.params.accept_sim

    def reacts_to_slate(self, slate: list) -> int | None:
        """The first acceptable dish in the slate, or None ("none of these")."""
        for d in slate:
            if self.accepts(d):
                return d
        return None


def _has_in(expr: dict) -> bool:
    if "in" in expr:
        return True
    for k in ("mean", "min", "max"):
        if k in expr and any(_has_in(x) for x in expr[k]):
            return True
    return "not" in expr and _has_in(expr["not"])


def draw(p: list, rng: random.Random) -> int:
    x = rng.random()
    acc = 0.0
    last = 0
    for i, v in enumerate(p):
        if v > 0:
            acc += v
            last = i
            if x < acc:
                return i
    return last
