"""The app icon: no TestFlight build with a placeholder or a file the App
Store refuses, and a named gap in CI until the real art lands.

Run: python -m unittest discover -s scripts/tests   (needs Pillow)
"""

import contextlib
import io
import json
import re
import sys
import tempfile
import unittest
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "ci"))
import check_app_icon as icon  # noqa: E402

COMMAND = ".venv/bin/python -I -B scripts/ci/check_app_icon.py"
PIN = re.compile(r'pip install --quiet "(pillow==[^"]+)"')


def flat(mode="RGB", side=icon.SIDE, color=(232, 106, 60)):
    return Image.new(mode, (side, side), color)


def art(mode="RGB", side=icon.SIDE):
    """A plain mark on a plain ground: three colors or so, and no placeholder."""
    image = flat(mode, side)
    ImageDraw.Draw(image).ellipse([side // 3, side // 3, side * 2 // 3, side * 2 // 3], fill=(255, 250, 240))
    return image


class IconTests(unittest.TestCase):
    def run_on(self, image, *arguments, images=None, kind="PNG"):
        """(exit code, output) for a repo that holds `image` as its icon."""
        with tempfile.TemporaryDirectory() as folder:
            icon_set = Path(folder, icon.ICON_SET)
            icon_set.mkdir(parents=True)
            entries = [{"filename": "Icon.png"}] if images is None else images
            (icon_set / "Contents.json").write_text(json.dumps({"images": entries}), encoding="utf-8")
            if image:
                image.save(icon_set / "Icon.png", kind)
            with contextlib.redirect_stdout(io.StringIO()) as output:
                return icon.main(list(arguments), Path(folder)), output.getvalue()

    def test_real_art_passes(self):
        self.assertEqual(self.run_on(art()), (0, "The app icon is ready to ship.\n"))

    def test_a_placeholder_fails_a_release_and_is_a_named_gap_in_ci(self):
        near_flat = flat()
        near_flat.paste((240, 114, 68), (0, 0, icon.SIDE, icon.SIDE // 2))
        for name, image in (("flat", flat()), ("near flat", near_flat)):
            with self.subTest(name):
                code, output = self.run_on(image)
                self.assertEqual(code, 1)
                self.assertIn(f"::error::{icon.GAP}", output)
                code, output = self.run_on(image, "--known-gap")
                self.assertEqual(code, 0)
                self.assertIn(f"::warning title=Known gap::{icon.GAP}", output)

    def test_a_file_the_store_refuses_fails_either_way(self):
        cases = {"alpha channel": (art("RGBA"), "PNG"), "512 x 512": (art(side=512), "PNG"), "JPEG": (art(), "JPEG"),
                 "missing": (None, "PNG")}
        for arguments in ((), ("--known-gap",)):
            for words, (image, kind) in cases.items():
                with self.subTest(words, arguments=arguments):
                    code, output = self.run_on(image, *arguments, kind=kind)
                    self.assertEqual(code, 1)
                    self.assertIn(words, output)
            code, output = self.run_on(flat("RGBA", color=(232, 106, 60, 255)), *arguments)
            self.assertEqual(code, 1, "a placeholder with alpha")
            self.assertIn("alpha channel", output)

    def test_the_default_icon_is_the_one_checked(self):
        dark = {"filename": "Dark.png", "appearances": [{"appearance": "luminosity", "value": "dark"}]}
        self.assertEqual(self.run_on(art(), images=[dark, {"filename": "Icon.png"}])[0], 0)
        for images in ([], [dark], [{"idiom": "universal"}]):
            with self.subTest(images):
                self.assertEqual(self.run_on(art(), images=images)[0], 1)

    def test_the_gap_closes_when_real_art_lands(self):
        code, output = self.run_on(art(), "--known-gap")
        self.assertEqual(code, 1)
        self.assertIn("Drop --known-gap", output)


class WiringTests(unittest.TestCase):
    def setUp(self):
        self.ci, self.testflight = (
            (ROOT / ".github/workflows" / name).read_text(encoding="utf-8") for name in ("ci.yml", "testflight.yml"))

    def test_the_testflight_job_checks_every_rule_before_it_signs(self):
        self.assertEqual(self.testflight.count("check_app_icon.py"), 1)
        place = self.testflight.index(f"{COMMAND}\n")
        self.assertLess(place, self.testflight.index("secrets."))
        self.assertLess(place, self.testflight.index("run: xcodegen generate"))

    def test_both_workflows_install_the_same_pillow(self):
        pins = PIN.findall(self.ci) + PIN.findall(self.testflight)
        self.assertEqual(len(pins), 2)
        self.assertEqual(len(set(pins)), 1, pins)

    def test_ci_has_the_flag_exactly_while_the_gap_is_listed(self):
        lines = re.findall(rf"{re.escape(COMMAND)}(.*)\n", self.ci)
        self.assertEqual(len(lines), 1)
        gaps = (ROOT / "docs/PROGRESS.md").read_text(encoding="utf-8").split("## Known gaps", 1)[1].split("\n## ", 1)[0]
        self.assertEqual(lines[0] == " --known-gap", f"- **{icon.GAP}** (repo owner)." in gaps)


if __name__ == "__main__":
    unittest.main()
