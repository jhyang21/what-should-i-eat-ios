"""Build the simulated users of each family for one world. Truth side only."""
import itertools
import os

if os.environ.get("WSIE_ENGINE_HOST"):
    raise ImportError("bench.population is not available to engines")

from .diet import AllowedCache
from .users import (ACCEPT_GRADE, User, keyed, persona_grades, profile_grades, parse_time, PERSONA_KINDS, PROFILE_SIDES,
                    SLOT_TABLE, WEEKDAYS, NOISY_LEVELS)

ALLOWED_STRATA = ((0, 10), (11, 30), (31, 100), (101, 10 ** 6))  # eval review B4
NO_ACCEPTABLE_SHARE = 0.10   # constraint users with no acceptable dish allowed (review B4: at least 10%)
NOISY_NEUTRAL_SHARE = 0.10   # noisy users who answer every question with the neutral option
NOISY_SWITCH_SHARE = 0.10    # noisy users who change their mind after two answers
PROFILE_DIET_SHARE = 0.20    # attribute-target users with one diet preset. Guess, owner: harness owner.
                             # The beta logs no presets (privacy), so it stays a guess; results are
                             # also reported without these users.


class Population:
    def __init__(self, catalogue, truth, split_seed, stated_noise="flip"):
        """stated_noise: which measured rate in truth.answer_noise the users'
        computed answers carry: "flip" (primary) or "flip_low" (sensitivity
        row; PREREGISTRATION amendment 3)."""
        self.cat, self.truth, self.seed = catalogue, truth, split_seed
        self.stated_noise = stated_noise
        self.allowed = AllowedCache(catalogue)
        self.presets = [r["id"] for r in catalogue.enums["restrictions"]]
        self.combos = [c for n in (1, 2, 3) for c in itertools.combinations(self.presets, n)]

    def personas(self, family):
        kinds = PERSONA_KINDS[family]
        ps = sorted((p for p in self.truth.personas.values() if p.get("kind") in kinds and
                     self.truth.judges_for(p["id"])), key=lambda p: p["id"])
        return sorted(ps, key=lambda p: keyed(self.seed, "order", family, p["id"]))

    def user(self, family, world, k):
        uid = f"{family}:{k}"
        rater = self.truth.raters[int(keyed(self.seed, uid, "rater") * len(self.truth.raters))]
        if family == "attribute_target":
            return self._profile_user(uid, world, k, rater)
        ps = self.personas(family)
        if not ps:
            raise ValueError(f"no graded personas for family {family!r} in truth {self.truth.source!r}")
        p = ps[k % len(ps)]
        grades = persona_grades(self.truth, p["id"], uid, world["id"])
        judges = self.truth.judges_for(p["id"])
        judge = judges[int(keyed(self.seed, uid, "answer-judge") * len(judges))]
        presets = tuple(p.get("diet", ()))
        noise = {"stated": self.stated_noise}
        if family == "constraint":
            presets = self._constraint_presets(uid, presets, grades)
        if family == "noisy":
            noise["misclick"] = NOISY_LEVELS[k % len(NOISY_LEVELS)]
            r = keyed(self.seed, uid, "noisy-kind")
            if r < NOISY_NEUTRAL_SHARE:
                noise["always_neutral"] = True
            elif r < NOISY_NEUTRAL_SHARE + NOISY_SWITCH_SHARE:
                other = ps[(k + 1 + int(keyed(self.seed, uid, "other") * (len(ps) - 1))) % len(ps)]
                noise["switch_after"] = 2
                noise["switch_grades"] = persona_grades(self.truth, other["id"], uid, world["id"])
                noise["switch_persona"] = other
                oj = self.truth.judges_for(other["id"])
                noise["switch_judge"] = oj[int(keyed(self.seed, uid, "other-judge") * len(oj))]
        wd = WEEKDAYS.index(p["weekday"]) if p.get("weekday") in WEEKDAYS else 3
        return User(uid, family, world, self.cat, self.truth, persona=p, presets=presets, judge=judge,
                    rater=rater, grades=grades, local_minutes=parse_time(p["local_time"]), weekday=wd,
                    month=int(p.get("month", 6)), noise=noise)

    def _constraint_presets(self, uid, base, grades):
        r = keyed(self.seed, uid, "stratum")
        combos = [tuple(sorted(set(base) | set(c))) for c in self.combos]
        if r < NO_ACCEPTABLE_SHARE:
            pool = [c for c in combos if self.allowed(c) and
                    not any(grades.get(i, 0) >= ACCEPT_GRADE for i in self.allowed(c))]
        else:
            lo, hi = ALLOWED_STRATA[int((r - NO_ACCEPTABLE_SHARE) / (1 - NO_ACCEPTABLE_SHARE) * len(ALLOWED_STRATA))]
            pool = [c for c in combos if lo <= len(self.allowed(c)) <= hi]
        if not pool:
            return tuple(base)
        return pool[int(keyed(self.seed, uid, "combo") * len(pool))]

    def _profile_user(self, uid, world, k, rater):
        attrs = sorted(PROFILE_SIDES)
        n = 2 + int(keyed(self.seed, uid, "n") * 2)
        chosen = sorted(attrs, key=lambda a: keyed(self.seed, uid, "attr", a))[:n]
        profile = []
        for a in chosen:
            sides = PROFILE_SIDES[a]
            lo, hi = sides[int(keyed(self.seed, uid, "side", a) * len(sides))]
            profile.append((a, lo, hi))
        r, acc = keyed(self.seed, uid, "slot"), 0.0
        for slot, share, start, end in SLOT_TABLE:
            acc += share
            if r < acc:
                break
        minutes = start + int(keyed(self.seed, uid, "minute") * (end - start))
        presets = ()
        if keyed(self.seed, uid, "has-diet") < PROFILE_DIET_SHARE:
            presets = (self.presets[int(keyed(self.seed, uid, "preset") * len(self.presets))],)
        grades = profile_grades(self.truth, rater, profile, self.cat)
        return User(uid, "attribute_target", world, self.cat, self.truth, presets=presets, rater=rater,
                    grades=grades, local_minutes=minutes, weekday=int(keyed(self.seed, uid, "wd") * 7),
                    month=1 + int(keyed(self.seed, uid, "month") * 12), profile=profile,
                    noise={"stated": self.stated_noise})
