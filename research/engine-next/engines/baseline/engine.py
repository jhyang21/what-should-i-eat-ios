"""The baseline engine: the shipping Swift DishEngine behind bench.interface.

Context mapping (bench.interface.Context -> Swift SessionContext):
- `allowed` is the only diet input. A dish outside it gets log weight -inf at
  the start, exactly where Swift's HardFilter would put it. Notices and
  disclosures are not produced (they are not scored).
- `local_minutes`, `weekday` (+1: Swift counts Sunday as 1) and `month` stand
  in for LocalTime. The season is worked out from `month` and `hemisphere`
  as PriorModel.season does; `context.season` is not read.
- `seed` is the 64-bit session seed; all randomness comes from it through
  SplitMix64.derive, as in Swift.
- `history` (plus any events kept in `user_state`) is the feedback log.
- mode "instant" is Swift's `startSession` followed by `recommendNow()`.

Per-user state: Swift keeps no learned state of its own; it recomputes taste
from the feedback log at every session start. `close()` therefore returns
the log itself, compacted: the newest `historyMax` events no older than
`historyDays`, plus the events fed back during the session. At the next
start it is merged with `context.history` as a multiset keyed on
(dish id, type, timestamp), taking the larger count of the two, so a log
the harness already holds is not counted twice. With `user_state` None the
engine sees exactly `context.history`, as the Swift engine would.
"""
from __future__ import annotations

import json
import zlib
from collections import Counter

from bench.interface import (MAX_USER_STATE_BYTES, Ask, HistoryEvent, NoDishes, NoImprovement, Option, Pick,
                             Question, Recommendation)
from engines.baseline.config import EngineConfig
from engines.baseline.core import CatalogueIndex
from engines.baseline.prior import SECONDS_PER_DAY, PriorModel
from engines.baseline.rng import MASK
from engines.baseline.session import HARNESS_TO_SWIFT, Base, SessionState

STATE_VERSION = 1
NO_DISHES_MESSAGE = "No dish fits these restrictions."


