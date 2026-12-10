"""Configurable engine: question selector x stop rule x slate builder.

`EngineConfig()` with defaults reproduces the current Swift engine
(greedy EIG per second, spec pacing, spec stop rule, MMR slate with a
wildcard). The other settings are the research variants:

- selector "voi": value of information on the slate objective,
  E_a[F*(p | a)] - F*(p), where F* is the greedy coverage slate value.
- stop "cost": ask while the best question's VOI exceeds c x seconds.
- stop "budget": exactly k questions (equal-budget comparisons).
- slate "coverage": greedy probabilistic coverage (slate.py).
- policy: an offline table keyed by the answer path (policy_table.py)
  chooses the question; the posterior and slate are still computed online.
"""
from __future__ import annotations

import math
import random
from dataclasses import dataclass, field

from . import model as M
from .catalogue import Catalogue, log_prior, normalise
from .slate import Kernel, coverage_slate, coverage_value_fast, mmr_slate

REFINE_SECONDS = 1.5   # bench/costs.py REFINE_SECONDS
FLAT_PRICE = 2.5       # "flat" time model: every screen costs the same


@dataclass
class EngineConfig:
    selector: str = "eig"          # eig | voi | policy
    stop: str = "spec"             # spec | cost | budget
    slate: str = "mmr"             # mmr | coverage
    pacing: bool = True            # spec pacing rules
    budget: int = 4                # for stop == budget
    cost_per_second: float = 0.01  # for stop == cost (hit probability per second)
    min_questions: int = 2
    cap: int = 6
    tie_band: float = 0.05
    stop_top_mass: float = 0.35
    stop_top_ratio: float = 1.5
    stop_diverse_mass: float = 0.70
    stop_min_score: float = 0.05
    kernel: str = "hard"           # engine-side acceptance kernel: hard | soft
    voi_pool: int = 25
    policy: object = None          # PolicyTable when selector == policy
    questions: list | None = None  # override the bank (ablations, generated questions)
    # What a question costs the engine when it ranks questions: "bench" =
    # seconds from the bench's time table; "flat" = one unit per screen, so
    # the choice does not lean on time constants nobody has measured yet.
    time_model: str = "bench"
    name: str = "baseline"


class Engine:
    def __init__(self, cat: Catalogue, cfg: EngineConfig, kernel: Kernel | None = None):
        self.cat = cat
        self.cfg = cfg
        self.bank = M.compile_bank(cat, cfg.questions)
        self.bank_by_id = {cq.id: cq for cq in self.bank}
        self.n = len(cat)
        self.sim = cat.sim_matrix()
        self.kernel = kernel or Kernel(cat, cfg.kernel)

    def session(self, ctx, allowed: list, seed: int, logp: list | None = None) -> "Session":
        return Session(self, ctx, allowed, seed, logp)


