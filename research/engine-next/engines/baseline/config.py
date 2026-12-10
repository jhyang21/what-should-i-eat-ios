"""Port of DishEngine/EngineConfig.swift and the slot table in Context.swift.

Every value below is the Swift default of the property with the same name
(camelCase there, snake_case here). Change nothing without changing the
Swift engine first: the parity check compares against it.
"""
from __future__ import annotations

from dataclasses import dataclass, field


@dataclass(frozen=True)
class SlotWindow:
    id: str
    start: int            # minutes after local midnight
    end: int              # end before start wraps past midnight
    weekend_only: bool = False


# Context.swift EngineConfig.defaultSlots (spec section 3).
DEFAULT_SLOTS = (
    SlotWindow("breakfast", 5 * 60, 10 * 60),
    SlotWindow("brunch", 10 * 60, 12 * 60, weekend_only=True),
    SlotWindow("lunch", 11 * 60, 14 * 60 + 30),
    SlotWindow("afternoon", 14 * 60 + 30, 17 * 60),
    SlotWindow("dinner", 17 * 60, 21 * 60 + 30),
    SlotWindow("late", 21 * 60 + 30, 5 * 60),
)

# Context.swift EngineConfig.defaultSeasonMonths (northern hemisphere).
DEFAULT_SEASON_MONTHS = {
    "spring": (3, 4, 5), "summer": (6, 7, 8), "autumn": (9, 10, 11), "winter": (12, 1, 2),
}

# EngineConfig.signals.
DEFAULT_SIGNALS = {
    "confirmedEaten": 1.0, "saved": 0.8, "directions": 0.7, "accepted": 0.5, "rejected": -0.6, "impression": 0.0,
}

# EngineConfig.personalGroupWeights: feature group (the key text before the
# first colon) -> weight of that group's mean θ̂ in personal(d).
DEFAULT_PERSONAL_GROUP_WEIGHTS = {"cuisine": 0.4, "format": 0.2, "protein": 0.15, "attr": 0.25}

# EngineConfig.refineAxes: refinement -> (attribute, lower is better).
# Keys are the harness names; Swift keys are the Refinement.Kind raw values.
DEFAULT_REFINE_AXES = {
    "lighter": ("rich", True), "cheaper": ("price", True), "less_spicy": ("spice", True), "warmer": ("temp", False),
}

# SimilarityWeights.standard (DishCatalogue/Similarity.swift).
SIM_ATTRIBUTES, SIM_CUISINE, SIM_FORMAT, SIM_PROTEIN = 0.4, 0.25, 0.2, 0.15

# ReasonText.english (EngineConfig.swift).
TEXT_AND = " and "
TEXT_ANSWERS_THEN_CONTEXT = ", and "
TEXT_SLOT = {
    "breakfast": "good for breakfast", "brunch": "made for brunch", "lunch": "right for lunch",
    "afternoon": "good for the afternoon", "dinner": "right for dinner", "late": "good for late night",
}
TEXT_SLOT_WITH_DAY = {
    "breakfast": "good for a {day} breakfast", "brunch": "made for a {day} brunch",
    "lunch": "right for a {day} lunch", "afternoon": "good for a {day} afternoon",
    "dinner": "right for a {day} dinner", "late": "good for a late {day} night",
}
TEXT_WEEKDAYS = ("Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday")
TEXT_FAVOURITE = "one of your favourites"
TEXT_NOT_IN_A_WHILE = "you haven't had it in a while"
TEXT_FALLBACK = "A good match for right now"
TEXT_CONTRAST = {
    "temp": ("Cooler", "Warmer"), "spice": ("Milder", "Spicier"), "rich": ("Lighter", "Richer"),
    "fresh": ("More cooked-down", "Fresher"), "familiar": ("More adventurous", "More familiar"),
    "speed": ("Slower, sit-down", "Quicker"), "comfort": ("Less heavy", "More comforting"),
    "price": ("Cheaper", "Pricier"),
}
TEXT_SAME_FEEL = "Same feel"
TEXT_REFINED = "{word} than {dish}"
TEXT_MORE_LIKE = "More like {dish}"


@dataclass(frozen=True)
class EngineConfig:
    # Answer model (spec section 2).
    epsilon: float | None = None      # overrides each question's reliability when set
    nu: float = 0.15
    beta: float = 0.5
    gamma: float = 0.5
    tau: float = 1.0
    # Prior (spec section 3).
    alpha: float = 0.5
    w_dow: float = 0.3
    w_weather: float = 0.5
    lambda_rep: float = 1.5
    lambda_shown: float = 0.5
    slot_floor: float = 0.05
    slot_blend_minutes: int = 45
    slots: tuple = DEFAULT_SLOTS
    season_months: dict = field(default_factory=lambda: dict(DEFAULT_SEASON_MONTHS))
    # Questions.
    seconds_pair: float = 2.0
    seconds_ternary: float = 2.5
    seconds_multi: float = 4.0
    tie_band: float = 0.05
    opener_repeat_factor: float = 0.7
    cuisine_groups: int = 4
    cuisine_min_mass: float = 0.03
    # Stop rule.
    min_questions: int = 2
    question_cap: int = 6
    stop_top_mass: float = 0.35
    stop_top_ratio: float = 1.5
    stop_diverse_mass: float = 0.70
    stop_min_score: float = 0.05
    # Alternatives and reasons.
    mmr_lambda: float = 0.7
    max_alt_similarity: float = 0.85
    alternatives: int = 3
    wildcard_days: float = 30.0
    wildcard_min_match: float = 0.5
    cite_min_match: float = 0.6
    cite_max: int = 2
    contrast_min_delta: int = 2
    # Refinement (spec section 5).
    not_this_penalty: float = 1.0
    refine_epsilon: float = 0.05
    refine_slope: float = 2.0
    refine_worse_factor: float = 0.1
    more_like_eta: float = 2.0
    more_like_max_similarity: float = 0.95
    refine_axes: dict = field(default_factory=lambda: dict(DEFAULT_REFINE_AXES))
    # Instant mode (spec section 4).
    instant_temperature: float = 0.7
    instant_top: int = 30
    instant_recent_dishes: int = 3
    instant_family_hours: float = 24.0
    # Learning (spec section 6).
    decay_days: float = 90.0
    signals: dict = field(default_factory=lambda: dict(DEFAULT_SIGNALS))
    n0: float = 3.0
    # impressionWeight: an impression's weight in the θ̂ denominators.
    impression_weight: float = 0.1
    # personalGroupWeights: weights of the per-group θ̂ means in personal(d).
    personal_group_weights: dict = field(default_factory=lambda: dict(DEFAULT_PERSONAL_GROUP_WEIGHTS))
    w_personal_features: float = 1.0
    w_personal_dish: float = 1.2
    personal_clip: float = 1.2
    reject_feature_weight: float = 0.3
    history_max: int = 1000
    history_days: float = 365.0
    favourite_eaten: int = 2
    while_days: float = 30.0
