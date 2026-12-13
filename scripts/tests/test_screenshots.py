"""Tests for scripts/screenshots/. Run: python -m unittest discover -s scripts/tests"""

import sys
import json
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "screenshots"))

import contact_sheet  # noqa: E402
import pick_simulator  # noqa: E402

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
                    "screen\ttype\tseconds\tresult\n"
                    f"{state}-01\tcontrast\t2.5\tran\n{state}-02\tcontrast\t{1.0 if config == 'large-light' else 4.0}\t"
                    f"{'did not run' if state == 'gallery-chips' else 'ran'}\n{state}-01\ttrait\t0.5\tran\n",
                    encoding="utf-8")
            (folder / "baseline.json").write_text(json.dumps({"findings": [
                {"state": "gallery-chips", "type": "contrast", "element": "staticText", "identifier": "",
                 "label": "one", "configs": [config], "reason": ""},
                {"state": "gallery-index", "type": "textClipped", "element": "staticText", "identifier": "x",
                 "label": config, "configs": [config], "reason": ""},
            ]}), encoding="utf-8")

    def test_configs_keep_the_fixed_order(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            table, _, _, calls = contact_sheet.scan(Path(tmp))
        self.assertEqual(list(table), ["large-light", "small-ax3"])
        self.assertEqual(calls["small-ax3"]["gallery-index"], [("contrast", 2.5, True), ("contrast", 4.0, True), ("trait", 0.5, True)])
        self.assertEqual(len(table["large-light"]["gallery-chips"]), 2)

    def test_clean_run_has_no_problems(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, problems = contact_sheet.summarize(*contact_sheet.scan(Path(tmp)))
        self.assertEqual(problems, [])
        self.assertIn("| gallery-chips | 2 screens, audit ok | 2 screens, audit ok |", summary)

    def test_audit_issues_are_problems(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp), audit_text="gallery-chips-01: Contrast failed\ngallery-chips-02: Hit region too small")
            _, problems = contact_sheet.summarize(*contact_sheet.scan(Path(tmp)))
        self.assertTrue(any("2 audit issue(s)" in p for p in problems), problems)

    def test_reported_findings_show_but_do_not_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp), reported_text="gallery-chips-01: [contrast] Contrast nearly passed")
            summary, problems = contact_sheet.summarize(*contact_sheet.scan(Path(tmp)))
        self.assertEqual(problems, [])
        self.assertIn("| gallery-chips | 2 screens, audit ok, 1 reported | 2 screens, audit ok, 1 reported |", summary)

    def test_call_table_shows_slowest_call_and_calls_that_did_not_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, _ = contact_sheet.summarize(*contact_sheet.scan(Path(tmp)))
        self.assertIn("| State | contrast | trait |", summary)
        self.assertIn("| gallery-chips | 4.0 s, 2 did not run | 0.5 s |", summary)
        self.assertIn("| gallery-index | 4.0 s | 0.5 s |", summary)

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
            summary, problems = contact_sheet.summarize(*contact_sheet.scan(Path(tmp)))
        self.assertEqual(problems, [])
        # Two states per configuration, one outside tag each.
        self.assertIn("| contrast | 2 | 2 |", summary)
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, _ = contact_sheet.summarize(*contact_sheet.scan(Path(tmp)))
        self.assertIn("### Measured outside the clear part", summary)
        self.assertIn("None in any configuration.", summary)

    def shard(self, root, files):
        """small-ax3 as shards: `files` maps a tag ("1-of-2") to the unused
        waivers that shard wrote, or None for no waiver file."""
        folder = root / "small-ax3"
        (folder / "baseline.json").unlink()
        for tag, unused in files.items():
            (folder / f"baseline.{tag}.json").write_text(json.dumps({"findings": [
                {"state": "gallery-chips", "type": "contrast", "element": "staticText", "identifier": "",
                 "label": tag, "configs": ["small-ax3"], "reason": ""}]}), encoding="utf-8")
            if unused is not None:
                (folder / f"unused-waivers.{tag}.txt").write_text("".join(f"{w}\n" for w in unused), encoding="utf-8")

    def test_complete_shards_have_no_problems_and_merge(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            self.shard(Path(tmp), {"1-of-2": ["a", "b"], "2-of-2": ["b", "c"]})
            problems = contact_sheet.shard_problems(Path(tmp))
            labels = {e["label"] for e in contact_sheet.proposed_baseline(Path(tmp), [])["findings"]
                      if e["configs"] == ["small-ax3"]}
        self.assertEqual(problems, ["AuditWaivers.json: the waiver for 'b' matched no textClipped finding in "
                                    "small-ax3; remove it or drop small-ax3 from it"])
        self.assertEqual(labels, {"1-of-2", "2-of-2"})

    def test_a_lost_shard_is_a_problem(self):
        cases = [({"1-of-3": [], "3-of-3": []}, "small-ax3: no baseline from shard(s) 2-of-3"),
                 ({"1-of-2": [], "2-of-3": []}, "small-ax3: shard baselines of different counts [2, 3]"),
                 ({}, "small-ax3: no baseline file, so the tour or one of its shards did not finish")]
        for files, problem in cases:
            with self.subTest(files=files), tempfile.TemporaryDirectory() as tmp:
                self.make_shots(Path(tmp))
                self.shard(Path(tmp), files)
                self.assertEqual(contact_sheet.shard_problems(Path(tmp)), [problem])
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            (Path(tmp) / "small-ax3" / "baseline.1-of-1.json").write_text('{"findings": []}', encoding="utf-8")
            self.assertEqual(contact_sheet.shard_problems(Path(tmp)), ["small-ax3: both baseline.json and shard baselines"])

    def test_waivers_are_judged_only_when_every_shard_ran_whole(self):
        # A part run (WSIE_TOUR_ONLY) writes no unused-waivers file.
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            self.shard(Path(tmp), {"1-of-2": ["a"], "2-of-2": None})
            self.assertEqual(contact_sheet.shard_problems(Path(tmp)), [])

    def test_shard_problems_reach_the_summary(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp))
            summary, problems = contact_sheet.summarize(*contact_sheet.scan(Path(tmp)), ["lost"])
        self.assertEqual(problems, ["lost"])
        self.assertIn("- lost", summary)

    def test_committed_baseline_is_read(self):
        self.assertTrue(contact_sheet.COMMITTED_BASELINE.is_file())

    def test_missing_state_is_a_problem(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.make_shots(Path(tmp), skip=("small-ax3", "gallery-index"))
            _, problems = contact_sheet.summarize(*contact_sheet.scan(Path(tmp)))
        self.assertIn("small-ax3: no screenshots for gallery-index", problems)
        self.assertIn("small-ax3: no audit log for gallery-index", problems)


if __name__ == "__main__":
    unittest.main()
