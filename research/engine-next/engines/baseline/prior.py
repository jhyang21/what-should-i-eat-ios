"""Port of DishEngine/Prior.swift (HistorySummary, PriorModel) and
DishEngine/Learning.swift (TasteModel). Operation order is the Swift order.
"""
from __future__ import annotations

from engines.baseline import dmath
from engines.baseline.config import EngineConfig

# HistoryEvent.isTaken (Context.swift): the user went for the dish.
TAKEN = ("confirmedEaten", "accepted", "directions")
SECONDS_PER_DAY = 86_400.0
SECONDS_PER_HOUR = 3600.0
MINUTES_PER_DAY = 1440
# PriorModel.repetition: a favourite's repetition penalty is cut by 60%.
FAVOURITE_SOFTEN = 0.6
# PriorModel.repetition: exp(-days / 10) for meals, exp(-hours / 12) for shown.
REP_DAYS = 10
SHOWN_HOURS = 12
# PriorModel.repetition: the family term is half the dish term.
FAMILY_SHARE = 0.5
# PriorModel.dow: the brunch and price-3 weekend boosts, half each.
DOW_HALF = 0.5
DOW_PRICE = 3
# PriorModel.weather: neutral temperature 15 C, scale 15; temp attr default 2 of 4.
WEATHER_NEUTRAL_C = 15
WEATHER_TEMP_DEFAULT = 2
WEATHER_TEMP_MAX = 4
# PriorModel init: popularity floor and availability scale.
POPULARITY_FLOOR = 1e-3
AVAILABILITY_SCALE = 5


class HistorySummary:
    def __init__(self, history, now: float, core, c: EngineConfig):
        self.now = now
        kept = []
        for k, e in enumerate(history):
            i = core.index_by_id.get(e.dish_id)
            if i is None:
                continue
            age = now - e.timestamp
            if not (age >= 0 and age <= c.history_days * SECONDS_PER_DAY):
                continue
            kept.append((e, i, k))
        kept.sort(key=lambda x: (x[0].timestamp, x[2]))
        if len(kept) > c.history_max:
            kept = kept[len(kept) - c.history_max:]
        self.events = [(e, i) for e, i, _ in kept]

        last_taken = {}
        fam_takes = {}
        unacted = {}
        acted = set()
        eaten = {}
        rejected = set()
        cuisine_days = {}
        shown = []
        for e, i in reversed(self.events):
            seconds = now - e.timestamp
            days = seconds / SECONDS_PER_DAY
            if e.type in TAKEN:
                if i not in last_taken:
                    last_taken[i] = days
                    fam_takes.setdefault(core.family[i], []).append((i, days))
                for cu in core.dishes[i]["cuisines"]:
                    if cu not in cuisine_days:
                        cuisine_days[cu] = days
            if e.type == "confirmedEaten":
                eaten[i] = eaten.get(i, 0) + 1
            if e.type == "rejected":
                rejected.add(i)
            if e.type != "impression":
                acted.add(i)
            else:
                shown.append((i, seconds / SECONDS_PER_HOUR))
                if i not in acted and i not in unacted:
                    unacted[i] = seconds / SECONDS_PER_HOUR
        self.last_taken_days = last_taken
        self.family_takes = fam_takes
        self.unacted_shown_hours = unacted
        self.eaten_count = eaten
        self.rejected = rejected
        self.cuisine_taken_days = cuisine_days
        self.shown = shown

    def is_favourite(self, i, c: EngineConfig) -> bool:
        return self.eaten_count.get(i, 0) >= c.favourite_eaten and i not in self.rejected

    def age_days(self, e) -> float:
        return (self.now - e.timestamp) / SECONDS_PER_DAY


def feature_group(key: str) -> str:
    """CatalogueIndex.featureGroup (Learning.swift): the text before the first colon."""
    return key.split(":", 1)[0]


def taste_personal(h: HistorySummary, core, c: EngineConfig):
    """TasteModel.personalByDish (Learning.swift)."""
    f_num, f_den, d_num, d_den = {}, {}, {}, {}
    for e, i in h.events:
        r = c.signals.get(e.type, 0.0)
        decay = dmath.exp(-h.age_days(e) / c.decay_days)
        count = c.impression_weight if e.type == "impression" else 1.0
        fw = c.reject_feature_weight if e.type == "rejected" else 1.0
        for f in core.feature_keys[i]:
            f_num[f] = f_num.get(f, 0.0) + r * fw * decay
            f_den[f] = f_den.get(f, 0.0) + fw * count * decay
        d_num[i] = d_num.get(i, 0.0) + r * decay
        d_den[i] = d_den.get(i, 0.0) + count * decay
    theta = {k: f_num[k] / (c.n0 + f_den[k]) for k in sorted(f_num)}
    theta_d = {k: d_num[k] / (c.n0 + d_den[k]) for k in sorted(d_num)}
    n = len(core.dishes)
    if not h.events:
        return [0.0] * n, theta, theta_d
    groups = sorted(c.personal_group_weights.items())
    out = []
    for i in range(n):
        # Mean θ̂ within each feature group, then the weighted mean of the
        # group means over the groups the dish has.
        sums, counts = {}, {}
        for k in core.feature_keys[i]:
            g = feature_group(k)
            sums[g] = sums.get(g, 0.0) + theta.get(k, 0.0)
            counts[g] = counts.get(g, 0.0) + 1
        num = 0.0
        den = 0.0
        for g, w in groups:
            if g not in counts:
                continue
            num += w * sums[g] / counts[g]
            den += w
        mean_f = num / den if den > 0 else 0.0
        x = c.w_personal_features * mean_f + c.w_personal_dish * theta_d.get(i, 0.0)
        out.append(min(c.personal_clip, max(-c.personal_clip, x)))
    return out, theta, theta_d


