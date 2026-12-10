"""A quick port of the current engine's guided loop (origin/engine,
Session.swift + Planner.swift + Recommend.swift) for prototyping before the
shared harness lands. Refinement, learning and reasons are left out; the
question choice, stop rule, alternatives and wildcard follow the Swift code.
Final numbers come from the shared harness's own baseline port, not this one.
"""
from __future__ import annotations

import math
import random
from dataclasses import dataclass, field

from .catalogue import Catalogue, similarity_matrix
from .context import Context, allowed, log_prior, normalise_log
from .questions import CQ, NEUTRAL, compile_questions, entropy, seconds

TIE_BAND = 0.05
MIN_Q, CAP = 2, 6
STOP_TOP, STOP_RATIO, STOP_DIVERSE, STOP_SCORE = 0.35, 1.5, 0.70, 0.05
MMR_LAMBDA, MAX_ALT_SIM = 0.7, 0.85
CUISINE_GROUPS, CUISINE_MIN_MASS = 4, 0.03


@dataclass
class Asked:
    kind: str
    cq: CQ | None
    options: list[int]                 # indices into cq options
    rows: list[list[float]]            # P(option | d), per shown option
    score: float = 0.0
    cards: list[int] = field(default_factory=list)
    seconds: float = 0.0

    def __post_init__(self):
        if not self.seconds and self.cq is not None:
            shown = sum(self.cq.roles[k] not in NEUTRAL for k in self.options)
            self.seconds = seconds(self.cq.kind, shown)

    @property
    def option_ids(self) -> list[str]:
        return [self.cq.option_ids[k] for k in self.options] if self.cq else [str(c) for c in self.cards] + ["none"]


@dataclass
class State:
    logw: list[float]
    cand: list[int]
    asked: list[tuple[Asked, int]] = field(default_factory=list)
    spent: set = field(default_factory=set)
    rng: random.Random = None
    pending: Asked | None = None
    done: bool = False


class Shared:
    """Per-catalogue work shared by every session."""

    def __init__(self, cat: Catalogue, sim: list[list[float]] | None = None):
        self.cat = cat
        self.n = cat.n
        self.qs = compile_questions(cat)
        self.sim = sim if sim is not None else similarity_matrix(cat)
        self.family = [d.family_key(cat.families) for d in cat.dishes]
        self.static_rows = {q.index: q.rows(list(range(len(q.roles))), self.n) for q in self.qs if not q.dynamic}


def posterior(st: State) -> list[float]:
    return normalise_log([st.logw[i] for i in st.cand])


def eig(p: list[float], cand: list[int], rows: list[list[float]]) -> float:
    h_a = 0.0
    h_ad = [0.0] * len(cand)
    for row in rows:
        pa = 0.0
        for k, i in enumerate(cand):
            x = row[i]
            pa += p[k] * x
            if x > 0:
                h_ad[k] -= x * math.log2(x)
        if pa > 0:
            h_a -= pa * math.log2(pa)
    return max(0.0, h_a - sum(p[k] * h_ad[k] for k in range(len(cand))))


