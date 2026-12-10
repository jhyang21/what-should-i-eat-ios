"""A stub engine: the smallest thing that meets the interface.

Guided mode asks one pair question of its own making, then recommends the
most popular allowed dishes that fit the answer, with alternatives from other
cuisines. Instant mode recommends at once. Copy this file to start a
prototype. It is a floor for the leaderboard, not a baseline.
"""
from __future__ import annotations

import random

from bench.interface import (Answer, Ask, NoDishes, NoImprovement, Option, Pick, Question,
                             Recommendation, Refinement)
from bench.match import dish_view, evaluate

LIGHT = {"attr": "rich", "table": [1, 0.9, 0.5, 0.1, 0]}
HEARTY = {"attr": "rich", "table": [0, 0.1, 0.5, 0.9, 1]}
OPENER = Question(
    id="stub_light_or_hearty", kind="pair", prompt="Light bite or something hearty?",
    options=(Option("a", "Light", "a", LIGHT), Option("b", "Hearty", "b", HEARTY),
             Option("either", "Either", "either")))


class StubSession:
    def __init__(self, engine, ctx):
        self.e, self.ctx = engine, ctx
        self.rng = random.Random(ctx.seed)
        self.weight = {i: engine.pop[i] for i in sorted(ctx.allowed)}
        self.excluded = set()
        self.current = None
        self.answered = ctx.mode == "instant"

    def step(self):
        if not self.answered and self.weight:
            return Ask(OPENER, 1)
        return self._recommend()

    def answer(self, a: Answer):
        if not self.answered:
            opt = next(o for o in OPENER.options if o.id == a.option_ids[0])
            if opt.match:
                for i in self.weight:
                    self.weight[i] *= 0.1 + evaluate(opt.match, self.e.view[i], self.e.fam)
            self.answered = True
        return self.step()

    def recommend_now(self):
        self.answered = True
        return self.step()

    def _recommend(self):
        live = [i for i in self.weight if i not in self.excluded]
        if not live:
            return NoDishes("nothing left")
        live.sort(key=lambda i: (-self.weight[i], i))
        primary = live[0]
        picks, seen = [], {self.e.cuisine[primary]}
        for i in live[1:]:
            if len(picks) == 3:
                break
            if self.e.cuisine[i] not in seen:
                picks.append(i)
                seen.add(self.e.cuisine[i])
        self.current = Recommendation(Pick(primary, "Popular right now"),
                                      tuple(Pick(i, "Something different") for i in picks))
        return self.current

    def refine(self, r: Refinement):
        target = r.dish_id or (self.current.primary.dish_id if self.current else None)
        if target is None:
            return NoImprovement(None)
        self.excluded.add(target)
        return self._recommend()

    def feedback(self, event):
        pass

    def close(self):
        return None


class StubEngine:
    name = "stub"

    def __init__(self, catalogue):
        self.fam = catalogue.cuisine_family
        self.view = {d["id"]: dish_view(d) for d in catalogue.dishes}
        self.pop = {d["id"]: d["popularity"] for d in catalogue.dishes}
        self.cuisine = {d["id"]: d["cuisines"][0] if d["cuisines"] else "" for d in catalogue.dishes}

    def start(self, ctx):
        return StubSession(self, ctx)


def make_engine(catalogue):
    return StubEngine(catalogue)
