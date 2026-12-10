"""The current engine's prior, taste model, repeat penalty and instant mode,
ported from `Prior.swift`, `Learning.swift` and `Instant.swift` on
`origin/engine` (spec sections 3, 4 and 6). Constants are the spec values.

`BaselineConfig` exposes the switches the diagnosis experiments flip.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field, replace

from . import events as ev
from . import session as ss
from .rng import SplitMix64, derive
from .timectx import LocalTime, dominant_slot, season, slot_weights


@dataclass(frozen=True)
class BaselineConfig:
    alpha: float = 0.5
    w_dow: float = 0.3
    lambda_rep: float = 1.5
    lambda_shown: float = 0.5
    slot_floor: float = 0.05
    decay_days: float = 90.0
    signals: tuple = (("confirmedEaten", 1.0), ("saved", 0.8), ("directions", 0.7), ("accepted", 0.5),
                      ("rejected", -0.6), ("impression", 0.0))
    n0: float = 3.0
    w_features: float = 1.0
    w_dish: float = 1.2
    clip: float = 1.2
    reject_feature_weight: float = 0.3
    favourite_eaten: int = 2
    instant_temperature: float = 0.7
    instant_top: int = 30
    instant_recent: int = 3
    instant_family_hours: float = 24.0
    wildcard_days: float = 30.0
    # Diagnosis switches (all False / 1.0 = the shipped engine).
    taste_off: bool = False
    rep_off: bool = False
    feature_sum: bool = False        # sum θ over features instead of the mean
    impressions_in_den: bool = True  # impressions add to the denominator
    taste_scale: float = 1.0         # multiplies personal(d) before the clip


def feature_keys(cat, i):
    d = cat.dishes[i]
    keys = ["cuisine:" + c for c in d["cuisines"]]
    keys.append("format:" + d["format"])
    keys += ["protein:" + p for p in d.get("proteins", [])]
    for a in cat.attributes:
        v = d["attr"].get(a["id"], a["min"])
        b = "low" if v <= a["min"] + 1 else ("high" if v >= a["max"] - 1 else "mid")
        keys.append("attr:%s:%s" % (a["id"], b))
    return keys


class Static:
    """Per-catalogue context-free parts of the prior, computed once."""

    _cache = {}

    def __init__(self, cat, cfg):
        self.base = []
        for d in cat.dishes:
            x = math.log(max(d.get("popularity", 0.5), 1e-3))
            x += cfg.alpha * math.log(max(d.get("availability", 3), 1) / 5)
            self.base.append(x)
        self.keys = [feature_keys(cat, i) for i in range(cat.n)]

    @classmethod
    def of(cls, cat, cfg):
        k = (id(cat), cfg.alpha)
        if k not in cls._cache:
            cls._cache[k] = Static(cat, cfg)
        return cls._cache[k]


def context_logprior(cat, t: LocalTime, cfg=BaselineConfig(), south=False):
    """log pop + α log avail + log slot + dow + season: the cold prior."""
    st = Static.of(cat, cfg)
    sw = slot_weights(t)
    sea = season(t.month, south)
    out = []
    fits = []
    for i, d in enumerate(cat.dishes):
        fit = 0.0
        for s, w in sw:
            fit += w * d["slots"].get(s, 0.0)
        fits.append(fit)
        x = st.base[i] + math.log(max(fit, cfg.slot_floor))
        if t.is_weekend:
            x += cfg.w_dow * (0.5 * d["slots"].get("brunch", 0.0) + 0.5 * (1.0 if d["attr"].get("price", 0) >= 3 else 0.0))
        f = (d.get("seasons") or {}).get(sea)
        if f is not None and f > 0:
            x += math.log(f)
        out.append(x)
    return out, fits, sw


class HistorySummary:
    def __init__(self, cat, history, now):
        self.events = ev.clean(history, now)
        self.now = now
        self.last_taken = {}
        self.family_takes = {}
        self.unacted = {}
        self.eaten = {}
        self.rejected = set()
        self.cuisine_days = {}
        self.shown = []
        acted = set()
        for e in reversed(self.events):
            mins = now - e.t
            days = mins / 1440.0
            if e.type in ev.TAKEN:
                if e.dish not in self.last_taken:
                    self.last_taken[e.dish] = days
                    self.family_takes.setdefault(cat.family_of[e.dish], []).append((e.dish, days))
                for cu in cat.cuisines_of[e.dish]:
                    self.cuisine_days.setdefault(cu, days)
            if e.type == ev.EATEN:
                self.eaten[e.dish] = self.eaten.get(e.dish, 0) + 1
            if e.type == ev.REJECTED:
                self.rejected.add(e.dish)
            if e.type != ev.IMPRESSION:
                acted.add(e.dish)
            else:
                self.shown.append((e.dish, mins / 60.0))
                if e.dish not in acted and e.dish not in self.unacted:
                    self.unacted[e.dish] = mins / 60.0

    def favourite(self, i, cfg):
        return self.eaten.get(i, 0) >= cfg.favourite_eaten and i not in self.rejected


def taste(cat, h: HistorySummary, cfg: BaselineConfig):
    """personal(d) per dish (spec section 6)."""
    n = cat.n
    if not h.events or cfg.taste_off:
        return [0.0] * n
    st = Static.of(cat, cfg)
    sig = dict(cfg.signals)
    fnum, fden, dnum, dden = {}, {}, {}, {}
    for e in h.events:
        r = sig.get(e.type, 0.0)
        decay = math.exp(-((h.now - e.t) / 1440.0) / cfg.decay_days)
        if e.type == ev.IMPRESSION and not cfg.impressions_in_den:
            continue
        fw = cfg.reject_feature_weight if e.type == ev.REJECTED else 1.0
        for f in st.keys[e.dish]:
            fnum[f] = fnum.get(f, 0.0) + r * fw * decay
            fden[f] = fden.get(f, 0.0) + fw * decay
        dnum[e.dish] = dnum.get(e.dish, 0.0) + r * decay
        dden[e.dish] = dden.get(e.dish, 0.0) + decay
    theta = {k: fnum[k] / (cfg.n0 + fden[k]) for k in fnum}
    theta_d = {k: dnum[k] / (cfg.n0 + dden[k]) for k in dnum}
    out = []
    for i in range(n):
        keys = st.keys[i]
        s = sum(theta.get(k, 0.0) for k in keys)
        mf = s if cfg.feature_sum else (s / len(keys) if keys else 0.0)
        x = cfg.taste_scale * (cfg.w_features * mf + cfg.w_dish * theta_d.get(i, 0.0))
        out.append(min(cfg.clip, max(-cfg.clip, x)))
    return out


def repetition(cat, h: HistorySummary, cfg: BaselineConfig):
    out = [0.0] * cat.n
    if cfg.rep_off:
        return out
    for i in range(cat.n):
        soften = 1 - 0.6 * (1.0 if h.favourite(i, cfg) else 0.0)
        r = 0.0
        days = h.last_taken.get(i)
        if days is not None:
            r += cfg.lambda_rep * math.exp(-days / 10) * soften
        for (j, dd) in h.family_takes.get(cat.family_of[i], []):
            if j != i:
                r += 0.5 * cfg.lambda_rep * math.exp(-dd / 10) * soften
                break
        hrs = h.unacted.get(i)
        if hrs is not None:
            r += cfg.lambda_shown * math.exp(-hrs / 12)
        out[i] = r
    return out


class BaselineEngine:
    name = "baseline"

    def __init__(self, cat, cfg: BaselineConfig = BaselineConfig()):
        self.cat = cat
        self.cfg = cfg

    def with_config(self, **kw):
        return BaselineEngine(self.cat, replace(self.cfg, **kw))

    def prior(self, now, history, south=False):
        t = LocalTime(now)
        lp, fits, sw = context_logprior(self.cat, t, self.cfg, south)
        h = HistorySummary(self.cat, history, now)
        pers = taste(self.cat, h, self.cfg)
        rep = repetition(self.cat, h, self.cfg)
        return [lp[i] + pers[i] - rep[i] for i in range(self.cat.n)], h

    def _wildcard(self, h, allowed=None):
        def fn(post, primary, keep, answers):
            return ss.baseline_wildcard(self.cat, post, primary, keep, answers, h.cuisine_days,
                                        self.cfg.wildcard_days, allowed)
        return fn

    def guided(self, now, history, allowed_mask, answerer, seed, prev_opener=None, south=False):
        lp, h = self.prior(now, history, south)
        return ss.run_guided(self.cat, lp, allowed_mask, answerer, seed, self._wildcard(h), prev_opener)

    def instant(self, now, history, allowed_mask, seed, south=False):
        """Spec section 4: temper p^(1/T), top 30, hard rules, seeded draw."""
        cat, cfg = self.cat, self.cfg
        lp, h = self.prior(now, history, south)
        cands = [i for i in range(cat.n) if allowed_mask[i] and math.isfinite(lp[i])]
        post = ss.Posterior(lp, cands)
        tl = [-math.inf] * cat.n
        for k, i in enumerate(post.idx):
            if post.p[k] > 0:
                tl[i] = math.log(post.p[k]) / cfg.instant_temperature
        tp = ss.Posterior(tl, [i for i in cands if math.isfinite(tl[i])])
        top = [tp.idx[k] for k in tp.ranked()[:cfg.instant_top]]
        recent = []
        for (d, _hrs) in h.shown:
            if d not in recent:
                if len(recent) == cfg.instant_recent:
                    break
                recent.append(d)
        fams = {cat.family_of[d] for (d, hrs) in h.shown if hrs < cfg.instant_family_hours}
        rs = set(recent)
        rules = [lambda i: i not in rs and cat.family_of[i] not in fams, lambda i: i not in rs, lambda i: True]
        pos = {i: k for k, i in enumerate(tp.idx)}
        for rule in rules:
            pool = [i for i in top if rule(i)]
            if not pool:
                continue
            rng = SplitMix64(derive(seed, 2))
            k = rng.choice_weighted([tp.p[pos[i]] for i in pool])
            chosen = pool[k]
            allowed = lambda kk, rule=rule: rule(tp.idx[kk])
            alts = ss.mmr(cat, tp, pos[chosen], ss.ALTERNATIVES, allowed)
            wild = None
            if alts:
                w = ss.baseline_wildcard(cat, tp, chosen, alts[:-1], [], h.cuisine_days, cfg.wildcard_days, allowed)
                if w is not None:
                    wild = w
                    alts[-1] = w
            return ss.Result(chosen, alts, wild, 0, [], None, 0.0, tp)
        return None
