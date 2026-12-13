"""Tests for the mutant selection and spec checks in safety-mutants.py.

    python -I -B scripts/test_safety_mutants.py
"""

import importlib.util
import json
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("safety_mutants", os.path.join(HERE, "safety-mutants.py"))
sm = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(sm)

SPEC = {
    "skip": ["A"], "skipForData": [], "skipReasons": {"A": "why"},
    "equivalent": {"gone": "no test can see it"},
    "mutants": [
        {"id": "m1", "file": "Sources/DishEngine/Restrictions.swift", "find": "a", "replace": "b"},
        {"id": "m2", "file": "Sources/DishCatalogue/DietModel.swift", "find": "a", "replace": "b"},
        {"id": "m3", "file": "Catalogue/enums.json", "find": "a", "replace": "b"},
    ],
}


def ids(ms):
    return [m["id"] for m in ms]


class SelectTests(unittest.TestCase):
    def test_all_by_default(self):
        self.assertEqual(ids(sm.select(SPEC)), ["m1", "m2", "m3"])

    def test_touching_repo_and_package_paths(self):
        for p in ["Packages/WSIEKit/Sources/DishEngine/Restrictions.swift",
                  "Sources/DishEngine/Restrictions.swift",
                  "Packages\\WSIEKit\\Sources\\DishEngine\\Restrictions.swift",
                  "./Sources/DishEngine/Restrictions.swift"]:
            self.assertEqual(ids(sm.select(SPEC, touching=[p])), ["m1"], p)

    def test_touching_folder(self):
        for p in ["Packages/WSIEKit/Sources/", "Packages/WSIEKit/Sources", "Sources", "Sources/"]:
            self.assertEqual(ids(sm.select(SPEC, touching=[p])), ["m1", "m2"], p)
        self.assertEqual(ids(sm.select(SPEC, touching=["Catalogue"])), ["m3"])
        for p in ["Packages/WSIEKit", "Packages/WSIEKit/", ".", "./"]:
            self.assertEqual(ids(sm.select(SPEC, touching=[p])), ["m1", "m2", "m3"], p)

    def test_empty_flag_is_an_error_not_a_full_run(self):
        for kw in [{"touching": []}, {"only": []}]:
            with self.assertRaises(ValueError):
                sm.select(SPEC, **kw)

    def test_touching_is_not_a_name_prefix(self):
        self.assertEqual(ids(sm.select(SPEC, touching=["Sources/DishEngine/Restrictions"])), [])
        self.assertEqual(ids(sm.select(SPEC, touching=["Sources/Dish"])), [])

    def test_untouched_files_select_nothing(self):
        self.assertEqual(ids(sm.select(SPEC, touching=["docs/engine-spec.md", "README.md"])), [])

    def test_only_and_touching_intersect(self):
        self.assertEqual(ids(sm.select(SPEC, only=["m1", "m2"], touching=["Sources/DishCatalogue"])), ["m2"])

    def test_unknown_only_id_fails(self):
        with self.assertRaises(ValueError):
            sm.select(SPEC, only=["m9"])


