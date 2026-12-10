"""Catalogue loading, match expressions, similarity and the context prior.

A plain-Python mirror of the Swift `DishCatalogue` pieces the engine uses
(spec sections 1-3). Standard library only. Dishes are sorted by id, as in
`CatalogueIndex`, so indices are stable for a given catalogue.
"""
from __future__ import annotations

import glob
import json
import math
import os
from dataclasses import dataclass, field

# Seconds per question kind: (fixed, per described option shown). A copy of the
# shared bench's bench/costs.py; tests/test_policy.py fails if they drift apart.
COSTS = {
    "pair": (2.0, 0.0), "ternary": (2.5, 0.0), "multi": (2.0, 0.5),
    "dish_pick": (1.0, 0.8), "rank": (1.0, 1.5), "free_choice": (2.0, 0.4),
}
NEUTRAL_ROLES = ("either", "not_sure", "none", "surprise")


def question_seconds(kind: str, roles: list) -> float:
    fixed, per = COSTS[kind]
    return fixed + per * sum(1 for r in roles if r not in NEUTRAL_ROLES)
# The shared bench's snapshot of Packages/WSIEKit/Catalogue (see data/SOURCE.json).
DEFAULT_ROOT = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
                            "data", "catalogue")
SIM_WEIGHTS = (0.4, 0.25, 0.2, 0.15)  # attributes, cuisine, format, protein


@dataclass
class Dish:
    id: str
    name: str
    cuisines: list
    course: str
    format: str
    slots: dict
    attr: dict
    textures: list
    proteins: list
    seasons: dict
    popularity: float
    availability: int
    ingredients: list
    claims: list
    family_of_cuisine: dict = field(repr=False, default_factory=dict)

    @property
    def family(self) -> str:
        """Spec: cuisine + format; the alternatives avoid the primary's family."""
        return (self.cuisines[0] if self.cuisines else "") + "/" + self.format

    def field_values(self, f: str) -> list:
        if f == "format":
            return [self.format]
        if f == "course":
            return [self.course]
        if f == "proteins":
            return self.proteins
        if f == "textures":
            return self.textures
        if f == "cuisines":
            return self.cuisines
        if f == "cuisineFamily":
            return [self.family_of_cuisine.get(c, "") for c in self.cuisines]
        if f == "ingredients":
            return self.ingredients
        raise KeyError(f)


def evaluate(expr: dict, d: Dish) -> float:
    """m(d) for a match expression (questions.README.md grammar)."""
    if "attr" in expr:
        return float(expr["table"][d.attr.get(expr["attr"], 0)])
    if "in" in expr:
        vals = d.field_values(expr["in"])
        want = expr["values"]
        return float(expr["hit"] if any(v in want for v in vals) else expr["miss"])
    if "mean" in expr:
        xs = [evaluate(e, d) for e in expr["mean"]]
        return sum(xs) / len(xs)
    if "min" in expr:
        return min(evaluate(e, d) for e in expr["min"])
    if "max" in expr:
        return max(evaluate(e, d) for e in expr["max"])
    if "not" in expr:
        return 1.0 - evaluate(expr["not"], d)
    if "const" in expr:
        return float(expr["const"])
    raise ValueError(f"unknown match expression {expr}")


@dataclass
class Option:
    id: str
    role: str
    label: str
    match: dict | None
    phrase: str | None


@dataclass
class Question:
    id: str
    kind: str
    axis: str
    stage: str
    prompt: str
    options: list
    reliability: float = 0.12
    dynamic: bool = False
    generated: bool = False
    groups: int = 4               # dynamic questions: most described options shown
    pick_by: str = "eig"          # dynamic questions: "eig" (spec) or "mass" (cheap, for long lists)

    @property
    def seconds(self) -> float:
        return question_seconds(self.kind, [o.role for o in self.options])


