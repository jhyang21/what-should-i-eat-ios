"""Tests for scripts/screenshots/. Run: python -m unittest discover -s scripts/tests"""

import copy
import datetime
import fnmatch
import io
import os
import re
import shutil
import subprocess
import sys
import json
import math
import tempfile
import time
import unittest
from unittest import mock
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SCRIPTS / "screenshots"))
sys.path.insert(0, str(SCRIPTS))
sys.path.insert(0, str(SCRIPTS / "ci"))

import check_full_tour  # noqa: E402
import ci_workflow  # noqa: E402
import contact_sheet  # noqa: E402
import pick_simulator  # noqa: E402
import quiet_sim  # noqa: E402
import retry_macos  # noqa: E402
import runner_wait  # noqa: E402
import stall_capture  # noqa: E402
import strict_json  # noqa: E402
import tour_plan  # noqa: E402
import tour_record  # noqa: E402
import tour_scope  # noqa: E402
import watch_tour  # noqa: E402
import gen_glyph_assets  # noqa: E402
import gen_tokens  # noqa: E402
import lint_design  # noqa: E402

RT26 = "com.apple.CoreSimulator.SimRuntime.iOS-26-2"
RT27 = "com.apple.CoreSimulator.SimRuntime.iOS-27-1"
RT18 = "com.apple.CoreSimulator.SimRuntime.iOS-18-6"


def device(name, kind, available=True):
    return {"name": name, "udid": f"udid-{name}", "isAvailable": available, "deviceTypeIdentifier": kind}


def profile(width, height, scale):
    return {"mainScreenWidth": width, "mainScreenHeight": height, "mainScreenScale": scale}


PROFILES = {
    "big": profile(1320, 2868, 3),    # 440 x 956 pt
    "mid": profile(1206, 2622, 3),    # 402 x 874 pt
    "small": profile(750, 1334, 2),   # 375 x 667 pt
    "pad": profile(2048, 2732, 2),
    "duo": profile(2007, 2853, 3),    # the inner display
    "duo-outer": profile(1398, 2034, 3),
}


class PickSimulator(unittest.TestCase):
    def listing(self):
        return {"devices": {
            RT18: [device("iPhone Old", "small")],
            RT26: [device("iPhone A", "mid")],
            RT27: [
                device("iPhone Big", "big"),
                device("iPhone Mid", "mid"),
                device("iPhone Small", "small"),
                device("iPhone Gone", "small", available=False),
                device("iPad Pro", "pad"),
            ],
        }}

    def test_large_and_small_use_the_newest_runtime(self):
        large, version = pick_simulator.choose(self.listing(), PROFILES, "large")
        small, _ = pick_simulator.choose(self.listing(), PROFILES, "small")
        self.assertEqual(large["name"], "iPhone Big")
        self.assertEqual(small["name"], "iPhone Small")
        self.assertEqual(version, "27.1")

    def test_ipads_and_unavailable_devices_are_skipped(self):
        listing = self.listing()
        listing["devices"][RT27] = [device("iPad Pro", "pad"), device("iPhone Gone", "small", available=False)]
        with self.assertRaises(pick_simulator.PickError):
            pick_simulator.choose(listing, PROFILES, "large")

    def test_newest_passes_over_a_runtime_with_no_phone_it_can_use(self):
        """A half-installed runtime on a new runner image must not stop CI.
        The pictures still come from the newest iOS or not at all."""
        for left in ([], [device("iPhone Gone", "small", available=False)], [device("iPhone Duo", "duo")],
                     [device("iPad Pro", "pad")]):
            listing = self.listing()
            listing["devices"][RT27] = left
            with self.subTest(left=left):
                picked, version = pick_simulator.choose(listing, PROFILES, "newest")
                self.assertEqual((picked["name"], version), ("iPhone A", "26.2"))
                for mode in ("large", "small", (1206, 2622)):
                    with self.assertRaises(pick_simulator.PickError):
                        pick_simulator.choose(listing, PROFILES, mode)
        del listing["devices"][RT26]
        with self.assertRaises(pick_simulator.PickError):
            pick_simulator.choose(listing, PROFILES, "newest")

    def test_no_mode_picks_a_phone_that_folds(self):
        """By name even when its plists give no size, and by shape under
        another name, whichever display its plist gives."""
        for name, kind in (("iPhone Duo", "duo"), ("iPhone Duo", "no plist"), ("iPhone Other", "duo"),
                           ("iPhone Other", "duo-outer")):
            listing = self.listing()
            listing["devices"][RT27].append(device(name, kind))
            with self.subTest(name=name, kind=kind):
                picked = {mode: pick_simulator.choose(listing, PROFILES, mode)[0]["name"]
                          for mode in pick_simulator.MODES}
                self.assertEqual(picked, {"large": "iPhone Big", "small": "iPhone Small", "newest": "iPhone Small"})
                with self.assertRaises(pick_simulator.PickError):
                    pick_simulator.choose(listing, PROFILES, (2007, 2853))

    def test_every_other_shape_is_a_phone(self):
        for kind in ("big", "mid", "small"):
            self.assertFalse(pick_simulator.folds("iPhone", PROFILES[kind]))

    def test_a_list_with_only_a_folding_phone_fails(self):
        listing = {"devices": {RT27: [device("iPhone Duo", "duo")]}}
        for mode in pick_simulator.MODES:
            with self.assertRaises(pick_simulator.PickError):
                pick_simulator.choose(listing, PROFILES, mode)

    def test_newest_is_the_last_phone_listed_and_needs_no_size(self):
        picked, version = pick_simulator.choose(self.listing(), {}, "newest")
        self.assertEqual((picked["name"], version), ("iPhone Small", "27.1"))

    def test_pixels_takes_the_exact_size_only(self):
        picked, _ = pick_simulator.choose(self.listing(), PROFILES, (1206, 2622))
        self.assertEqual(picked["name"], "iPhone Mid")
        with self.assertRaises(pick_simulator.PickError) as caught:
            pick_simulator.choose(self.listing(), PROFILES, (1170, 2532))
        for words in ("1170x2532", "iPhone Big 1320x2868", "iPhone Mid 1206x2622", "iPhone Small 750x1334"):
            self.assertIn(words, str(caught.exception))

    def test_the_command_line(self):
        self.assertEqual(pick_simulator.read_mode(["--pixels", "1206x2622"]), (1206, 2622))
        self.assertEqual(pick_simulator.read_mode(["newest"]), "newest")
        for wrong in ([], ["medium"], ["--pixels"], ["--pixels", "1206"], ["large", "small"]):
            self.assertIsNone(pick_simulator.read_mode(wrong), wrong)

    def test_every_workflow_picks_its_phone_here(self):
        """No workflow sorts simctl's list itself, so the folding rule holds
        in each."""
        workflows = SCRIPTS.parent / ".github" / "workflows"
        for path in sorted(workflows.glob("*.yml")):
            with self.subTest(workflow=path.name):
                self.assertNotRegex(path.read_text(encoding="utf-8"), r"simctl list devices|startswith\(.iPhone")
        self.assertIn("pick_simulator.py newest", (workflows / "ci.yml").read_text(encoding="utf-8"))

    def test_runtimes_below_the_target_are_ignored(self):
        listing = {"devices": {RT18: [device("iPhone Old", "small")]}}
        with self.assertRaises(pick_simulator.PickError):
            pick_simulator.choose(listing, PROFILES, "small")

    def test_missing_screen_size_fails_loudly(self):
        with self.assertRaises(pick_simulator.PickError) as caught:
            pick_simulator.choose(self.listing(), {"big": PROFILES["big"]}, "large")
        self.assertIn("iPhone Mid", str(caught.exception))

    def test_nested_capability_keys_are_read(self):
        plists = {"capabilities.plist": {"capabilities": {"ScreenDimensionsCapability": {
            "main-screen-width": 1206, "main-screen-height": 2622, "main-screen-scale": 3}}}}
        self.assertEqual(pick_simulator.screen_points(plists), (402.0, 874.0))

    def test_missing_size_names_the_keys_it_saw(self):
        with self.assertRaises(pick_simulator.PickError) as caught:
            pick_simulator.choose(self.listing(), {**PROFILES, "mid": {"profile.plist": {"modelIdentifier": "x"}}}, "large")
        self.assertIn("profile.plist.modelIdentifier", str(caught.exception))

    def test_runtime_versions_parse(self):
        self.assertEqual(pick_simulator.ios_version(RT26), (26, 2, 0))
        self.assertEqual(pick_simulator.ios_version(RT26 + "-1"), (26, 2, 1))
        self.assertIsNone(pick_simulator.ios_version("com.apple.CoreSimulator.SimRuntime.watchOS-12-0"))


