"""The catalogue compiled once per engine: a port of DishEngine/CatalogueIndex.swift,
DishCatalogue/Similarity.swift, MatchExpr.evaluate (DishCatalogue/Dish.swift),
Planner.swift and the parts of Prior.swift and Learning.swift that depend on
the catalogue only.

Bit-for-bit rule: every float expression keeps the Swift operation order.
Sums are plain loops in the Swift loop order; never use sum(), fsum() or
numpy here.
"""
from __future__ import annotations

import math

from engines.baseline import dmath
from engines.baseline.config import (SIM_ATTRIBUTES, SIM_CUISINE, SIM_FORMAT, SIM_PROTEIN,
                                     EngineConfig)

NEG_INF = float("-inf")


# ------------------------------------------------------------------ matches

def evaluate(m, d: dict, families: dict) -> float:
    """MatchExpr.evaluate (DishCatalogue/Dish.swift), key order as its decoder."""
    if "attr" in m and m["attr"] is not None:
        v = d["attr"].get(m["attr"], 0)
        table = m["table"]
        return float(table[v]) if 0 <= v < len(table) else 0.0
    if "in" in m and m["in"] is not None:
        f = m["in"]
        if f == "format":
            have = [d["format"]]
        elif f == "course":
            have = [d["course"]]
        elif f == "proteins":
            have = d["proteins"]
        elif f == "textures":
            have = d["textures"]
        elif f == "cuisines":
            have = d["cuisines"]
        elif f == "cuisineFamily":
            have = [families[c] for c in d["cuisines"] if c in families]
        elif f == "ingredients":
            have = d["ingredients"]
        else:
            have = []
        values = m["values"]
        return float(m["hit"]) if any(h in values for h in have) else float(m["miss"])
    if "mean" in m and m["mean"] is not None:
        xs = m["mean"]
        if not xs:
            return 0.0
        s = 0.0
        for x in xs:
            s += evaluate(x, d, families)
        return s / len(xs)
    if "min" in m and m["min"] is not None:
        vals = [evaluate(x, d, families) for x in m["min"]]
        return min(vals) if vals else 0.0
    if "max" in m and m["max"] is not None:
        vals = [evaluate(x, d, families) for x in m["max"]]
        return max(vals) if vals else 0.0
    if "not" in m and m["not"] is not None:
        return 1 - evaluate(m["not"], d, families)
    if "const" in m and m["const"] is not None:
        return float(m["const"])
    raise ValueError("unknown match shape")


# --------------------------------------------------------------- similarity

class Features:
    """SimilarityFeatures (DishCatalogue/Similarity.swift)."""
    __slots__ = ("centred", "norm", "cuisines", "format", "proteins")

    def __init__(self, d: dict, attributes):
        v = []
        n = 0.0
        for aid, amin, amax in attributes:
            mid = float(amin + amax) / 2
            x = float(d["attr"].get(aid, amin)) - mid
            v.append(x)
            n += x * x
        self.centred = v
        self.norm = math.sqrt(n)   # correctly rounded, as Swift squareRoot()
        self.cuisines = list(d["cuisines"])
        self.format = d["format"]
        self.proteins = list(d["proteins"])


def jaccard(a, b) -> float:
    if not a and not b:
        return 1.0
    inter = 0
    union = len(b)
    for x in a:
        if x in b:
            inter += 1
        else:
            union += 1
    return float(inter) / float(union)


_SIM_TOTAL = SIM_ATTRIBUTES + SIM_CUISINE + SIM_FORMAT + SIM_PROTEIN


