"""Tests for scripts/gen_tokens.py. Run: python -m unittest discover -s scripts/tests"""

import copy
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import gen_tokens  # noqa: E402


def load_tokens():
    return json.loads(gen_tokens.TOKENS.read_text(encoding="utf-8"))


def mats(tokens):
    return [k for k, _ in gen_tokens.entries(tokens["placemat"]) if k != "neutral"]


class ContrastMath(unittest.TestCase):
    def test_black_on_white_is_21(self):
        self.assertAlmostEqual(gen_tokens.ratio(0x000000FF, 0xFFFFFFFF), 21.0, places=6)

    def test_same_color_is_1(self):
        self.assertAlmostEqual(gen_tokens.ratio(0x777777FF, 0x777777FF), 1.0, places=6)

    def test_known_gray(self):
        # #767676 on white is the usual 4.54:1 example.
        self.assertAlmostEqual(gen_tokens.ratio(0x767676FF, 0xFFFFFFFF), 4.54, places=2)

    def test_alpha_blends_over_background(self):
        # Fully transparent text is the background: 1:1.
        self.assertAlmostEqual(gen_tokens.ratio(0x00000000, 0xFFFFFFFF), 1.0, places=6)

    def test_text_floor_is_not_lowered(self):
        self.assertGreaterEqual(gen_tokens.MIN_RATIO["text"], 4.5)
        self.assertGreaterEqual(gen_tokens.MIN_RATIO["ui"], 3.0)


class ContrastReport(unittest.TestCase):
    def test_shipped_tokens_pass(self):
        _, failures = gen_tokens.contrast_report(load_tokens())
        self.assertEqual(failures, [])

    def test_failing_text_pair_is_reported(self):
        tokens = load_tokens()
        pair = next(p for p in tokens["contrastPairs"] if p["kind"] == "text")
        tokens["color"]["light"][pair["fg"]] = tokens["color"]["light"][pair["bg"]]
        _, failures = gen_tokens.contrast_report(tokens)
        self.assertTrue(any(f.startswith("light:") and pair["fg"] in f for f in failures), failures)

    def test_duplicate_pair_is_rejected(self):
        tokens = load_tokens()
        tokens["contrastPairs"].append(copy.deepcopy(tokens["contrastPairs"][0]))
        with self.assertRaises(gen_tokens.TokenError):
            gen_tokens.contrast_report(tokens)

    def test_unknown_role_is_rejected(self):
        tokens = load_tokens()
        tokens["contrastPairs"][0] = dict(tokens["contrastPairs"][0], fg="noSuchRole")
        with self.assertRaises(gen_tokens.TokenError):
            gen_tokens.contrast_report(tokens)


class Generation(unittest.TestCase):
    def test_output_is_deterministic(self):
        tokens = load_tokens()
        self.assertEqual(
            gen_tokens.generate_swift(tokens, mats(tokens)),
            gen_tokens.generate_swift(copy.deepcopy(tokens), mats(tokens)),
        )

    def test_checked_in_files_are_current(self):
        tokens = load_tokens()
        swift = gen_tokens.generate_swift(tokens, mats(tokens))
        report, _ = gen_tokens.contrast_report(tokens)
        self.assertEqual(gen_tokens.normalized(gen_tokens.SWIFT_OUT.read_text(encoding="utf-8")), swift,
                         "Tokens.generated.swift is stale: run python scripts/gen_tokens.py")
        self.assertEqual(gen_tokens.normalized(gen_tokens.CONTRAST_OUT.read_text(encoding="utf-8")), report,
                         "design/contrast.md is stale: run python scripts/gen_tokens.py")

    def test_token_edit_changes_output(self):
        tokens = load_tokens()
        before = gen_tokens.generate_swift(tokens, mats(tokens))
        tokens["space"]["s1"] += 1
        self.assertNotEqual(before, gen_tokens.generate_swift(tokens, mats(tokens)))

    def test_bad_color_is_rejected(self):
        with self.assertRaises(gen_tokens.TokenError):
            gen_tokens.rgba("red", "test")
        self.assertEqual(gen_tokens.rgba("#112233", "test"), 0x112233FF)
        self.assertEqual(gen_tokens.rgba("#11223344", "test"), 0x11223344)


class Measures(unittest.TestCase):
    def test_unknown_unit_is_rejected(self):
        group = {"x": {"value": 1, "unit": "furlong", "use": "test"}}
        with self.assertRaises(gen_tokens.TokenError):
            gen_tokens.gen_measures("T", "doc", group, "test")

    def test_fractional_count_is_rejected(self):
        group = {"x": {"value": 1.5, "unit": "count", "use": "test"}}
        with self.assertRaises(gen_tokens.TokenError):
            gen_tokens.gen_measures("T", "doc", group, "test")

    def test_units_map_to_swift_types(self):
        group = {"slow": {"value": 0.25, "unit": "s", "use": "a"}, "n": {"value": 3, "unit": "count", "use": "b"}}
        text = "\n".join(gen_tokens.gen_measures("T", "doc", group, "test"))
        self.assertIn("static let slow: TimeInterval = 0.25", text)
        self.assertIn("static let n: Int = 3", text)


class Cuisines(unittest.TestCase):
    def test_mismatch_with_catalogue_fails(self):
        tokens = load_tokens()
        ids = mats(tokens)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "enums.json"
            path.write_text(json.dumps({"cuisines": [{"id": i} for i in ids[:-1]]}), encoding="utf-8")
            with self.assertRaises(gen_tokens.TokenError):
                gen_tokens.check_cuisines(tokens, path)
            path.write_text(json.dumps({"cuisines": [{"id": i} for i in ids]}), encoding="utf-8")
            self.assertEqual(gen_tokens.check_cuisines(tokens, path), ids)


if __name__ == "__main__":
    unittest.main()
