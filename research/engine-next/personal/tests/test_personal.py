"""Tests for the personal-engine prototype.

    python -I -B -m unittest discover -s research/engine-next/personal/tests
"""

from __future__ import annotations

import json
import os
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from wsie_personal import catalogue
from wsie_personal import events as ev
from wsie_personal.baseline import BaselineEngine
from wsie_personal.personal import PersonalEngine
from wsie_personal.rng import SplitMix64
from wsie_personal.simuser import Answerer

CAT = catalogue.load()


def life(cat, cuisine, sessions=12, start=2 * 1440 + 19 * 60):
    """A log where the person takes a dish of `cuisine` every evening."""
    pool = [i for i in range(cat.n) if cuisine in cat.cuisines_of[i]]
    hist = []
    for s in range(sessions):
        t = start + s * 1440
        d = pool[s % len(pool)]
        others = [(d + k * 37) % cat.n for k in (1, 2, 3)]
        for x in [d] + others:
            hist.append(ev.Event(x, ev.IMPRESSION, t, "dinner", "instant", s + 1))
        hist.append(ev.Event(d, ev.ACCEPTED, t + 1, "dinner", "instant", s + 1))
        hist.append(ev.Event(d, ev.EATEN, t + 90, "dinner", "instant", s + 1))
    return hist


class RngTest(unittest.TestCase):
    def test_splitmix64_reference(self):
        # Published SplitMix64 output for state 0.
        self.assertEqual(SplitMix64(0).next(), 0xE220A8397B1DCDAF)

    def test_next_int_in_range(self):
        r = SplitMix64(7)
        self.assertTrue(all(0 <= r.next_int(5) < 5 for _ in range(1000)))


class PersonalTest(unittest.TestCase):
    def test_deterministic(self):
        hist = life(CAT, "thai")
        now = hist[-1].t + 1440
        a = PersonalEngine(CAT).instant(now, hist, [True] * CAT.n, 99)
        b = PersonalEngine(CAT).instant(now, hist, [True] * CAT.n, 99)
        self.assertEqual(a.shown, b.shown)
        ans1 = Answerer(CAT, 10, 0.1, SplitMix64(5))
        ans2 = Answerer(CAT, 10, 0.1, SplitMix64(5))
        g1 = PersonalEngine(CAT).guided(now, hist, [True] * CAT.n, ans1, 3)
        g2 = PersonalEngine(CAT).guided(now, hist, [True] * CAT.n, ans2, 3)
        self.assertEqual(g1.shown, g2.shown)

    def test_incremental_equals_rebuild(self):
        hist = life(CAT, "korean", 10)
        for mix in (False, True):
            with self.subTest(mix=mix):
                e1 = PersonalEngine(CAT).with_config(mix=mix)
                for k in range(1, 11):
                    part = [x for x in hist if x.session <= k]
                    e1.prior(part[-1].t + 600, part)
                e2 = PersonalEngine(CAT).with_config(mix=mix)
                e2.prior(hist[-1].t + 600, hist)
                self.assertEqual(e1._state.mu, e2._state.mu)
                self.assertEqual(e1._state.var, e2._state.var)
                self.assertEqual(e1._state.w_learned, e2._state.w_learned)

    def test_empty_log_is_cold_start(self):
        e = PersonalEngine(CAT)
        hist = life(CAT, "korean", 10)
        e.prior(hist[-1].t + 600, hist)
        lp_after_reset, _ = e.prior(hist[-1].t + 600, [])
        lp_fresh, _ = PersonalEngine(CAT).prior(hist[-1].t + 600, [])
        self.assertEqual(lp_after_reset, lp_fresh)

    def test_learns_a_cuisine(self):
        hist = life(CAT, "ethiopian", 12)
        now = hist[-1].t + 1440
        e = PersonalEngine(CAT)
        lp, _ = e.prior(now, hist)
        lp0, _ = PersonalEngine(CAT).prior(now, [])
        idx = e.F.index["cuisine:ethiopian"]
        self.assertGreater(e._state.mu[idx], 0.3)
        mass = lambda lp: _mass(lp, [i for i in range(CAT.n) if "ethiopian" in CAT.cuisines_of[i]])
        self.assertGreater(mass(lp), 3 * mass(lp0))

    def test_diet_mask_respected(self):
        allowed = [i % 3 == 0 for i in range(CAT.n)]
        hist = life(CAT, "thai")
        now = hist[-1].t + 1440
        for seed in range(5):
            r = PersonalEngine(CAT).instant(now, hist, allowed, seed)
            self.assertTrue(all(allowed[d] for d in r.shown))
            g = PersonalEngine(CAT).guided(now, hist, allowed, Answerer(CAT, 0, 0.1, SplitMix64(seed)), seed)
            self.assertTrue(all(allowed[d] for d in g.shown))

    def test_four_distinct_dishes_and_a_reason(self):
        hist = life(CAT, "thai")
        now = hist[-1].t + 1440
        e = PersonalEngine(CAT)
        r = e.instant(now, hist, [True] * CAT.n, 1)
        self.assertEqual(len(set(r.shown)), 4)
        self.assertTrue(e.reason(now, r.primary))

    def test_state_is_small(self):
        hist = []
        for k, c in enumerate(["thai", "korean", "italian", "mexican", "indian"]):
            for x in life(CAT, c, 60, start=2 * 1440 + 19 * 60 + k * 61 * 1440):
                hist.append(ev.Event(x.dish, x.type, x.t, x.slot, x.mode, x.session + 100 * k))
        e = PersonalEngine(CAT)
        e.prior(hist[-1].t + 1440, hist)
        blob = json.dumps(e.export_state(), separators=(",", ":")).encode()
        self.assertLess(len(blob), 64 * 1024)

    def test_instant_step_time(self):
        hist = life(CAT, "thai", 60)
        now = hist[-1].t + 1440
        e = PersonalEngine(CAT)
        e.prior(now - 1, hist)  # fold once, as the app would at launch
        t0 = time.perf_counter()
        e.instant(now, hist, [True] * CAT.n, 1)
        ms = (time.perf_counter() - t0) * 1000
        # Python is ~30-100x slower than Swift; 150 ms here is well under 5 ms there.
        self.assertLess(ms, 150)


