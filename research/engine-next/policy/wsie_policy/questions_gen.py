"""Candidate questions generated from the catalogue's own fields.

Every candidate uses the shared match grammar and stays inside the bench's
answerable limits (bench/answerable.py): one `in` leaf per option, at most
12 options for `free_choice`. Labels are plain words built from the
vocabulary (`enums.json`) and need a human review before any ship.

Families:
- `free_choice` over all 24 cuisines, showing the 12 with the most
  posterior mass (one screen, 6.8 s): the cuisine is the strongest single
  split because acceptable sets never cross cuisines.
- `multi` over cuisine families (8), the same shape as `pick_cuisine` but
  with the 5 options with the most mass.
- `ternary` per value of format, protein, texture, course and cuisine
  family, and per common ingredient, kept when the value covers 3-50% of
  dishes (a split that rarely moves mass is not worth a screen).
"""
from __future__ import annotations

import re
from collections import Counter

from .catalogue import Catalogue, Option, Question

FIELDS = ("format", "proteins", "textures", "course", "cuisineFamily")
MIN_SHARE, MAX_SHARE = 0.03, 0.50
TOP_INGREDIENTS = 40
NAMED_MIN = 2


def _yes_no(qid: str, axis: str, prompt: str, match: dict) -> Question:
    return Question(id=qid, kind="ternary", axis=axis, stage="mid", prompt=prompt,
                    options=[Option("yes", "yes", "Yes", match, None), Option("no", "no", "No", None, None),
                             Option("not_sure", "not_sure", "Not sure", None, None)],
                    generated=True)


def _label(v: str) -> str:
    return v.replace("_", " ")


def cuisine_free_choice(cat: Catalogue, shown: int = 12) -> Question:
    opts = [Option(c["id"], "choice", c["label"], {"in": "cuisines", "values": [c["id"]], "hit": 1, "miss": 0},
                   None) for c in cat.enums["cuisines"]]
    opts.append(Option("surprise", "surprise", "Anything", None, None))
    return Question(id="gen_cuisine_list", kind="free_choice", axis="cuisine", stage="specific",
                    prompt="Which cuisine sounds good?", options=opts, dynamic=True, generated=True,
                    groups=shown, pick_by="mass")


def family_multi(cat: Catalogue, shown: int = 5) -> Question:
    opts = [Option(f["id"], "choice", f["label"], {"in": "cuisineFamily", "values": [f["id"]], "hit": 1, "miss": 0},
                   None) for f in cat.enums["cuisineFamilies"]]
    opts.append(Option("surprise", "surprise", "Surprise me", None, None))
    return Question(id="gen_family5", kind="multi", axis="cuisine", stage="specific",
                    prompt="Which direction?", options=opts, dynamic=True, generated=True,
                    groups=shown, pick_by="mass")


def field_ternaries(cat: Catalogue) -> list:
    n = len(cat)
    out = []
    for f in FIELDS:
        count = Counter(v for d in cat.dishes for v in set(d.field_values(f)))
        for v, c in sorted(count.items()):
            if not v or not MIN_SHARE <= c / n <= MAX_SHARE:
                continue
            out.append(_yes_no(f"gen_{f}_{v}", f"{f}:{v}", f"In the mood for {_label(v)}?",
                               {"in": f, "values": [v], "hit": 1, "miss": 0}))
    # Ingredients people name: the ingredient's words appear in at least
    # NAMED_MIN dish names ("chicken", "shrimp", "cheese"), which drops
    # pantry items nobody orders by ("cornstarch", "black pepper").
    count = Counter(v for d in cat.dishes for v in set(d.ingredients))
    names = [d.name.lower() for d in cat.dishes]
    named = {v for v in count
             if sum(1 for nm in names if re.search(r"\b" + re.escape(_label(v)) + r"\b", nm)) >= NAMED_MIN}
    common = [v for v, c in count.most_common()
              if v in named and MIN_SHARE <= c / n <= MAX_SHARE][:TOP_INGREDIENTS]
    for v in sorted(common):
        out.append(_yes_no(f"gen_ingredients_{v}", f"ingredients:{v}", f"Something with {_label(v)}?",
                           {"in": "ingredients", "values": [v], "hit": 1, "miss": 0}))
    return out


def candidates(cat: Catalogue) -> list:
    return [cuisine_free_choice(cat), family_multi(cat)] + field_ternaries(cat)