class Session:
    def __init__(self, eng: Engine, ctx, allowed: list, seed: int, logp: list | None):
        self.e = eng
        self.ctx = ctx
        self.support = list(allowed)
        lp = logp if logp is not None else log_prior(eng.cat, ctx)
        allowed_set = set(allowed)
        self.logw = [lp[i] if i in allowed_set else -math.inf for i in range(eng.n)]
        self.rng = random.Random(seed)
        self.asked: list = []      # (Plan, chosen option position)
        self.spent: set = set()
        self.path: list = []       # (question id, option id) for the policy table
        self.seconds = 0.0
        self.shapes: list = []     # (kind, described options shown) per screen, for other time models
        self.pending = None
        self.excluded: set = set()

    # -- belief ------------------------------------------------------------
    def posterior(self) -> list:
        sup = [i for i in self.support if i not in self.excluded]
        return normalise(self.logw, sup)

    def live(self) -> list:
        return [i for i in self.support if i not in self.excluded]

    # -- questions ---------------------------------------------------------
    def allowed_plans(self, p: list) -> list:
        cfg = self.e.cfg
        first = not self.asked
        kinds = [pl.cq.kind for pl, _ in self.asked[-2:]]
        blocked = kinds[0] if len(kinds) == 2 and kinds[0] == kinds[1] else None
        out = []
        sup = self.live()
        for cq in self.e.bank:
            if cq.axis in self.spent:
                continue
            if cfg.pacing:
                if first and not (cq.kind == "pair" and cq.q.stage == "broad"):
                    continue
                if cq.kind == blocked:
                    continue
            if cq.q.dynamic:
                pl = M.dynamic_plan(cq, p, sup, self.e.n)
                if pl is None:
                    continue
            else:
                pl = M.static_plan(cq)
            out.append(pl)
        return out

    def price(self, pl) -> float:
        return pl.seconds if self.e.cfg.time_model == "bench" else FLAT_PRICE

    def score_eig(self, plans: list, p: list) -> None:
        sup = self.live()
        for pl in plans:
            pl.eig = M.eig(p, sup, pl.rows, pl.ent)
            pl.score = pl.eig / self.price(pl)

    def value(self, p: list, sup: list) -> float:
        return coverage_value_fast(p, sup, self.e.kernel, pool=self.e.cfg.voi_pool)

    def voi(self, pl, p: list, sup: list, base: float) -> float:
        tot = 0.0
        n = self.e.n
        for row in pl.rows:
            pa = 0.0
            for i in sup:
                pa += p[i] * row[i]
            if pa <= 1e-12:
                continue
            q = [0.0] * n
            for i in sup:
                q[i] = p[i] * row[i] / pa
            tot += pa * self.value(q, sup)
        return tot - base

    def choose(self, plans: list):
        if not plans:
            return None
        best = max(pl.score for pl in plans)
        near = [pl for pl in plans if pl.score >= best * (1 - self.e.cfg.tie_band)]
        if len(near) == 1:
            return near[0]
        return near[self.rng.randrange(len(near))]

    # -- stepping ----------------------------------------------------------
    def next(self):
        """("ask", Plan) or ("recommend", slate)."""
        cfg = self.e.cfg
        p = self.posterior()
        sup = self.live()
        self.pending = None
        nq = len(self.asked)
        if len(sup) > 1 and nq < cfg.cap and not (cfg.stop == "budget" and nq >= cfg.budget):
            plan = self.pick_question(p, sup)
            if plan is not None:
                self.pending = plan
                return "ask", plan
        return "recommend", self.slate(p, sup)

    def pick_question(self, p: list, sup: list):
        cfg = self.e.cfg
        nq = len(self.asked)
        if cfg.selector == "policy":
            return cfg.policy.lookup(self, p, sup)
        plans = self.allowed_plans(p)
        if not plans:
            return None
        if cfg.selector == "eig":
            self.score_eig(plans, p)
        else:
            base = self.value(p, sup)
            for pl in plans:
                pl.eig = self.voi(pl, p, sup, base)
                pl.score = pl.eig / self.price(pl)
        best = self.choose(plans)
        if cfg.stop == "budget" or nq < cfg.min_questions:
            return best
        if cfg.stop == "cost":
            # Ask while some question's VOI beats its time cost.
            if max(pl.eig - cfg.cost_per_second * self.price(pl) for pl in plans) <= 0:
                return None
            return best
        return None if self.spec_stop(p, sup, best) else best

    def spec_stop(self, p: list, sup: list, best) -> bool:
        cfg = self.e.cfg
        sc = best.score if self.e.cfg.selector == "eig" else M.eig(p, sup, best.rows, best.ent) / self.price(best)
        if sc < cfg.stop_min_score:
            return True
        r = sorted(sup, key=lambda i: (-p[i], i))
        p1 = p[r[0]]
        p2 = p[r[1]] if len(r) > 1 else 0
        if p1 >= cfg.stop_top_mass and (p2 == 0 or p1 / p2 >= cfg.stop_top_ratio):
            return True
        slate = mmr_slate(self.e.cat, p, sup, [], wildcard=False)
        return sum(p[i] for i in slate) >= cfg.stop_diverse_mass

    def answer(self, k: int) -> None:
        """Answer with position k among the pending plan's options."""
        pl = self.pending
        row = pl.rows[k]
        for i in self.live():
            if self.logw[i] > -math.inf:
                self.logw[i] += math.log(row[i])
        self.asked.append((pl, k))
        self.spent.add(pl.cq.axis)
        self.path.append((pl.cq.id, pl.cq.q.options[pl.options[k]].id))
        self.seconds += pl.seconds
        self.shapes.append((pl.cq.kind, sum(1 for o in pl.options if pl.cq.roles[o] not in M.NEUTRAL_ROLES)))
        self.pending = None

    def answered_matches(self) -> list:
        """m(d) of each citable answer (for the wildcard rule)."""
        out = []
        for pl, k in self.asked:
            o = pl.options[k]
            opt = pl.cq.q.options[o]
            if opt.role in ("a", "b", "choice", "yes") and pl.cq.match[o]:
                out.append(pl.cq.match[o])
            elif opt.role == "no":
                y = next(j for j, x in enumerate(pl.cq.q.options) if x.role == "yes")
                out.append([1 - v for v in pl.cq.match[y]])
        return out

    def slate(self, p: list, sup: list) -> list:
        if self.e.cfg.slate == "coverage":
            s, _ = coverage_slate(p, sup, self.e.kernel, self.e.sim)
            return s
        return mmr_slate(self.e.cat, p, sup, self.answered_matches())

    # -- refinement as observations --------------------------------------
    def none_of_these(self, slate: list, miss_eps: float = 0.1) -> None:
        """The user rejected every shown dish: down-weight targets each
        shown dish would have satisfied (likelihood of a rejection), and
        exclude the shown dishes."""
        kern = self.e.kernel
        factor = {}
        for s in slate:
            for t, k in kern.cover[s]:
                factor[t] = factor.get(t, 1.0) * (1 - (1 - miss_eps) * k)
        for t, f in factor.items():
            if self.logw[t] > -math.inf:
                self.logw[t] += math.log(max(f, 1e-9))
        self.excluded.update(slate)
        self.seconds += REFINE_SECONDS
