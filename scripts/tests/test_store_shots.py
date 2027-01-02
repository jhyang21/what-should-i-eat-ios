"""The App Store shots: the list, the check on a captured set, and the plan
document and workflow that must agree with the list."""

import contextlib
import copy
import io
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from PIL import Image, PngImagePlugin

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "scripts" / "screenshots"))
import ci_workflow  # noqa: E402
import quiet_sim  # noqa: E402
import store_shots  # noqa: E402

PLAN = {"sets": [{"name": "medium", "width": 1206, "height": 2622}, {"name": "large", "width": 1320, "height": 2868}],
        "shots": [{"state": "reveal-guided", "fixture": "reveal-guided", "caption": "One dish. Decided."},
                  {"state": "meals-apple", "fixture": "store-meals-apple", "caption": "Keep the good ones"}]}


class TheList(unittest.TestCase):
    def faults(self, change):
        plan = copy.deepcopy(PLAN)
        change(plan)
        return store_shots.plan_problems(plan)

    def test_a_sound_list_passes(self):
        self.assertEqual(store_shots.plan_problems(PLAN), [])

    def test_each_fault_is_caught(self):
        for words, change in (
                ("1170x2532 is not a size Apple takes", lambda p: p["sets"][0].update(width=1170, height=2532)),
                ("2007x2853 is not a size Apple takes", lambda p: p["sets"][1].update(width=2007, height=2853)),
                ("the sets must be", lambda p: p["sets"].pop()),
                ("the sets must be", lambda p: p["sets"].append(p["sets"][0])),
                ("has name, width and height", lambda p: p["sets"][0].update(scale=3)),
                ("0 shots", lambda p: p["shots"].clear()),
                ("11 shots", lambda p: p.update(shots=[{"state": f"s{n}", "fixture": f"s{n}", "caption": "a"}
                                                       for n in range(11)])),
                ("is shot from", lambda p: p["shots"][0].update(fixture="meals-saved")),
                ("has 5 words", lambda p: p["shots"][0].update(caption="One dish and no more")),
                ("has 0 words", lambda p: p["shots"][0].update(caption="")),
                ("listed twice", lambda p: p["shots"].append(p["shots"][0])),
                ("a shot has state", lambda p: p["shots"][0].pop("caption")),
                ("must hold", lambda p: p.pop("sets"))):
            with self.subTest(words):
                self.assertTrue(any(words in fault for fault in self.faults(change)), self.faults(change))

    def test_the_plan_document_lists_the_same_shots(self):
        text = (ROOT / "docs/store/screenshot-plan.md").read_text(encoding="utf-8")
        shots = store_shots.load()["shots"]
        self.assertEqual(re.findall(r"^\| (\d+) \| `([a-z0-9-]+)` \| ([^|]+?) \|", text, re.M),
                         [(str(n), shot["state"], shot["caption"]) for n, shot in enumerate(shots, 1)])

    def test_the_plan_document_gives_the_same_sizes(self):
        text = (ROOT / "docs/store/screenshot-plan.md").read_text(encoding="utf-8")
        for entry in store_shots.load()["sets"]:
            self.assertRegex(text, rf"\| {entry['name']} \| {entry['width']} x {entry['height']} \|")


