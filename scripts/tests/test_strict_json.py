"""Tests for scripts/strict_json.py, and the rule that every Python file reads committed JSON with it."""

import ast
import subprocess
import sys
import tempfile
import unittest
from collections import Counter
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts"))

import strict_json  # noqa: E402

API = "GitHub's API wrote it"
ALONE = "CI runs this file as one copy of the base commit's, with no scripts/ beside it (screenshots.yml, scope job); "
OUTPUT = "the test reads what the script under test wrote"
JOBS = "a tour job wrote it"
MUTANT_RUN = "a mutant run wrote it"
SIMCTL = "Apple's simctl wrote it"
SCOPE = "tour_scope.py wrote it, from the matrix that tour_plan.tour_matrix read"
# File -> each place in it that parses JSON without strict_json, once -> why. A program wrote what each of these
# reads; a file that a person edits belongs here only when strict_json cannot be imported.
OTHER_PARSERS = {
    "scripts/strict_json.py": {"loads": "the reader itself"},
    "scripts/ci/engine_only.py": {
        "gh_api": API,
        "read_record": "a `vouch` job wrote it",
    },
    "scripts/ci/retry_macos.py": {"gh_api": API},
    "scripts/ci/test_engine_only.py": {"GitTests.vouch": OUTPUT},
    "scripts/ci/tour_record.py": {
        "passed_tour": ALONE + "the tour's own jobs read this matrix with strict_json",
        "run_decide": API,
    },
    "scripts/ci/test_tour_record.py": {
        "RecordTests.setUp": OUTPUT,
        "RecordTests.test_decide_writes_the_run_or_nothing": OUTPUT,
    },
    "scripts/mutant-report.py": {"collect": MUTANT_RUN},
    "scripts/mutant_shards.py": {"read_night": MUTANT_RUN},
    "scripts/safety-mutants.py": {"restore": MUTANT_RUN},
    "scripts/screenshots/check_full_tour.py": {"main": "tour_record.py wrote it"},
    "scripts/screenshots/contact_sheet.py": {
        "read_timings": JOBS,
        "proposed_baseline": JOBS,
        "main": SCOPE,
    },
    "scripts/screenshots/pick_simulator.py": {"main": SIMCTL},
    "scripts/screenshots/stall_capture.py": {"device_state": SIMCTL},
    "scripts/test_safety_mutants.py": {"ShardTests.test_an_empty_shard_still_writes_a_finished_file": OUTPUT},
    "scripts/tests/test_fetch_yelp_assets.py": {"Fetch.test_writes_every_star_step_and_the_logo_and_nothing_else": OUTPUT},
    "scripts/tests/test_gen_glyph_assets.py": {"Generation.test_every_image_preserves_vectors": OUTPUT},
    "scripts/tests/test_runner_wait.py": {"Script.run_main": OUTPUT},
    "scripts/tests/test_screenshots.py": {
        "ContactSheet.test_main_leaves_a_job_booted_again_out_of_the_weights_and_verdicts": OUTPUT,
        "TourScope.rows_of": OUTPUT,
        "WatchTour.run_timed": OUTPUT,
    },
    "scripts/tests/test_typecheck_features.py": {
        "Manifest.test_only_the_typechecked_targets_stay_and_the_pure_ones_get_no_stand_in": OUTPUT,
    },
    "scripts/typecheck_features.py": {"unfinished": "the Swift compiler wrote it"},
}


def parses_json(node):
    if isinstance(node, ast.ImportFrom):
        return (node.module or "").split(".")[0] == "json"
    if isinstance(node, ast.Import):
        return any(a.name.split(".")[0] == "json" and (a.asname or a.name != "json") for a in node.names)
    return isinstance(node, ast.Attribute) and (
        node.attr == "JSONDecoder"
        or node.attr in ("load", "loads") and isinstance(node.value, ast.Name) and node.value.id == "json")


def parsers(source):
    """How often each function, as Class.method in a class, parses JSON with json; "module" is code outside them."""
    found = Counter()

    def visit(node, name):
        if parses_json(node):
            found[".".join(name) or "module"] += 1
        inside = isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and len(name) < 2
        for child in ast.iter_child_nodes(node):
            visit(child, [*name, node.name] if inside else name)
    visit(ast.parse(source), [])
    return found


def faults(sources, allowed):
    """Each place that parses JSON more often than allowed, and each allowed place that does not."""
    out = []
    for path in sorted({*sources, *allowed}):
        found, listed = parsers(sources.get(path, "")), Counter(dict.fromkeys(allowed.get(path, {}), 1))
        out += [f"{path}: {name} parses JSON; use strict_json" for name in sorted(found - listed)]
        out += [f"{path}: {name} parses no JSON; drop it from OTHER_PARSERS" for name in sorted(listed - found)]
    return out


