"""Simulated people for the quick prototype runs (the shared harness on
`engine-next-harness` replaces these for the final numbers).

* `Answerer` answers questions like `SimUser.swift` does, from a target
  dish's catalogue attributes seen with noise. The spec-sim diagnosis
  (exp_diagnose.py) also uses `ACCEPT_SIM`: that sim is the engine's own
  model run backwards, so its numbers are provisional.
* `LifeUser` is a long-lived person whose truth is their own utility, part
  of which no catalogue field can express (`visible_share`); see its
  docstring. It has staples, slot routines (breakfast repeats, dinner
  varies), satiation that decays over days, meals eaten off the app, and
  optional drift.

Every number below is an assumption about real habits. REPORT.md lists which
results depend on which assumption. Final numbers come from the shared bench.
"""

from __future__ import annotations

import math

from . import catalogue as catmod
from .rng import SplitMix64, derive

ACCEPT_SIM = 0.8  # A(t) = {d : sim(d, t) >= 0.8}, spec section 7


class Answerer:
    """Answers like `SimUser.swift`: flat error ε, "not sure" 10-20%, each
    attribute perceived off by one with probability 0.2."""

    def __init__(self, cat, target, eps, rng: SplitMix64):
        self.cat = cat
        self.target = target
        self.eps = eps
        self.not_sure = 0.10 + 0.10 * rng.next_double()
        d = cat.dishes[target]
        attr = dict(d["attr"])
        for a in cat.attributes:
            v = attr.get(a["id"])
            if v is None:
                continue
            if rng.next_double() < 0.2:
                step = -1 if rng.next_double() < 0.5 else 1
                attr[a["id"]] = min(a["max"], max(a["min"], v + step))
        self.perceived = dict(d)
        self.perceived["attr"] = attr
        self.rng = SplitMix64(rng.next())

    def m(self, q, k):
        o = q.options[k]
        if o.get("match") is None:
            return 0.0
        return float(catmod._match(o["match"], self.perceived, self.cat.families))

    def __call__(self, q, option_ids):
        rng = self.rng
        roles = {q.options[k]["role"]: j for j, k in enumerate(option_ids)}
        if q.kind == "pair":
            a, b, e = roles.get("a"), roles.get("b"), roles.get("either")
            if rng.next_double() < self.not_sure and e is not None:
                return e
            if rng.next_double() < self.eps and a is not None and b is not None:
                return a if rng.next_double() < 0.5 else b
            ma = self.m(q, option_ids[a]) if a is not None else 0
            mb = self.m(q, option_ids[b]) if b is not None else 0
            if ma > mb and a is not None:
                return a
            if mb > ma and b is not None:
                return b
            return e if e is not None else (a if a is not None else 0)
        if q.kind == "ternary":
            y, n, ns = roles.get("yes"), roles.get("no"), roles.get("not_sure")
            if rng.next_double() < self.not_sure and ns is not None:
                return ns
            say_yes = self.m(q, option_ids[y]) >= 0.5 if y is not None else False
            if rng.next_double() < self.eps:
                say_yes = not say_yes
            r = y if say_yes else n
            return r if r is not None else 0
        # multi
        choices = [j for j, k in enumerate(option_ids) if q.options[k]["role"] == "choice"]
        surprise = roles.get("surprise")
        if rng.next_double() < self.not_sure and surprise is not None:
            return surprise
        if rng.next_double() < self.eps and choices:
            return choices[rng.next_int(len(choices))]
        best = None
        for j in choices:
            mm = self.m(q, option_ids[j])
            if best is None or mm > best[1]:
                best = (j, mm)
        if best is not None and best[1] >= 0.5:
            return best[0]
        if surprise is not None:
            return surprise
        return best[0] if best is not None else 0


def softmax_draw(logits, rng, allowed=None):
    mx = max(x for i, x in enumerate(logits) if allowed is None or allowed[i])
    w = [math.exp(x - mx) if (allowed is None or allowed[i]) else 0.0 for i, x in enumerate(logits)]
    return rng.choice_weighted(w)


def softmax(logits, allowed=None):
    mx = max(x for i, x in enumerate(logits) if allowed is None or allowed[i])
    w = [math.exp(x - mx) if (allowed is None or allowed[i]) else 0.0 for i, x in enumerate(logits)]
    s = sum(w)
    return [x / s for x in w]


