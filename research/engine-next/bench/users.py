"""Simulated users. They read the truth view only; engines never see them.

Hard rules (coordinator, eval review B1):
- No user draws a target from any engine's prior.
- No user answers from the catalogue's attribute values. Bank questions are
  answered from the persona answer tables; any other question is answered by
  reading its options' match expressions against the user's own truth view:
  blind-rated attributes (bench.truth) with perception noise.
- "Acceptable" is a 0-3 grade from the judge view, never a similarity.

Known shared source, stated in VALIDITY.md: an option that matches on
format, course, proteins, textures, cuisines or ingredients is read from the
catalogue's own values for those fields (only attributes are re-rated).

Every random draw is keyed by (world, user, purpose, item) through `keyed`,
so two engines that ask the same question of the same user get the same
noise, whatever order they ask in (paired comparison).
"""
import hashlib
import json
import math
import os
import statistics
import struct

if os.environ.get("WSIE_ENGINE_HOST"):
    raise ImportError("bench.users is not available to engines")

from .catalogue import ATTRS
from .costs import NEUTRAL_ROLES
from .interface import Answer, Option, Question, Refinement
from .match import evaluate, dish_view

FAMILIES = ("attribute_target", "craving", "constraint", "mood", "noisy", "long_lived")
PERSONA_KINDS = {"craving": ("craving",), "constraint": ("constraint",), "mood": ("mood", "open"),
                 "noisy": ("craving", "constraint", "mood", "open"), "long_lived": ("craving", "mood", "open")}

# World parameter ranges. Each verdict draws 20 worlds uniformly inside these
# ranges. They are guesses, bracketed wide on purpose; VALIDITY.md names the
# beta event that replaces each one. Owner: harness owner.
WORLD_RANGES = {
    "misclick": (0.02, 0.12),       # random tap on a non-neutral option
    "not_sure": (0.05, 0.20),       # taps the neutral option although they lean
    "indifference": (0.05, 0.25),   # relative value gap under which the user answers neutral
    "perception_flip": (0.05, 0.20),  # chance a perceived attribute is off by one
    "patience_median": (15.0, 60.0),  # seconds of questions before the user gives up (lognormal median)
    "skip_share": (0.3, 0.8),       # on running out: press "show me now" (else abandon)
    "accept1": (0.02, 0.15),        # chance to accept a dish graded 1
    "accept2": (0.50, 0.80),        # graded 2
    "accept3": (0.85, 0.98),        # graded 3
    "refine_share": (0.5, 1.0),     # chance to try one refinement when nothing is accepted
}
ACCEPT_GRADE = 2                    # "acceptable": the line the families, guardrail G2 and dish_pick use
PATIENCE_SIGMA = 0.4                # spread of patience between users (lognormal sigma); guess
NOISY_LEVELS = (0.05, 0.15, 0.25, 0.35)  # misclick levels swept by the noisy family


def hash64(*keys):
    """A 64-bit integer from a hash of the keys."""
    h = hashlib.blake2b("|".join(map(str, keys)).encode(), digest_size=8).digest()
    return struct.unpack(">Q", h)[0]


def keyed(*keys):
    """A uniform draw in [0, 1) from a hash of the keys (no shared RNG state)."""
    return hash64(*keys) / 2.0 ** 64


def draw_world(seed, index):
    """World settings and the world id. Every user draw is keyed by the id, so
    the id carries the seed: another seed shares no draw with this one."""
    w = {"id": f"{seed}:{index}"}
    for k, (lo, hi) in sorted(WORLD_RANGES.items()):
        w[k] = lo + (hi - lo) * keyed(seed, "world", index, k)
    return w


def middle_world():
    w = {k: (lo + hi) / 2 for k, (lo, hi) in WORLD_RANGES.items()}
    w["id"] = "mid"
    return w


SLOT_TABLE = (  # (slot, share, start minute, end minute): the attribute-target family's own context mix.
    ("breakfast", 0.12, 360, 600), ("lunch", 0.35, 690, 840), ("afternoon", 0.08, 870, 1020),
    ("dinner", 0.38, 1050, 1260), ("late", 0.07, 1290, 1439))
