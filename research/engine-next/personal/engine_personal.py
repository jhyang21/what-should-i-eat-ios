"""The personal engine behind the shared bench interface (bench/interface.py v1).

    make_engine(catalogue) -> Engine

Adapter only: the model is wsie_personal/personal.py. What it maps:

* Time. The bench gives UTC seconds plus local minute, weekday and month.
  The prototype counts local minutes from a day 0; the adapter picks a day
  with the same weekday and month and shifts every history timestamp by the
  same offset, so ages stay exact.
* Sessions. The bench log has no session id (spec section 6 has none). The
  adapter groups events: impressions less than 60 s apart open one session;
  later events join the newest session that showed that dish. REPORT.md asks
  for a session id in the app's log.
* Guided steps. The prototype's session loop calls an answerer. The adapter
  replays it with the answers so far (it is deterministic) and stops at the
  first question without an answer.
* State. Rebuilt from `context.history` (the log is the source of truth);
  an in-process cache keyed by the log's content saves the rebuild. `close()`
  returns the exported state so the bench can measure its size.
"""
from __future__ import annotations

import json
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
for p in (HERE, os.path.dirname(HERE)):  # this folder (wsie_personal), research/engine-next (bench)
    if p not in sys.path:
        sys.path.insert(0, p)

from bench.interface import (Ask, NoDishes, NoImprovement, Option, Pick, Question,  # noqa: E402
                             Recommendation)
from wsie_personal import catalogue as pcat  # noqa: E402
from wsie_personal import events as ev  # noqa: E402
from wsie_personal import session as ss  # noqa: E402
from wsie_personal.personal import PersonalConfig, PersonalEngine  # noqa: E402
from wsie_personal.timectx import MONTH_DAYS  # noqa: E402

SESSION_GAP_S = 60.0
BASE_YEAR_DAYS = 20 * 365  # day-0 offset: history up to 20 years old stays positive
AXES = {"lighter": ("rich", -1), "cheaper": ("price", -1), "less_spicy": ("spice", -1),
        "warmer": ("temp", +1)}


def local_day(weekday0: int, month: int) -> int:
    """First day >= BASE_YEAR_DAYS in `month` whose weekday matches
    (bench: 0 = Sunday; prototype: day 0 is a Thursday)."""
    start = BASE_YEAR_DAYS + sum(MONTH_DAYS[:month - 1])
    for d in range(start, start + 7):
        if (d + 4) % 7 == weekday0:
            return d
    raise AssertionError


def convert_history(history, cat, offset_min):
    out = []
    session = 0
    last_imp = None
    shown_in = {}
    for e in history:
        i = cat.index.get(e.dish_id)
        if i is None:
            continue  # a dish the catalogue no longer has
        if e.type == "impression":
            if last_imp is None or e.timestamp - last_imp > SESSION_GAP_S:
                session += 1
            last_imp = e.timestamp
            shown_in[i] = session
            s = session
        else:
            s = shown_in.get(i, session)
        t = int(math.floor(e.timestamp / 60.0)) + offset_min
        out.append(ev.Event(i, e.type, t, e.slot, e.mode, s))
    return out


class _NeedAnswer(Exception):
    def __init__(self, q, options):
        self.q, self.options = q, options


class _Replay:
    def __init__(self, answers):
        self.answers = answers
        self.i = 0

    def __call__(self, q, options):
        if self.i >= len(self.answers):
            raise _NeedAnswer(q, options)
        qid, oid = self.answers[self.i]
        self.i += 1
        for j, k in enumerate(options):
            if q.options[k]["id"] == oid:
                return j
        raise ValueError("answer %r is not an option of %s" % (oid, q.id))


