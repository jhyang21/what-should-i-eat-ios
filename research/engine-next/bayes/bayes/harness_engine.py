"""The bayes engine behind the harness interface (bench/interface.py v1).

    from bayes.harness_engine import make_engine          # recommended design
    from bayes.harness_engine import make_engine_with      # any NextConfig

The harness computes `context.allowed` (the fixed diet filter); the engine
uses it as given and returns only those dishes. Questions are built from the
bank (bank options as authored), run-time grids (one `in` leaf per option)
and dish pictures (`dish_pick`, one dish per option). Reasons are templates
over the answers the primary fits.
"""
from __future__ import annotations

import math
from dataclasses import replace

from bench.interface import (Answer, Ask, NoDishes, NoImprovement, Option, Pick, Question,
                             Recommendation, Refinement)

from .baseline import Shared
from .catalogue import Catalogue, Dish
from .context import Context as BContext
from .engine_next import NextConfig, NextEngine

# The design REPORT.md recommends. Change it only with the report.
# The bet (see the report): cuisine/format grids chosen by slate value per second,
# the would-be slate shown as dish cards, and a stop rule that asks only while a
# question buys at least 0.02 slate value per second. Provisional until the
# harness persona truth lands.
RECOMMENDED = NextConfig(name="bayes", grid_cuisine=True, grid_format=True, cards=4,
                         slate="mmr", value_per_second=0.02)

FORMAT_LABELS = {
    "bowl": "A bowl", "noodles": "Noodles", "noodle_soup": "Noodle soup", "soup": "Soup",
    "rice": "Rice dish", "handheld": "Something handheld", "plate": "A plated meal",
    "salad": "Salad", "bread": "Bread", "shareable": "Small plates to share",
    "pastry": "Pastry or sweet", "drink": "A drink",
}
DIRECTIONS = {"lighter": ("rich", -1), "cheaper": ("price", -1), "less_spicy": ("spice", -1), "warmer": ("temp", 1)}


def to_catalogue(bc) -> Catalogue:
    dishes = [Dish.from_json(d) for d in bc.dishes]
    labels = {c["id"]: c["label"] for c in bc.enums.get("cuisines", [])}
    return Catalogue(sorted(dishes, key=lambda d: d.id), bc.enums["attributes"], dict(bc.cuisine_family),
                     labels, bc.questions, bc.enums)


