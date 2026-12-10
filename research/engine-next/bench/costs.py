"""Seconds a person spends on each question kind. Fixed by the harness owner;
engines cannot set or see a different value.

Owner: harness. Source: pair, ternary and multi (5 options) are the spec's
numbers (docs/engine-spec.md section 3). The other kinds are assumptions in
the same units: a fixed reading cost plus a cost per option, because choice
time grows with the number of choices (Hick-Hyman). The multi line is fitted
so the current engine's 4 cuisine groups give the spec's 4.0 s. Removal condition: replace every row with
medians of the beta's `question_shown -> question_answered` timings per kind
(VALIDITY.md, event list).
"""
from __future__ import annotations

# kind: (fixed seconds, seconds per option shown)
COSTS = {
    "pair": (2.0, 0.0),         # spec: 2.0 s, two pictures + "either"
    "ternary": (2.5, 0.0),      # spec: 2.5 s, a sentence + yes / no / not sure
    "multi": (2.0, 0.5),        # spec: 4.0 s at 4 groups + "surprise me" (neutral options not counted)
    "dish_pick": (1.0, 0.8),    # assumption: one look per dish picture; 2 dishes -> 2.6 s
    "rank": (1.0, 1.5),         # assumption: ordering costs a compare per item; 3 -> 5.5 s
    "free_choice": (2.0, 0.4),  # assumption: scrolling list, skim per item; 12 -> 6.8 s
}

REFINE_SECONDS = 1.5   # assumption: one chip tap after reading the result
RESULT_READ_SECONDS = 0.0  # not counted: every engine shows one result screen

NEUTRAL_ROLES = ("either", "not_sure", "none", "surprise")


def question_seconds(question) -> float:
    fixed, per = COSTS[question.kind]
    shown = sum(1 for o in question.options if o.role not in NEUTRAL_ROLES)
    return fixed + per * shown
