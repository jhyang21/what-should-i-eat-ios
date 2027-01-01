"""Tests for the mutant selection, shards and spec checks in safety-mutants.py,
and for the nightly report (mutant-report.py).

    python -I -B scripts/test_safety_mutants.py
"""

import contextlib
import importlib.util
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("safety_mutants", os.path.join(HERE, "safety-mutants.py"))
sm = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(sm)

SPEC = {
    "skip": ["A"], "skipForData": [], "skipReasons": {"A": "why"},
    "equivalent": {"gone": "no test can see it"},
    "nightly": {"shards": 2, "timeoutMinutes": 40, "secondsPerMutant": 100, "startupSeconds": 100,
                "slowMutants": {}, "runnerMargin": 0.3, "runnerMarginWhy": "w", "why": "w", "refresh": "w"},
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
        self.assertEqual(sm.check_spec(shipped()), [])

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
        spec = shipped()

        def read(file):
            with open(os.path.join(sm.PKG, file), encoding="utf-8", newline="") as f:
                return f.read()
        self.assertEqual(sm.stale(spec, read), [])

    def test_lock_restores_a_killed_run(self):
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


_rspec = importlib.util.spec_from_file_location("mutant_report", os.path.join(HERE, "mutant-report.py"))
mr = importlib.util.module_from_spec(_rspec)
_rspec.loader.exec_module(mr)
ms = mr.mutant_shards


def shipped():
    return sm.strict_json.read(os.path.join(sm.PKG, "safety-mutants.json"))


class ShardTests(unittest.TestCase):
    def test_every_mutant_lands_in_exactly_one_shard(self):
        spec = shipped()
        every = ids(spec["mutants"])
        for n in range(1, len(every) + 2):
            got = [i for k in range(1, n + 1) for i in ids(sm.shard(spec["mutants"], k, n, spec["nightly"]))]
            self.assertEqual(sorted(got), sorted(every), n)

    def test_a_touched_set_splits_into_shards(self):
        spec = shipped()
        touched = sm.select(spec, touching=["Sources/DishEngine/Restrictions.swift"])
        self.assertGreater(len(touched), 4)
        got = [i for k in range(1, 5) for i in ids(sm.shard(touched, *sm.parse_shard(f"{k}/4", 99), spec["nightly"]))]
        self.assertEqual(sorted(got), sorted(ids(touched)))
        self.assertEqual(sm.parse_shard("2", 4), (2, 4))
        self.assertEqual(sm.parse_shard("2/3", 4), (2, 3))
        for bad in ("x", "2/", "/3", "2/x"):
            with self.assertRaises(ValueError, msg=bad):
                sm.parse_shard(bad, 4)

    def test_stored_nights_that_do_not_read_stop_the_run_before_any_test(self):
        with tempfile.TemporaryDirectory() as d:
            nights = Path(d, "nights.json")
            nights.write_text('{"1": [], "1": []}', encoding="utf-8")
            with (mock.patch.object(ms, "NIGHTS", nights), mock.patch.object(sys, "argv", ["x", "--touching", "Sources"]),
                  mock.patch.object(sm, "run_tests") as run, self.assertRaisesRegex(ValueError, "repeated key '1'")):
                sm.main()
            run.assert_not_called()

    def test_an_empty_shard_still_writes_a_finished_file(self):
        """Fewer touched mutants than shards: a shard with nothing to run
        writes a finished, empty result file, so it never reads as "did not
        finish". The selection is empty, so no Swift runs."""
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "mutants-99.json")
            r = subprocess.run([sys.executable, "-I", "-B", os.path.join(HERE, "safety-mutants.py"),
                                "--touching", "Sources/DishEngine/Restrictions.swift", "--shard", "99/99",
                                "--out", out], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn("shard 99/99 has no mutant", r.stdout)
            with open(out, encoding="utf-8") as f:
                got = json.load(f)
            self.assertEqual((got["finished"], got["results"]), (True, []))

    def test_a_shard_outside_the_count_is_an_error(self):
        for k in (0, 4):
            with self.assertRaises(ValueError):
                sm.shard(SPEC["mutants"], k, 3, SPEC["nightly"])

    def test_plan_comes_from_the_nightly_entry(self):
        self.assertEqual(sm.nightly_plan({"nightly": {"shards": 3, "timeoutMinutes": 40}}),
                         ['run=true', 'shards=[1, 2, 3]', 'timeout=40', 'jobTimeout=55'])

    def test_a_night_is_skipped_only_when_main_has_not_moved(self):
        head, other = "a" * 40, "b" * 40
        self.assertFalse(sm.nightly_runs("schedule", head, head))
        self.assertTrue(sm.nightly_runs("schedule", head, other))
        # No successful run yet, or the lookup failed: run.
        self.assertTrue(sm.nightly_runs("schedule", head, ""))
        self.assertTrue(sm.nightly_runs("workflow_dispatch", head, head))
        self.assertEqual(sm.nightly_plan({"nightly": {"shards": 1, "timeoutMinutes": 9}}, "schedule", head, head)[0],
                         "run=false")

    def test_a_bad_nightly_entry_is_a_spec_problem(self):
        for bad in ({"shards": 0}, {"shards": 4}, {"shards": True}, {"shards": None}, {"timeoutMinutes": 0},
                    {"secondsPerMutant": 0}, {"startupSeconds": 1.5}, {"slowMutants": None}, {"slowMutants": {"m1": 0}},
                    {"slowMutants": {"renamed": 300}}, {"slowMutants": {"m1": 9, "m2": 9, "m3": 9}},
                    {"runnerMargin": 0}, {"runnerMargin": 1}, {"runnerMargin": True},
                    {"runnerMarginWhy": ""}, {"why": ""}, {"refresh": ""}):
            problems = sm.check_spec(with_nightly(**bad))
            self.assertTrue(any("nightly" in p and next(iter(bad)) in p for p in problems), (bad, problems))
        self.assertEqual(sm.check_spec(dict(SPEC, nightly=[4, 60])), ["nightly must be an object"])
        self.assertEqual(sm.check_spec({k: v for k, v in SPEC.items() if k != "nightly"}), ["no nightly entry"])
        self.assertEqual(sm.check_spec(with_nightly(shards=3, timeoutMinutes=sm.MAX_STEP_MINUTES)), [])


def with_nightly(mutants=None, **changes):
    spec = dict(SPEC, nightly=dict(SPEC["nightly"], **changes))
    return dict(spec, mutants=mutants) if mutants else spec


def mutants(n):
    return [{"id": f"x{i}", "file": "f", "find": "a", "replace": "b"} for i in range(n)]


class ShardCountTests(unittest.TestCase):
    """SPEC's shard may be planned to 900 s: (100 s start-up + 5 mutants of
    100 s) * 1.3 is 780 s, and 6 mutants are 910 s."""

    def test_adding_mutants_fails_until_the_count_is_raised(self):
        self.assertEqual(sm.check_spec(with_nightly(mutants(10))), [])
        self.assertEqual(sm.check_spec(with_nightly(mutants(11))),
                         ["nightly shards is 2, but 11 mutants at the recorded seconds need 3"])
        self.assertEqual(sm.check_spec(with_nightly(mutants(11), shards=3)), [])

    def test_larger_recorded_seconds_fail_until_the_count_is_raised(self):
        for change in ({"secondsPerMutant": 130}, {"startupSeconds": 200}, {"runnerMargin": 0.6},
                       {"slowMutants": {"x0": 500, "x1": 500}}):
            problems = sm.check_spec(with_nightly(mutants(10), **change))
            self.assertRegex("; ".join(problems), "need [3-9]", change)

    def test_a_mutant_too_slow_for_any_count_is_a_problem(self):
        self.assertEqual(sm.check_spec(with_nightly(slowMutants={"m1": 600})),
                         ["nightly: no shard count is enough; one mutant alone is planned past 900 s"])

    def test_a_slow_mutant_shares_its_shard_with_fewer_others(self):
        nightly = with_nightly(slowMutants={"x0": 400})["nightly"]
        self.assertEqual([len(s) for s in ms.split([m["id"] for m in mutants(8)], 2, nightly)], [3, 5])

    def test_a_shard_keeps_the_specs_order(self):
        nightly = with_nightly(slowMutants={"x3": 200})["nightly"]
        got = ids(sm.shard(mutants(8), 1, 2, nightly))
        self.assertIn("x3", got[1:-1])
        self.assertEqual(got, sorted(got))

    def test_a_mutant_is_slow_from_twice_an_ordinary_one(self):
        night = (100, {"a": 10, "b": 10, "c": 10, "under": 19, "twice": 20})
        self.assertEqual(ms.measure([night], {})["slowMutants"], {"twice": 20})

    def test_a_night_is_measured_without_its_runners_speed(self):
        """Two runners, one twice as fast: the slow mutant is six times an
        ordinary one on its own runner, and is recorded at the average speed."""
        fast = (50 + 60 + 50 + 50 + 300, {"a": 60, "b": 50, "c": 50, "slow": 300})
        slow = (90 + 200, {"d": 100, "e": 100})
        self.assertEqual(ms.measure([fast, slow, (70, {})], {}),
                         {"secondsPerMutant": 75, "startupSeconds": 70, "slowMutants": {"slow": 450}})

    def test_a_slow_mutant_alone_in_its_shard_keeps_its_own_seconds(self):
        night = [(700, {"slow": 600}), (300, {"a": 100, "b": 100})]
        self.assertEqual(ms.measure(night, {"slow": 500}),
                         {"secondsPerMutant": 100, "startupSeconds": 100, "slowMutants": {"slow": 600}})

    def test_the_entry_holds_what_the_stored_nights_give(self):
        nightly, nights = shipped()["nightly"], sm.strict_json.read(ms.NIGHTS)
        how = "run scripts/mutant_shards.py and copy what it prints; see refresh in the nightly entry"
        self.assertEqual({k: nightly[k] for k in ("secondsPerMutant", "startupSeconds", "slowMutants")},
                         ms.recorded(nights, nightly["slowMutants"]), how)
        self.assertEqual(nightly["runnerMarginWhy"], ms.margin_why(nights, nightly), how)
        self.assertEqual(set(re.findall(r"\b[0-9]{9,}\b", nightly["why"])), set(nights), how)

    def test_the_largest_seconds_of_any_night_are_recorded(self):
        nights = {"1": [(300, {"a": 100, "b": 100})], "2": [(270, {"a": 90, "b": 90}), (500, {"c": 90, "slow": 360})]}
        self.assertEqual(ms.recorded(nights, {}),
                         {"secondsPerMutant": 100, "startupSeconds": 100, "slowMutants": {"slow": 360}})

    def test_a_known_slow_mutant_always_alone_is_recorded(self):
        nights = {"1": [(700, {"slow": 600}), (300, {"a": 100, "b": 100})]}
        self.assertEqual(ms.recorded(nights, {"slow": 500}),
                         {"secondsPerMutant": 100, "startupSeconds": 100, "slowMutants": {"slow": 600}})

    def test_a_recorded_mutant_that_no_night_ran_keeps_its_seconds(self):
        nights = {"1": [(300, {"a": 100, "b": 100})]}
        self.assertEqual(ms.recorded(nights, {"new": 300})["slowMutants"], {"new": 300})
        nights["2"] = [(1000, {"a": 100, "b": 100, "new": 700})]
        self.assertEqual(ms.recorded(nights, {"new": 300})["slowMutants"], {"new": 700})

    def slow_report(self, slow=None, measured=(), **seconds):
        nightly = dict(with_nightly(slowMutants=slow or {})["nightly"], secondsPerMutant=100)
        return sm.slow_report([{"id": i, "result": "caught", "seconds": s} for i, s in seconds.items()], nightly, measured)

    def assert_records(self, report, **seconds):
        ok, lines = report
        self.assertFalse(ok)
        self.assertEqual([re.search(r'record ("\w+": \d+) in nightly.slowMutants', line)[1] for line in lines],
                         [f'"{i}": {s}' for i, s in seconds.items()])

    def test_a_touching_run_fails_on_a_new_slow_mutant_that_is_not_recorded(self):
        self.assertEqual(self.slow_report(a=20, b=20, new=39), (True, []))
        self.assert_records(self.slow_report(a=20, b=20, new=40), new=200)
        self.assert_records(self.slow_report(a=20, new=40), new=200)
        self.assertEqual(self.slow_report(slow={"new": 200}, a=20, b=20, new=40), (True, []))

    def test_new_slow_mutants_are_found_when_most_of_the_run_is_slow(self):
        self.assert_records(self.slow_report(a=20, x=100, y=100), x=500, y=500)
        self.assert_records(self.slow_report(a=20, b=45, c=100), b=225, c=500)
        self.assertEqual(self.slow_report(slow={"b": 225, "c": 500}, a=20, b=45, c=100)[0], True)

    def test_a_mutant_that_a_stored_night_ran_is_left_to_the_nights(self):
        self.assertEqual(self.slow_report(measured=("a", "old"), a=20, old=90), (True, []))
        self.assertEqual(self.slow_report(measured=("old",), old=90), (True, []))
        self.assert_records(self.slow_report(measured=("a", "old"), a=20, old=90, new=60), new=300)

    def test_a_new_mutant_with_no_ordinary_one_beside_it_is_said_to_be_unjudged(self):
        for seconds in ({"new": 40}, {"new": 40, "old": 90}):
            ok, lines = self.slow_report(slow={"old": 90}, **seconds)
            self.assertTrue(ok)
            self.assertIn("time not judged", lines[0])

    def test_a_mutant_not_caught_has_no_time_to_judge(self):
        results = [{"id": i, "result": r, "seconds": s} for i, r, s in
                   (("a", "caught", 20), ("b", "caught", 20), ("c", "MISSED", 90))]
        self.assertEqual(sm.slow_report(results, with_nightly()["nightly"], ()), (True, []))

    def test_only_a_whole_finished_night_is_read(self):
        def store(folder, k, finished=True, result="caught"):
            Path(folder, f"mutants-{k}").mkdir(exist_ok=True)
            Path(folder, f"mutants-{k}", f"mutants-{k}.json").write_text(json.dumps(
                {"finished": finished, "seconds": 9, "results": [{"id": f"m{k}", "result": result, "seconds": 5}]}), encoding="utf-8")
        with tempfile.TemporaryDirectory() as folder:
            store(folder, 1)
            with self.assertRaisesRegex(ValueError, "missing"):
                ms.read_night(folder, ["m1", "m2"])
            store(folder, 2, finished=False)
            with self.assertRaisesRegex(ValueError, "did not finish"):
                ms.read_night(folder, ["m1", "m2"])
            store(folder, 2, result="MISSED")
            with self.assertRaisesRegex(ValueError, "not caught"):
                ms.read_night(folder, ["m1", "m2"])
            store(folder, 2)
            self.assertEqual(ms.read_night(folder, ["m1", "m2"]), [[9, {"m1": 5}], [9, {"m2": 5}]])

    def test_a_shard_with_no_seconds_is_measured(self):
        self.assertEqual(ms.measure([(0, {"a": 0, "b": 5})], {}),
                         {"secondsPerMutant": 1, "startupSeconds": 0, "slowMutants": {"b": 5}})

    def test_the_larger_seconds_of_entry_and_night_count(self):
        nightly = with_nightly(slowMutants={"kept": 400, "raised": 300})["nightly"]
        night = {"secondsPerMutant": 90, "startupSeconds": 120, "slowMutants": {"raised": 350, "new": 250}}
        self.assertEqual(ms.larger(nightly, night), dict(
            nightly, secondsPerMutant=100, startupSeconds=120, slowMutants={"kept": 400, "raised": 350, "new": 250}))


def entry(i, result="caught", tests=("t",), **kw):
    return dict({"id": i, "result": result, "failedTests": list(tests), "crash": [], "seconds": 5}, **kw)


def shard_file(*entries, finished=True, seconds=10):
    return {"finished": finished, "seconds": seconds, "results": list(entries)}


class ReportTests(unittest.TestCase):
    SHA, URL = "a" * 40, "https://github.com/o/r/actions/runs/1"

    def write(self, d, files):
        for name, content in files.items():
            with open(os.path.join(d, name), "w", encoding="utf-8") as f:
                f.write(content if isinstance(content, str) else json.dumps(content))

    def run_report(self, files):
        with tempfile.TemporaryDirectory() as d:
            self.write(d, files)
            return mr.report(SPEC, d, self.SHA, self.URL)

    def test_all_caught(self):
        body, summary, ok, slow, name, warning = self.run_report({"mutants-1.json": shard_file(entry("m1"), entry("m3")),
                                                      "mutants-2.json": shard_file(entry("m2"))})
        self.assertTrue(ok)
        self.assertFalse(slow)
        self.assertIsNone(warning)
        self.assertEqual(name, "Nightly mutant run: every mutant caught")
        self.assertIn("3 of 3 mutants caught", body)
        self.assertIn("Every mutant caught.", body)
        self.assertIn("| mutants-1.json | 10 | yes |", summary)

    def test_missed_missing_and_twice(self):
        body, _, ok, _, _, _ = self.run_report({"mutants-1.json": shard_file(entry("m1", "MISSED", ()), entry("m2")),
                                          "mutants-2.json": shard_file(entry("m2"))})
        self.assertFalse(ok)
        self.assertIn("| `m1` | MISSED | - |", body)
        self.assertIn("| `m2` | reported more than once | - |", body)
        self.assertIn("| `m3` | no result (its shard did not finish) | - |", body)

    def test_a_shard_that_did_not_finish_is_never_all_caught(self):
        # Stopped at its limit after its last mutant's write but before the last write.
        body, summary, ok, _, _, _ = self.run_report({
            "mutants-1.json": shard_file(entry("m1"), entry("m3"), finished=False),
            "mutants-2.json": shard_file(entry("m2"))})
        self.assertFalse(ok)
        self.assertIn("did not finish (cancelled, stopped at the time limit or no result file): mutants-1.json", body)
        self.assertIn("| mutants-1.json | 10 | no |", summary)
        # A cancelled shard uploads nothing.
        body, _, ok, _, _, _ = self.run_report({"mutants-1.json": shard_file(entry("m1"), entry("m3"))})
        self.assertFalse(ok)
        self.assertIn("did not finish (cancelled, stopped at the time limit or no result file): mutants-2.json", body)

    def test_a_night_that_did_not_finish_is_not_a_miss(self):
        # Every shard died before its first mutant: nothing ran, nothing was missed.
        body, _, ok, _, name, _ = self.run_report({})
        self.assertFalse(ok)
        self.assertEqual(name, "Nightly mutant run: did not finish (0 of 3 ran)")
        self.assertEqual(body.split("\n")[0], f"Nightly mutant run on {self.SHA}: did not finish: 0 of 3 mutants ran.")
        # Some ran, all of those caught.
        body, _, ok, _, name, _ = self.run_report({"mutants-1.json": shard_file(entry("m1"), entry("m3"))})
        self.assertFalse(ok)
        self.assertEqual(name, "Nightly mutant run: did not finish (2 of 3 ran, all caught)")
        self.assertIn(": 2 of 3 mutants caught, 1 did not run.", body)

    def test_a_mixed_night_names_both_counts(self):
        body, _, ok, _, name, _ = self.run_report({"mutants-1.json": shard_file(entry("m1", "MISSED", ()), entry("m3"))})
        self.assertFalse(ok)
        self.assertEqual(name, "Nightly mutant run: 1 not caught, 1 of 3 did not run")
        self.assertIn(": 1 of 3 mutants caught, 1 not caught, 1 did not run.", body)
        # Every mutant ran and one was missed.
        _, _, ok, _, name, _ = self.run_report({"mutants-1.json": shard_file(entry("m1", "crash", ()), entry("m3")),
                                             "mutants-2.json": shard_file(entry("m2"))})
        self.assertFalse(ok)
        self.assertEqual(name, "Nightly mutant run: 1 of 3 not caught")

    def test_a_mutant_reported_twice_ran(self):
        # The only result is one mutant reported twice: it ran, so neither
        # the title nor the headline says the night did not finish.
        body, _, ok, _, name, _ = self.run_report({"mutants-1.json": shard_file(entry("m1"), entry("m1"))})
        self.assertFalse(ok)
        self.assertEqual(name, "Nightly mutant run: 1 reported more than once, 2 of 3 did not run")
        self.assertEqual(body.split("\n")[0], f"Nightly mutant run on {self.SHA}: "
                         "0 of 3 mutants caught, 2 did not run, 1 reported more than once.")
        _, _, _, _, name, _ = self.run_report({"mutants-1.json": shard_file(entry("m1"), entry("m3")),
                                            "mutants-2.json": shard_file(entry("m2"), entry("m2"))})
        self.assertEqual(name, "Nightly mutant run: 1 of 3 reported more than once")

    def test_a_shard_past_half_its_limit_is_slow(self):
        # SPEC's limit is 40 minutes: 1200 s is half, not past it.
        for s, want in ((1200, False), (1201, True)):
            _, summary, ok, slow, _, _ = self.run_report({"mutants-1.json": shard_file(entry("m1"), entry("m3"), seconds=s),
                                                    "mutants-2.json": shard_file(entry("m2"))})
            self.assertTrue(ok)
            self.assertEqual(slow, want, s)
            self.assertEqual("Warning: mutants-1.json took more than half" in summary, want, s)
            self.assertEqual(summary.count("Warning:"), 1, s)
            self.assertNotIn("mutants-1.json passed 900 s", summary if want else "", s)

    def test_a_warning_names_the_count_the_night_needs(self):
        """SPEC's warning is at 900 s, below the failure at 1200 s."""
        for total, passed in ((900, False), (901, True)):
            _, summary, ok, slow, _, warning = self.run_report({
                "mutants-1.json": shard_file(entry("m1", seconds=400), entry("m3", seconds=400), seconds=total),
                "mutants-2.json": shard_file(entry("m2", seconds=400), seconds=500)})
            self.assertEqual((ok, slow), (True, False))
            self.assertIn('Measured: {"secondsPerMutant": 400, "startupSeconds": ', summary)
            self.assertIn("the rule needs 3 shards", warning)
            self.assertIn("the nightly entry has 2", warning)
            self.assertIn(f"Warning: {warning}", summary)
            self.assertEqual("mutants-1.json passed 900 s" in warning, passed, total)

    def test_a_mutant_too_slow_for_any_count_is_a_warning(self):
        *_, warning = self.run_report({"mutants-1.json": shard_file(entry("m1", seconds=700), entry("m3", seconds=700)),
                                       "mutants-2.json": shard_file(entry("m2", seconds=700))})
        self.assertIn("no shard count is enough", warning)

    def test_a_fast_night_never_names_a_smaller_count(self):
        """The entry's seconds need 3 shards for 10 mutants, this night's need
        2, and its slow runner's shard still passed 900 s."""
        spec = with_nightly(mutants(10), shards=3, secondsPerMutant=130)
        with tempfile.TemporaryDirectory() as d:
            self.write(d, {
                "mutants-1.json": shard_file(*(entry(f"x{i}", seconds=170) for i in range(5)), seconds=901),
                "mutants-2.json": shard_file(*(entry(f"x{i}", seconds=10) for i in range(5, 10)), seconds=100)})
            _, summary, _, _, _, warning = mr.report(spec, d, self.SHA, self.URL)
        self.assertIn('"secondsPerMutant": 90', summary)
        self.assertIn("mutants-1.json passed 900 s: the rule needs 3 shards, the nightly entry has 3", warning)

    def test_a_partial_night_is_not_measured(self):
        """Its only mutant ran 900 s, which would read as an ordinary one."""
        _, summary, _, _, _, warning = self.run_report({"mutants-1.json": shard_file(entry("m1", seconds=900))})
        self.assertIn("Not measured", summary)
        self.assertIsNone(warning)

    def test_a_number_or_nesting_no_job_can_write_is_unreadable(self):
        huge = 10 ** 400
        body, _, ok, _, _, _ = self.run_report({
            "mutants-1.json": shard_file(entry("m1", seconds=huge), entry("m3")),
            "mutants-2.json": shard_file(entry("m2"), seconds=huge), "mutants-3.json": "[" * 200000})
        self.assertFalse(ok)
        self.assertIn("Unreadable result entries in: mutants-1.json, mutants-2.json, mutants-3.json", body)

    def test_no_log_text_reaches_the_issue(self):
        leak = "Fatal error: secret at /home/runner"
        body, _, ok, _, _, _ = self.run_report({
            "mutants-1.json": shard_file(entry("m1", "crash", (), crash=[leak], outputTail=leak),
                                         entry("m2", tests=["foldIsClosed", leak]), entry(["m3"]), entry({"m3": 1}),
                                         entry("<img src=x>"), entry("m3", "something else")),
            "notes; rm -rf.json": shard_file(entry("m3")),
            "mutants-3.json": "{not json",
            "mutants-4.json": [entry("m3")],
            "mutants-5.json": dict(shard_file(entry("m3")), note=leak)})
        self.assertFalse(ok)
        for text in (leak, "<img", "something else", "rm -rf", "secret"):
            self.assertNotIn(text, body)
        self.assertIn("| `m1` | crash | - |", body)
        self.assertIn("Unreadable result entries in: mutants-1.json, mutants-3.json, mutants-4.json, mutants-5.json",
                      body)

    def test_exit_status_tells_a_verdict_from_a_failure(self):
        quiet = io.StringIO()
        with tempfile.TemporaryDirectory() as d, contextlib.redirect_stdout(quiet), contextlib.redirect_stderr(quiet):
            out, body = os.path.join(d, "out"), os.path.join(d, "body")
            os.mkdir(os.path.join(d, "r"))
            args = [os.path.join(d, "r"), "--sha", self.SHA, "--run-url", self.URL, "--body", body, "--outputs", out]
            self.assertEqual(mr.run(args), mr.NOT_CAUGHT)
            with open(out, encoding="utf-8") as f:
                # main reads the shipped spec, so the count is its mutant count.
                self.assertRegex(f.read(), r"\AcaughtAll=false\nslow=false\n"
                                           r"title=Nightly mutant run: did not finish \(0 of [0-9]+ ran\)\n\Z")
            self.assertEqual(mr.run([d, "--sha", "abc", "--run-url", self.URL, "--body", body]), mr.BAD_USAGE)
            self.assertEqual(mr.run([d, "--sha", self.SHA, "--run-url", "https://evil.example/x", "--body", body]),
                             mr.BAD_USAGE)
            self.write(args[0], {"mutants-1.json": shard_file(entry("not-an-id"), seconds=1351)})
            self.assertEqual(mr.run(args), mr.NOT_CAUGHT)
            self.assertIn("::warning::mutants-1.json passed 1350 s: the rule needs", quiet.getvalue())
            # The body cannot be written (its folder is missing): the script's own failure, not a verdict.
            self.assertEqual(mr.run(args[:-3] + [os.path.join(d, "no", "body")]), mr.OWN_FAILURE)
        # mutants.yml reads 0 and 1 as verdicts and anything else as no verdict.
        self.assertEqual((mr.CAUGHT_ALL, mr.NOT_CAUGHT, mr.BAD_USAGE, mr.OWN_FAILURE), (0, 1, 2, 3))

    def test_the_runner_writes_what_the_report_reads(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "mutants-1.json")
            sm.write_results(path, [entry("m1"), entry("m3")], time.time(), False)
            self.write(d, {"mutants-2.json": shard_file(entry("m2"))})
            self.assertFalse(mr.report(SPEC, d, self.SHA, self.URL)[2])
            sm.write_results(path, [entry("m1"), entry("m3")], time.time(), True)
            self.assertTrue(mr.report(SPEC, d, self.SHA, self.URL)[2])


def workflow(name):
    with open(os.path.join(HERE, "..", ".github", "workflows", name), encoding="utf-8") as f:
        return f.read()


def step(text, name):
    """The lines of the step called `name`, up to the next step or job."""
    m = re.search(r"\n( *)- name: " + re.escape(name) + r"\n(.*?)(?=\n\1- |\n  \S|\Z)", text, re.S)
    assert m, name
    return m.group(2)


def shell_in(block, indent):
    """The `shell:` a `defaults: run:` block at this indent names, if any."""
    m = re.search(r"\n" + indent + r"defaults:\n" + indent + r"  run:\n((?:" + indent + r"    .*\n)*)", block)
    s = m and re.search(r"^ *shell: *(\S+)", m.group(1), re.M)
    return s.group(1) if s else None


PIPEFAIL = re.compile(r"^\s*[^#\s].*pipefail", re.M)   # a pipefail line that is not a comment
JOB = r"^  [\w-]+: *(?:#[^\n]*)?\n"   # a job key; read with re.S, so no `.` in it


def pipefail_under_sh(text):
    """"job: step" for each step that sets pipefail and runs under a shell
    that is not bash: its own `shell:`, else the job's or the workflow's
    defaults, else the runner's default. That is sh in a container and pwsh
    on a windows- runner; every other runner (ubuntu-, macos- and the macOS
    target expression) is taken to run bash, which holds for non-Windows
    runners only. What the parser cannot read fails too: a file where it
    read no job, or a pipefail line it did not place in a step."""
    text = "\n" + text
    at = re.search(r"\njobs: *(?:#.*)?\n", text)
    jobs = at and list(re.finditer(r"^  ([\w-]+): *(?:#[^\n]*)?\n(.*?)(?=" + JOB + r"|\Z)",
                                   text[at.end():], re.S | re.M))
    if not jobs:
        return ["(no jobs found)"]
    top = shell_in(text[:at.start()] + "\n", "")
    out, placed = [], 0
    for job in jobs:
        body = "\n" + job.group(2)
        runner = re.search(r"\n    runs-on: *['\"]?(\S*)", body)
        base = ("sh" if re.search(r"\n    container:", body) else
                "pwsh" if runner and runner.group(1).startswith("windows-") else "bash")
        default = shell_in(body, "    ") or top or base
        steps = re.search(r"\n    steps: *(?:#.*)?\n( *)- ", body)
        if not steps:
            continue
        item = steps.group(1)
        for st in re.finditer(r"\n" + item + r"- (.*?)(?=\n" + item + r"- |\Z)", body[steps.start():], re.S):
            lines = len(PIPEFAIL.findall(st.group(1)))
            if not lines:
                continue
            placed += lines
            own = re.search(r"(?:\A|\n" + item + r"  )shell: *(\S+)", st.group(1))
            if (own.group(1) if own else default) != "bash":
                name = re.search(r"name: *(.*)", st.group(1))
                out.append(f"{job.group(1)}: {name.group(1) if name else '?'}")
    unplaced = len(PIPEFAIL.findall(text)) - placed
    if unplaced:
        out.append(f"({unplaced} pipefail line(s) outside any step the check could read)")
    return out


class WorkflowTests(unittest.TestCase):
    """Plain-text checks on the workflows: each guards wiring that would fail
    open (green, or writing to the wrong issue) if an edit removed it."""

    @classmethod
    def setUpClass(cls):
        cls.yml = workflow("mutants.yml")

    def test_every_multi_line_step_stops_on_a_failed_command(self):
        """A failed command in a pipe (`script | tee`) must fail the step: a
        spec problem must fail the nightly, never show green. Actions runs a
        default shell without pipefail, so each multi-line block sets it
        first (and test_pipefail_never_runs_under_sh keeps that shell bash)."""
        lines = self.yml.split("\n")
        blocks = [lines[n + 1].strip() for n, line in enumerate(lines)
                  if re.fullmatch(r"\s*(- )?run: *[|>][-+]?\d*\s*", line)]
        self.assertGreaterEqual(len(blocks), 6)
        self.assertEqual(set(blocks), {"set -euo pipefail"})

    def test_a_slow_shard_fails_the_report_job(self):
        step = self.yml.split("- name: Fail when a shard passed half its time limit\n")[1].split("- name:")[0]
        self.assertIn("if: ${{ !cancelled() && steps.report.outputs.slow == 'true' }}", step)
        self.assertRegex(step, r"\n +exit 1\s*\Z")

    def test_pipefail_never_runs_under_sh(self):
        """In a container a step's default shell is sh (dash), which stops at
        `set -o pipefail` (run 49176505608 lost every shard to it). Every
        step that sets pipefail, in every workflow, must run under bash."""
        folder = os.path.join(HERE, "..", ".github", "workflows")
        names = sorted(n for n in os.listdir(folder) if n.endswith((".yml", ".yaml")))
        self.assertIn("mutants.yml", names)
        for name in names:
            self.assertEqual(pipefail_under_sh(workflow(name)), [], name)
        # The check sees the fault it guards against.
        job = ("jobs:\n  shard:\n    runs-on: ubuntu-latest\n    container: swift\n{d}    steps:\n"
               "      - name: Python\n{s}        run: |\n          set -euo pipefail\n          true\n")
        bash = "    defaults:\n      run:\n        shell: bash\n"
        sh, ok, miss = job.format(d="", s=""), [], ["shard: Python"]
        runner = sh.replace("    container: swift\n", "")
        cases = [
            (sh, miss),
            (job.format(d=bash, s=""), ok),
            (job.format(d="", s="        shell: bash\n"), ok),
            (job.format(d=bash, s="        shell: sh\n"), miss),
            (runner, ok),
            ("defaults:\n  run:\n    shell: bash\n" + sh, ok),
            # The bash default holds for non-Windows runners only.
            (runner.replace("ubuntu-latest", "windows-latest"), miss),
            (runner.replace("ubuntu-latest", "windows-latest").replace("      - name: Python\n",
                                                                   "      - name: Python\n        shell: bash\n"), ok),
            # Layouts the parser must still read.
            (sh.replace("      - name: Python\n", "      - shell: bash\n        name: Python\n"), ok),
            (sh.replace("  shard:\n", "  shard:  # note\n"), miss),
            (sh.replace("jobs:\n", "jobs:  # note\n"), miss),
            (sh.replace("\n      ", "\n    "), miss),                      # a compact step list
            # What it cannot read fails rather than passes.
            (sh.replace("    steps:\n", "    stepz:\n"), ["(1 pipefail line(s) outside any step the check could read)"]),
            ("name: x\n", ["(no jobs found)"]),
            ("jobs:\n    shard:\n      steps: []\n", ["(no jobs found)"]),     # a jobs: key, but no job read
        ]
        for text, want in cases:
            self.assertEqual(pipefail_under_sh(text), want, text)

    def test_the_issue_title_says_what_happened(self):
        s = step(self.yml, "Open, update or close the issue")
        self.assertIn("TITLE: ${{ steps.report.outputs.title }}", s)
        self.assertIn('gh issue edit "$n" --title "$TITLE"', s)
        self.assertIn('gh issue create --title "$TITLE"', s)
        self.assertNotIn("not every mutant caught", self.yml)

    def test_the_issue_query_takes_only_the_bots_labelled_issues(self):
        s = step(self.yml, "Open, update or close the issue")
        self.assertIn('issues?state=open&labels=$LABEL', s)
        self.assertIn('.pull_request == null', s)
        self.assertIn('.user.login == \\"github-actions[bot]\\"', s)
        self.assertIn("LABEL: nightly-mutants", s)
        self.assertNotIn("--search", s)

    def test_no_checkout_keeps_the_token(self):
        checkouts = [m.start() for m in re.finditer(r"uses: actions/checkout@", self.yml)]
        self.assertEqual(len(checkouts), 3)
        for at in checkouts:
            self.assertIn("persist-credentials: false", self.yml[at:at + 200])

    def test_the_report_runs_after_a_failed_shard_but_not_a_cancelled_run(self):
        job = re.search(r"\n  report:\n(.*?)(?=\n  \S|\Z)", self.yml, re.S).group(1)
        gate = re.search(r"\n    if: (.*)", job).group(1)
        self.assertIn("!cancelled()", gate)
        self.assertNotIn("always()", gate)

    def test_a_failed_lookup_runs_the_mutants(self):
        s = step(self.yml, "Plan")
        self.assertIn('--event "$EVENT" --head "$HEAD" --last "$last"', s)
        self.assertRegex(s, r'\|\| \{ echo "::warning::[^"]*"; last=""; \}')

    def test_a_failed_download_stops_with_no_verdict(self):
        self.assertIn("id: download", step(self.yml, "Download results"))
        self.assertIn("steps.download.outcome == 'failure'", step(self.yml, "Stop when the download failed"))
        self.assertLess(self.yml.index("- name: Stop when the download failed"), self.yml.index("- name: Report"))

    def test_forks_do_not_run_and_a_rename_does_not_stop_the_nightly(self):
        self.assertIn("if: github.repository_id == ", self.yml.split("\n  shard:")[0])

    def test_ci_and_the_nightly_build_in_one_image(self):
        image = re.compile(r"container: (swift@sha256:[0-9a-f]{64})\n")
        self.assertEqual(set(image.findall(self.yml)), set(image.findall(workflow("ci.yml"))))
        self.assertEqual(len(image.findall(self.yml)), 1)


if __name__ == "__main__":
    unittest.main()
