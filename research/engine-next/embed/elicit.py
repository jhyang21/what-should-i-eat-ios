"""Choice-based elicitation over (target dish, view) hypotheses.

A hypothesis h = (t, v) says: "the user wants something like dish t, in the
sense of view v". Its utility for a dish d is R_v[t][d], the percentile rank
of d among t's neighbours in that view (views.py). The posterior is a
weight per hypothesis over the allowed dishes only (the diet filter runs
before this module and is never widened).

Questions:
- dish cards ("dish_pick"): 2-4 dishes plus "none of these". Choice model:
  P(card i | h) = eps/(n+1) + (1-eps) softmax_i(beta R_h(card), beta theta_none).
  "Either" or a skip carries no evidence.
- bank questions (the catalogue's attribute questions), optional: the
  option's match value on t, as the current engine reads it.
Each step asks the question with the most expected information per second
(Lindley 1956), from a fixed table of the engine's own time estimates.

Slate: four dishes chosen greedily for expected coverage, the chance that
at least one is acceptable under the posterior (monotone submodular, so
greedy is within 1 - 1/e of the best set; Nemhauser, Wolsey and Fisher
1978). One slot may be a wildcard from another cuisine.

No randomness except the "random" card policy (an ablation), which draws
from a seeded LCG. Ties break by dish index.
"""
import math
from dataclasses import dataclass, field, replace

# The engine's own guess at what a screen costs a person, in seconds: a tap,
# reading every word shown, and a choice that grows with log2(options + 1)
# (Hick-Hyman). Reading 0.25 s a word is 240 words a minute (Brysbaert 2019);
# the tap and the per-bit cost are round guesses. The evaluation varies the
# true cost under three time models, so the engine is never fitted to one.
# Owner: this prototype. Removal condition: replace with medians of the beta
# events question_shown/answered.
TAP_SECONDS, WORD_SECONDS, BIT_SECONDS = 1.0, 0.25, 0.5
NEUTRAL = ("either", "not_sure", "none", "surprise")
CARD_PROMPT = "Which sounds best right now?"
CARD_NONE_LABEL = "None of these"


def word_count(text):
    return len([w for w in (text or "").replace("-", " ").split() if any(ch.isalnum() for ch in w)])


def screen_seconds(words, choices):
    return TAP_SECONDS + WORD_SECONDS * words + BIT_SECONDS * math.log2(choices + 1)


@dataclass
class Config:
    beta: float = 12.0          # choice sharpness on the rank scale
    eps: float = 0.12           # lapse rate for card picks
    eps_bank: float = 0.2       # lapse rate for attribute questions
    theta_none: float = 0.9     # rank below which "none of these" wins
    card_sizes: tuple = (2, 3, 4)
    use_bank: bool = False
    use_cards: bool = True
    views: tuple = ("whole", "cuisine", "form", "ingredients", "feel", "words")
    pool: int = 24              # cards drawn from the most likely dishes
    support: int = 150          # hypotheses kept for EIG and coverage
    min_queries: int = 1
    max_queries: int = 5
    stop_coverage: float = 0.85
    stop_bits_per_s: float = 0.05
    acc_beta: float = 40.0      # acceptable: rank above acc_theta, softly
    acc_theta: float = 0.95
    slate: int = 4
    wildcard: bool = True
    wildcard_min_ratio: float = 0.25
    slate_candidates: int = 40
    policy: str = "eig"         # "eig" | "slate" | "random" | "spread"
    sparse_top: float = 1.0     # keep only the top share of each rank row (the
                                # rest share one value), as a large catalogue
                                # would store top-k neighbour lists


def sigmoid(x):
    if x >= 0:
        return 1.0 / (1.0 + math.exp(-x))
    z = math.exp(x)
    return z / (1.0 + z)


class Posterior:
    """Log weights over hypotheses (t, v) for t in `allowed`."""

    def __init__(self, allowed, n_views, logprior_t, logprior_v):
        self.allowed = list(allowed)
        self.h = [(t, v) for t in self.allowed for v in range(n_views)]
        self.n_views = n_views
        lt = dict(zip(self.allowed, logprior_t))
        self.logw = [lt[t] + logprior_v[v] for t, v in self.h]
        self.dead = set()          # dishes ruled out ("not this")
        self._norm()

    def _norm(self):
        m = max(self.logw)
        e = [math.exp(x - m) for x in self.logw]
        z = sum(e)
        self.p = [x / z for x in e]

    def update(self, lik):
        """`lik`: likelihood per hypothesis (same order as self.h)."""
        self.logw = [w + math.log(max(x, 1e-12)) for w, x in zip(self.logw, lik)]
        self._norm()

    def kill(self, t):
        self.dead.add(t)
        self.logw = [-1e9 if ht == t else w for (ht, _), w in zip(self.h, self.logw)]
        self._norm()

    def support(self, n):
        idx = sorted(range(len(self.h)), key=lambda k: (-self.p[k], k))[:n]
        return [k for k in idx if self.p[k] > 0]

    def dish_mass(self):
        m = {}
        for (t, _), p in zip(self.h, self.p):
            m[t] = m.get(t, 0.0) + p
        return m

    def view_mass(self):
        m = [0.0] * self.n_views
        for (_, v), p in zip(self.h, self.p):
            m[v] += p
        return m


