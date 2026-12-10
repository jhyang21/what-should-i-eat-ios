"""Question bank compiled against a catalogue: m(d) per option and the
spec-section-2 answer likelihoods (CatalogueIndex.swift, CompiledQuestion)."""
from __future__ import annotations

import math
from dataclasses import dataclass

from bench.costs import COSTS   # the harness owns question times; never copy them

from .catalogue import Catalogue, evaluate

NU, BETA, GAMMA = 0.15, 0.5, 0.5
NEUTRAL = ("either", "not_sure", "none", "surprise")   # bench/costs.py NEUTRAL_ROLES


def seconds(kind: str, shown: int) -> float:
    """Seconds for a question showing `shown` described options (bench/costs.py)."""
    fixed, per = COSTS[kind]
    return fixed + per * shown


@dataclass
class CQ:
    """A compiled question."""
    index: int
    id: str
    kind: str
    axis: str
    stage: str
    roles: list[str]
    option_ids: list[str]
    phrases: list[str | None]
    match: list[list[float] | None]   # per option, per dish; None = no match
    eps: float
    dynamic: bool
    seconds: float
    exprs: list[dict | None] | None = None   # match expressions, for simulated users

    def m(self, role: str, d: int) -> float:
        j = self.roles.index(role) if role in self.roles else -1
        if j < 0 or self.match[j] is None:
            return 0.0
        return self.match[j][d]

    def unnormalised(self, k: int, d: int, eps: float | None = None) -> float:
        e = self.eps if eps is None else eps
        role = self.roles[k]
        if role == "yes":
            return e + (1 - 2 * e) * self.m("yes", d)
        if role == "no":
            return e + (1 - 2 * e) * (1 - self.m("yes", d))
        if role == "not_sure":
            x = self.m("yes", d)
            return NU * (1 + BETA * 4 * x * (1 - x))
        if role in ("a", "b"):
            return e + self.m(role, d)
        if role == "either":
            return NU + GAMMA * min(self.m("a", d), self.m("b", d))
        # choice / surprise
        mk = self.match[k]
        return e + (1.0 if mk is None else mk[d])

    def rows(self, options: list[int], n: int, eps: float | None = None) -> list[list[float]]:
        """P(option | d) for the shown options, normalised over them."""
        out = [[0.0] * n for _ in options]
        for d in range(n):
            u = [self.unnormalised(k, d, eps) for k in options]
            t = sum(u)
            for j in range(len(options)):
                out[j][d] = u[j] / t
        return out


def compile_questions(cat: Catalogue) -> list[CQ]:
    out = []
    for q in cat.questions:
        roles = [o["role"] for o in q["options"]]
        match = []
        for o in q["options"]:
            if o.get("match") is None:
                match.append(None)
            else:
                match.append([evaluate(o["match"], d, cat.families) for d in cat.dishes])
        out.append(CQ(
            index=len(out), id=q["id"], kind=q["kind"], axis=q["axis"], stage=q.get("stage", "mid"),
            roles=roles, option_ids=[o["id"] for o in q["options"]],
            phrases=[o.get("reasonPhrase") for o in q["options"]], match=match,
            eps=float(q.get("reliability", 0.12)), dynamic=bool(q.get("dynamicOptions", False)),
            seconds=seconds(q["kind"], sum(o["role"] not in NEUTRAL for o in q["options"])), exprs=[o.get("match") for o in q["options"]]))
    return out


def grid_question(cat: Catalogue, index: int, qid: str, field: str, values: list[str],
                  eps: float = 0.12) -> CQ:
    """A run-time multi-choice question over one dish field (cuisine, format):
    one `choice` per value, then `surprise` ("something else")."""
    kind = "multi" if len(values) <= 8 else "free_choice"   # bench/answerable.py OPTIONS_PER_KIND
    exprs: list[dict | None] = [{"in": field, "values": [v], "hit": 1, "miss": 0} for v in values]
    exprs.append({"const": 1})
    match = [[evaluate(e, d, cat.families) for d in cat.dishes] for e in exprs]
    return CQ(index=index, id=qid, kind=kind, axis=qid, stage="specific",
              roles=["choice"] * len(values) + ["surprise"], option_ids=list(values) + ["surprise"],
              phrases=[None] * (len(values) + 1), match=match, eps=eps, dynamic=False,
              seconds=seconds(kind, len(values)), exprs=exprs)


def entropy(p: list[float]) -> float:
    return -sum(x * math.log2(x) for x in p if x > 0)
