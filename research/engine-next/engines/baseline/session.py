"""Port of DishEngine/Session.swift (SessionState), Recommend.swift
(Recommender) and Instant.swift. Operation order is the Swift order.

Steps are kept here as plain dicts in the shape the Swift parity dump writes
(`Dumper.stepJ`), so the replay can compare them field by field; engine.py
turns them into bench.interface objects.
"""
from __future__ import annotations

import copy

from engines.baseline import dmath
from engines.baseline.config import (TEXT_AND, TEXT_ANSWERS_THEN_CONTEXT, TEXT_CONTRAST, TEXT_FALLBACK,
                                     TEXT_FAVOURITE, TEXT_MORE_LIKE, TEXT_NOT_IN_A_WHILE, TEXT_REFINED,
                                     TEXT_SAME_FEEL, TEXT_SLOT, TEXT_SLOT_WITH_DAY, TEXT_WEEKDAYS)
from engines.baseline.core import NEG_INF, Posterior
from engines.baseline.rng import SplitMix64

# SessionState.advance: the planner RNG stream is derive(seed, 100 + answers so far).
PLANNER_STREAM = 100
# Instant.pick: the draw uses derive(seed, 2).
INSTANT_STREAM = 2
# Recommender.contextPhrases: (score, order) of each context factor; the
# slot phrase needs slot fit >= 0.6 and scores fit * 0.9.
FAVOURITE_SCORE = 1.0
SLOT_MIN_FIT = 0.6
SLOT_SCORE_FACTOR = 0.9
WHILE_SCORE = 0.7


def _finite(x: float) -> bool:
    return x == x and x != NEG_INF and x != float("inf")


class AnswerRecord:
    __slots__ = ("question", "chosen", "axis", "row", "predictive", "match", "phrase")

    def __init__(self, question, chosen, axis, row, predictive, match, phrase):
        self.question = question
        self.chosen = chosen
        self.axis = axis
        self.row = row
        self.predictive = predictive
        self.match = match
        self.phrase = phrase


class StrictBetter:
    __slots__ = ("attribute", "reference", "lower")

    def __init__(self, attribute, reference, lower):
        self.attribute = attribute
        self.reference = reference
        self.lower = lower

    def passes(self, x) -> bool:
        return x < self.reference if self.lower else x > self.reference


class Base:
    """SessionBase: what a session works out once from its context."""

    def __init__(self, core, prior, allowed, seed, previous_opener, question_cap, policy):
        self.core = core
        self.prior = prior
        self.allowed = allowed          # [bool] per dish index
        self.seed = seed
        self.previous_opener = previous_opener
        self.question_cap = question_cap
        self.policy = policy            # "eig" | "random"


# ------------------------------------------------------------- recommender

def diverse(core, post: Posterior, first, count, allowed):
    """Recommender.diverse: maximal marginal relevance."""
    c = core.config
    primary = post.indices[first]
    family = core.family[primary]
    chosen = [primary]
    pmax = 0.0
    for x in post.p:
        if x > pmax:
            pmax = x
    prow = core.sim_row(primary)
    max_sim = [prow[i] for i in post.indices]
    used = {first}
    while len(chosen) < count + 1:
        best_k = None
        best_v = 0.0
        for k, i in enumerate(post.indices):
            if k in used:
                continue
            if core.family[i] == family or max_sim[k] > c.max_alt_similarity or not allowed(k):
                continue
            v = c.mmr_lambda * (post.p[k] / pmax if pmax > 0 else 0.0) - (1 - c.mmr_lambda) * max_sim[k]
            if best_k is None or v > best_v:
                best_k, best_v = k, v
        if best_k is None:
            break
        used.add(best_k)
        i = post.indices[best_k]
        chosen.append(i)
        row = core.sim_row(i)
        for k, j in enumerate(post.indices):
            s = row[j]
            if s > max_sim[k]:
                max_sim[k] = s
    return chosen[1:]


def diverse_mass(core, post: Posterior) -> float:
    r = post.ranked()
    if not r:
        return 0.0
    first = r[0]
    alts = diverse(core, post, first, core.config.alternatives, lambda k: True)
    m = post.p[first]
    for i in alts:
        m += post.p[post.position(i)]
    return m


