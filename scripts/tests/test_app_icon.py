"""The app icon: no build with a file the App Store refuses, and a placeholder
is a named gap in CI and TestFlight until the real art lands.
scripts/tests/test_store_submission.py holds the submission check to every rule.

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
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "scripts" / "ci")]
import check_app_icon as icon  # noqa: E402
import ci_workflow  # noqa: E402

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
    def run_on(self, image, *arguments, images=None, kind="PNG", others=None):
        """(exit code, output) for a repo that holds `image` as its icon, and `others` by file name."""
        with tempfile.TemporaryDirectory() as folder:
            icon_set = Path(folder, icon.ICON_SET)
            icon_set.mkdir(parents=True)
            entries = [{"filename": "Icon.png"}] if images is None else images
            (icon_set / "Contents.json").write_text(json.dumps({"images": entries}), encoding="utf-8")
            if image:
                image.save(icon_set / "Icon.png", kind)
            for name, other in (others or {}).items():
                other.save(icon_set / name)
            with contextlib.redirect_stdout(io.StringIO()) as output:
                return icon.main(list(arguments), Path(folder)), output.getvalue()

    def test_real_art_passes(self):
        self.assertEqual(self.run_on(art()), (0, "The app icon is ready to ship.\n"))

    def test_a_placeholder_fails_every_rule_and_is_a_named_gap_with_the_flag(self):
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

    def test_one_default_icon_is_named(self):
        self.assertEqual(self.run_on(art(), images=[{"filename": "Icon.png"}, {"appearances": [{"value": "dark"}]}])[0], 0)
        for images in ([], [{"filename": "Icon.png", "appearances": [{"value": "dark"}]}], [{"idiom": "universal"}],
                       [{"filename": "Icon.png"}] * 2):
            with self.subTest(images):
                code, output = self.run_on(art(), images=images)
                self.assertEqual(code, 1)
                self.assertIn("one default icon", output)

    def test_every_appearance_is_checked(self):
        mark = Image.new("RGBA", (icon.SIDE, icon.SIDE), (255, 255, 255, 0))
        ImageDraw.Draw(mark).ellipse([300, 300, 700, 700], fill=(255, 255, 255, 255))
        cases = [("dark", art(), None), ("tinted", art(), None), ("dark", mark, None), ("tinted", mark, "alpha channel"),
                 ("dark", flat(), icon.GAP), ("tinted", flat(), icon.GAP), ("dark", art(side=512), "512 x 512"),
                 ("dark", None, "missing")]
        for value, image, words in cases:
            with self.subTest(value, words=words):
                code, output = self.run_on(
                    art(), others={"Other.png": image} if image else {},
                    images=[{"filename": "Icon.png"}, {"filename": "Other.png", "appearances": [{"value": value}]}])
                self.assertEqual(code, 1 if words else 0, output)
                if words:
                    self.assertIn(words, output)
                    self.assertIn("Other.png", output)

    def test_the_gap_stays_open_while_one_appearance_is_a_placeholder(self):
        code, output = self.run_on(
            art(), "--known-gap", others={"Dark.png": flat()},
            images=[{"filename": "Icon.png"}, {"filename": "Dark.png", "appearances": [{"value": "dark"}]}])
        self.assertEqual(code, 0)
        self.assertIn("Dark.png", output)

    def test_the_gap_closes_when_real_art_lands(self):
        code, output = self.run_on(art(), "--known-gap")
        self.assertEqual(code, 1)
        self.assertIn("Drop --known-gap", output)


class WiringTests(unittest.TestCase):
    def setUp(self):
        self.ci, self.testflight = (
            (ROOT / ".github/workflows" / name).read_text(encoding="utf-8") for name in ("ci.yml", "testflight.yml"))

    def test_testflight_checks_the_icon_first_in_a_job_with_no_secrets(self):
        jobs = ci_workflow.load(self.testflight, "testflight.yml")["jobs"]
        self.assertIn(COMMAND, str(jobs["icon"]))
        self.assertTrue(jobs["icon"]["runs-on"].startswith("ubuntu"))
        self.assertNotIn("secrets", str(jobs["icon"]))
        self.assertIn("icon", jobs["beta"]["needs"])

    def test_both_workflows_install_the_same_pillow(self):
        pins = PIN.findall(self.ci) + PIN.findall(self.testflight)
        self.assertEqual(len(pins), 2)
        self.assertEqual(len(set(pins)), 1, pins)

    def test_both_workflows_have_the_flag_exactly_while_the_gap_is_listed(self):
        progress = (ROOT / "docs/PROGRESS.md").read_text(encoding="utf-8")
        flag = " --known-gap" if "- [ ] App icon:" in progress else ""
        for name, workflow in (("ci.yml", self.ci), ("testflight.yml", self.testflight)):
            with self.subTest(name):
                self.assertEqual(re.findall(rf"{re.escape(COMMAND)}(.*)\n", workflow), [flag])
                self.assertEqual(workflow.count("check_app_icon.py"), 1)


if __name__ == "__main__":
    unittest.main()
