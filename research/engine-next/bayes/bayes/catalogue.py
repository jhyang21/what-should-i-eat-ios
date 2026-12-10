"""Catalogue loading, match expressions and dish similarity.

A faithful Python reading of `DishCatalogue` (Similarity.swift, the match
grammar in `Catalogue/questions.README.md`). Standard library only.

The catalogue is read from a directory that holds the `Catalogue/` files
(default: the harness snapshot, `research/engine-next/data/catalogue`, so
prototype and harness numbers use the same dishes) or straight from a git
ref such as `origin/catalogue-foundations`.
"""
from __future__ import annotations

import json
import math
import os
import subprocess
from dataclasses import dataclass, field

CATALOGUE_PREFIX = "Packages/WSIEKit/Catalogue/"
HERE = os.path.dirname(os.path.abspath(__file__))
BENCH_ROOT = os.path.dirname(os.path.dirname(HERE))        # research/engine-next
DEFAULT_SOURCE = os.path.join(BENCH_ROOT, "data", "catalogue")


def _git(*args: str) -> bytes:
    return subprocess.run(["git", *args], check=True, capture_output=True).stdout


def read_catalogue_files(source: str | None = None) -> dict[str, object]:
    """Returns {relative name: parsed JSON} for the catalogue files.

    `source` is a directory holding `enums.json` etc., or a git ref. With no
    argument the env var WSIE_CATALOGUE (dir or ref) is used, else the
    harness snapshot.
    """
    source = source or os.environ.get("WSIE_CATALOGUE") or DEFAULT_SOURCE
    out: dict[str, object] = {}
    if os.path.isdir(source):
        for root, _, files in os.walk(source):
            if "tools" in root.replace(os.sep, "/").split("/"):
                continue
            for f in sorted(files):
                if f.endswith(".json"):
                    p = os.path.join(root, f)
                    rel = os.path.relpath(p, source).replace(os.sep, "/")
                    with open(p, encoding="utf-8") as fh:
                        out[rel] = json.load(fh)
        return out
    names = _git("ls-tree", "-r", "--full-tree", "--name-only", source, CATALOGUE_PREFIX).decode().split()
    for n in sorted(names):
        if n.endswith(".json"):
            out[n[len(CATALOGUE_PREFIX):]] = json.loads(_git("show", f"{source}:{n}").decode("utf-8"))
    return out


# --------------------------------------------------------------------------
# Match expressions (questions.README.md)


def evaluate(expr: dict, dish: "Dish", families: dict[str, str]) -> float:
    if "attr" in expr:
        return float(expr["table"][dish.attr.get(expr["attr"], 0)])
    if "in" in expr:
        f = expr["in"]
        vals = set(expr["values"])
        if f == "format":
            have = {dish.format}
        elif f == "course":
            have = {dish.course}
        elif f == "proteins":
            have = set(dish.proteins)
        elif f == "textures":
            have = set(dish.textures)
        elif f == "cuisines":
            have = set(dish.cuisines)
        elif f == "cuisineFamily":
            have = {families.get(c, "") for c in dish.cuisines}
        elif f == "ingredients":
            have = set(dish.ingredients)
        else:
            raise ValueError(f"unknown field {f}")
        return float(expr["hit"] if have & vals else expr["miss"])
    if "mean" in expr:
        xs = [evaluate(e, dish, families) for e in expr["mean"]]
        return sum(xs) / len(xs)
    if "min" in expr:
        return min(evaluate(e, dish, families) for e in expr["min"])
    if "max" in expr:
        return max(evaluate(e, dish, families) for e in expr["max"])
    if "not" in expr:
        return 1.0 - evaluate(expr["not"], dish, families)
    if "const" in expr:
        return float(expr["const"])
    raise ValueError(f"bad match expression {expr}")


# --------------------------------------------------------------------------
# Model


