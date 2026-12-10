"""Dish spaces built only from catalogue fields.

Every space ends as one unit vector per dish; similarity is the cosine.
Spaces:

- `spec`: the current engine's similarity (attribute cosine + Jaccard on
  cuisine, format, proteins), kept as the reference.
- `hand`: weighted blocks (cuisine, family, format, course, proteins,
  textures, the eight attributes, slots, seasons, ingredients by TF-IDF,
  words from name/aliases/blurb/search). Each block is unit length and
  scaled by sqrt(weight), so the cosine is a weighted mean of block cosines.
- `pca`: kernel PCA of a space to k dense dimensions (denoise and compress).
- `ppmi`: ingredients embedded by SVD of their positive PMI co-occurrence
  (Levy and Goldberg 2014 show this matches skip-gram); a dish's ingredient
  block becomes the IDF-weighted mean of its ingredient vectors.
"""
import math
import re

import linalg

BLOCKS = ["cuisine", "family", "format", "course", "protein", "texture", "attr",
          "slot", "season", "ingredient", "text"]

DEFAULT_WEIGHTS = {
    "cuisine": 1.0, "family": 0.4, "format": 1.0, "course": 0.8, "protein": 0.8,
    "texture": 0.5, "attr": 1.2, "slot": 0.3, "season": 0.1, "ingredient": 1.0, "text": 0.8,
}

STOP = set("""a an and the of with in on or to over under from for by at as its it into
like style served topped filled plus side sides dish dishes made bowl plate""".split())


def tokens(s):
    out = []
    for w in re.findall(r"[a-z]+", s.lower()):
        if len(w) < 3 or w in STOP:
            continue
        if w.endswith("ies") and len(w) > 4:
            w = w[:-3] + "y"
        elif w.endswith("es") and len(w) > 4 and w[-3] in "sxz":
            w = w[:-2]
        elif w.endswith("s") and not w.endswith("ss") and len(w) > 3:
            w = w[:-1]
        out.append(w)
    return out


def _idf(docs):
    n = len(docs)
    df = {}
    for d in docs:
        for t in set(d):
            df[t] = df.get(t, 0) + 1
    return {t: math.log(n / c) for t, c in df.items()}


def _unit_sparse(v):
    n = linalg.sparse_norm(v)
    return {k: x / n for k, x in v.items()} if n > 0 else {}


def dish_text(d):
    s = d.get("search", {})
    parts = [d["name"]] + d.get("aliases", []) + [d.get("blurb", ""), s.get("term", "")] + s.get("alt", [])
    return tokens(" ".join(parts))


def block_features(cat):
    """Per dish: {block: sparse dict}, before weighting."""
    attrs = cat.enums["attributes"]
    ing_docs = [d.get("ingredients", []) for d in cat.dishes]
    ing_idf = _idf(ing_docs)
    txt_docs = [dish_text(d) for d in cat.dishes]
    txt_idf = _idf(txt_docs)
    out = []
    for d, ings, txt in zip(cat.dishes, ing_docs, txt_docs):
        f = {}
        f["cuisine"] = {c: 1.0 for c in d["cuisines"]}
        f["family"] = {cat.cuisine_family[c]: 1.0 for c in d["cuisines"]}
        f["format"] = {d["format"]: 1.0}
        f["course"] = {d["course"]: 1.0}
        f["protein"] = {p: 1.0 for p in d.get("proteins", [])} or {"none": 1.0}
        f["texture"] = {t: 1.0 for t in d.get("textures", [])}
        a = {}
        for at in attrs:
            mid = (at["min"] + at["max"]) / 2
            half = (at["max"] - at["min"]) / 2
            a[at["id"]] = (d["attr"].get(at["id"], mid) - mid) / half
        f["attr"] = a
        f["slot"] = {k: float(v) for k, v in d.get("slots", {}).items() if v}
        f["season"] = {k: float(v) - 1.0 for k, v in d.get("seasons", {}).items() if v != 1}
        f["ingredient"] = {i: ing_idf[i] for i in set(ings)}
        tf = {}
        for t in txt:
            tf[t] = tf.get(t, 0) + 1
        f["text"] = {t: (1 + math.log(c)) * txt_idf[t] for t, c in tf.items() if txt_idf[t] > 0}
        out.append(f)
    return out


def combine(blocks, weights):
    """Sparse unit vectors: each block unit-normalised then scaled."""
    vecs = []
    for f in blocks:
        v = {}
        for b in BLOCKS:
            w = weights.get(b, 0.0)
            if w <= 0 or b not in f:
                continue
            u = _unit_sparse(f[b])
            s = math.sqrt(w)
            for k, x in u.items():
                v[b + ":" + k] = x * s
        vecs.append(_unit_sparse(v))
    return vecs


def sim_matrix_sparse(vecs):
    n = len(vecs)
    s = [[0.0] * n for _ in range(n)]
    for i in range(n):
        s[i][i] = 1.0 if vecs[i] else 0.0
        for j in range(i + 1, n):
            x = linalg.sparse_dot(vecs[i], vecs[j])
            s[i][j] = s[j][i] = x
    return s