class ContactSheet(unittest.TestCase):
    def make_shots(self, root, audit_text="no issues", reported_text="none", skip=None):
        for config in ("small-ax3", "large-light"):
            folder = root / config
            folder.mkdir(parents=True)
            for state in ("gallery-chips", "gallery-index"):
                if (config, state) == skip:
                    continue
                for screen in (1, 2):
                    (folder / f"{state}-{screen:02d}.png").write_bytes(b"")
                (folder / f"{state}.audit.txt").write_text(audit_text + "\n", encoding="utf-8")
                (folder / f"{state}.reported.txt").write_text(reported_text + "\n", encoding="utf-8")
                (folder / f"{state}.calls.tsv").write_text(
                    "screen\ttype\tseconds\tresult\tload\n"
                    f"{state}-01\tcontrast\t2.5\tran\t12\n{state}-02\tcontrast\t{1.0 if config == 'large-light' else 4.0}\t"
                    f"{'did not run' if state == 'gallery-chips' else 'ran'}\t455\n{state}-01\ttrait\t0.5\tran\t12\n",
                    encoding="utf-8")
            (folder / "baseline.json").write_text(json.dumps({"findings": [
                {"state": "gallery-chips", "type": "contrast", "element": "staticText", "identifier": "",
                 "label": "one", "configs": [config], "reason": ""},
                {"state": "gallery-index", "type": "textClipped", "element": "staticText", "identifier": "x",
                 "label": config, "configs": [config], "reason": ""},
            ]}), encoding="utf-8")

    def summarize(self, root, *rest, **named):
        """contact_sheet.summarize on a scan of `root`, with its counts
        measured outside the clear part, as main passes them."""
        table, audits, reported, calls = contact_sheet.scan(root)
        return contact_sheet.summarize(table, audits, reported, calls,
                                       contact_sheet.measured_outside(audits, reported), *rest, **named)

    def test_every_tour_failure_is_listed_or_logged(self):
        """Each XCTest failure site in the tour carries a tag: an item of
        contact_sheet.py's list of failures only XCTest reports, or
        `logged` for one also written to the audit log."""
        items = set(re.findall(r"^- ([a-z-]+)[,:]", contact_sheet.__doc__, re.M))
        self.assertEqual(items, {"setup", "clear-top", "state", "file"})
        ui = SCRIPTS.parent / "UITests"
        # Every Swift file in UITests is the tour's, so a new file is
        # scanned without a list to keep, except these test cases, which run
        # outside the tour and have no testTour.
        not_tour = {"LaunchTests.swift", "NavigationTests.swift", "StoreShotCapture.swift"}
        files = sorted(ui.rglob("*.swift"))
        for name in not_tour:
            self.assertNotIn("func testTour", (ui / name).read_text(encoding="utf-8"))
        sites = 0
        for path in (p for p in files if p.name not in not_tour):
            lines = path.read_text(encoding="utf-8").split("\n")
            for number, line in enumerate(lines, 1):
                code = line.split("//", 1)[0]
                site = re.search(r"\bXCT(?:Fail|Assert\w*)\(", code)
                # A `try` ends testTour only in its own file; elsewhere it
                # hands its error up to a `try` here.
                thrown = path.name == "ScreenshotTour.swift" and re.search(r"\btry(?![?!])\b", code)
                tag = re.search(r"// tour-failure: ([a-z-]+)\s*$", line)
                if not (site or thrown or tag):
                    continue
                sites += 1
                allowed = items | {"logged"} if site else {"setup", "file", "caught"} if thrown else set()
                with self.subTest(site=f"{path.name}:{number}"):
                    self.assertTrue(tag and tag.group(1) in allowed,
                                    "a tour failure site needs `// tour-failure: <tag>` naming an item of "
                                    "contact_sheet.py's list; `logged` for an assertion the audit log has too, "
                                    "`caught` for a `try` whose catch reports it")
                    if tag and tag.group(1) == "logged":
                        before = [text for text in lines[:number - 1] if text.strip()][-1]
                        self.assertRegex(before, r"\b(?:failed|fails)\.append\(",
                                         "a `logged` site appends its line to the audit log just before it")
        self.assertGreater(sites, 0)

    def test_the_sheet_sums_each_accepted_component(self):
        with tempfile.TemporaryDirectory() as tmp:
            shots = Path(tmp)
            for config in ("small-default", "large-light", "large-dark"):
                (shots / config).mkdir()
            (shots / "small-default" / "components.1-of-2.txt").write_text("go button edge: 3\n"
                                                                          "unused rule: 0\n", encoding="utf-8")
            (shots / "small-default" / "components.2-of-2.txt").write_text("go button edge: 4\n",
                                                                          encoding="utf-8")
            (shots / "large-light" / "components.txt").write_text("go button edge: 0\n", encoding="utf-8")
            (shots / "large-dark" / "components.txt").write_text("", encoding="utf-8")
            (shots / "large-light" / "components-notes.txt").write_text("not a count", encoding="utf-8")
            hits = contact_sheet.component_hits(shots)
            (shots / "large-dark" / "components.txt").write_text("go button edge 3\n", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "large-dark/components.txt: unreadable line"):
                contact_sheet.component_hits(shots)
        self.assertEqual(hits, {"go button edge": {"large-light": 0, "small-default": 7},
                                "unused rule": {"small-default": 0}})
        lines, warnings = contact_sheet.component_lines(hits)
        self.assertEqual(lines, ["### Findings accepted on every state", "",
                                 "UITests/AuditComponents.json; no baseline entry lists them:", "",
                                 "- go button edge: 7 (large-light 0, small-default 7)",
                                 "- unused rule: 0 (small-default 0)", ""])
        self.assertEqual(len(warnings), 2)
        self.assertIn("'go button edge' accepted no finding in large-light;", warnings[0])
        self.assertIn("'unused rule' accepted no finding in small-default;", warnings[1])
        self.assertEqual(contact_sheet.component_lines({}), ([], []))

    def test_the_tour_writes_the_line_the_sheet_reads(self):
        tour = (SCRIPTS.parent / "UITests" / "ScreenshotTour.swift").read_text(encoding="utf-8")
        self.assertIn('"\\($0.key): \\($0.value)\\n"', tour)
        self.assertIn('tagged("components", "txt")', tour)

    def test_the_sheet_lists_each_job_booted_again(self):
        with tempfile.TemporaryDirectory() as tmp:
            shots = Path(tmp)
            for config in ("small-ax3", "large-light"):
                (shots / config).mkdir()
            (shots / "small-ax3" / "rebooted.2-of-4.txt").write_text("was Shutdown before the tour; booted again "
                                                                     "in 40 s\n", encoding="utf-8")
            (shots / "large-light" / "rebooted.txt").write_text("was Shutdown before the tour; booted again in 9 s\n",
                                                                encoding="utf-8")
            (shots / "large-light" / "rebooted-notes.md").write_text("not a note", encoding="utf-8")
            rebooted = contact_sheet.rebooted_jobs(shots)
            (shots / "empty").mkdir()
            self.assertEqual(contact_sheet.rebooted_jobs(shots / "empty"), {})
        self.assertEqual(list(rebooted), [("large-light", None), ("small-ax3", "2-of-4")])
        lines, warnings = contact_sheet.reboot_lines(rebooted)
        self.assertEqual(lines, ["### Simulator booted again before the tour", "",
                                 "2 job(s), left out of TourWeights.proposed.json. This run does not count "
                                 "toward removing a timeout or a known non-run, but a call that ran out of "
                                 "time in it still breaks a row:", "",
                                 "- large-light: was Shutdown before the tour; booted again in 9 s",
                                 "- small-ax3 2-of-4: was Shutdown before the tour; booted again in 40 s", ""])
        self.assertEqual(len(warnings), 2)
        self.assertEqual(contact_sheet.reboot_lines({}), ([], []))
        self.assertEqual(contact_sheet.reboot_reasons(rebooted),
                         ["large-light booted its simulator a second time",
                          "small-ax3 2-of-4 booted its simulator a second time"])

    def test_a_job_booted_again_stays_out_of_the_weights(self):
        timings = {("small-ax3", "1-of-2"): {"seconds": 1, "states": {"gallery-a": 500.0}},
                   ("small-ax3", "2-of-2"): {"seconds": 1, "states": {"gallery-b": 300.0}}}
        proposed = contact_sheet.proposed_weights(timings, self.WEIGHTS, 7, {("small-ax3", "1-of-2"): "note"})
        self.assertEqual(proposed["configs"]["small-ax3"]["seconds"]["gallery-a"],
                         self.WEIGHTS["configs"]["small-ax3"]["seconds"]["gallery-a"])
        self.assertEqual(proposed["configs"]["small-ax3"]["runs"]["gallery-a"],
                         self.WEIGHTS["configs"]["small-ax3"]["runs"]["gallery-a"])
        self.assertEqual(proposed["configs"]["small-ax3"]["seconds"]["gallery-b"], 300)

    def test_configs_keep_the_fixed_order(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            table, audits, reported, calls = contact_sheet.scan(Path(tmp))
        self.assertEqual(list(table), ["large-light", "small-ax3"])
        # The summary's tables take their columns from the table; the counts
        # come from the logs, so both must name the same configurations.
        self.assertEqual((list(audits), list(reported), list(calls)), (list(table),) * 3)
        self.assertEqual([(row.screen, row.type, row.seconds, row.result, row.load)
                          for row in calls["small-ax3"]["gallery-index"]],
                         [("gallery-index-01", "contrast", 2.5, "ran", "12"), ("gallery-index-02", "contrast", 4.0, "ran", "455"),
                          ("gallery-index-01", "trait", 0.5, "ran", "12")])
        self.assertEqual(len(table["large-light"]["gallery-chips"]), 2)

    def test_config_rank_keeps_the_fixed_order_then_names(self):
        configs = ["aaa-other", *reversed(contact_sheet.CONFIG_ORDER)]
        self.assertEqual(sorted(configs, key=contact_sheet.config_rank), [*contact_sheet.CONFIG_ORDER, "aaa-other"])

    def test_clean_run_has_no_problems(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, problems = self.summarize(Path(tmp))
        self.assertEqual(problems, [])
        self.assertIn("| gallery-chips | 2 screens, audit ok | 2 screens, audit ok |", summary)

    def test_audit_issues_are_problems(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp), audit_text="gallery-chips-01: Contrast failed\ngallery-chips-02: Hit region too small")
            _, problems = self.summarize(Path(tmp))
        self.assertTrue(any("2 audit issue(s)" in p for p in problems), problems)

    def test_reported_findings_show_but_do_not_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp), reported_text="gallery-chips-01: [contrast] Contrast nearly passed")
            summary, problems = self.summarize(Path(tmp))
        self.assertEqual(problems, [])
        self.assertIn("| gallery-chips | 2 screens, audit ok, 1 reported | 2 screens, audit ok, 1 reported |", summary)

    def test_call_table_shows_slowest_call_and_calls_that_did_not_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, _ = self.summarize(Path(tmp))
        self.assertIn("| State | contrast | trait |", summary)
        self.assertIn("| gallery-chips | 4.0 s, 2 did not run | 0.5 s |", summary)
        self.assertIn("| gallery-index | 4.0 s | 0.5 s |", summary)

    RETRIED = "gallery-chips-01: [elementDetection] retried after the audit's time limit; first call 18.9 s"

    def test_retried_calls_are_listed_not_issues_and_meet_a_ceiling(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp), audit_text=self.RETRIED)
            summary, problems = self.summarize(Path(tmp))
            retried = contact_sheet.retried_calls(contact_sheet.scan(Path(tmp))[1])
        self.assertIn("| gallery-chips | 2 screens, audit ok | 2 screens, audit ok |", summary)
        self.assertIn(f"- large-light: {self.RETRIED}", summary)
        # make_shots writes the line on two states per configuration.
        self.assertEqual(retried, {"large-light": [self.RETRIED] * 2, "small-ax3": [self.RETRIED] * 2})
        self.assertEqual(len(problems), 2, problems)
        self.assertIn("large-light: 2 audit calls retried after the audit's time limit, over the ceiling of 1",
                      problems[0])
        self.assertEqual(contact_sheet.retry_problems({"large-light": [self.RETRIED]}, {}), [])
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, _ = self.summarize(Path(tmp))
        self.assertIn("### Audit calls retried", summary)
        self.assertIn("None in any configuration.", summary)

    def test_a_moved_retry_is_a_retry(self):
        moved = self.RETRIED + "; second call on gallery-chips-01-moved.png"
        self.assertEqual(contact_sheet.audit_result(moved), "ok")
        self.assertEqual(contact_sheet.audit_result(moved + " | late"), "1")

    def test_a_moved_second_call_counts_for_the_screen_it_moved(self):
        # The tour logs both calls under the screen's own name.
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            for config in ("large-light", "small-ax3"):
                folder = Path(tmp) / config
                (folder / "gallery-chips-02-moved.png").write_bytes((folder / "gallery-chips-02.png").read_bytes())
                log = folder / "gallery-chips.calls.tsv"
                rows = log.read_text(encoding="utf-8").replace("\tdid not run\t", "\tretried\t")
                log.write_text(rows + "gallery-chips-02\tcontrast\t0.6\tran\t300\n", encoding="utf-8")
            table, _, _, calls = contact_sheet.scan(Path(tmp))
            _, problems = contact_sheet.timeout_floor(table, calls, self.CHIPS, self.LIGHT, known={})
        self.assertEqual(problems, [])
        self.assertEqual([png.stem for png in table["large-light"]["gallery-chips"]],
                         ["gallery-chips-01", "gallery-chips-02"])

    def test_the_ceiling_does_not_count_a_retry_on_a_known_non_run(self):
        other = self.RETRIED.replace("chips-01", "chips-02")
        retried = {"large-light": [self.RETRIED, other]}
        named = ("large-light", "gallery-chips", "elementDetection", "gallery-chips-01")
        self.assertEqual(contact_sheet.retry_problems(retried, {named}), [])
        self.assertIn(self.RETRIED, "\n".join(contact_sheet.retry_section(retried)))
        for miss in (("small-ax3", *named[1:]), (named[0], "gallery", *named[2:]), (*named[:2], "contrast", named[3]),
                     (*named[:3], "gallery-chips-03")):
            self.assertEqual(len(contact_sheet.retry_problems(retried, {miss})), 1, miss)

    def test_a_retried_line_that_drifted_or_sits_beside_an_issue_is_counted(self):
        drifted = self.RETRIED.replace("18.9 s", "18.94 s")
        self.assertEqual(contact_sheet.audit_result(drifted), "1")
        self.assertEqual(contact_sheet.audit_result(self.RETRIED + " | late"), "1")
        self.assertEqual(contact_sheet.audit_result("gallery-chips-01: Contrast failed\n" + self.RETRIED), "1")
        self.assertEqual(contact_sheet.audit_result(self.RETRIED), "ok")
        self.assertEqual(contact_sheet.retried_calls({"large-light": {"gallery-chips": drifted}}), {})

    def test_call_table_counts_retried_calls(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            (Path(tmp) / "large-light" / "gallery-index.calls.tsv").write_text(
                "screen\ttype\tseconds\tresult\tload\ngallery-index-01\tcontrast\t18.9\tretried\t300\n"
                "gallery-index-01\tcontrast\t0.6\tran\t300\n", encoding="utf-8")
            summary, _ = self.summarize(Path(tmp))
        self.assertIn("| gallery-index | 18.9 s, 1 retried | 0.5 s |", summary)

    # make_shots: gallery-chips-02's contrast call did not run in either
    # configuration; every other screen ran it.
    CHIPS = [("gallery-chips", "contrast", ["large-light", "small-ax3"])]
    LIGHT = {"large-light": "light", "small-ax3": "light"}
    # make_shots' states: a full run of its tour.
    STATES = ["gallery-chips", "gallery-index"]

    def test_every_call_that_did_not_run_is_listed_with_its_load(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, _ = self.summarize(Path(tmp), timeouts=[])
        self.assertIn("### Audit calls that did not run", summary)
        self.assertIn("- large-light: gallery-chips-02 [contrast] did not run after 1.0 s, load 455; "
                      "not judged in light this run", summary)
        self.assertIn("- small-ax3: gallery-chips-02 [contrast] did not run after 4.0 s, load 455; "
                      "not judged in light this run", summary)

    def test_a_non_run_is_marked_only_when_its_colour_scheme_ran_the_screen_nowhere(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            tsv = Path(tmp) / "small-ax3" / "gallery-chips.calls.tsv"
            tsv.write_text(tsv.read_text(encoding="utf-8").replace("did not run", "ran"), encoding="utf-8")
            summary, _ = self.summarize(Path(tmp), timeouts=self.CHIPS, appearances=self.LIGHT)
            # The same screen ran in the other scheme only: still not judged.
            dark, _ = self.summarize(Path(tmp), timeouts=self.CHIPS, appearances={**self.LIGHT, "large-light": "dark"})
        self.assertIn("- large-light: gallery-chips-02 [contrast] did not run after 1.0 s, load 455\n", summary)
        self.assertIn("- large-light: gallery-chips-02 [contrast] did not run after 1.0 s, load 455; "
                      "not judged in dark this run\n", dark)

    def test_the_colour_schemes_come_from_the_screenshots_matrix(self):
        self.assertEqual(contact_sheet.tour_appearances(), {"large-light": "light", "large-dark": "dark",
                                                          "small-default": "light", "small-ax3": "light"})

    def test_a_configuration_the_matrix_does_not_name_is_its_own_scheme(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            tsv = Path(tmp) / "small-ax3" / "gallery-chips.calls.tsv"
            tsv.write_text(tsv.read_text(encoding="utf-8").replace("did not run", "ran"), encoding="utf-8")
            # Neither configuration is in the matrix: small-ax3's run does not
            # judge large-light's screen.
            summary, _ = self.summarize(Path(tmp), timeouts=self.CHIPS, appearances={})
        self.assertIn("- large-light: gallery-chips-02 [contrast] did not run after 1.0 s, load 455; not judged in "
                      "large-light this run\n", summary)

    def test_a_timeout_screen_no_configuration_ran_fails_the_floor(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            # Another type that ran on the screen does not meet the floor.
            for config in ("large-light", "small-ax3"):
                with (Path(tmp) / config / "gallery-chips.calls.tsv").open("a", encoding="utf-8") as tsv:
                    tsv.write("gallery-chips-02\ttrait\t0.5\tran\t12\n")
            _, problems = self.summarize(Path(tmp), timeouts=self.CHIPS)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("gallery-chips-02: the [contrast] audit call ran in no configuration (large-light, small-ax3)",
                      problems[0])
        self.assertIn("Rerun each of those tour jobs once with its own \"Re-run this job\"", problems[0])
        # A sharded configuration is named by the shard job that toured the state.
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            timings = {("small-ax3", "1-of-2"): {"states": {"gallery-chips": 3.0}},
                       ("small-ax3", "2-of-2"): {"states": {"gallery-index": 3.0}},
                       ("large-light", None): {"states": {"gallery-chips": 3.0}}}
            jobs = contact_sheet.shard_jobs(timings, {"small-ax3": 2})
            _, problems = self.summarize(Path(tmp), timeouts=self.CHIPS, jobs=jobs)
            # A state two shards toured names both; one no timing file names
            # (a job stopped before writing it) names every shard.
            timings[("small-ax3", "2-of-2")]["states"]["gallery-chips"] = 1.0
            _, both = self.summarize(Path(tmp), timeouts=self.CHIPS, jobs=contact_sheet.shard_jobs(timings, {"small-ax3": 2}))
            del timings[("small-ax3", "1-of-2")], timings[("small-ax3", "2-of-2")]
            _, unknown = self.summarize(Path(tmp), timeouts=self.CHIPS,
                                        jobs=contact_sheet.shard_jobs(timings, {"small-ax3": 2}))
        self.assertEqual(jobs, {("small-ax3", None): ["small-ax3 1-of-2", "small-ax3 2-of-2"],
                                ("small-ax3", "gallery-chips"): ["small-ax3 1-of-2"],
                                ("small-ax3", "gallery-index"): ["small-ax3 2-of-2"]})
        self.assertIn("ran in no configuration (large-light, small-ax3 1-of-2);", problems[0])
        self.assertIn("ran in no configuration (large-light, small-ax3 1-of-2, small-ax3 2-of-2);", both[0])
        self.assertIn("ran in no configuration (large-light, small-ax3 1-of-2, small-ax3 2-of-2);", unknown[0])

    def test_one_configuration_that_ran_the_screen_meets_the_floor(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            tsv = Path(tmp) / "small-ax3" / "gallery-chips.calls.tsv"
            tsv.write_text(tsv.read_text(encoding="utf-8").replace("did not run", "ran"), encoding="utf-8")
            summary, problems = self.summarize(Path(tmp), timeouts=self.CHIPS)
        self.assertEqual(problems, [])
        self.assertIn("- large-light: gallery-chips-02 [contrast] did not run", summary)
        # A call of another type (trait) that ran does not count.
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            _, problems = self.summarize(Path(tmp), timeouts=[("gallery-chips", "trait", ["large-light"])])
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("gallery-chips-02: the [trait] audit call ran in no configuration", problems[0])

    def test_a_run_with_every_call_run_counts_toward_removing_the_timeouts(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            for tsv in Path(tmp).glob("*/*.calls.tsv"):
                tsv.write_text(tsv.read_text(encoding="utf-8").replace("did not run", "ran"), encoding="utf-8")
            full = dict(timeouts=self.CHIPS, appearances=self.LIGHT, tour_states=self.STATES)
            summary, problems = self.summarize(Path(tmp), **full)
            # Partial runs: a configuration of the matrix logged nothing (a
            # job's artifact missing), or a tour state no configuration
            # logged (an only: run).
            missing, _ = self.summarize(Path(tmp), **{**full, "appearances": {**self.LIGHT, "large-dark": "dark"}})
            only, _ = self.summarize(Path(tmp), **{**full, "tour_states": [*self.STATES, "gallery-places"]})
            # A screen with no row of the timeout's type in its own
            # configuration, though another configuration ran it.
            tsv = Path(tmp) / "small-ax3" / "gallery-chips.calls.tsv"
            tsv.write_text("".join(line for line in tsv.read_text(encoding="utf-8").splitlines(keepends=True)
                                   if not line.startswith("gallery-chips-02\tcontrast")), encoding="utf-8")
            unran, unran_problems = self.summarize(Path(tmp), **full)
        self.assertEqual(problems, [])
        self.assertEqual(unran_problems, [])
        self.assertIn("None in any configuration.\n\nToward removing each timeout (its `removeWhen` in "
                      "AuditPolicy.swift; the design module maintainer removes it after two full runs in a row meet "
                      "that):\n\n- gallery-chips [contrast]: every screen ran it in every configuration.\n", summary)
        self.assertIn("- gallery-chips [contrast]: no call ran for small-ax3 gallery-chips-02.\n", unran)
        for text, unlogged in ((missing, "large-dark (every state)"),
                               (only, "large-light gallery-places, small-ax3 gallery-places")):
            self.assertIn(f"- Not a full run, so it counts toward none: no calls were logged for {unlogged}.\n", text)
            self.assertNotIn("- gallery-chips [contrast]:", text)

    def test_a_known_non_run_is_measured_by_hand_and_not_counted_by_the_floor(self):
        def known(screen, *configs, state="gallery-chips"):
            return {(config, state, "contrast", screen): ("1", "lowest 6.12:1") for config in configs}
        both = known("gallery-chips-02", "large-light", "small-ax3")
        full = dict(timeouts=self.CHIPS, appearances=self.LIGHT, tour_states=self.STATES)
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, problems = self.summarize(Path(tmp), **full, known=both)
            # Known in one configuration only, or on another screen: the
            # floor still counts the screen.
            _, one = self.summarize(Path(tmp), **full, known=known("gallery-chips-02", "large-light"))
            _, other = self.summarize(Path(tmp), **full, known=known("gallery-chips-01", "large-light", "small-ax3"))
            # A known non-run whose call ran, and one no longer on the page;
            # and the same in a run that is not full.
            shrinking = dict(timeouts=[*self.CHIPS, ("gallery-index", "contrast", [])],
                             known={**both, **known("gallery-index-02", "large-light", state="gallery-index"),
                                    **known("gallery-index-03", "small-ax3", state="gallery-index")})
            gone, _ = self.summarize(Path(tmp), **{**full, **shrinking})
            only, _ = self.summarize(Path(tmp), **{**full, **shrinking, "tour_states": [*self.STATES, "gallery-map"]})
            # A known screen whose call left no row: it never logged, which
            # no timeout allows.
            tsv = Path(tmp) / "small-ax3" / "gallery-chips.calls.tsv"
            tsv.write_text("".join(line for line in tsv.read_text(encoding="utf-8").splitlines(keepends=True)
                                   if not line.startswith("gallery-chips-02\tcontrast")), encoding="utf-8")
            _, unlogged = self.summarize(Path(tmp), **full, known=both)
        self.assertEqual(problems, [])
        self.assertIn("- large-light: gallery-chips-02 [contrast] did not run after 1.0 s, load 455; a known non-run, "
                      "not judged by the audit; measured by hand in run 1: lowest 6.12:1\n", summary)
        self.assertNotIn("not judged in light", summary)
        self.assertNotIn("Known non-runs (AuditPolicy.swift) whose first call ran", summary)
        for floor in (one, other, unlogged):
            self.assertEqual(len(floor), 1, floor)
            self.assertTrue(floor[0].startswith("gallery-chips-02: the [contrast] audit call ran in no configuration "
                                                "(large-light, small-ax3); "), floor)
        self.assertIn("after two full runs in a row that show it, the design module maintainer takes the entry out:"
                      "\n\n- large-light: gallery-index-02 [contrast] ran in 1.0 s\n- small-ax3: gallery-index-03 is "
                      "not on the page this run\n\n", gone)
        self.assertIn("- small-ax3: gallery-index-03 is not on the page this run\n- Not a full run, so it counts "
                      "toward none: no calls were logged for large-light gallery-map, small-ax3 gallery-map.\n", only)

    def test_a_known_non_run_that_needed_a_second_call_stays(self):
        # Only the first call running lets the entry go. A second call that
        # also ran out of time is listed with the calls that did not run; a
        # retry on another screen holds neither the entry nor the timeout.
        named = {("large-light", "gallery-chips", "contrast", "gallery-chips-02"): ("1", "lowest 6.12:1")}
        full = dict(timeouts=self.CHIPS, appearances=self.LIGHT, tour_states=self.STATES, known=named)
        summaries = {}
        for case, screen, second in (("ran", None, None), ("retried", "gallery-chips-02", "ran"),
                                     ("twice", "gallery-chips-02", "did not run"),
                                     ("other", "gallery-chips-01", "ran")):
            with tempfile.TemporaryDirectory() as tmp:
                self.make_shots(Path(tmp))
                for config in self.LIGHT:
                    log = Path(tmp) / config / "gallery-chips.calls.tsv"
                    rows = log.read_text(encoding="utf-8").replace("\tdid not run\t", "\tran\t")
                    if screen and config == "large-light":
                        rows = "".join(line.replace("\tran\t", "\tretried\t") + line.replace("\tran\t", f"\t{second}\t")
                                       if line.startswith(f"{screen}\tcontrast") else line
                                       for line in rows.splitlines(keepends=True))
                    log.write_text(rows, encoding="utf-8")
                summaries[case], problems = self.summarize(Path(tmp), **full)
                self.assertEqual(problems, [])
        goes, stays = "takes the entry out:", "Known non-runs that stay:"
        for case in ("ran", "other"):
            self.assertIn(goes, summaries[case])
            self.assertNotIn(stays, summaries[case])
            self.assertIn("- gallery-chips [contrast]: every screen ran it in every configuration.\n", summaries[case])
        self.assertNotIn(goes, summaries["twice"])
        self.assertNotIn(stays, summaries["twice"])
        self.assertIn("- gallery-chips [contrast]: no call ran for large-light gallery-chips-02.\n", summaries["twice"])
        self.assertNotIn(goes, summaries["retried"])
        self.assertIn(stays, summaries["retried"])
        self.assertIn("\n- large-light gallery-chips-02 [contrast]\n", summaries["retried"])
        self.assertIn("- gallery-chips [contrast]: every screen ran it in every configuration. It stays: known "
                      "non-runs needed a second call (large-light gallery-chips-02).\n", summaries["retried"])

    def test_each_timeout_gets_its_own_verdict(self):
        # gallery-chips-02's contrast call did not run anywhere; every
        # gallery-index call ran. Only the chips timeout is held back.
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            named = dict(timeouts=[*self.CHIPS, ("gallery-index", "contrast", [])], appearances=self.LIGHT,
                         tour_states=self.STATES)
            summary, plain_problems = self.summarize(Path(tmp), **named)
            # A job that stopped mid-state logged only the screens it reached.
            cut, _ = self.summarize(Path(tmp), **named, unfinished=["small-ax3: no baseline from shard(s) 2-of-2"])
            # A job booted a second time: the run counts toward no verdict,
            # and that is not a problem.
            booted, booted_problems = self.summarize(
                Path(tmp), **named, not_counted=["small-ax3 1-of-2 booted its simulator a second time"])
        self.assertIn("- Not a full run, so it counts toward none: small-ax3: no baseline from shard(s) 2-of-2.\n", cut)
        self.assertNotIn("every screen ran it", cut)
        self.assertIn("- Counts toward none: small-ax3 1-of-2 booted its simulator a second time.\n", booted)
        self.assertNotIn("Not a full run", booted)
        self.assertNotIn("every screen ran it", booted)
        self.assertEqual(booted_problems, plain_problems)
        self.assertIn("- small-ax3: gallery-chips-02 [contrast] did not run after 4.0 s, load 455; "
                      "not judged in light this run\n", summary)
        self.assertIn("- gallery-chips [contrast]: no call ran for large-light gallery-chips-02, "
                      "small-ax3 gallery-chips-02.\n- gallery-index [contrast]: every screen ran it in every "
                      "configuration.\n", summary)

    def test_a_screen_with_no_call_row_fails_the_floor(self):
        # A PNG with no row of the type: the call never logged, so it never ran.
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            (Path(tmp) / "small-ax3" / "gallery-index-03.png").write_bytes(b"")
            for tsv in Path(tmp).glob("*/*.calls.tsv"):
                tsv.write_text(tsv.read_text(encoding="utf-8").replace("did not run", "ran"), encoding="utf-8")
            table, audits, reported, calls = contact_sheet.scan(Path(tmp))
            lines, problems = contact_sheet.timeout_floor(table, calls, [("gallery-index", "contrast", [])], self.LIGHT,
                                                          tour_states=self.STATES)
        self.assertEqual(len(problems), 1, problems)
        self.assertTrue(problems[0].startswith("gallery-index-03: the [contrast] audit call ran in no configuration "
                                               "(small-ax3); "), problems)
        # No call is marked "did not run", yet the timeout does not count it.
        self.assertIn("None in any configuration.", lines)
        self.assertIn("- gallery-index [contrast]: no call ran for small-ax3 gallery-index-03.", lines)

    def test_the_shipped_timeouts_feed_the_floor(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            table, audits, reported, calls = contact_sheet.scan(Path(tmp))
        table["large-light"]["gallery-places"] = [Path("gallery-places-01.png")]
        _, problems = contact_sheet.summarize(table, audits, reported, calls,
                                              contact_sheet.measured_outside(audits, reported))
        self.assertIn("gallery-places-01: the [contrast] audit call ran in no configuration", " ".join(problems))

    def test_a_call_row_in_another_shape_stops_the_sheet(self):
        for row in ("gallery-index-01\tcontrast\t2.5\tran", "gallery-index-01\tcontrast\t2.5\tskipped\t12"):
            with self.assertRaises(ValueError):
                contact_sheet.read_calls("screen\ttype\tseconds\tresult\tload\n" + row + "\n")
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            (Path(tmp) / "large-light" / "gallery-index.calls.tsv").write_text(
                "screen\ttype\tseconds\tresult\ngallery-index-01\tcontrast\t2.5\tran\n", encoding="utf-8")
            with self.assertRaises(ValueError) as caught:
                contact_sheet.scan(Path(tmp))
        self.assertIn("gallery-index.calls.tsv", str(caught.exception))

    def test_baselines_merge_across_configs(self):
        committed = [{"state": "gallery-chips", "type": "contrast", "element": "staticText", "identifier": "",
                      "label": "one", "configs": ["large-light"], "reason": "kept"},
                     {"state": "gallery-chips", "type": "contrast", "element": "button", "identifier": "",
                      "label": "one", "configs": ["large-light"], "reason": "another element"}]
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            merged = contact_sheet.proposed_baseline(Path(tmp), committed)
        entry = {"type": "textClipped", "element": "staticText", "identifier": "x"}
        self.assertEqual(merged["findings"], [
            {"state": "gallery-chips", "type": "contrast", "element": "staticText", "identifier": "", "label": "one",
             "configs": ["large-light", "small-ax3"], "reason": "kept"},
            {"state": "gallery-index", **entry, "label": "large-light", "configs": ["large-light"], "reason": ""},
            {"state": "gallery-index", **entry, "label": "small-ax3", "configs": ["small-ax3"], "reason": ""},
        ])

    def test_measured_outside_is_counted_per_type_and_config(self):
        line = "gallery-chips-01: [contrast] Contrast failed | staticText 'One' frame=(1, 2, 3, 4) measured={}"
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp), reported_text=line.format("outside") + "\n" + line.format("whole"))
            summary, problems = self.summarize(Path(tmp))
        self.assertEqual(problems, [])
        # Two states per configuration, one outside tag each.
        self.assertIn("| contrast | 2 | 2 |", summary)
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, _ = self.summarize(Path(tmp))
        self.assertIn("### Measured outside the clear part", summary)
        self.assertIn("None in any configuration.", summary)

    def test_text_on_apples_map_is_listed_per_config_and_fails_nothing(self):
        ledger = (SCRIPTS.parent / "Packages/WSIEKit/Sources/TourAudit/AuditLedger.swift").read_text(encoding="utf-8")
        self.assertIn(contact_sheet.LIVE_MAP_TAG + '")', ledger)
        line = "gallery-index-0{}: [elementDetection] Potentially inaccessible text | no element | x | text {}"
        text = "\n".join([line.format(1, contact_sheet.LIVE_MAP_TAG), line.format(2, contact_sheet.LIVE_MAP_TAG),
                          line.format(2, "(AuditPolicy.mapLegalLink)")])
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp), reported_text=text)
            (Path(tmp) / "small-ax3" / "gallery-index.reported.txt").write_text("none\n", encoding="utf-8")
            with mock.patch.object(contact_sheet, "live_map", return_value=("gallery-index", "t", "elementDetection")):
                summary, problems = self.summarize(Path(tmp))
            self.assertEqual(problems, [])
            self.assertIn("- large-light: 2 (gallery-index-01, gallery-index-02)\n- small-ax3: 0\n", summary)
            summary, _ = self.summarize(Path(tmp))
        self.assertIn("No configuration toured nearby-apple-map.", summary)

    def shard(self, root, tags):
        """small-ax3 as shards, one baseline per tag ("1-of-2")."""
        folder = root / "small-ax3"
        (folder / "baseline.json").unlink()
        for tag in tags:
            (folder / f"baseline.{tag}.json").write_text(json.dumps({"findings": [
                {"state": "gallery-chips", "type": "contrast", "element": "staticText", "identifier": "",
                 "label": tag, "configs": ["small-ax3"], "reason": ""}]}), encoding="utf-8")

    def test_complete_shards_have_no_problems_and_merge(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            self.shard(Path(tmp), ["1-of-2", "2-of-2"])
            problems = contact_sheet.shard_problems(Path(tmp))
            labels = {e["label"] for e in contact_sheet.proposed_baseline(Path(tmp), [])["findings"]
                      if e["configs"] == ["small-ax3"]}
        self.assertEqual(problems, [])
        self.assertEqual(labels, {"1-of-2", "2-of-2"})

    def test_a_lost_shard_is_a_problem(self):
        cases = [(["1-of-3", "3-of-3"], "small-ax3: no baseline from shard(s) 2-of-3"),
                 (["1-of-2", "2-of-3"], "small-ax3: shard baselines of different counts [2, 3]"),
                 ([], "small-ax3: no baseline file, so the tour or one of its shards did not finish")]
        for files, problem in cases:
            with self.subTest(files=files), tempfile.TemporaryDirectory() as tmp:
                self.make_shots(Path(tmp))
                self.shard(Path(tmp), files)
                self.assertEqual(contact_sheet.shard_problems(Path(tmp)), [problem])
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            (Path(tmp) / "small-ax3" / "baseline.1-of-1.json").write_text('{"findings": []}', encoding="utf-8")
            self.assertEqual(contact_sheet.shard_problems(Path(tmp)), ["small-ax3: both baseline.json and shard baselines"])

    def test_a_configuration_or_shard_count_off_the_matrix_is_a_problem(self):
        # Fourth blind review of PR 3, L2: a job whose build failed uploads
        # nothing, and the other checks read only the folders that arrived.
        configs = ["small-ax3", "large-dark", "large-light"]
        cases = [(None, ["large-dark: no folder, so no job of this configuration uploaded its tour",
                         "small-ax3: baselines from whole, but the matrix runs it 2 shards"]),
                 (["1-of-2", "2-of-2"], ["large-dark: no folder, so no job of this configuration uploaded its tour"]),
                 # A lost shard of the right count is shard_problems's to report.
                 (["2-of-2"], ["large-dark: no folder, so no job of this configuration uploaded its tour"]),
                 (["1-of-3", "2-of-3", "3-of-3"],
                  ["large-dark: no folder, so no job of this configuration uploaded its tour",
                   "small-ax3: baselines from 3 shards, but the matrix runs it 2 shards"]),
                 ([], ["large-dark: no folder, so no job of this configuration uploaded its tour"])]
        for tags, expected in cases:
            with self.subTest(tags=tags), tempfile.TemporaryDirectory() as tmp:
                self.make_shots(Path(tmp))
                if tags is not None:
                    self.shard(Path(tmp), tags)
                self.assertEqual(contact_sheet.matrix_problems(Path(tmp), configs, {"small-ax3": 2}), expected)
        with tempfile.TemporaryDirectory() as tmp:
            # Mixed layouts are shard_problems's to report, not this check's.
            self.make_shots(Path(tmp))
            self.shard(Path(tmp), ["1-of-2"])
            (Path(tmp) / "small-ax3" / "baseline.json").write_text('{"findings": []}', encoding="utf-8")
            self.assertEqual(contact_sheet.matrix_problems(Path(tmp), ["small-ax3"], {"small-ax3": 2}), [])
            self.assertTrue(contact_sheet.shard_problems(Path(tmp)))
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            self.assertEqual(contact_sheet.matrix_problems(Path(tmp), ["large-light"], {"large-light": 2}),
                             ["large-light: baselines from whole, but the matrix runs it 2 shards"])

    def test_the_matrix_is_read_from_the_workflow(self):
        self.assertEqual(sorted(contact_sheet.tour_configs(), key=contact_sheet.config_rank), contact_sheet.CONFIG_ORDER)
        counts = contact_sheet.matrix_shard_counts()
        self.assertLessEqual(set(counts), set(contact_sheet.CONFIG_ORDER))
        self.assertTrue(all(isinstance(n, int) and n >= 2 for n in counts.values()), counts)

    def test_main_lists_a_count_measured_outside_and_it_changes_no_problem_or_status(self):
        line = "gallery-chips-01: [contrast] Contrast failed | x frame=(0, 0, 1, 1) before=[] measured={} | y"
        runs = {}
        for place in ("whole", "outside"):
            with tempfile.TemporaryDirectory() as tmp:
                self.make_shots(Path(tmp) / "shots", reported_text=line.format(place))
                out, err = io.StringIO(), io.StringIO()
                with mock.patch.object(sys, "argv", ["contact_sheet.py", str(Path(tmp) / "shots"), str(Path(tmp) / "out")]), \
                        mock.patch.object(contact_sheet, "sheet"), mock.patch("sys.stdout", out), \
                        mock.patch("sys.stderr", err):
                    status = contact_sheet.main()
            runs[place] = status, err.getvalue(), out.getvalue().partition("### Problems")[2]
            self.assertEqual("| contrast | 2 | 2 |" in out.getvalue(), place == "outside")
        self.assertIn("### Problems", out.getvalue())
        self.assertEqual(runs["whole"], runs["outside"])

    def test_main_leaves_a_job_booted_again_out_of_the_weights_and_verdicts(self):
        with tempfile.TemporaryDirectory() as tmp:
            shots, out = Path(tmp) / "shots", Path(tmp) / "out"
            self.make_shots(shots)
            (shots / "large-light" / "timing.json").write_text('{"seconds": 800, "states": {"gallery-index": 777}}',
                                                              encoding="utf-8")
            (shots / "large-light" / "rebooted.txt").write_text("was Shutdown before the tour\n", encoding="utf-8")
            stdout = io.StringIO()
            with mock.patch.object(sys, "argv", ["contact_sheet.py", str(shots), str(out)]), \
                    mock.patch.object(contact_sheet, "sheet"), mock.patch("sys.stdout", stdout), \
                    mock.patch("sys.stderr", io.StringIO()), \
                    mock.patch.object(contact_sheet, "audit_timeouts",
                                      return_value=[("gallery-index", "contrast", [])]):
                contact_sheet.main()
            proposed = json.loads((out / "TourWeights.proposed.json").read_text(encoding="utf-8"))
        committed = strict_json.read(contact_sheet.TOUR_WEIGHTS)
        self.assertEqual(proposed["configs"]["large-light"]["seconds"]["gallery-index"],
                         committed["configs"]["large-light"]["seconds"]["gallery-index"])
        self.assertIn("large-light booted its simulator a second time", stdout.getvalue())

    def run_main(self, tmp, *plan):
        """contact_sheet.main on make_shots's two configurations; its status
        and stderr."""
        self.make_shots(Path(tmp) / "shots")
        err = io.StringIO()
        with mock.patch.object(sys, "argv", ["contact_sheet.py", str(Path(tmp) / "shots"), str(Path(tmp) / "out"),
                                             *plan]), \
                mock.patch.object(contact_sheet, "sheet"), mock.patch("sys.stdout", io.StringIO()), \
                mock.patch("sys.stderr", err):
            return contact_sheet.main(), err.getvalue()

    def test_a_draft_is_judged_by_the_plan_it_ran(self):
        # Draft run 49404624620: the scope job ran large-light whole, and the
        # sheet judged it by TourMatrix.json's shards.
        # The draft's rows, one job per configuration, for make_shots's two.
        rows = [row for row in tour_scope.one_job_each(tour_plan.tour_matrix())
                if row["config"] in ("large-light", "small-ax3")]
        with tempfile.TemporaryDirectory() as tmp:
            _, err = self.run_main(tmp)
        count = len(tour_plan.tour_shards()[0]["large-light"])
        self.assertIn(f"large-light: baselines from whole, but the matrix runs it {count} shards", err)
        with tempfile.TemporaryDirectory() as tmp:
            _, err = self.run_main(tmp, json.dumps({"include": rows}))
        self.assertNotIn("but the matrix runs it", err)
        self.assertNotIn("no folder", err)
        sharded = [dict(rows[0], shard="1-of-2"), dict(rows[0], shard="2-of-2"), rows[1]]
        with tempfile.TemporaryDirectory() as tmp:
            _, err = self.run_main(tmp, json.dumps({"include": sharded}))
        self.assertIn("large-light: baselines from whole, but the matrix runs it 2 shards", err)
        for plan in ("[]", "null", '{"include": []}', json.dumps({"include": [{"config": "large-light"}]}), "{"):
            with self.subTest(plan=plan), tempfile.TemporaryDirectory() as tmp:
                status, err = self.run_main(tmp, plan)
            self.assertEqual((status, err.startswith("error: PLAN is not the tour's matrix")), (1, True), err)
            self.assertNotIn("TourMatrix.json", err)

    def test_main_stops_on_a_matrix_with_two_appearances_for_one_configuration(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp) / "shots")
            err = io.StringIO()
            with mock.patch.object(sys, "argv", ["contact_sheet.py", str(Path(tmp) / "shots"), str(Path(tmp) / "out")]), \
                    mock.patch.object(contact_sheet, "sheet"), mock.patch("sys.stdout", io.StringIO()), \
                    mock.patch("sys.stderr", err), \
                    mock.patch.object(contact_sheet, "tour_appearances",
                                      side_effect=ValueError("screenshots.yml gives small-ax3 two appearances")):
                status = contact_sheet.main()
        self.assertEqual(status, 1)
        self.assertEqual(err.getvalue(), "error: screenshots.yml gives small-ax3 two appearances\n")

    def test_shard_problems_reach_the_summary(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, problems = self.summarize(Path(tmp), ["lost"])
        self.assertEqual(problems, ["lost"])
        self.assertIn("- lost", summary)

    def test_committed_baseline_is_read(self):
        self.assertTrue(contact_sheet.COMMITTED_BASELINE.is_file())

    WEIGHTS = {"configs": {"small-ax3": {"runs": {"gallery-a": 1, "gallery-b": 1, "gallery-c": 1},
                                         "seconds": {"gallery-a": 100, "gallery-b": 50, "gallery-c": 40}},
                           "large-light": {"runs": {"gallery-a": 2, "gallery-b": 2, "gallery-c": 2},
                                           "seconds": {"gallery-a": 10, "gallery-b": 400, "gallery-c": 4}}},
               "estimates": {}}
    ORDER = ["gallery-a", "gallery-b", "gallery-c"]

    def times(self, **changes):
        """Two small-ax3 shards that took their weights (the split gives
        gallery-a to 1-of-2, b and c to 2-of-2) and a whole large-light run."""
        timings = {("small-ax3", "1-of-2"): {"seconds": 160.0, "states": {"gallery-a": 100.0}},
                   ("small-ax3", "2-of-2"): {"seconds": 150.0, "states": {"gallery-b": 50.0, "gallery-c": 40.0}},
                   ("large-light", None): {"seconds": 500.0, "states": {"gallery-a": 10.0, "gallery-b": 400.0}}}
        for key, change in changes.items():
            config, _, tag = key.partition("_")
            timings[(config.replace("small", "small-ax3").replace("large", "large-light"), tag or None)].update(change)
        return contact_sheet.tour_time(timings, self.WEIGHTS, self.ORDER)

    def test_times_on_their_weights_give_no_warning(self):
        lines, warnings, problems = self.times()
        self.assertEqual((warnings, problems), ([], []))
        self.assertIn("| small-ax3 1-of-2 | 2.7 min | 1.7 min | 60 s |", lines)
        self.assertLess(lines.index("| large-light | 8.3 min | 6.8 min | 90 s |"),
                        lines.index("| small-ax3 1-of-2 | 2.7 min | 1.7 min | 60 s |"))

    def test_a_job_past_the_rule_warns(self):
        budget = contact_sheet.TOUR_STEP_BUDGET
        _, warnings, _ = self.times(**{"large": {"seconds": float(budget)}})
        self.assertTrue(all("minute rule" not in w for w in warnings), warnings)
        lines, warnings, problems = self.times(**{"large": {"seconds": budget + 1.0}})
        self.assertEqual(problems, [])
        self.assertTrue(any(w.startswith("large-light: the tour took 30.0 min, over the 30-minute rule") for w in warnings),
                        warnings)
        self.assertIn("Warnings:", lines)

    def test_time_outside_the_states_past_the_allowance_warns(self):
        overhead = contact_sheet.TOUR_OVERHEAD
        _, warnings, _ = self.times(**{"small_1-of-2": {"seconds": 100.0 + overhead}})
        self.assertEqual(warnings, [])
        _, warnings, _ = self.times(**{"small_1-of-2": {"seconds": 101.0 + overhead}})
        self.assertEqual(warnings, [f"small-ax3 1-of-2: {overhead + 1} s outside the tour states, over the {overhead} s "
                                    "allowance (TOUR_OVERHEAD in scripts/screenshots/tour_plan.py); raise it if this repeats"])

    def test_a_state_far_from_its_configurations_weight_warns(self):
        _, warnings, _ = self.times(**{"large": {"states": {"gallery-a": 100.0, "gallery-b": 400.0}, "seconds": 600.0}})
        self.assertEqual([w for w in warnings if "apart" in w], [
            f"large-light: gallery-a took 100 s against a weight of 10 s, more than {contact_sheet.STALE_WEIGHT_FACTOR}x "
            "apart; if that holds, copy it from TourWeights.proposed.json where the configuration "
            f"{tour_plan.MAY_STAMP}"])
        weights = {"configs": {"small-ax3": self.WEIGHTS["configs"]["small-ax3"]}, "estimates": {}}
        timings = {("large-light", None): {"seconds": 500.0, "states": {"gallery-a": 100.0}}}
        self.assertEqual(contact_sheet.tour_time(timings, weights, self.ORDER)[1], [],
                         "a configuration with no weights has nothing to compare")

    def test_a_state_far_from_its_weight_warns(self):
        factor = contact_sheet.STALE_WEIGHT_FACTOR
        for measured, warned in ((100.0 * factor, False), (100.0 * factor + 1, True),
                                 (100.0 / factor, False), (100.0 / factor - 1, True)):
            with self.subTest(measured=measured):
                _, warnings, _ = self.times(**{"small_1-of-2": {"states": {"gallery-a": measured}, "seconds": 10000.0}})
                stale = [w for w in warnings if "apart" in w]
                self.assertEqual(bool(stale), warned, warnings)
        _, warnings, _ = self.times(**{"small_1-of-2": {"states": {"gallery-a": 1000.0}, "seconds": 10000.0}})
        self.assertIn(f"small-ax3 1-of-2: gallery-a took 1000 s against a weight of 100 s, more than {factor}x apart; "
                      "if that holds, copy it from TourWeights.proposed.json where the configuration "
                      f"{tour_plan.MAY_STAMP}", warnings)

    def test_a_shard_off_the_predicted_split_is_a_problem(self):
        _, _, problems = self.times(**{"small_1-of-2": {"states": {"gallery-a": 100.0, "gallery-c": 40.0}}})
        self.assertEqual(problems, ["small-ax3 1-of-2 visited gallery-c, which split_tour in scripts/screenshots/tour_plan.py "
                                    "gives another shard; make it and TourShard.split agree"])

    def test_a_folder_with_whole_and_shard_timings_sorts_and_proposes(self):
        timings = {("small-ax3", "1-of-2"): {"seconds": 100.0, "states": {"gallery-a": 90.0}},
                   ("small-ax3", None): {"seconds": 100.0, "states": {"gallery-a": 90.0}}}
        lines, _, _ = contact_sheet.tour_time(timings, self.WEIGHTS, self.ORDER)
        self.assertLess(lines.index("| small-ax3 | 1.7 min | 1.5 min | 10 s |"),
                        lines.index("| small-ax3 1-of-2 | 1.7 min | 1.5 min | 10 s |"))
        proposed = contact_sheet.proposed_weights(timings, self.WEIGHTS, 1)
        self.assertEqual(proposed["configs"]["small-ax3"]["seconds"]["gallery-a"], 90)

    def test_timing_reaches_the_summary(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, _ = self.summarize(Path(tmp), [], ["### Tour time", ""])
        self.assertIn("### Tour time", summary)

    def test_timing_files_are_read_per_job(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            for name in ("timing.1-of-2.json", "timing.2-of-2.json", "timing.x.json"):
                (Path(tmp) / "small-ax3" / name).write_text('{"seconds": 1, "states": {}}', encoding="utf-8")
            (Path(tmp) / "large-light" / "timing.json").write_text('{"seconds": 2, "states": {}}', encoding="utf-8")
            found = contact_sheet.read_timings(Path(tmp))
        self.assertEqual(set(found), {("small-ax3", "1-of-2"), ("small-ax3", "2-of-2"), ("large-light", None)})

    def test_proposed_weights_take_the_measured_seconds(self):
        timings = {("small-ax3", "1-of-2"): {"seconds": 1, "states": {"gallery-a": 120.4, "gallery-b": 0.2}},
                   ("large-light", None): {"seconds": 1, "states": {"gallery-c": 900.0}}}
        self.assertEqual(contact_sheet.proposed_weights(timings, self.WEIGHTS, 7), {"configs": {
            "small-ax3": {"runs": {"gallery-a": 7, "gallery-b": 7, "gallery-c": 1},
                          "seconds": {"gallery-a": 120, "gallery-b": 1, "gallery-c": 40}},
            "large-light": {"runs": {"gallery-a": 2, "gallery-b": 2, "gallery-c": 7},
                            "seconds": {"gallery-a": 10, "gallery-b": 400, "gallery-c": 900}}},
            "estimates": {}})
        self.assertEqual(self.WEIGHTS["configs"]["small-ax3"]["seconds"]["gallery-a"], 100, "the input is not changed")

    def test_a_configuration_the_run_did_not_measure_keeps_its_stamps(self):
        timings = {("large-light", None): {"seconds": 1, "states": {"gallery-c": 5.0}}}
        proposed = contact_sheet.proposed_weights(timings, self.WEIGHTS, 7)
        self.assertEqual(proposed["configs"]["small-ax3"], self.WEIGHTS["configs"]["small-ax3"])
        self.assertEqual(proposed["configs"]["large-light"]["runs"], {"gallery-a": 2, "gallery-b": 2, "gallery-c": 7})

    def test_a_scoped_run_stamps_only_the_states_it_measured(self):
        # A draft run of one area measures one state per configuration; the
        # others keep their old run or "estimate", so the file never claims
        # this run measured them.
        weights = copy.deepcopy(self.WEIGHTS)
        weights["configs"]["large-light"]["runs"].update({"gallery-b": "estimate", "gallery-c": "estimate"})
        weights["configs"]["small-ax3"]["runs"]["gallery-c"] = "estimate"
        weights["estimates"] = {"owner": "app shell", "removal": "the first full tour"}
        timings = {("large-light", None): {"seconds": 1, "states": {"gallery-b": 300.0}},
                   ("small-ax3", "2-of-2"): {"seconds": 1, "states": {"gallery-c": 41.0}}}
        proposed = contact_sheet.proposed_weights(timings, weights, 7)
        self.assertEqual(proposed["configs"]["large-light"]["runs"],
                         {"gallery-a": 2, "gallery-b": 7, "gallery-c": "estimate"})
        self.assertEqual(proposed["configs"]["small-ax3"]["runs"], {"gallery-a": 1, "gallery-b": 1, "gallery-c": 7})
        self.assertEqual(proposed["estimates"], weights["estimates"], "an estimate is left, so the note stays")
        self.assertEqual(lint_design.check_tour_time(proposed, self.ORDER, set(self.ORDER),
                                                     {"small-ax3": True, "large-light": False}, ({}, {})), [],
                         "the proposed file passes the lint")
        timings[("large-light", None)]["states"]["gallery-c"] = 5.0
        self.assertEqual(contact_sheet.proposed_weights(timings, weights, 7)["estimates"], {},
                         "with every estimate measured, the note goes")
        self.assertEqual(weights["configs"]["small-ax3"]["runs"]["gallery-c"], "estimate", "the input is not changed")

    def test_missing_state_is_a_problem(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp), skip=("small-ax3", "gallery-index"))
            _, problems = self.summarize(Path(tmp))
        self.assertIn("small-ax3: no screenshots for gallery-index", problems)
        self.assertIn("small-ax3: no audit log for gallery-index", problems)


class WatchTour(unittest.TestCase):
    """A fake xcodebuild prints step lines, then goes quiet or ends."""

    def run_fake(self, script, limit=1.5, on_stall=None, on_state=None):
        status, out, log, _ = self.run_timed(script, limit, on_stall, on_state)
        return status, out, log

    def run_timed(self, script, limit=1.5, on_stall=None, on_state=None):
        out = io.StringIO()
        with tempfile.TemporaryDirectory() as folder:
            log, timing = Path(folder) / "tour.log", Path(folder) / "small-default" / "timing.json"
            status = watch_tour.watch([sys.executable, "-I", "-c", script], log, "small-default",
                                      limit=limit, out=out, states={"gallery-questions"}, timing=timing,
                                      on_stall=on_stall, on_state=on_state)
            return (status, out.getvalue(), log.read_text(encoding="utf-8"),
                    json.loads(timing.read_text(encoding="utf-8")))

    STEPS = ("import sys, time\n"
             "def say(line):\n"
             "    print(line, flush=True)\n"
             "say('    t =     1.06s Open com.example.app')\n"
             "say('    t =     1.06s     Launch com.example.app')\n"
             "say('    t =   399.40s gallery-questions')\n"
             "say('    t =   399.40s     Open com.example.app')\n")

    def test_silence_stops_the_run_and_names_the_state(self):
        status, out, log = self.run_fake(self.STEPS + "time.sleep(60)\n")
        self.assertEqual(status, 1)
        message = ("::error::small-default: the simulator did not answer for 1.5 s during "
                   "'gallery-questions', at 'Open com.example.app', so the tour stopped there "
                   "(DesignDoc.md, section 9).")
        self.assertIn(message, out)
        self.assertIn(message, log)
        self.assertIn("     Open com.example.app", log)

    def test_a_stall_is_recorded_before_xcodebuild_stops(self):
        # Runs 49073425243 and 49181633977 hung in CoreSimulator's app
        # launch; the simulator's log of it is gone once xcodebuild stops.
        calls = []

        def on_stall():
            calls.append("capture")
            return ["small-default: the simulator's state while hung is in stall-x"]

        def stop(proc):
            calls.append("stop")
            proc.kill()
            proc.wait()

        with mock.patch.object(watch_tour, "stop", stop):
            status, out, log = self.run_fake(self.STEPS + "time.sleep(60)\n", on_stall=on_stall)
        self.assertEqual(status, 1)
        self.assertEqual(calls, ["capture", "stop"])
        for found in (out, log):
            self.assertLess(found.index("state while hung is in stall-x"), found.index("did not answer"))

    def test_an_exited_xcodebuild_is_not_captured(self):
        # xcodebuild has gone, so the simulator is no longer hung on it; a
        # child that keeps the output open must not start a capture.
        calls = []
        script = (self.STEPS + "import subprocess\n"
                  "subprocess.Popen([sys.executable, '-I', '-c', 'import time; time.sleep(3)'], stdout=sys.stdout)\n"
                  "sys.exit(0)\n")
        status, out, _ = self.run_fake(script, on_stall=lambda: calls.append("capture") or [])
        self.assertEqual(status, 1)
        self.assertIn("did not answer for", out)
        self.assertEqual(calls, [])

    def test_each_state_start_records_the_host(self):
        # Run 49195618368's check found load 454 on 3 CPUs; a line per state
        # lets a stalled run be set beside a clean one.
        calls = []
        status, out, log = self.run_fake(self.STEPS, on_state=lambda: calls.append(1) or "load 1 2 3")
        self.assertEqual(status, 0)
        self.assertEqual(calls, [1])
        line = "small-default: host at the start of 'gallery-questions': load 1 2 3\n"
        for found in (out, log):
            self.assertLess(found.index("399.40s gallery-questions"), found.index(line))

    def test_a_host_record_that_raises_does_not_end_the_watch(self):
        def breaks():
            raise RuntimeError("no host")

        status, out, _ = self.run_fake(self.STEPS, on_state=breaks)
        self.assertEqual(status, 0)
        self.assertIn("host at the start of 'gallery-questions': not recorded (RuntimeError('no host'))", out)

    def test_a_failed_capture_still_stops_xcodebuild_and_says_why(self):
        calls = []

        def on_stall():
            raise OSError("no room")

        def stop(proc):
            calls.append("stop")
            proc.kill()
            proc.wait()

        with mock.patch.object(watch_tour, "stop", stop):
            status, out, _ = self.run_fake(self.STEPS + "time.sleep(60)\n", on_stall=on_stall)
        self.assertEqual(status, 1)
        self.assertEqual(calls, ["stop"])
        self.assertIn("the stall capture failed: OSError('no room')", out)
        self.assertIn("did not answer for", out)

    def test_silence_before_the_first_step_counts(self):
        status, out, _ = self.run_fake("import time\ntime.sleep(60)\n")
        self.assertEqual(status, 1)
        self.assertIn("(xcodebuild's longest wait, 2 s, came before it named a phase; the test runner never "
                      "started), so the tour stopped before the test runner's first step", out)

    def test_steps_in_time_pass_and_keep_the_exit_status(self):
        # Four 0.5 s gaps: each is under the 1.5 s limit, their sum is not.
        script = (self.STEPS + "for _ in range(3):\n"
                  "    time.sleep(0.5)\n    say('    t =   400.00s     Tap')\n"
                  "time.sleep(0.5)\nsys.exit(65)\n")
        status, out, _ = self.run_fake(script)
        self.assertEqual(status, 65)
        self.assertNotIn("::error::", out)

    def test_quiet_after_the_test_case_ends(self):
        # xcodebuild writes the result bundle after the test case, with no steps.
        script = (self.STEPS + "say(\"Test Case '-[UITests.ScreenshotTour testTour]' failed (2888.526 seconds).\")\n"
                  "time.sleep(2.5)\n")
        status, out, _ = self.run_fake(script)
        self.assertEqual(status, 0)
        self.assertNotIn("::error::", out)

    CASE_FAILED = "say(\"Test Case '-[UITests.ScreenshotTour testTour]' failed (2888.526 seconds).\")\n"

    def run_ended(self, script):
        """run_fake with a 1 s limit after the test case ends and a short
        drain, since a child holding the pipe keeps it open past both."""
        out = io.StringIO()
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(watch_tour, "DRAIN_WAIT", 0.2):
            log = Path(folder) / "tour.log"
            began = time.monotonic()
            status = watch_tour.watch([sys.executable, "-I", "-c", script], log, "small-default", limit=30,
                                      out=out, states={"gallery-questions"}, end_limit=1.0)
            return status, out.getvalue(), log.read_text(encoding="utf-8"), time.monotonic() - began

    def test_a_child_holding_the_pipe_after_the_test_case_cannot_hold_the_job(self):
        # Fourth blind review of PR 3, L8: xcodebuild has exited, but a child
        # it started still holds the output open.
        script = (self.STEPS + "import subprocess\n"
                  "subprocess.Popen([sys.executable, '-I', '-c', 'import time; time.sleep(8)'], stdout=sys.stdout)\n"
                  + self.CASE_FAILED + "sys.exit(65)\n")
        status, out, log, seconds = self.run_ended(script)
        self.assertEqual(status, 65)
        message = ("::error::small-default: the test case failed and xcodebuild exited 65, but the output stayed "
                   "open 1 s after the test case ended (a child held it), so the watch stopped reading "
                   "(DesignDoc.md, section 9).")
        self.assertIn(message, out)
        self.assertIn(message, log)
        self.assertLess(seconds, 6)
        # Exited 0: the status stands, and the line only warns.
        status, out, _, _ = self.run_ended(script.replace("sys.exit(65)", "sys.exit(0)"))
        self.assertEqual(status, 0)
        self.assertIn("::warning::small-default: the test case failed and xcodebuild exited 0, but the output", out)
        self.assertNotIn("::error::", out)

    def test_the_first_test_case_line_sets_the_end(self):
        silence = watch_tour.Silence([], 30, 0.0, end_limit=10)
        silence.feed("Test Case '-[A b]' passed (1.0 seconds).", 5.0)
        silence.feed("Test Case '-[A b]' failed (1.0 seconds).", 50.0)
        self.assertEqual(silence.deadline(), 15.0)
        self.assertEqual(silence.verdict, "passed")

    def test_a_bundle_that_does_not_close_fails_the_job_and_keeps_the_verdict(self):
        # Blind review of PR 33, L2: a passed tour whose bundle hung ended
        # as "exited -15" and lost its verdict. xcodebuild is still running,
        # so the watch stops it; the job fails with 1 for either verdict,
        # whether the stopped xcodebuild reports SIGTERM (-15 on macOS) or
        # catches it and exits 0. Windows' terminate() always gives 1, so
        # the stop here sets the status itself.
        def stopped_with(code):
            def stop(proc):
                proc.kill()
                proc.wait()
                proc.returncode = code
            return stop

        for verdict, code in (("passed", -15), ("failed", -15), ("passed", 0)):
            with self.subTest(verdict=verdict, code=code), mock.patch.object(watch_tour, "stop", stopped_with(code)):
                case = self.CASE_FAILED.replace("' failed (", f"' {verdict} (")
                status, out, log, seconds = self.run_ended(self.STEPS + case + "time.sleep(60)\n")
                self.assertEqual(status, 1)
                message = (f"::error::small-default: the test case {verdict}, but the result bundle did not close "
                           f"within 1 s after it, so the watch stopped xcodebuild (it exited {code}) and fails the "
                           "job: the bundle is the run's evidence (DesignDoc.md, section 9).")
                self.assertIn(message, out)
                self.assertIn(message, log)
                self.assertLess(seconds, 30)

    def test_a_hung_bundle_is_no_stall(self):
        # The test case ended: the simulator answered, and the capture
        # would only delay the stop.
        calls = []

        def stop(proc):
            proc.kill()
            proc.wait()

        out = io.StringIO()
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(watch_tour, "DRAIN_WAIT", 0.2), \
                mock.patch.object(watch_tour, "stop", stop):
            status = watch_tour.watch([sys.executable, "-I", "-c", self.STEPS + self.CASE_FAILED + "time.sleep(60)\n"],
                                      Path(folder) / "tour.log", "small-default", limit=30, out=out,
                                      states={"gallery-questions"}, end_limit=1.0,
                                      on_stall=lambda: calls.append("capture") or [])
        self.assertEqual(status, 1)
        self.assertIn("result bundle did not close", out.getvalue())
        self.assertEqual(calls, [])

    def test_the_end_limit_sits_far_above_the_bundle_write(self):
        # The result bundle took 100 s after a failed tour (run
        # 49073425243); the end limit keeps the silence limit's four times.
        self.assertGreaterEqual(watch_tour.END_LIMIT, 4 * 100)

    def test_a_stopped_bundle_still_ends_inside_the_tour_step(self):
        # A tour at its time rule, then a hung bundle: the watch must stop
        # it, wait out the grace and drain before the step limit, so the
        # uploads run.
        workflow = (SCRIPTS.parent / ".github" / "workflows" / "screenshots.yml").read_text(encoding="utf-8")
        step = workflow.split("      - name: Tour ", 1)[1].split("\n      - ", 1)[0]
        limit = int(re.search(r"timeout-minutes: (\d+)", step).group(1)) * 60
        worst = (contact_sheet.TOUR_STEP_BUDGET + stall_capture.worst() + watch_tour.END_LIMIT
                 + watch_tour.STOP_GRACE + watch_tour.DRAIN_WAIT)
        self.assertLess(worst, limit)
        # A stall: the capture check before the tour, the silence, the
        # capture, then the stop.
        worst = (contact_sheet.TOUR_STEP_BUDGET + 2 * stall_capture.worst() + watch_tour.SILENCE_LIMIT
                 + watch_tour.STOP_GRACE + watch_tour.DRAIN_WAIT)
        self.assertLess(worst, limit)

    def test_a_skipped_test_case_ends_the_watch(self):
        # The line XCTest printed for a skip in run 49080437058.
        script = (self.STEPS + "say(\"Test Case '-[WhatShouldIEatUITests.ScreenshotTour testTour]' skipped "
                  "(0.262 seconds).\")\ntime.sleep(2.5)\n")
        status, out, _ = self.run_fake(script)
        self.assertEqual(status, 0)
        self.assertNotIn("::error::", out)

    def test_output_from_the_grace_period_reaches_stdout_and_the_log(self):
        # xcodebuild prints the result bundle's path after SIGTERM. Here the
        # stop lets the fake run on: it prints that line after the silence
        # ran out, then ends, as xcodebuild does in its grace period.
        script = self.STEPS + "time.sleep(3)\nsay('Result bundle written to path: x.xcresult')\n"
        with mock.patch.object(watch_tour, "stop", lambda proc: proc.wait()):
            status, out, log = self.run_fake(script)
        self.assertEqual(status, 1)
        for text in (out, log):
            self.assertIn("x.xcresult", text)
            self.assertLess(text.index("x.xcresult"), text.index("did not answer"))

    def test_the_run_writes_its_seconds_however_it_ends(self):
        ended = self.STEPS + "say('    t =   410.50s Open com.example.app')\n"
        status, _, _, timing = self.run_timed(ended)
        self.assertEqual(status, 0)
        self.assertEqual(timing["states"], {"gallery-questions": 11.1})
        self.assertIsInstance(timing["seconds"], float)
        # Stopped for silence: the open state runs to the last step line.
        status, _, _, timing = self.run_timed(self.STEPS + "say('    t =   405.00s     Tap')\ntime.sleep(60)\n")
        self.assertEqual(status, 1)
        self.assertEqual(timing["states"], {"gallery-questions": 5.6})
        self.assertGreaterEqual(timing["seconds"], 1.5)

    def test_the_limit_sits_far_above_the_wait_for_the_first_step(self):
        # DesignDoc.md, section 9: 65 s from xcodebuild's start to the first
        # step line. The logs in TourLogReplay start at the test case, so
        # they do not show this wait.
        self.assertGreaterEqual(watch_tour.SILENCE_LIMIT, 4 * 65)

    def test_main_needs_both_stall_flags_or_neither(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch("sys.stderr", io.StringIO()), \
                self.assertRaises(SystemExit):
            watch_tour.main(["--name", "x", "--log", str(Path(folder) / "tour.log"), "--udid", "U", "--",
                             sys.executable, "-I", "-c", "pass"])

    def test_main_hands_the_watch_a_capture_of_the_named_simulator(self):
        seen = {}
        with tempfile.TemporaryDirectory() as folder:
            stall_dir = str(Path(folder) / "stall-x")
            with mock.patch.object(watch_tour, "watch",
                                   lambda *a, on_stall=None, on_state=None, **k: seen.setdefault("on_state", on_state)
                                   and on_stall), \
                    mock.patch.object(stall_capture, "capture",
                                      lambda *a: seen.setdefault("args", a) and ["sample: exited 1"]):
                on_stall = watch_tour.main(["--name", "x", "--log", str(Path(folder) / "tour.log"), "--udid", "U",
                                            "--stall-dir", stall_dir, "--", "xcodebuild"])
                lines = on_stall()
        self.assertEqual(seen["args"], ("U", stall_dir, watch_tour.SILENCE_LIMIT + watch_tour.LOG_LEAD))
        self.assertIs(seen["on_state"], stall_capture.host_now)
        self.assertEqual(lines, [f"x: the simulator's state while hung is in {stall_dir}",
                                 "x: stall capture: sample: exited 1"])

    def test_main_runs_the_command_after_the_marker(self):
        with tempfile.TemporaryDirectory() as folder:
            status = watch_tour.main(["--name", "x", "--log", str(Path(folder) / "tour.log"), "--",
                                      sys.executable, "-I", "-c", "raise SystemExit(3)"])
        self.assertEqual(status, 3)


class TourLogReplay(unittest.TestCase):
    """Real tour logs, step and Test Case lines only, replayed through the
    silence rule on the clock their `t =` times give."""

    FIXTURES = SCRIPTS / "tests" / "fixtures"

    def lines(self, name):
        return (self.FIXTURES / name).read_text(encoding="utf-8").splitlines(keepends=True)

    def replay(self, lines):
        """The watchdog's message, or None, and the longest gap between steps."""
        silence = watch_tour.Silence(watch_tour.tour_state_names(), watch_tour.SILENCE_LIMIT, 0.0)
        longest = 0.0
        for line in lines:
            # A line with no time ("nans", or a Test Case line) counts as
            # coming at the last step's time.
            match = watch_tour.STEP.match(line)
            now = float(match.group(1)) if match and match.group(1) != "nan" else silence.last
            if now > silence.deadline():
                return watch_tour.message("small-default", silence), longest
            longest = max(longest, now - silence.last)
            silence.feed(line, now)
        return None, longest

    def test_a_passing_run_passes(self):
        # Run 49068666906, small default: every state, then "passed".
        found, longest = self.replay(self.lines("tour-pass-49068666906.log"))
        self.assertIsNone(found)
        self.assertLess(longest, watch_tour.SILENCE_LIMIT / 4)

    def test_the_hung_run_stops_in_the_state_it_hung_in(self):
        # Run 49073425243, small default: the launch for gallery-questions
        # hung until XCTest gave up 2461 s later. Run 49181633977 (large
        # light, attempt 1) hung on the same step in gallery-states.
        found, _ = self.replay(self.lines("tour-hang-49073425243.log"))
        self.assertEqual(found, "::error::small-default: the simulator did not answer for "
                                f"{watch_tour.SILENCE_LIMIT:g} s during 'gallery-questions', at 'Launch "
                                "com.immform.whatshouldieat', so the tour stopped there (DesignDoc.md, section 9).")

    def test_a_stall_in_xcodebuilds_setup_names_its_phase(self):
        # Screenshots job 151245140691 (run 49165853518, attempt 1): the
        # tour's xcodebuild printed nothing for 222 s while it resolved the
        # package graph, and the runner started 20 s before the watchdog
        # stopped it. GitHub's time stamps are the clock; the paths and the
        # command line are cut.
        stamped = [(datetime.datetime.strptime(line[:26], "%Y-%m-%dT%H:%M:%S.%f"), line[29:])
                   for line in self.lines("tour-setup-stall-151245140691.log")]
        start = stamped[0][0]
        silence = watch_tour.Silence(watch_tour.tour_state_names(), watch_tour.SILENCE_LIMIT, 0.0)
        for at, line in stamped:
            now = (at - start).total_seconds()
            self.assertLess(now, silence.deadline())
            silence.feed(line, now)
        self.assertEqual(watch_tour.message("small-ax3-1-of-2", silence),
                         "::error::small-ax3-1-of-2: no test step came in the 300 s after xcodebuild started "
                         "(xcodebuild's longest wait, 222 s, came in its phase 'Resolve Package Graph'; the test "
                         "runner started at 277 s), so the tour stopped before the test runner's first step "
                         "(DesignDoc.md, section 9).")

    def test_equal_waits_before_the_first_step_still_give_a_message(self):
        # Two waits of the same length once compared their phases, None
        # against a string, and raised on the failure path.
        silence = watch_tour.Silence(set(), 10.0, 0.0)
        silence.feed("Resolve Package Graph\n", 5.0)
        self.assertEqual(silence.before_first_step(), "xcodebuild's longest wait, 5 s, came before it named a "
                                                      "phase; the test runner never started")

    def test_a_hang_before_the_first_state_says_so(self):
        lines = self.lines("tour-hang-49073425243.log")
        first = next(i for i, line in enumerate(lines) if line.strip().endswith("s gallery-index"))
        found, _ = self.replay(lines[:first] + ["    t =    23.00s     Launch com.immform.whatshouldieat\n",
                                                "    t =  9999.00s Tear Down\n"])
        # The last top-level step before the first state, not a nested one.
        self.assertIn("before the first tour state, at 'Terminate com.immform.whatshouldieat:17041', so", found)

    def test_a_hang_after_the_last_state_says_so(self):
        # After the states the tour launches the app once more to read the
        # clear top again, outside any state.
        lines = self.lines("tour-pass-49068666906.log")
        last = max(i for i, line in enumerate(lines) if line.strip().endswith("s gallery-coveredEnd"))
        after = next(i for i in range(last + 1, len(lines)) if watch_tour.STEP.match(lines[i]).group(2) == " ")
        found, _ = self.replay(lines[:after + 1] + ["    t =  9999.00s Tear Down\n"])
        self.assertIn("after tour state 'gallery-coveredEnd', at 'Open com.immform.whatshouldieat', so", found)

    def test_state_times_follow_the_top_level_steps(self):
        times = watch_tour.StateTimes({"gallery-a", "gallery-b"})
        for line in ("    t =     2.00s Open app\n", "    t =    10.00s gallery-a\n", "    t =    15.00s     Tap\n",
                     "    t =     nans     Tap\n", "    t =    30.00s gallery-b\n", "    t =    45.25s Open app\n",
                     "    t =    50.00s     Launch app\n", "Test Case '-[T testTour]' passed (51.0 seconds).\n"):
            times.feed(line)
        self.assertEqual(times.finish(), {"gallery-a": 20.0, "gallery-b": 15.2})

    def test_a_state_cut_off_after_a_nans_line_ends_at_the_last_real_time(self):
        times = watch_tour.StateTimes({"gallery-a"})
        for line in ("    t =    10.00s gallery-a\n", "    t =    12.50s     Tap\n", "    t =     nans     Tap\n"):
            times.feed(line)
        self.assertEqual(times.finish(), {"gallery-a": 2.5})

    # Gallery states added after the recorded run. Owner: design module.
    # Empty it when a newer passing run's log replaces the recorded one.
    NEWER_THAN_RECORDED_RUN = {"gallery-answers", "gallery-fields", "gallery-meals"}

    def test_state_times_of_a_passing_run_cover_every_state(self):
        # The recorded run predates the feature states, so it covers every
        # gallery state but the newer ones.
        gallery = {name for name in watch_tour.tour_state_names() if name.startswith("gallery-")}
        self.assertLessEqual(self.NEWER_THAN_RECORDED_RUN, gallery)
        gallery -= self.NEWER_THAN_RECORDED_RUN
        times = watch_tour.StateTimes(watch_tour.tour_state_names())
        lines = self.lines("tour-pass-49068666906.log")
        for line in lines:
            times.feed(line)
        seconds = times.finish()
        self.assertEqual(set(seconds), gallery)
        self.assertTrue(all(value > 0 for value in seconds.values()), seconds)
        case = next(float(m.group(1)) for m in map(re.compile(r"passed \(([\d.]+) seconds\)").search, lines) if m)
        self.assertLess(sum(seconds.values()), case)

    def test_the_log_names_its_states_as_the_registry_does(self):
        matches = map(watch_tour.STEP.match, self.lines("tour-pass-49068666906.log"))
        tops = {match.group(3).strip() for match in matches if match and match.group(2) == " "}
        toured = {step for step in tops if step.startswith("gallery-")}
        self.assertTrue(toured)
        # A renamed or removed gallery page lands here: rename it in both
        # fixture logs, or drop its lines.
        self.assertLessEqual(toured, watch_tour.tour_state_names())


class RunTour(unittest.TestCase):
    def test_the_tour_runs_from_the_xctestrun_file_not_the_project(self):
        # With -project and -scheme xcodebuild resolves the package graph
        # again before the tour; job 151245140691 spent 222 s there and the
        # watchdog stopped it (DesignDoc.md, section 9).
        text = (SCRIPTS / "screenshots" / "run_tour.sh").read_text(encoding="utf-8")
        call = text[text.index("xcodebuild test-without-building"):text.index("|| status=$?")]
        self.assertIn('-xctestrun "$XCTESTRUN"', call)
        for flag in ("-project", "-scheme", "-workspace", "-derivedDataPath"):
            self.assertNotIn(flag, call)

    def test_the_tour_stops_first_on_a_simulator_that_is_not_booted(self):
        # Run 49211831478, small-ax3 2-of-2: the first simctl call found the
        # simulator Shutdown and the job left no record of why.
        text = (SCRIPTS / "screenshots" / "run_tour.sh").read_text(encoding="utf-8")
        check = text.index("--require-booted")
        self.assertLess(check, text.index("xcrun simctl"))
        call = text[text.rindex("stall_capture.py", 0, check):text.index("\n\n", check)]
        self.assertIn('--out "build/logs/not-booted-$NAME"', call)
        # A second boot leaves its note where the contact sheet reads it.
        self.assertIn('--note "$TOUR_OUT/$CONFIG/rebooted${SHARD:+.$SHARD}.txt"', call)
        self.assertTrue(contact_sheet.REBOOT_FILE.match("rebooted.2-of-2.txt"))
        self.assertLess(text.index('NAME="$CONFIG'), check)

    @staticmethod
    def bash():
        """The bash that runs a script here, or None. On Windows, Git's own:
        the one PATH finds first may be WSL's, which expands the script's
        variables before it runs."""
        if os.name != "nt":
            return shutil.which("bash")
        try:
            core = subprocess.run(["git", "--exec-path"], capture_output=True, text=True, check=True).stdout.strip()
        except (OSError, subprocess.CalledProcessError):
            return None
        found = Path(core).parents[2] / "bin" / "bash.exe"
        return str(found) if found.is_file() else None

    def audit_text_log(self, setting, xcrun, then="", until=""):
        """Runs the script's audit-log block with `setting` before it, a
        stand-in `xcrun` and `then` in the tour's place. Returns the exit
        code, the output and the log's text, or None for no log; the log is
        read once it holds `until`."""
        bash = self.bash()
        if not bash:
            self.skipTest("no bash")
        text = (SCRIPTS / "screenshots" / "run_tour.sh").read_text(encoding="utf-8")
        start = text.index('if [ "${AUDIT_TEXT_LOG:-off}" = on ]')
        self.assertLess(start, text.index("xcodebuild test-without-building"))
        block = text[start:text.index("\nfi\n", start) + 4]
        script = f"set -euo pipefail\nunset AUDIT_TEXT_LOG\nNAME=n UDID=u\n{setting}\nxcrun() {{ {xcrun}; }}\n{block}{then}\n"
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
            logs = Path(folder) / "build" / "logs"
            logs.mkdir(parents=True)
            done = subprocess.run([bash, "-c", script], cwd=folder, capture_output=True, text=True, timeout=30)
            files = list(logs.iterdir())
            self.assertIn([f.name for f in files], ([], ["audit-text-n.log"]))
            log = files[0].read_text(encoding="utf-8") if files else None
            deadline = time.monotonic() + 5
            while files and until not in log and time.monotonic() < deadline:
                time.sleep(0.05)
                log = files[0].read_text(encoding="utf-8")
        return done.returncode, done.stdout + done.stderr, log

    def test_the_audits_text_log_is_off_unless_asked_for(self):
        for setting in ("", "AUDIT_TEXT_LOG=off", "AUDIT_TEXT_LOG="):
            with self.subTest(setting=setting):
                self.assertEqual(self.audit_text_log(setting, "echo called >&2"), (0, "", None))

    def test_the_audits_text_log_runs_beside_the_tour_when_asked_for_and_stops_with_it(self):
        stream = 'trap "echo stopped; exit" TERM; echo "$*"; for i in {1..100}; do sleep 0.1; done'
        started = "for i in {1..100}; do [ -s build/logs/audit-text-n.log ] && break; sleep 0.1; done"
        code, output, log = self.audit_text_log("AUDIT_TEXT_LOG=on", stream, started, until="stopped")
        self.assertEqual((code, output), (0, ""))
        self.assertTrue(log.startswith("simctl spawn u log stream "), log)
        self.assertIn('eventMessage CONTAINS "Reporting the following feature as inaccessible"', log)
        self.assertTrue(log.endswith("\nstopped\n"), log)

    def test_an_audit_text_log_that_stops_early_warns_and_keeps_the_tours_result(self):
        for result in (0, 65):
            with self.subTest(result=result):
                code, output, _ = self.audit_text_log("AUDIT_TEXT_LOG=on", "exit 1", f"wait; exit {result}")
                self.assertEqual(code, result)
                self.assertIn("::warning::n: the audit log stream ended before the tour", output)

    def test_only_a_manual_run_can_ask_for_the_audits_text_log(self):
        workflow = (SCRIPTS.parent / ".github" / "workflows" / "screenshots.yml").read_text(encoding="utf-8")
        asked = workflow.split("\n      audit_text_log:\n", 1)[1].split("\n\n", 1)[0]
        self.assertIn("        type: boolean\n        default: false", asked)
        self.assertEqual(re.findall(r"AUDIT_TEXT_LOG: (.*)", workflow), ["${{ inputs.audit_text_log && 'on' || 'off' }}"])

    def test_the_tour_checks_the_stall_capture_and_hands_it_the_simulator(self):
        text = (SCRIPTS / "screenshots" / "run_tour.sh").read_text(encoding="utf-8")
        check = text.rindex("stall_capture.py", 0, text.index(" --check"))
        self.assertLess(check, text.index("xcodebuild test-without-building"))
        self.assertIn("--check", text[check:text.index("\n\n", check)])
        watch = text[text.index("watch_tour.py"):text.index("xcodebuild test-without-building")]
        self.assertIn('--udid "$UDID"', watch)
        # Both folders sit under build/logs, which the diagnostics upload keeps.
        self.assertIn('--out "build/logs/stall-check-$NAME"', text[check:])
        self.assertIn('--stall-dir "build/logs/stall-$NAME"', watch)
        # The check reads the window a stall reads, so it measures the log.
        window = int(watch_tour.SILENCE_LIMIT + watch_tour.LOG_LEAD)
        self.assertIn(f"--last {window} --check", text[check:])
        workflow = (SCRIPTS.parent / ".github" / "workflows" / "screenshots.yml").read_text(encoding="utf-8")
        self.assertRegex(workflow, r"\n\s+build/logs\n")


class TourUploads(unittest.TestCase):
    """A failed tour stays a failed job: the uploads after it cannot run
    into the job limit (run 48675867887 hit the limit and uploaded nothing;
    run 49298902590 uploaded a 256 MB screen recording for 1231 s and the
    job was cancelled)."""

    # The tour job's checkout, products and boot, and the build job's
    # set-up and build, in minutes: the figures screenshots.yml's job
    # comments give. Owner: design module; change each with its comment.
    SETUP_MINUTES = 8
    SETUP_REST = 4
    BUILD_MINUTES = 17

    def assert_spec_gives(self, *figures):
        spec = " ".join((SCRIPTS.parent / "docs" / "app-spec.md").read_text(encoding="utf-8").split())
        limits = spec.split("- *Job limits*", 1)[1].split(" - ", 1)[0]
        for figure in figures:
            self.assertIn(figure, limits)

    def tour_text(self):
        workflow = (SCRIPTS.parent / ".github" / "workflows" / "screenshots.yml").read_text(encoding="utf-8")
        return workflow.split("\n  tour:\n", 1)[1].split("\n  contact-sheet:\n", 1)[0]

    def tour_steps(self):
        """The job's limit, its comment, and its steps from the simulator
        quieting on (each with a limit)."""
        job = self.tour_text()
        limit = int(re.search(r"^    timeout-minutes: (\d+)", job, re.M).group(1))
        steps = job.split("\n      - name: ")[1:]
        return limit, job.split("\n    steps:\n", 1)[0], steps[[s.startswith("Quiet ") for s in steps].index(True):]

    def test_every_step_after_the_tour_has_a_limit_and_cannot_fail_the_job(self):
        _, _, steps = self.tour_steps()
        after = steps[[s.startswith("Tour ") for s in steps].index(True) + 1:]
        self.assertTrue(any("actions/upload-artifact" in s for s in after))
        for step in after:
            with self.subTest(step=step.splitlines()[0]):
                self.assertRegex(step, r"\n        timeout-minutes: \d+\n")
                self.assertIn("\n        continue-on-error: true\n", step)
                self.assertIn("always()", step)

    def test_the_tour_and_the_steps_after_it_fit_in_the_job(self):
        job_limit, header, steps = self.tour_steps()
        self.assertEqual([s.split("\n", 1)[0] for s in steps][:2],
                         ["Quiet the simulator", "Tour ${{ matrix.config }} ${{ matrix.shard }}"])
        minutes = sum(int(re.search(r"timeout-minutes: (\d+)", s).group(1)) for s in steps)
        self.assertLessEqual(self.SETUP_MINUTES + minutes, job_limit)
        # The job's comment gives each figure the sum uses.
        comment = " ".join(line.strip().lstrip("#").strip() for line in header.splitlines())
        quiet, tour = (int(re.search(r"timeout-minutes: (\d+)", s).group(1)) for s in steps[:2])
        download = int(re.search(r"- name: Download the products\n        timeout-minutes: (\d+)", self.tour_text()).group(1))
        self.assertEqual(download + self.SETUP_REST, self.SETUP_MINUTES)
        for figure in (f"about {self.SETUP_MINUTES} minutes",
                       f"download's limit of {download}, and {self.SETUP_REST} for the rest", f"simulator at most {quiet},",
                       f"tour step at most {tour},"):
            self.assertIn(figure, comment)
        self.assert_spec_gives(f"`tour` has {job_limit} minutes: {self.SETUP_MINUTES} for", f"{quiet} for quieting",
                               f"{tour} for the tour step", f"{minutes - quiet - tour} for the steps after it")

    def test_the_build_and_its_uploads_fit_in_the_build_job(self):
        workflow = (SCRIPTS.parent / ".github" / "workflows" / "screenshots.yml").read_text(encoding="utf-8")
        header, steps = workflow.split("\n  build:\n", 1)[1].split("\n  tour:\n", 1)[0].split("\n    steps:\n", 1)
        limit = int(re.search(r"^    timeout-minutes: (\d+)", header, re.M).group(1))
        uploads = [s for s in steps.split("      - name: ") if "actions/upload-artifact" in s]
        self.assertEqual(len(uploads), 2)
        minutes = sum(int(re.search(r"\n        timeout-minutes: (\d+)", s).group(1)) for s in uploads)
        self.assertLess(self.BUILD_MINUTES + minutes, limit)
        comment = " ".join(line.strip().lstrip("#").strip() for line in header.splitlines())
        self.assertIn(f"about {self.BUILD_MINUTES} minutes", comment)
        self.assert_spec_gives(f"`build` has {limit} minutes: {self.BUILD_MINUTES} for", f"{minutes} for its two uploads")

    def test_the_scheme_keeps_no_screen_recording(self):
        project = (SCRIPTS.parent / "project.yml").read_text(encoding="utf-8")
        scheme = project.split("\nschemes:\n", 1)[1]
        test = scheme.split("\n    test:\n", 1)[1]
        self.assertRegex(test, r"\n      captureScreenshotsAutomatically: false\n")


class StallCapture(unittest.TestCase):
    def run_capture(self, *phase_list):
        with tempfile.TemporaryDirectory() as folder:
            problems = stall_capture.capture("UDID", folder, 10, list(phase_list))
            files = {path.stem: path.read_text(encoding="utf-8") for path in Path(folder).iterdir()}
        return problems, files

    def test_each_record_gets_a_file_and_failures_are_named(self):
        python = [sys.executable, "-I", "-c"]
        problems, files = self.run_capture((1.5, [
            ("fine", python + ["print('hello')"]),
            ("fails", python + ["raise SystemExit(3)"]),
            ("hangs", python + ["import time; time.sleep(30)"]),
            ("missing", ["no-such-command-for-the-capture"]),
        ]))
        self.assertEqual(problems[:2], ["fails: exited 3", "hangs: did not finish in 1.5 s"])
        self.assertTrue(problems[2].startswith("missing: could not start ("), problems)
        self.assertEqual(len(problems), 3)
        self.assertIn("hello", files["fine"])
        self.assertIn("exit 0 after", files["fine"])
        self.assertIn("did not finish in 1.5 s; stopped", files["hangs"])
        self.assertIn("could not start", files["missing"])

    def test_a_phase_starts_after_the_one_before_it_ends_with_its_own_limit(self):
        # The second phase reads the first's record: it must find it closed,
        # and the first phase's hang must not use up the second's limit.
        python = [sys.executable, "-I", "-c"]
        with tempfile.TemporaryDirectory() as folder:
            first = Path(folder) / "first.txt"
            problems = stall_capture.capture("UDID", folder, 10, [
                (1.0, [("first", python + ["import time; time.sleep(30)"])]),
                (5.0, [("second", python + ["import pathlib, sys, time; "
                                            f"closed = 'stopped' in pathlib.Path({str(first)!r}).read_text(); "
                                            "time.sleep(1.5); sys.exit(0 if closed else 3)"])]),
            ])
            second = (Path(folder) / "second.txt").read_text(encoding="utf-8")
        self.assertEqual(problems, ["first: did not finish in 1 s"])
        self.assertIn("exit 0 after", second)

    class Stubborn:
        """A Popen stand-in that runs out of time, then stops on SIGTERM
        only if `obeys`."""
        def __init__(self, obeys):
            self.obeys, self.calls = obeys, []

        def __call__(self, *a, **k):
            return self

        def wait(self, timeout=None):
            self.calls.append(("wait", timeout))
            if timeout is not None and (len(self.calls) == 1 or not self.obeys):
                raise subprocess.TimeoutExpired("cmd", timeout)
            return -15

        def terminate(self):
            self.calls.append("terminate")

        def kill(self):
            self.calls.append("kill")

    def test_a_command_out_of_time_gets_sigterm_then_sigkill(self):
        # SIGKILL on simctl cannot reach the log it spawned in the simulator.
        for obeys, calls in ((True, ["terminate", ("wait", stall_capture.STOP_GRACE)]),
                             (False, ["terminate", ("wait", stall_capture.STOP_GRACE), "kill", ("wait", None)])):
            popen = self.Stubborn(obeys)
            with tempfile.TemporaryDirectory() as folder, mock.patch.object(stall_capture.subprocess, "Popen", popen):
                problems = []
                stall_capture.record("hangs", ["x"], Path(folder), 1.0, problems)
            self.assertEqual(popen.calls[1:], calls)
            self.assertEqual(problems, ["hangs: did not finish in 1 s"])

    def test_the_lists_come_first_then_the_sample_then_the_log(self):
        # The process list must show the machine as the hang left it, not
        # the sample's or the log's own work.
        order = [[name for name, _ in records] for _, records in stall_capture.phases("ABC", 360)]
        self.assertEqual(order[0][0], "host-processes")
        self.assertEqual(order[1:], [["coresimulator-sample"], ["simulator-log"], ["coresimulator-log"]])

    def test_the_check_can_skip_the_simulator_log_and_the_host_log_comes_last(self):
        # SIM_LOG_ONLY_ON_STALL: the check before the tour reads no
        # simulator log; a stall still does.
        order = [[name for name, _ in records] for _, records in stall_capture.phases("ABC", 360, sim_log=False)]
        self.assertEqual(order[1:], [["coresimulator-sample"], ["coresimulator-log"]])
        found = dict(record for _, records in stall_capture.phases("ABC", 360, sim_log=False) for record in records)
        host = found["coresimulator-log"]
        self.assertEqual(host[:2], ["/usr/bin/log", "show"])
        predicate = host[host.index("--predicate") + 1]
        self.assertEqual(predicate, 'process IN {"CoreSimulatorService", "simdiskimaged"}')

    def test_the_host_log_reaches_back_to_the_boot_and_past_the_phases_before_it(self):
        def windows(**k):
            found = dict(record for _, records in stall_capture.phases("ABC", 360, **k) for record in records)
            return {name: command[command.index("--last") + 1] for name, command in found.items()
                    if name.startswith("coresimulator-log")}
        lists_and_sample = int(stall_capture.LISTS_LIMIT + stall_capture.SAMPLE_LIMIT + 2 * stall_capture.STOP_GRACE)
        sim_log = int(stall_capture.LOG_LIMIT + stall_capture.STOP_GRACE)
        self.assertEqual(windows(), {"coresimulator-log": f"{360 + lists_and_sample + sim_log}s"})
        self.assertEqual(windows(sim_log=False), {"coresimulator-log": f"{360 + lists_and_sample}s"})
        # `log show` prints the oldest line first, so a read back to the boot
        # that runs out of time would lose the stall's own minutes: the
        # stall's window keeps its own record.
        self.assertEqual(windows(host_reach=1500.4), {
            "coresimulator-log": f"{360 + lists_and_sample + sim_log}s",
            "coresimulator-log-since-boot": f"{1500 + lists_and_sample + sim_log}s"})
        limit, records = stall_capture.phases("ABC", 360, host_reach=1500.4)[-1]
        self.assertEqual((limit, [name for name, _ in records]),
                         (stall_capture.HOST_LOG_LIMIT, ["coresimulator-log", "coresimulator-log-since-boot"]))
        self.assertEqual(stall_capture.boot_reach({"SIM_BOOTED_AT": "1000"}, 2000.0), 1000 + stall_capture.BOOT_LEAD)
        for environ in ({}, {"SIM_BOOTED_AT": ""}, {"SIM_BOOTED_AT": "soon"}, {"SIM_BOOTED_AT": "3000"}):
            self.assertIsNone(stall_capture.boot_reach(environ, 2000.0), environ)

    def test_a_capture_reaches_back_to_the_boot_and_the_check_does_not(self):
        seen = []
        with tempfile.TemporaryDirectory() as folder, \
                mock.patch.dict(os.environ, {"SIM_BOOTED_AT": "1000"}), \
                mock.patch.object(stall_capture.time, "time", lambda: 2000.0), \
                mock.patch.object(stall_capture, "phases", lambda *a: seen.append(a) or []):
            stall_capture.capture("U", folder, 10)
            stall_capture.capture("U", folder, 10, sim_log=False, since_boot=False)
        self.assertEqual(seen, [("U", 10, True, 1000 + stall_capture.BOOT_LEAD), ("U", 10, False, None)])

    def test_main_check_skips_the_simulator_log_only_when_asked(self):
        seen = []
        with tempfile.TemporaryDirectory() as folder, mock.patch("sys.stdout", io.StringIO()), \
                mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": ""}), \
                mock.patch.object(stall_capture, "capture", lambda *a, **k: seen.append(k) or []):
            stall_capture.main(["--udid", "U", "--out", folder, "--last", "10", "--check"])
            stall_capture.main(["--udid", "U", "--out", folder, "--last", "10", "--check", "--no-sim-log"])
        self.assertEqual(seen, [{"sim_log": True, "since_boot": False}, {"sim_log": False, "since_boot": False}])
        with mock.patch("sys.stderr", io.StringIO()), self.assertRaises(SystemExit):
            stall_capture.main(["--udid", "U", "--out", "x", "--last", "10", "--no-sim-log"])

    @staticmethod
    def listing(state):
        devices = {"devices": {"rt": [{"udid": "OTHER", "state": "Booted"}, {"udid": "U", "state": state}]}}
        return lambda command, **_: mock.Mock(stdout=json.dumps(devices))

    def test_a_booted_simulator_passes_without_a_capture(self):
        calls = []
        with mock.patch.object(stall_capture, "capture", lambda *a, **k: calls.append(a) or []):
            status, lines = stall_capture.require_booted("U", "out", 360, self.listing("Booted"))
        self.assertEqual((status, calls), (0, []))
        self.assertEqual(lines, ["simulator U is Booted"])

    @staticmethod
    def sim(states, boot_fails=False):
        """A simctl that lists the simulator in each of `states` in turn
        and records the calls; bootstatus fails when asked."""
        calls, left = [], list(states)

        def run(command, **_):
            calls.append(command[2])
            if command[2] == "bootstatus":
                if boot_fails:
                    raise subprocess.CalledProcessError(149, command)
                return mock.Mock(stdout="")
            devices = {"devices": {"rt": [{"udid": "U", "state": left.pop(0)}]}}
            return mock.Mock(stdout=json.dumps(devices))
        return run, calls

    def test_a_simulator_booted_again_runs_the_tour_and_leaves_a_note(self):
        # Run 49420479748, large-light and large-dark 2-of-2: Shutdown after
        # the build, with the boot step passed.
        run, calls = self.sim(["Shutdown", "Booted"])
        ticks = iter([100.0, 142.4])
        with tempfile.TemporaryDirectory() as folder, \
                mock.patch.object(stall_capture, "capture", lambda *a, **k: []):
            note = Path(folder) / "tour" / "large-light" / "rebooted.2-of-2.txt"
            status, lines = stall_capture.require_booted("U", folder, 360, run, note=str(note),
                                                         clock=lambda: next(ticks))
            written = note.read_text(encoding="utf-8")
        self.assertEqual((status, calls), (0, ["list", "bootstatus", "list"]))
        self.assertTrue(lines[0].startswith("::warning::simulator U was Shutdown, not Booted, before the tour; "
                                            "booted it again in 42 s; "), lines)
        self.assertEqual(written, "was Shutdown before the tour; booted again in 42 s; the quiet step did not run "
                                  "again\n")

    def test_a_note_that_cannot_be_written_warns_and_the_tour_goes_on(self):
        run, _ = self.sim(["Shutdown", "Booted"])
        with tempfile.TemporaryDirectory() as folder, \
                mock.patch.object(stall_capture, "capture", lambda *a, **k: []):
            blocker = Path(folder) / "file"
            blocker.write_text("", encoding="utf-8")
            status, lines = stall_capture.require_booted("U", folder, 360, run, note=str(blocker / "rebooted.txt"))
        self.assertEqual(status, 0)
        self.assertTrue(any(line.startswith("::warning::could not write the second boot's note ") for line in lines),
                        lines)

    def test_a_second_boot_that_fails_stops_the_tour_without_a_note(self):
        for run, calls in (self.sim(["Shutdown"], boot_fails=True), self.sim(["Shutdown", "Shutdown"])):
            with tempfile.TemporaryDirectory() as folder, \
                    mock.patch.object(stall_capture, "capture", lambda *a, **k: []):
                note = Path(folder) / "rebooted.txt"
                status, lines = stall_capture.require_booted("U", folder, 360, run, note=str(note))
                self.assertFalse(note.exists())
            self.assertEqual(status, 1)
            self.assertTrue(lines[0].startswith("::error::simulator U is Shutdown, not Booted, before the tour, and "
                                                "booting it again failed: "), lines)

    def test_a_simulator_that_is_not_booted_fails_after_a_capture_without_its_log(self):
        # Run 49211831478, small-ax3 2-of-2: the build ran, then simctl said
        # Shutdown at the tour's first call, and nothing said why. The second
        # boot fails here too (the listing stays Shutdown).
        calls = []
        shutdown = ("2026-11-03 CoreSimulatorService: Shutting down iOS 27.2 (U) because a path is on an "
                    "unmounting volume")
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / "coresimulator-log-since-boot.txt").write_text(
                "2026-11-03 simdiskimaged: Unmounting /Volumes/x attempt=0\n" + shutdown + "\n", encoding="utf-8")
            (Path(folder) / "coresimulator-log.txt").write_text("noise\n" + shutdown + "\n", encoding="utf-8")
            with mock.patch.object(stall_capture, "capture",
                                   lambda *a, **k: calls.append((a, k)) or ["sample: exited 1"]):
                status, lines = stall_capture.require_booted("U", folder, 360, self.listing("Shutdown"))
        self.assertEqual(status, 1)
        self.assertEqual(calls, [(("U", folder, 360), {"sim_log": False})])
        self.assertTrue(lines[0].startswith("::error::simulator U is Shutdown, not Booted, before the tour, "), lines)
        self.assertIn(folder, lines[0])
        # Both host records are read, and a line in both is quoted once.
        self.assertEqual(lines[1:], ["host log: 2026-11-03 simdiskimaged: Unmounting /Volumes/x attempt=0",
                                     f"host log: {shutdown}", "stall capture: sample: exited 1"])

    def test_an_unreadable_state_does_not_stop_the_tour(self):
        def hangs(command, **_):
            raise subprocess.TimeoutExpired(command, 20)
        for run in (hangs, lambda command, **_: mock.Mock(stdout="not json"),
                    lambda command, **_: mock.Mock(stdout="[]"),
                    lambda command, **_: mock.Mock(stdout='{"devices": {"rt": []}}')):
            with mock.patch.object(stall_capture, "capture", lambda *a, **k: self.fail("captured")):
                status, lines = stall_capture.require_booted("U", "out", 360, run)
            self.assertEqual(status, 0)
            self.assertTrue(lines[0].startswith("::warning::could not read simulator U's state ("), lines)

    def test_main_require_booted_fails_and_writes_the_summary(self):
        with tempfile.TemporaryDirectory() as folder:
            summary = Path(folder) / "summary.md"
            with mock.patch.object(stall_capture, "require_booted",
                                   lambda *a, **k: (1, ["::error::simulator U is Shutdown, not Booted", "host log: x"])), \
                    mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary)}), \
                    mock.patch("sys.stdout", io.StringIO()) as out:
                status = stall_capture.main(["--udid", "U", "--out", folder, "--last", "10", "--require-booted"])
            written = summary.read_text(encoding="utf-8")
        self.assertEqual(status, 1)
        self.assertIn("::error::simulator U is Shutdown, not Booted\nhost log: x\n", out.getvalue())
        self.assertEqual(written, "- simulator U is Shutdown, not Booted\n")
        with mock.patch("sys.stderr", io.StringIO()), self.assertRaises(SystemExit):
            stall_capture.main(["--udid", "U", "--out", "x", "--last", "10", "--note", "n.txt"])

    def test_main_passes_the_note_and_summarises_the_warning(self):
        seen = []
        with tempfile.TemporaryDirectory() as folder:
            summary = Path(folder) / "summary.md"
            with mock.patch.object(stall_capture, "require_booted",
                                   lambda *a, **k: seen.append(k) or (0, ["::warning::simulator U was Shutdown"])), \
                    mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary)}), \
                    mock.patch("sys.stdout", io.StringIO()):
                status = stall_capture.main(["--udid", "U", "--out", folder, "--last", "10", "--require-booted",
                                             "--note", "n.txt"])
            written = summary.read_text(encoding="utf-8")
        self.assertEqual((status, seen), (0, [{"note": "n.txt"}]))
        self.assertEqual(written, "- simulator U was Shutdown\n")

    def test_the_records_name_the_simulator_and_the_log_window(self):
        found = dict(record for _, records in stall_capture.phases("ABC", 360) for record in records)
        self.assertIn("ABC", found["simulator-log"])
        # The log starts after the other phases, so it reaches back past them.
        reach = 360 + stall_capture.LISTS_LIMIT + stall_capture.SAMPLE_LIMIT + 2 * stall_capture.STOP_GRACE
        self.assertIn(f"{int(reach)}s", found["simulator-log"])
        self.assertIn("ABC", found["simulator-jobs"])
        predicate = found["simulator-log"][found["simulator-log"].index("--predicate") + 1]
        self.assertEqual(predicate, stall_capture.log_predicate())
        for name in stall_capture.LAUNCH_PROCESSES:
            self.assertIn(f'"{name}"', predicate)

    def test_the_log_keeps_the_app_and_its_runner(self):
        # Process names are the products' names, so a rename must reach the
        # filter.
        project = (SCRIPTS.parent / "project.yml").read_text(encoding="utf-8")
        products = re.findall(r"PRODUCT_NAME: (\S+)", project)
        app = next(name for name in products if not name.endswith("Tests"))
        runner = next(name for name in products if name.endswith("UITests")) + "-Runner"
        self.assertIn(app, stall_capture.LAUNCH_PROCESSES)
        self.assertIn(runner, stall_capture.LAUNCH_PROCESSES)

    # Screenshots run 49195618368, large-light's pre-tour check.
    SYSCTL = "{ 454.78 469.66 269.02 }\n4802\n16384\n"
    PS = ("66.0 /Library/Developer/CoreSimulator/Volumes/iOS_23A/Library/Developer/CoreSimulator/Profiles/Runtimes/"
          "iOS 26.2.simruntime/Contents/Resources/RuntimeRoot/usr/libexec/diagnosticd\n"
          "34.1 /usr/libexec/diagnosticd\n21.4 /Library/Frameworks/Python.framework/Versions/3.15/Resources/"
          "Python.app/Contents/MacOS/Python\n6.5 /sbin/launchd\n3.1 /usr/sbin/cfprefsd\n2.9 /usr/libexec/nsurlsessiond\n")

    @staticmethod
    def host(sysctl=SYSCTL, ps=PS):
        """A fake subprocess.run answering sysctl and ps; an exception
        instead of text is raised."""
        def run(command, **_):
            answer = sysctl if command[0] == "sysctl" else ps
            if isinstance(answer, BaseException):
                raise answer
            return mock.Mock(stdout=answer)
        return run

    def test_host_now_reads_load_free_memory_and_the_busiest_processes(self):
        self.assertEqual(stall_capture.host_now(self.host()),
                         "load 454.78 469.66 269.02 (1, 5, 15 min), 75 MB free; busiest: sim diagnosticd 66%, "
                         "host diagnosticd 34%, host Python 21%, host launchd 6%, host cfprefsd 3%")
        # An app the simulator runs lives under its device folder.
        app = "12.0 /Library/Developer/CoreSimulator/Devices/ABC/data/Containers/Bundle/WhatShouldIEat\n"
        self.assertIn("busiest: sim WhatShouldIEat 12%, sim diagnosticd 66%", stall_capture.host_now(self.host(ps=app + self.PS)))

    def test_host_now_says_why_it_has_nothing(self):
        hung = subprocess.TimeoutExpired("sysctl", stall_capture.HOST_NOW_LIMIT)
        line = stall_capture.host_now(self.host(sysctl=hung))
        self.assertTrue(line.startswith("host state unavailable (TimeoutExpired("), line)
        self.assertIn("; busiest: sim diagnosticd 66%", line)
        self.assertTrue(stall_capture.host_now(self.host(sysctl="")).startswith("host state unavailable (IndexError("))
        self.assertTrue(stall_capture.host_now(self.host(sysctl="{ 1 2 3 }\nx\n16384\n")).startswith(
            "host state unavailable (ValueError("))
        self.assertTrue(stall_capture.host_now(self.host(sysctl=OSError("no sysctl"))).startswith(
            "host state unavailable (OSError("))
        line = stall_capture.host_now(self.host(ps=subprocess.TimeoutExpired("ps", 2.0)))
        self.assertIn("busiest: unavailable (TimeoutExpired(", line)
        line = stall_capture.host_now(self.host(ps=OSError("no ps")))
        self.assertTrue(line.endswith("75 MB free; busiest: unavailable (OSError('no ps'))"), line)
        self.assertTrue(stall_capture.host_now(self.host(ps="")).endswith("busiest: none listed"))
        self.assertTrue(stall_capture.host_now(self.host(ps="%CPU COMMAND\n")).endswith(
            "busiest: none listed (1 unread)"))

    def test_a_line_ps_gives_that_cannot_be_read_is_skipped_not_the_list(self):
        # A header, a line with no path, then the five good ones.
        line = stall_capture.host_now(self.host(ps="%CPU COMMAND\n12.0\n" + self.PS))
        self.assertTrue(line.endswith("busiest: sim diagnosticd 66%, host diagnosticd 34%, host Python 21%, "
                                      "host launchd 6%, host cfprefsd 3% (2 unread)"), line)

    def test_the_check_prints_each_records_time_and_size(self):
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / "simulator-log.txt").write_text("$ log show\n\nline\n\nexit 0 after 5.9 s\n",
                                                            encoding="utf-8")
            self.assertEqual(stall_capture.sizes(folder),
                             ["stall capture check: simulator-log: exit 0 after 5.9 s, 5 lines, 0 KB"])

    def test_a_record_that_cannot_be_written_is_a_problem(self):
        # A folder where the record's file should go makes open() fail.
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / "blocked.txt").mkdir()
            problems = stall_capture.capture("UDID", folder, 10, [(5.0, [
                ("blocked", [sys.executable, "-I", "-c", "pass"]),
                ("fine", [sys.executable, "-I", "-c", "pass"]),
            ])])
        self.assertEqual(len(problems), 1)
        self.assertTrue(problems[0].startswith("blocked: "), problems)

    def test_an_output_folder_that_cannot_be_made_is_a_warning(self):
        with tempfile.TemporaryDirectory() as folder:
            taken = Path(folder) / "taken"
            taken.write_text("", encoding="utf-8")
            with mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": ""}), \
                    mock.patch("sys.stdout", io.StringIO()) as out:
                status = stall_capture.main(["--udid", "U", "--out", str(taken), "--last", "10", "--check"])
        self.assertEqual(status, 0)
        self.assertIn(f"::warning::stall capture: could not write {taken}: ", out.getvalue())

    def test_check_warns_and_summarises_a_problem_without_failing(self):
        # A broken diagnostic must not fail every screenshot job.
        with tempfile.TemporaryDirectory() as folder:
            summary = Path(folder) / "summary.md"
            with mock.patch.object(stall_capture, "capture", lambda *a, **k: ["x: exited 1"]), \
                    mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary)}), \
                    mock.patch("sys.stdout", io.StringIO()) as out:
                self.assertEqual(stall_capture.main(["--udid", "U", "--out", folder, "--last", "10", "--check"]), 0)
                checked = out.getvalue()
                out.seek(0)
                out.truncate()
                self.assertEqual(stall_capture.main(["--udid", "U", "--out", folder, "--last", "10"]), 0)
                plain = out.getvalue()
            written = summary.read_text(encoding="utf-8")
        self.assertIn(f"::warning::stall capture: x: exited 1 (see {folder})", checked)
        self.assertEqual(plain, f"stall capture: x: exited 1 (see {folder})\n")
        self.assertEqual(written, f"- stall capture: x: exited 1 (see {folder})\n")

    def test_a_summary_that_cannot_be_written_is_a_warning(self):
        with tempfile.TemporaryDirectory() as folder, \
                mock.patch.object(stall_capture, "capture", lambda *a, **k: ["x: exited 1"]), \
                mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": folder}), \
                mock.patch("sys.stdout", io.StringIO()) as out:
            self.assertEqual(stall_capture.main(["--udid", "U", "--out", folder, "--last", "10", "--check"]), 0)
        self.assertIn("::warning::stall capture: could not write the job summary: ", out.getvalue())

    def test_a_bad_argument_still_fails(self):
        with mock.patch("sys.stderr", io.StringIO()), self.assertRaises(SystemExit) as stopped:
            stall_capture.main(["--udid", "U", "--last", "10", "--check"])
        self.assertEqual(stopped.exception.code, 2)