@dataclass
class Dish:
    id: str
    name: str
    cuisines: list[str]
    course: str
    format: str
    slots: dict[str, float]
    attr: dict[str, int]
    textures: list[str]
    proteins: list[str]
    seasons: dict[str, float]
    popularity: float
    availability: int
    ingredients: list[str]
    claims: list[str]
    raw: dict = field(repr=False, default_factory=dict)

    @staticmethod
    def from_json(d: dict) -> "Dish":
        return Dish(
            id=d["id"], name=d["name"], cuisines=list(d["cuisines"]), course=d["course"], format=d["format"],
            slots=dict(d.get("slots", {})), attr=dict(d["attr"]), textures=list(d.get("textures", [])),
            proteins=list(d.get("proteins", [])), seasons=dict(d.get("seasons") or {}),
            popularity=float(d.get("popularity", 0.5)), availability=int(d.get("availability", 3)),
            ingredients=list(d.get("ingredients", [])), claims=list(d.get("claims", [])), raw=d)

    def family_key(self, families: dict[str, str]) -> str:
        """Cuisine + format, the spec's dish "family"."""
        return (self.cuisines[0] if self.cuisines else "") + "/" + self.format


@dataclass
class Catalogue:
    dishes: list[Dish]               # sorted by id
    attributes: list[dict]           # enums.json order
    families: dict[str, str]         # cuisine -> cuisine family
    cuisine_labels: dict[str, str]
    questions: list[dict]
    enums: dict

    @property
    def n(self) -> int:
        return len(self.dishes)

    @staticmethod
    def load(source: str | None = None) -> "Catalogue":
        files = read_catalogue_files(source)
        return Catalogue.from_files(files)

    @staticmethod
    def from_files(files: dict[str, object]) -> "Catalogue":
        enums = files["enums.json"]
        dishes: list[Dish] = []
        for name in sorted(files):
            if name.startswith("dishes/") and not name.split("/")[-1].startswith("_"):
                doc = files[name]
                rows = doc if isinstance(doc, list) else doc.get("dishes", [])
                dishes.extend(Dish.from_json(r) for r in rows)
        dishes.sort(key=lambda d: d.id)
        fam = {c["id"]: c["family"] for c in enums["cuisines"]}
        labels = {c["id"]: c["label"] for c in enums["cuisines"]}
        qs = files["questions.json"]["questions"]
        return Catalogue(dishes, enums["attributes"], fam, labels, qs, enums)

    @staticmethod
    def from_dishes(dishes: list[Dish], like: "Catalogue") -> "Catalogue":
        """A catalogue with other dishes and the same vocabulary."""
        return Catalogue(sorted(dishes, key=lambda d: d.id), like.attributes, like.families,
                         like.cuisine_labels, like.questions, like.enums)


# --------------------------------------------------------------------------
# Similarity (Similarity.swift, weights .standard)

SIM_WEIGHTS = {"attributes": 0.4, "cuisine": 0.25, "format": 0.2, "protein": 0.15}


def _jaccard(a: list[str], b: list[str]) -> float:
    if not a and not b:
        return 1.0
    sa, sb = set(a), set(b)
    return len(sa & sb) / len(sa | sb)


def centred(d: Dish, attributes: list[dict]) -> list[float]:
    return [float(d.attr.get(a["id"], a["min"])) - (a["min"] + a["max"]) / 2 for a in attributes]


def similarity_matrix(cat: Catalogue, w: dict[str, float] = SIM_WEIGHTS) -> list[list[float]]:
    vs = [centred(d, cat.attributes) for d in cat.dishes]
    norms = [math.sqrt(sum(x * x for x in v)) for v in vs]
    total = sum(w.values())
    n = cat.n
    out = [[0.0] * n for _ in range(n)]
    for i in range(n):
        di, vi, ni = cat.dishes[i], vs[i], norms[i]
        for j in range(i, n):
            dj, vj, nj = cat.dishes[j], vs[j], norms[j]
            if ni > 0 and nj > 0:
                cos01 = (sum(a * b for a, b in zip(vi, vj)) / (ni * nj) + 1) / 2
            elif ni == 0 and nj == 0:
                cos01 = 1.0
            else:
                cos01 = 0.5
            s = (w["attributes"] * cos01 + w["cuisine"] * _jaccard(di.cuisines, dj.cuisines)
                 + w["format"] * (1.0 if di.format == dj.format else 0.0)
                 + w["protein"] * _jaccard(di.proteins, dj.proteins))
            s = min(1.0, max(0.0, s / total))
            out[i][j] = out[j][i] = s
    return out
