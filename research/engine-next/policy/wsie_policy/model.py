"""The engine's answer model (spec section 2) compiled per question.

`Compiled` holds m(d) per option and P(option | d) per option and dish, the
same numbers `CompiledQuestion` builds in Swift. Run-time questions
(`pick_cuisine`) pick their shown options per posterior.
"""
from __future__ import annotations

import math

from .catalogue import NEUTRAL_ROLES, Catalogue, Question, evaluate, question_seconds

NU, BETA, GAMMA = 0.15, 0.5, 0.5


def unnormalised(role: str, k: int, roles: list, match: list, d: int, eps: float) -> float:
    def m(r: str) -> float:
        if r not in roles:
            return 0.0
        j = roles.index(r)
        return match[j][d] if match[j] else 0.0

    if role == "yes":
        return eps + (1 - 2 * eps) * m("yes")
    if role == "no":
        return eps + (1 - 2 * eps) * (1 - m("yes"))
    if role == "not_sure":
        x = m("yes")
        return NU * (1 + BETA * 4 * x * (1 - x))
    if role in ("a", "b"):
        return eps + m(role)
    if role == "either":
        return NU + GAMMA * min(m("a"), m("b"))
    if role in ("choice", "surprise"):
        return eps + (match[k][d] if match[k] else 1.0)
    raise ValueError(role)


class Compiled:
    """One question over one catalogue."""

    def __init__(self, cat: Catalogue, q: Question, index: int, eps: float | None = None):
        self.q = q
        self.index = index
        self.eps = q.reliability if eps is None else eps
        n = len(cat)
        self.match = [[evaluate(o.match, d) for d in cat.dishes] if o.match is not None else []
                      for o in q.options]
        self.roles = [o.role for o in q.options]
        self.seconds = q.seconds
        self.all_options = list(range(len(q.options)))
        if not q.dynamic:
            self.rows, self.ent = self.rows_for(self.all_options, n)

    def rows_for(self, options: list, n: int):
        rows = [[0.0] * n for _ in options]
        ent = [0.0] * n
        for d in range(n):
            u = [unnormalised(self.roles[o], o, self.roles, self.match, d, self.eps) for o in options]
            tot = sum(u)
            h = 0.0
            for k, x in enumerate(u):
                pk = x / tot
                rows[k][d] = pk
                if pk > 0:
                    h -= pk * math.log2(pk)
            ent[d] = h
        return rows, ent

    @property
    def kind(self) -> str:
        return self.q.kind

    @property
    def axis(self) -> str:
        return self.q.axis

    @property
    def id(self) -> str:
        return self.q.id


def eig(p: list, support: list, rows: list, ent: list) -> float:
    """I(D; A) in bits over the support."""
    had = 0.0
    for i in support:
        had += p[i] * ent[i]
    ha = 0.0
    for row in rows:
        pa = 0.0
        for i in support:
            pa += p[i] * row[i]
        if pa > 0:
            ha -= pa * math.log2(pa)
    return max(0.0, ha - had)


class Plan:
    """The options shown for one question and P(option | d) for each."""
    __slots__ = ("cq", "options", "rows", "ent", "score", "eig", "seconds")

    def __init__(self, cq: Compiled, options: list, rows: list, ent: list):
        self.cq = cq
        self.options = options
        self.seconds = question_seconds(cq.kind, [cq.roles[k] for k in options])
        self.rows = rows
        self.ent = ent
        self.score = 0.0
        self.eig = 0.0


def static_plan(cq: Compiled) -> Plan:
    return Plan(cq, cq.all_options, cq.rows, cq.ent)


def dynamic_plan(cq: Compiled, p: list, support: list, n: int, groups: int | None = None,
                 min_mass: float = 0.03) -> Plan | None:
    """Spec: greedily keep up to 4 cuisine groups by information gain, each
    with posterior mass >= 3%, plus "surprise me". Long lists (`pick_by ==
    "mass"`) keep the `groups` options with the most posterior mass."""
    groups = groups or cq.q.groups
    opts = cq.q.options
    constant = [k for k, o in enumerate(opts) if o.role == "surprise"]
    pool = []
    for k, o in enumerate(opts):
        if o.role != "choice" or not cq.match[k]:
            continue
        mass = sum(p[i] * cq.match[k][i] for i in support)
        if mass >= min_mass:
            pool.append(k)
    if len(pool) < 2:
        return None
    chosen: list = []
    if cq.q.pick_by == "mass":
        mass = {k: sum(p[i] * cq.match[k][i] for i in support) for k in pool}
        chosen = sorted(pool, key=lambda k: (-mass[k], k))[:groups]
        pool = []
    while len(chosen) < groups and pool:
        best = None
        for k in pool:
            rows, ent = cq.rows_for(sorted(chosen + [k]) + constant, n)
            g = eig(p, support, rows, ent)
            if best is None or g > best[1] + 1e-12:
                best = (k, g)
        chosen.append(best[0])
        pool.remove(best[0])
    if len(chosen) < 2:
        return None
    shown = sorted(chosen) + constant
    rows, ent = cq.rows_for(shown, n)
    return Plan(cq, shown, rows, ent)


def compile_bank(cat: Catalogue, questions: list | None = None, eps: float | None = None) -> list:
    qs = cat.questions if questions is None else questions
    return [Compiled(cat, q, i, eps) for i, q in enumerate(qs)]