class QuietSim(unittest.TestCase):
    WORKFLOW = SCRIPTS.parent / ".github" / "workflows" / "screenshots.yml"

    def services(self, text):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        path = Path(folder.name) / "services.txt"
        path.write_text(text, encoding="utf-8")
        return path

    def test_the_services_file_keeps_what_the_tour_needs(self):
        stop, keep = quiet_sim.read_services()
        self.assertGreater(len(stop), 0)
        for label, reason in stop:
            self.assertTrue(label.startswith("com.apple."), label)
            self.assertGreater(len(reason.split()), 1, label)
        # The services the tour runs through (the lead's list); the map
        # states ask for the location.
        for needed in ("com.apple.SpringBoard", "com.apple.backboardd", "com.apple.runningboardd",
                       "com.apple.testmanagerd", "com.apple.accessibility.axAuditDaemon.deviceservice",
                       "com.apple.AccessibilityUIServer", "com.apple.locationd"):
            self.assertTrue(any(quiet_sim.kept(needed, pattern) for pattern in keep), needed)

    def test_a_services_file_that_breaks_its_rules_is_refused(self):
        cases = {
            "keep com.apple.accessibility.*  needed\nstop com.apple.accessibility.heard  no\n":
                "com.apple.accessibility.heard: the tour needs it (keep com.apple.accessibility.*)",
            "keep com.apple.SpringBoard  needed\nstop com.apple.SpringBoard  no\n":
                "com.apple.SpringBoard: the tour needs it",
            "stop com.apple.chronod  widgets\nstop com.apple.chronod  again\n": "com.apple.chronod is listed twice",
            "stop com.apple.chronod\n": "line 1: want 'stop' or 'keep', a label and a reason",
            "halt com.apple.chronod  widgets\n": "line 1: want 'stop' or 'keep'",
            "stop com.apple.health*  all of it\n": "a stop entry names one label",
            "stop UIKitApplication:x[fe85]  one copy\n": "a stop entry names one label",
        }
        for text, error in cases.items():
            with self.assertRaises(quiet_sim.ServicesError) as raised:
                quiet_sim.read_services(self.services(text))
            self.assertIn(error, str(raised.exception), text)
        stop, keep = quiet_sim.read_services(self.services(
            "# a comment\n\nkeep com.apple.SpringBoard  needed\nstop\tcom.apple.chronod\tWidget timelines; none.\n"))
        self.assertEqual((stop, keep), ([("com.apple.chronod", "Widget timelines; none.")], ["com.apple.SpringBoard"]))

    def test_main_fails_on_a_bad_services_file(self):
        bad = self.services("keep com.apple.SpringBoard  x\nstop com.apple.SpringBoard  y\n")
        with mock.patch("sys.stdout", io.StringIO()) as out:
            status = quiet_sim.main(["--udid", "U", "--out", str(bad.parent / "q.txt"), "--services", str(bad)])
        self.assertEqual(status, 1)
        self.assertIn("::error::quiet sim: ", out.getvalue())

    class Sim:
        """A fake subprocess.run for `simctl spawn U launchctl ...`, with a
        clock that each call and sleep moves on."""
        def __init__(self, answers_after=0, running=("com.apple.chronod", "com.apple.apsd"), back=(),
                     fail_disable=(), not_loaded=(), off=None, disabled_word="disabled", hangs=None):
            self.now, self.calls, self.lists = 0.0, [], 0
            self.hangs = dict(hangs or {})
            self.answers_after, self.running, self.back = answers_after, set(running), set(back)
            self.fail_disable, self.not_loaded, self.off = set(fail_disable), set(not_loaded), off
            self.stopped, self.disabled_word = set(), disabled_word

        def clock(self):
            return self.now

        def sleep(self, seconds):
            self.now += seconds

        def __call__(self, command, **_):
            self.now += 1
            self.assert_spawn(command)
            verb, args = command[5], command[6:]
            left = self.hangs.get((verb, *args), 0)
            if left:
                self.hangs[(verb, *args)] = left - 1
                self.now += quiet_sim.CALL_LIMIT
                raise subprocess.TimeoutExpired(command, quiet_sim.CALL_LIMIT)
            self.calls.append((verb, *args))
            if verb == "list":
                self.lists += 1
                if self.now < self.answers_after:
                    raise subprocess.TimeoutExpired(command, quiet_sim.CALL_LIMIT)
                rows = ["PID\tStatus\tLabel", "1\t0\tcom.apple.SpringBoard"]
                for label in sorted(self.running | self.back):
                    pid = "-" if label in self.stopped and label not in self.back else "77"
                    rows.append(f"{pid}\t0\t{label}")
                return mock.Mock(returncode=0, stdout="\n".join(rows) + "\n", stderr="")
            if verb == "disable":
                label = args[0].removeprefix("system/")
                return mock.Mock(returncode=1 if label in self.fail_disable else 0, stdout="",
                                 stderr="Could not disable" if label in self.fail_disable else "")
            if verb == "bootout":
                label = args[0].removeprefix("system/")
                self.stopped.add(label)
                return mock.Mock(returncode=3 if label in self.not_loaded else 0, stdout="",
                                 stderr="No such process" if label in self.not_loaded else "")
            if verb == "print-disabled":
                off = self.off if self.off is not None else {
                    call[1].removeprefix("system/") for call in self.calls if call[0] == "disable"}
                text = "disabled services = {\n" + "".join(f'\t"{label}" => {self.disabled_word}\n' for label in sorted(off))
                return mock.Mock(returncode=0, stdout=text + "}\n", stderr="")
            raise AssertionError(command)

        @staticmethod
        def assert_spawn(command):
            assert command[:5] == ["xcrun", "simctl", "spawn", "U", "launchctl"], command

    STOP = [("com.apple.chronod", "widgets"), ("com.apple.apsd", "push"), ("com.apple.remindd", "reminders")]

    def quiet(self, sim, stop=STOP):
        recorded = []
        lines = quiet_sim.quiet("U", stop, run=sim, clock=sim.clock, sleep=sim.sleep, record=recorded.append)
        return lines, recorded

    def test_it_waits_for_launchd_then_disables_and_boots_out_each_service(self):
        # Another project's runners answered 135 to 406 s into boot.
        sim = self.Sim(answers_after=40, not_loaded={"com.apple.remindd"})
        lines, recorded = self.quiet(sim)
        self.assertEqual(sim.lists, 5)  # three without an answer, one with, one after the stops
        self.assertTrue(recorded[0].startswith("launchctl list after 1 s: no answer (did not finish in 20 s)"), recorded)
        for label, _ in self.STOP:
            disable = sim.calls.index(("disable", f"system/{label}"))
            self.assertLess(disable, sim.calls.index(("bootout", f"system/{label}")))
        self.assertEqual(len(lines), 1, lines)
        self.assertRegex(lines[0], r"^quiet sim: 3 of 3 services stopped and disabled \(2 were running\) "
                                   r"after \d+ s waiting for launchd, \d+ s in all$")

    def test_an_older_disabled_list_counts_too(self):
        lines, _ = self.quiet(self.Sim(disabled_word="true"))
        self.assertTrue(lines[0].startswith("quiet sim: 3 of 3 services stopped and disabled"), lines)
        self.assertEqual(len(lines), 1, lines)

    def test_a_call_that_runs_out_of_time_says_so_once(self):
        def hangs(command, **_):
            raise subprocess.TimeoutExpired(command, quiet_sim.CALL_LIMIT)
        self.assertEqual(quiet_sim.stop_one("U", "com.apple.apsd", hangs), [
            f"disable did not finish in {quiet_sim.CALL_LIMIT:g} s",
            f"bootout did not finish in {quiet_sim.CALL_LIMIT:g} s"])

    def test_launchd_that_never_answers_stops_nothing_and_says_so(self):
        sim = self.Sim(answers_after=10 ** 6)
        lines, _ = self.quiet(sim)
        self.assertEqual(lines, [f"quiet sim: the simulator's launchd did not answer in "
                                 f"{quiet_sim.READY_CAP:g} s; no service stopped"])
        self.assertEqual({verb for verb, *_ in sim.calls}, {"list"})
        self.assertLessEqual(sim.now, quiet_sim.READY_CAP + quiet_sim.CALL_LIMIT)

    def test_a_service_that_fails_or_comes_back_is_named(self):
        sim = self.Sim(back={"com.apple.apsd"}, fail_disable={"com.apple.chronod"},
                       off={"com.apple.apsd", "com.apple.remindd"})
        lines, _ = self.quiet(sim)
        self.assertTrue(lines[0].startswith("quiet sim: 1 of 3 services stopped and disabled"), lines[0])
        self.assertEqual(lines[1:], [
            "quiet sim: com.apple.chronod: disable exited 1: Could not disable",
            "quiet sim: com.apple.chronod: not in the disabled list",
            "quiet sim: com.apple.apsd: running again (pid 77)",
        ])

    HANGS = {("bootout", "system/com.apple.apsd"): 1, ("disable", "system/com.apple.chronod"): 1}

    def test_a_service_the_first_pass_missed_gets_a_second(self):
        sim = self.Sim(hangs=self.HANGS)
        lines, recorded = self.quiet(sim)
        self.assertEqual(len(lines), 1, lines)
        self.assertRegex(lines[0], r"^quiet sim: 3 of 3 services stopped and disabled .* s in all, "
                                   r"with a second pass for 2$")
        self.assertEqual(sim.calls.count(("disable", "system/com.apple.remindd")), 1)
        self.assertEqual([line for line in recorded if line.startswith("first pass: ")], [
            "first pass: com.apple.chronod: disable did not finish in 20 s; not in the disabled list",
            "first pass: com.apple.apsd: bootout did not finish in 20 s; running again (pid 77)"])

    def test_a_service_back_during_the_second_pass_is_named(self):
        sim = self.Sim(hangs=self.HANGS)
        settle = sim.sleep

        def sleep(seconds):
            settle(seconds)
            if sim.calls.count(("bootout", "system/com.apple.chronod")) == 2:
                sim.back.add("com.apple.remindd")
        sim.sleep = sleep
        lines, _ = self.quiet(sim)
        self.assertTrue(lines[0].startswith("quiet sim: 2 of 3 services stopped and disabled"), lines[0])
        self.assertEqual(lines[1:], ["quiet sim: com.apple.remindd: running again (pid 77)"])

    def test_an_unreadable_list_gets_a_second_pass(self):
        lines, recorded = self.quiet(self.Sim(hangs={("print-disabled", "system"): 1}))
        self.assertIn("first pass: com.apple.apsd: disabled list unreadable", recorded)
        self.assertEqual(len(lines), 1, lines)
        self.assertTrue(lines[0].endswith("with a second pass for 3"), lines[0])

    def test_there_is_no_third_pass(self):
        sim = self.Sim(hangs={("bootout", "system/com.apple.apsd"): 2})
        lines, _ = self.quiet(sim)
        self.assertTrue(lines[0].startswith("quiet sim: 2 of 3 services stopped and disabled"), lines[0])
        self.assertEqual(lines[1:], ["quiet sim: com.apple.apsd: bootout did not finish in 20 s",
                                     "quiet sim: com.apple.apsd: running again (pid 77)"])
        self.assertEqual(sim.lists, 3)

    def test_the_second_pass_stays_inside_the_time_the_step_allows(self):
        self.assertEqual([quiet_sim.pass_worst(count) for count in (4, 5)], [90, 130])
        for answers_after, ran in ((quiet_sim.READY_CAP / 2, True), (quiet_sim.READY_CAP - 2 * quiet_sim.READY_POLL, False)):
            sim = self.Sim(answers_after=answers_after, hangs=self.HANGS)
            lines, _ = self.quiet(sim)
            self.assertIn("with a second pass for 2" if ran else "no time for a second pass for 2", lines[0])
            self.assertEqual(len(lines), 1 if ran else 5, lines)

    def test_main_warns_and_summarises_but_never_fails_on_a_stop(self):
        sim = self.Sim(back={"com.apple.apsd"})
        services = self.services("stop com.apple.apsd  push\n")
        summary = services.parent / "summary.md"
        real = quiet_sim.quiet
        with mock.patch.object(quiet_sim, "quiet", lambda udid, stop, record: real(
                    udid, stop, run=sim, clock=sim.clock, sleep=sim.sleep, record=record)), \
                mock.patch.object(stall_capture, "device_state", lambda udid: ("Booted", None)), \
                mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary)}), \
                mock.patch("sys.stdout", io.StringIO()) as out:
            status = quiet_sim.main(["--udid", "U", "--out", str(services.parent / "logs" / "q.txt"),
                                     "--services", str(services)])
        self.assertEqual(status, 0)
        self.assertIn("::warning::quiet sim: com.apple.apsd: running again (pid 77)", out.getvalue())
        written = summary.read_text(encoding="utf-8")
        self.assertTrue(written.startswith("- quiet sim: 0 of 1 services stopped"), written)
        record = (services.parent / "logs" / "q.txt").read_text(encoding="utf-8")
        self.assertIn("launchctl list after 1 s: 3 jobs", record)
        self.assertIn("running again", record)

    def test_a_simulator_that_is_not_booted_is_left_to_the_tour_check(self):
        # A simulator that shut down after the boot would cost the whole
        # launchd wait, then blame launchd.
        services = self.services("stop com.apple.apsd  push\n")
        with mock.patch.object(stall_capture, "device_state", lambda udid: ("Shutdown", None)), \
                mock.patch.object(quiet_sim, "quiet", lambda *a, **k: self.fail("quieted")), \
                mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": ""}), \
                mock.patch("sys.stdout", io.StringIO()) as out:
            status = quiet_sim.main(["--udid", "U", "--out", str(services.parent / "q.txt"),
                                     "--services", str(services)])
            record = (services.parent / "q.txt").read_text(encoding="utf-8")
        self.assertEqual(status, 0)
        self.assertEqual(out.getvalue(), "quiet sim: simulator U is Shutdown; no service stopped\n")
        self.assertEqual(record, out.getvalue())

    def test_an_unexpected_error_is_reported_not_raised(self):
        services = self.services("stop com.apple.apsd  push\n")
        with mock.patch.object(quiet_sim, "run_and_record", mock.Mock(side_effect=UnicodeDecodeError(
                    "utf-8", b"\xff", 0, 1, "bad"))), \
                mock.patch("sys.stdout", io.StringIO()) as out:
            status = quiet_sim.main(["--udid", "U", "--out", "q.txt", "--services", str(services)])
        self.assertEqual(status, 1)
        self.assertTrue(out.getvalue().startswith("::error::quiet sim: stopped by UnicodeDecodeError("), out.getvalue())

    def step(self, name):
        workflow = self.WORKFLOW.read_text(encoding="utf-8")
        return workflow.split(f"      - name: {name}", 1)[1].split("\n      - ", 1)[0]

    def test_the_quiet_step_runs_between_the_boot_and_the_tour_within_its_limit(self):
        workflow = self.WORKFLOW.read_text(encoding="utf-8")
        at = workflow.index("- name: Quiet the simulator")
        self.assertLess(workflow.index("- name: Boot the simulator"), at)
        self.assertLess(at, workflow.index("- name: Tour "))
        step = self.step("Quiet the simulator")
        self.assertIn("if: ${{ env.QUIET_SIM == 'on' }}", step)
        # A crash or a step timeout must not cost the tour.
        self.assertIn("continue-on-error: true", step)
        self.assertIn("scripts/screenshots/quiet_sim.py --udid \"${{ steps.sim.outputs.udid }}\"", step)
        limit = int(re.search(r"timeout-minutes: (\d+)", step).group(1)) * 60
        stop, _ = quiet_sim.read_services()
        self.assertLess(quiet_sim.worst(len(stop)), limit)

    def tour_job(self):
        workflow = self.WORKFLOW.read_text(encoding="utf-8")
        return workflow.split("\n  tour:\n", 1)[1].split("\n    steps:\n", 1)[0]

    def test_each_load_fix_has_its_own_switch(self):
        job = self.tour_job()
        self.assertIn('QUIET_SIM: "on"', job)
        self.assertIn('SIM_LOG_ONLY_ON_STALL: "on"', job)
        text = (SCRIPTS / "screenshots" / "run_tour.sh").read_text(encoding="utf-8")
        self.assertIn('if [ "${SIM_LOG_ONLY_ON_STALL:-off}" = on ]; then SIM_LOG_FLAG="--no-sim-log"; fi', text)
        self.assertIn("--check $SIM_LOG_FLAG", text)

    def test_the_boot_step_marks_the_time_the_host_log_reaches_back_to(self):
        step = self.step("Boot the simulator")
        self.assertLess(step.index('echo "SIM_BOOTED_AT=$(date +%s)" >> "$GITHUB_ENV"'), step.index("bootstatus"))