class PersonalSession:
    def __init__(self, engine, ctx):
        self.e = engine
        self.ctx = ctx
        cat = engine.cat
        self.allowed = [d["id"] in ctx.allowed for d in cat.dishes]
        day = local_day(ctx.weekday, ctx.month)
        self.now = day * 1440 + ctx.local_minutes
        offset = self.now - int(math.floor(ctx.now / 60.0))
        self.history = convert_history(ctx.history, cat, offset)
        self.south = ctx.hemisphere == "south"
        self.model = engine.model_for(self.history)
        self.answers = []
        self.cap = ss.QUESTION_CAP
        self.result = None
        self.excluded = set()
        self.current = None

    # -- steps
    def _run(self):
        if not any(self.allowed):
            return NoDishes("No dish fits these diet settings.")
        m, cat = self.model, self.e.cat
        if self.ctx.mode == "instant":
            r = m.instant(self.now, self.history, self.allowed, self.ctx.seed, self.south)
            return self._recommend(r)
        try:
            lp, _ = m.prior(self.now, self.history, self.south)
            r = ss.run_guided(cat, lp, self.allowed, _Replay(self.answers), self.ctx.seed,
                              m._wildcard_fn(self.now, self.ctx.seed), self.ctx.previous_opener, self.cap)
        except _NeedAnswer as need:
            return Ask(self._question(need.q, need.options), len(self.answers) + 1)
        return self._recommend(r)

    def _question(self, q, options):
        opts = tuple(Option(q.options[k]["id"], q.options[k]["label"], q.options[k]["role"],
                            q.options[k].get("match")) for k in options)
        return Question(q.id, q.kind, q.q.get("prompt", q.id), opts, q.axis)

    def _recommend(self, r):
        if r is None:
            return NoDishes("No dish fits these diet settings.")
        self.result = r
        return self._publish(r.primary, list(r.alts), r.wildcard)

    def _publish(self, primary, alts, wildcard):
        cat, m = self.e.cat, self.model
        ids = lambda i: cat.dishes[i]["id"]
        self.current = Recommendation(
            Pick(ids(primary), m.reason(self.now, primary)),
            tuple(Pick(ids(a), m.reason(self.now, a, wildcard=(a == wildcard)), a == wildcard) for a in alts))
        self.shown = [primary] + alts
        return self.current

    def step(self):
        if self.current is not None:
            return self.current
        return self._run()

    def answer(self, a):
        self.answers.append((a.question_id, a.option_ids[0]))
        return self._run()

    def recommend_now(self):
        self.cap = len(self.answers)
        return self._run()

    # -- refinements: re-rank the session's final posterior
    def refine(self, r):
        if self.result is None:
            self.step()
        if self.result is None or self.result.post is None:
            return NoDishes("")
        cat = self.e.cat
        post = self.result.post
        cur = self.current.primary.dish_id
        ref = cat.index[r.dish_id] if r.dish_id else cat.index[cur]
        self.excluded.add(cat.index[cur])
        score = {i: math.log(max(post.p[k], 1e-300)) for k, i in enumerate(post.idx)
                 if self.allowed[i] and i not in self.excluded}
        if r.kind == "more_like":
            score = {i: s + 4.0 * cat.sim[ref][i] for i, s in score.items()}
        elif r.kind in AXES:
            a, sign = AXES[r.kind]
            v0 = cat.attr(ref, a)
            score = {i: s for i, s in score.items() if sign * (cat.attr(i, a) - v0) > 0}
            if not score:
                return NoImprovement(None)
        if not score:
            return NoDishes("Nothing else fits.")
        order = sorted(score, key=lambda i: (-score[i], i))
        primary = order[0]
        alts = []
        for i in order[1:]:
            if len(alts) == 3:
                break
            if cat.family_of[i] != cat.family_of[primary] and all(cat.sim[i][j] < 0.85 for j in alts):
                alts.append(i)
        for i in order[1:]:
            if len(alts) == 3:
                break
            if i not in alts:
                alts.append(i)
        return self._publish(primary, alts, None)

    def feedback(self, event):
        pass  # the bench appends events to the log; the model reads the log next session

    def close(self):
        blob = json.dumps(self.model.export_state(), separators=(",", ":"), sort_keys=True).encode()
        return blob


class Engine:
    name = "personal"

    def __init__(self, catalogue, cfg=PersonalConfig()):
        self.cat = pcat.load(catalogue.directory)
        missing = [d["id"] for d in catalogue.dishes if d["id"] not in self.cat.index]
        if missing:
            raise ValueError("catalogue mismatch: %d dishes" % len(missing))
        self.cfg = cfg
        self._models = {}

    def model_for(self, history):
        """One model per log (keyed by its first event); the model's own
        prefix check rebuilds it when the log is not an extension."""
        key = (history[0].t, history[0].dish) if history else None
        m = self._models.get(key)
        if m is None:
            m = PersonalEngine(self.cat, self.cfg)
            if len(self._models) > 512:
                self._models.clear()
            self._models[key] = m
        return m

    def start(self, context):
        return PersonalSession(self, context)


def make_engine(catalogue):
    return Engine(catalogue)
