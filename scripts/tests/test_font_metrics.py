"""The font reader agrees with HarfBuzz, which shapes text as a phone does.

Run from the repo root: python3 -m unittest discover -s scripts/tests
"""
import pathlib
import unittest

import font_metrics

FONTS = pathlib.Path(__file__).resolve().parents[2] / "design/fonts"

# Widths in font units from uharfbuzz 0.57.0 (`hb.shape`, default features),
# 2026-12-30. Each has kerning but the last. A new font file or face needs
# its row measured again.
WORDS = ("Fasolakia", "AVATAR", "Tostones", "so-", "nn")
HARFBUZZ = {
    "BricolageGrotesque-Bold": (4618, 3724, 4426, 1530, 1262),
    "BricolageGrotesque-Medium": (4468, 3583, 4320, 1502, 1216),
    "BricolageGrotesque-Regular": (4389, 3512, 4265, 1487, 1192),
    "BricolageGrotesqueDisplay-Bold": (4523, 3639, 4342, 1502, 1232),
}


class FontMetricsTests(unittest.TestCase):
    def test_every_bundled_face_is_measured(self):
        self.assertEqual({p.stem for p in FONTS.glob("*.ttf")}, set(HARFBUZZ))

    def test_widths_are_harfbuzz_widths(self):
        for face, widths in HARFBUZZ.items():
            font = font_metrics.Font(FONTS / f"{face}.ttf")
            with self.subTest(face=face):
                self.assertEqual(widths, tuple(map(font.width, WORDS)))

    def test_a_missing_glyph_raises(self):
        font = font_metrics.Font(FONTS / "BricolageGrotesque-Bold.ttf")
        with self.assertRaisesRegex(ValueError, "no glyph"):
            font.width("\u4e2d")


if __name__ == "__main__":
    unittest.main()