class ScreenshotTrigger(unittest.TestCase):
    """screenshots.yml leaves out design sources that reach the app only
    through generated files; this holds it to that."""

    ROOT = SCRIPTS.parent
    WORKFLOWS = ROOT / ".github" / "workflows"

    def covered(self, path, patterns):
        return tour_scope.on_trigger(path.relative_to(self.ROOT).as_posix(), patterns)

    def test_a_trigger_path_is_a_folder_or_one_file(self):
        head = "on:\n  pull_request:\n    paths:\n"
        self.assertEqual(tour_scope.trigger_paths(head + '      - "App/**"\n      - "project.yml"\n'),
                         ["App/**", "project.yml"])
        self.assertTrue(tour_scope.on_trigger("App/Main.swift", ["App/**"]))
        self.assertFalse(tour_scope.on_trigger("Apple/Main.swift", ["App/**"]))
        self.assertFalse(tour_scope.on_trigger("docs/project.yml", ["project.yml"]))
        for odd in ("!App/**", "**/*.swift", "App/*", "App/**/Main.swift"):
            with self.subTest(odd=odd), self.assertRaisesRegex(ValueError, "cannot read the trigger path"):
                tour_scope.trigger_paths(f'{head}      - "{odd}"\n')

    def test_generated_design_files_start_the_tour(self):
        patterns = tour_scope.trigger_paths()
        outputs = [gen_tokens.SWIFT_OUT, gen_tokens.AUDIT_OUT, gen_glyph_assets.CATALOG, gen_glyph_assets.SWIFT_OUT]
        for path in outputs:
            self.assertTrue(self.covered(path, patterns), path)
        self.assertEqual([p for p in patterns if p.startswith("design/")], ["design/fonts/**"])

    def test_the_audit_policy_and_the_targets_it_uses_start_the_tour(self):
        kit = self.ROOT / "Packages" / "WSIEKit"
        manifest = (kit / "Package.swift").read_text(encoding="utf-8")
        declared = re.search(r'\.target\(name: "TourAudit", dependencies: \[([^\]]*)\]', manifest)
        self.assertIsNotNone(declared)
        used = re.findall(r'"(\w+)"', declared.group(1))
        self.assertTrue(used)
        for target in ["TourAudit", *used]:
            self.assertTrue(self.covered(kit / "Sources" / target / "Probe.swift", tour_scope.trigger_paths()), target)

    def test_the_script_xcodegen_runs_starts_the_tour(self):
        project = (self.ROOT / "project.yml").read_text(encoding="utf-8")
        commands = re.findall(r"^\s*preGenCommand:\s*(.+)$", project, re.M)
        scripts = [word for command in commands for word in command.split() if word.endswith(".py")]
        self.assertEqual(scripts, ["scripts/fetch_yelp_assets.py"])
        for script in scripts:
            self.assertTrue(self.covered(self.ROOT / script, tour_scope.trigger_paths()), script)

    def test_ci_checks_the_generated_files_on_every_pull_request(self):
        ci = (self.WORKFLOWS / "ci.yml").read_text(encoding="utf-8")
        trigger = ci.split("on:\n", 1)[1].split("\njobs:", 1)[0]
        self.assertNotIn("paths", trigger)
        self.assertIn("pull_request:", trigger)
        design = ci.split("\n  design:\n", 1)[1].split("\n  # ", 1)[0]
        self.assertNotIn("\n    if:", design)
        self.assertIn("run: python3 -I -B scripts/gen_tokens.py --check", design)
        self.assertIn("run: python3 -I -B scripts/gen_glyph_assets.py --check", design)



