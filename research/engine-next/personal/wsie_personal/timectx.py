"""Local time, meal slots and seasons (spec section 3; `Prior.swift`).

Time in this package is local minutes since day 0 = Thursday 2026-01-01.
The simulator places each user in one zone, so local time is all the
engine needs; the time-zone code of the Swift engine is not ported.
"""

from __future__ import annotations

SLOTS = [  # id, start, end (minutes), weekend only
    ("breakfast", 5 * 60, 10 * 60, False),
    ("brunch", 10 * 60, 12 * 60, True),
    ("lunch", 11 * 60, 14 * 60 + 30, False),
    ("afternoon", 14 * 60 + 30, 17 * 60, False),
    ("dinner", 17 * 60, 21 * 60 + 30, False),
    ("late", 21 * 60 + 30, 5 * 60, False),
]
SLOT_IDS = [s[0] for s in SLOTS]
SEASON_MONTHS = {"spring": (3, 4, 5), "summer": (6, 7, 8), "autumn": (9, 10, 11), "winter": (12, 1, 2)}
MONTH_DAYS = (31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)
BLEND = 45


class LocalTime:
    __slots__ = ("abs_min", "day", "minute", "weekday", "month", "is_weekend")

    def __init__(self, abs_min: int):
        self.abs_min = abs_min
        self.day = abs_min // 1440
        self.minute = abs_min % 1440
        # 1 = Sunday ... 7 = Saturday; day 0 is a Thursday (5).
        self.weekday = (self.day + 4) % 7 + 1
        self.is_weekend = self.weekday in (1, 7)
        doy = self.day % 365
        m = 0
        while doy >= MONTH_DAYS[m]:
            doy -= MONTH_DAYS[m]
            m += 1
        self.month = m + 1


def slot_weights(t: LocalTime):
    b = float(BLEND)
    raw = []
    total = 0.0
    for sid, start, end, wk in SLOTS:
        if wk and not t.is_weekend:
            raw.append((sid, 0.0))
            continue
        ln = float(((end - start) % 1440 + 1440) % 1440)
        u = float(((t.minute - start) % 1440 + 1440) % 1440)
        if u < ln:
            m = min(1.0, (u + b) / (2 * b), (ln - u + b) / (2 * b))
        else:
            dd = min(u - ln, 1440 - u)
            m = max(0.0, (b - dd) / (2 * b))
        m = max(0.0, m)
        raw.append((sid, m))
        total += m
    if total <= 0:
        return [(s, 1.0 / len(raw)) for s, _ in raw]
    return [(s, w / total) for s, w in raw]


def dominant_slot(weights):
    best, bw = weights[0][0], -1.0
    for s, w in weights:
        if w > bw:
            best, bw = s, w
    return best


def season(month: int, south: bool = False):
    m = month if not south else (month + 5) % 12 + 1
    for s in sorted(SEASON_MONTHS):
        if m in SEASON_MONTHS[s]:
            return s
    return None