class ReaderTests(unittest.TestCase):
    def assert_repeats(self, text, keys):
        with self.assertRaises(ValueError) as caught:
            strict_json.loads(text)
        self.assertEqual(str(caught.exception), f"repeated key {keys}")

    def test_an_object_with_each_key_once_reads_as_json_reads_it(self):
        self.assertEqual(strict_json.loads('[{"b": 1, "a": {"b": null}}, {"b": 2.5}]'), [{"b": 1, "a": {"b": None}}, {"b": 2.5}])

    def test_a_repeated_key_at_any_depth_is_refused(self):
        self.assert_repeats('{"a": 1, "b": 2, "a": 1}', "'a'")
        self.assert_repeats('{"x": [{"b": 1, "a": 1, "b": 2, "a": 2}]}', "'a', 'b'")
        self.assert_repeats('{"a": 1, "\\u0061": 2}', "'a'")

    def test_keys_that_swift_holds_as_one_are_a_repeat(self):
        self.assert_repeats('{"caf\\u00e9": 1, "cafe\\u0301": 2}', "'caf\u00e9'")
        self.assertEqual(strict_json.loads('{"\\ufb01": 1, "fi": 2, "FI": 3}'), {"\ufb01": 1, "fi": 2, "FI": 3})

    def test_a_key_keeps_the_scalars_the_file_has(self):
        self.assertEqual(list(strict_json.loads('{"cafe\\u0301": 1}')), ["cafe\u0301"])

    def test_a_file_reads_as_utf_8_and_a_fault_names_it(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder, "x.json")
            path.write_text('{"name": "Phở"}', encoding="utf-8")
            self.assertEqual(strict_json.read(path), {"name": "Phở"})
            for content, fault in ((b'{"a": 1, "a": 2}', "repeated key 'a'"), (b'{"a": ', "Expecting value"),
                                   (b'{"a": "\xff"}', "can't decode byte 0xff")):
                path.write_bytes(content)
                with self.assertRaises(ValueError) as caught:
                    strict_json.read(path)
                self.assertTrue(str(caught.exception).startswith(f"{path}: "), caught.exception)
                self.assertIn(fault, str(caught.exception))


class EveryReadTests(unittest.TestCase):
    def test_no_python_file_parses_committed_json_another_way(self):
        listed = subprocess.run(["git", "-C", str(REPO), "ls-files", "-z", "--cached", "--others", "--exclude-standard",
                                 "*.py"], capture_output=True, check=True).stdout.decode()
        sources = {path: (REPO / path).read_text(encoding="utf-8") for path in listed.split("\0") if path}
        self.assertIn("Packages/WSIEKit/Catalogue/tools/dish_check.py", sources)
        self.assertEqual(faults(sources, OTHER_PARSERS), [])

    def test_a_planted_parser_is_found_by_its_place(self):
        for source, place in (
                ("def f(p):\n    return json.load(p)", "f"), ("X = json.loads(T)", "module"),
                ("class A:\n    def g(self):\n        def h():\n            return json.loads(T)", "A.g"),
                ("class A:\n    X = json.loads(T)", "A"), ("def f():\n    return map(json.loads, T)", "f"),
                ("def f(p):\n    return json.JSONDecoder().decode(p)", "f"),
                ("def f(p):\n    return json.decoder.JSONDecoder().decode(p)", "f"),
                ("def f():\n    from json.decoder import JSONDecoder", "f"), ("from json import loads", "module"),
                ("import json as j", "module"), ("import json.decoder", "module")):
            with self.subTest(source=source):
                self.assertEqual(faults({"a.py": source}, {}), [f"a.py: {place} parses JSON; use strict_json"])
        self.assertEqual(faults({"a.py": "import json\nX = json.dumps(strict_json.loads(T))"}, {}), [])

    def test_an_exception_covers_one_read(self):
        source = {"a.py": "def f(p, q):\n    return json.load(p), json.load(q)"}
        self.assertEqual(faults(source, {"a.py": {"f": "why"}}), ["a.py: f parses JSON; use strict_json"])

    def test_an_exception_that_covers_nothing_is_a_fault(self):
        source = {"a.py": "def f(p):\n    return json.load(p)"}
        self.assertEqual(faults(source, {"a.py": {"f": "why"}}), [])
        self.assertEqual(faults(source, {"a.py": {"f": "why", "g": "why"}, "gone.py": {"h": "why"}}), [
            "a.py: g parses no JSON; drop it from OTHER_PARSERS", "gone.py: h parses no JSON; drop it from OTHER_PARSERS"])


if __name__ == "__main__":
    unittest.main()