class BayesSession:
    def __init__(self, engine: "BayesEngine", ctx):
        self.e = engine
        self.ctx = ctx
        cat = engine.cat
        bctx = BContext(minute=ctx.local_minutes, weekday=ctx.weekday + 1, month=ctx.month,
                        hemisphere=ctx.hemisphere, presets=tuple(ctx.presets))
        self.ok = [d.id in ctx.allowed for d in cat.dishes]
        self.excluded: set[int] = set()
        self.current: Recommendation | None = None
        self.number = 0
        if not any(self.ok):
            self.st = None
            return
        self.st = engine.core.start(bctx, ctx.seed & ((1 << 64) - 1), ok=self.ok, ask=ctx.mode != "instant")
        self._question = None

    # -- interface ------------------------------------------------------------
    def step(self):
        if self.st is None:
            return NoDishes("No dish fits these diet settings.")
        if self.st.pending is not None:
            if self._question is None:
                self.number += 1
                self._question = self._build(self.st.pending)
            return Ask(self._question, self.number)
        if self.current is None:
            self.current = self._recommend()
        return self.current

    def answer(self, a: Answer):
        q = self._question
        if self.st is None or self.st.pending is None or q is None or a.question_id != q.id:
            return self.step()
        k = [o.id for o in q.options].index(a.option_ids[0])
        self._question = None
        self.e.core.answer(self.st, k)
        return self.step()

    def recommend_now(self):
        if self.st is not None:
            self.st.pending = None
            self.st.done = True
            self._question = None
        return self.step()

    def refine(self, r: Refinement):
        if self.current is None:
            self.step()
        if not isinstance(self.current, Recommendation):
            return NoDishes("Nothing to refine.")
        cat = self.e.cat
        idx = self.e.index
        target = idx[r.dish_id or self.current.primary.dish_id]
        st = self.st
        if r.kind == "not_this":
            self.excluded.add(target)
        elif r.kind == "more_like":
            sim = self.e.shared.sim
            for i in st.cand:
                st.logw[i] += 4.0 * (sim[target][i] - 0.5)
            self.excluded.add(target)
        else:
            attr, sign = DIRECTIONS[r.kind]
            base = cat.dishes[target].attr.get(attr, 0)
            better = [i for i in st.cand if i not in self.excluded
                      and sign * (cat.dishes[i].attr.get(attr, 0) - base) > 0]
            if not better:
                return NoImprovement(cat.dishes[target].id)
            keep = set(better)
            for i in st.cand:
                if i not in keep:
                    self.excluded.add(i)
        self.current = self._recommend()
        return self.current

    def feedback(self, event):
        return None

    def close(self):
        return None

    # -- building questions -------------------------------------------------------
    def _build(self, asked) -> Question:
        cat = self.e.cat
        if asked.kind == "cards":
            opts = tuple(Option(cat.dishes[i].id, cat.dishes[i].name[:60], "choice",
                                {"dishes": [cat.dishes[i].id]}) for i in asked.cards)
            opts += (Option("none", "None of these", "none"),)
            return Question(f"cards_{self.number}", "dish_pick", "Which of these looks best?", opts, "dish")
        q = asked.cq
        if q.id in self.e.bank:                     # an authored question: options as written
            src = self.e.bank[q.id]
            out = []
            for k in asked.options:
                o = src["options"][k]
                out.append(Option(o["id"], o.get("label") or o["id"], o["role"], o.get("match")))
            return Question(q.id, q.kind, src.get("prompt", q.id), tuple(out), q.axis)
        # run-time grid over cuisine or format
        out = []
        for k in asked.options:
            if q.roles[k] == "surprise":
                out.append(Option("surprise", "Something else", "surprise"))
            else:
                v = q.option_ids[k]
                label = cat.cuisine_labels.get(v, v) if q.id == "grid_cuisine" else FORMAT_LABELS.get(v, v)
                out.append(Option(v, label, "choice", q.exprs[k]))
        prompt = "Which cuisine sounds good?" if q.id == "grid_cuisine" else "What kind of dish?"
        return Question(q.id, q.kind, prompt, tuple(out), q.axis)

    # -- recommendation and reasons -------------------------------------------------
    def _recommend(self):
        st = self.st
        core = self.e.core
        cand = [i for i in st.cand if i not in self.excluded]
        if not cand:
            return NoDishes("Nothing left after those changes.")
        p = [0.0] * core.s.n
        mx = max(st.logw[i] for i in cand)
        for i in cand:
            p[i] = math.exp(st.logw[i] - mx)
        if core.cfg.slate == "mmr":
            slate = core.recommend(replace(st, cand=cand))[:4]
        else:
            _, slate = core.value(p, cand)
        if len(slate) < min(4, len(cand)):            # top up from the posterior (zero-mass corner cases)
            rest = sorted((i for i in cand if i not in slate), key=lambda i: (-p[i], i))
            slate += rest[: min(4, len(cand)) - len(slate)]
        cat = self.e.cat
        picks = [Pick(cat.dishes[i].id, self._reason(i, first=(k == 0))) for k, i in enumerate(slate)]
        return Recommendation(picks[0], tuple(picks[1:4]))

    def _reason(self, i: int, first: bool) -> str:
        cat = self.e.cat
        d = cat.dishes[i]
        said = []
        for asked, k in self.st.asked:
            if asked.kind == "cards":
                if k < len(asked.cards) and asked.cards[k] == i:
                    said.append("you picked it")
                elif k < len(asked.cards) and self.e.shared.sim[asked.cards[k]][i] >= 0.7:
                    said.append(f"close to {cat.dishes[asked.cards[k]].name}")
                continue
            q = asked.cq
            j = asked.options[k]
            if q.match[j] is None or q.match[j][i] < 0.5:
                continue
            phrase = q.phrases[j] if q.phrases[j] else (
                cat.cuisine_labels.get(q.option_ids[j], None) if q.id == "grid_cuisine"
                else FORMAT_LABELS.get(q.option_ids[j], "").lower() if q.id == "grid_format" else None)
            if phrase:
                said.append(phrase)
        if said:
            return ("Fits " if first else "Also fits ") + ", ".join(dict.fromkeys(said[:3]))
        return "A good fit for this time of day" if first else "Something different"


class BayesEngine:
    def __init__(self, bc, cfg: NextConfig = RECOMMENDED):
        self.name = cfg.name
        self.cat = to_catalogue(bc)
        self.shared = Shared(self.cat)
        self.core = NextEngine(self.shared, cfg)
        self.index = {d.id: k for k, d in enumerate(self.cat.dishes)}
        self.bank = {q["id"]: q for q in bc.questions}

    def start(self, context) -> BayesSession:
        return BayesSession(self, context)


def make_engine(catalogue) -> BayesEngine:
    return BayesEngine(catalogue, RECOMMENDED)


def make_engine_with(cfg: NextConfig):
    return lambda catalogue: BayesEngine(catalogue, cfg)
