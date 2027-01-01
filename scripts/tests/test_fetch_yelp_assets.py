"""Tests for scripts/fetch_yelp_assets.py. No network: the zips are built here."""

import hashlib
import http.client
import io
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
import urllib.error
import zipfile
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import fetch_yelp_assets as fetch  # noqa: E402
import strict_json  # noqa: E402

REPO = fetch.ROOT  # Fetch patches fetch.ROOT


def fake_zip(members):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, data in members.items():
            archive.writestr(name, data)
    return buffer.getvalue()


def star_zip(**extra):
    members = {fetch.star_member(step, scale): f"{step}@{scale}".encode()
               for step in fetch.STAR_STEPS for scale in fetch.STAR_SCALES}
    return fake_zip({**members, **extra})


def logo_zip(**extra):
    return fake_zip({fetch.LOGO_LIGHT: b"<svg>light</svg>", fetch.LOGO_DARK: b"<svg>dark</svg>", **extra})


class Fetch(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.zips = {fetch.STARS_URL: star_zip(), fetch.LOGOS_URL: logo_zip()}
        self.calls = []
        for name, value in (("CACHE", self.tmp / "cache"), ("CATALOG", self.tmp / "Resources" / "Yelp.xcassets"),
                            ("STARS_SHA256", self.pin(fetch.STARS_URL)), ("LOGOS_SHA256", self.pin(fetch.LOGOS_URL)),
                            ("ROOT", self.tmp)):
            patcher = mock.patch.object(fetch, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        patcher = mock.patch.object(fetch, "download", self.download)
        patcher.start()
        self.addCleanup(patcher.stop)

    def pin(self, url):
        return hashlib.sha256(self.zips[url]).hexdigest()

    def download(self, url):
        self.calls.append(url)
        data = self.zips[url]
        if isinstance(data, Exception):
            raise data
        return data

    def run_main(self, args=()):
        err, self.out = io.StringIO(), io.StringIO()
        with mock.patch("sys.stderr", err), mock.patch("sys.stdout", self.out):
            status = fetch.main(list(args))
        return status, err.getvalue()

    def written(self):
        return sorted(str(p.relative_to(fetch.CATALOG)).replace("\\", "/")
                      for p in fetch.CATALOG.rglob("*") if p.is_file())

    def test_writes_every_star_step_and_the_logo_and_nothing_else(self):
        self.assertEqual(self.run_main(), (0, ""))
        # compile-risk.md looks for this line in CI's "Generate Xcode project" step.
        self.assertEqual(self.out.getvalue(), "Yelp assets: 12 image sets in Resources/Yelp.xcassets\n")
        expected = ["Contents.json", "yelp-logo.imageset/Contents.json", "yelp-logo.imageset/yelp-logo-dark.svg",
                    "yelp-logo.imageset/yelp-logo.svg"]
        for half_stars in range(11):
            name = f"yelp-stars-{half_stars}.imageset"
            expected += [f"{name}/Contents.json", f"{name}/yelp-stars-{half_stars}@2x.png",
                         f"{name}/yelp-stars-{half_stars}@3x.png"]
        self.assertEqual(self.written(), sorted(expected))
        # Index i is i / 2 stars: 3 is Yelp's 1.5 ("2_1_half"), 4 is 2.
        three = fetch.CATALOG / "yelp-stars-3.imageset"
        self.assertEqual((three / "yelp-stars-3@2x.png").read_bytes(), b"2_1_half@2x")
        self.assertEqual((fetch.CATALOG / "yelp-stars-4.imageset" / "yelp-stars-4@3x.png").read_bytes(), b"2@3x")
        logo = json.loads((fetch.CATALOG / "yelp-logo.imageset" / "Contents.json").read_text(encoding="utf-8"))
        dark = [i for i in logo["images"] if i.get("appearances")]
        self.assertEqual([i["filename"] for i in dark], ["yelp-logo-dark.svg"])
        self.assertTrue(logo["properties"]["preserves-vector-representation"])

    def test_the_star_table_names_each_half_step_once(self):
        self.assertEqual(len(set(fetch.STAR_STEPS)), len(fetch.STAR_STEPS))

    def test_the_star_images_are_drawn_at_their_own_height(self):
        tokens = strict_json.read(REPO / "design" / "tokens.json")
        self.assertEqual(fetch.STAR_SIZE, f"medium_{tokens['size']['providerArtHeight']}")

    def test_a_changed_zip_fails_and_names_the_url_and_the_terms(self):
        self.zips[fetch.LOGOS_URL] = logo_zip(extra=b"x")
        status, err = self.run_main()
        self.assertEqual(status, 1)
        for words in (fetch.LOGOS_URL, fetch.TERMS, "Yelp's zip changed", "pinned"):
            self.assertIn(words, err)
        self.assertFalse(fetch.CATALOG.exists())

    def test_no_network_fails_and_names_the_url_and_the_terms(self):
        self.zips[fetch.STARS_URL] = urllib.error.URLError("no route")
        status, err = self.run_main()
        self.assertEqual(status, 1)
        for words in (fetch.STARS_URL, fetch.TERMS, "could not download"):
            self.assertIn(words, err)

    def test_a_cut_off_download_fails_and_names_the_url(self):
        self.zips[fetch.LOGOS_URL] = http.client.IncompleteRead(b"part")
        status, err = self.run_main()
        self.assertEqual(status, 1)
        for words in (fetch.LOGOS_URL, fetch.TERMS, "could not download", "IncompleteRead"):
            self.assertIn(words, err)

    def test_a_failed_fetch_keeps_the_last_good_catalog(self):
        self.assertEqual(self.run_main()[0], 0)
        before = self.written()
        shutil.rmtree(fetch.CACHE)
        self.zips[fetch.STARS_URL] = urllib.error.URLError("no route")
        self.assertEqual(self.run_main()[0], 1)
        self.assertEqual(self.written(), before)

    def test_files_the_table_does_not_name_are_removed(self):
        self.run_main()
        (fetch.CATALOG / "old.imageset").mkdir()
        (fetch.CATALOG / "old.imageset" / "old.png").write_bytes(b"x")
        (fetch.CATALOG / "yelp-logo.imageset" / "stray.svg").write_bytes(b"x")
        expected = self.written()
        self.assertEqual(self.run_main()[0], 0)
        self.assertEqual(self.written(), [f for f in expected if "old" not in f and "stray" not in f])
        self.assertFalse((fetch.CATALOG / "old.imageset").exists())

    def test_a_cached_zip_is_not_downloaded_again(self):
        self.run_main()
        self.calls.clear()
        self.assertEqual(self.run_main()[0], 0)
        self.assertEqual(self.calls, [])

    def test_a_cached_zip_that_does_not_match_the_pin_is_downloaded_again(self):
        self.run_main()
        (fetch.CACHE / Path(fetch.STARS_URL).name).write_bytes(b"not the zip")
        self.calls.clear()
        self.assertEqual(self.run_main()[0], 0)
        self.assertEqual(self.calls, [fetch.STARS_URL])

    def test_a_missing_member_fails(self):
        self.zips[fetch.LOGOS_URL] = fake_zip({fetch.LOGO_LIGHT: b"<svg/>"})
        with mock.patch.object(fetch, "LOGOS_SHA256", self.pin(fetch.LOGOS_URL)):
            status, err = self.run_main()
        self.assertEqual(status, 1)
        self.assertIn(f"has no {fetch.LOGO_DARK}", err)

    def test_an_oversized_member_fails(self):
        self.zips[fetch.LOGOS_URL] = fake_zip({fetch.LOGO_LIGHT: b"<svg/>",
                                               fetch.LOGO_DARK: b"x" * (fetch.MAX_MEMBER_BYTES + 1)})
        with mock.patch.object(fetch, "LOGOS_SHA256", self.pin(fetch.LOGOS_URL)):
            status, err = self.run_main()
        self.assertEqual(status, 1)
        self.assertIn("over", err)

    def test_paths_inside_the_zip_never_choose_where_files_land(self):
        hostile = {"../escaped.png": b"x", "ReviewRibbon_v2/iOS/../../../escaped.svg": b"x", "/abs.png": b"x"}
        self.zips[fetch.STARS_URL] = fake_zip({**{fetch.star_member(s, c): b"p" for s in fetch.STAR_STEPS
                                                  for c in fetch.STAR_SCALES}, **hostile})
        with mock.patch.object(fetch, "STARS_SHA256", self.pin(fetch.STARS_URL)):
            self.assertEqual(self.run_main()[0], 0)
        self.assertEqual([p.name for p in self.tmp.rglob("*escaped*")], [])
        self.assertEqual([p.name for p in self.tmp.rglob("abs.png")], [])


    def test_cache_key_names_both_pins_and_downloads_nothing(self):
        self.assertEqual(self.run_main(["--cache-key"]), (0, ""))
        self.assertEqual(self.out.getvalue(), f"key=yelp-{fetch.STARS_SHA256}-{fetch.LOGOS_SHA256}\n")
        self.assertEqual(self.calls, [])

    def test_an_unknown_argument_fails_without_a_fetch(self):
        self.assertEqual(self.run_main(["--cache"])[0], 2)
        self.assertEqual(self.calls, [])


class Workflows(unittest.TestCase):
    """Every workflow that runs XcodeGen restores the zips, keyed on the
    pins, before it: a Yelp outage must not fail an unrelated build."""

    KEY_STEP = 'run: python3 -I -B scripts/fetch_yelp_assets.py --cache-key >> "$GITHUB_OUTPUT"'

    def test_each_xcodegen_workflow_caches_the_zips_first(self):
        workflows = [p for p in sorted((REPO / ".github" / "workflows").glob("*.yml"))
                     if "xcodegen generate" in p.read_text(encoding="utf-8")]
        self.assertEqual({p.name for p in workflows}, {"ci.yml", "screenshots.yml", "store-shots.yml", "testflight.yml"})
        for path in workflows:
            text = path.read_text(encoding="utf-8")
            with self.subTest(workflow=path.name):
                generate = text.index("run: xcodegen generate")
                key = text.find(self.KEY_STEP)
                cache = text.find("uses: actions/cache@")
                self.assertTrue(0 <= key < cache < generate, "cache key, then cache, then xcodegen")
                step = text[cache:generate]
                self.assertRegex(step, r"actions/cache@[0-9a-f]{40} ")
                self.assertIn(f"path: {fetch.CACHE.name}\n", step)
                self.assertIn("key: ${{ steps.yelp.outputs.key }}", step)
                self.assertIn("id: yelp\n", text[text.rfind("- name:", 0, key):key])

class GitIgnores(unittest.TestCase):
    """The downloads stay out of the public repo."""

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=fetch.ROOT, capture_output=True, text=True)

    def test_the_cache_and_the_catalog_are_ignored_and_untracked(self):
        if shutil.which("git") is None or self.git("rev-parse").returncode != 0:
            self.skipTest("not a git checkout")
        for folder in (fetch.CACHE, fetch.CATALOG):
            relative = folder.relative_to(fetch.ROOT).as_posix()
            with self.subTest(folder=relative):
                self.assertEqual(self.git("check-ignore", "-q", f"{relative}/x.png").returncode, 0)
                self.assertEqual(self.git("ls-files", relative).stdout, "")


if __name__ == "__main__":
    unittest.main()