class BaselineEngine:
    name = "baseline"

    def __init__(self, shared: Shared):
        self.s = shared

    # -- session -----------------------------------------------------------
    def start(self, ctx: Context, seed: int) -> State:
        lp = log_prior(self.s.cat, ctx)
        ok = allowed(self.s.cat, ctx.presets)
        logw = [lp[i] if ok[i] else -math.inf for i in range(self.s.n)]
        st = State(logw=logw, cand=[i for i in range(self.s.n) if ok[i]], rng=random.Random(seed))
        self._advance(st)
        return st

    def answer(self, st: State, k: int) -> State:
        a = st.pending
        row = a.rows[k]
        for i in st.cand:
            st.logw[i] += math.log(row[i])
        st.asked.append((a, k))
        st.spent.add(a.cq.axis)
        self._advance(st)
        return st

    def skip(self, st: State) -> State:
        st.done = True
        st.pending = None
        return st

    # -- planning ------------------------------------------------------------
    def _plans(self, st: State, p: list[float]) -> list[Asked]:
        first = not st.asked
        kinds = [a.cq.kind for a, _ in st.asked[-2:]]
        blocked = kinds[0] if len(kinds) == 2 and kinds[0] == kinds[1] else None
        out = []
        for q in self.s.qs:
            if q.axis in st.spent:
                continue
            if first and not (q.kind == "pair" and q.stage == "broad"):
                continue
            if q.kind == blocked:
                continue
            if q.dynamic:
                plan = self._dynamic(q, st, p)
                if plan is None:
                    continue
            else:
                rows = self.s.static_rows[q.index]
                g = eig(p, st.cand, rows)
                plan = Asked(q.kind, q, list(range(len(q.roles))), rows, g / q.seconds)
            out.append(plan)
        return out

    def _dynamic(self, q: CQ, st: State, p: list[float]) -> Asked | None:
        const = [k for k, r in enumerate(q.roles) if r == "surprise"]
        pool = []
        for k, r in enumerate(q.roles):
            if r == "choice" and q.match[k] is not None:
                mass = sum(p[j] * q.match[k][i] for j, i in enumerate(st.cand))
                if mass >= CUISINE_MIN_MASS:
                    pool.append(k)
        if len(pool) < 2:
            return None
        chosen: list[int] = []
        best = 0.0
        while len(chosen) < CUISINE_GROUPS and pool:
            pick = None
            for o in pool:
                opts = sorted(chosen + [o]) + const
                g = eig(p, st.cand, q.rows(opts, self.s.n))
                if pick is None or g > pick[1] + 1e-12:
                    pick = (o, g)
            chosen.append(pick[0])
            pool.remove(pick[0])
            best = pick[1]
        if len(chosen) < 2:
            return None
        opts = sorted(chosen) + const
        a = Asked(q.kind, q, opts, q.rows(opts, self.s.n))
        a.score = best / a.seconds
        return a

    def _advance(self, st: State) -> None:
        st.pending = None
        if st.done or len(st.cand) <= 1 or len(st.asked) >= CAP:
            st.done = True
            return
        p = posterior(st)
        plans = self._plans(st, p)
        if not plans:
            st.done = True
            return
        top = max(x.score for x in plans)
        near = [x for x in plans if x.score >= top * (1 - TIE_BAND)]
        best = near[0] if len(near) == 1 else near[st.rng.randrange(len(near))]
        if len(st.asked) < MIN_Q or not self._should_stop(st, p, best):
            st.pending = best
            return
        st.done = True

    def _should_stop(self, st: State, p: list[float], best: Asked) -> bool:
        if best.score < STOP_SCORE:
            return True
        order = sorted(range(len(p)), key=lambda k: (-p[k], st.cand[k]))
        p1 = p[order[0]]
        p2 = p[order[1]] if len(order) > 1 else 0.0
        if p1 >= STOP_TOP and (p2 == 0 or p1 / p2 >= STOP_RATIO):
            return True
        slate = self._diverse(st, p, order[0])
        return sum(p[st.cand.index(i)] for i in slate) >= STOP_DIVERSE

    # -- recommendation ------------------------------------------------------
    def _diverse(self, st: State, p: list[float], first: int, count: int = 3) -> list[int]:
        sim, fam = self.s.sim, self.s.family
        primary = st.cand[first]
        chosen = [primary]
        pmax = max(p)
        max_sim = [sim[i][primary] for i in st.cand]
        used = {first}
        while len(chosen) < count + 1:
            best = None
            for k, i in enumerate(st.cand):
                if k in used or fam[i] == fam[primary] or max_sim[k] > MAX_ALT_SIM:
                    continue
                v = MMR_LAMBDA * (p[k] / pmax if pmax > 0 else 0) - (1 - MMR_LAMBDA) * max_sim[k]
                if best is None or v > best[1]:
                    best = (k, v)
            if best is None:
                break
            used.add(best[0])
            i = st.cand[best[0]]
            chosen.append(i)
            for k, j in enumerate(st.cand):
                max_sim[k] = max(max_sim[k], sim[j][i])
        return chosen

    def recommend(self, st: State) -> list[int]:
        p = posterior(st)
        order = sorted(range(len(p)), key=lambda k: (-p[k], st.cand[k]))
        slate = self._diverse(st, p, order[0])
        if len(slate) > 1:
            w = self._wildcard(st, p, slate[0], slate[1:-1])
            if w is not None:
                slate[-1] = w
        return slate

    def _wildcard(self, st: State, p: list[float], primary: int, keep: list[int]) -> int | None:
        cat, sim, fam = self.s.cat, self.s.sim, self.s.family
        chosen = [primary] + keep
        best = None
        for k, i in enumerate(st.cand):
            if i in chosen or fam[i] == fam[primary]:
                continue
            if any(sim[c][i] > MAX_ALT_SIM for c in chosen):
                continue
            if any(cat.dishes[c].cuisines[0] == cat.dishes[i].cuisines[0] for c in chosen):
                continue
            fits = True
            for a, kk in st.asked:
                m = answer_match(a, kk)
                if m is not None and m[i] < 0.5:
                    fits = False
                    break
            if not fits:
                continue
            if best is None or p[k] > best[1]:
                best = (i, p[k])
        return None if best is None else best[0]


def answer_match(a: Asked, k: int) -> list[float] | None:
    """m(d) of the chosen option; None for either / not sure / surprise."""
    q = a.cq
    if q is None:
        return None
    role = q.roles[a.options[k]]
    if role in ("a", "b", "choice", "yes"):
        return q.match[a.options[k]]
    if role == "no":
        y = q.match[q.roles.index("yes")]
        return [1 - x for x in y]
    return None
