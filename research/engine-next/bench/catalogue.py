"""Tolerant catalogue loader.

The catalogue is still gaining fields (`crossContact`, soon `sometimes`).
The loader keeps every field it finds, fills documented defaults for the ones
it needs, and never fails on an unknown field. Dishes are sorted by id.

Each call returns a fresh, independent copy: the harness gives one to the
engine and keeps another for the simulated users, so an engine that mutates
its copy changes nothing the users or the scorer read.
"""
from __future__ import annotations

import copy
import glob
import json
import os
from dataclasses import dataclass, field

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)                       # research/engine-next
DEFAULT_DIR = os.path.join(ROOT, "data", "catalogue")

ATTRS = ("temp", "spice", "rich", "fresh", "familiar", "speed", "comfort", "price")

# Defaults for fields a dish may lack. List fields default empty; a missing
# `seasons` entry means multiplier 1 (spec section 1).
LIST_DEFAULTS = ("aliases", "cuisines", "textures", "proteins", "ingredients", "mayContain",
                 "crossContact", "sometimes", "adaptable", "absentChecked", "claims")
DICT_DEFAULTS = ("slots", "attr", "seasons", "search", "review")


@dataclass
class Catalogue:
    dishes: list                    # dish dicts, sorted by id
    by_id: dict                     # id -> dish
    enums: dict
    questions: list                 # questions.json "questions"
    ingredients: dict               # id -> ingredient dict
    synonyms: list
    cuisine_family: dict            # cuisine id -> family id
    source: dict = field(default_factory=dict)  # SOURCE.json: branch, commit
    directory: str = ""

    @property
    def ids(self):
        return [d["id"] for d in self.dishes]


def _load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def normalize_dish(d: dict) -> dict:
    d = dict(d)
    for k in LIST_DEFAULTS:
        if not isinstance(d.get(k), list):
            d[k] = []
    for k in DICT_DEFAULTS:
        if not isinstance(d.get(k), dict):
            d[k] = {}
    attr = dict(d["attr"])
    for a in ATTRS:
        attr.setdefault(a, 1 if a == "price" else 0)
    d["attr"] = attr
    d.setdefault("popularity", 0.5)    # spec range 0..1; midpoint when absent
    d.setdefault("availability", 3)    # spec range 1..5; midpoint when absent
    d.setdefault("name", d.get("id", ""))
    d.setdefault("course", "main")
    d.setdefault("format", "plate")
    return d


def load_catalogue(directory: str = DEFAULT_DIR, dishes: list | None = None) -> Catalogue:
    """Load the snapshot in `directory`. `dishes` replaces the dish files
    (used by the synthetic scaling catalogues)."""
    enums = _load(os.path.join(directory, "enums.json"))
    questions = _load(os.path.join(directory, "questions.json")).get("questions", [])
    ingredients = {i["id"]: i for i in _load(os.path.join(directory, "ingredients.json")).get("ingredients", [])}
    syn_path = os.path.join(directory, "synonyms.json")
    synonyms = _load(syn_path).get("synonyms", []) if os.path.exists(syn_path) else []
    if dishes is None:
        dishes = []
        for path in sorted(glob.glob(os.path.join(directory, "dishes", "*.json"))):
            if os.path.basename(path).startswith("_"):
                continue
            doc = _load(path)
            dishes.extend(doc.get("dishes", []) if isinstance(doc, dict) else doc)
    dishes = sorted((normalize_dish(copy.deepcopy(d)) for d in dishes), key=lambda d: d["id"])
    by_id = {}
    for d in dishes:
        by_id.setdefault(d["id"], d)
    fam = {}
    for f in enums.get("cuisineFamilies", []):
        for c in f.get("cuisines", []):
            fam[c] = f["id"]
    for c in enums.get("cuisines", []):
        if "family" in c:
            fam.setdefault(c["id"], c["family"])
    src_path = os.path.join(os.path.dirname(directory.rstrip("/\\")), "SOURCE.json")
    source = _load(src_path) if os.path.exists(src_path) else {}
    return Catalogue(dishes=dishes, by_id=by_id, enums=enums, questions=questions,
                     ingredients=ingredients, synonyms=synonyms, cuisine_family=fam,
                     source=source, directory=directory)