def noise_life(cat, sessions=40, start=2 * 1440 + 19 * 60):
    """A log where the pick among four shown dishes follows no taste."""
    rng = SplitMix64(11)
    hist = []
    for s in range(sessions):
        t = start + s * 1440
        shown = [rng.next_int(cat.n) for _ in range(4)]
        d = shown[rng.next_int(4)]
        for x in shown:
            hist.append(ev.Event(x, ev.IMPRESSION, t, "dinner", "instant", s + 1))
        hist.append(ev.Event(d, ev.ACCEPTED, t + 1, "dinner", "instant", s + 1))
    return hist


def mixed_engine():
    return PersonalEngine(CAT).with_config(mix=True)


class MixTest(unittest.TestCase):

    def test_cold_mix_is_the_cold_prior(self):
        now = 3 * 1440 + 12 * 60
        a, _ = mixed_engine().prior(now, [])
        b, _ = PersonalEngine(CAT).prior(now, [])
        diffs = [x - y for x, y in zip(a, b)]
        self.assertLess(max(diffs) - min(diffs), 1e-9)

    def test_trusts_a_clear_taste(self):
        hist = life(CAT, "thai", 30)
        e = mixed_engine()
        e.prior(hist[-1].t + 1440, hist)
        self.assertGreater(e._state.w_learned, 0.9)

    def test_distrusts_noise(self):
        hist = noise_life(CAT)
        e = mixed_engine()
        e.prior(hist[-1].t + 1440, hist)
        self.assertLess(e._state.w_learned, 0.5)


class BaselineTest(unittest.TestCase):
    def test_baseline_deterministic(self):
        hist = life(CAT, "thai")
        now = hist[-1].t + 1440
        a = BaselineEngine(CAT).instant(now, hist, [True] * CAT.n, 5)
        b = BaselineEngine(CAT).instant(now, hist, [True] * CAT.n, 5)
        self.assertEqual(a.shown, b.shown)


def _mass(lp, idx):
    import math

    mx = max(lp)
    w = [math.exp(x - mx) for x in lp]
    return sum(w[i] for i in idx) / sum(w)


if __name__ == "__main__":
    unittest.main()