class RecInput:
    __slots__ = ("post", "base", "answers", "indifferent", "mode", "allowed", "primary_reason",
                 "primary_position")

    def __init__(self, post, base, answers, indifferent, mode, allowed, primary_reason, primary_position):
        self.post = post
        self.base = base
        self.answers = answers
        self.indifferent = indifferent
        self.mode = mode
        self.allowed = allowed
        self.primary_reason = primary_reason
        self.primary_position = primary_position


def build(inp: RecInput):
    post = inp.post
    core = inp.base.core
    c = core.config
    ranked = [k for k in post.ranked() if inp.allowed(k)]
    first = inp.primary_position if inp.primary_position is not None else (ranked[0] if ranked else None)
    if first is None:
        return None
    primary = post.indices[first]
    alts = diverse(core, post, first, c.alternatives, inp.allowed)
    wildcard = None
    if alts:
        w = wildcard_pick(inp, primary, alts[:-1])
        if w is not None:
            wildcard = w
            alts[-1] = w
    return {
        "type": "recommend",
        "mode": inp.mode,
        "primary": pick(primary, inp, None, False, inp.primary_reason),
        "alternatives": [pick(a, inp, primary, a == wildcard, None) for a in alts],
    }


def wildcard_pick(inp: RecInput, primary, keep):
    """Recommender.wildcardPick."""
    base = inp.base
    core = base.core
    c = core.config
    chosen = [primary] + list(keep)
    family = core.family[primary]
    taken = base.prior.history.cuisine_taken_days
    best_i = None
    best_p = 0.0
    for k, i in enumerate(inp.post.indices):
        if not inp.allowed(k) or i in chosen:
            continue
        if core.family[i] == family:
            continue
        row = core.sim_row(i)
        if any(row[x] > c.max_alt_similarity for x in chosen):
            continue
        fc = core.first_cuisine[i]
        if any(core.first_cuisine[x] == fc for x in chosen):
            continue
        if any(taken.get(cu, float("inf")) < c.wildcard_days for cu in core.dishes[i]["cuisines"]):
            continue
        fits = True
        for a in inp.answers:
            if a.match is None or a.axis in inp.indifferent:
                continue
            if not (a.match[i] >= c.wildcard_min_match):
                fits = False
                break
        if not fits:
            continue
        if best_i is None or inp.post.p[k] > best_p:
            best_i, best_p = i, inp.post.p[k]
    return best_i


def pick(i, inp: RecInput, contrast_to, wildcard, reason_override):
    core = inp.base.core
    reason = reason_override if reason_override is not None else reason_for(i, inp)
    return {
        "id": core.ids[i],
        "reason": reason,
        "contrast": None if contrast_to is None else contrast(core, i, contrast_to),
        "wildcard": bool(wildcard),
    }


def capitalized(s: str) -> str:
    return s[:1].upper() + s[1:] if s else s


def reason_for(i, inp: RecInput) -> str:
    """Recommender.reason: cited answers, then the strongest context factor."""
    core = inp.base.core
    c = core.config
    scored = []
    if inp.mode == "guided":
        for n, a in enumerate(inp.answers):
            if a.match is None or a.axis in inp.indifferent or a.phrase is None:
                continue
            contribution = dmath.log(a.row[i]) - dmath.log(a.predictive)
            if contribution > 0 and a.match[i] >= c.cite_min_match:
                scored.append((contribution, n, a))
    scored.sort(key=lambda x: (-x[0], x[1]))
    # Two answers can share a phrase ("from the sea"); the weaker one gives
    # way to the next (Recommender.reason, case-blind).
    said = set()
    unique = []
    for x in scored:
        key = x[2].phrase.lower()
        if key not in said:
            said.add(key)
            unique.append(x)
    cited = sorted(unique[:c.cite_max], key=lambda x: x[1])
    phrases = [a.phrase for _, _, a in cited]
    context = context_phrases(i, inp, 2 if inp.mode == "instant" else 1)
    if phrases:
        text = TEXT_AND.join(phrases)
        if context:
            text += TEXT_ANSWERS_THEN_CONTEXT + TEXT_ANSWERS_THEN_CONTEXT.join(context)
    elif context:
        text = TEXT_ANSWERS_THEN_CONTEXT.join(context)
    else:
        return TEXT_FALLBACK
    return capitalized(text) + "."


