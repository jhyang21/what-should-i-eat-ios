"""Tests for scripts/gen_glyph_assets.py. Run: python -m unittest discover -s scripts/tests"""

import copy
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import gen_glyph_assets as glyphs  # noqa: E402


def load():
    index = json.loads(glyphs.INDEX.read_text(encoding="utf-8"))
    examples = json.loads(glyphs.EXAMPLES.read_text(encoding="utf-8"))
    return index, examples


class Examples(unittest.TestCase):
    def test_shipped_examples_are_valid(self):
        index, examples = load()
        glyphs.check_examples(index, examples)
        self.assertGreater(len(examples), 0)

    def test_unknown_vessel_is_rejected(self):
        index, examples = load()
        bad = copy.deepcopy(examples[:1])
        bad[0]["map"]["vessel"] = "no_such_vessel"
        with self.assertRaises(glyphs.GlyphError):
            glyphs.check_examples(index, bad)

    def test_unknown_fill_is_rejected(self):
        index, examples = load()
        bad = copy.deepcopy(examples[:1])
        bad[0]["map"]["fill"] = "no_such_fill"
        with self.assertRaises(glyphs.GlyphError):
            glyphs.check_examples(index, bad)

    def test_unknown_topping_is_rejected(self):
        index, examples = load()
        bad = copy.deepcopy(examples[:1])
        bad[0]["map"]["toppings"] = ["no_such_topping"]
        with self.assertRaises(glyphs.GlyphError):
            glyphs.check_examples(index, bad)


class Generation(unittest.TestCase):
    def test_output_is_deterministic(self):
        index, examples = load()
        self.assertEqual(glyphs.plan(index), glyphs.plan(copy.deepcopy(index)))
        self.assertEqual(glyphs.generate_swift(index, examples), glyphs.generate_swift(index, copy.deepcopy(examples)))

    def test_checked_in_outputs_are_current(self):
        index, examples = load()
        self.assertEqual(glyphs.check_or_write(glyphs.plan(index), glyphs.generate_swift(index, examples), check=True), 0,
                         "glyph catalog is stale: run python scripts/gen_glyph_assets.py")

    def test_asset_names_have_no_dots(self):
        index, _ = load()
        for rel in glyphs.plan(index):
            folder = rel.split("/")[0]
            if folder.endswith(".imageset"):
                self.assertNotIn(".", folder[: -len(".imageset")], rel)

    def test_every_image_preserves_vectors(self):
        index, _ = load()
        for rel, text in glyphs.plan(index).items():
            if rel.endswith(".imageset/Contents.json"):
                self.assertTrue(json.loads(text)["properties"]["preserves-vector-representation"], rel)

    def test_missing_svg_is_rejected(self):
        index, _ = load()
        bad = copy.deepcopy(index)
        first = sorted(bad["toppings"])[0]
        bad["toppings"][first]["file"] = "missing/nothing.svg"
        with self.assertRaises(glyphs.GlyphError):
            glyphs.plan(bad)

    def test_swift_string_rejects_quotes(self):
        with self.assertRaises(glyphs.GlyphError):
            glyphs.swift_string('a"b')


if __name__ == "__main__":
    unittest.main()
