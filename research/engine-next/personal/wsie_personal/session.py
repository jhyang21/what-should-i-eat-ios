"""The guided session and the alternatives, ported from `Session.swift`,
`Planner.swift` and `Recommend.swift` on `origin/engine`.

Both engines (baseline and personal) share this code: personalisation acts
only through the log prior handed in and the wildcard policy. Reasons and
refinements are not ported; the personal engine writes its own reasons.
"""

from __future__ import annotations

import math

from .rng import SplitMix64, derive

STOP_TOP_MASS = 0.35
STOP_TOP_RATIO = 1.5
STOP_DIVERSE_MASS = 0.70
STOP_MIN_SCORE = 0.05
MIN_QUESTIONS = 2
QUESTION_CAP = 6
TIE_BAND = 0.05
OPENER_REPEAT = 0.7
CUISINE_GROUPS = 4
CUISINE_MIN_MASS = 0.03
MMR_LAMBDA = 0.7
MAX_ALT_SIM = 0.85
ALTERNATIVES = 3
WILDCARD_MIN_MATCH = 0.5


class Posterior:
    __slots__ = ("idx", "p")

    def __init__(self, logw, cands):
        mx = -math.inf
        for i in cands:
            if logw[i] > mx:
                mx = logw[i]
        w = [math.exp(logw[i] - mx) if mx > -math.inf else 1.0 for i in cands]
        tot = sum(w)
        self.idx = list(cands)
        self.p = [x / tot for x in w] if tot > 0 else w

    def ranked(self):
        return sorted(range(len(self.p)), key=lambda k: (-self.p[k], self.idx[k]))


def eig(post, lik, ent):
    had = 0.0
    for k, i in enumerate(post.idx):
        had += post.p[k] * ent[i]
    ha = 0.0
    for row in lik:
        pa = 0.0
        for k, i in enumerate(post.idx):
            pa += post.p[k] * row[i]
        if pa > 0:
            ha -= pa * math.log2(pa)
    return max(0.0, ha - had)


class Plan:
    __slots__ = ("q", "options", "lik", "eig", "score")

    def __init__(self, q, options, lik, g):
        self.q = q
        self.options = options
        self.lik = lik
        self.eig = g
        self.score = g / q.seconds


def dynamic_plan(q, post, n):
    """Greedy choice of up to 4 groups by information gain, each with
    posterior mass >= 3%, plus "surprise me" (`Planner.dynamicPlan`)."""
    opts = q.options
    constant = [k for k, o in enumerate(opts) if o["role"] == "surprise"]
    ns = len(q.sigs)
    sig_mass = [0.0] * ns
    for k, i in enumerate(post.idx):
        sig_mass[q.sig_of[i]] += post.p[k]
    sig_post = _SigPost(sig_mass)
    pool = []
    for o, opt in enumerate(opts):
        if opt["role"] != "choice" or q.match[o] is None:
            continue
        mass = sum(sig_mass[s] * q.sigs[s][o] for s in range(ns))
        if mass >= CUISINE_MIN_MASS:
            pool.append(o)
    if len(pool) < 2:
        return None
    chosen = []
    best_eig = 0.0
    while len(chosen) < CUISINE_GROUPS and pool:
        pick = None
        for o in pool:
            lik, ent = _sig_rows(q, sorted(chosen + [o]) + constant)
            g = eig(sig_post, lik, ent)
            if pick is None or g > pick[1] + 1e-12:
                pick = (o, g)
        chosen.append(pick[0])
        pool.remove(pick[0])
        best_eig = pick[1]
    if len(chosen) < 2:
        return None
    shown = sorted(chosen) + constant
    lik, _ = _sig_rows(q, shown)
    per_dish = [[row[q.sig_of[i]] for i in range(n)] for row in lik]
    return Plan(q, shown, per_dish, best_eig)


class _SigPost:
    def __init__(self, mass):
        self.idx = list(range(len(mass)))
        self.p = mass


def _sig_rows(q, option_ids):
    ns = len(q.sigs)
    lik = [[0.0] * ns for _ in option_ids]
    ent = [0.0] * ns
    for s in range(ns):
        u = [q.sig_unnormalized(k, s) for k in option_ids]
        tot = sum(u)
        h = 0.0
        for j, x in enumerate(u):
            p = x / tot
            lik[j][s] = p
            if p > 0:
                h -= p * math.log2(p)
        ent[s] = h
    return lik, ent


def mmr(cat, post, first, count, allowed=None, logp_bonus=None):
    """Maximal marginal relevance alternatives (`Recommender.diverse`)."""
    primary = post.idx[first]
    fam = cat.family_of[primary]
    chosen = [primary]
    pmax = max(post.p) if post.p else 0.0
    sim = cat.sim
    maxsim = [sim[i][primary] for i in post.idx]
    used = {first}
    while len(chosen) < count + 1:
        best = None
        for k, i in enumerate(post.idx):
            if k in used:
                continue
            if cat.family_of[i] == fam or maxsim[k] > MAX_ALT_SIM or (allowed is not None and not allowed(k)):
                continue
            v = MMR_LAMBDA * (post.p[k] / pmax if pmax > 0 else 0) - (1 - MMR_LAMBDA) * maxsim[k]
            if best is None or v > best[1]:
                best = (k, v)
        if best is None:
            break
        used.add(best[0])
        i = post.idx[best[0]]
        chosen.append(i)
        row = sim[i]
        for k, j in enumerate(post.idx):
            if row[j] > maxsim[k]:
                maxsim[k] = row[j]
    return chosen[1:]


def diverse_mass(cat, post):
    r = post.ranked()
    if not r:
        return 0.0
    first = r[0]
    alts = mmr(cat, post, first, ALTERNATIVES)
    pos = {i: k for k, i in enumerate(post.idx)}
    return post.p[first] + sum(post.p[pos[i]] for i in alts)