class LifeParams:
    """Population assumptions for `LifeUser`, in one place so each one is a
    keyword away from an ablation. None of these is measured."""

    def __init__(self, **kw):
        self.visible_share = 0.5     # share of taste variance the catalogue's fields can express
        self.taste_sd = 1.2          # total sd of the stable personal taste (log-odds)
        self.latent_dims = 6         # hidden dish factors the catalogue does not record
        self.base_weight = (0.6, 1.0)  # how much the person follows the population prior
        self.staples = (1, 4)        # favourite dishes (count range), +staple_boost
        self.staple_boost = 1.5
        self.routine_slots = {"breakfast": 0.7, "lunch": 0.3}  # P(a routine in that slot)
        self.routine_boost = 2.5
        self.sat_dish = (0.5, 2.5)   # same-dish satiation amplitude (range over people)
        self.sat_dish_days = (3.0, 10.0)
        self.sat_cuisine = (0.0, 1.0)
        self.sat_cuisine_days = 2.0
        self.mood_sd = 0.8           # session-to-session noise per dish (Gumbel scale)
        self.accept_gap = 1.0        # acceptable now: utility within this of the best ...
        self.accept_max = 10         # ... at most this many dishes
        self.drift_prob = 0.0        # chance of a taste shift during the life
        self.drift_rho = 0.8         # share of the taste redrawn at the shift
        self.app_share = 0.4         # share of meals that go through the app
        self.meals = {"breakfast": 0.5, "lunch": 0.8, "dinner": 0.9}  # P(a meal in the slot)
        self.instant_share = (0.2, 0.8)  # range over people of P(instant | app session)
        for k, v in kw.items():
            if not hasattr(self, k):
                raise KeyError(k)
            setattr(self, k, v)


MEAL_TIMES = {"breakfast": (7 * 60, 9 * 60 + 30), "lunch": (11 * 60 + 45, 13 * 60 + 45),
              "dinner": (18 * 60, 20 * 60 + 30)}

_WORLD = {}


def world_latent(cat, dims, seed=0x5EED):
    """Hidden per-dish factors, the same for every simulated person: the
    things a person tastes that no catalogue field records."""
    key = (id(cat), dims, seed)
    if key not in _WORLD:
        rng = SplitMix64(seed)
        _WORLD[key] = [[rng.normal() for _ in range(dims)] for _ in range(cat.n)]
    return _WORLD[key]


def _standardise(xs):
    m = sum(xs) / len(xs)
    v = sum((x - m) ** 2 for x in xs) / len(xs)
    s = math.sqrt(v) if v > 0 else 1.0
    return [(x - m) / s for x in xs]