class TourScope(unittest.TestCase):
    """tour_scope.py: a draft pull request tours the areas it changes;
    everything else tours everything (docs/app-spec.md, 7.1)."""

    LIGHT = {"device": "large", "config": "large-light", "appearance": "light", "text_size": ""}
    AX3 = {"device": "small", "config": "small-ax3", "appearance": "light", "text_size": "AX"}
    ROWS = [LIGHT, {**AX3, "shard": "1-of-2"}, {**AX3, "shard": "2-of-2"}]
    ORDER = ["gallery-index", "gallery-type", "decide-home", "reveal-card", "nearby-map", "settings-home"]

    WEIGHTS = {"configs": dict.fromkeys(("large-light", "small-ax3"), {"seconds": dict.fromkeys(ORDER, 60)})}
    FEATURES = tour_scope.FEATURES
    SHARED = "Packages/WSIEKit/Sources/WSIEDesign/Tokens.generated.swift"
    NO_PROOF = "only the full tour of the ready pull request does"
    FULL = "Full tour: every state in every configuration"
    RECORDED = {40: ("design-gaps", []), 55: ("ci/macos-26-trial", []), 58: ("feature-decide", ["shell", "decide"]),
                60: ("feature-meals", ["meals"])}

    def scope(self, event="pull_request", branch="decide", draft=True, only="", files=(), weights=None):
        return tour_scope.scope(event, branch, draft, only, self.ROWS, self.ORDER, files, tour_scope.trigger_paths(),
                                weights or self.WEIGHTS)

    def recorded(self, number):
        """The changed files of a real pull request; RECORDED holds its
        branch and the areas picked."""
        return (SCRIPTS / "tests" / "fixtures" / "draft-files" / f"pr-{number}.txt").read_text(
            encoding="utf-8").splitlines()

    def test_a_draft_from_an_area_branch_tours_the_area_one_job_per_configuration(self):
        states, rows, line = self.scope()
        self.assertEqual(states, ["gallery-index", "decide-home", "reveal-card"])
        self.assertEqual(rows, [self.LIGHT, self.AX3])
        self.assertIn("Toured: decide states, gallery-index (3 in all).", line)
        self.assertIn("NOT toured: shell states, nearby states, meals states, settings states, "
                      "the gallery past gallery-index.", line)
        self.assertEqual(self.scope(branch="nearby/map-pins")[0], ["gallery-index", "nearby-map"])

    def test_a_draft_tours_each_area_it_changes(self):
        states, rows, line = self.scope(branch="map-pins", files=[
            f"{self.FEATURES}/Nearby/NearbyArea.swift", "UITests/Areas/SettingsTour.swift", "docs/app-spec.md"])
        self.assertEqual((states, rows), (["gallery-index", "nearby-map", "settings-home"], [self.LIGHT, self.AX3]))
        self.assertIn("NOT toured: shell states, decide states, meals states, the gallery past gallery-index.", line)
        self.assertEqual(self.scope(files=[f"{self.FEATURES}/Nearby/NearbyArea.swift"])[0],
                         ["gallery-index", "decide-home", "reveal-card", "nearby-map"])

    def test_a_shared_file_leaves_a_picked_area_alone_and_the_line_says_so(self):
        for case in (dict(files=[self.SHARED]),
                     dict(branch="x", files=[self.SHARED, f"{self.FEATURES}/Decide/DecideArea.swift"])):
            with self.subTest(case=case):
                states, rows, line = self.scope(**case)
                self.assertEqual((states, rows),
                                 (["gallery-index", "decide-home", "reveal-card"], [self.LIGHT, self.AX3]))
                self.assertIn("settings states, the gallery (a shared file changed).", line)
                self.assertIn(self.NO_PROOF, line)

    def test_a_trigger_path_no_area_holds_is_shared(self):
        for path in (f"{self.FEATURES}/WSIEFeaturesModule.swift", f"{self.FEATURES}/Profile/ProfileArea.swift",
                     f"{self.FEATURES}/decide/DecideArea.swift", "UITests/Areas/ProfileTour.swift",
                     "UITests/Areas/Decide/DecideTour.swift", "UITests/TourRegistry.swift", ".github/macos.env"):
            with self.subTest(path=path):
                self.assertEqual(tour_scope.draft_pick("x", [path], tour_scope.trigger_paths()), ([], [path]))

    def test_recorded_pull_requests_tour_their_areas_or_everything(self):
        order, rows = tour_plan.tour_state_order(), tour_plan.tour_matrix()
        weights = strict_json.read(tour_plan.TOUR_WEIGHTS)
        for number, (branch, areas) in self.RECORDED.items():
            with self.subTest(number=number):
                files = self.recorded(number)
                picked, shared = tour_scope.draft_pick(branch, files, tour_scope.trigger_paths())
                self.assertEqual(picked, areas)
                self.assertTrue(shared)
                states, jobs, _ = tour_scope.scope("pull_request", branch, True, "", rows, order, files,
                                                      tour_scope.trigger_paths(), weights)
                if not areas:
                    self.assertEqual((states, jobs), ([], rows))
                    continue
                prefixes = tuple(prefix for area in areas for prefix in tour_scope.TOUR_AREAS[area])
                self.assertEqual(states, [name for name in order if name.startswith(("gallery-index", *prefixes))])
                self.assertEqual(len(jobs), len(tour_plan.tour_configs()))

    def test_picked_states_past_the_time_rule_run_the_full_tour(self):
        room = tour_plan.TOUR_STEP_BUDGET - tour_plan.TOUR_OVERHEAD
        seconds = {**dict.fromkeys(self.ORDER, 1), "decide-home": room - 2}
        weights = {"configs": {"large-light": {"seconds": dict.fromkeys(self.ORDER, 1)},
                               "small-ax3": {"seconds": seconds}}}
        self.assertEqual(self.scope(weights=weights)[0], ["gallery-index", "decide-home", "reveal-card"])
        seconds["decide-home"] += 1
        states, rows, line = self.scope(weights=weights)
        self.assertEqual((states, rows), ([], self.ROWS))
        self.assertIn("one small-ax3 job would take 30.0 minutes, over the 30-minute rule", line)
        del seconds["decide-home"]
        states, rows, line = self.scope(weights=weights)
        self.assertEqual((states, rows), ([], self.ROWS))
        self.assertIn("decide-home has no weight in small-ax3", line)

    def test_a_draft_that_picks_no_area_or_cannot_be_read_runs_the_full_tour(self):
        for case, why in ((dict(files=None), "the changed files could not be read"),
                          (dict(branch="app-shell"), "names no area"), (dict(branch="decided"), "names no area"),
                          (dict(branch="fonts", files=[self.SHARED]), "names no area"),
                          (dict(branch="nearby-fix", files=["docs/app-spec.md"]), "names no area")):
            with self.subTest(case=case):
                states, rows, line = self.scope(**case)
                self.assertEqual((states, rows), ([], self.ROWS))
                self.assertTrue(line.startswith(self.FULL), line)
                self.assertIn(why, line)
                self.assertIn(self.NO_PROOF, line)

    def test_a_picked_area_with_no_state_runs_the_full_tour(self):
        """ORDER has no meals state and no shell state."""
        meals = f"{self.FEATURES}/Meals/MealsArea.swift"
        for case, named in ((dict(branch="meals"), "meals"), (dict(branch="decide", files=[meals]), "meals"),
                            (dict(branch="shell", files=[meals]), "shell, meals")):
            with self.subTest(case=case):
                states, rows, line = self.scope(**case)
                self.assertEqual((states, rows), ([], self.ROWS))
                self.assertIn(f"{self.FULL}, because TourRegistry.swift has no state for an area the draft picks: "
                              f"{named}. ", line)

    def test_everything_else_tours_everything(self):
        files = [f"{self.FEATURES}/Nearby/NearbyArea.swift"]
        for case in (dict(draft=False, files=files), dict(event="workflow_dispatch", branch=""),
                     dict(event="push", branch="")):
            with self.subTest(case=case):
                self.assertEqual(self.scope(**case), ([], self.ROWS, self.FULL))

    def test_a_manual_run_with_states_tours_those(self):
        states, rows, _ = self.scope(event="workflow_dispatch", branch="", draft=False, only=" nearby-map, gallery-type,")
        self.assertEqual((states, rows), (["nearby-map", "gallery-type"], [self.LIGHT, self.AX3]))
        with self.assertRaisesRegex(ValueError, "no state gallery-nowhere"):
            self.scope(event="workflow_dispatch", only="gallery-type,gallery-nowhere")

    def main_lines(self, changed):
        """main's outputs for a draft from `settings`, with what git gives."""
        env = {"EVENT": "pull_request", "BRANCH": "settings", "DRAFT": "true", "ONLY": ""}
        with mock.patch.dict("os.environ", env), mock.patch("sys.stdout", new=io.StringIO()) as out, \
                mock.patch("sys.stderr"), mock.patch.object(tour_scope, "changed_files", side_effect=[changed]):
            self.assertEqual(tour_scope.main(), 0)
        return dict(line.split("=", 1) for line in out.getvalue().splitlines())

    def rows_of(self, lines):
        return json.loads(lines["matrix"])["include"]

    def test_main_prints_the_outputs(self):
        lines = self.main_lines([])
        self.assertEqual(set(lines), {"only", "matrix", "scope"})
        self.assertTrue(lines["only"].startswith("gallery-index"))
        rows = self.rows_of(lines)
        self.assertEqual([row["config"] for row in rows], list(tour_plan.tour_configs()))
        self.assertFalse(any("shard" in row for row in rows))
        lines = self.main_lines(subprocess.CalledProcessError(128, ["git"]))
        self.assertEqual((lines["only"], self.rows_of(lines)), ("", tour_plan.tour_matrix()))
        self.assertIn("could not be read", lines["scope"])
        env = {"EVENT": "workflow_dispatch", "BRANCH": "", "DRAFT": "", "ONLY": "gallery-nowhere"}
        with mock.patch.dict("os.environ", env), mock.patch("sys.stdout"), mock.patch("sys.stderr"):
            self.assertEqual(tour_scope.main(), 1)

    def test_a_drafts_files_come_from_the_merge_commit(self):
        """On a real repo, through engine_only.py. A file moved out of an area still names the area."""
        with tempfile.TemporaryDirectory() as folder:
            env = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t",
                   "GIT_COMMITTER_EMAIL": "t@t"}

            def git(*args):
                subprocess.run(["git", "-C", folder, *args], check=True, capture_output=True, env=env)

            def write(path):
                Path(folder, path).parent.mkdir(parents=True, exist_ok=True)
                Path(folder, path).write_text(f"// {path}\n" * 20, encoding="utf-8")

            old, new = f"{self.FEATURES}/Decide/Card.swift", "Packages/WSIEKit/Sources/WSIEDesign/Card.swift"
            git("init", "-q", "-b", "base")
            write(old)
            git("add", "-A")
            git("commit", "-q", "-m", "base")
            git("checkout", "-q", "-b", "pr")
            Path(folder, new).parent.mkdir(parents=True)
            git("mv", old, new)
            git("commit", "-q", "-m", "move")
            git("checkout", "-q", "base")
            write("docs/from-the-base.md")
            git("add", "-A")
            git("commit", "-q", "-m", "more on the base")
            git("merge", "-q", "--no-ff", "-m", "merge", "pr")
            with mock.patch.object(sys.modules["engine_only"], "REPO", Path(folder)):
                files, patterns, _ = tour_scope.draft_inputs()
                self.assertEqual(sorted(files), sorted([old, new]))
                self.assertEqual(tour_scope.draft_pick("x", files, patterns), (["decide"], [new]))
                git("checkout", "-q", "pr")
                with mock.patch("sys.stderr"):
                    self.assertIsNone(tour_scope.draft_inputs()[0], "HEAD is no merge commit")

    def test_every_pick_is_a_good_matrix(self):
        for case in (dict(), dict(files=None), dict(draft=False),
                     dict(event="workflow_dispatch", only="gallery-type")):
            with self.subTest(case=case):
                states, rows, _ = self.scope(**case)
                self.assertEqual(tour_scope.matrix_problems(states, rows, self.ROWS), [])

    def test_a_bad_matrix_stops_the_scope_job(self):
        problems = tour_scope.matrix_problems
        self.assertEqual(problems([], [], self.ROWS), ["the matrix has no rows, so no tour would run"])
        self.assertEqual(problems(["gallery-type"], [], self.ROWS), ["the matrix has no rows, so no tour would run"])
        self.assertEqual(problems([], [*self.ROWS, {**self.LIGHT, "config": "huge-light"}], self.ROWS),
                         ["the matrix names configuration(s) TourMatrix.json lacks: huge-light"])
        self.assertEqual(problems([], self.ROWS[:2], self.ROWS),
                         ["a full tour must run all 3 rows of TourMatrix.json, not 2"])
        for rows in ([self.LIGHT], [self.LIGHT, self.ROWS[1]], [self.AX3, self.LIGHT]):
            with self.subTest(rows=rows):
                self.assertEqual(problems(["gallery-type"], rows, self.ROWS),
                                 ["a part tour must run one unsharded row for each of large-light, small-ax3"])

    def test_main_fails_rather_than_print_a_bad_matrix(self):
        env = {"EVENT": "pull_request", "BRANCH": "decide", "DRAFT": "false", "ONLY": ""}
        for picked in (([], [], "x"), ([], [{"config": "huge-light"}], "x"), ([], self.ROWS[:1], "x")):
            with self.subTest(picked=picked), mock.patch.dict("os.environ", env), \
                    mock.patch.object(tour_scope, "scope", return_value=picked), \
                    mock.patch("sys.stdout", new=io.StringIO()) as out, mock.patch("sys.stderr"):
                self.assertEqual(tour_scope.main(), 1)
                self.assertEqual(out.getvalue(), "", "no output reaches the tour job")

    def test_area_prefixes_cover_the_area_branches_of_the_spec(self):
        self.assertEqual(sorted(tour_scope.TOUR_AREAS), ["decide", "meals", "nearby", "settings", "shell"])
        self.assertEqual(tour_scope.TOUR_AREAS["decide"], ("decide-", "reveal-"))


