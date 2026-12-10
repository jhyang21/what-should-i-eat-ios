"""The personal engine: an on-device Bayesian choice model.

score(d | context, log) = cold prior(d | slot, season, weekday)      (shipped, population)
                        + θ · φ(d)                                    (taste: cuisine, family,
                                                                       format, protein, attributes)
                        + b_d                                         (this dish, shrunk to 0)
                        + ψ · r(d, now, log)                          (habit and satiation)
                        − shown-and-passed penalty (12 h, kept from the current engine)

θ, b and ψ have independent Gaussian posteriors (mean, variance) that start at
population priors. Each finished session is one observation: the dish the user
took is a draw from softmax(score) over the catalogue (guided) or over the
dishes shown (instant). One damped Laplace step per observation updates the
posterior; variances grow slowly with time so the model follows drift.
Exploration lives only in the wildcard slot (a Thompson draw over taste).

Everything is a pure function of (catalogue, config, event log, now, seed).
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field, replace

from . import events as ev
from . import session as ss
from .baseline import context_logprior
from .rng import SplitMix64, derive
from .timectx import LocalTime, dominant_slot, slot_weights

RF_NAMES = ("rf_freq", "rf_slot", "rf_recent", "rf_cuisine")


@dataclass(frozen=True)
class PersonalConfig:
    # Prior standard deviations of the taste weights (population defaults).
    sd_cuisine: float = 0.6
    sd_family: float = 0.5
    sd_format: float = 0.4
    sd_protein: float = 0.4
    sd_attr: float = 0.2
    sd_dish: float = 0.6
    # Habit and satiation: (prior mean, prior sd) per recency feature.
    rf_prior: tuple = (("rf_freq", 0.3, 0.5), ("rf_slot", 0.8, 0.6), ("rf_recent", -1.0, 0.6),
                       ("rf_cuisine", -0.3, 0.4))
    freq_days: float = 60.0      # time constant of the familiarity sum
    recent_days: float = 3.0     # same-dish satiation
    cuisine_days: float = 2.0    # same-cuisine satiation
    # Observation weights (how much one session's outcome counts).
    w_eaten: float = 1.0
    w_directions: float = 0.9
    w_accepted: float = 0.7
    w_saved_only: float = 0.4
    reject_mode: str = "trait"   # trait: log(1 − p) update; state: no learning; strong: negative choice
    w_reject: float = 1.0
    choice_set_guided: str = "catalogue"   # catalogue | shown
    choice_set_instant: str = "shown"      # catalogue | shown
    # Drift: variance grows by this share of the prior variance per day.
    drift_per_day: float = 0.004
    # Groups switched on (ablations).
    use_taste: bool = True
    use_dish: bool = True
    use_family: bool = True
    use_rf: bool = True
    learn_rf: bool = True
    # Short-term rule kept from the current engine.
    lambda_shown: float = 0.5
    shown_hours: float = 12.0
    # Instant mode.
    instant_temperature: float = 0.7
    instant_top: int = 30
    instant_recent: int = 3
    instant_family_hours: float = 24.0
    # Exploration in the wildcard slot: ts | ucb | baseline | none.
    wildcard: str = "ts"
    wildcard_days: float = 30.0
    ucb_c: float = 1.0
    signal_types: tuple = ev.TYPES   # event types the model may read (ablation)
    # Do no harm: mix the learned model with the unlearned one, weighted by
    # how well each predicted this user's own past choices (Bayesian model
    # averaging with a fixed share, Herbster & Warmuth 1998, so the weight
    # can move back). mix_share is the share moved toward 1/2 per session.
    mix: bool = False
    mix_share: float = 0.02


class Features:
    """Static sparse features per dish, indexed once per catalogue."""

    _cache = {}

    def __init__(self, cat):
        names = []
        self.group = []
        idx = {}

        def add(name, grp):
            idx[name] = len(names)
            names.append(name)
            self.group.append(grp)

        for c in cat.cuisine_ids:
            add("cuisine:" + c, "cuisine")
        for f in cat.family_ids:
            add("family:" + f, "family")
        formats = sorted({d["format"] for d in cat.dishes})
        for f in formats:
            add("format:" + f, "format")
        prots = sorted({p for d in cat.dishes for p in d.get("proteins", [])})
        for p in prots:
            add("protein:" + p, "protein")
        for a in cat.attributes:
            add("attr:" + a["id"], "attr")
        self.n_static = len(names)
        for d in cat.dishes:
            add("dish:" + d["id"], "dish")
        for r in RF_NAMES:
            add(r, "rf")
        self.names = names
        self.index = idx
        self.rf_index = [idx[r] for r in RF_NAMES]
        self.x = []
        for i, d in enumerate(cat.dishes):
            v = []
            cs = d["cuisines"]
            for c in cs:
                v.append((idx["cuisine:" + c], 1.0 / len(cs)))
            fams = sorted({cat.families[c] for c in cs})
            for f in fams:
                v.append((idx["family:" + f], 1.0 / len(fams)))
            v.append((idx["format:" + d["format"]], 1.0))
            ps = d.get("proteins", [])
            for p in ps:
                v.append((idx["protein:" + p], 1.0 / len(ps)))
            for a in cat.attributes:
                mid = (a["min"] + a["max"]) / 2
                v.append((idx["attr:" + a["id"]], (d["attr"].get(a["id"], a["min"]) - mid) / 2.0))
            v.append((idx["dish:" + d["id"]], 1.0))
            self.x.append(v)

    @classmethod
    def of(cls, cat):
        if id(cat) not in cls._cache:
            cls._cache[id(cat)] = Features(cat)
        return cls._cache[id(cat)]


class State:
    """Posterior mean and variance per feature name (what the phone keeps)."""

    def __init__(self, feats: Features, cfg: PersonalConfig):
        sd = {"cuisine": cfg.sd_cuisine, "family": cfg.sd_family if cfg.use_family else 0.0,
              "format": cfg.sd_format, "protein": cfg.sd_protein, "attr": cfg.sd_attr,
              "dish": cfg.sd_dish if cfg.use_dish else 0.0}
        if not cfg.use_taste:
            for k in ("cuisine", "family", "format", "protein", "attr", "dish"):
                sd[k] = 0.0
        self.mu = [0.0] * len(feats.names)
        self.prior_var = [0.0] * len(feats.names)
        for k, g in enumerate(feats.group):
            if g != "rf":
                self.prior_var[k] = sd[g] ** 2
        rfp = {n: (m, s) for n, m, s in cfg.rf_prior}
        for n, k in zip(RF_NAMES, feats.rf_index):
            m, s = rfp[n]
            self.mu[k] = m if cfg.use_rf else 0.0
            self.prior_var[k] = (s * s) if (cfg.use_rf and cfg.learn_rf) else 0.0
        self.prior_mu = list(self.mu)
        self.var = list(self.prior_var)
        self.t = None
        self.sessions = 0
        self.w_learned = 0.5   # mixture weight of the learned model (cfg.mix)

    def age(self, now, cfg):
        """Random-walk drift: variance creeps back toward the prior."""
        if self.t is not None and now > self.t and cfg.drift_per_day > 0:
            dd = (now - self.t) / 1440.0
            g = cfg.drift_per_day * dd
            for k, pv in enumerate(self.prior_var):
                if pv > 0:
                    self.var[k] = min(pv, self.var[k] + g * pv)
        self.t = now if self.t is None else max(self.t, now)


class Takes:
    """Meals the log says the user went for (one per session), newest last."""

    def __init__(self):
        self.items = []   # (dish, t, slot)

    def rf(self, cat, cfg, now, slot):
        """r(d) for every dish with a take, plus cuisine satiation."""
        per = {}
        last_c = {}
        for (d, t, s) in self.items:
            if t > now:
                continue
            dd = (now - t) / 1440.0
            e = per.setdefault(d, [0.0, 0.0, None])
            w = math.exp(-dd / cfg.freq_days)
            e[0] += w
            if s == slot:
                e[1] += w
            e[2] = dd if e[2] is None else min(e[2], dd)
            for c in cat.cuisines_of[d]:
                if c not in last_c or dd < last_c[c]:
                    last_c[c] = dd
        return per, last_c


def _rf_vector(cat, cfg, per, last_c, i):
    e = per.get(i)
    f = (math.log1p(e[0]), math.log1p(e[1]), math.exp(-e[2] / cfg.recent_days)) if e else (0.0, 0.0, 0.0)
    cu = 0.0
    for c in cat.cuisines_of[i]:
        dd = last_c.get(c)
        if dd is not None:
            cu = max(cu, math.exp(-dd / cfg.cuisine_days))
    return (f[0], f[1], f[2], cu)


class PersonalEngine:
    name = "personal"

    def __init__(self, cat, cfg: PersonalConfig = PersonalConfig()):
        self.cat = cat
        self.cfg = cfg
        self.F = Features.of(cat)
        self._key = None
        self._state = None
        self._takes = None
        self.south = False

    def with_config(self, **kw):
        return PersonalEngine(self.cat, replace(self.cfg, **kw))

    # ---- learning -------------------------------------------------------

    def reset(self):
        self._key = None
        self._state = None
        self._takes = None

    def _fold(self, history, now):
        """Brings the state up to date with every finished session in the
        log. Incremental when the log only grew; a rebuild otherwise."""
        hist = [e for e in history if e.t <= now and e.type in self.cfg.signal_types]
        sessions = {}
        order = []
        for e in hist:
            if e.session not in sessions:
                sessions[e.session] = []
                order.append(e.session)
            sessions[e.session].append(e)
        # A session is finished once a later session exists or 3 h passed.
        finished = [s for s in order if s != order[-1] or now - sessions[s][-1].t >= 180] if order else []
        if self._state is None or self._key is None or finished[:len(self._key)] != self._key:
            self._state = State(self.F, self.cfg)
            self._takes = Takes()
            self._key = []
        for s in finished[len(self._key):]:
            self._observe(sessions[s])
            self._key.append(s)
        return hist

    def _observe(self, evs):
        cfg, cat, st = self.cfg, self.cat, self._state
        t0 = min(e.t for e in evs)
        st.age(t0, cfg)
        shown = []
        for e in evs:
            if e.type == ev.IMPRESSION and e.dish not in shown:
                shown.append(e.dish)
        mode = evs[0].mode
        best = None
        for e in evs:
            w = {ev.EATEN: cfg.w_eaten, ev.DIRECTIONS: cfg.w_directions, ev.ACCEPTED: cfg.w_accepted,
                 ev.SAVED: cfg.w_saved_only}.get(e.type)
            if w is not None and (best is None or w > best[1]):
                best = (e.dish, w)
        rejected = [e.dish for e in evs if e.type == ev.REJECTED]
        t = LocalTime(t0)
        slot = dominant_slot(slot_weights(t))
        if best is not None or rejected:
            logits, rfx = self._logits(t0, slot, st.mu, with_rf=True)
            if best is not None:
                cs = cfg.choice_set_guided if mode == "guided" else cfg.choice_set_instant
                support = list(range(cat.n)) if cs == "catalogue" or not shown else list(dict.fromkeys(shown + [best[0]]))
                if cfg.mix:
                    cold, _ = self._logits(t0, slot, st.prior_mu)
                    self._mix_step(logits, cold, support, best[0])
                self._choice_step(logits, rfx, support, best[0], best[1])
            if cfg.reject_mode != "state":
                for d in rejected:
                    if best is not None and d == best[0]:
                        continue
                    self._reject_step(logits, rfx, d)
        if best is not None:
            self._takes.items.append((best[0], t0, slot))
        st.sessions += 1

    def _logits(self, now, slot, theta, with_rf=False, takes=None):
        cat, F, cfg = self.cat, self.F, self.cfg
        base, _, _ = context_logprior(cat, LocalTime(now), south=self.south)
        tk = takes if takes is not None else self._takes
        per, last_c = tk.rf(cat, cfg, now, slot)
        rfw = [theta[k] for k in F.rf_index]
        out = []
        rfx = []
        for i in range(cat.n):
            s = base[i]
            for (k, x) in F.x[i]:
                s += theta[k] * x
            r = _rf_vector(cat, cfg, per, last_c, i) if cfg.use_rf else (0.0, 0.0, 0.0, 0.0)
            rfx.append(r)
            s += rfw[0] * r[0] + rfw[1] * r[1] + rfw[2] * r[2] + rfw[3] * r[3]
            out.append(s)
        return out, rfx

    def _xfull(self, i, rfx):
        v = list(self.F.x[i])
        r = rfx[i]
        for k, x in zip(self.F.rf_index, r):
            if x != 0.0:
                v.append((k, x))
        return v

    def _choice_step(self, logits, rfx, support, chosen, w):
        """One damped Laplace step for log softmax(chosen | support)."""
        st = self._state
        mx = max(logits[i] for i in support)
        ps = [math.exp(logits[i] - mx) for i in support]
        z = sum(ps)
        ps = [p / z for p in ps]
        mean = {}
        sq = {}
        for p, i in zip(ps, support):
            if p < 1e-12:
                continue
            for (k, x) in self._xfull(i, rfx):
                mean[k] = mean.get(k, 0.0) + p * x
                sq[k] = sq.get(k, 0.0) + p * x * x
        g = {k: -m for k, m in mean.items()}
        for (k, x) in self._xfull(chosen, rfx):
            g[k] = g.get(k, 0.0) + x
        self._newton(g, {k: max(0.0, sq[k] - mean[k] ** 2) for k in mean}, w)

    def _mix_step(self, learned, cold, support, chosen):
        """Bayes update of the mixture weight from each model's predictive
        probability of the choice (made before the choice teaches the
        learned model), then a fixed share toward 1/2."""
        st = self._state

        def logp(lg):
            mx = max(lg[i] for i in support)
            return lg[chosen] - mx - math.log(sum(math.exp(lg[i] - mx) for i in support))

        a = math.log(st.w_learned) + logp(learned)
        b = math.log(1.0 - st.w_learned) + logp(cold)
        m = max(a, b)
        w = math.exp(a - m) / (math.exp(a - m) + math.exp(b - m))
        st.w_learned = (1.0 - self.cfg.mix_share) * w + self.cfg.mix_share * 0.5

    @staticmethod
    def _mixed(learned, cold, w):
        """log(w·softmax(learned) + (1 − w)·softmax(cold)) over the catalogue."""
        ml, mc = max(learned), max(cold)
        zl = sum(math.exp(x - ml) for x in learned)
        zc = sum(math.exp(x - mc) for x in cold)
        out = []
        for x, y in zip(learned, cold):
            p = w * math.exp(x - ml) / zl + (1.0 - w) * math.exp(y - mc) / zc
            out.append(math.log(p) if p > 0 else -1e9)
        return out

    def _reject_step(self, logits, rfx, d):
        """A rejection. trait: Laplace step on log(1 − p(d)) over the
        catalogue; strong: a negative choice (gradient of −log p(d))."""
        cfg, st, cat = self.cfg, self._state, self.cat
        mx = max(logits)
        ps = [math.exp(x - mx) for x in logits]
        z = sum(ps)
        ps = [p / z for p in ps]
        mean = {}
        sq = {}
        for i, p in enumerate(ps):
            if p < 1e-12:
                continue
            for (k, x) in self._xfull(i, rfx):
                mean[k] = mean.get(k, 0.0) + p * x
                sq[k] = sq.get(k, 0.0) + p * x * x
        g = {k: -m for k, m in mean.items()}
        for (k, x) in self._xfull(d, rfx):
            g[k] = g.get(k, 0.0) + x
        # d log(1 − p_d) = −p_d / (1 − p_d) · (φ_d − E φ)
        pd = ps[d]
        scale = -pd / max(1e-9, 1 - pd) if cfg.reject_mode == "trait" else -1.0
        g = {k: scale * v for k, v in g.items()}
        h = {k: abs(scale) * max(0.0, sq[k] - mean[k] ** 2) for k in mean}
        self._newton(g, h, cfg.w_reject)

    def _newton(self, g, h, w):
        """Diagonal Laplace step (one Newton step from the prior mean, as in
        Chapelle & Li 2011, Algorithm 3), damped by the total predictive
        variance so that features that explain the same choice do not each
        take the whole step. The damping is this prototype's own choice; it
        plays the part of the summed variance in the factorised Gaussian
        update of Graepel et al. 2010."""
        st = self._state
        tot = 0.0
        for k, hk in h.items():
            tot += st.var[k] * hk
        damp = 1.0 / (1.0 + w * tot)
        for k, gk in g.items():
            v = st.var[k]
            if v <= 0:
                continue
            st.mu[k] += w * v * gk * damp
        for k, hk in h.items():
            v = st.var[k]
            if v <= 0:
                continue
            st.var[k] = v / (1.0 + w * v * hk)

    def export_state(self):
        """The learned state keyed by feature name, prior-valued entries left
        out. The event log stays the source of truth: a catalogue update
        (new or renamed dishes) rebuilds the state from the log, and names
        the catalogue no longer has are ignored."""
        st = self._state
        if st is None:
            return {"v": 1, "sessions": 0, "w": {}}
        w = {}
        for k, name in enumerate(self.F.names):
            if st.mu[k] != st.prior_mu[k] or st.var[k] != st.prior_var[k]:
                w[name] = [round(st.mu[k], 5), round(st.var[k], 5)]
        out = {"v": 1, "sessions": st.sessions, "t": st.t, "w": dict(sorted(w.items()))}
        if self.cfg.mix:
            out["w_learned"] = round(st.w_learned, 5)
        return out

    # ---- prediction -----------------------------------------------------

    def prior(self, now, history, south=False):
        if south != self.south:
            self.south = south
            self.reset()  # past observations were scored with the other seasons
        hist = self._fold(history, now)
        t = LocalTime(now)
        slot = dominant_slot(slot_weights(t))
        st = self._state
        st_mu = st.mu
        logits, _ = self._logits(now, slot, st_mu)
        if self.cfg.mix:
            cold, _ = self._logits(now, slot, st.prior_mu)
            logits = self._mixed(logits, cold, st.w_learned)
        # Shown and passed over in the last 12 hours (short-term, not learned).
        acted = set()
        seen = {}
        for e in reversed(hist):
            if e.type != ev.IMPRESSION:
                acted.add(e.dish)
            elif e.dish not in acted and e.dish not in seen:
                seen[e.dish] = (now - e.t) / 60.0
        for d, hrs in seen.items():
            logits[d] -= self.cfg.lambda_shown * math.exp(-hrs / self.cfg.shown_hours)
        return logits, hist

    def taste_sample(self, seed, mode):
        """θ̃ for the wildcard: a Thompson draw (ts), mean + c·sd (ucb)."""
        st = self._state
        rng = SplitMix64(seed)
        out = list(st.mu)
        for k in range(self.F.n_static + self.cat.n):
            sd = math.sqrt(st.var[k])
            if sd <= 0:
                continue
            if mode == "ts":
                out[k] += sd * rng.normal()
            elif mode == "ucb":
                out[k] += self.cfg.ucb_c * sd
        return out

    def _cuisine_days(self, now):
        out = {}
        for (d, t, _s) in self._takes.items:
            for c in self.cat.cuisines_of[d]:
                dd = (now - t) / 1440.0
                if c not in out or dd < out[c]:
                    out[c] = dd
        return out

    def _wildcard_fn(self, now, seed, allowed_pos=None):
        cfg, cat = self.cfg, self.cat
        cdays = self._cuisine_days(now)
        if cfg.wildcard == "none":
            return lambda post, primary, keep, answers: None
        if cfg.wildcard == "baseline":
            return lambda post, primary, keep, answers: ss.baseline_wildcard(
                cat, post, primary, keep, answers, cdays, cfg.wildcard_days, allowed_pos)

        def fn(post, primary, keep, answers):
            theta = self.taste_sample(derive(seed, 7), cfg.wildcard)
            # Re-score the candidates with the sampled taste, keep the answers.
            mu = self._state.mu
            explore = []
            for k, i in enumerate(post.idx):
                delta = 0.0
                for (f, x) in self.F.x[i]:
                    delta += (theta[f] - mu[f]) * x
                explore.append(math.log(max(post.p[k], 1e-300)) + delta)
            p2 = _from_scores(post.idx, explore)
            return ss.baseline_wildcard(cat, p2, primary, keep, answers, cdays, cfg.wildcard_days, allowed_pos)
        return fn

    def guided(self, now, history, allowed_mask, answerer, seed, prev_opener=None, south=False):
        lp, _ = self.prior(now, history, south)
        return ss.run_guided(self.cat, lp, allowed_mask, answerer, seed, self._wildcard_fn(now, seed), prev_opener)

    def instant(self, now, history, allowed_mask, seed, south=False):
        cat, cfg = self.cat, self.cfg
        lp, hist = self.prior(now, history, south)
        cands = [i for i in range(cat.n) if allowed_mask[i]]
        tl = [-math.inf] * cat.n
        for i in cands:
            tl[i] = lp[i] / cfg.instant_temperature
        tp = ss.Posterior(tl, cands)
        top = [tp.idx[k] for k in tp.ranked()[:cfg.instant_top]]
        shown = []
        for e in reversed(hist):
            if e.type == ev.IMPRESSION:
                shown.append((e.dish, (now - e.t) / 60.0))
        recent = []
        for (d, _h) in shown:
            if d not in recent:
                if len(recent) == cfg.instant_recent:
                    break
                recent.append(d)
        fams = {cat.family_of[d] for (d, hrs) in shown if hrs < cfg.instant_family_hours}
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
                w = self._wildcard_fn(now, seed, allowed)(tp, chosen, alts[:-1], [])
                if w is not None:
                    wild = w
                    alts[-1] = w
            return ss.Result(chosen, alts, wild, 0, [], None, 0.0, tp)
        return None

    # ---- explanation ----------------------------------------------------

    def reason(self, now, dish, wildcard=False):
        """A readable reason from the largest personal term (templates only)."""
        cat, F, st = self.cat, self.F, self._state
        d = cat.dishes[dish]
        t = LocalTime(now)
        sw = slot_weights(t)
        slot = dominant_slot(sw)
        if wildcard:
            return "Something different: %s." % cat.cuisine_label.get(d["cuisines"][0], d["cuisines"][0])
        per, last_c = self._takes.rf(cat, self.cfg, now, slot)
        r = _rf_vector(cat, self.cfg, per, last_c, dish)
        rfw = [st.mu[k] for k in F.rf_index]
        terms = []
        if r[1] > 0 and rfw[1] > 0:
            terms.append((rfw[1] * r[1], "One of your usual %s picks" % slot))
        if r[0] > 0 and rfw[0] > 0 and r[2] < 0.2:
            terms.append((rfw[0] * r[0], "A favourite you haven't had in a few days"))
        # With the mixture on, learned taste counts only as much as it is trusted.
        trust = st.w_learned if self.cfg.mix else 1.0
        cu = sum(st.mu[F.index["cuisine:" + c]] for c in d["cuisines"]) / len(d["cuisines"])
        fam = st.mu[F.index["family:" + cat.families[d["cuisines"][0]]]]
        if trust * (cu + fam) > 0.3:
            terms.append((trust * (cu + fam), "You've been going for %s" % cat.cuisine_label.get(d["cuisines"][0], "")))
        b = trust * st.mu[F.index["dish:" + d["id"]]]
        if b > 0.3:
            terms.append((b, "You liked this before"))
        fit = sum(w * d["slots"].get(s, 0.0) for s, w in sw)
        if fit >= 0.6:
            day = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][t.weekday - 1]
            terms.append((0.25 * fit, "Right for a %s %s" % (day, slot)))
        if not terms:
            return "A good match for right now."
        terms.sort(key=lambda x: -x[0])
        return terms[0][1] + "."


def _from_scores(idx, scores):
    """A Posterior over `idx` from unnormalised log scores."""
    mx = max(scores)
    p = [math.exp(s - mx) for s in scores]
    z = sum(p)
    post = ss.Posterior.__new__(ss.Posterior)
    post.idx = list(idx)
    post.p = [x / z for x in p]
    return post
