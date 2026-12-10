"""The embedding engine behind the shared bench interface (bench/interface.py v1).

`make_engine(catalogue)` builds the views once per catalogue; `start(context)`
runs one session: dish cards (and, if enabled, attribute questions) chosen
by expected information per second, then a covering slate of four.

The diet filter is the bench's: the session only ever sees
`context.allowed` and never widens it.
"""
import json
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)  # research/engine-next
for p in (HERE, ROOT):
    if p not in sys.path:
        sys.path.insert(0, p)

from bench.interface import (Answer, Ask, NoDishes, NoImprovement, Option, Pick, Question,  # noqa: E402
                             Recommendation, Refinement)
from bench.match import dish_view, evaluate  # noqa: E402

import catalogue as catmod  # noqa: E402
import elicit  # noqa: E402
import reason as reasons  # noqa: E402
import space  # noqa: E402
import views as viewmod  # noqa: E402

DAY = 86400.0

# History weights and decays. Owner: this prototype. Stated before any run;
# removal condition: fitted on beta event logs.
EVENT_WEIGHT = {"accepted": 1.0, "confirmedEaten": 1.0, "saved": 0.7, "directions": 0.5,
                "rejected": -0.7, "impression": -0.1}
HISTORY_HALF_LIFE_DAYS = 30.0
HISTORY_GAIN = 1.5
HISTORY_CLIP = 2.0
REPEAT_PENALTY = 1.5          # same dish taken in the last days, decays over 10 days
SHOWN_PENALTY = 0.5           # shown and not acted on in the last 12 hours
VIEW_MEMORY = 10              # sessions the stored view weights average over

_BUILD_CACHE = {}


def slot_of(minutes, weekday):
    h = minutes / 60.0
    if 5 <= h < 10:
        return "breakfast"
    if 10 <= h < 12 and weekday in (0, 6):
        return "brunch"
    if 10 <= h < 14.5:
        return "lunch"
    if 14.5 <= h < 17:
        return "afternoon"
    if 17 <= h < 21.5:
        return "dinner"
    return "late"


def _sparse(R, top):
    """Rank rows with only the top share kept; every lower rank becomes the
    mean of the dropped range, which is what a top-k neighbour list gives."""
    if top >= 1.0:
        return R
    cut = 1.0 - top
    low = cut / 2
    return [[x if x >= cut else low for x in row] for row in R]


class EmbedEngine:
    def __init__(self, bench_catalogue, config=None, name="embed"):
        self.name = name
        self.c = config or elicit.Config()
        self.cat = catmod.from_bench(bench_catalogue)
        key = (tuple(d["id"] for d in self.cat.dishes), self.c.views)
        if key not in _BUILD_CACHE:
            blocks = space.block_features(self.cat)
            built = viewmod.build(self.cat, tuple(dict.fromkeys(("whole",) + self.c.views)), blocks)
            _BUILD_CACHE[key] = built
        built = _BUILD_CACHE[key]
        self.S_whole = built["whole"][0]
        self.model = elicit.Model([_sparse(built[v][1], self.c.sparse_top) for v in self.c.views],
                                  self._bank(bench_catalogue),
                                  [elicit.word_count(d["name"][:60]) for d in self.cat.dishes])
        self.ids = [d["id"] for d in self.cat.dishes]
        self.cuisine_of = [d["cuisines"][0] if d["cuisines"] else "" for d in self.cat.dishes]
        self.ing_names = {i: x.get("name", i) for i, x in self.cat.ingredients.items()}
        docs = [d.get("ingredients", []) for d in self.cat.dishes]
        self.idf = space._idf(docs)

    def _bank(self, bc):
        if not self.c.use_bank:
            return []
        fam = bc.cuisine_family
        vs = [dish_view(d) for d in self.cat.dishes]
        out = []
        for q in bc.questions:
            opts = [(o["id"], o["label"], o["role"], o.get("match")) for o in q["options"]]
            table = {o[0]: [evaluate(o[3], v, fam) for v in vs] for o in opts
                     if o[2] not in elicit.NEUTRAL and o[3] is not None}
            out.append(elicit.BankQuestion(q["id"], q["kind"], q["prompt"], opts, table))
        return out

    def start(self, ctx):
        return Session(self, ctx)