def similarity(a: Features, b: Features) -> float:
    """Similarity.of with SimilarityWeights.standard."""
    cos01 = 0.5
    if a.norm > 0 and b.norm > 0:
        dot = 0.0
        for x, y in zip(a.centred, b.centred):
            dot += x * y
        cos01 = (dot / (a.norm * b.norm) + 1) / 2
    elif a.norm == 0 and b.norm == 0:
        cos01 = 1.0
    s = (SIM_ATTRIBUTES * cos01
         + SIM_CUISINE * jaccard(a.cuisines, b.cuisines)
         + SIM_FORMAT * (1.0 if a.format == b.format else 0.0)
         + SIM_PROTEIN * jaccard(a.proteins, b.proteins))
    return min(1.0, max(0.0, s / _SIM_TOTAL))


# ---------------------------------------------------------------- questions

def unnormalized(role, k, roles, match, d, eps, c: EngineConfig) -> float:
    """CompiledQuestion.unnormalized: u(a | d), spec section 2."""
    def m(r):
        try:
            j = roles.index(r)
        except ValueError:
            return 0.0
        if not match[j]:
            return 0.0
        return match[j][d]

    if role == "yes":
        return eps + (1 - 2 * eps) * m("yes")
    if role == "no":
        return eps + (1 - 2 * eps) * (1 - m("yes"))
    if role == "not_sure":
        x = m("yes")
        return c.nu * (1 + c.beta * 4 * x * (1 - x))
    if role in ("a", "b"):
        return eps + m(role)
    if role == "either":
        return c.nu + c.gamma * min(m("a"), m("b"))
    if role in ("choice", "surprise"):
        return eps + (1.0 if not match[k] else match[k][d])
    raise ValueError(f"unknown option role {role!r}")


class CompiledQuestion:
    def __init__(self, q: dict, index: int, dishes: list, families: dict, c: EngineConfig):
        self.q = q
        self.index = index
        self.id = q["id"]
        self.kind = q["kind"]
        self.axis = q.get("axis", "")
        self.stage = q.get("stage")
        self.options = q["options"]
        self.dynamic = bool(q.get("dynamicOptions", False))
        # Question.reliability defaults to 0.12 when absent (DishCatalogue/Vocabulary.swift).
        self.epsilon = c.epsilon if c.epsilon is not None else float(q.get("reliability", 0.12))
        self.match = [([evaluate(o["match"], d, families) for d in dishes] if o.get("match") is not None else [])
                      for o in self.options]
        self.roles = [o["role"] for o in self.options]
        self.seconds = {"pair": c.seconds_pair, "ternary": c.seconds_ternary, "multi": c.seconds_multi}[self.kind]
        n = len(dishes)
        if self.dynamic:
            self.likelihood = []
            self.answer_entropy = []
            sig_id = {}
            of = []
            sigs = []
            for d in range(n):
                key = tuple(1.0 if not mo else mo[d] for mo in self.match)
                s = sig_id.get(key)
                if s is None:
                    s = len(sigs)
                    sig_id[key] = s
                    sigs.append(key)
                of.append(s)
            self.signature_of = of
            self.signature_match = [[sig[o] for sig in sigs] for o in range(len(self.options))]
            return
        self.signature_of = []
        self.signature_match = []
        nopt = len(self.options)
        lik = [[0.0] * n for _ in range(nopt)]
        ent = [0.0] * n
        u = [0.0] * nopt
        for d in range(n):
            for k, role in enumerate(self.roles):
                u[k] = unnormalized(role, k, self.roles, self.match, d, self.epsilon, c)
            total = 0.0
            for x in u:
                total += x
            h = 0.0
            for k in range(nopt):
                pk = u[k] / total
                lik[k][d] = pk
                if pk > 0:
                    h -= pk * dmath.log2(pk)
            ent[d] = h
        self.likelihood = lik
        self.answer_entropy = ent

    @property
    def signature_count(self) -> int:
        return len(self.signature_match[0]) if self.signature_match else 0


# ---------------------------------------------------------------- posterior