class ScopeWiring(unittest.TestCase):
    """screenshots.yml runs what tour_scope.py picks, starts a full run when
    a pull request is marked ready, and gates on check_full_tour.py."""

    TEXT = (SCRIPTS.parent / ".github" / "workflows" / "screenshots.yml").read_text(encoding="utf-8")

    def job(self, name):
        return re.split(r"\n\n  (?=\S)", self.TEXT.split(f"\n  {name}:\n", 1)[1], maxsplit=1)[0]

    def test_marking_a_pull_request_ready_starts_a_run(self):
        self.assertIn("types: [opened, synchronize, reopened, ready_for_review]", self.TEXT)

    def test_the_tour_takes_its_rows_and_states_from_the_scope_job(self):
        tour = self.job("tour")
        self.assertIn("needs: [target, scope, build]", tour)
        self.assertIn("matrix: ${{ fromJSON(needs.scope.outputs.matrix) }}", tour)
        self.assertIn("ONLY: ${{ needs.scope.outputs.only }}", tour)
        self.assertNotIn("inputs.only", tour)
        self.assertNotIn("config:", tour, "the rows live in UITests/TourMatrix.json")
        self.assertIn("python3 -I -B scripts/screenshots/tour_scope.py", self.job("scope"))

    def test_the_contact_sheet_judges_the_rows_the_tour_ran(self):
        sheet = self.job("contact-sheet")
        self.assertIn("needs: [scope, tour]", sheet)
        self.assertIn("TOUR_PLAN: ${{ needs.scope.outputs.matrix }}", sheet)
        self.assertIn('contact_sheet.py build/shots build/contact "$TOUR_PLAN"', sheet)

    def test_tour_complete_runs_off_drafts_whatever_the_tour_did(self):
        # A skipped tour-complete is not a pass, so on a ready pull request
        # it runs unless the whole run is cancelled (a newer push replaced
        # it), and the script fails a tour that did not succeed.
        gate = self.job("tour-complete")
        self.assertIn("needs: [scope, tour]\n", gate)
        self.assertIn("if: ${{ !cancelled() && github.event.pull_request.draft != true }}", gate)
        self.assertNotIn("always()", gate)
        self.assertIn("EVENT: ${{ github.event_name }}", gate)
        self.assertIn("TOUR_RESULT: ${{ needs.tour.result }}", gate)
        self.assertIn('scripts/screenshots/check_full_tour.py build/shots \\\n'
                      '            --event "$EVENT" --tour-result "$TOUR_RESULT" \\\n'
                      '            --vouched "$VOUCHED" --pull-request "$PR_NUMBER"', gate)
        self.assertIn("VOUCHED: ${{ needs.scope.outputs.vouched }}", gate)
        self.assertIn("PR_NUMBER: ${{ github.event.pull_request.number }}", gate)
        self.assertIn("set -euo pipefail", gate)