class Session:
    def __init__(self, e, ctx):
        self.e, self.ctx, self.c = e, ctx, e.c
        index = e.cat.index
        self.allowed = sorted(index[i] for i in ctx.allowed if i in index)
        self.slot = slot_of(ctx.local_minutes, ctx.weekday)
        self.view_prior = self._load_state(ctx.user_state)
        self.post = None
        if self.allowed:
            self.post = elicit.Posterior(self.allowed, len(self.c.views), self._logprior(),
                                         [math.log(max(x, 1e-6)) for x in self.view_prior])
        self.recent_cuisines = self._recent_cuisines()
        self.shown, self.asked_bank, self.picked = set(), set(), []
        self.n_asked = 0
        self.current_q = None          # (Question, kind, payload)
        self.rec = None
        self.slate = []
        self.done = ctx.mode == "instant"
        self._step = None

    # ---------------------------------------------------------------- prior
    def _logprior(self):
        e, ctx = self.e, self.ctx
        out = []
        personal = self._personal()
        for t in self.allowed:
            d = e.cat.dishes[t]
            lp = math.log(max(d.get("popularity", 0.5), 0.02))
            lp += 0.5 * math.log(max(d.get("availability", 3), 1) / 5)
            lp += math.log(max(d.get("slots", {}).get(self.slot, 0.0), 0.05))
            lp += math.log(max(d.get("seasons", {}).get(ctx.season, 1.0), 0.05))
            lp += personal.get(t, 0.0)
            out.append(lp)
        return out

    def _personal(self):
        e, ctx = self.e, self.ctx
        idx = e.cat.index
        evs = [(idx[h.dish_id], h) for h in ctx.history if h.dish_id in idx]
        if not evs:
            return {}
        bonus = {}
        for t in self.allowed:
            s = 0.0
            for k, h in evs:
                w = EVENT_WEIGHT.get(h.type, 0.0)
                if w:
                    age = max(ctx.now - h.timestamp, 0.0) / DAY
                    s += w * 0.5 ** (age / HISTORY_HALF_LIFE_DAYS) * e.S_whole[k][t]
            bonus[t] = max(-HISTORY_CLIP, min(HISTORY_CLIP, HISTORY_GAIN * s))
        for k, h in evs:
            age = max(ctx.now - h.timestamp, 0.0) / DAY
            if h.type in ("accepted", "confirmedEaten"):
                bonus[k] = bonus.get(k, 0.0) - REPEAT_PENALTY * math.exp(-age / 10)
            elif h.type == "impression" and age < 0.5:
                bonus[k] = bonus.get(k, 0.0) - SHOWN_PENALTY
        return bonus

    def _recent_cuisines(self):
        e, ctx = self.e, self.ctx
        out = set()
        for h in ctx.history:
            if h.type in ("accepted", "confirmedEaten") and h.dish_id in e.cat.index \
                    and ctx.now - h.timestamp < 30 * DAY:
                out.add(e.cuisine_of[e.cat.index[h.dish_id]])
        return frozenset(out)

    def _load_state(self, blob):
        n = len(self.c.views)
        flat = [1.0 / n] * n
        if not blob:
            return flat
        try:
            st = json.loads(blob.decode("utf-8"))
            if st.get("views_order") != list(self.c.views):
                return flat
            mixed = [0.5 * a + 0.5 * max(float(b), 0.0) for a, b in zip(flat, st["views"])]
            z = sum(mixed)
            return [x / z for x in mixed] if len(mixed) == n and z > 0 else flat
        except (ValueError, KeyError, TypeError):
            return flat

    # ---------------------------------------------------------------- steps
    def step(self):
        if self._step is None:
            self._step = self._next()
        return self._step

    def _next(self):
        if not self.allowed or self.post is None:
            return NoDishes("No dish passes the chosen diet filters.")
        if self.done:
            return self._recommend()
        c = self.c
        if self.n_asked >= c.max_queries:
            return self._recommend()
        q = elicit.choose_question(self.post, self.e.model, c, self.shown, self.asked_bank,
                                   step_seed=self.ctx.seed * 1_000_003 + self.n_asked)
        if q is None:
            return self._recommend()
        if self.n_asked >= c.min_queries:
            _, _, cov = elicit.build_slate(self.post, self.e.model, c, self.e.cuisine_of, self.recent_cuisines)
            if cov >= c.stop_coverage or q[0] < c.stop_bits_per_s:
                return self._recommend()
        self.n_asked += 1
        question = self._question(q[1], q[2])
        self.current_q = (question, q[1], q[2])
        return Ask(question, self.n_asked)

    def _question(self, kind, payload):
        if kind == "dish_pick":
            opts = tuple(Option(f"c{i}", self.e.cat.dishes[d]["name"][:60], "choice",
                                {"dishes": [self.e.ids[d]]}) for i, d in enumerate(payload))
            opts += (Option("none", elicit.CARD_NONE_LABEL, "none"),)
            return Question(f"embed_cards_{self.n_asked}", "dish_pick", elicit.CARD_PROMPT, opts,
                            axis="cards")
        q = payload
        return Question(q.id, q.kind, q.prompt, tuple(Option(o[0], o[1], o[2], o[3]) for o in q.options),
                        axis="bank")

    def answer(self, a: Answer):
        if self.current_q is None or a.question_id != self.current_q[0].id:
            raise ValueError("answer does not match the question asked")
        question, kind, payload = self.current_q
        oid = a.option_ids[0]
        if kind == "dish_pick":
            n = len(payload)
            if oid == "none":
                outcome = n
            elif oid.startswith("c"):
                outcome = int(oid[1:])
            else:
                outcome = None
            elicit.update_cards(self.post, self.e.model, self.c, payload, outcome)
            self.shown.update(payload)
            if outcome is not None and outcome < n:
                self.picked.append(payload[outcome])
        else:
            elicit.update_bank(self.post, self.c, payload, oid)
            self.asked_bank.add(payload.id)
        self.current_q = None
        self._step = None
        return self.step()

    def recommend_now(self):
        self.done = True
        self.current_q = None
        self._step = None
        return self.step()

    # ------------------------------------------------------------ recommend
    def _recommend(self, keep=None):
        self.done = True
        self.current_q = None
        e, c = self.e, self.c
        slate, wild, _ = elicit.build_slate(self.post, e.model, c, e.cuisine_of, self.recent_cuisines, keep=keep)
        if not slate:
            return NoDishes("Nothing left after the changes asked for.")
        self.slate = slate
        vm = self.post.view_mass()
        view = c.views[max(range(len(vm)), key=lambda v: (vm[v], -v))]
        vi = c.views.index(view)
        R = e.model.R[vi]
        picks = []
        for d in slate:
            ordered = sorted(self.picked, key=lambda p: (-R[p][d], p))
            text = reasons.reason(e.cat.dishes[d], view, [e.cat.dishes[p] for p in ordered], e.cat,
                                  e.ing_names, e.idf, self.slot)
            picks.append(Pick(e.ids[d], text, d == wild))
        self.rec = Recommendation(picks[0], tuple(picks[1:]))
        self._step = self.rec
        return self.rec

    def refine(self, r: Refinement):
        if self.rec is None:
            raise ValueError("refine comes after a recommendation")
        e = self.e
        target = e.cat.index[r.dish_id] if r.dish_id else self.slate[0]
        if r.kind == "not_this":
            self.post.kill(target)
            return self._recommend()
        if r.kind == "more_like":
            cards = list(self.slate)
            if target not in cards:
                cards = [target] + cards[:3]
            elicit.update_cards(self.post, e.model, self.c, cards, cards.index(target))
            self.picked.append(target)
            return self._recommend()
        axis = {"lighter": ("rich", -1), "cheaper": ("price", -1), "less_spicy": ("spice", -1),
                "warmer": ("temp", 1)}[r.kind]
        ref = e.cat.dishes[target]["attr"].get(axis[0], 0)

        def better(t):
            return axis[1] * (e.cat.dishes[t]["attr"].get(axis[0], 0) - ref) > 0
        if not any(better(t) for t in self.allowed if t not in self.post.dead):
            return NoImprovement(e.ids[target])
        return self._recommend(keep=better)

    def feedback(self, event):
        if event.type == "rejected" and event.dish_id in self.e.cat.index and self.post is not None:
            self.post.kill(self.e.cat.index[event.dish_id])

    def close(self):
        if self.post is None:
            return self.ctx.user_state
        n = 0
        old = [1.0 / len(self.c.views)] * len(self.c.views)
        if self.ctx.user_state:
            try:
                st = json.loads(self.ctx.user_state.decode("utf-8"))
                if st.get("views_order") == list(self.c.views):
                    old, n = st["views"], st["n"]
            except (ValueError, KeyError, TypeError):
                pass
        if self.n_asked == 0:
            return json.dumps({"views_order": list(self.c.views), "views": old, "n": n}).encode("utf-8")
        vm = self.post.view_mass()
        k = min(n, VIEW_MEMORY - 1)
        new = [(k * a + b) / (k + 1) for a, b in zip(old, vm)]
        return json.dumps({"views_order": list(self.c.views), "views": [round(x, 4) for x in new],
                           "n": n + 1}).encode("utf-8")


def make_engine(catalogue, config=None, name="embed"):
    return EmbedEngine(catalogue, config, name)