class ASet(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        for entry in PLAN["sets"]:
            (self.folder / entry["name"]).mkdir()
            for name in store_shots.file_names(PLAN):
                self.write(entry["name"], name, (entry["width"], entry["height"]))

    def write(self, size_class, name, size, mode="RGB", color="white", **options):
        Image.new(mode, size, color).save(self.folder / size_class / name, **options)

    def check(self):
        return store_shots.check(self.folder, PLAN)

    def test_a_right_set_passes(self):
        self.assertEqual(store_shots.file_names(PLAN), ["01-reveal-guided.png", "02-meals-apple.png"])
        self.assertEqual(self.check(), [])

    def assert_one(self, words):
        problems = self.check()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(words, problems[0])

    def test_a_missing_shot(self):
        (self.folder / "large" / "02-meals-apple.png").unlink()
        self.assert_one("large: 02-meals-apple.png is missing")

    def test_an_extra_file(self):
        (self.folder / "medium" / "03-meals-saved.png").write_bytes(b"")
        self.assert_one("medium: 03-meals-saved.png is not in the plan")

    def test_one_pixel_off(self):
        self.write("medium", "01-reveal-guided.png", (1206, 2621))
        self.assert_one("is 1206x2621, not 1206x2622")

    def test_the_other_sets_size(self):
        self.write("medium", "01-reveal-guided.png", (1320, 2868))
        self.assert_one("is 1320x2868, not 1206x2622")

    def test_an_alpha_channel(self):
        self.write("medium", "01-reveal-guided.png", (1206, 2622), "RGBA")
        self.assert_one("has an alpha channel")

    def test_transparency_without_an_alpha_channel(self):
        self.write("medium", "01-reveal-guided.png", (1206, 2622), transparency=(0, 0, 0))
        self.assert_one("has an alpha channel")

    def test_not_a_png(self):
        self.write("medium", "01-reveal-guided.png", (1206, 2622), format="JPEG")
        self.assert_one("is not a PNG")

    def test_a_png_that_lacks_pixels(self):
        path = self.folder / "medium" / "01-reveal-guided.png"
        Image.effect_noise((1206, 2622), 50).convert("RGB").save(path)
        whole = path.read_bytes()
        for part in (0.0, 0.00001, 0.1, 0.5, 0.99):
            path.write_bytes(whole[:int(len(whole) * part)])
            with self.subTest(part=part):
                self.assertEqual(store_shots.flatten(self.folder, PLAN), [])
                self.assert_one("is not a PNG")

    def test_a_damaged_png_is_named_and_stops_nothing(self):
        """Pillow reports damage by more than one kind of error."""
        for error in (SyntaxError("broken PNG file"), ValueError("Truncated IHDR chunk")):
            with self.subTest(error=error), mock.patch.object(PngImagePlugin.PngImageFile, "load", side_effect=error):
                self.assertEqual(len([p for p in self.check() if "is not a PNG" in p]), 4)

    def test_no_folder(self):
        for path in (self.folder / "large").iterdir():
            path.unlink()
        (self.folder / "large").rmdir()
        self.assert_one("large: no such folder")

    def test_flatten_drops_an_opaque_alpha_channel_and_keeps_8_bit_colors(self):
        self.write("medium", "01-reveal-guided.png", (1206, 2622), "RGBA", (10, 20, 30, 255), icc_profile=b"profile")
        self.assertEqual(store_shots.flatten(self.folder, PLAN), [])
        self.assertEqual(self.check(), [])
        with Image.open(self.folder / "medium" / "01-reveal-guided.png") as image:
            self.assertEqual(image.getpixel((0, 0)), (10, 20, 30))
            self.assertEqual(image.info["icc_profile"], b"profile")

    def test_flatten_refuses_a_clear_pixel(self):
        self.write("medium", "01-reveal-guided.png", (1206, 2622), "RGBA", (10, 20, 30, 254))
        self.assertIn("not opaque", store_shots.flatten(self.folder, PLAN)[0])
        self.assert_one("has an alpha channel")

    def run_main(self, *arguments):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(store_shots, "load", return_value=PLAN), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            return store_shots.main(list(arguments)), out.getvalue(), err.getvalue()

    def test_the_command_line(self):
        self.assertEqual(self.run_main("pixels", "medium")[:2], (0, "1206x2622\n"))
        self.assertEqual(self.run_main("pixels", "duo")[0], 1)
        self.assertEqual(self.run_main("flatten", str(self.folder))[0], 0)
        self.assertEqual(self.run_main("check", str(self.folder))[0], 0)
        self.assertEqual(self.run_main()[0], 2)
        (self.folder / "large" / "02-meals-apple.png").unlink()
        status, _, err = self.run_main("check", str(self.folder))
        self.assertEqual((status, "is missing" in err), (1, True))


class TheWorkflow(unittest.TestCase):
    # The workflow's comment on the job limit gives both, and their owner.
    SETUP_MINUTES = 17
    SHOOT_MINUTES = 20

    @classmethod
    def setUpClass(cls):
        text = (ROOT / ".github/workflows/store-shots.yml").read_text(encoding="utf-8")
        cls.workflow = ci_workflow.load(text, "store-shots.yml")
        cls.steps = cls.workflow["jobs"]["shots"]["steps"]
        cls.names = [step["name"] for step in cls.steps]

    def test_only_a_person_starts_it(self):
        self.assertEqual(list(self.workflow["on"]), ["workflow_dispatch"])

    def test_it_shoots_and_uploads_each_listed_set(self):
        sets = [entry["name"] for entry in store_shots.load()["sets"]]
        shot = [step["env"]["SET"] for step in self.steps if "run_store_shots.sh" in step.get("run", "")]
        self.assertEqual(shot, sets)
        sent = [(step["with"]["name"], step["with"]["path"]) for step in self.steps
                if step["name"].startswith("Upload the ")]
        self.assertEqual(sent, [(f"store-shots-{name}", f"build/store-shots/{name}") for name in sets])

    def test_no_set_is_uploaded_before_the_check_passes(self):
        check = self.names.index("Flatten and check both sets")
        for index, step in enumerate(self.steps):
            if step["name"].startswith("Upload the "):
                self.assertGreater(index, check)
                self.assertNotIn("if", step, "an upload with a condition of its own can follow a failed check")
        self.assertNotIn("continue-on-error", self.steps[check])

    def test_the_job_limit_holds_its_steps(self):
        limits = sum(int(step.get("timeout-minutes", 0)) for step in self.steps)
        self.assertGreaterEqual(int(self.workflow["jobs"]["shots"]["timeout-minutes"]), self.SETUP_MINUTES + limits)

    def test_each_shoot_has_time_to_quiet_the_simulator(self):
        stop, _ = quiet_sim.read_services()
        for step in self.steps:
            if "run_store_shots.sh" in step.get("run", ""):
                self.assertGreater(int(step["timeout-minutes"]) * 60,
                                   quiet_sim.worst(len(stop)) + self.SHOOT_MINUTES * 60)

    def test_the_runner_traps_boots_quiets_then_shoots(self):
        runner = (ROOT / "scripts/screenshots/run_store_shots.sh").read_text(encoding="utf-8")
        order = [runner.index(words) for words in (
            "trap 'xcrun simctl shutdown", "simctl bootstatus", "quiet_sim.py --udid", "xcodebuild test-without-building")]
        self.assertEqual(order, sorted(order))
        self.assertRegex(runner, r"(?m)^python3 -I -B scripts/screenshots/quiet_sim\.py [^\n]*\\\n  \|\| echo ",
                         "a fault in the quieting must not cost the shots")

    def test_the_test_it_runs_exists(self):
        runner = (ROOT / "scripts/screenshots/run_store_shots.sh").read_text(encoding="utf-8")
        suite, test = re.search(r"-only-testing:WhatShouldIEatUITests/(\w+)/(\w+)", runner).groups()
        swift = (ROOT / f"UITests/{suite}.swift").read_text(encoding="utf-8")
        self.assertIn(f"func {test}()", swift)
        for name in re.findall(r"\bTEST_RUNNER_(\w+)=", runner):
            self.assertIn(f'"{name}"', swift)

    def test_the_status_bar_is_the_tours(self):
        calls = [re.search(r"xcrun simctl status_bar.*?(?=\nxcrun)", (ROOT / "scripts/screenshots" / name).read_text(
            encoding="utf-8"), re.S).group() for name in ("run_tour.sh", "run_store_shots.sh")]
        self.assertEqual(*calls)


if __name__ == "__main__":
    unittest.main()