# Shares are a stated assumption (not the engine prior): roughly US restaurant
# visits by daypart. Removal condition: replace with NHANES/WWEIA occasion
# shares mapped to these slots (eval review 6.3).

WEEKDAYS = ("Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat")


class User:
    """One simulated person for one session (or one life, for long_lived)."""

    def __init__(self, uid, family, world, catalogue, truth, persona=None, presets=(), judge=None,
                 rater=None, grades=None, local_minutes=720, weekday=3, month=6, profile=None, noise=None):
        self.uid, self.family, self.world = uid, family, world
        self.cat, self.truth = catalogue, truth
        self.persona, self.presets, self.judge, self.rater = persona, tuple(presets), judge, rater
        self.grades = grades                    # dish id -> 0..3 (int)
        self.local_minutes, self.weekday, self.month = local_minutes, weekday, month
        self.profile = profile
        self.noise = dict(noise or {})
        self.patience = world["patience_median"] * math.exp(
            PATIENCE_SIGMA * _normal(keyed(world["id"], uid, "patience")))
        self.answers_given = 0
        # Per-session state, set by run_session. Draws after session 0 add the
        # session number, so each session's noise is fresh (amendment 4).
        self.session_no, self.day, self.weekday_now = 0, 0, weekday
        # draw_id keys the per-session draws (answers, skip, refine, accept);
        # traits (patience, perception, grades) stay keyed by uid. The A/A life
        # (PREREGISTRATION 8.5) changes draw_id only: same person, other luck.
        self.draw_id = uid
        # Repeat truth (PREREGISTRATION 8.3) or None for memoryless acceptance.
        self.repeat = None
        self.last_eaten = {}                    # dish id -> day this user last took it

    # ---- what the user perceives -------------------------------------------------
    def perceived_attr(self, dish_id):
        base = self.truth.attributes[self.rater][dish_id]
        out = {}
        for a in ATTRS:
            v = int(base[a])
            r = keyed(self.world["id"], self.uid, "perceive", dish_id, a)
            if r < self.world["perception_flip"]:
                lo, hi = (1, 4) if a == "price" else (0, 4)
                v = min(hi, max(lo, v + (1 if r < self.world["perception_flip"] / 2 else -1)))
            out[a] = v
        return out

    def view(self, dish):
        v = dish_view(dish)
        v["attr"] = self.perceived_attr(dish["id"])
        return v

    def grade(self, dish_id):
        """The grade now: a routine dish on its weekday counts as 3 (repeat truth only)."""
        if self.repeat and self.repeat["routines"].get(self.weekday_now) == dish_id:
            return 3
        return self.grades.get(dish_id, 0)

    def utility(self, dish_id):
        return (0.0, self.world["accept1"], self.world["accept2"], self.world["accept3"])[self.grade(dish_id)]

    def accept_chance(self, dish_id):
        """Chance to take a shown dish now. Memoryless without repeat truth. With
        it, a non-staple dish taken D days ago is scaled by the tolerance for
        the largest rated gap not above D (1 below the smallest gap). Answers
        use `utility` only: a bored user still states taste, not boredom."""
        p = self.utility(dish_id)
        rep = self.repeat
        if not rep or dish_id in rep["staples"] or dish_id not in self.last_eaten:
            return p
        gap = self.day - self.last_eaten[dish_id]
        scale = 1.0
        for d, t in sorted(rep["tolerance"].items()):
            if gap >= d:
                scale = t
        return p * scale

    # ---- answering -----------------------------------------------------------------
    def _option_values(self, question, allowed):
        fam = self.cat.cuisine_family
        dishes = [self.cat.by_id[i] for i in sorted(allowed)]
        views = {d["id"]: self.view(d) for d in dishes}
        yes = None
        vals = {}
        for o in question.options:
            if o.role in NEUTRAL_ROLES:
                continue
            if o.match is not None and set(o.match) == {"dishes"}:
                ids = [i for i in o.match["dishes"] if i in self.cat.by_id]
                vals[o.id] = sum(self.utility(i) for i in ids) / max(1, len(ids))
                continue
            if o.role == "no" and o.match is None:
                continue
            ms = {i: evaluate(o.match, views[i], fam) for i in views}
            if o.role == "yes":
                yes = ms
            mass = sum(ms.values())
            vals[o.id] = sum(m * self.utility(i) for i, m in ms.items()) / mass if mass > 0 else 0.0
        for o in question.options:
            if o.role == "no" and o.match is None and yes is not None:
                mass = sum(1 - m for m in yes.values())
                vals[o.id] = sum((1 - m) * self.utility(i) for i, m in yes.items()) / mass if mass > 0 else 0.0
        return vals

    def _table_answer(self, question):
        """The persona's own tap from the judge's answer table.

        Used when the question is a bank question shown with bank options
        (all of them or a subset, same ids, roles and matches) and the
        persona's tap is on screen. Otherwise None: the answer is computed."""
        if self.persona is None or self.judge is None:
            return None
        bank = bank_questions(self.cat).get(question.id)
        if bank is None or bank["kind"] != question.kind:
            return None
        for o in question.options:
            b = bank["options"].get(o.id)
            if b is None or b["role"] != o.role or _canon(b.get("match")) != _canon(o.match):
                return None
        pick = self.truth.answers.get(self.judge, {}).get(self.persona["id"], {}).get(question.id)
        return pick if pick in {o.id for o in question.options} else None

    def computed_answer(self, question, allowed):
        """The option this user's grades favour, before any noise (see `answer`)."""
        real = [o.id for o in question.options if o.role not in NEUTRAL_ROLES]
        neutral = [o.id for o in question.options if o.role in NEUTRAL_ROLES]
        if question.kind == "dish_pick":
            return self._dish_pick(question, neutral)
        vals = self._option_values(question, allowed)
        ranked = sorted(real, key=lambda o: (-vals.get(o, 0.0), o))
        best = ranked[0]
        second = vals.get(ranked[1], 0.0) if len(ranked) > 1 else 0.0
        top = vals.get(best, 0.0)
        if neutral and (top <= 0 or (top - second) < self.world["indifference"] * top):
            return neutral[0]
        return best

    def _dish_pick(self, question, neutral):
        """Pictures of dishes: tap the best-graded one if it is acceptable, else "none".
        Ties go to a keyed draw per (user, dish), the same for every engine."""
        real = [o for o in question.options if o.role not in NEUTRAL_ROLES]

        def score(o):
            d = o.match["dishes"][0]
            return (self.grades.get(d, 0), keyed(self.world["id"], self.uid, "pick_tie", d), o.id)
        best = max(real, key=score)
        if self.grades.get(best.match["dishes"][0], 0) >= ACCEPT_GRADE or not neutral:
            return best.id
        return neutral[0]

    def _stated(self, question, choice, key):
        """Stated-answer noise for every answer not taken from a judge's table.

        A table answer is what the persona says; a computed answer is what its
        grades imply. The two disagree at a rate measured on the bank
        questions (truth/answer_noise.json, `calibrate_answer_noise`). Computed
        answers get the same disagreement, so an engine gains nothing by
        asking its own questions instead of bank ones."""
        if keyed(*key, "stated") >= self._noise_rate(self.noise.get("stated", "flip")):
            return choice
        neutral = [o.id for o in question.options if o.role in NEUTRAL_ROLES]
        others = [o.id for o in question.options if o.role not in NEUTRAL_ROLES and o.id != choice]
        if neutral and choice not in neutral and keyed(*key, "stated_kind") < self._noise_rate("neutral_share"):
            return neutral[0]
        if not others:
            return choice
        return others[int(keyed(*key, "stated_which") * len(others))]

    def answer(self, question, allowed):
        """Order of draws: always-neutral users, misclick, not-sure, then the
        persona's table answer, else the computed answer with stated noise."""
        w = self.world
        key = (w["id"], self.draw_id, question.id, tuple(sorted(o.id for o in question.options))) + self._session_key()
        neutral = [o.id for o in question.options if o.role in NEUTRAL_ROLES]
        real = [o.id for o in question.options if o.role not in NEUTRAL_ROLES]
        misclick = self.noise.get("misclick", w["misclick"])
        self.answers_given += 1
        if self.noise.get("always_neutral") and neutral and question.kind != "rank":
            return Answer(question.id, (neutral[0],))
        if question.kind == "rank":
            vals = self._option_values(question, allowed)
            order = sorted(real, key=lambda o: (-(vals.get(o, 0) + 0.02 * keyed(*key, "rank", o)), o))
            slip = misclick + (1 - misclick) * self._noise_rate(self.noise.get("stated", "flip"))
            if keyed(*key, "misclick") < slip and len(order) > 1:
                order[0], order[1] = order[1], order[0]
            return Answer(question.id, tuple(order))
        if keyed(*key, "misclick") < misclick:
            return Answer(question.id, (real[int(keyed(*key, "which") * len(real))],))
        if neutral and keyed(*key, "not_sure") < w["not_sure"]:
            return Answer(question.id, (neutral[0],))
        pick = self._table_answer(question)
        if pick is not None:
            return Answer(question.id, (pick,))
        return Answer(question.id, (self._stated(question, self.computed_answer(question, allowed), key),))

    def change_mind(self):
        """Noisy family: from here on the user is the other persona (grades and taps)."""
        self.grades = self.noise["switch_grades"]
        self.persona, self.judge = self.noise["switch_persona"], self.noise["switch_judge"]

    def _session_key(self):
        """Empty in session 0, so the primary metric's keys never moved."""
        return (self.session_no,) if self.session_no else ()

    def _noise_rate(self, k):
        if self.truth.answer_noise is None:
            raise ValueError("truth set has no answer_noise.json; run truth/tools/calibrate_answers.py")
        return self.truth.answer_noise[k]

    # ---- the slate -----------------------------------------------------------------
    def accepts(self, dish_id, session_no):
        """Keyed by session: a long-lived user who took a dish once is not bound
        to take it every later day (that would hand repeat-first engines free
        staples the persona truth never stated). Session 0 keeps the key the
        primary metric always used."""
        return keyed(self.world["id"], self.draw_id, "accept", dish_id, session_no) < self.accept_chance(dish_id)

    def choose_refinement(self, rec, allowed):
        """One refinement chosen from the truth view, or None."""
        if keyed(self.world["id"], self.draw_id, "refine?", *self._session_key()) >= self.world["refine_share"]:
            return None
        glad = [i for i in allowed if self.grades.get(i, 0) >= ACCEPT_GRADE]
        primary = rec.primary.dish_id
        shown = [rec.primary.dish_id] + [p.dish_id for p in rec.alternatives]
        if glad:
            pa = self.perceived_attr(primary)
            mean = {a: sum(self.perceived_attr(i)[a] for i in glad) / len(glad) for a in ATTRS}
            gaps = {"lighter": pa["rich"] - mean["rich"], "cheaper": pa["price"] - mean["price"],
                    "less_spicy": pa["spice"] - mean["spice"], "warmer": mean["temp"] - pa["temp"]}
            kind, gap = max(sorted(gaps.items()), key=lambda kv: kv[1])
            if gap >= 1.0:
                return Refinement(kind, primary)
        near = [i for i in shown if self.grades.get(i, 0) == 1]
        if near:
            return Refinement("more_like", near[0])
        return Refinement("not_this", primary)

    def best_grade(self, allowed):
        return max((self.grades.get(i, 0) for i in allowed), default=0)