class Posterior:
    """Planner.swift Posterior: candidate indices and probabilities."""
    __slots__ = ("indices", "p")

    def __init__(self, indices, p):
        self.indices = indices
        self.p = p

    @classmethod
    def from_logw(cls, logw, candidates):
        mx = NEG_INF
        for i in candidates:
            if logw[i] > mx:
                mx = logw[i]
        finite = mx != NEG_INF and mx != float("inf") and mx == mx
        w = []
        total = 0.0
        for i in candidates:
            x = dmath.exp(logw[i] - mx) if finite else 1.0
            w.append(x)
            total += x
        p = [x / total for x in w] if total > 0 else w
        return cls(list(candidates), p)

    def is_empty(self):
        return not self.indices

    def ranked(self):
        """Positions by probability, highest first; ties by catalogue order."""
        p, idx = self.p, self.indices
        return sorted(range(len(p)), key=lambda k: (-p[k], idx[k]))

    def position(self, i):
        return self.indices.index(i)


class QuestionPlan:
    __slots__ = ("question", "options", "likelihood", "eig", "score")

    def __init__(self, question, options, likelihood, eig, score):
        self.question = question
        self.options = options
        self.likelihood = likelihood
        self.eig = eig
        self.score = score


def eig(post: Posterior, likelihood, answer_entropy) -> float:
    """Planner.eig: H(A) - sum_d p_d H(A | d), in bits."""
    h_ad = 0.0
    for k, i in enumerate(post.indices):
        h_ad += post.p[k] * answer_entropy[i]
    h_a = 0.0
    for row in likelihood:
        pa = 0.0
        for k, i in enumerate(post.indices):
            pa += post.p[k] * row[i]
        if pa > 0:
            h_a -= pa * dmath.log2(pa)
    return max(0.0, h_a - h_ad)


# ------------------------------------------------------------------- index

