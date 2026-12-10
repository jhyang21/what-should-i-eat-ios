"""Slate builders: the current "top one plus varied" rule and coverage.

Coverage: choose S (|S| = 4) to maximise
    F(S) = sum_t p(t) * (1 - prod_{s in S} (1 - K[s][t]))
the probability, under the belief p over the user's target, that at least
one shown dish is acceptable, where K[s][t] = P(s acceptable | target t).
F is monotone submodular (a probabilistic-coverage function), so greedy
gets >= 1 - 1/e of the best slate (Nemhauser, Wolsey and Fisher 1978).
With a 0/1 kernel this is weighted maximum coverage.
"""
from __future__ import annotations

MAX_ALT_SIM = 0.85
MMR_LAMBDA = 0.7


class Kernel:
    """Sparse acceptance kernel over a catalogue: for each dish s, the
    targets t with K[s][t] > 0 and the values."""

    def __init__(self, cat, kind: str = "hard", threshold: float = 0.8, width: float = 0.03):
        sim = cat.sim_matrix()
        n = len(cat)
        self.kind = kind
        self.cover = []
        import math
        for s in range(n):
            row = sim[s]
            if kind == "hard":
                lst = [(t, 1.0) for t in range(n) if row[t] >= threshold]
            else:
                lst = []
                for t in range(n):
                    z = (row[t] - threshold) / width
                    if z > -6:
                        k = 1.0 / (1.0 + math.exp(-z))
                        if k > 0.01:
                            lst.append((t, k))
            self.cover.append(lst)

    def mass(self, s: int, p: list) -> float:
        return sum(p[t] * k for t, k in self.cover[s])


def coverage_value(slate: list, p: list, kernel: Kernel) -> float:
    miss = {}
    for s in slate:
        for t, k in kernel.cover[s]:
            miss[t] = miss.get(t, 1.0) * (1 - k)
    return sum(p[t] * (1 - m) for t, m in miss.items())


def coverage_slate(p: list, support: list, kernel: Kernel, sim, size: int = 4, pool: int = 40,
                   max_alt_sim: float = MAX_ALT_SIM) -> tuple:
    """Greedy slate and its value F(S). The first pick is the single dish
    most likely to be acceptable (the Bayes pick under this loss), not the
    most likely target."""
    single = [(kernel.mass(s, p), -s) for s in support]
    single.sort(reverse=True)
    cand = [-x[1] for x in single[:pool]]
    miss: dict = {}
    chosen: list = []
    value = 0.0
    for _ in range(size):
        best = None
        for s in cand:
            if s in chosen:
                continue
            if any(sim[s][c] > max_alt_sim for c in chosen):
                continue
            g = 0.0
            for t, k in kernel.cover[s]:
                pt = p[t]
                if pt:
                    g += pt * miss.get(t, 1.0) * k
            if best is None or g > best[0] + 1e-15:
                best = (g, s)
        if best is None:
            break
        chosen.append(best[1])
        value += best[0]
        for t, k in kernel.cover[best[1]]:
            miss[t] = miss.get(t, 1.0) * (1 - k)
    return chosen, value


def coverage_value_fast(p: list, support: list, kernel: Kernel, size: int = 4, pool: int = 25) -> float:
    """F of the greedy slate without the near-duplicate gate (used inside
    look-ahead, where only the value is needed)."""
    single = []
    for s in support:
        m = 0.0
        for t, k in kernel.cover[s]:
            m += p[t] * k
        single.append((m, s))
    single.sort(reverse=True)
    cand = [s for _, s in single[:pool]]
    miss: dict = {}
    value = 0.0
    used = set()
    for _ in range(size):
        bg, bs = -1.0, None
        for s in cand:
            if s in used:
                continue
            g = 0.0
            for t, k in kernel.cover[s]:
                pt = p[t]
                if pt:
                    g += pt * miss.get(t, 1.0) * k
            if g > bg:
                bg, bs = g, s
        if bs is None:
            break
        used.add(bs)
        value += bg
        for t, k in kernel.cover[bs]:
            miss[t] = miss.get(t, 1.0) * (1 - k)
    return value


def mmr_slate(cat, p: list, support: list, answers_match: list, size: int = 4,
              wildcard: bool = True) -> list:
    """Port of `Recommender.build` with an empty history: primary = argmax p;
    three alternatives by maximal marginal relevance, none in the primary's
    family or with sim > 0.85; the last slot replaced by the wildcard (a dish
    from a first cuisine not yet shown that matches every cited answer at
    >= 0.5), when one exists."""
    sim = cat.sim_matrix()
    ranked = sorted(support, key=lambda i: (-p[i], i))
    primary = ranked[0]
    fam = cat.dishes[primary].family
    pmax = p[primary]
    chosen = [primary]
    max_sim = {i: sim[i][primary] for i in support}
    while len(chosen) < size:
        best = None
        for i in ranked:
            if i in chosen or cat.dishes[i].family == fam or max_sim[i] > MAX_ALT_SIM:
                continue
            v = MMR_LAMBDA * (p[i] / pmax if pmax > 0 else 0) - (1 - MMR_LAMBDA) * max_sim[i]
            if best is None or v > best[0]:
                best = (v, i)
        if best is None:
            break
        chosen.append(best[1])
        for i in support:
            max_sim[i] = max(max_sim[i], sim[i][best[1]])
    if wildcard and len(chosen) > 1:
        keep = chosen[:-1]
        best = None
        for i in ranked:
            if i in keep:
                continue
            d = cat.dishes[i]
            if d.family == fam:
                continue
            if any(sim[c][i] > MAX_ALT_SIM for c in keep):
                continue
            if any(cat.dishes[c].cuisines[0] == d.cuisines[0] for c in keep):
                continue
            if not all(m[i] >= 0.5 for m in answers_match):
                continue
            best = i
            break  # ranked order = highest p first
        if best is not None:
            chosen[-1] = best
    return chosen