def baseline_wildcard(cat, post, primary, keep, answers, cuisine_taken_days, wildcard_days=30.0, allowed=None):
    """`Recommender.wildcardPick`: the most probable dish from a cuisine not
    taken in 30 days that fits every answer at >= 0.5."""
    chosen = [primary] + keep
    fam = cat.family_of[primary]
    best = None
    for k, i in enumerate(post.idx):
        if (allowed is not None and not allowed(k)) or i in chosen:
            continue
        if cat.family_of[i] == fam:
            continue
        if any(cat.sim[c][i] > MAX_ALT_SIM for c in chosen):
            continue
        c0 = cat.cuisines_of[i][0] if cat.cuisines_of[i] else ""
        if any((cat.cuisines_of[c][0] if cat.cuisines_of[c] else "") == c0 for c in chosen):
            continue
        if any(cuisine_taken_days.get(cu, math.inf) < wildcard_days for cu in cat.cuisines_of[i]):
            continue
        if not all(m is None or m[i] >= WILDCARD_MIN_MATCH for m in answers):
            continue
        if best is None or post.p[k] > best[1]:
            best = (i, post.p[k])
    return None if best is None else best[0]


class Result:
    __slots__ = ("primary", "alts", "wildcard", "questions", "answers", "opener", "seconds", "post")

    def __init__(self, primary, alts, wildcard, questions, answers, opener, seconds=0.0, post=None):
        self.seconds = seconds
        self.post = post
        self.primary = primary
        self.alts = alts
        self.wildcard = wildcard
        self.questions = questions
        self.answers = answers
        self.opener = opener

    @property
    def shown(self):
        return [self.primary] + list(self.alts)


def answer_match(q, chosen):
    role = q.options[chosen]["role"]
    if role in ("a", "b", "choice", "yes"):
        return q.match[chosen]
    if role == "no":
        for y, o in enumerate(q.options):
            if o["role"] == "yes" and q.match[y] is not None:
                return [1 - x for x in q.match[y]]
    return None


def run_guided(cat, logprior, allowed_mask, answerer, seed, wildcard_fn, prev_opener=None, max_questions=QUESTION_CAP):
    """One guided session. `answerer(q, option_indices) -> option index`.
    `wildcard_fn(post, primary, keep, answer_matches) -> dish or None`."""
    n = cat.n
    logw = [logprior[i] if allowed_mask[i] else -math.inf for i in range(n)]
    cands = [i for i in range(n) if math.isfinite(logw[i])]
    asked = 0
    spent = set()
    kinds = []
    answers = []
    opener = None
    seconds = 0.0
    while True:
        post = Posterior(logw, cands)
        if len(cands) <= 1 or asked >= max_questions:
            break
        first = asked == 0
        blocked_kind = kinds[-1] if len(kinds) >= 2 and kinds[-1] == kinds[-2] else None
        plans = []
        for q in cat.questions:
            if q.axis in spent:
                continue
            if first and not (q.kind == "pair" and q.stage == "broad"):
                continue
            if q.kind == blocked_kind:
                continue
            if q.dynamic:
                pl = dynamic_plan(q, post, n)
                if pl is None:
                    continue
            else:
                pl = Plan(q, list(range(len(q.options))), q.lik, eig(post, q.lik, q.ent))
            if first and q.id == prev_opener:
                pl.score *= OPENER_REPEAT
            plans.append(pl)
        if not plans:
            break
        best = max(p.score for p in plans)
        near = [p for p in plans if p.score >= best * (1 - TIE_BAND)]
        rng = SplitMix64(derive(seed, 100 + asked))
        plan = near[0] if len(near) == 1 else near[rng.next_int(len(near))]
        if asked >= MIN_QUESTIONS and _should_stop(cat, post, plan):
            break
        k = answerer(plan.q, plan.options)
        seconds += question_seconds(plan.q, plan.options)
        row = plan.lik[k]
        for i in cands:
            logw[i] += math.log(row[i])
        chosen_opt = plan.options[k]
        role = plan.q.options[chosen_opt]["role"]
        if role not in ("either", "not_sure", "surprise"):
            answers.append(answer_match(plan.q, chosen_opt))
        spent.add(plan.q.axis)
        kinds.append(plan.q.kind)
        if first:
            opener = plan.q.id
        asked += 1
    post = Posterior(logw, cands)
    r = post.ranked()
    first = r[0]
    primary = post.idx[first]
    alts = mmr(cat, post, first, ALTERNATIVES)
    wild = None
    if alts:
        w = wildcard_fn(post, primary, alts[:-1], answers)
        if w is not None:
            wild = w
            alts[-1] = w
    return Result(primary, alts, wild, asked, answers, opener, seconds, post)


# Seconds per question kind: the bench's fixed table (bench/costs.py),
# fixed part + per non-neutral option shown.
COSTS = {"pair": (2.0, 0.0), "ternary": (2.5, 0.0), "multi": (2.0, 0.5)}
NEUTRAL = ("either", "not_sure", "none", "surprise")


def question_seconds(q, option_ids):
    fixed, per = COSTS[q.kind]
    return fixed + per * sum(1 for k in option_ids if q.options[k]["role"] not in NEUTRAL)


def _should_stop(cat, post, plan):
    if plan.score < STOP_MIN_SCORE:
        return True
    r = post.ranked()
    p1 = post.p[r[0]]
    p2 = post.p[r[1]] if len(r) > 1 else 0.0
    if p1 >= STOP_TOP_MASS and (p2 == 0 or p1 / p2 >= STOP_TOP_RATIO):
        return True
    return diverse_mass(cat, post) >= STOP_DIVERSE_MASS