def sim_matrix_dense(x):
    n = len(x)
    s = [[0.0] * n for _ in range(n)]
    for i in range(n):
        for j in range(i, n):
            v = linalg.dot(x[i], x[j])
            s[i][j] = s[j][i] = v
    return s


class Space:
    """Unit vectors (dense when `dense`), the similarity matrix, a name."""

    def __init__(self, name, sim, dense=None):
        self.name = name
        self.S = sim
        self.dense = dense

    def neighbours(self, i, k=5):
        row = self.S[i]
        order = sorted((j for j in range(len(row)) if j != i), key=lambda j: (-row[j], j))
        return order[:k]


def hand_space(cat, weights=None, name="hand", blocks=None):
    blocks = blocks or block_features(cat)
    w = dict(DEFAULT_WEIGHTS)
    w.update(weights or {})
    vecs = combine(blocks, w)
    return Space(name, sim_matrix_sparse(vecs)), vecs


def kpca_space(sim, k, name):
    """Kernel PCA of a cosine kernel to k dims; vectors re-unitised so the
    engine keeps a cosine. Returns the space and the explained share."""
    kc = linalg.double_centre(sim)
    vals, vecs = linalg.top_eigen(kc, k, iters=80)
    n = len(sim)
    x = [[vecs[c][i] * math.sqrt(max(vals[c], 0.0)) for c in range(k)] for i in range(n)]
    x = [linalg.unit(r) for r in x]
    total = sum(kc[i][i] for i in range(n))
    return Space(name, sim_matrix_dense(x), dense=x), sum(max(v, 0) for v in vals) / total


def ppmi_ingredient_vectors(cat, k=24):
    """Ingredient vectors from the SVD of positive PMI over dish
    co-occurrence; returns {ingredient: dense vector}."""
    docs = [sorted(set(d.get("ingredients", []))) for d in cat.dishes]
    vocab = sorted({i for d in docs for i in d})
    pos = {i: k_ for k_, i in enumerate(vocab)}
    cnt = [0] * len(vocab)
    pair = {}
    for d in docs:
        for a in d:
            cnt[pos[a]] += 1
        for x in range(len(d)):
            for y in range(x + 1, len(d)):
                key = (pos[d[x]], pos[d[y]])
                pair[key] = pair.get(key, 0) + 1
    n = len(docs)
    m = [[0.0] * len(vocab) for _ in vocab]
    for (a, b), c in pair.items():
        pmi = math.log(c * n / (cnt[a] * cnt[b]))
        if pmi > 0:
            m[a][b] = m[b][a] = pmi
    # Ingredients seen once carry no co-occurrence evidence beyond one dish;
    # they keep a zero vector and fall back to the TF-IDF block.
    vals, vecs = linalg.top_eigen(m, k, iters=60, by_magnitude=True)
    out = {}
    for i, ing in enumerate(vocab):
        v = [vecs[c][i] * math.sqrt(abs(vals[c])) for c in range(k)]
        out[ing] = v
    return out


def ppmi_blocks(cat, blocks, k=24):
    """Replace the ingredient block with the IDF-weighted mean of PPMI-SVD
    ingredient vectors (dense, keyed by component index)."""
    iv = ppmi_ingredient_vectors(cat, k)
    out = []
    for f in blocks:
        acc = [0.0] * k
        for ing, w in f["ingredient"].items():
            v = linalg.unit(iv.get(ing, [0.0] * k))
            acc = [a + w * x for a, x in zip(acc, v)]
        g = dict(f)
        g["ingredient"] = {str(c): x for c, x in enumerate(acc)}
        out.append(g)
    return out


def spec_space(cat):
    """The current engine's similarity (Swift `Similarity.of`, standard
    weights): 0.4 attr cosine mapped to [0,1] + 0.25 cuisine Jaccard + 0.2
    same format + 0.15 protein Jaccard."""
    attrs = cat.enums["attributes"]
    feats = []
    for d in cat.dishes:
        c = [d["attr"].get(a["id"], a["min"]) - (a["min"] + a["max"]) / 2 for a in attrs]
        feats.append((c, linalg.norm(c), d["cuisines"], d["format"], d.get("proteins", [])))
    n = len(feats)
    s = [[0.0] * n for _ in range(n)]
    for i in range(n):
        for j in range(i, n):
            v = spec_similarity(feats[i], feats[j])
            s[i][j] = s[j][i] = v
    return Space("spec", s)


def _jac(a, b):
    if not a and not b:
        return 1.0
    sa, sb = set(a), set(b)
    return len(sa & sb) / len(sa | sb)


def spec_similarity(a, b):
    ca, na, cua, fa, pa = a
    cb, nb, cub, fb, pb = b
    if na > 0 and nb > 0:
        cos01 = (linalg.dot(ca, cb) / (na * nb) + 1) / 2
    elif na == 0 and nb == 0:
        cos01 = 1.0
    else:
        cos01 = 0.5
    s = 0.4 * cos01 + 0.25 * _jac(cua, cub) + 0.2 * (1.0 if fa == fb else 0.0) + 0.15 * _jac(pa, pb)
    return min(1.0, max(0.0, s))
