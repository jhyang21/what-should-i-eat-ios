"""Offline question policies shipped as data.

A `PolicyTable` maps an answer path ("q1=a|q2=yes") to the next question
(and, for run-time questions, the options to show) or to STOP. The phone
walks it with one dictionary lookup per step; the posterior and the slate
are still computed online from the session's real prior and diet filter,
so a table only decides *what to ask*, never *what to show*.

Tables are built by expanding every answer path under a training belief
(a mixture of context priors for one meal slot) and asking an expensive
selector what to do at each node. Selectors:

- "voi":  one-step value of information on the coverage objective.
- "voi2": two-step look-ahead on the same objective (non-myopic).

Fallbacks when the table does not fit the live session (path missing, the
question's axis already spent, or the question tells the live posterior
almost nothing, e.g. after a diet filter removed its subject): "online"
asks the online selector; "skip" stops.
"""
from __future__ import annotations

import copy
import json
import math

from . import model as M

STOP = "STOP"


def path_key(path: list) -> str:
    return "|".join(f"{q}={o}" for q, o in path)


class PolicyTable:
    def __init__(self, entries: dict, meta: dict | None = None, fallback: str = "online",
                 min_eig: float = 0.0, online_cfg=None):
        self.entries = entries
        self.meta = meta or {}
        self.fallback = fallback
        self.min_eig = min_eig
        self.online_cfg = online_cfg   # selector used on fallback ("voi" or "eig")

    def to_json(self) -> str:
        return json.dumps({"meta": self.meta, "entries": self.entries}, sort_keys=True, separators=(",", ":"))

    @staticmethod
    def from_json(s: str, **kw) -> "PolicyTable":
        x = json.loads(s)
        return PolicyTable(x["entries"], x.get("meta"), **kw)

    def lookup(self, sess, p: list, sup: list):
        e = self.entries.get(path_key(sess.path))
        if e == STOP:
            return None
        plan = None
        if e is not None:
            plan = self._plan(sess, e, p, sup)
        if plan is not None:
            sess.table_hits = getattr(sess, "table_hits", 0) + 1
            return plan
        sess.table_misses = getattr(sess, "table_misses", 0) + 1
        if self.fallback == "online" and len(sess.asked) < sess.e.cfg.cap:
            return online_choice(sess, p, sup, self.online_cfg or "voi")
        return None

    def _plan(self, sess, e: dict, p: list, sup: list):
        cq = sess.e.bank_by_id.get(e["q"])
        if cq is None or cq.axis in sess.spent:
            return None
        if cq.q.dynamic:
            opts = [k for k, o in enumerate(cq.q.options) if o.id in e["o"]]
            rows, ent = cq.rows_for(opts, sess.e.n)
            plan = M.Plan(cq, opts, rows, ent)
        else:
            plan = M.static_plan(cq)
        if self.min_eig > 0 and M.eig(p, sup, plan.rows, plan.ent) < self.min_eig:
            return None
        return plan


def online_choice(sess, p: list, sup: list, selector: str):
    """The online selector's pick under budget semantics (no stop test)."""
    plans = sess.allowed_plans(p)
    if not plans:
        return None
    if selector == "eig":
        sess.score_eig(plans, p)
    else:
        base = sess.value(p, sup)
        for pl in plans:
            pl.eig = sess.voi(pl, p, sup, base)
            pl.score = pl.eig / sess.price(pl)
    return sess.choose(plans)


# --- building -------------------------------------------------------------

def _clone(s):
    c = copy.copy(s)
    c.logw = list(s.logw)
    c.asked = list(s.asked)
    c.spent = set(s.spent)
    c.path = list(s.path)
    c.shapes = list(s.shapes)
    c.excluded = set(s.excluded)
    return c