def context_phrases(i, inp: RecInput, limit):
    base = inp.base
    c = base.core.config
    prior = base.prior
    h = prior.history
    out = []
    if h.is_favourite(i, c):
        out.append((FAVOURITE_SCORE, 0, TEXT_FAVOURITE))
    fit = prior.slot_fit[i]
    slot = prior.dominant_slot
    if fit >= SLOT_MIN_FIT:
        wd = prior.weekday - 1
        day = TEXT_WEEKDAYS[wd] if 0 <= wd < len(TEXT_WEEKDAYS) else ""
        if slot in TEXT_SLOT_WITH_DAY and day:
            out.append((fit * SLOT_SCORE_FACTOR, 1, TEXT_SLOT_WITH_DAY[slot].replace("{day}", day)))
        elif slot in TEXT_SLOT:
            out.append((fit * SLOT_SCORE_FACTOR, 1, TEXT_SLOT[slot]))
    days = h.last_taken_days.get(i)
    if days is not None and days >= c.while_days:
        out.append((WHILE_SCORE, 2, TEXT_NOT_IN_A_WHILE))
    out.sort(key=lambda x: (-x[0], x[1]))
    return [t for _, _, t in out[:limit]]


def contrast(core, i, j) -> str:
    """Recommender.contrast: the largest attribute gap, then the cuisine."""
    c = core.config
    best = None
    for aid, _, _ in core.attributes:
        delta = core.attr(i, aid) - core.attr(j, aid)
        if abs(delta) >= c.contrast_min_delta and (best is None or abs(delta) > abs(best[1])):
            best = (aid, delta)
    head = TEXT_SAME_FEEL
    if best is not None and best[0] in TEXT_CONTRAST:
        words = TEXT_CONTRAST[best[0]]
        head = words[0] if best[1] < 0 else words[1]
    ci = core.first_cuisine[i] or ""
    cj = core.first_cuisine[j] or ""
    if ci != cj and ci in core.cuisine_label:
        return head + ", " + core.cuisine_label[ci]
    return head


# ------------------------------------------------------------------ instant

def tempered(post: Posterior, c) -> Posterior:
    t = c.instant_temperature
    size = (max(post.indices) if post.indices else -1) + 1
    logw = [NEG_INF] * size
    for k, i in enumerate(post.indices):
        if post.p[k] > 0:
            logw[i] = dmath.log(post.p[k]) / t
    return Posterior.from_logw(logw, [i for i in post.indices if _finite(logw[i])])


def instant_pick(post: Posterior, base: Base):
    """Instant.pick: one seeded draw from the top of the tempered prior."""
    core = base.core
    c = core.config
    tp = tempered(post, c)
    top = [tp.indices[k] for k in tp.ranked()[:c.instant_top]]
    if not top:
        return None
    pos = {i: k for k, i in enumerate(tp.indices)}
    h = base.prior.history
    recent = []
    for dish, _ in h.shown:
        if dish in recent:
            continue
        if len(recent) == c.instant_recent_dishes:
            break
        recent.append(dish)
    families = {core.family[dish] for dish, hours in h.shown if hours < c.instant_family_hours}
    recent_set = set(recent)
    rules = (
        lambda i: i not in recent_set and core.family[i] not in families,
        lambda i: i not in recent_set,
        lambda i: True,
    )
    for rule in rules:
        pool = [i for i in top if rule(i)]
        if not pool:
            continue
        total = 0.0
        for i in pool:
            total += tp.p[pos[i]]
        rng = SplitMix64(SplitMix64.derive(base.seed, INSTANT_STREAM))
        r = rng.next_double() * total
        acc = 0.0
        chosen = pool[-1]
        for i in pool:
            acc += tp.p[pos[i]]
            if r < acc:
                chosen = i
                break
        blocked = {i for i in tp.indices if not rule(i)}
        return (chosen, blocked)
    return None


# ------------------------------------------------------------------- state

