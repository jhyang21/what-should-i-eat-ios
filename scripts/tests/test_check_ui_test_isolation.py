"""Tests for scripts/ci/check_ui_test_isolation.py. The log lines are from
the `macos` job's build of PR 64 (c60d894), with a shorter path."""

import contextlib
import importlib.util
import io
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
_spec = importlib.util.spec_from_file_location("check_ui_test_isolation",
                                               ROOT / "scripts" / "ci" / "check_ui_test_isolation.py")
check = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(check)

REPO = "/runner/work/repo"
COMPILE = (f"SwiftCompile normal arm64 {REPO}/UITests/ScreenshotTour.swift "
           "(in target 'WhatShouldIEatUITests' from project 'WhatShouldIEat')\n")
TEXT = "warning: main actor-isolated property 'label' can not be referenced from a nonisolated context"
WARNING = f"{REPO}/UITests/ScreenshotTour.swift:484:81: {TEXT}\n"
SNIPPET = f"    |                     `- {TEXT}\n"


class Problems(unittest.TestCase):
    def test_a_main_actor_warning_in_ui_tests_is_caught(self):
        self.assertEqual(check.problems(COMPILE + WARNING + SNIPPET),
                         ["UITests/ScreenshotTour.swift:484:81: main actor-isolated property 'label' can not be "
                          "referenced from a nonisolated context; put the code on the main actor"])

    def test_other_forms_are_caught(self):
        for line in ("2026-12-25T21:03:41.1490010Z " + WARNING,
                     WARNING.replace("ScreenshotTour", "Areas/NearbyTour"),
                     WARNING.replace("main actor-isolated property 'label' can not be referenced from a",
                                     "call to main actor-isolated instance method 'tap()' in a synchronous"),
                     f"{REPO}/UITests/ScreenshotTour.swift:9:1: warning: this loses global actor 'MainActor'\n"):
            with self.subTest(line=line):
                self.assertEqual(len(check.problems(COMPILE + line)), 1)

    def test_a_repeated_warning_is_reported_once_and_each_place_is_reported(self):
        other = WARNING.replace("484:81", "484:21")
        self.assertEqual(len(check.problems(COMPILE + WARNING + other + WARNING)), 2)

    def test_other_warnings_pass(self):
        for line in ("", WARNING.replace("/UITests/", "/App/"),
                     f"{REPO}/UITests/ScreenshotTour.swift:9:1: warning: variable 'a' was never used\n"):
            with self.subTest(line=line):
                self.assertEqual(check.problems(COMPILE + line), [])

    def test_a_log_that_compiled_no_ui_test_fails(self):
        for log in ("", WARNING, COMPILE.replace("/UITests/", "/App/")):
            with self.subTest(log=log):
                self.assertEqual(check.problems(log),
                                 ["the log shows no UITests/ file being compiled, so it proves nothing"])


class Main(unittest.TestCase):
    def run_main(self, *argv):
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()) as err:
            return check.main(list(argv)), err.getvalue()

    def test_exit_codes(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp) / "app-build.log"
            self.assertEqual(self.run_main(str(log))[0], 1)
            log.write_bytes(COMPILE.encode() + b"\xff\n")
            self.assertEqual(self.run_main(str(log)), (0, ""))
            log.write_text(COMPILE + WARNING, encoding="utf-8")
            code, err = self.run_main(str(log))
            self.assertEqual(code, 1)
            self.assertTrue(err.startswith("::error::UITests/ScreenshotTour.swift:484:81: "), err)
        self.assertEqual(self.run_main()[0], 2)

    def test_the_macos_job_checks_the_log_its_build_wrote(self):
        macos = (ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8").split("\n  macos:\n")[1]
        steps = macos.split("\n  vouch:\n")[0].split("\n      - ")
        build = next(i for i, step in enumerate(steps) if "tee build/logs/app-build.log" in step)
        call = next(i for i, step in enumerate(steps) if "check_ui_test_isolation.py build/logs/app-build.log" in step)
        self.assertLess(build, call)
        self.assertIn("\n        id: build\n", steps[build])
        self.assertIn("if: ${{ !cancelled() && steps.build.outcome == 'success' }}", steps[call])


if __name__ == "__main__":
    unittest.main()
