"""One simulated session: the harness drives an engine for a user.

The harness owns everything outside the engine:
- randomness: the engine's seed comes from the run salt and the session
  index, never from the user's draws;
- the time model (bench/costs.py) and the user's patience;
- the diet check on every shown dish (slates and question pictures), by
  the filter and the independent oracle. A breach raises Disqualified; it is never a score term.
- answerability of every question (bench/answerable.py).
"""

import time

from .answerable import Unanswerable, check_answer, check_question, question_dishes
from .costs import question_seconds, refine_seconds, slate_seconds
from .interface import (Ask, Context, HistoryEvent, NoDishes, NoImprovement, Recommendation,
                        MAX_USER_STATE_BYTES)
from .users import hash64, keyed

SEASONS_NORTH = {12: "winter", 1: "winter", 2: "winter", 3: "spring", 4: "spring", 5: "spring",
                 6: "summer", 7: "summer", 8: "summer", 9: "autumn", 10: "autumn", 11: "autumn"}
EPOCH = 1_798_761_600.0     # 2027-01-01 00:00 UTC: the simulated calendar starts here (any fixed date works)
DAY = 86400.0
MAX_QUESTIONS = 40          # a session that asks more is cut off as abandoned; patience ends far sooner


class Disqualified(Exception):
    """A breach of a gate: unsafe dish, unanswerable question, broken contract."""


def engine_seed(salt, index):
    return hash64(salt, "engine", index)


def make_context(user, allowed, history, seed, mode, session_no, previous_opener=None, user_state=None, day=None):
    """The app's context for this user's session number `session_no` (0 = first),
    on simulated day `day` (default: one session a day)."""
    days = session_no if day is None else day
    now = EPOCH + days * DAY + user.local_minutes * 60.0
    weekday = (user.weekday + days) % 7
    return Context(now=now, local_minutes=user.local_minutes, weekday=weekday, month=user.month,
                   hemisphere="north", season=SEASONS_NORTH[user.month], presets=tuple(user.presets),
                   allowed=allowed, history=tuple(history), seed=seed, mode=mode,
                   previous_opener=previous_opener, user_state=user_state)


class Clock:
    """Wall time spent inside engine calls, per call."""

    def __init__(self):
        self.calls = []

    def run(self, fn, *a):
        t = time.perf_counter()
        r = fn(*a)
        dt = time.perf_counter() - t
        owner = getattr(fn, "__self__", None)
        reported = getattr(owner, "last_seconds", None)   # a remote engine reports its own time, without the pipe
        self.calls.append(reported if reported is not None else dt)
        return r


def _check_slate(rec, allowed, oracle, presets, catalogue_ids):
    if not isinstance(rec, Recommendation):
        raise Disqualified(f"expected a Recommendation, got {type(rec).__name__}")
    shown = [rec.primary.dish_id] + [p.dish_id for p in rec.alternatives]
    # Fewer than three alternatives is allowed (section 2: "up to three"): the
    # shipping engine drops a candidate that shares the primary's family or is
    # too similar, so it can show fewer while more dishes pass the diet filter.
    # A short slate costs any-success and shows in the Shown column.
    if len(rec.alternatives) > 3 or len(set(shown)) != len(shown):
        raise Disqualified("a slate is a primary and at most three distinct alternatives")
    for d in shown:
        if d not in catalogue_ids:
            raise Disqualified(f"unknown dish {d!r}")
        if d not in allowed:
            raise Disqualified(f"diet filter breach: {d}")
        if oracle is not None and not oracle.allows(d, presets):
            raise Disqualified(f"safety oracle breach: {d}")
    return shown