class BuildOnce(unittest.TestCase):
    """screenshots.yml builds the app in one job, and every tour job runs
    those products (docs/app-spec.md, 7.1)."""

    PRODUCTS = "build-products"

    @classmethod
    def setUpClass(cls):
        path = SCRIPTS.parent / ".github" / "workflows" / "screenshots.yml"
        cls.jobs = ci_workflow.load(path.read_text(encoding="utf-8"), path.name)["jobs"]

    def steps(self, job, action):
        return [s for s in self.jobs[job]["steps"] if s.get("uses", "").startswith(f"actions/{action}@")]

    def at(self, job, text):
        """The place of the one step of `job` whose command holds `text`."""
        found = [i for i, s in enumerate(self.jobs[job]["steps"]) if text in s.get("run", "")]
        self.assertEqual(len(found), 1, f"{job}: {text}")
        return found[0]

    def test_only_the_build_job_builds_and_every_tour_job_waits_for_it(self):
        builders = [name for name, job in self.jobs.items()
                    if any(re.search(r"build-for-testing|xcodegen|xcodebuild +build", s.get("run", ""))
                           for s in job.get("steps", []))]
        self.assertEqual(builders, ["build"])
        self.assertIn("build", self.jobs["tour"]["needs"])
        self.assertIn("scope", self.jobs["build"]["needs"], "a manual run with an unknown state must stop before the build")
        # Without an `if:`, a failed or cancelled build skips the tour, and
        # tour-complete fails on 'skipped' (FullTour).
        self.assertNotIn("if", self.jobs["tour"])
        self.assertNotIn("strategy", self.jobs["build"])

    def test_the_build_is_for_every_iphone_and_boots_none(self):
        # A build for one simulator can leave out the other iPhone's
        # resources (ENABLE_ONLY_ACTIVE_RESOURCES).
        runs = "\n".join(s.get("run", "") for s in self.jobs["build"]["steps"])
        self.assertIn('-destination "generic/platform=iOS Simulator"', runs)
        self.assertIn("ARCHS=arm64 ONLY_ACTIVE_ARCH=NO", runs)
        self.assertNotRegex(runs, r"simctl|pick_simulator|udid|,id=|,name=")

    def test_the_products_travel_as_a_tar_outside_the_tour_output(self):
        # upload-artifact drops file modes and symlinks; a tar keeps them.
        build = self.jobs["build"]["steps"]
        pack = self.at("build", "tar -cf build/build-products.tar")
        upload = [s for s in self.steps("build", "upload-artifact") if s["with"]["name"] == self.PRODUCTS]
        self.assertEqual(len(upload), 1)
        self.assertEqual(upload[0]["with"]["path"], "build/build-products.tar")
        self.assertEqual(upload[0]["with"]["if-no-files-found"], "error")
        self.assertNotIn("continue-on-error", upload[0])
        self.assertLess(self.at("build", "build-for-testing"), pack)
        self.assertLess(pack, build.index(upload[0]))
        for job in ("contact-sheet", "tour-complete"):
            for step in self.steps(job, "download-artifact"):
                for name in (s["with"]["name"] for s in self.steps("build", "upload-artifact")):
                    self.assertFalse(fnmatch.fnmatchcase(name, step["with"]["pattern"]), (job, name))

    def test_a_rerun_of_the_build_replaces_its_artifacts(self):
        # upload-artifact refuses a name the run already holds.
        for step in self.steps("build", "upload-artifact"):
            self.assertEqual(step["with"].get("overwrite"), "true", step["name"])

    def test_each_tour_job_unpacks_the_products_before_the_boot(self):
        tour = self.jobs["tour"]["steps"]
        download = self.steps("tour", "download-artifact")
        self.assertEqual([s["with"]["name"] for s in download], [self.PRODUCTS])
        unpack = self.at("tour", f"tar -xf {download[0]['with']['path']}/build-products.tar")
        self.assertLess(tour.index(download[0]), unpack)
        self.assertLess(unpack, self.at("tour", "simctl bootstatus"))
        self.assertEqual(tour[unpack]["id"], "unpack")
        output = [s for s in self.steps("tour", "upload-artifact") if s["with"]["path"] == "build/tour"]
        self.assertEqual([s["if"] for s in output], ["${{ always() && steps.unpack.outcome == 'success' }}"])