class CatalogueIndex:
    def __init__(self, catalogue, c: EngineConfig):
        self.config = c
        enums = catalogue.enums
        self.attributes = [(a["id"], int(a["min"]), int(a["max"])) for a in enums["attributes"]]
        # Vocabulary.cuisineFamilyMap (DishCatalogue/Coverage.swift): from cuisines[].family only.
        self.families = {}
        self.cuisine_label = {}
        for cu in enums.get("cuisines", []):
            if "family" in cu:
                self.families[cu["id"]] = cu["family"]
            self.cuisine_label[cu["id"]] = cu.get("label", cu["id"])
        ds = sorted(catalogue.dishes, key=lambda d: d["id"])
        self.dishes = ds
        self.ids = [d["id"] for d in ds]
        self.index_by_id = {}
        for i, d in enumerate(ds):
            self.index_by_id.setdefault(d["id"], i)
        self.family = [(d["cuisines"][0] if d["cuisines"] else "") + "/" + d["format"] for d in ds]
        self.first_cuisine = [d["cuisines"][0] if d["cuisines"] else None for d in ds]
        self.features = [Features(d, self.attributes) for d in ds]
        self.feature_keys = [self._feature_keys(d) for d in ds]
        self.questions = []
        self.question_by_id = {}
        for q in catalogue.questions:
            if q["id"] in self.question_by_id:
                continue
            self.question_by_id[q["id"]] = len(self.questions)
            self.questions.append(CompiledQuestion(q, len(self.questions), ds, self.families, c))
        self._sim_rows = {}

    def _feature_keys(self, d):
        """CatalogueIndex.featureKeys (Learning.swift)."""
        keys = ["cuisine:" + x for x in d["cuisines"]]
        keys.append("format:" + d["format"])
        keys += ["protein:" + x for x in d["proteins"]]
        for aid, amin, amax in self.attributes:
            v = d["attr"].get(aid, amin)
            bucket = "low" if v <= amin + 1 else ("high" if v >= amax - 1 else "mid")
            keys.append(f"attr:{aid}:{bucket}")
        return keys

    def attr(self, i, aid) -> int:
        return self.dishes[i]["attr"].get(aid, 0)

    def sim_row(self, b):
        """similarity(a, b) for every a. Similarity.of is symmetric bit for
        bit (commutative products, the same sum order, Jaccard by counts), so
        one row per dish serves both argument orders."""
        row = self._sim_rows.get(b)
        if row is None:
            fb = self.features[b]
            row = [similarity(fa, fb) for fa in self.features]
            self._sim_rows[b] = row
        return row

    def similarity(self, a, b) -> float:
        return self.sim_row(b)[a]

    # ------------------------------------------------------------ planner

    def subset_likelihood(self, q: CompiledQuestion, options):
        c = self.config
        n = q.signature_count
        rows = [[0.0] * n for _ in options]
        ent = [0.0] * n
        u = [0.0] * len(options)
        for s in range(n):
            total = 0.0
            for k, o in enumerate(options):
                u[k] = unnormalized(q.roles[o], o, q.roles, q.signature_match, s, q.epsilon, c)
                total += u[k]
            h = 0.0
            for k in range(len(options)):
                x = u[k] / total
                rows[k][s] = x
                if x > 0:
                    h -= x * dmath.log2(x)
            ent[s] = h
        return rows, ent

    def dynamic_plan(self, q: CompiledQuestion, post: Posterior):
        """Planner.dynamicPlan: greedy choice of up to `cuisineGroups` options."""
        c = self.config
        opts = q.options
        constant = [o for o in range(len(opts)) if opts[o]["role"] == "surprise"]
        n = q.signature_count
        sig_mass = [0.0] * n
        for k, i in enumerate(post.indices):
            sig_mass[q.signature_of[i]] += post.p[k]
        sig_post = Posterior(list(range(n)), sig_mass)
        pool = []
        for o in range(len(opts)):
            if opts[o]["role"] == "choice" and q.match[o]:
                mass = 0.0
                for s in range(n):
                    mass += sig_mass[s] * q.signature_match[o][s]
                if mass >= c.cuisine_min_mass:
                    pool.append(o)
        if len(pool) < 2:
            return None
        chosen = []
        best_eig = 0.0
        while len(chosen) < c.cuisine_groups and pool:
            pick = None
            for o in pool:
                subset = sorted(chosen + [o]) + constant
                rows, ent = self.subset_likelihood(q, subset)
                g = eig(sig_post, rows, ent)
                # Planner.dynamicPlan: a later option must beat the best by 1e-12.
                if pick is None or g > pick[1] + 1e-12:
                    pick = (o, g)
            if pick is None:
                break
            chosen.append(pick[0])
            pool = [o for o in pool if o != pick[0]]
            best_eig = pick[1]
        if len(chosen) < 2:
            return None
        shown = sorted(chosen) + constant
        rows, _ = self.subset_likelihood(q, shown)
        per_dish = [[row[s] for s in q.signature_of] for row in rows]
        return QuestionPlan(q.index, shown, per_dish, best_eig, best_eig / q.seconds)

    def static_plan(self, q: CompiledQuestion, post: Posterior):
        g = eig(post, q.likelihood, q.answer_entropy)
        return QuestionPlan(q.index, list(range(len(q.options))), q.likelihood, g, g / q.seconds)

    def candidates(self, asked, spent_axes, post, previous_opener):
        """Planner.candidates: every question the pacing rules allow, scored."""
        c = self.config
        first = not asked
        last_kinds = [self.questions[a.question].kind for a in asked[-2:]]
        blocked_kind = last_kinds[0] if len(last_kinds) == 2 and last_kinds[0] == last_kinds[1] else None
        out = []
        for q in self.questions:
            if q.axis in spent_axes:
                continue
            if first and not (q.kind == "pair" and q.stage == "broad"):
                continue
            if q.kind == blocked_kind:
                continue
            plan = self.dynamic_plan(q, post) if q.dynamic else self.static_plan(q, post)
            if plan is None:
                continue
            if first and q.id == previous_opener:
                plan = QuestionPlan(plan.question, plan.options, plan.likelihood, plan.eig,
                                    plan.score * c.opener_repeat_factor)
            out.append(plan)
        return out