@dataclass
class BankQuestion:
    id: str
    kind: str
    prompt: str
    options: list               # [(option id, label, role, match)]
    table: dict = field(default_factory=dict)  # option id -> list over dishes of match value


class Model:
    """What a session reads: a rank matrix per view (Config.views order) and
    the bank's match tables."""

    def __init__(self, R, bank=(), name_words=None):
        self.R = R
        self.bank = list(bank)
        self.name_words = name_words or [2] * len(R[0])   # words in each dish name


# ------------------------------------------------------------ likelihoods

def card_lik_row(cards, outcome, row, c):
    """P(outcome | h) for one hypothesis whose rank row is `row`.
    outcome in 0..n-1 (a card) or n ("none")."""
    n = len(cards)
    u = [c.beta * row[x] for x in cards]
    u.append(c.beta * c.theta_none)
    mx = max(u)
    ex = [math.exp(x - mx) for x in u]
    return c.eps / (n + 1) + (1 - c.eps) * ex[outcome] / sum(ex)


def bank_probs(q, t, c):
    """P(option | target t) over the described options."""
    if q.kind == "ternary":
        y = next(o[0] for o in q.options if o[2] == "yes")
        nid = next(o[0] for o in q.options if o[2] == "no")
        a = c.eps_bank / 2 + (1 - c.eps_bank) * q.table[y][t]
        return {y: a, nid: 1 - a}
    ids = [o[0] for o in q.options if o[2] not in NEUTRAL]
    ms = [q.table[o][t] for o in ids]
    z = sum(ms)
    k = len(ids)
    return {o: c.eps_bank / k + (1 - c.eps_bank) * (m / z if z > 0 else 1 / k) for o, m in zip(ids, ms)}


# ------------------------------------------------------------------- EIG

def _h(ps):
    return -sum(p * math.log2(p) for p in ps if p > 0)


class _Ctx:
    """The truncated posterior, gathered once per question choice. `ex(d)`
    caches exp(beta (R_h(d) - 1)) per hypothesis, so a card set's EIG is a
    few sums (ranks are <= 1, so no overflow)."""

    def __init__(self, post, support, model, c):
        z = sum(post.p[k] for k in support)
        self.ps = [post.p[k] / z for k in support]
        self.rows = [model.R[post.h[k][1]][post.h[k][0]] for k in support]
        self.ts = [post.h[k][0] for k in support]
        self.beta = c.beta
        self.none = math.exp(c.beta * (c.theta_none - 1))
        self._ex = {}

    def ex(self, d):
        v = self._ex.get(d)
        if v is None:
            b, exp = self.beta, math.exp
            v = self._ex[d] = [exp(b * (row[d] - 1)) for row in self.rows]
        return v


def eig_cards(cards, ctx, c):
    k = len(cards) + 1
    cols = [ctx.ex(x) for x in cards]
    marg = [0.0] * k
    hc = 0.0
    e = c.eps
    base = e / k
    keep = 1 - e
    nn = ctx.none
    log2 = math.log2
    for i, p in enumerate(ctx.ps):
        vals = [col[i] for col in cols]
        vals.append(nn)
        z = sum(vals)
        for o in range(k):
            q = base + keep * vals[o] / z
            marg[o] += p * q
            hc -= p * q * log2(q)
    return _h(marg) - hc


def eig_bank(q, ctx, c):
    marg = {}
    hc = 0.0
    for p, t in zip(ctx.ps, ctx.ts):
        probs = bank_probs(q, t, c)
        for o, x in probs.items():
            marg[o] = marg.get(o, 0.0) + p * x
        hc += p * _h(probs.values())
    return _h(marg.values()) - hc


def card_seconds(cards, model):
    words = word_count(CARD_PROMPT) + word_count(CARD_NONE_LABEL) + sum(model.name_words[d] for d in cards)
    return screen_seconds(words, len(cards))


def bank_seconds(q):
    words = word_count(q.prompt) + sum(word_count(o[1]) for o in q.options)
    choices = 2 if q.kind == "ternary" else sum(1 for o in q.options if o[2] not in NEUTRAL)
    return screen_seconds(words, choices)


def _pool(post, c, shown):
    mass = post.dish_mass()
    order = sorted((t for t in mass if t not in shown and t not in post.dead), key=lambda t: (-mass[t], t))
    return order[:c.pool]


def _best_cards(pool, ctx, c):
    """Best card set per size: exhaustive pairs, then greedy growth."""
    out = {}
    if len(pool) < 2:
        return out
    best = None
    for i in range(len(pool)):
        for j in range(i + 1, len(pool)):
            v = eig_cards([pool[i], pool[j]], ctx, c)
            if best is None or v > best[0] + 1e-12:
                best = (v, [pool[i], pool[j]])
    out[2] = best
    cards = list(best[1])
    for n in range(3, max(c.card_sizes) + 1):
        cand = None
        for d in pool:
            if d in cards:
                continue
            v = eig_cards(cards + [d], ctx, c)
            if cand is None or v > cand[0] + 1e-12:
                cand = (v, cards + [d])
        if cand is None:
            break
        cards = cand[1]
        out[n] = cand
    return out


