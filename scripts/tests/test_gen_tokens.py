"""Tests for scripts/gen_tokens.py. Run: python -m unittest discover -s scripts/tests"""

import contextlib
import copy
import io
import json
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import gen_tokens  # noqa: E402
import strict_json  # noqa: E402


def load_tokens():
    return strict_json.read(gen_tokens.TOKENS)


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

    def test_a_translucent_background_has_no_ratio(self):
        palette = {"ink": "#000000", "page": "#FFFFFF", "glass": "#FFFFFFFE", "faded": "#00000080", "none": "#00000000"}
        self.assertAlmostEqual(gen_tokens.token_ratio(palette, "ink", "page"), 21)
        self.assertLess(gen_tokens.token_ratio(palette, "faded", "page"), 21)
        with self.assertRaises(gen_tokens.TokenError):
            gen_tokens.token_ratio(palette, "ink", "glass")
        self.assertEqual([role for role in palette if gen_tokens.is_clear(palette, role)], ["none"])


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

    def test_edge_is_checked_against_its_fill(self):
        # The pair that shipped at 2.6:1: an edge must meet 3:1 against the
        # fill it outlines, not only against the page.
        tokens = load_tokens()
        tokens["color"]["light"]["accentEdge"] = "#9A6A12"
        _, failures = gen_tokens.contrast_report(tokens)
        self.assertTrue(any(f.startswith("light: accentEdge on accentFill ") for f in failures), failures)

    def test_every_edge_is_paired_with_each_fill_as_ui(self):
        tokens = load_tokens()
        pairs = gen_tokens.edge_pairs(tokens)
        made = {(p["fg"], p["bg"]) for p in pairs}
        text = {(p["fg"], p["bg"]) for p in tokens["contrastPairs"] if p["kind"] == "text"}
        for edge in tokens["contrastEdges"]["edges"]:
            for fill in edge["fills"]:
                self.assertIn((edge["edge"], fill), made | text)
        self.assertTrue(all(p["kind"] == "ui" for p in pairs))

    def test_edge_on_a_text_pair_keeps_the_text_floor(self):
        # The text field's problem outline is caution on surface, already a
        # text pair: it keeps one row, held to 4.5:1, not a second at 3:1,
        # and that row names the outline too.
        tokens = load_tokens()
        self.assertIn("surface", next(e for e in tokens["contrastEdges"]["edges"] if e["edge"] == "caution")["fills"])
        self.assertNotIn(("caution", "surface"), {(p["fg"], p["bg"]) for p in gen_tokens.edge_pairs(tokens)})
        report, _ = gen_tokens.contrast_report(tokens)
        row = next(line for line in report.splitlines() if line.startswith("| caution on surface |"))
        self.assertIn("| text 4.5:1 |", row)
        self.assertTrue(row.endswith("; text field outline with a problem (fill) |"), row)
        self.assertIn("text field outline with a problem (around) |",
                      next(line for line in report.splitlines() if line.startswith("| caution on background |")))

    def test_transparent_edge_is_not_drawn(self):
        tokens = load_tokens()
        report, failures = gen_tokens.contrast_report(tokens)
        self.assertEqual(tokens["color"]["dark"]["accentEdge"][-2:], "00")
        self.assertIn("| accentEdge on accentFill | ui 3.0:1 | 3.82 ok | not drawn |", report)
        # An opaque edge that matches its fill is drawn and fails.
        tokens["color"]["dark"]["accentEdge"] = tokens["color"]["dark"]["accentFill"]
        _, failures = gen_tokens.contrast_report(tokens)
        self.assertTrue(any(f.startswith("dark: accentEdge on accentFill ") for f in failures), failures)

    def test_skeleton_must_be_seen_in_both_modes(self):
        tokens = load_tokens()
        tokens["color"]["dark"]["skeleton"] = tokens["color"]["dark"]["surfaceSunken"]
        _, failures = gen_tokens.contrast_report(tokens)
        self.assertTrue(any(f.startswith("dark: skeleton on ") for f in failures), failures)
        self.assertGreaterEqual(gen_tokens.MIN_RATIO["shape"], 1.25)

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
        self.assertEqual(gen_tokens.normalized(gen_tokens.AUDIT_OUT.read_text(encoding="utf-8")),
                         gen_tokens.generate_audit_swift(tokens),
                         "AuditTokens.generated.swift is stale: run python scripts/gen_tokens.py")
        self.assertEqual(gen_tokens.normalized(gen_tokens.LAUNCH_OUT.read_text(encoding="utf-8")),
                         gen_tokens.generate_launch_color(tokens),
                         "LaunchBackground.colorset is stale: run python scripts/gen_tokens.py")

    def test_the_launch_color_follows_the_background_in_light_and_dark(self):
        tokens = load_tokens()
        tokens["color"]["light"]["background"] = "#FF0033"
        tokens["color"]["dark"]["background"] = "#00CC00"
        light, dark = strict_json.loads(gen_tokens.generate_launch_color(tokens))["colors"]
        self.assertEqual(light["color"]["components"], {"red": 1, "green": 0, "blue": 0.2, "alpha": 1})
        self.assertNotIn("appearances", light)
        self.assertEqual(dark["color"]["components"], {"red": 0, "green": 0.8, "blue": 0, "alpha": 1})
        self.assertEqual(dark["appearances"], [{"appearance": "luminosity", "value": "dark"}])

    def test_the_launch_screen_names_the_generated_color(self):
        info = plistlib.loads((gen_tokens.ROOT / "App" / "Info.plist").read_bytes())
        self.assertEqual(info["UILaunchScreen"]["UIColorName"], gen_tokens.LAUNCH_OUT.parent.stem)

    def test_audit_tokens_follow_the_design_tokens(self):
        # TourAudit's copy must move with design/tokens.json, so the
        # clear-top check's width rule tracks the tap target (DesignDoc.md, 9).
        tokens = load_tokens()
        tokens["size"]["minTapTarget"] = 47
        self.assertIn("public static let minTapTarget: CGFloat = 47\n", gen_tokens.generate_audit_swift(tokens))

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

    def test_a_repeated_key_is_an_error_that_names_the_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "x.json"
            path.write_text('{"a": 1, "a": 2}', encoding="utf-8")
            said = io.StringIO()
            with (mock.patch.object(gen_tokens, "TOKENS", path), mock.patch.object(sys, "argv", ["x", "--check"]),
                  contextlib.redirect_stderr(said)):
                self.assertEqual(gen_tokens.main(), 1)
            self.assertIn("repeated key 'a'", said.getvalue())
            self.assertIn(str(path), said.getvalue())


if __name__ == "__main__":
    unittest.main()
