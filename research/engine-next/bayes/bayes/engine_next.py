"""Next-generation elicitation engine: decide on the slate, not the dish.

Belief: a log-space posterior over the dish the user has in mind (as now).

Decision: the slate of four that maximises the chance that it holds an
acceptable dish,
    V(S) = Σ_t p(t) · max_{s∈S} a(s, t),
where a(s, t) is the engine's acceptance kernel (would someone who wants t
take s?). V is a facility-location function: monotone submodular, so greedy
selection is within 1 − 1/e of the best slate (Nemhauser, Wolsey & Fisher
1978). The first greedy pick is the primary.

Questions: the one with the largest expected gain in V per second,
    EVOI(q) = Σ_a V*(p ⊙ L_a) − V*(p),
the myopic value of information (Chajewska, Koller & Parr 2000; Viappiani &
Boutilier 2010). V* is positively homogeneous, so no normalisation is needed.
Alternatives selectors (dish entropy, cell entropy) are kept for ablations.

Stop: when the best EVOI per second falls under the value of one second of
the user's time, or V* reaches a target, or the cap.

Question kinds: the authored bank (pair, ternary, multi), run-time grids
over cuisine and format, and dish cards ("which of these looks best?" plus
"none of these"), answered under a multinomial-logit choice model.
"""
from __future__ import annotations

import math
import random
from dataclasses import dataclass, field, replace

from .baseline import Asked, Shared, eig
from .context import Context, allowed, log_prior, normalise_log
from .questions import CQ, grid_question, seconds


@dataclass(frozen=True)
class NextConfig:
    name: str = "next"
    # what is optimised
    selector: str = "evoi"            # evoi | eig_dish | eig_cell
    slate: str = "coverage"           # coverage (max) | noisy_or | mmr
    # acceptance kernel a(s, t) = peak · σ((sim − θ) / width); width 0 = hard step
    theta: float = 0.8
    width: float = 0.0
    peak: float = 1.0                 # < 1: even the right kind of dish may not suit today
    distinct: str = ""                # "" | family (cuisine+format) | cuisine: one slate pick per group
    # question kinds
    bank: bool = True
    grid_cuisine: bool = False
    grid_format: bool = False
    grid_sizes: tuple = (4, 6, 8)     # described options per grid; > 8 becomes a free_choice list
    cards: int = 0                    # 0 = no card questions; else cards per round
    card_rounds: int = 2
    card_kappa: float = 25.0
    card_none: float = 0.6
    card_eps: float = 0.12
    # answer model
    tau: float = 1.0                  # likelihood tempering (power likelihood)
    eps: float | None = None          # override per-question reliability
    # stop rule
    stop: str = "voi"                 # voi | cap
    value_per_second: float = 0.006   # success probability one second is worth
    target: float = 0.97
    min_q: int = 1
    cap: int = 6
    top_m: int = 48                   # slate search keeps the top-M single-coverage dishes


def card_seconds(k: int) -> float:
    return seconds("dish_pick", k)


@dataclass
class NState:
    logw: list[float]
    cand: list[int]
    rng: random.Random
    asked: list = field(default_factory=list)
    spent: set = field(default_factory=set)
    pending: Asked | None = None
    done: bool = False
    card_rounds: int = 0
    seconds: float = 0.0
    value: float = 0.0


