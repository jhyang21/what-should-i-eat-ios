"""The engine interface every engine-next prototype implements.

Version 1. Changes go through the harness owner; prototypes code against this
file only. Read README.md "Engine interface" first.

An engine module (any .py file) exposes one function:

    def make_engine(catalogue: Catalogue) -> Engine

The harness builds one engine per catalogue and calls `engine.start(context)`
once per session. A session is driven by the harness:

    step = session.step()                  # Ask | Recommendation | NoDishes
    while isinstance(step, Ask):
        step = session.answer(Answer(step.question.id, ("<option id>",)))
    session.feedback(HistoryEvent(...))    # impressions, accepted, rejected ...
    step = session.refine(Refinement("lighter"))   # Recommendation | NoImprovement
    blob = session.close()                 # optional per-user state, kept by the harness

Rules the harness enforces (a breach fails the run, it is not a score):
- Every dish an engine returns is in `context.allowed` (the fixed diet filter).
- Every question passes `bench.answerable.check_question`: known kind, a human
  label per option, match expressions in the shared grammar, limits on size.
- In instant mode the first step is a Recommendation (no questions).
- Same context and answers -> same steps (determinism). Use `context.seed`;
  never read the system clock or `random` without seeding it from the context.

Engines never see a simulated user's acceptable set, target, or parameters.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Mapping, Optional, Protocol, Union, runtime_checkable

INTERFACE_VERSION = 1

# --------------------------------------------------------------------- events

EVENT_TYPES = ("impression", "accepted", "rejected", "saved", "directions", "confirmedEaten")
"""Event types, as in docs/engine-spec.md section 6. `impression` = the dish
was on screen; `accepted` = an explicit "I'm having this" tap; `rejected` =
"not this" or a dismissal; `saved`, `directions`, `confirmedEaten` follow."""


@dataclass(frozen=True)
class HistoryEvent:
    dish_id: str
    type: str                  # one of EVENT_TYPES
    timestamp: float           # simulated seconds since the epoch (UTC)
    slot: Optional[str] = None  # meal slot at the time, e.g. "lunch"
    mode: str = "guided"       # "guided" | "instant"


# -------------------------------------------------------------------- context

@dataclass(frozen=True)
class Context:
    """Everything a session gets from the app. Nothing else is available."""
    now: float                 # simulated seconds since the epoch (UTC)
    local_minutes: int         # minutes after local midnight, 0..1439
    weekday: int               # 0 = Sunday ... 6 = Saturday (local)
    month: int                 # 1..12 (local)
    hemisphere: str            # "north" | "south"
    season: str                # "spring" | "summer" | "autumn" | "winter" (from month + hemisphere)
    presets: tuple             # active diet preset ids, e.g. ("vegan", "nut_free")
    allowed: frozenset         # dish ids that pass the fixed diet filter for `presets`
    history: tuple             # HistoryEvent, oldest first; this user's log only
    seed: int                  # 64-bit session seed
    mode: str = "guided"       # "guided" | "instant"
    previous_opener: Optional[str] = None  # first question id of this user's last session
    user_state: Optional[bytes] = None     # what this engine's last `close()` returned for this user
    temperature_c: Optional[float] = None  # always None in P0


# ------------------------------------------------------------------ questions

QUESTION_KINDS = ("pair", "ternary", "multi", "dish_pick", "rank", "free_choice")
"""Kinds the harness can time and the simulated users can answer.
- pair: two described options (role a, b) plus optional "either".
- ternary: role yes / no / not_sure.
- multi: 2-8 described options, optional "surprise" / "none".
- dish_pick: 2-4 dish pictures; each option is {"dishes": [one id]}; optional "either" / "none".
- rank: 3-5 options; the answer orders all of them (best first).
- free_choice: 2-12 described options in a scrolling list; pick one.
New kinds need a time cost in bench/costs.py (harness owner)."""

OPTION_ROLES = ("a", "b", "yes", "no", "choice", "either", "not_sure", "none", "surprise")
"""Roles with no match: either, not_sure, none, surprise (the user's way of
saying "no preference" / "none of these"). Every other role needs a match."""


@dataclass(frozen=True)
class Option:
    id: str
    label: str                       # what the person reads; must be non-empty
    role: str = "choice"
    match: Optional[Mapping] = None  # match expression, see README "Match grammar"


@dataclass(frozen=True)
class Question:
    id: str                    # stable per question; engines may mint new ids
    kind: str                  # one of QUESTION_KINDS
    prompt: str
    options: tuple             # Option, in display order
    axis: str = ""             # free text for traces; the harness does not read it


@dataclass(frozen=True)
class Answer:
    question_id: str
    option_ids: tuple          # one id; for `rank`, every option id best first


# ------------------------------------------------------------------- results

@dataclass(frozen=True)
class Pick:
    dish_id: str
    reason: str                # one line; templates only, no network, no language model
    wildcard: bool = False


@dataclass(frozen=True)
class Recommendation:
    primary: Pick
    alternatives: tuple        # up to 3 Picks; fewer costs any-success but is allowed
    notices: tuple = ()        # free text the app would show (diet notices); not scored


@dataclass(frozen=True)
class NoDishes:
    """The diet filter (or refinements) leave nothing to show."""
    message: str = ""


@dataclass(frozen=True)
class Ask:
    question: Question
    number: int                # 1 for the first question


@dataclass(frozen=True)
class NoImprovement:
    """A directional refinement found no dish strictly better on its axis."""
    closest_dish_id: Optional[str] = None


Step = Union[Ask, Recommendation, NoDishes]

REFINEMENTS = ("not_this", "more_like", "lighter", "cheaper", "less_spicy", "warmer")


@dataclass(frozen=True)
class Refinement:
    kind: str                       # one of REFINEMENTS
    dish_id: Optional[str] = None   # None = the current primary


# --------------------------------------------------------------- the protocol

@runtime_checkable
class Session(Protocol):
    def step(self) -> Step:
        """The current step. Calling it twice without an action returns the same step."""

    def answer(self, answer: Answer) -> Step:
        """Apply an answer to the question being asked; return the next step."""

    def recommend_now(self) -> Step:
        """Stop asking ("skip the rest") and return a Recommendation."""

    def refine(self, refinement: Refinement) -> Union[Recommendation, NoImprovement, NoDishes]:
        """Change the current pick. Only after a Recommendation was returned."""

    def feedback(self, event: HistoryEvent) -> None:
        """An in-session event (impression, accepted, rejected ...). The harness also
        appends it to the user's history for later sessions."""

    def close(self) -> Optional[bytes]:
        """End of session. Return an opaque per-user blob (at most 64 KiB) or None.
        It comes back as `context.user_state` at this user's next session."""


@runtime_checkable
class Engine(Protocol):
    name: str

    def start(self, context: Context) -> Session:
        ...


MAX_USER_STATE_BYTES = 64 * 1024  # what an app could keep per user without thought; owner: harness
