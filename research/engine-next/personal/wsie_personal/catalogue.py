"""The real catalogue, compiled once: dishes sorted by id, similarity matrix,
question likelihood tables. Mirrors `CatalogueIndex.swift` and
`CompiledQuestion` on `origin/engine`.

The catalogue lives on `origin/catalogue-foundations` under
`Packages/WSIEKit/Catalogue/`. `load(path)` takes that folder.
"""

from __future__ import annotations

import glob
import json
import math
import os

SIM_WEIGHTS = (0.4, 0.25, 0.2, 0.15)  # attributes, cuisine, format, protein
EITHER_NU = 0.15
BETA = 0.5
GAMMA = 0.5


def _match(expr, d, families):
    if expr is None:
        return None
    if "attr" in expr:
        v = d["attr"].get(expr["attr"], 0)
        t = expr["table"]
        return t[v] if 0 <= v < len(t) else 0.0
    if "in" in expr:
        f = expr["in"]
        if f == "format":
            have = [d["format"]]
        elif f == "course":
            have = [d["course"]]
        elif f == "proteins":
            have = d.get("proteins", [])
        elif f == "textures":
            have = d.get("textures", [])
        elif f == "cuisines":
            have = d["cuisines"]
        elif f == "cuisineFamily":
            have = [families[c] for c in d["cuisines"] if c in families]
        elif f == "ingredients":
            have = d.get("ingredients", [])
        else:
            have = []
        vals = expr["values"]
        return expr.get("hit", 1) if any(h in vals for h in have) else expr.get("miss", 0)
    if "mean" in expr:
        xs = [_match(x, d, families) for x in expr["mean"]]
        return sum(xs) / len(xs) if xs else 0.0
    if "min" in expr:
        return min(_match(x, d, families) for x in expr["min"])
    if "max" in expr:
        return max(_match(x, d, families) for x in expr["max"])
    if "not" in expr:
        return 1 - _match(expr["not"], d, families)
    if "const" in expr:
        return expr["const"]
    raise ValueError("unknown match shape: %r" % (expr,))


class Question:
    """One question with m(d) per option and P(option | d) per dish."""

    def __init__(self, q, index, dishes, families):
        self.q = q
        self.id = q["id"]
        self.index = index
        self.kind = q["kind"]
        self.axis = q["axis"]
        self.stage = q["stage"]
        self.dynamic = bool(q.get("dynamicOptions"))
        self.eps = q.get("reliability", 0.12)
        self.options = q["options"]
        self.roles = [o["role"] for o in self.options]
        self.seconds = {"pair": 2.0, "ternary": 2.5, "multi": 4.0}[self.kind]
        n = len(dishes)
        self.match = []
        for o in self.options:
            if o.get("match") is None:
                self.match.append(None)
            else:
                self.match.append([float(_match(o["match"], d, families)) for d in dishes])
        if not self.dynamic:
            self.lik, self.ent = self.rows(list(range(len(self.options))), n)
        else:
            # Dishes with the same match vector behave alike: work per signature.
            sig_id = {}
            self.sig_of = []
            sigs = []
            for d in range(n):
                key = tuple(1.0 if m is None else m[d] for m in self.match)
                if key not in sig_id:
                    sig_id[key] = len(sigs)
                    sigs.append(key)
                self.sig_of.append(sig_id[key])
            self.sigs = sigs

    def sig_unnormalized(self, k, s):
        """u(option k | signature s) for choice / surprise options."""
        return self.eps + self.sigs[s][k]

    def _m(self, role, d):
        for j, r in enumerate(self.roles):
            if r == role and self.match[j] is not None:
                return self.match[j][d]
        return 0.0

    def unnormalized(self, k, d):
        role = self.roles[k]
        eps = self.eps
        if role == "yes":
            return eps + (1 - 2 * eps) * self._m("yes", d)
        if role == "no":
            return eps + (1 - 2 * eps) * (1 - self._m("yes", d))
        if role == "not_sure":
            x = self._m("yes", d)
            return EITHER_NU * (1 + BETA * 4 * x * (1 - x))
        if role in ("a", "b"):
            return eps + self._m(role, d)
        if role == "either":
            return EITHER_NU + GAMMA * min(self._m("a", d), self._m("b", d))
        # choice, surprise
        m = self.match[k]
        return eps + (1.0 if m is None else m[d])

    def rows(self, option_ids, n):
        lik = [[0.0] * n for _ in option_ids]
        ent = [0.0] * n
        for d in range(n):
            u = [self.unnormalized(k, d) for k in option_ids]
            tot = sum(u)
            h = 0.0
            for j, x in enumerate(u):
                p = x / tot
                lik[j][d] = p
                if p > 0:
                    h -= p * math.log2(p)
            ent[d] = h
        return lik, ent