def question_from_json(x: dict, generated: bool = False) -> Question:
    return Question(
        id=x["id"], kind=x["kind"], axis=x["axis"], stage=x.get("stage", "mid"), prompt=x.get("prompt", ""),
        options=[Option(o["id"], o["role"], o.get("label", o["id"]), o.get("match"), o.get("reasonPhrase"))
                 for o in x["options"]],
        reliability=x.get("reliability", 0.12), dynamic=bool(x.get("dynamicOptions")), generated=generated)


class Catalogue:
    """Dishes, vocabulary and questions from a `Catalogue/` directory."""

    def __init__(self, root: str, dishes: list | None = None):
        self.root = root
        with open(os.path.join(root, "enums.json"), encoding="utf-8") as f:
            self.enums = json.load(f)
        self.family_of_cuisine = {c["id"]: c["family"] for c in self.enums["cuisines"]}
        self.cuisine_label = {c["id"]: c["label"] for c in self.enums["cuisines"]}
        self.attributes = self.enums["attributes"]
        if dishes is None:
            dishes = []
            for path in sorted(glob.glob(os.path.join(root, "dishes", "*.json"))):
                if os.path.basename(path).startswith("_"):
                    continue
                with open(path, encoding="utf-8") as f:
                    data = json.load(f)
                dishes.extend(data["dishes"] if isinstance(data, dict) else data)
        self.raw = dishes
        self.dishes = sorted((self._dish(x) for x in dishes), key=lambda d: d.id)
        self.index = {d.id: i for i, d in enumerate(self.dishes)}
        with open(os.path.join(root, "questions.json"), encoding="utf-8") as f:
            self.questions = [question_from_json(q) for q in json.load(f)["questions"]]
        self._features = [self._feat(d) for d in self.dishes]
        self._sim = None

    def _dish(self, x: dict) -> Dish:
        return Dish(
            id=x["id"], name=x["name"], cuisines=list(x["cuisines"]), course=x["course"], format=x["format"],
            slots=dict(x["slots"]), attr=dict(x["attr"]), textures=list(x.get("textures", [])),
            proteins=list(x.get("proteins", [])), seasons=dict(x.get("seasons") or {}),
            popularity=float(x.get("popularity", 0.5)), availability=int(x.get("availability", 3)),
            ingredients=list(x.get("ingredients", [])), claims=list(x.get("claims", [])),
            family_of_cuisine=self.family_of_cuisine)

    def __len__(self) -> int:
        return len(self.dishes)

    # --- similarity (Similarity.swift) ---------------------------------
    def _feat(self, d: Dish):
        v = []
        for a in self.attributes:
            mid = (a["min"] + a["max"]) / 2
            v.append(d.attr.get(a["id"], a["min"]) - mid)
        return v, math.sqrt(sum(x * x for x in v)), d.cuisines, d.format, d.proteins

    @staticmethod
    def _jaccard(a, b) -> float:
        if not a and not b:
            return 1.0
        inter = sum(1 for x in a if x in b)
        union = len(b) + sum(1 for x in a if x not in b)
        return inter / union

    def similarity(self, i: int, j: int) -> float:
        if self._sim is not None:
            return self._sim[i][j]
        return self._similarity(i, j)

    def _similarity(self, i: int, j: int) -> float:
        va, na, ca, fa, pa = self._features[i]
        vb, nb, cb, fb, pb = self._features[j]
        if na > 0 and nb > 0:
            cos01 = (sum(x * y for x, y in zip(va, vb)) / (na * nb) + 1) / 2
        elif na == 0 and nb == 0:
            cos01 = 1.0
        else:
            cos01 = 0.5
        wa, wc, wf, wp = SIM_WEIGHTS
        s = wa * cos01 + wc * self._jaccard(ca, cb) + wf * (1.0 if fa == fb else 0.0) + wp * self._jaccard(pa, pb)
        return min(1.0, max(0.0, s / (wa + wc + wf + wp)))

    def sim_matrix(self) -> list:
        if self._sim is None:
            n = len(self.dishes)
            m = [[0.0] * n for _ in range(n)]
            for i in range(n):
                m[i][i] = self._similarity(i, i)
                for j in range(i + 1, n):
                    m[i][j] = m[j][i] = self._similarity(i, j)
            self._sim = m
        return self._sim

    # --- diet filter --------------------------------------------------
    def allowed(self, presets: tuple = ()) -> list:
        """Dish indices that pass every preset, from the shared bench's fixed
        diet filter (bench/diet.py), so the quick sim and the harness agree."""
        if not presets:
            return list(range(len(self.dishes)))
        import sys
        bench_root = os.path.dirname(os.path.dirname(DEFAULT_ROOT))
        if bench_root not in sys.path:
            sys.path.insert(0, bench_root)
        from bench.catalogue import load_catalogue
        from bench.diet import allowed_ids
        ids = allowed_ids(load_catalogue(self.root, dishes=self.raw), tuple(presets))
        return [i for i, d in enumerate(self.dishes) if d.id in ids]