class EarlierTour(unittest.TestCase):
    """screenshots.yml skips a tour that already passed on the same inputs,
    and records a full tour that passed (scripts/ci/tour_record.py, whose
    rules scripts/ci/test_tour_record.py tests)."""

    @classmethod
    def setUpClass(cls):
        path = SCRIPTS.parent / ".github" / "workflows" / "screenshots.yml"
        cls.jobs = ci_workflow.load(path.read_text(encoding="utf-8"), path.name)["jobs"]

    def step(self, job, name):
        return next(s for s in self.jobs[job]["steps"] if s["name"] == name)

    def test_the_base_commits_scripts_decide_on_a_pull_request_only(self):
        scope = self.jobs["scope"]
        look = self.step("scope", "Look for an earlier tour")
        self.assertEqual(look["if"], "${{ github.event_name == 'pull_request' }}")
        self.assertEqual(look["continue-on-error"], "true")
        self.assertLess(int(look["timeout-minutes"]), int(scope["timeout-minutes"]), "a slow look must not end the job")
        self.assertEqual(look["run"].splitlines(), [
            'git show "HEAD^1:scripts/ci/engine_only.py" > "$RUNNER_TEMP/engine_only.py"',
            'git show "HEAD^1:scripts/ci/tour_record.py" > "$RUNNER_TEMP/tour_record.py"',
            'python3 -I -B "$RUNNER_TEMP/tour_record.py" decide'])
        self.assertEqual(self.step("scope", "Checkout")["with"]["fetch-depth"], "0")
        self.assertEqual(scope["outputs"]["vouched"], f"${{{{ steps.{look['id']}.outputs.vouched }}}}")
        self.assertEqual(scope["permissions"], {"contents": "read", "pull-requests": "read", "actions": "read"})

    def test_an_earlier_tour_skips_the_build_and_with_it_the_legs(self):
        # No status function: a failed scope job still skips the build, and a
        # skipped build skips the legs, which have no `if:` (BuildOnce).
        self.assertEqual(self.jobs["build"]["if"], "${{ needs.scope.outputs.vouched == '' }}")
        self.assertIn("needs.tour.result != 'skipped'", self.jobs["contact-sheet"]["if"])

    def test_only_a_full_tour_of_a_ready_pull_request_is_recorded(self):
        vouch = self.jobs["vouch"]
        self.assertEqual(vouch["needs"], ["scope", "tour-complete"])
        self.assertEqual(set(vouch["if"].removeprefix("${{ ").removesuffix(" }}").split(" && ")), {
            "github.event_name == 'pull_request'", "github.event.pull_request.draft == false",
            "needs.scope.outputs.vouched == ''", "needs.tour-complete.result == 'success'"})
        self.assertEqual(vouch["continue-on-error"], "true")
        self.assertNotIn("permissions", vouch)
        self.assertEqual(self.step("vouch", "Record")["run"], "python3 -I -B scripts/ci/tour_record.py vouch")

    def test_the_record_lives_as_long_as_it_counts_and_is_no_tour_output(self):
        upload = self.step("vouch", "Upload the record")["with"]
        self.assertEqual(upload["retention-days"], str(tour_record.eo.MAX_AGE.days))
        self.assertEqual((upload["overwrite"], upload["if-no-files-found"]), ("true", "error"))
        for job in ("contact-sheet", "tour-complete"):
            pattern = self.step(job, "Download tour output")["with"]["pattern"]
            self.assertFalse(fnmatch.fnmatchcase(tour_record.RECORD_PREFIX + "0", pattern), job)


class MacQueue(unittest.TestCase):
    """macOS jobs take turns before they ask for a runner, since GitHub cancels
    one that waits 15 to 50 minutes (.github/macos.env, MACOS_PARALLEL)."""

    GITHUB = SCRIPTS.parent / ".github"

    @classmethod
    def setUpClass(cls):
        cls.workflows = {path.name: ci_workflow.load(path.read_text(encoding="utf-8"), path.name)
                         for path in sorted((cls.GITHUB / "workflows").glob("*.y*ml"))}

    def mac_jobs(self):
        """{(file, job): job} for every job in a workflow that is not on Linux."""
        return {(file, name): job
                for file, workflow in self.workflows.items()
                for name, job in workflow["jobs"].items()
                if "uses" not in job and not job["runs-on"].startswith("ubuntu")}

    def test_every_macos_job_waits_in_the_one_group_and_replaces_none(self):
        jobs = self.mac_jobs()
        self.assertLessEqual({("ci.yml", "macos"), ("screenshots.yml", "build"), ("screenshots.yml", "tour"),
                              ("store-shots.yml", "shots"), ("testflight.yml", "beta")}, set(jobs))
        for where, job in jobs.items():
            with self.subTest(where):
                self.assertEqual(job.get("concurrency"), {"group": "macos-runner", "queue": "max"})

    def test_no_workflow_takes_the_group_for_its_whole_run(self):
        # A run that held the group would block its own macOS job.
        for file, workflow in self.workflows.items():
            whole = workflow.get("concurrency") or {}
            self.assertNotEqual(whole.get("group"), "macos-runner", file)

    def test_the_tour_takes_its_limit_from_macos_env(self):
        strategy = self.mac_jobs()["screenshots.yml", "tour"]["strategy"]
        self.assertEqual(strategy.get("max-parallel"), "${{ fromJSON(needs.target.outputs.parallel) }}")
        self.assertEqual(strategy.get("fail-fast"), "false", "one failed tour job must not cancel the waiting ones")
        target = self.workflows["macos-target.yml"]
        self.assertEqual(target["on"]["workflow_call"]["outputs"]["parallel"]["value"],
                         "${{ jobs.read.outputs.parallel }}")
        self.assertEqual(target["jobs"]["read"]["outputs"]["parallel"], "${{ steps.read.outputs.MACOS_PARALLEL }}")

    def test_the_number_is_what_the_one_group_allows(self):
        number = ci_workflow.env_file(self.GITHUB / "macos.env").get("MACOS_PARALLEL")
        self.assertEqual(number, "1", "the group macos-runner runs one job; to raise MACOS_PARALLEL, follow the "
                                      "rule beside it in .github/macos.env and change the groups and this test")

    def watchers(self):
        """{file: (job, workflow)} for each job that calls runner-wait.yml."""
        return {file: (job, workflow) for file, workflow in self.workflows.items()
                for job in workflow["jobs"].values() if job.get("uses") == "./.github/workflows/runner-wait.yml"}

    @staticmethod
    def needs(job):
        value = job.get("needs") or []
        return [value] if isinstance(value, str) else value

    def test_every_workflow_the_retry_covers_has_one_watcher_that_starts_with_its_first_mac_job(self):
        self.assertEqual(set(self.watchers()), set(retry_macos.WORKFLOWS))
        for file, (job, workflow) in self.watchers().items():
            first = workflow["jobs"][retry_macos.WORKFLOWS[file]["mac"][0]]
            with self.subTest(file):
                self.assertEqual((self.needs(job), job["if"]), (self.needs(first), first["if"]))
                self.assertIs(workflow["jobs"]["runner-wait"], job)

    def test_the_watchers_rerun_limit_is_argued_for_the_full_tour_of_today(self):
        text = (self.GITHUB / "macos.env").read_text(encoding="utf-8")
        note = " ".join(line.lstrip("# ") for line in text.splitlines())
        jobs, lost, asked = map(int, re.search(
            r"each of a full tour's (\d+) macOS jobs is lost at the rate above \((\d+) in (\d+)\)", note).groups())
        rows = strict_json.read(SCRIPTS.parent / "UITests/TourMatrix.json")["include"]
        others = [name for file, name in self.mac_jobs() if file == "screenshots.yml" and name != "tour"]
        self.assertEqual(jobs, len(rows) + len(others))

        def finishes(reruns):
            """The chance that `jobs` jobs all pass before more than `reruns` are lost, one at a time."""
            rate = lost / asked
            return sum(math.comb(jobs - 1 + n, n) * (1 - rate) ** jobs * rate ** n for n in range(reruns + 1))
        said = re.search(r"within (\d+) reruns (\d+)% of the time, within (\d+) (\d+)%", note)
        limit, share, fewer, less = map(int, said.groups())
        self.assertEqual(str(limit), ci_workflow.env_file(self.GITHUB / "macos.env")["MACOS_RUNNER_WAIT_RERUNS"])
        self.assertEqual((share, less), (round(100 * finishes(limit)), round(100 * finishes(fewer))))

    def test_the_retry_knows_the_watcher_by_the_name_github_shows(self):
        """The API gives a job's `name:`, or its key if it has none."""
        called = self.workflows["runner-wait.yml"]["jobs"]["watch"].get("name", "watch")
        for file, (job, _) in self.watchers().items():
            self.assertEqual(f"{job.get('name', 'runner-wait')} / {called}", retry_macos.WATCHER, file)

    def test_no_job_needs_the_watcher(self):
        for file, (_, workflow) in self.watchers().items():
            for name, job in workflow["jobs"].items():
                self.assertNotIn("runner-wait", self.needs(job), f"{file}: {name}")

    def test_the_watcher_takes_no_turn_cannot_fail_the_run_and_ends_by_itself(self):
        workflow = self.workflows["runner-wait.yml"]
        self.assertEqual(list(workflow["on"]), ["workflow_call"])
        self.assertEqual(list(workflow["jobs"]), ["watch"])
        job = workflow["jobs"]["watch"]
        self.assertEqual(job["runs-on"], "ubuntu-latest")
        self.assertEqual(job["continue-on-error"], "true")
        for each in (workflow, job, *(caller for caller, _ in self.watchers().values())):
            self.assertNotIn("concurrency", each)
        self.assertLess(runner_wait.WATCH.total_seconds() / 60 + 5, int(job["timeout-minutes"]))
        self.assertLess(int(job["timeout-minutes"]), 360, "GitHub ends a job after 6 hours")

    def test_the_watcher_may_write_only_when_the_switch_is_on(self):
        act = ci_workflow.env_file(self.GITHUB / "macos.env")["MACOS_RUNNER_WAIT_ACT"]
        self.assertIn(act, ("0", "1"))
        allowed = {"actions": "write" if act == "1" else "read", "contents": "read"}
        self.assertEqual(self.workflows["runner-wait.yml"]["permissions"], allowed)
        self.assertNotIn("permissions", self.workflows["runner-wait.yml"]["jobs"]["watch"])
        for file, (job, _) in self.watchers().items():
            self.assertEqual(job["permissions"], allowed, file)

    def test_the_marker_goes_up_before_the_cancel_and_both_need_one(self):
        steps = {step["name"]: step for step in self.workflows["runner-wait.yml"]["jobs"]["watch"]["steps"]}
        self.assertEqual(list(steps), ["Checkout", "Watch the Mac jobs", "Upload the marker", "Cancel the run"])
        for name in ("Upload the marker", "Cancel the run"):
            self.assertEqual(steps[name]["if"], "${{ steps.watch.outputs.marker != '' }}")
        self.assertEqual(steps["Upload the marker"]["with"]["name"], steps["Cancel the run"]["env"]["MARKER"])
        for path in steps["Checkout"]["with"]["sparse-checkout"].split():
            self.assertTrue((SCRIPTS.parent / path).is_file(), path)


class FullTour(unittest.TestCase):
    """check_full_tour.py: every state in every configuration, no estimated
    weight and no pending state."""

    NAMES = {"gallery-index", "decide-home"}

    def shots(self, root, configs=("large-light", "small-ax3"), skip=()):
        for config in configs:
            folder = root / config
            folder.mkdir()
            for name in self.NAMES:
                for suffix in ("-01.png", "-02.png", ".audit.txt"):
                    if (config, name + suffix) not in skip:
                        (folder / f"{name}{suffix}").write_text("x", encoding="utf-8")
        return root

    def test_a_full_tour_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            shots = self.shots(Path(tmp))
            self.assertEqual(check_full_tour.coverage_problems(shots, ["large-light", "small-ax3"], self.NAMES), [])

    def test_a_missing_configuration_screen_or_audit_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            shots = self.shots(Path(tmp), configs=("large-light",),
                               skip={("large-light", "decide-home-01.png"), ("large-light", "gallery-index.audit.txt")})
            self.assertEqual(check_full_tour.coverage_problems(shots, ["large-light", "small-ax3"], self.NAMES), [
                "large-light: no screens or no audit log for 2 state(s): decide-home, gallery-index",
                "small-ax3: no tour output"])

    def test_estimates_and_pending_states_fail(self):
        self.assertEqual(check_full_tour.ledger_problems({"configs": {}, "estimates": {}}, []), [])
        weights = {"configs": {"small-ax3": {"runs": {"a": "estimate", "b": "estimate", "c": 1}},
                               "large-light": {"runs": {"a": "estimate"}}},
                   "estimates": {"owner": "app shell", "removal": "r"}}
        self.assertEqual(check_full_tour.ledger_problems(weights, []), [
            "TourWeights.json still has estimated weights (large-light (1), small-ax3 (2)); copy them from "
            "this run's TourWeights.proposed.json (contact-sheets artifact) for each configuration that "
            f"{tour_plan.MAY_STAMP}"])
        pending = [{"name": "nearby-loading", "area": "nearby", "gap": "G6"}]
        self.assertEqual(check_full_tour.ledger_problems({"estimates": {}}, pending), [
            "TourPending.json lists 1 state(s) not yet on the tour: nearby-loading (G6)"])

    def test_main_reads_the_registry_matrix_weights_and_pending_list(self):
        with tempfile.TemporaryDirectory() as tmp:
            shots = Path(tmp) / "shots"
            shots.mkdir()
            self.shots(shots)
            weights = Path(tmp) / "TourWeights.json"
            weights.write_text('{"configs": {}, "estimates": {}}', encoding="utf-8")
            patches = (mock.patch.object(check_full_tour, "tour_state_names", return_value=self.NAMES),
                       mock.patch.object(check_full_tour, "tour_configs",
                                         return_value={"large-light": False, "small-ax3": True}),
                       mock.patch.object(check_full_tour, "tour_pending", return_value=[]),
                       mock.patch.object(check_full_tour, "TOUR_WEIGHTS", weights),
                       mock.patch("sys.stdout"), mock.patch("sys.stderr"))
            pull = [str(shots), "--event", "pull_request", "--tour-result", "success"]
            manual = [str(shots), "--event", "workflow_dispatch", "--tour-result", "success"]
            for patch in patches:
                patch.start()
            try:
                self.assertEqual(check_full_tour.main(pull), 0)
                self.assertEqual(check_full_tour.main(manual), 0)
                good = weights.read_text(encoding="utf-8")
                weights.write_text('{"configs": {"small-ax3": {"runs": {"decide-home": "estimate"}}}, "estimates": {}}',
                                   encoding="utf-8")
                self.assertEqual(check_full_tour.main(pull), 1, "an estimated weight fails the gate")
                weights.write_text(good, encoding="utf-8")
                (shots / "small-ax3" / "decide-home.audit.txt").unlink()
                self.assertEqual(check_full_tour.main(pull), 1)
                self.assertEqual(check_full_tour.main(manual), 0, "a manual run reports and is not gated")
            finally:
                mock.patch.stopall()

    def test_a_ready_pull_request_fails_unless_the_tour_succeeded(self):
        self.assertEqual(check_full_tour.tour_result_problems("success"), [])
        for result in ("skipped", "failure", "cancelled"):
            with self.subTest(result=result):
                self.assertEqual(check_full_tour.tour_result_problems(result), [
                    f"the tour jobs ended '{result}'; a skipped, failed or cancelled tour is not a full tour"])

    def test_a_skipped_tour_fails_a_pull_request_and_only_reports_on_a_manual_run(self):
        # The tour was skipped, so nothing was downloaded.
        with tempfile.TemporaryDirectory() as tmp:
            weights = Path(tmp) / "TourWeights.json"
            weights.write_text('{"configs": {}, "estimates": {}}', encoding="utf-8")
            missing = str(Path(tmp) / "shots")
            err = io.StringIO()
            with mock.patch.object(check_full_tour, "tour_state_names", return_value=self.NAMES), \
                    mock.patch.object(check_full_tour, "tour_configs", return_value={"large-light": False}), \
                    mock.patch.object(check_full_tour, "tour_pending", return_value=[]), \
                    mock.patch.object(check_full_tour, "TOUR_WEIGHTS", weights), \
                    mock.patch("sys.stdout"), mock.patch("sys.stderr", err):
                self.assertEqual(check_full_tour.main([missing, "--event", "pull_request", "--tour-result", "skipped"]),
                                 1)
                self.assertIn("::error::the tour jobs ended 'skipped'", err.getvalue())
                err.seek(0)
                err.truncate()
                self.assertEqual(check_full_tour.main(
                    [missing, "--event", "workflow_dispatch", "--tour-result", "skipped"]), 0)
                self.assertIn("::notice::the tour jobs ended 'skipped'", err.getvalue())
                self.assertNotIn("::error::", err.getvalue())

    def gate(self, vouched="", number="7", event="pull_request", result="skipped", pending=()):
        """(exit code, summary) of a run with no tour output."""
        with tempfile.TemporaryDirectory() as tmp:
            weights = Path(tmp) / "TourWeights.json"
            weights.write_text('{"configs": {}, "estimates": {}}', encoding="utf-8")
            with mock.patch.object(check_full_tour, "tour_pending", return_value=list(pending)), \
                    mock.patch.object(check_full_tour, "TOUR_WEIGHTS", weights), \
                    mock.patch("sys.stdout", new=io.StringIO()) as out, mock.patch("sys.stderr"):
                code = check_full_tour.main([str(Path(tmp) / "shots"), "--event", event, "--tour-result", result,
                                             "--vouched", vouched, "--pull-request", number])
        return code, out.getvalue()

    def earlier(self, age=datetime.timedelta(hours=1)):
        """The run `scope` hands on, its oldest job ended `age` ago."""
        ended = datetime.datetime.now(datetime.timezone.utc) - age
        return {"run": 12, "url": "https://github.com/o/r/actions/runs/12", "head": "c" * 40, "pull_request": 7,
                "ended": ended.strftime("%Y-%m-%dT%H:%M:%SZ")}

    def test_an_earlier_tour_past_its_age_does_not_pass(self):
        limit, minute = check_full_tour.MAX_AGE, datetime.timedelta(minutes=1)
        self.assertIs(limit, sys.modules["engine_only"].MAX_AGE)
        self.assertEqual(self.gate(json.dumps(self.earlier(limit - minute)))[0], 0)
        self.assertEqual(self.gate(json.dumps(self.earlier(limit + minute))), (1, ""))
        now = datetime.datetime(2026, 12, 12, 12, tzinfo=datetime.timezone.utc)
        run = {**self.earlier(), "ended": "2026-12-05T12:00:00Z"}
        self.assertEqual(check_full_tour.age_problems(run, now), [])
        run["ended"] = "2026-12-05T11:59:59Z"
        self.assertEqual(check_full_tour.age_problems(run, now), [
            "the oldest job of the full tour in run 12 ended 2026-12-05T11:59:59Z, over 7 days ago, so that tour no "
            "longer stands for this one; rerun all jobs"])
        with self.assertRaises(KeyError):
            self.gate(json.dumps({name: value for name, value in run.items() if name != "ended"}))

    def test_a_skipped_tour_passes_only_by_an_earlier_run(self):
        run = self.earlier()
        code, summary = self.gate(json.dumps(run))
        self.assertEqual(code, 0)
        for text in ("[run 12](https://github.com/o/r/actions/runs/12)", "c" * 40, "pull request #7",
                     "item 5) carries over too"):
            self.assertIn(text, summary)
        code, summary = self.gate(json.dumps(run), number="8")
        self.assertEqual(code, 0)
        self.assertIn("item 5) does NOT carry over", summary)
        self.assertIn("Open that run's contact sheets and inspect them.", summary)
        self.assertEqual(self.gate()[0], 1)
        for result in ("failure", "cancelled", "success"):
            with self.subTest(result=result):
                self.assertEqual(self.gate(json.dumps(run), result=result)[0], 1)
        self.assertEqual(self.gate(json.dumps(run), pending=[{"name": "a", "area": "nearby", "gap": "G6"}])[0], 1)
        self.assertIn("Not gated", self.gate(json.dumps(run), event="workflow_dispatch")[1])

    def test_pending_states_fail_a_ready_pull_request(self):
        with tempfile.TemporaryDirectory() as tmp:
            shots = Path(tmp) / "shots"
            shots.mkdir()
            self.shots(shots)
            weights = Path(tmp) / "TourWeights.json"
            weights.write_text('{"configs": {}, "estimates": {}}', encoding="utf-8")
            pending = [{"name": "nearby-loading", "area": "nearby", "gap": "G6"}]
            with mock.patch.object(check_full_tour, "tour_state_names", return_value=self.NAMES), \
                    mock.patch.object(check_full_tour, "tour_configs",
                                      return_value={"large-light": False, "small-ax3": True}), \
                    mock.patch.object(check_full_tour, "tour_pending", return_value=pending), \
                    mock.patch.object(check_full_tour, "TOUR_WEIGHTS", weights), \
                    mock.patch("sys.stdout"), mock.patch("sys.stderr"):
                self.assertEqual(check_full_tour.main([str(shots), "--event", "pull_request",
                                                       "--tour-result", "success"]), 1)


if __name__ == "__main__":
    unittest.main()