def _spread_cards(pool, R, n):
    """Policy "spread": most likely dish, then the dishes least like those
    already chosen (first view). A simple non-adaptive comparison."""
    cards = [pool[0]]
    while len(cards) < min(n, len(pool)):
        cards.append(min((x for x in pool if x not in cards), key=lambda x: (max(R[y][x] for y in cards), x)))
    return cards


def _random_cards(pool, n, seed):
    k, cards, s = list(pool), [], seed % (1 << 64)
    while len(cards) < n and k:
        s = (s * 6364136223846793005 + 1442695040888963407) % (1 << 64)
        cards.append(k.pop((s >> 33) % len(k)))
    return cards


def choose_question(post, model, c, shown, asked_bank, step_seed=0):
    """Best (score per second, kind, payload); payload is a card list or a
    BankQuestion. None when nothing can be asked."""
    ctx = _Ctx(post, post.support(c.support), model, c)
    best = None
    if c.use_cards:
        pool = _pool(post, c, shown)
        if c.policy == "eig":
            sets = _best_cards(pool, ctx, c)
        elif c.policy == "slate":
            # Show the best coverage set of each size as the cards: under a
            # choice model the EVOI-best choice query and the best
            # recommendation set coincide (Viappiani and Boutilier 2010).
            # Shown dishes are left out so each screen is new.
            sets = {}
            for n in c.card_sizes:
                cards = build_slate(post, model, replace(c, slate=n, wildcard=False), None,
                                    exclude=frozenset(shown))[0]
                if len(cards) == n:
                    sets[n] = (eig_cards(cards, ctx, c), cards)
        else:
            sets = {}
            for n in c.card_sizes:
                if len(pool) >= n:
                    cards = (_random_cards(pool, n, step_seed) if c.policy == "random"
                             else _spread_cards(pool, model.R[0], n))
                    sets[n] = (eig_cards(cards, ctx, c), cards)
        for n in c.card_sizes:
            if n in sets:
                v = sets[n][0] / card_seconds(sets[n][1], model)
                if best is None or v > best[0] + 1e-12:
                    best = (v, "dish_pick", sets[n][1])
    if c.use_bank:
        for q in model.bank:
            if q.id not in asked_bank:
                v = eig_bank(q, ctx, c) / bank_seconds(q)
                if best is None or v > best[0] + 1e-12:
                    best = (v, "bank", q)
    return best


def update_cards(post, model, c, cards, outcome):
    if outcome is None:
        return
    post.update([card_lik_row(cards, outcome, model.R[v][t], c) for t, v in post.h])


def update_bank(post, c, q, option_id):
    roles = {o[0]: o[2] for o in q.options}
    if roles.get(option_id, "either") in NEUTRAL:
        return
    post.update([bank_probs(q, t, c).get(option_id, 1e-6) for t, _ in post.h])


# ------------------------------------------------------------------ slate

def build_slate(post, model, c, cuisine_of, recent_cuisines=frozenset(), exclude=frozenset(), keep=None):
    """(slate, wildcard dish or None, expected coverage). `keep`: an
    optional predicate a dish must pass (used by directional refinements)."""
    support = post.support(c.support)
    z = sum(post.p[k] for k in support)
    ps = [post.p[k] / z for k in support]
    rows = [model.R[post.h[k][1]][post.h[k][0]] for k in support]
    ab, at = c.acc_beta, c.acc_theta
    live = [t for t in post.allowed if t not in post.dead and t not in exclude and (keep is None or keep(t))]
    if not live:
        return [], None, 0.0
    exp_acc = {d: sum(p * sigmoid(ab * (row[d] - at)) for p, row in zip(ps, rows)) for d in live}
    cand = sorted(live, key=lambda d: (-exp_acc[d], d))[:max(c.slate_candidates, c.slate)]
    acc = {d: [sigmoid(ab * (row[d] - at)) for row in rows] for d in cand}
    miss = [1.0] * len(ps)       # P(no slate dish acceptable | h)
    slate, wild = [], None
    n = min(c.slate, len(cand))
    while len(slate) < n:
        rest = [d for d in cand if d not in slate]
        g = {d: sum(p * m * a for p, m, a in zip(ps, miss, acc[d])) for d in rest}
        pick = max(rest, key=lambda d: (g[d], -d))
        if c.wildcard and n == c.slate and len(slate) == n - 1:
            used = {cuisine_of[x] for x in slate} | set(recent_cuisines)
            other = [d for d in rest if cuisine_of[d] not in used]
            if other:
                w = max(other, key=lambda d: (g[d], -d))
                if w != pick and g[w] >= c.wildcard_min_ratio * g[pick]:
                    pick, wild = w, w
        slate.append(pick)
        miss = [m * (1 - a) for m, a in zip(miss, acc[pick])]
    return slate, wild, 1 - sum(p * m for p, m in zip(ps, miss))