class SessionState:
    def __init__(self, base: Base):
        self.base = base
        lp = base.prior.log_prior
        self.logw = [lp[i] if base.allowed[i] else NEG_INF for i in range(len(base.core.dishes))]
        self.excluded = [False] * len(base.core.dishes)
        self.asked = []
        self.spent_axes = set()
        self.indifferent = set()
        self.strict = None
        self.mode = "guided"
        self.finished = False
        self.instant = None             # (dish, blocked) or None
        self.reason_override = None
        self.pending = None
        self.step = {"type": "noDishes"}
        self.advance()

    def copy(self) -> "SessionState":
        s = copy.copy(self)
        s.logw = list(self.logw)
        s.excluded = list(self.excluded)
        s.asked = list(self.asked)
        s.spent_axes = set(self.spent_axes)
        s.indifferent = set(self.indifferent)
        return s

    def candidates(self):
        core = self.base.core
        st = self.strict
        out = []
        for i, x in enumerate(self.logw):
            if not _finite(x) or self.excluded[i]:
                continue
            if st is not None and not st.passes(core.attr(i, st.attribute)):
                continue
            out.append(i)
        return out

    def posterior(self) -> Posterior:
        return Posterior.from_logw(self.logw, self.candidates())

    def advance(self):
        base = self.base
        core = base.core
        c = core.config
        self.pending = None
        post = self.posterior()
        if post.is_empty():
            self.step = {"type": "noDishes"}
            return
        if not self.finished and len(post.indices) > 1 and len(self.asked) < base.question_cap:
            plans = core.candidates(self.asked, self.spent_axes, post, base.previous_opener)
            rng = SplitMix64(SplitMix64.derive(base.seed, PLANNER_STREAM + len(self.asked)))
            best, asked_plan = self._choose(plans, rng, c.tie_band)
            if best is not None and (len(self.asked) < c.min_questions or not self.should_stop(post, best)):
                self.pending = asked_plan
                q = core.questions[asked_plan.question]
                self.step = {"type": "ask", "question": q.id,
                             "options": [q.options[o]["id"] for o in asked_plan.options],
                             "number": len(self.asked) + 1}
                return
        self.step = self.recommendation(post)

    def _choose(self, plans, rng, tie_band):
        """Planner.choose. Returns (plan for the stop rule, plan to ask).

        With question_policy "random" the stop rule still sees the best plan
        (so the session length rule is the same), but the question asked is
        drawn uniformly from every legal plan with the same seeded RNG."""
        if not plans:
            return None, None
        best = max(p.score for p in plans)
        near = [p for p in plans if p.score >= best * (1 - tie_band)]
        if self.base.policy == "random":
            top = next(p for p in plans if p.score == best)
            return top, plans[rng.next_int(len(plans))]
        chosen = near[0] if len(near) == 1 else near[rng.next_int(len(near))]
        return chosen, chosen

    def should_stop(self, post: Posterior, best) -> bool:
        c = self.base.core.config
        if best.score < c.stop_min_score:
            return True
        r = post.ranked()
        p1 = post.p[r[0]]
        p2 = post.p[r[1]] if len(r) > 1 else 0.0
        if p1 >= c.stop_top_mass and (p2 == 0 or p1 / p2 >= c.stop_top_ratio):
            return True
        return diverse_mass(self.base.core, post) >= c.stop_diverse_mass

    def recommendation(self, post: Posterior):
        shown = post
        allowed = lambda k: True     # noqa: E731
        primary = None
        if self.instant is not None:
            dish, blocked = self.instant
            shown = tempered(post, self.base.core.config)
            idx = shown.indices
            allowed = lambda k: idx[k] not in blocked     # noqa: E731
            primary = idx.index(dish) if dish in idx else None
        inp = RecInput(shown, self.base, self.asked, self.indifferent, self.mode, allowed,
                       self.reason_override, primary)
        return build(inp)

    # ------------------------------------------------------------ actions

    def answering(self, question_id, option_id):
        """SessionState.answering; None when the answer does not apply."""
        plan = self.pending
        if plan is None:
            return None
        core = self.base.core
        q = core.questions[plan.question]
        if q.id != question_id:
            return None
        k = next((n for n, o in enumerate(plan.options) if q.options[o]["id"] == option_id), None)
        if k is None:
            return None
        chosen = plan.options[k]
        option = q.options[chosen]
        row = plan.likelihood[k]
        post = self.posterior()
        predictive = 0.0
        for j, i in enumerate(post.indices):
            predictive += post.p[j] * row[i]
        nxt = self.copy()
        tau = core.config.tau
        for i, x in enumerate(nxt.logw):
            if _finite(x):
                nxt.logw[i] = x + tau * dmath.log(row[i])
        nxt.asked.append(AnswerRecord(plan.question, chosen, q.axis, row, predictive,
                                      answer_match(q, chosen), option.get("reasonPhrase")))
        nxt.spent_axes.add(q.axis)
        if option["role"] == "not_sure":
            nxt.indifferent.add(q.axis)
        nxt.advance()
        return nxt

    def recommending_now(self):
        if self.step["type"] != "ask":
            return None
        nxt = self.copy()
        nxt.finished = True
        if not self.asked:
            nxt.mode = "instant"
            nxt.instant = instant_pick(self.posterior(), self.base)
        nxt.advance()
        return nxt

    def subject(self, dish_id):
        core = self.base.core
        if dish_id is not None:
            return core.index_by_id.get(dish_id)
        if self.step["type"] == "recommend":
            return core.index_by_id[self.step["primary"]["id"]]
        post = self.posterior()
        r = post.ranked()
        return post.indices[r[0]] if r else None

    def refining(self, kind, dish_id):
        """SessionState.refining. Returns ("ok", state) or ("fail", closest index or None).

        `kind` is the Swift Refinement.Kind raw value."""
        core = self.base.core
        c = core.config
        star = self.subject(dish_id)
        if star is None:
            return "fail", None
        name = core.dishes[star].get("name", core.ids[star])
        nxt = self.copy()
        nxt.finished = True
        nxt.instant = None
        if kind == "notThis":
            nxt.excluded[star] = True
            row = core.sim_row(star)
            for i, x in enumerate(nxt.logw):
                if _finite(x):
                    nxt.logw[i] = x - c.not_this_penalty * row[i]
            nxt.reason_override = None
        elif kind == "moreLike":
            row = core.sim_row(star)
            for i, x in enumerate(nxt.logw):
                if _finite(x):
                    sim = row[i]
                    nxt.logw[i] = x + c.more_like_eta * sim
                    if sim > c.more_like_max_similarity:
                        nxt.excluded[i] = True
            nxt.excluded[star] = True
            nxt.reason_override = TEXT_MORE_LIKE.replace("{dish}", name)
        else:
            axis = c.refine_axes.get(SWIFT_TO_HARNESS.get(kind, kind))
            if axis is None:
                return "fail", None
            attribute, lower = axis
            ref = core.attr(star, attribute)
            rule = StrictBetter(attribute, ref, lower)
            nxt.strict = None
            others = [i for i in nxt.candidates() if i != star]
            if not any(rule.passes(core.attr(o, attribute)) for o in others):
                post = Posterior.from_logw(self.logw, others)
                pos = {i: k for k, i in enumerate(post.indices)}
                others.sort(key=lambda a: (abs(core.attr(a, attribute) - ref), -post.p[pos[a]], a))
                return "fail", (others[0] if others else None)
            eps = c.refine_epsilon
            worse = dmath.log(c.refine_worse_factor)
            for i, w in enumerate(nxt.logw):
                if not _finite(w):
                    continue
                x = core.attr(i, attribute)
                diff = float(ref - x if lower else x - ref)
                m = dmath.sigmoid(c.refine_slope * diff)
                yes = eps + (1 - 2 * eps) * m
                ns = c.nu * (1 + c.beta * 4 * m * (1 - m))
                w += dmath.log(yes / (1 + ns))
                if not rule.passes(x):
                    w += worse
                nxt.logw[i] = w
            nxt.strict = rule
            words = TEXT_CONTRAST.get(attribute)
            word = words[0 if lower else 1] if words else ""
            nxt.reason_override = TEXT_REFINED.replace("{word}", word).replace("{dish}", name)
        nxt.advance()
        return "ok", nxt


def answer_match(q, chosen):
    """SessionState.answerMatch: the chosen option's m(d), or 1 - m(yes) for "no"."""
    role = q.options[chosen]["role"]
    if role in ("a", "b", "choice", "yes"):
        return q.match[chosen] if q.match[chosen] else None
    if role == "no":
        y = next((n for n, o in enumerate(q.options) if o["role"] == "yes"), None)
        if y is None or not q.match[y]:
            return None
        return [1 - v for v in q.match[y]]
    return None


# Refinement.Kind raw values (Session.swift) <-> bench.interface REFINEMENTS.
HARNESS_TO_SWIFT = {"not_this": "notThis", "more_like": "moreLike", "lighter": "lighter",
                    "cheaper": "cheaper", "less_spicy": "lessSpicy", "warmer": "warmer"}
SWIFT_TO_HARNESS = {v: k for k, v in HARNESS_TO_SWIFT.items()}
