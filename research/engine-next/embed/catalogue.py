"""Load the dish catalogue.

Default: the shared bench's snapshot (`research/engine-next/data/catalogue`),
so the prototype and the harness read the same 419 dishes. A folder or a git
ref can be named instead (env `WSIE_CATALOGUE`). `from_bench` wraps a
catalogue the harness hands to `make_engine`.
"""
import json
import os
import subprocess

CATALOGUE_PATH = "Packages/WSIEKit/Catalogue"
DEFAULT_REF = "origin/catalogue-foundations"
BENCH_DIR = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "data", "catalogue")


def _repo_root():
    here = os.path.dirname(os.path.abspath(__file__))
    out = subprocess.run(["git", "rev-parse", "--show-toplevel"], cwd=here,
                         capture_output=True, text=True, check=True)
    return out.stdout.strip()


def _git_read(ref, path):
    out = subprocess.run(["git", "show", f"{ref}:{path}"], cwd=_repo_root(),
                         capture_output=True, check=True)
    return out.stdout.decode("utf-8")


def _git_list(ref, path):
    out = subprocess.run(["git", "ls-tree", "--name-only", f"{ref}:{path}"], cwd=_repo_root(),
                         capture_output=True, text=True, check=True)
    return sorted(x for x in out.stdout.split() if x)


class Catalogue:
    """Dishes sorted by id, plus the vocabulary files the spaces use."""

    def __init__(self, dishes, enums, ingredients):
        self.dishes = sorted(dishes, key=lambda d: d["id"])
        self.enums = enums
        self.ingredients = {i["id"]: i for i in ingredients}
        self.index = {d["id"]: k for k, d in enumerate(self.dishes)}
        self.cuisine_family = {c["id"]: c["family"] for c in enums["cuisines"]}
        self.cuisine_label = {c["id"]: c["label"] for c in enums["cuisines"]}

    def __len__(self):
        return len(self.dishes)


def from_bench(bench_catalogue):
    """The harness catalogue (bench.catalogue.Catalogue) as this module's type."""
    return Catalogue(bench_catalogue.dishes, bench_catalogue.enums, list(bench_catalogue.ingredients.values()))


def _dish_list(text):
    d = json.loads(text)
    return d if isinstance(d, list) else d.get("dishes", [])


def load(source=None):
    """`source` is a folder holding `enums.json` and `dishes/`, or a git ref.
    Default: env `WSIE_CATALOGUE`, else the `catalogue-foundations` branch."""
    source = source or os.environ.get("WSIE_CATALOGUE") or (BENCH_DIR if os.path.isdir(BENCH_DIR) else DEFAULT_REF)
    if os.path.isdir(source):
        def read(rel):
            with open(os.path.join(source, rel), encoding="utf-8") as f:
                return f.read()
        names = sorted(os.listdir(os.path.join(source, "dishes")))
    else:
        def read(rel):
            return _git_read(source, CATALOGUE_PATH + "/" + rel)
        names = _git_list(source, CATALOGUE_PATH + "/dishes")
    dishes = []
    for n in names:
        if n.endswith(".json") and not n.startswith("_"):
            dishes.extend(_dish_list(read("dishes/" + n)))
    enums = json.loads(read("enums.json"))
    ingredients = json.loads(read("ingredients.json"))["ingredients"]
    return Catalogue(dishes, enums, ingredients)


def allowed_by_claims(cat, presets):
    """Quick diet filter for prototyping only: a dish passes when it claims
    every chosen preset. `claims` is double entry and lint-checked against
    the derived status, so this matches the real filter on presets (it
    ignores custom entries and the adaptable opt-in). Final numbers use the
    shared harness's filter."""
    need = set(presets)
    return [k for k, d in enumerate(cat.dishes) if need <= set(d.get("claims", []))]
