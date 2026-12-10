"""Session context and the context prior (engine spec section 3, "Prior").

A port of Prior.swift without learning: slot blend, weekday boost, season,
popularity and availability. History terms live in `history.py`.
"""
from __future__ import annotations

import math
from dataclasses import dataclass, field

from .catalogue import Catalogue, Dish

# (id, start minute, end minute, weekend only)
SLOTS = [
    ("breakfast", 5 * 60, 10 * 60, False),
    ("brunch", 10 * 60, 12 * 60, True),
    ("lunch", 11 * 60, 14 * 60 + 30, False),
    ("afternoon", 14 * 60 + 30, 17 * 60, False),
    ("dinner", 17 * 60, 21 * 60 + 30, False),
    ("late", 21 * 60 + 30, 5 * 60, False),
]
SEASON_MONTHS = {"autumn": [9, 10, 11], "spring": [3, 4, 5], "summer": [6, 7, 8], "winter": [12, 1, 2]}

ALPHA = 0.5
W_DOW = 0.3
SLOT_FLOOR = 0.05
BLEND = 45


@dataclass
class Context:
    """Local time facts plus diet presets. weekday: 1 = Sunday … 7 = Saturday."""
    minute: int
    weekday: int
    month: int
    hemisphere: str = "north"
    presets: tuple[str, ...] = ()
    history: list = field(default_factory=list)   # [(dish_id, kind, days_ago)]

    @property
    def weekend(self) -> bool:
        return self.weekday in (1, 7)


def slot_weights(ctx: Context) -> list[tuple[str, float]]:
    b = float(BLEND)
    raw = []
    total = 0.0
    for sid, start, end, wk in SLOTS:
        if wk and not ctx.weekend:
            raw.append((sid, 0.0))
            continue
        length = ((end - start) % 1440 + 1440) % 1440
        u = ((ctx.minute - start) % 1440 + 1440) % 1440
        if u < length:
            m = min(1.0, (u + b) / (2 * b), (length - u + b) / (2 * b))
        else:
            d = min(u - length, 1440 - u)
            m = max(0.0, (b - d) / (2 * b))
        m = max(0.0, m)
        raw.append((sid, m))
        total += m
    if total <= 0:
        return [(s, 1 / len(raw)) for s, _ in raw]
    return [(s, m / total) for s, m in raw]


def season(ctx: Context) -> str | None:
    m = ctx.month if ctx.hemisphere == "north" else (ctx.month + 5) % 12 + 1
    for s in sorted(SEASON_MONTHS):
        if m in SEASON_MONTHS[s]:
            return s
    return None


def slot_fit(d: Dish, sw: list[tuple[str, float]]) -> float:
    return sum(w * d.slots.get(s, 0.0) for s, w in sw)


def log_prior(cat: Catalogue, ctx: Context) -> list[float]:
    """log π(d) from context alone (no history, no filter)."""
    sw = slot_weights(ctx)
    sea = season(ctx)
    out = []
    for d in cat.dishes:
        x = math.log(max(d.popularity, 1e-3))
        x += ALPHA * math.log(max(d.availability, 1) / 5)
        x += math.log(max(slot_fit(d, sw), SLOT_FLOOR))
        if ctx.weekend:
            x += W_DOW * (0.5 * d.slots.get("brunch", 0.0) + 0.5 * (1.0 if d.attr.get("price", 0) >= 3 else 0.0))
        if sea is not None:
            f = d.seasons.get(sea)
            if f and f > 0:
                x += math.log(f)
        out.append(x)
    return out


def allowed(cat: Catalogue, presets: tuple[str, ...]) -> list[bool]:
    """Prototype diet filter: a dish passes a preset iff the preset is in its
    double-entry `claims`. The shared harness owns the real filter."""
    return [all(p in d.claims for p in presets) for d in cat.dishes]


def normalise_log(lw: list[float]) -> list[float]:
    mx = max(lw)
    if mx == -math.inf:
        return [0.0] * len(lw)
    w = [math.exp(x - mx) if x > -math.inf else 0.0 for x in lw]
    t = sum(w)
    return [x / t for x in w]