def _canon(match):
    return None if match is None else json.dumps(match, sort_keys=True)


_BANK = {}


def bank_questions(catalogue):
    """id -> {"kind", "options": {option id: option dict}} for the catalogue's question bank."""
    k = id(catalogue)
    if k not in _BANK:
        _BANK[k] = {q["id"]: {"kind": q["kind"], "q": q, "options": {o["id"]: o for o in q.get("options", [])}}
                    for q in catalogue.questions}
    return _BANK[k]


def bank_as_interface(catalogue):
    """The bank questions as interface Questions, all options shown."""
    out = []
    for qid, b in sorted(bank_questions(catalogue).items()):
        q = b["q"]
        out.append(Question(qid, q["kind"], q.get("prompt", ""),
                            tuple(Option(o["id"], o["label"], o["role"], o.get("match")) for o in q["options"]),
                            axis=q.get("axis", "")))
    return out


def calibrate_answer_noise(catalogue, truth, allowed_for):
    """How often a persona's stated tap (its judge's answer table) differs from
    the tap its own grades imply (`User.computed_answer`), over every judge,
    persona and bank question. No world noise: misclick, not-sure and
    perception are off; indifference is the middle of its range.

    Returns {"flip": P(differ), "neutral_share": P(stated tap is neutral | differ),
    "pairs": n, "flip_low": P(two judges of one persona tap differently),
    "cross_judge_pairs": m}. `allowed_for(presets)` gives the persona's allowed dish ids."""
    world = middle_world()
    world.update(misclick=0.0, not_sure=0.0, perception_flip=0.0)
    questions = bank_as_interface(catalogue)
    n = differ = neutral = 0
    for j in truth.judges:
        for pid, row in sorted(truth.grades[j].items()):
            p = truth.personas[pid]
            uid = f"cal:{j}:{pid}"
            grades = {d: whole_grade(row[i], world["id"], uid, d) for i, d in enumerate(truth.dish_ids)}
            u = User(uid, "calibration", world, catalogue, truth, persona=p,
                     presets=tuple(p.get("diet", ())), judge=j, rater=truth.raters[0], grades=grades)
            allowed = allowed_for(u.presets)
            table = truth.answers.get(j, {}).get(pid, {})
            for q in questions:
                stated = table.get(q.id)
                if stated is None:
                    continue
                n += 1
                if u.computed_answer(q, allowed) != stated:
                    differ += 1
                    roles = {o.id: o.role for o in q.options}
                    neutral += roles.get(stated) in NEUTRAL_ROLES
    # Lower bound: how often two judges of one persona tap differently. Taps
    # agree with each other more than with the grades, so part of "flip" is
    # the gap between the bank's option matches and how judges read them.
    pairs = same_q = 0
    for pid in sorted(truth.personas):
        js = truth.judges_for(pid)
        if len(js) < 2:
            continue
        a, b = (truth.answers.get(j, {}).get(pid, {}) for j in js[:2])
        for qid in sorted(set(a) & set(b)):
            pairs += 1
            same_q += a[qid] != b[qid]
    return {"flip": differ / n if n else None, "neutral_share": neutral / differ if differ else 0.0, "pairs": n,
            "flip_low": same_q / pairs if pairs else None, "cross_judge_pairs": pairs}