class Catalogue:
    def __init__(self, root):
        self.root = root
        with open(os.path.join(root, "enums.json"), encoding="utf-8") as fh:
            enums = json.load(fh)
        self.attributes = enums["attributes"]
        self.attr_ids = [a["id"] for a in self.attributes]
        self.families = {c["id"]: c["family"] for c in enums["cuisines"]}
        self.cuisine_label = {c["id"]: c["label"] for c in enums["cuisines"]}
        self.cuisine_ids = sorted(self.families)
        self.family_ids = sorted(set(self.families.values()))
        dishes = []
        for f in sorted(glob.glob(os.path.join(root, "dishes", "*.json"))):
            if os.path.basename(f).startswith("_"):
                continue
            with open(f, encoding="utf-8") as fh:
                data = json.load(fh)
            ds = data if isinstance(data, list) else data.get("dishes", [])
            dishes.extend(ds)
        dishes.sort(key=lambda d: d["id"])
        self.dishes = dishes
        self.n = len(dishes)
        self.index = {d["id"]: i for i, d in enumerate(dishes)}
        self.family_of = [(d["cuisines"][0] if d["cuisines"] else "") + "/" + d["format"] for d in dishes]
        self.cuisines_of = [list(d["cuisines"]) for d in dishes]
        self._centred()
        self.sim = self._similarity()
        with open(os.path.join(root, "questions.json"), encoding="utf-8") as fh:
            qs = json.load(fh)["questions"]
        self.questions = [Question(q, k, dishes, self.families) for k, q in enumerate(qs)]

    def attr(self, i, a):
        return self.dishes[i]["attr"].get(a, 0)

    def _centred(self):
        self.centred = []
        self.norm = []
        for d in self.dishes:
            v = []
            for a in self.attributes:
                mid = (a["min"] + a["max"]) / 2
                v.append(d["attr"].get(a["id"], a["min"]) - mid)
            self.centred.append(v)
            self.norm.append(math.sqrt(sum(x * x for x in v)))

    @staticmethod
    def _jaccard(a, b):
        if not a and not b:
            return 1.0
        inter = len([x for x in a if x in b])
        union = len(b) + len([x for x in a if x not in b])
        return inter / union

    def similarity(self, i, j):
        wa, wc, wf, wp = SIM_WEIGHTS
        a, b = self.dishes[i], self.dishes[j]
        if self.norm[i] > 0 and self.norm[j] > 0:
            dot = sum(x * y for x, y in zip(self.centred[i], self.centred[j]))
            cos01 = (dot / (self.norm[i] * self.norm[j]) + 1) / 2
        elif self.norm[i] == 0 and self.norm[j] == 0:
            cos01 = 1.0
        else:
            cos01 = 0.5
        s = (wa * cos01 + wc * self._jaccard(a["cuisines"], b["cuisines"])
             + wf * (1.0 if a["format"] == b["format"] else 0.0)
             + wp * self._jaccard(a.get("proteins", []), b.get("proteins", [])))
        return min(1.0, max(0.0, s / (wa + wc + wf + wp)))

    def _similarity(self):
        n = self.n
        m = [[0.0] * n for _ in range(n)]
        for i in range(n):
            m[i][i] = self.similarity(i, i)
            for j in range(i + 1, n):
                s = self.similarity(i, j)
                m[i][j] = s
                m[j][i] = s
        return m


_CACHE = {}


def default_root():
    """The catalogue folder: $WSIE_CATALOGUE, else the shared bench snapshot
    in research/engine-next/data/catalogue (source commit in SOURCE.json)."""
    env = os.environ.get("WSIE_CATALOGUE")
    if env:
        return env
    here = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    return os.path.join(here, "data", "catalogue")


def load(root=None) -> Catalogue:
    root = root or default_root()
    if root not in _CACHE:
        _CACHE[root] = Catalogue(root)
    return _CACHE[root]
