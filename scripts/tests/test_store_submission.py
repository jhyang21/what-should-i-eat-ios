"""The store texts and the app icon are ready before a submission, and the page
that says how to paste the texts names every one.

Run: python -m unittest discover -s scripts/tests   (needs Pillow)
"""

import json
import re
import sys
import tempfile
import unittest
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import check_store_submission as submission  # noqa: E402

app_name = submission.app_name
icon = submission.check_app_icon
LINKS = submission.check_store_links.LINKS
COPYRIGHT = submission.COPYRIGHT
DESCRIPTION = "fastlane/metadata/en-US/description.txt"
NAMES = {"storeName": "Supper Pick", "subtitle": "One dish tonight", "homeScreenLabel": "Supper", "retired": []}
FACT_ROWS = {fact: f"| {fact} | {allowed[0]} |\n" for fact, allowed in submission.FACTS.items()}


def project(version):
    return f'settings:\n  MARKETING_VERSION: "{version}"\n'


def setup_page(texts):
    rows = "".join(f"| `{path.removeprefix(submission.METADATA + '/')}` | A field |\n" for path in texts)
    return f"# Setup\n\n{rows}\n{''.join(FACT_ROWS.values())}"


class SubmissionTests(unittest.TestCase):
    ART = Image.linear_gradient("L").resize((icon.SIDE, icon.SIDE)).convert("RGB")

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.texts = {
            **{path: "A text.\n" for path in submission.TEXTS},
            **{path: "https://whatshouldieat.app/page\n" for path in LINKS},
            **{path: NAMES[key] + "\n" for key, path in app_name.LISTED.items()},
            COPYRIGHT: "2027 A Company\n",
        }
        self.good = {
            **self.texts,
            **{page: "# A page\n" for page in LINKS.values()},
            submission.SETUP_PAGE: setup_page(self.texts),
        }
        for path, text in self.good.items():
            self.write(path, text)
        self.write("project.yml", project("1.0.0"))
        self.release(None)
        self.write(app_name.SOURCE, json.dumps(NAMES))
        self.write(f"{icon.ICON_SET}/Contents.json", json.dumps({"images": [{"filename": "Icon.png"}]}))
        self.draw(self.ART)

    def write(self, path, text):
        (self.root / path).parent.mkdir(parents=True, exist_ok=True)
        (self.root / path).write_text(text, encoding="utf-8")

    def draw(self, image):
        image.save(self.root / icon.ICON_SET / "Icon.png")

    def release(self, version):
        self.write(submission.FIRST_RELEASE, json.dumps({"firstReleasedVersion": version}))

    def assert_one_problem(self, *parts):
        found = submission.check(self.root)
        self.assertEqual(len(found), 1, (parts, found))
        for part in parts:
            self.assertIn(part, found[0])

    def assert_only(self, path, part):
        """Every problem names the path, and one says the part."""
        found = submission.check(self.root)
        self.assertTrue(all(path in line for line in found), (path, found))
        self.assertTrue(any(part in line for line in found), (path, part, found))

    def test_ready_texts_pass(self):
        self.assertEqual(submission.check(self.root), [])

    def test_an_icon_the_store_would_refuse_fails(self):
        self.draw(Image.new("RGB", self.ART.size, (232, 106, 60)))
        self.assert_one_problem(icon.GAP)
        self.draw(self.ART.convert("RGBA"))
        self.assert_one_problem("alpha channel")

    def test_a_placeholder_in_any_capitals_fails(self):
        for path, text in self.good.items():
            for word in ["PLACEHOLDER-OWNER", "placeholder"]:
                bad = f"{word}: to fill in.\n"
                if path == submission.SETUP_PAGE:
                    bad = text.replace("| ready |", f"| {word} |", 1)
                self.write(path, bad)
                self.assert_only(path, "")
            self.write(path, text)

    def test_a_deleted_text_fails(self):
        for path, text in self.good.items():
            (self.root / path).unlink()
            self.assert_only(path, "missing")
            self.write(path, text)

    def test_a_text_of_only_a_byte_order_mark_fails(self):
        for path in [COPYRIGHT, DESCRIPTION]:
            self.write(path, "\ufeff\n")
            self.assert_one_problem(path, "empty")
            self.write(path, self.good[path])

    def test_a_text_deleted_with_its_row_fails(self):
        for path in submission.TEXTS:
            (self.root / path).unlink()
            self.write(submission.SETUP_PAGE, setup_page(other for other in self.texts if other != path))
            self.assert_only(path, "missing")
            self.assert_only(path, "no row")
            self.write(path, self.good[path])

    def test_a_setup_page_with_no_texts_fails(self):
        self.write(submission.SETUP_PAGE, setup_page([]))
        self.assertEqual(len(submission.check(self.root)), len(submission.TEXTS))

    def test_an_answer_that_is_not_allowed_fails_and_is_not_printed(self):
        for answer in ["", "TBD", "1 Main Street"]:
            page = setup_page(self.texts)
            for fact, row in FACT_ROWS.items():
                page = page.replace(row, f"| {fact} | {answer} |\n")
            self.write(submission.SETUP_PAGE, page)
            found = submission.check(self.root)
            self.assertEqual(len(found), len(FACT_ROWS), answer)
            for fact, line in zip(FACT_ROWS, found):
                self.assertIn(f"does not answer {fact!r}", line)
                self.assertNotIn("Main Street", line)

    def test_what_a_trader_needs_depends_on_the_seller(self):
        always = {submission.PHONE, submission.EMAIL, submission.DOCUMENTS}
        for seller, status, needs in [
            ("person", "trader", always | {submission.ADDRESS}),
            ("organization", "trader", always),
            ("person", "not a trader", set()),
            ("organization", "not a trader", set()),
        ]:
            page = setup_page(self.texts).replace("| person |", f"| {seller} |").replace("| trader |", f"| {status} |")
            for fact in always | {submission.ADDRESS}:
                self.write(submission.SETUP_PAGE, page.replace(FACT_ROWS[fact], f"| {fact} | not needed |\n"))
                with self.subTest(seller=seller, status=status, fact=fact):
                    if fact in needs:
                        self.assert_one_problem(repr(fact), "this trader")
                    else:
                        self.assertEqual(submission.check(self.root), [])

    def test_a_comment_hides_its_rows_and_spaces_after_a_row_do_not_count(self):
        page = setup_page(self.texts)
        price = FACT_ROWS["Price"]
        self.write(submission.SETUP_PAGE, page.replace(" |\n", " | \t\n") + f"<!-- {price}\n{price} -->\n")
        self.assertEqual(submission.check(self.root), [])
        for hidden in [f"<!--\n{price}-->\n", f"<!--\n{price}"]:
            self.write(submission.SETUP_PAGE, page.replace(price, "") + hidden)
            self.assert_one_problem("0 rows for 'Price'")

    def test_a_copyright_line_is_a_year_and_a_name(self):
        for text in ["A Company", "2027", "2027A Company", "27 A Company", "\u00a9 2027 A Company", "2027 \u00a9 A Company", "2027  A Company",
                     "2027 2028", "2027 A Company\nAnd more", "2027 Name"]:
            self.write(COPYRIGHT, text + "\n")
            self.assert_one_problem(COPYRIGHT)

    def test_the_name_and_subtitle_follow_their_source(self):
        for key, path in app_name.LISTED.items():
            self.write(path, "Another text\n")
            self.assert_one_problem(path, "differs")
            long = {**NAMES, key: "x" * (app_name.LIMITS[key] + 1)}
            self.write(path, long[key] + "\n")
            self.write(app_name.SOURCE, json.dumps(long))
            self.assertEqual(len(submission.check(self.root)), 2, "the source and the file are too long")
            self.write(path, self.good[path])
            self.write(app_name.SOURCE, json.dumps(NAMES))
        self.write(app_name.SOURCE, "{")
        self.assert_one_problem(app_name.SOURCE)

    def test_a_fact_wants_one_row(self):
        for fact, row in FACT_ROWS.items():
            for rows, count in [("", 0), (row * 2, 2)]:
                self.write(submission.SETUP_PAGE, setup_page(self.texts).replace(row, rows))
                self.assert_one_problem(f"{count} rows for {fact!r}")

    def test_each_limit_holds_at_its_edge_in_its_unit(self):
        for name, (limit, unit) in submission.LIMITS.items():
            for folder in ["en-US", "de-DE", "review_information"]:
                path = f"{submission.METADATA}/{folder}/{name}"
                accented = "\u00e9" * (limit // 2 if unit == "bytes" else limit)
                self.write(path, accented + "\n")
                self.assertEqual(submission.limit_problems(self.root), [], path)
                self.write(path, accented + "a\n")
                self.assertEqual(submission.limit_problems(self.root), [f"{path} has {limit + 1} {unit}; Apple takes {limit}"])
                self.write(path, "Fits.\n")

    def test_the_check_reports_a_text_over_its_limit(self):
        self.write(DESCRIPTION, "a" * 4001)
        self.assert_one_problem(DESCRIPTION, "4001 characters")

    def test_whats_new_waits_for_the_release_after_the_first(self):
        for version, first, without, with_text in [
            ("1.0.0", None, True, False),
            ("1.0.1", None, True, False),
            ("1.0.1", "1.0.1", True, False),
            ("1.0.2", "1.0.1", False, True),
            ("1.10.0", "1.9.0", False, True),
        ]:
            self.write("project.yml", project(version))
            self.release(first)
            (self.root / submission.WHATS_NEW).unlink(missing_ok=True)
            self.assertEqual(submission.check(self.root) == [], without, (version, first, "without"))
            self.write(submission.WHATS_NEW, "New.\n")
            self.assertEqual(submission.check(self.root) == [], with_text, (version, first, "with"))

    def test_an_unreadable_version_fails(self):
        for text in ["settings:\n", project("1.0"), project("1.0.0") * 2]:
            self.write("project.yml", text)
            self.assert_one_problem("MARKETING_VERSION")
        self.write("project.yml", project("1.0.0"))
        for version in ["", "1.0", 1, "1.0.1"]:
            self.release(version)
            self.assert_one_problem(submission.FIRST_RELEASE)
        repeated = '{"firstReleasedVersion": null, "firstReleasedVersion": null}'
        for text in ["{}", "[]", "{", repeated]:
            self.write(submission.FIRST_RELEASE, text)
            self.assert_one_problem(submission.FIRST_RELEASE)
        (self.root / submission.FIRST_RELEASE).unlink()
        self.assert_one_problem(submission.FIRST_RELEASE)


class RepositoryTests(unittest.TestCase):
    def test_every_sample_copyright_line_is_refused(self):
        for path in [submission.SETUP_PAGE, COPYRIGHT]:
            samples = re.findall(r'"([0-9]{4} [^"]+)"', (ROOT / path).read_text(encoding="utf-8"))
            if path == submission.SETUP_PAGE:
                self.assertTrue(samples)
            for sample in samples:
                self.assertIn("sample", submission.copyright_problem(sample) or "", sample)

    def test_the_icon_stops_a_submission_exactly_while_its_to_do_is_open(self):
        progress = (ROOT / "docs/PROGRESS.md").read_text(encoding="utf-8")
        stopped = any(line.startswith(icon.GAP) for line in submission.check(ROOT))
        self.assertEqual(stopped, "- [ ] App icon:" in progress)

    def test_whats_new_fits_the_version(self):
        self.assertIsNone(submission.whats_new_problem(ROOT))

    def test_the_texts_are_within_apples_limits(self):
        self.assertEqual(submission.limit_problems(ROOT), [])

    def test_the_setup_page_names_every_text(self):
        page = submission.read_setup(ROOT)
        self.assertEqual(submission.table_problems(page), [])
        metadata = ROOT / submission.METADATA
        self.assertEqual(
            sorted(submission.TEXT_ROW.findall(page)),
            sorted(file.relative_to(metadata).as_posix() for file in metadata.rglob("*.txt")))

    def test_each_fact_is_answered_or_still_a_placeholder(self):
        page = submission.read_setup(ROOT)
        for fact, allowed in submission.FACTS.items():
            found = submission.answers(page, fact)
            self.assertEqual(len(found), 1, fact)
            self.assertTrue(
                found[0] in allowed or found[0].startswith("PLACEHOLDER-OWNER: "),
                f"{fact}: write one of {allowed}, never the detail itself")


if __name__ == "__main__":
    unittest.main()