def _normal(u):
    """Standard normal quantile of a uniform draw."""
    return statistics.NormalDist().inv_cdf(min(max(u, 1e-12), 1 - 1e-12))


# ---- grades from the judge view --------------------------------------------------
def persona_grades(truth, persona_id, uid, world_id):
    """Per dish, one judge's grade, the judge drawn per (user, dish): judge disagreement stays as noise."""
    judges = truth.judges_for(persona_id)
    out = {}
    for i, d in enumerate(truth.dish_ids):
        j = judges[int(keyed(world_id, uid, "judge", d) * len(judges))]
        out[d] = whole_grade(truth.grades[j][persona_id][i], world_id, uid, d)
    return out


def whole_grade(g, world_id, uid, d):
    """A repeated dish graded twice holds the mean of two grades; draw the side."""
    if g == int(g):
        return int(g)
    return math.floor(g) + (1 if keyed(world_id, uid, "half", d) < g - math.floor(g) else 0)


def profile_grades(truth, rater, profile, catalogue):
    """Attribute-target family: grade from how many of the wanted sides the blind-rated dish meets."""
    out = {}
    for d in catalogue.dishes:
        a = truth.attributes[rater][d["id"]]
        met = sum(1 for attr, lo, hi in profile if lo <= a[attr] <= hi)
        if d["course"] not in ("main",):
            met = 0                           # this family wants a meal
        out[d["id"]] = 3 if met == len(profile) and a["familiar"] >= 3 else 2 if met == len(profile) else \
            1 if met == len(profile) - 1 else 0
    return out


PROFILE_SIDES = {  # (attribute, low, high) choices; a user wants 2-3 of these on different attributes
    "temp": [(3, 4), (0, 1)], "spice": [(0, 0), (2, 4)], "rich": [(0, 1), (3, 4)], "fresh": [(3, 4)],
    "speed": [(3, 4)], "comfort": [(3, 4)], "price": [(1, 1), (3, 4)], "familiar": [(0, 2)],
}


def parse_time(t):
    h, m = t.split(":")
    return int(h) * 60 + int(m)
