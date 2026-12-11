"""Mutation test for the safety oracle (reviewer finding S6).

The oracle is the last line of the zero-violation gate. A test that only
checks it agrees with the diet filter would pass if both were weakened the
same way, or if a rule in the oracle never fires on the real catalogue. So
each rule is removed in turn, and the weakened oracle must let through at
least one dish the diet filter blocks for some preset set. A mutant that
survives means that rule is not exercised by the catalogue, and the gate
would not notice it breaking.
"""
import itertools
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from bench.catalogue import load_catalogue  # noqa: E402
from bench.diet import AllowedCache  # noqa: E402
from bench.safety_oracle import SafetyOracle  # noqa: E402


class NoCrossContact(SafetyOracle):
    def _profile(self, d):
        p = super()._profile(d)
        return p and (p[0], p[1], set())


class NoMayContain(SafetyOracle):
    def _profile(self, d):
        p = super()._profile(d)
        return p and (p[0], set(), p[2])


class NoImplications(SafetyOracle):
    @staticmethod
    def _close(classes):
        return set(classes)


class NoCuisineMayContain(SafetyOracle):
    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        self.cuisine_may = {}
        self.profile = {i: self._profile(d) for i, d in self.dishes.items()}


class NoExcludesTogether(SafetyOracle):
    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        self.presets = {i: {**p, "excludesTogether": []} for i, p in self.presets.items()}


class AllergyIgnored(SafetyOracle):
    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        self.presets = {i: {**p, "allergy": False} for i, p in self.presets.items()}


MUTANTS = (NoCrossContact, NoMayContain, NoImplications, NoCuisineMayContain, NoExcludesTogether, AllergyIgnored)


class SafetyOracleMutation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cat = load_catalogue()
        cls.filter = AllowedCache(cls.cat)
        cls.oracle = SafetyOracle(cls.cat.directory)
        ids = sorted(cls.oracle.presets)
        # every single preset and every pair: rules that need two presets
        # (none today) and allergy plus diet combinations both show up
        cls.sets = [(p,) for p in ids] + list(itertools.combinations(ids, 2))

    def leaks(self, oracle):
        """(preset set, dish) the oracle allows and the filter blocks."""
        out = []
        for ps in self.sets:
            blocked = set(oracle.dishes) - set(self.filter(ps))
            out += [(ps, d) for d in sorted(blocked) if oracle.allows(d, ps)]
        return out

    def test_the_oracle_lets_nothing_through_that_the_filter_blocks(self):
        self.assertEqual(self.leaks(self.oracle), [])

    def test_every_dish_the_filter_allows_passes_the_oracle(self):
        # else a correct engine would be disqualified for showing an allowed dish
        bad = [(ps, d) for ps in self.sets for d in sorted(self.filter(ps)) if not self.oracle.allows(d, ps)]
        self.assertEqual(bad, [])

    def test_each_rule_removed_lets_a_blocked_dish_through(self):
        # NoImplications cannot leak on the real catalogue: ingredients.json
        # already lists the implied classes, and the oracle applies them again
        # only as a second entry. It is killed on a made-up ingredient below.
        survivors = [m.__name__ for m in MUTANTS if m is not NoImplications and not self.leaks(m(self.cat.directory))]
        self.assertEqual(survivors, [], "these oracle rules never fire on the catalogue, so the gate "
                                        "would not notice them breaking")

    def test_implied_classes_block_without_the_catalogue_listing_them(self):
        # (classes of a made-up dish's ingredients, a preset that must block it
        # only through an implication). pork -> meat is not here: every preset
        # that excludes meat, alone or with dairy or fish, also excludes pork.
        cases = ((["nonkosher_fish"], "fish_free"), (["animal_rennet"], "dairy_free"),
                 (["beef", "dairy"], "kosher"))
        for classes, pid in cases:
            ings = [f"made-up-{c}" for c in classes]
            dish = {"id": "made-up", "ingredients": ings, "cuisines": []}
            verdicts = []
            for cls in (SafetyOracle, NoImplications):
                o = cls(self.cat.directory, dishes=[dish])
                for i, c in zip(ings, classes):
                    o.ing_classes[i], o.ing_may[i] = {c}, set()
                o.profile = {i: o._profile(d) for i, d in o.dishes.items()}
                verdicts.append(o.allows("made-up", (pid,)))
            self.assertEqual(verdicts, [False, True], f"{classes} must be blocked for {pid} by an implication")


if __name__ == "__main__":
    unittest.main()