# --- context prior (Prior.swift, without history and weather) ----------
SLOTS = [("breakfast", 300, 600, False), ("brunch", 600, 720, True), ("lunch", 660, 870, False),
         ("afternoon", 870, 1020, False), ("dinner", 1020, 1290, False), ("late", 1290, 300, False)]
SEASON_MONTHS = {"spring": (3, 4, 5), "summer": (6, 7, 8), "autumn": (9, 10, 11), "winter": (12, 1, 2)}


def slot_weights(minute: int, weekend: bool, blend: int = 45) -> dict:
    b = float(blend)
    raw = {}
    for sid, start, end, wk in SLOTS:
        if wk and not weekend:
            raw[sid] = 0.0
            continue
        length = ((end - start) % 1440 + 1440) % 1440
        u = ((minute - start) % 1440 + 1440) % 1440
        if u < length:
            m = min(1.0, (u + b) / (2 * b), (length - u + b) / (2 * b))
        else:
            dd = min(u - length, 1440 - u)
            m = max(0.0, (b - dd) / (2 * b))
        raw[sid] = max(0.0, m)
    tot = sum(raw.values())
    if tot <= 0:
        return {k: 1 / len(raw) for k in raw}
    return {k: v / tot for k, v in raw.items()}


@dataclass(frozen=True)
class Context:
    minute: int          # local minute of day
    weekend: bool
    month: int
    south: bool = False

    @property
    def season(self) -> str:
        m = self.month if not self.south else (self.month + 5) % 12 + 1
        for s in sorted(SEASON_MONTHS):
            if m in SEASON_MONTHS[s]:
                return s
        return ""

    def dominant_slot(self) -> str:
        w = slot_weights(self.minute, self.weekend)
        return max(w, key=lambda k: (w[k], -[s[0] for s in SLOTS].index(k)))


def log_prior(cat: Catalogue, ctx: Context, alpha: float = 0.5, w_dow: float = 0.3,
              slot_floor: float = 0.05) -> list:
    """log π(d) for every dish (filter applied separately)."""
    sw = slot_weights(ctx.minute, ctx.weekend)
    season = ctx.season
    out = []
    for d in cat.dishes:
        fit = sum(w * d.slots.get(s, 0.0) for s, w in sw.items())
        x = math.log(max(d.popularity, 1e-3))
        x += alpha * math.log(max(d.availability, 1) / 5)
        x += math.log(max(fit, slot_floor))
        if ctx.weekend:
            x += w_dow * (0.5 * d.slots.get("brunch", 0.0) + 0.5 * (1.0 if d.attr.get("price", 0) >= 3 else 0.0))
        f = d.seasons.get(season)
        if f:
            x += math.log(f)
        out.append(x)
    return out


def normalise(logw: list, support: list) -> list:
    """Probabilities over all dishes; zero outside `support`."""
    p = [0.0] * len(logw)
    if not support:
        return p
    mx = max(logw[i] for i in support)
    tot = 0.0
    for i in support:
        v = math.exp(logw[i] - mx)
        p[i] = v
        tot += v
    for i in support:
        p[i] /= tot
    return p