class LifeUser:
    """A long-lived person. Truth is the person's own utility, never the
    catalogue's similarity: `acceptable(now)` is the set of dishes within
    `accept_gap` of the person's best dish at that moment.

    Stable taste = sqrt(v) * visible + sqrt(1 - v) * hidden, each part
    standardised over the catalogue, v = `visible_share`:
      visible: cuisine family + cuisine + format + protein + attributes, the
               fields an engine reads;
      hidden:  loadings on `world_latent` factors plus a per-dish term.
    """

    def __init__(self, cat, seed, params: LifeParams):
        self.cat = cat
        self.P = P = params
        rng = SplitMix64(derive(seed, 1))
        self.rng_seed = seed
        self.base_weight = P.base_weight[0] + (P.base_weight[1] - P.base_weight[0]) * rng.next_double()
        self.instant_share = P.instant_share[0] + (P.instant_share[1] - P.instant_share[0]) * rng.next_double()
        self.taste = self._draw_taste(rng)
        lo, hi = P.staples
        k = lo + rng.next_int(hi - lo + 1)
        order = sorted(range(cat.n), key=lambda i: -self.taste[i])
        top = order[:40]
        self.staples = set()
        while len(self.staples) < k:
            self.staples.add(top[rng.next_int(len(top))])
        self.routines = {}
        for s, pr in sorted(P.routine_slots.items()):
            if rng.next_double() < pr:
                pool = [i for i in order[:150] if cat.dishes[i]["slots"].get(s, 0.0) >= 0.7]
                if pool:
                    m = 1 + rng.next_int(2)
                    self.routines[s] = set(pool[rng.next_int(min(len(pool), 10))] for _ in range(m))
        self.sat_dish = P.sat_dish[0] + (P.sat_dish[1] - P.sat_dish[0]) * rng.next_double()
        self.sat_dish_days = P.sat_dish_days[0] + (P.sat_dish_days[1] - P.sat_dish_days[0]) * rng.next_double()
        self.sat_cuisine = P.sat_cuisine[0] + (P.sat_cuisine[1] - P.sat_cuisine[0]) * rng.next_double()
        self.drift_day = None
        self.taste_after = None
        if rng.next_double() < P.drift_prob:
            self.drift_day = 30 + rng.next_int(90)
            fresh = self._draw_taste(rng)
            r = P.drift_rho
            self.taste_after = [math.sqrt(1 - r * r) * a + r * b for a, b in zip(self.taste, fresh)]

    def _draw_taste(self, rng):
        cat, P = self.cat, self.P
        fam = {f: rng.normal() for f in cat.family_ids}
        cu = {c: 0.8 * fam[cat.families[c]] + 0.6 * rng.normal() for c in cat.cuisine_ids}
        formats = sorted({d["format"] for d in cat.dishes})
        fm = {f: 0.5 * rng.normal() for f in formats}
        prot = sorted({p for d in cat.dishes for p in d.get("proteins", [])})
        pr = {p: 0.5 * rng.normal() for p in prot}
        at = {a["id"]: 0.3 * rng.normal() for a in cat.attributes}
        vis = []
        for d in cat.dishes:
            x = sum(cu[c] for c in d["cuisines"]) / max(1, len(d["cuisines"]))
            x += fm[d["format"]]
            ps = d.get("proteins", [])
            if ps:
                x += sum(pr[p] for p in ps) / len(ps)
            for a in cat.attributes:
                mid = (a["min"] + a["max"]) / 2
                x += at[a["id"]] * (d["attr"].get(a["id"], a["min"]) - mid)
            vis.append(x)
        lat = world_latent(cat, P.latent_dims)
        load = [rng.normal() for _ in range(P.latent_dims)]
        hid = [sum(l * z for l, z in zip(load, lat[i])) + 0.7 * rng.normal() for i in range(cat.n)]
        v = P.visible_share
        vis, hid = _standardise(vis), _standardise(hid)
        return [P.taste_sd * (math.sqrt(v) * a + math.sqrt(1 - v) * b) for a, b in zip(vis, hid)]

    def stable(self, day):
        if self.drift_day is not None and day >= self.drift_day:
            return self.taste_after
        return self.taste

    def utility(self, base, now, slot, meals, mood_rng):
        """Utility of each dish at `now`: population prior (weighted) +
        stable taste + staples + slot routine − satiation + mood noise.
        `meals` = [(dish, minute)] the person ate, on or off the app."""
        cat, P = self.cat, self.P
        tv = self.stable(now // 1440)
        u = [self.base_weight * base[i] + tv[i] for i in range(cat.n)]
        for i in self.staples:
            u[i] += P.staple_boost
        rout = self.routines.get(slot) or set()
        for i in rout:
            u[i] += P.routine_boost
        last_dish = {}
        last_cu = {}
        for (d, t) in meals:
            if now - t > 40 * 1440 or t > now:
                continue
            last_dish[d] = t
            for c in cat.cuisines_of[d]:
                last_cu[c] = t
        for d, t in last_dish.items():
            if d in rout:
                continue  # routines do not tire (breakfast evidence, REPORT.md)
            u[d] -= self.sat_dish * math.exp(-((now - t) / 1440.0) / self.sat_dish_days)
        if self.sat_cuisine > 0 and last_cu:
            decay = {c: math.exp(-((now - t) / 1440.0) / P.sat_cuisine_days) for c, t in last_cu.items()}
            for i in range(cat.n):
                if i in rout:
                    continue
                s = max((decay.get(c, 0.0) for c in cat.cuisines_of[i]), default=0.0)
                u[i] -= self.sat_cuisine * s
        for i in range(cat.n):
            # Gumbel noise: the momentary choice is a multinomial logit draw.
            x = mood_rng.next_double()
            u[i] += -P.mood_sd * math.log(-math.log(min(max(x, 1e-12), 1 - 1e-12)))
        return u

    def acceptable(self, u, allowed):
        cand = [i for i in range(self.cat.n) if allowed[i]]
        best = max(u[i] for i in cand)
        acc = sorted((i for i in cand if u[i] >= best - self.P.accept_gap), key=lambda i: -u[i])
        return acc[:self.P.accept_max]