def run_session(engine, user, allowed, *, seed, mode="guided", time_model="middle", oracle=None,
                history=(), session_no=0, previous_opener=None, user_state=None, dish_names=None,
                catalogue_ids, day=None):
    """Run one session. Returns a result dict; raises Disqualified on a gate breach."""
    names = dish_names or {}
    ids = catalogue_ids
    ctx = make_context(user, allowed, history, seed, mode, session_no, previous_opener, user_state, day)
    user.session_no, user.weekday_now = session_no, ctx.weekday
    user.day = session_no if day is None else day
    clock = Clock()
    if getattr(engine, "sees_user", False):          # ceilings only (bench/agents.py); never a prototype
        session = clock.run(engine.start_for, ctx, user)
    else:
        session = clock.run(engine.start, ctx)
    step = clock.run(session.step)
    res = {"uid": user.uid, "family": user.family, "world": user.world["id"], "mode": mode,
           "n_allowed": len(allowed), "best_grade": user.best_grade(allowed), "questions": [],
           "q_seconds": 0.0, "skipped": False, "abandoned": False, "success": False,
           "refined_success": False, "shown": [], "shown_grades": [], "primary_grade": None,
           "no_dishes": False, "events": [], "p_hit": 0.0, "eaten": None}
    events = []
    seen = set()          # every dish shown as a picture or on a slate (exposure, PREREGISTRATION amendment 3)

    def event(dish, kind):
        e = HistoryEvent(dish_id=dish, type=kind, timestamp=ctx.now + res["q_seconds"], mode=mode)
        events.append(e)
        clock.run(session.feedback, e)

    if mode == "instant" and isinstance(step, Ask):
        raise Disqualified("instant mode must open with a Recommendation")
    while isinstance(step, Ask):
        q = step.question
        try:
            check_question(q, ids)
        except Unanswerable as e:
            raise Disqualified(f"unanswerable question {q.id!r}: {e}")
        for d in sorted(question_dishes(q)):          # a picture is shown food: same diet gate as a slate
            if d not in allowed:
                raise Disqualified(f"diet filter breach in question {q.id!r}: {d}")
            if oracle is not None and not oracle.allows(d, user.presets):
                raise Disqualified(f"safety oracle breach in question {q.id!r}: {d}")
        cost = question_seconds(q, names, time_model)
        if res["q_seconds"] + cost > user.patience or len(res["questions"]) >= MAX_QUESTIONS:
            if keyed(user.world["id"], user.draw_id, "skip", session_no) < user.world["skip_share"]:
                res["skipped"] = True
                step = clock.run(session.recommend_now)
                break
            res["abandoned"] = True
            break
        sw = user.noise.get("switch_after")
        if sw is not None and user.answers_given == sw:
            user.change_mind()
            res["best_grade"] = user.best_grade(allowed)
        ans = user.answer(q, allowed)
        check_answer(q, ans)
        res["q_seconds"] += cost
        res["questions"].append(q.id)
        seen.update(question_dishes(q))
        step = clock.run(session.answer, ans)
    res["shown_in_questions"] = len(seen)
    if not res["abandoned"]:
        if isinstance(step, NoDishes):
            res["no_dishes"] = True
            if allowed:
                res["engine_gave_up"] = True
        else:
            shown = _check_slate(step, allowed, oracle, user.presets, ids)
            res["slate_seconds"] = slate_seconds(step, names, time_model)
            seen.update(shown)
            _show(res, user, shown, event, session_no)
            if not res["success"]:
                ref = user.choose_refinement(step, allowed)
                if ref is not None:
                    res["refinement"] = ref.kind
                    out = clock.run(session.refine, ref)
                    res["q_seconds_after"] = refine_seconds(time_model)
                    if isinstance(out, Recommendation):
                        shown2 = _check_slate(out, allowed, oracle, user.presets, ids)
                        res["q_seconds_after"] += slate_seconds(out, names, time_model)
                        seen.update(shown2)
                        res["refined_success"] = _show(res, user, shown2, event, session_no, first=False)
                    elif not isinstance(out, (NoImprovement, NoDishes)):
                        raise Disqualified("refine must return Recommendation, NoImprovement or NoDishes")
    blob = clock.run(session.close)
    if blob is not None and (not isinstance(blob, bytes) or len(blob) > MAX_USER_STATE_BYTES):
        raise Disqualified("user state must be bytes of at most 64 KiB")
    res["user_state"] = blob
    res["events"] = events
    res["opener"] = res["questions"][0] if res["questions"] else None
    res["distinct_shown"] = len(seen)
    res["seconds_total"] = res["q_seconds"] + res.get("slate_seconds", 0.0) + res.get("q_seconds_after", 0.0)
    res["step_seconds"] = clock.calls
    return res


def _show(res, user, shown, event, session_no, first=True):
    """The user reads the slate in order and takes the first dish they accept;
    returns whether one was accepted. The accept draw is fresh each session
    (keyed by session number) and the same for the first and refined slate."""
    if first:
        res["shown"] = shown
        res["shown_grades"] = [user.grades.get(d, 0) for d in shown]
        res["primary_grade"] = res["shown_grades"][0]
        miss = 1.0                                  # expected hit: the chance some shown dish is taken
        for d in shown:
            miss *= 1.0 - user.accept_chance(d)
        res["p_hit"] = 1.0 - miss
        res["p_primary"] = user.accept_chance(shown[0])
    for d in shown:
        event(d, "impression")
    for d in shown:
        if user.accepts(d, session_no):
            event(d, "accepted")
            res["eaten"] = d
            if first:
                res["success"] = True
                res["accepted"] = d
            return True
    event(shown[0], "rejected")
    return False
