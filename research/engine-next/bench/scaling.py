"""Synthetic catalogues of 1,000 and 2,500 dishes, for step time and memory only.

No quality result comes from them (PREREGISTRATION section 4). Each extra dish
is a copy of a real dish with a new id and name, the same ingredients (so the
diet filter treats it the same) and slightly moved attributes and popularity,
so an engine cannot collapse copies into one.
"""
import copy
import json

from .users import keyed

SIZES = (1000, 2500)
ATTR_MOVE = 0.3        # share of attributes moved one step per copy; enough to make copies differ
POP_JITTER = 0.2       # popularity moves by up to +-0.1; keeps the prior's shape


def synthetic_dishes(catalogue, size, seed=0):
    real = catalogue.dishes
    out = [copy.deepcopy(d) for d in real]
    n = 0
    while len(out) < size:
        src = real[n % len(real)]
        gen = n // len(real) + 1
        d = copy.deepcopy(src)
        d["id"] = f"{src['id']}-s{gen}"
        d["name"] = f"{src['name']} ({gen})"
        d["aliases"] = []
        for a in sorted(d["attr"]):
            r = keyed(seed, "scale", d["id"], a)
            if r < ATTR_MOVE:
                lo, hi = (1, 4) if a == "price" else (0, 4)
                d["attr"][a] = max(lo, min(hi, int(d["attr"][a]) + (1 if r < ATTR_MOVE / 2 else -1)))
        pop = float(d.get("popularity", 0.5))
        d["popularity"] = min(1.0, max(0.0, pop + (keyed(seed, "scale-pop", d["id"]) - 0.5) * POP_JITTER))
        out.append(d)
        n += 1
    return out


def write_dishes(path, dishes):
    with open(path, "w", encoding="utf-8") as f:
        json.dump({"dishes": dishes}, f, separators=(",", ":"))
