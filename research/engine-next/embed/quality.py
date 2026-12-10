"""Does a dish space match human sense?

- Triplet accuracy on `data/human_triplets.json` (written before any space
  existed). Ties count half.
- Nearest neighbours for a fixed probe list, printed for reading.
- k-medoids clusters, printed for reading.
- Analogies on dense spaces: a - b + c, nearest dish not in {a, b, c}.
"""
import json
import os

import linalg

HERE = os.path.dirname(os.path.abspath(__file__))

PROBES = ["pho-bo", "tonkotsu-ramen", "margherita-pizza", "cheeseburger", "chicken-tikka-masala",
          "pad-thai", "carne-asada-tacos", "hummus", "chicken-caesar-salad", "poke-bowl", "churros", "mango-lassi",
          "bibimbap", "shakshuka", "french-fries", "buffalo-wings", "gyoza", "paella", "flan",
          "avocado-toast", "cold-brew", "kitfo", "boiled-peanuts", "halo-halo"]

ANALOGIES = [
    # (a, b, c, expected): a - b + c ~ expected
    ("pho-bo", "beef-noodle-soup", "lu-rou-fan", None),
    ("pho-ga", "pho-bo", "carne-asada-tacos", None),
    ("vegetable-lo-mein", "chicken-lo-mein", "shrimp-fried-rice", "vegetable-fried-rice"),
    ("pho-ga", "pho-bo", "bulgogi", None),
    ("vegetable-pho", "pho-bo", "banh-mi-thit", "tofu-banh-mi"),
    ("vegetable-fried-rice", "shrimp-fried-rice", "chicken-lo-mein", "vegetable-lo-mein"),
    ("tofu-banh-mi", "banh-mi-thit", "cheeseburger", "veggie-burger"),
    ("cheese-enchiladas", "chicken-enchiladas", "carne-asada-burrito", "bean-and-cheese-burrito"),
    ("spicy-miso-ramen", "tonkotsu-ramen", "pho-bo", "bun-bo-hue"),
    ("tonkotsu-ramen", "japanese", "korean", "ramyeon"),
]


def load_triplets():
    with open(os.path.join(HERE, "data", "human_triplets.json"), encoding="utf-8") as f:
        t = json.load(f)
    return t["cross"], t["within"]


def triplet_accuracy(space, cat, rows):
    ok = 0.0
    fails = []
    for a, b, c in rows:
        i, j, k = cat.index[a], cat.index[b], cat.index[c]
        sb, sc = space.S[i][j], space.S[i][k]
        if sb > sc + 1e-12:
            ok += 1
        elif abs(sb - sc) <= 1e-12:
            ok += 0.5
            fails.append((a, b, c, "tie"))
        else:
            fails.append((a, b, c, round(sb - sc, 3)))
    return ok / len(rows), fails


def neighbours_text(space, cat, probes=PROBES, k=5):
    lines = []
    for p in probes:
        if p not in cat.index:
            continue
        i = cat.index[p]
        nb = space.neighbours(i, k)
        lines.append(f"{p}: " + ", ".join(f"{cat.dishes[j]['id']} {space.S[i][j]:.2f}" for j in nb))
    return lines


def kmedoids(space, k, iters=30):
    """Deterministic k-medoids (farthest-first start, then alternate)."""
    n = len(space.S)
    S = space.S
    med = [max(range(n), key=lambda i: (sum(S[i]), -i))]
    while len(med) < k:
        med.append(max(range(n), key=lambda i: (-max(S[i][m] for m in med), -i)))
    for _ in range(iters):
        groups = {m: [] for m in med}
        for i in range(n):
            groups[max(med, key=lambda m: (S[i][m], -m))].append(i)
        new = []
        for m, g in groups.items():
            if not g:
                new.append(m)
                continue
            new.append(max(g, key=lambda c: (sum(S[c][x] for x in g), -c)))
        if sorted(new) == sorted(med):
            break
        med = new
    groups = {m: [] for m in med}
    for i in range(n):
        groups[max(med, key=lambda m: (S[i][m], -m))].append(i)
    return groups


def cluster_purity(groups, labels):
    """Share of dishes whose label is the majority label of their cluster."""
    tot = 0
    for g in groups.values():
        cnt = {}
        for i in g:
            cnt[labels[i]] = cnt.get(labels[i], 0) + 1
        tot += max(cnt.values()) if cnt else 0
    return tot / sum(len(g) for g in groups.values())


def analogy(space, cat, a, b, c):
    """a - b + c on dense spaces; `b`/`c` may be cuisine ids, then the
    cuisine centroid stands in."""
    x = space.dense

    def vec(name):
        if name in cat.index:
            return x[cat.index[name]]
        members = [i for i, d in enumerate(cat.dishes) if name in d["cuisines"]]
        m = [sum(x[i][t] for i in members) / len(members) for t in range(len(x[0]))]
        return m
    q = linalg.unit([p - r + s for p, r, s in zip(vec(a), vec(b), vec(c))])
    skip = {cat.index[n] for n in (a, b, c) if n in cat.index}
    best = sorted((i for i in range(len(x)) if i not in skip), key=lambda i: -linalg.dot(q, x[i]))
    return [cat.dishes[i]["id"] for i in best[:3]]