class CheckSpecTests(unittest.TestCase):
    def test_sound_spec(self):
        self.assertEqual(sm.check_spec(SPEC), [])

    def test_the_shipped_spec_is_sound(self):
        with open(os.path.join(sm.PKG, "safety-mutants.json"), encoding="utf-8") as f:
            self.assertEqual(sm.check_spec(json.load(f)), [])

    def test_equivalent_needs_a_reason_and_no_live_mutant(self):
        bad = dict(SPEC, equivalent={"m1": "", "x": ""})
        problems = sm.check_spec(bad)
        self.assertIn("equivalent m1 has no reason", problems)
        self.assertIn("m1 is both a mutant and equivalent", problems)
        self.assertIn("equivalent x has no reason", problems)

    def test_skip_needs_a_reason(self):
        self.assertIn("skips without a reason in skipReasons: ['A']", sm.check_spec(dict(SPEC, skipReasons={})))

    def test_stale_mutants_are_named(self):
        files = {"Sources/DishEngine/Restrictions.swift": "a\r\nx",   # m1: "a" once, CRLF
                 "Sources/DishCatalogue/DietModel.swift": "b only",  # m2: applied, find gone
                 "Catalogue/enums.json": "a a"}                      # m3: find twice
        problems = sm.stale(SPEC, files.__getitem__)
        self.assertEqual(problems, [
            "m2 is still applied in Sources/DishCatalogue/DietModel.swift; restore the file first",
            "m3: find occurs 2 times in Catalogue/enums.json"])
        files["Catalogue/enums.json"] = "zzz"
        self.assertIn("m3: find occurs 0 times in Catalogue/enums.json", sm.stale(SPEC, files.__getitem__))

    def test_multiline_find_matches_crlf_files(self):
        spec = dict(SPEC, mutants=[{"id": "m", "file": "f", "find": "a\nb", "replace": "c"}])
        self.assertEqual(sm.stale(spec, {"f": "x\r\na\r\nb"}.__getitem__), [])

    def test_shipped_mutants_are_not_stale(self):
        with open(os.path.join(sm.PKG, "safety-mutants.json"), encoding="utf-8") as f:
            spec = json.load(f)

        def read(file):
            with open(os.path.join(sm.PKG, file), encoding="utf-8", newline="") as f:
                return f.read()
        self.assertEqual(sm.stale(spec, read), [])

    def test_lock_restores_a_killed_run(self):
        import tempfile
        with tempfile.TemporaryDirectory() as pkg:
            os.makedirs(os.path.join(pkg, "Sources"))
            src = os.path.join(pkg, "Sources", "x.swift")
            with open(src, "w", encoding="utf-8", newline="") as f:
                f.write("mutated\r\n")
            lock = os.path.join(pkg, ".safety-mutant.lock")
            self.assertIsNone(sm.restore(lock, pkg))
            sm.write_lock(lock, {"id": "m1", "file": "Sources/x.swift"}, "original\r\n")
            self.assertEqual(sm.restore(lock, pkg), "m1")
            with open(src, encoding="utf-8", newline="") as f:
                self.assertEqual(f.read(), "original\r\n")
            self.assertFalse(os.path.exists(lock))
            self.assertFalse(os.path.exists(lock + ".tmp"))

    def test_half_written_lock_blocks_a_run_and_restore_removes_it(self):
        import tempfile
        with tempfile.TemporaryDirectory() as pkg:
            lock = os.path.join(pkg, ".safety-mutant.lock")
            self.assertIsNone(sm.leftover(lock))
            with open(lock + ".tmp", "w", encoding="utf-8") as f:
                f.write('{"id": "m1", "fi')
            self.assertIn(".safety-mutant.lock.tmp exists", sm.leftover(lock))
            self.assertIsNone(sm.restore(lock, pkg))
            self.assertFalse(os.path.exists(lock + ".tmp"))
            self.assertIsNone(sm.leftover(lock))
            sm.write_lock(lock, {"id": "m1", "file": "x.swift"}, "o")
            self.assertIn(".safety-mutant.lock exists", sm.leftover(lock))

    def test_unreadable_lock_says_what_to_do(self):
        import tempfile
        with tempfile.TemporaryDirectory() as pkg:
            lock = os.path.join(pkg, ".safety-mutant.lock")
            for torn in ('{"id": "m1", "file": "Sources/x.sw', '{"id": "m1"}', "[]"):
                with open(lock, "w", encoding="utf-8") as f:
                    f.write(torn)
                with self.assertRaises(sm.LockError) as cm:
                    sm.restore(lock, pkg)
                self.assertIn("git diff", str(cm.exception))
                self.assertIn("delete the lock by hand", str(cm.exception))
                self.assertTrue(os.path.exists(lock))

    def test_duplicate_ids(self):
        bad = dict(SPEC, mutants=SPEC["mutants"] + SPEC["mutants"][:1])
        self.assertIn("duplicate mutant ids", sm.check_spec(bad))


if __name__ == "__main__":
    unittest.main()