def slot_weights(minute: int, weekend: bool, slots, blend: int):
    """PriorModel.slotWeights: trapezoid membership, blended, normalized."""
    b = float(max(blend, 1))
    raw = []
    total = 0.0
    for w in slots:
        if w.weekend_only and not weekend:
            raw.append((w.id, 0.0))
            continue
        ln = float((w.end - w.start) % MINUTES_PER_DAY)
        u = float((minute - w.start) % MINUTES_PER_DAY)
        if u < ln:
            m = min(1.0, (u + b) / (2 * b), (ln - u + b) / (2 * b))
        else:
            d = min(u - ln, MINUTES_PER_DAY - u)
            m = max(0.0, (b - d) / (2 * b))
        m = max(0.0, m)
        raw.append((w.id, m))
        total += m
    if total <= 0:
        n = float(len(raw))
        return [(s, 1 / n) for s, _ in raw]
    return [(s, m / total) for s, m in raw]


def season_of(month: int, hemisphere: str, months: dict):
    """PriorModel.season: the south shifts by six months."""
    m = month if hemisphere != "south" else (month + 5) % 12 + 1
    for s in sorted(months):
        if m in months[s]:
            return s
    return None


class PriorModel:
    def __init__(self, *, minute: int, weekday: int, month: int, hemisphere: str, now: float,
                 history, temperature_c, core, c: EngineConfig):
        """`weekday` is Swift's LocalTime.weekday: 1 = Sunday ... 7 = Saturday."""
        self.minute = minute
        self.weekday = weekday
        self.weekend = weekday == 1 or weekday == 7
        self.slot_weights = slot_weights(minute, self.weekend, c.slots, c.slot_blend_minutes)
        self.season = season_of(month, hemisphere, c.season_months)
        h = HistorySummary(history, now, core, c)
        self.history = h
        self.personal, self.theta, self.theta_dish = taste_personal(h, core, c)
        lp = []
        fits = []
        for i, d in enumerate(core.dishes):
            fit = 0.0
            dslots = d["slots"]
            for s, w in self.slot_weights:
                fit += w * float(dslots.get(s, 0.0))
            fits.append(fit)
            x = dmath.log(max(float(d["popularity"]), POPULARITY_FLOOR))
            x += c.alpha * dmath.log(float(max(int(d["availability"]), 1)) / AVAILABILITY_SCALE)
            x += dmath.log(max(fit, c.slot_floor))
            x += c.w_dow * self._dow(d)
            seasons = d.get("seasons") or {}
            if self.season is not None and self.season in seasons:
                f = float(seasons[self.season])
                if f > 0:
                    x += dmath.log(f)
            x += self._weather(d, temperature_c, c)
            x += self.personal[i]
            x -= self._repetition(i, h, core, c)
            lp.append(x)
        self.log_prior = lp
        self.slot_fit = fits

    @property
    def dominant_slot(self) -> str:
        best = self.slot_weights[0][0] if self.slot_weights else ""
        bw = -1.0
        for s, w in self.slot_weights:
            if w > bw:
                best, bw = s, w
        return best

    def _dow(self, d) -> float:
        if not self.weekend:
            return 0.0
        return DOW_HALF * float(d["slots"].get("brunch", 0.0)) + DOW_HALF * (
            1.0 if d["attr"].get("price", 0) >= DOW_PRICE else 0.0)

    @staticmethod
    def _weather(d, temp_c, c: EngineConfig) -> float:
        if temp_c is None:
            return 0.0
        tc = float(temp_c)
        cold = min(1.0, max(-1.0, (WEATHER_NEUTRAL_C - tc) / WEATHER_NEUTRAL_C))
        return c.w_weather * (float(d["attr"].get("temp", WEATHER_TEMP_DEFAULT)) / WEATHER_TEMP_MAX - 0.5) * cold

    @staticmethod
    def _repetition(i, h: HistorySummary, core, c: EngineConfig) -> float:
        fav = 1.0 if h.is_favourite(i, c) else 0.0
        soften = 1 - FAVOURITE_SOFTEN * fav
        r = 0.0
        days = h.last_taken_days.get(i)
        if days is not None:
            r += c.lambda_rep * dmath.exp(-days / REP_DAYS) * soften
        for j, odays in h.family_takes.get(core.family[i], ()):
            if j != i:
                r += FAMILY_SHARE * c.lambda_rep * dmath.exp(-odays / REP_DAYS) * soften
                break
        hours = h.unacted_shown_hours.get(i)
        if hours is not None:
            r += c.lambda_shown * dmath.exp(-hours / SHOWN_HOURS)
        return r