def encode_state(events, now: float, c: EngineConfig, known) -> bytes:
    """The compact event log `close()` returns (see the module note)."""
    keep = [e for e in events if e.dish_id in known and now - e.timestamp <= c.history_days * SECONDS_PER_DAY]
    keep = sorted(enumerate(keep), key=lambda x: (x[1].timestamp, x[0]))
    keep = [e for _, e in keep][-c.history_max:]
    while True:
        ids = sorted({e.dish_id for e in keep})
        pos = {d: n for n, d in enumerate(ids)}
        doc = {"v": STATE_VERSION, "ids": ids,
               "e": [[pos[e.dish_id], e.type, e.timestamp, e.mode] for e in keep]}
        blob = zlib.compress(json.dumps(doc, separators=(",", ":")).encode("utf-8"), 9)
        if len(blob) <= MAX_USER_STATE_BYTES or not keep:
            return blob
        keep = keep[len(keep) // 2:]       # drop the older half and try again


def decode_state(blob) -> list:
    if not blob:
        return []
    try:
        doc = json.loads(zlib.decompress(blob).decode("utf-8"))
    except (zlib.error, ValueError, UnicodeDecodeError):
        return []
    if not isinstance(doc, dict) or doc.get("v") != STATE_VERSION:
        return []
    ids = doc.get("ids", [])
    return [HistoryEvent(ids[n], t, float(ts), None, m) for n, t, ts, m in doc.get("e", [])]


def merge_history(history, extra) -> list:
    """Multiset union keyed on (dish id, type, timestamp): history first, then
    the events `extra` holds more often than `history` does."""
    have = Counter((e.dish_id, e.type, e.timestamp) for e in history)
    out = list(history)
    for e in extra:
        k = (e.dish_id, e.type, e.timestamp)
        if have[k] > 0:
            have[k] -= 1
        else:
            out.append(e)
    return out


class BaselineSession:
    def __init__(self, engine: "BaselineEngine", ctx):
        self.engine = engine
        self.ctx = ctx
        core = engine.core
        c = engine.config
        self.history = merge_history(tuple(ctx.history), decode_state(ctx.user_state))
        prior = PriorModel(minute=int(ctx.local_minutes), weekday=int(ctx.weekday) + 1, month=int(ctx.month),
                           hemisphere=ctx.hemisphere, now=float(ctx.now), history=self.history,
                           temperature_c=ctx.temperature_c, core=core, c=c)
        allowed_ids = ctx.allowed
        allowed = [d in allowed_ids for d in core.ids]
        base = Base(core, prior, allowed, int(ctx.seed) & MASK, ctx.previous_opener,
                    engine.question_cap, engine.question_policy)
        self.state = SessionState(base)
        if ctx.mode == "instant":
            nxt = self.state.recommending_now()
            if nxt is not None:
                self.state = nxt
        self.feedback_events = []

    # ----------------------------------------------------------- protocol

    def step(self):
        return self.engine.to_interface(self.state.step)

    def detail(self) -> dict:
        """The current step in the Swift parity dump's shape (Dumper.stepJ)."""
        return self.state.step

    def answer(self, answer):
        option = answer.option_ids[0] if answer.option_ids else None
        nxt = self.state.answering(answer.question_id, option)
        if nxt is not None:
            self.state = nxt
        return self.step()

    def recommend_now(self):
        nxt = self.state.recommending_now()
        if nxt is not None:
            self.state = nxt
        return self.step()

    def refine(self, refinement):
        result = self.refine_detail(refinement.kind, refinement.dish_id)
        if result["type"] == "noImprovement":
            return NoImprovement(result["closest"])
        return self.step()

    def refine_detail(self, kind: str, dish_id=None) -> dict:
        """Refine and return the step dict; `kind` may be the harness name or
        the Swift Refinement.Kind raw value."""
        swift_kind = HARNESS_TO_SWIFT.get(kind, kind)
        if swift_kind not in HARNESS_TO_SWIFT.values():
            raise ValueError(f"unknown refinement {kind!r}")
        status, value = self.state.refining(swift_kind, dish_id)
        if status == "fail":
            return {"type": "noImprovement",
                    "closest": None if value is None else self.engine.core.ids[value]}
        self.state = value
        return self.state.step

    def feedback(self, event):
        self.feedback_events.append(event)

    def close(self):
        return encode_state(list(self.history) + self.feedback_events, float(self.ctx.now),
                            self.engine.config, self.engine.core.index_by_id)


class BaselineEngine:
    def __init__(self, catalogue, question_policy="eig", max_questions=None, config=None):
        if question_policy not in ("eig", "random"):
            raise ValueError("question_policy must be 'eig' or 'random'")
        self.config = config or EngineConfig()
        self.core = CatalogueIndex(catalogue, self.config)
        self.question_policy = question_policy
        self.question_cap = self.config.question_cap if max_questions is None else int(max_questions)
        name = "baseline"
        opts = []
        if question_policy != "eig":
            opts.append(f"policy={question_policy}")
        if max_questions is not None:
            opts.append(f"max_questions={self.question_cap}")
        self.name = name + ("[" + ",".join(opts) + "]" if opts else "")
        self._questions = {}

    def start(self, context) -> BaselineSession:
        return BaselineSession(self, context)

    def question(self, qid: str, option_ids) -> Question:
        key = (qid, tuple(option_ids))
        q = self._questions.get(key)
        if q is None:
            cq = self.core.questions[self.core.question_by_id[qid]]
            by_id = {o["id"]: o for o in cq.options}
            opts = tuple(Option(o["id"], o["label"], o["role"], o.get("match"))
                         for o in (by_id[x] for x in option_ids))
            q = Question(cq.id, cq.kind, cq.q.get("prompt", ""), opts, cq.axis)
            self._questions[key] = q
        return q

    def to_interface(self, step: dict):
        t = step["type"]
        if t == "ask":
            return Ask(self.question(step["question"], step["options"]), step["number"])
        if t == "recommend":
            def p(x):
                return Pick(x["id"], x["reason"], x["wildcard"])
            return Recommendation(p(step["primary"]), tuple(p(a) for a in step["alternatives"]), ())
        return NoDishes(NO_DISHES_MESSAGE)


def make_engine(catalogue, question_policy="eig", max_questions=None, **options):
    """The harness entry point. Options:
    question_policy: "eig" (the shipping planner) or "random" (a uniform draw
        among the legal plans, with the same seeded RNG and the same stop rule).
    max_questions: replaces EngineConfig.questionCap; 0 gives prior-only guided.
    config: an EngineConfig to replace the Swift defaults (for ablations)."""
    config = options.pop("config", None)
    if options:
        raise TypeError(f"unknown options {sorted(options)}")
    return BaselineEngine(catalogue, question_policy=question_policy, max_questions=max_questions, config=config)