def two_step_choice(sess, p: list, sup: list, cost: float, top: int = 8, inner_top: int = 10):
    """Two-step look-ahead: value(q) = sum_a P(a) * max(F*(p_a),
    max_q' E[F*(p_aa')] - cost * sec(q')) - cost * sec(q). Candidates are
    pruned to the `top` questions by one-step VOI (and `inner_top` inside)."""
    plans = sess.allowed_plans(p)
    if not plans:
        return None, 0.0
    base = sess.value(p, sup)
    for pl in plans:
        pl.eig = sess.voi(pl, p, sup, base)
    plans.sort(key=lambda pl: (-(pl.eig - cost * sess.price(pl)), pl.cq.id))
    best = None
    n = sess.e.n
    for pl in plans[:top]:
        tot = 0.0
        for k, row in enumerate(pl.rows):
            pa = 0.0
            for i in sup:
                pa += p[i] * row[i]
            if pa <= 1e-12:
                continue
            child = _clone(sess)
            child.pending = pl
            child.answer(k)
            q = child.posterior()
            vq = child.value(q, sup)
            inner = child.allowed_plans(q)
            bestc = vq
            if len(child.asked) < sess.e.cfg.cap:
                for pl2 in inner:
                    pl2.eig = child.voi(pl2, q, sup, vq)
                inner.sort(key=lambda x: -(x.eig - cost * sess.price(x)))
                for pl2 in inner[:inner_top]:
                    bestc = max(bestc, vq + pl2.eig - cost * sess.price(pl2))
            tot += pa * bestc
        val = tot - base - cost * sess.price(pl)
        if best is None or val > best[1] + 1e-12:
            best = (pl, val)
    return best


def build(engine, contexts_logp: list, allowed: list, selector: str = "voi", cost: float = 0.0,
          budget: int = 5, min_questions: int = 0, prior_weights: list | None = None,
          min_reach: float = 0.0, progress=None, **table_kw) -> PolicyTable:
    """Expand answer paths up to `budget` questions under the mixture of the
    given context priors and record the selector's choice at each.

    Paths the mixture reaches with probability below `min_reach` are not
    expanded; a session that lands there uses the table's fallback. Leaves at
    the budget are not stored (the engine stops there by itself)."""
    from .catalogue import normalise
    w = prior_weights or [1.0 / len(contexts_logp)] * len(contexts_logp)
    mix = [0.0] * engine.n
    for lp, wt in zip(contexts_logp, w):
        p = normalise(lp, allowed)
        for i in allowed:
            mix[i] += wt * p[i]
    logmix = [math.log(x) if x > 0 else -math.inf for x in mix]
    root = engine.session(None, allowed, 0, logmix)
    entries: dict = {}
    stack = [(root, 1.0)]
    while stack:
        s, reach = stack.pop()
        if len(s.asked) >= budget:
            continue
        p = s.posterior()
        sup = s.live()
        if len(sup) <= 1:
            entries[path_key(s.path)] = STOP
            continue
        if selector == "voi2":
            pl, val = two_step_choice(s, p, sup, cost)
            if pl is not None and len(s.asked) >= min_questions and val <= 0:
                pl = None
        else:
            pl = online_choice(s, p, sup, selector)
            if pl is not None and len(s.asked) >= min_questions and cost > 0:
                if pl.eig - cost * s.price(pl) <= 0:
                    pl = None
        if pl is None:
            entries[path_key(s.path)] = STOP
            continue
        entries[path_key(s.path)] = {"q": pl.cq.id, "o": [pl.cq.q.options[k].id for k in pl.options]}
        if progress:
            progress(len(entries))
        for k, row in enumerate(pl.rows):
            pa = sum(p[i] * row[i] for i in sup)
            if reach * pa < min_reach:
                continue
            c = _clone(s)
            c.pending = pl
            c.answer(k)
            stack.append((c, reach * pa))
    return PolicyTable(entries, {"selector": selector, "cost": cost, "budget": budget,
                                 "min_reach": min_reach, "nodes": len(entries)}, **table_kw)
