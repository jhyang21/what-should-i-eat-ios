"""The shared match grammar: questions.json's, plus one leaf for dish pictures.

    {"attr": "spice", "table": [0, .1, .5, .9, 1]}        table[value of the attribute]
    {"in": "<field>", "values": [...], "hit": 1, "miss": 0} any of the dish's field values in `values`
    {"mean": [e, ...]}  {"min": [e, ...]}  {"max": [e, ...]}
    {"not": e}                                             1 - e
    {"const": v}
    {"dishes": ["pho-bo", ...]}                            NEW: dish pictures shown in the option

Fields for "in": format, course, proteins, textures, cuisines, cuisineFamily, ingredients.

`evaluate(expr, view, families, dish_leaf)` reads a *view* of a dish: a dict
with keys attr, format, course, proteins, textures, cuisines, ingredients. An
engine passes the catalogue dish. A simulated user passes its own perceived
view, so the user's reading of an option need not equal the engine's.
`dish_leaf(ids)` scores the {"dishes": ...} leaf; for an engine evaluating a
catalogue dish it is usually 1.0 when that dish is among `ids`.
"""
from __future__ import annotations

IN_FIELDS = ("format", "course", "proteins", "textures", "cuisines", "cuisineFamily", "ingredients")


class MatchError(ValueError):
    pass


def _field_values(view, field, families):
    if field == "format":
        return [view.get("format")]
    if field == "course":
        return [view.get("course")]
    if field == "cuisineFamily":
        return [families.get(c) for c in view.get("cuisines", []) if c in families]
    if field in IN_FIELDS:
        return list(view.get(field, []))
    return []


def evaluate(expr, view, families, dish_leaf=None) -> float:
    if expr is None:
        return 1.0
    if "attr" in expr:
        table = expr["table"]
        v = int(view.get("attr", {}).get(expr["attr"], 0))
        return float(table[v]) if 0 <= v < len(table) else 0.0
    if "in" in expr:
        have = _field_values(view, expr["in"], families)
        vals = set(expr["values"])
        return float(expr.get("hit", 1)) if any(h in vals for h in have) else float(expr.get("miss", 0))
    if "mean" in expr:
        xs = expr["mean"]
        return sum(evaluate(x, view, families, dish_leaf) for x in xs) / len(xs) if xs else 0.0
    if "min" in expr:
        return min((evaluate(x, view, families, dish_leaf) for x in expr["min"]), default=0.0)
    if "max" in expr:
        return max((evaluate(x, view, families, dish_leaf) for x in expr["max"]), default=0.0)
    if "not" in expr:
        return 1.0 - evaluate(expr["not"], view, families, dish_leaf)
    if "const" in expr:
        return float(expr["const"])
    if "dishes" in expr:
        if dish_leaf is None:
            return 1.0 if view.get("id") in set(expr["dishes"]) else 0.0
        return float(dish_leaf(tuple(expr["dishes"])))
    raise MatchError(f"unknown match shape: {sorted(expr)}")


def walk(expr):
    """Yield every node of an expression, root first."""
    yield expr
    for k in ("mean", "min", "max"):
        if k in expr:
            for x in expr[k]:
                yield from walk(x)
    if "not" in expr:
        yield from walk(expr["not"])


def depth(expr) -> int:
    kids = []
    for k in ("mean", "min", "max"):
        kids += expr.get(k, [])
    if "not" in expr:
        kids.append(expr["not"])
    return 1 + max((depth(x) for x in kids), default=0)


def dish_view(d: dict) -> dict:
    """The fields a match expression reads, from a catalogue dish."""
    return {"id": d["id"], "attr": d["attr"], "format": d["format"], "course": d["course"],
            "proteins": d["proteins"], "textures": d["textures"], "cuisines": d["cuisines"],
            "ingredients": d["ingredients"]}