class NextEngine:
    def __init__(self, shared: Shared, cfg: NextConfig = NextConfig()):
        self.s = shared
        self.cfg = cfg
        self.name = cfg.name
        n = shared.n
        cat = shared.cat
        sim = shared.sim
        # sparse acceptance kernel: for each slate dish s, [(t, a(s, t))]
        self.nbr: list[list[tuple[int, float]]] = []
        for i in range(n):
            row = []
            for j in range(n):
                a = self._accept(sim[i][j])
                if a > 1e-3:
                    row.append((j, a))
            self.nbr.append(row)
        # bank questions (static rows; dynamic bank questions use their compiled match)
        self.bank: list[CQ] = [q for q in shared.qs] if cfg.bank else []
        self.rows: dict[int, list[list[float]]] = {}
        for q in self.bank:
            if not q.dynamic:
                self.rows[q.index] = q.rows(list(range(len(q.roles))), n, cfg.eps)
        base = len(shared.qs)
        self.cuisines = sorted({c for d in cat.dishes for c in d.cuisines})
        self.formats = sorted({d.format for d in cat.dishes})
        self._grid_index = base
        # cells for the eig_cell selector: cuisine/format
        cells = sorted(set(shared.family))
        cid = {c: k for k, c in enumerate(cells)}
        self.cell = [cid[f] for f in shared.family]
        self.ncell = len(cells)
        # slate diversity: at most one pick per group while another group is left
        # (a partition-matroid constraint; greedy keeps 1/2 of the best value)
        if cfg.distinct == "family":
            self.groups = shared.family
        elif cfg.distinct == "cuisine":
            self.groups = [d.cuisines[0] if d.cuisines else "" for d in cat.dishes]
        else:
            self.groups = None

    # -- kernel ---------------------------------------------------------------
    def _accept(self, x: float) -> float:
        c = self.cfg
        if c.width <= 0:
            return c.peak if x >= c.theta else 0.0
        z = (x - c.theta) / c.width
        return c.peak / (1 + math.exp(-z)) if z > -30 else 0.0

    # -- slate value ------------------------------------------------------------
    def value(self, w: list[float], cand: list[int], k: int = 4) -> tuple[float, list[int]]:
        """Greedy facility location. w: unnormalised weight per dish index."""
        nbr = self.nbr
        g = []
        for s in cand:
            v = 0.0
            for t, a in nbr[s]:
                x = w[t]
                if x:
                    v += x * a
            g.append((v, s))
        g.sort(key=lambda x: (-x[0], x[1]))
        pool = [s for _, s in g[: self.cfg.top_m]]
        if not pool:
            return 0.0, []
        noisy = self.cfg.slate == "noisy_or"
        covered: dict[int, float] = {}      # max mode: best a so far; noisy-or: P(every pick so far fails)
        chosen: list[int] = []
        total = 0.0
        group = self.groups
        used: set = set()
        for _ in range(min(k, len(pool))):
            best = None
            free = group is None or any(s not in chosen and group[s] not in used for s in pool)
            for s in pool:
                if s in chosen or (group is not None and free and group[s] in used):
                    continue
                v = 0.0
                for t, a in nbr[s]:
                    x = w[t]
                    if x:
                        if noisy:
                            v += x * a * covered.get(t, 1.0)
                        else:
                            c0 = covered.get(t, 0.0)
                            if a > c0:
                                v += x * (a - c0)
                if best is None or v > best[0] + 1e-15:
                    best = (v, s)
            if best is None:
                break
            chosen.append(best[1])
            if group is not None:
                used.add(group[best[1]])
            total += best[0]
            for t, a in nbr[best[1]]:
                if noisy:
                    covered[t] = covered.get(t, 1.0) * (1 - a)
                elif a > covered.get(t, 0.0):
                    covered[t] = a
        return total, chosen

    def _weights(self, st: NState) -> list[float]:
        w = [0.0] * self.s.n
        p = normalise_log([st.logw[i] for i in st.cand])
        for k, i in enumerate(st.cand):
            w[i] = p[k]
        return w

    # -- session --------------------------------------------------------------
    def start(self, ctx: Context, seed: int, ok: list[bool] | None = None, ask: bool = True) -> NState:
        """`ok`: the diet filter's verdict per dish (the harness passes its own);
        `ask=False`: instant mode, no questions."""
        lp = log_prior(self.s.cat, ctx)
        if ok is None:
            ok = allowed(self.s.cat, ctx.presets)
        logw = [lp[i] if ok[i] else -math.inf for i in range(self.s.n)]
        st = NState(logw=logw, cand=[i for i in range(self.s.n) if ok[i]], rng=random.Random(seed))
        st.done = not ask
        self._advance(st)
        return st

    def answer(self, st: NState, k: int) -> NState:
        a = st.pending
        row = a.rows[k]
        tau = self.cfg.tau
        for i in st.cand:
            st.logw[i] += tau * math.log(row[i])
        st.asked.append((a, k))
        st.seconds += a.seconds
        if a.kind == "cards":
            st.card_rounds += 1
        else:
            st.spent.add(a.cq.axis)
        self._advance(st)
        return st

    def recommend(self, st: NState) -> list[int]:
        w = self._weights(st)
        if self.cfg.slate != "mmr":
            _, slate = self.value(w, st.cand)
            return slate
        # mmr: the baseline's alternatives on this posterior
        from .baseline import BaselineEngine, State
        b = BaselineEngine(self.s)
        bs = State(logw=st.logw, cand=st.cand, asked=[x for x in st.asked if x[0].kind != "cards"])
        return b.recommend(bs)

    # -- planning ---------------------------------------------------------------
    def _candidates(self, st: NState, w: list[float]) -> list[Asked]:
        c = self.cfg
        n = self.s.n
        out: list[Asked] = []
        last = [a.kind for a, _ in st.asked[-2:]]
        blocked = last[0] if len(last) == 2 and last[0] == last[1] else None
        for q in self.bank:
            if q.axis in st.spent or q.kind == blocked:
                continue
            if q.dynamic:
                plan = self._family_grid(q, st, w)
                if plan is not None:
                    out.append(plan)
                continue
            out.append(Asked(q.kind, q, list(range(len(q.roles))), self.rows[q.index]))
        for on, qid, fieldname, values, get in (
                (c.grid_cuisine, "grid_cuisine", "cuisines", self.cuisines, lambda d: d.cuisines),
                (c.grid_format, "grid_format", "format", self.formats, lambda d: [d.format])):
            if on and qid not in st.spent and blocked != "multi":
                for size in c.grid_sizes:
                    if size < len(values) or size == c.grid_sizes[0]:
                        out.append(self._grid(st, w, qid, fieldname, values, get, size))
        if c.cards and st.card_rounds < c.card_rounds:
            out.append(self._cards(st, w))
        return [x for x in out if x is not None]

    def _grid(self, st, w, qid, fieldname, values, get, size) -> Asked:
        mass = {v: 0.0 for v in values}
        for i in st.cand:
            for v in get(self.s.cat.dishes[i]):
                mass[v] += w[i]
        shown = sorted(values, key=lambda v: (-mass[v], v))[:size]
        shown = [v for v in shown if mass[v] > 0] or shown[:2]
        if len(shown) < 2:
            return None
        q = grid_question(self.s.cat, self._grid_index, qid, fieldname, sorted(shown))
        opts = list(range(len(q.roles)))
        return Asked(q.kind, q, opts, q.rows(opts, self.s.n, self.cfg.eps))

    def _family_grid(self, q: CQ, st, w) -> Asked | None:
        """The bank's cuisine-family question: the 4 families with most mass."""
        const = [k for k, r in enumerate(q.roles) if r == "surprise"]
        masses = []
        for k, r in enumerate(q.roles):
            if r == "choice" and q.match[k] is not None:
                m = sum(w[i] * q.match[k][i] for i in st.cand)
                if m >= 0.03:
                    masses.append((m, k))
        if len(masses) < 2:
            return None
        masses.sort(key=lambda x: (-x[0], x[1]))
        opts = sorted(k for _, k in masses[:4]) + const
        return Asked("multi", q, opts, q.rows(opts, self.s.n, self.cfg.eps))

    def _cards(self, st: NState, w) -> Asked:
        c = self.cfg
        if c.slate == "mmr":                     # show the slate the user would get now
            cards = self.recommend(st)[: c.cards]
        else:
            _, cards = self.value(w, st.cand, c.cards)
        sim = self.s.sim
        n = self.s.n
        k = len(cards)
        rows = [[0.0] * n for _ in range(k + 1)]
        none = math.exp(c.card_kappa * c.card_none)
        for t in range(n):
            sc = [math.exp(c.card_kappa * sim[x][t]) for x in cards]
            tot = sum(sc) + none
            for j in range(k):
                rows[j][t] = (1 - c.card_eps) * sc[j] / tot + c.card_eps / (k + 1)
            rows[k][t] = (1 - c.card_eps) * none / tot + c.card_eps / (k + 1)
        return Asked("cards", None, list(range(k + 1)), rows, cards=cards, seconds=card_seconds(k))

    def _score(self, st: NState, w: list[float], v0: float, a: Asked) -> float:
        sel = self.cfg.selector
        if sel == "evoi":
            tot = 0.0
            for row in a.rows:
                wa = [0.0] * len(w)
                for i in st.cand:
                    wa[i] = w[i] * row[i]
                tot += self.value(wa, st.cand)[0]
            return max(0.0, tot - v0) / a.seconds
        p = [w[i] for i in st.cand]
        if sel == "eig_dish":
            return eig(p, st.cand, a.rows) / a.seconds
        # eig over cells: P(a | cell) = Σ_{t∈cell} p(t) L_a(t) / p(cell)
        pc = [0.0] * self.ncell
        for i in st.cand:
            pc[self.cell[i]] += w[i]
        h_a = 0.0
        h_ac = 0.0
        for row in a.rows:
            jc = [0.0] * self.ncell
            for i in st.cand:
                jc[self.cell[i]] += w[i] * row[i]
            pa = sum(jc)
            if pa > 0:
                h_a -= pa * math.log2(pa)
            for k in range(self.ncell):
                if jc[k] > 0:
                    h_ac -= jc[k] * math.log2(jc[k] / pc[k])
        return max(0.0, h_a - h_ac) / a.seconds

    def _advance(self, st: NState) -> None:
        c = self.cfg
        st.pending = None
        if st.done or len(st.asked) >= c.cap or len(st.cand) <= 1:
            st.done = True
            return
        w = self._weights(st)
        v0, _ = self.value(w, st.cand)
        st.value = v0
        plans = self._candidates(st, w)
        if not plans:
            st.done = True
            return
        scored = [(self._score(st, w, v0, a), k, a) for k, a in enumerate(plans)]
        best = max(scored, key=lambda x: (x[0], -x[1]))
        if len(st.asked) >= c.min_q and c.stop == "voi":
            gain = best[0] if c.selector == "evoi" else self._evoi_per_sec(st, w, v0, best[2])
            if v0 >= c.target or gain < c.value_per_second:
                st.done = True
                return
        st.pending = best[2]

    def _evoi_per_sec(self, st, w, v0, a) -> float:
        tot = 0.0
        for row in a.rows:
            wa = [0.0] * len(w)
            for i in st.cand:
                wa[i] = w[i] * row[i]
            tot += self.value(wa, st.cand)[0]
        return max(0.0, tot - v0) / a.seconds


def variant(base: NextConfig, **kw) -> NextConfig:
    return replace(base, **kw)
