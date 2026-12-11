"""Is a question something a person could answer on a phone screen?

Engines may invent questions, but every option must describe dishes in words
or pictures a person understands. Without limits an engine could ask "is your
dish one of these 200?" and bisect the catalogue, which no person can answer
and which a simulated user would answer perfectly. Each limit below closes
one such route. A breach fails the run.

Owner: harness. Removal condition for each number: a beta study of answer
consistency per option size (VALIDITY.md) replaces it.
"""
from __future__ import annotations

from .costs import NEUTRAL_ROLES
from .interface import OPTION_ROLES, QUESTION_KINDS
from .match import IN_FIELDS, depth, walk

MAX_DEPTH = 3            # "spicy and not soupy" reads fine; deeper nesting does not
MAX_LEAVES = 3           # three attributes per option is the most a label can say
MAX_IN_VALUES = 25       # the bank's largest list ("bread" names 25 ingredient ids under one word).
                         # A label can stand for many ids, so size alone cannot prove meaning:
                         # the runner also writes every question an engine shows into the result
                         # JSON for a human label review, and simulated users misread ingredient
                         # options (bench/users), which punishes splits no label can carry.
MAX_OPTION_DISHES = 4    # pictures per option a person can take in
MAX_QUESTION_DISHES = 8  # pictures per screen
OPTIONS_PER_KIND = {     # (min, max) described options, neutral roles not counted
    "pair": (2, 2), "ternary": (1, 1), "multi": (2, 8), "dish_pick": (2, 4),
    "rank": (3, 5), "free_choice": (2, 12),
}
MAX_LABEL = 60           # characters


class Unanswerable(ValueError):
    pass


def _leaves(expr):
    return [n for n in walk(expr) if not any(k in n for k in ("mean", "min", "max", "not"))]


def check_expr(expr, catalogue_ids=None, ingredient_ids=None):
    if not isinstance(expr, dict):
        raise Unanswerable("match must be an object")
    if depth(expr) > MAX_DEPTH:
        raise Unanswerable(f"match deeper than {MAX_DEPTH}")
    leaves = _leaves(expr)
    if len(leaves) > MAX_LEAVES:
        raise Unanswerable(f"match has {len(leaves)} leaves; at most {MAX_LEAVES}")
    for n in leaves:
        if "attr" in n:
            if not isinstance(n.get("table"), (list, tuple)) or not all(0 <= float(x) <= 1 for x in n["table"]):
                raise Unanswerable("attr table must be numbers in [0, 1]")
        elif "in" in n:
            if n["in"] not in IN_FIELDS:
                raise Unanswerable(f"unknown field {n['in']!r}")
            vals = n.get("values", [])
            if not 1 <= len(vals) <= MAX_IN_VALUES:
                raise Unanswerable(f"'in' lists {len(vals)} values; 1..{MAX_IN_VALUES}")
            if n["in"] == "ingredients" and ingredient_ids is not None:
                bad = [v for v in vals if v not in ingredient_ids]
                if bad:
                    raise Unanswerable(f"unknown ingredients {bad}")
        elif "dishes" in n:
            ids = n["dishes"]
            if not 1 <= len(ids) <= MAX_OPTION_DISHES:
                raise Unanswerable(f"an option shows {len(ids)} dishes; 1..{MAX_OPTION_DISHES}")
            if catalogue_ids is not None and any(i not in catalogue_ids for i in ids):
                raise Unanswerable("option shows a dish not in the catalogue")
        elif "const" in n:
            pass
        else:
            raise Unanswerable(f"unknown match node {sorted(n)}")


def question_dishes(q):
    out = set()
    for o in q.options:
        if o.match:
            for n in walk(o.match):
                out.update(n.get("dishes", []))
    return out


def check_question(q, catalogue_ids=None, ingredient_ids=None):
    if q.kind not in QUESTION_KINDS:
        raise Unanswerable(f"unknown kind {q.kind!r}")
    if not q.prompt or not q.options:
        raise Unanswerable("needs a prompt and options")
    ids = [o.id for o in q.options]
    if len(set(ids)) != len(ids):
        raise Unanswerable("option ids repeat")
    described = 0
    for o in q.options:
        if o.role not in OPTION_ROLES:
            raise Unanswerable(f"unknown role {o.role!r}")
        if not o.label or len(o.label) > MAX_LABEL:
            raise Unanswerable(f"option {o.id!r} needs a label of 1..{MAX_LABEL} characters")
        if o.role in NEUTRAL_ROLES:
            continue
        if o.role == "no":
            continue  # "no" reads as the opposite of "yes"; its match is not needed
        if o.match is None:
            raise Unanswerable(f"option {o.id!r} ({o.role}) needs a match")
        check_expr(o.match, catalogue_ids, ingredient_ids)
        described += 1
    lo, hi = OPTIONS_PER_KIND[q.kind]
    if not lo <= described <= hi:
        raise Unanswerable(f"{q.kind} needs {lo}..{hi} described options, has {described}")
    roles = [o.role for o in q.options]
    if q.kind == "ternary" and not ("yes" in roles and "no" in roles):
        raise Unanswerable("ternary needs yes and no")
    if q.kind == "pair" and not ("a" in roles and "b" in roles):
        raise Unanswerable("pair needs roles a and b")
    if q.kind == "rank" and any(r in NEUTRAL_ROLES for r in roles):
        raise Unanswerable("rank options must all be described")
    if q.kind == "dish_pick":
        for o in q.options:
            if o.role not in NEUTRAL_ROLES and (o.match is None or set(o.match) != {"dishes"}
                                                or len(o.match["dishes"]) != 1):
                raise Unanswerable("dish_pick options are single pictures: {'dishes': [id]}")
    if len(question_dishes(q)) > MAX_QUESTION_DISHES:
        raise Unanswerable(f"more than {MAX_QUESTION_DISHES} dish pictures on one screen")


def check_answer(q, answer):
    ids = [o.id for o in q.options]
    if answer.question_id != q.id:
        raise Unanswerable("answer is for another question")
    if q.kind == "rank":
        if sorted(answer.option_ids) != sorted(ids):
            raise Unanswerable("rank answer must order every option")
    elif len(answer.option_ids) != 1 or answer.option_ids[0] not in ids:
        raise Unanswerable("answer must name one option")
