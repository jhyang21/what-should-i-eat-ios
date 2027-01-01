"""The store texts are ready to paste before a submission, and the page that
says how to paste them names every one.

Run: python -m unittest discover -s scripts/tests
"""

import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import check_store_submission as submission  # noqa: E402

LINKS = submission.check_store_links.LINKS
COPYRIGHT = "fastlane/metadata/copyright.txt"
DESCRIPTION = "fastlane/metadata/en-US/description.txt"
FACT_ROWS = "".join(f"| {fact} | ready |\n" for fact in submission.FACTS)


def project(version):
    return f'settings:\n  MARKETING_VERSION: "{version}"\n'


def setup_page(texts):
    rows = "".join(f"| `{path.removeprefix(submission.METADATA + '/')}` | A field |\n" for path in texts)
    return f"# Setup\n\n{rows}\n{FACT_ROWS}"


class SubmissionTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.texts = {
            **{path: "https://whatshouldieat.app/page\n" for path in LINKS},
            COPYRIGHT: "2027 A Seller\n",
            DESCRIPTION: "An app.\n",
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

    def write(self, path, text):
        (self.root / path).parent.mkdir(parents=True, exist_ok=True)
        (self.root / path).write_text(text, encoding="utf-8")

    def release(self, version):
        self.write(submission.FIRST_RELEASE, json.dumps({"firstReleasedVersion": version}))

    def assert_one_problem(self, *parts):
        found = submission.check(self.root)
        self.assertEqual(len(found), 1, (parts, found))
        for part in parts:
            self.assertIn(part, found[0])

    def test_ready_texts_pass(self):
        self.assertEqual(submission.check(self.root), [])

    def test_a_placeholder_in_any_capitals_fails(self):
        for path, text in self.good.items():
            for word in ["PLACEHOLDER-OWNER", "placeholder"]:
                keep = text if path == submission.SETUP_PAGE else ""
                self.write(path, f"{keep}{word}: to fill in.\n")
                self.assert_one_problem(path)
            self.write(path, text)

    def test_a_deleted_text_fails(self):
        for path, text in self.good.items():
            if path != submission.SETUP_PAGE:
                (self.root / path).unlink()
                self.assert_one_problem(path, "missing")
                self.write(path, text)

    def test_a_text_of_only_a_byte_order_mark_fails(self):
        for path in [COPYRIGHT, DESCRIPTION, *LINKS.values()]:
            self.write(path, "\ufeff\n")
            self.assert_one_problem(path, "empty")
            self.write(path, self.good[path])

    def test_a_setup_page_with_no_texts_fails(self):
        self.write(submission.SETUP_PAGE, setup_page([]))
        self.assert_one_problem("names no text")

    def test_a_missing_setup_page_fails(self):
        (self.root / submission.SETUP_PAGE).unlink()
        self.assertIn(f"{submission.SETUP_PAGE} is missing", submission.check(self.root))

    def test_blank_answers_fail(self):
        self.write(submission.SETUP_PAGE, setup_page(self.texts).replace("| ready |", "|  |"))
        found = submission.check(self.root)
        self.assertEqual(len(found), len(submission.FACTS))
        for fact, line in zip(submission.FACTS, found):
            self.assertIn(f"no answer to {fact!r}", line)

    def test_a_missing_fact_row_fails(self):
        for fact in submission.FACTS:
            self.write(submission.SETUP_PAGE, setup_page(self.texts).replace(f"| {fact} | ready |\n", ""))
            self.assert_one_problem(f"no row for the fact {fact!r}")

    def test_each_limit_holds_at_its_edge_in_its_unit(self):
        self.write("project.yml", project("1.0.1"))
        self.release("1.0.0")
        self.write(submission.WHATS_NEW, "New.\n")
        for path, (limit, unit) in submission.LIMITS.items():
            accented = "\u00e9" * (limit // 2 if unit == "bytes" else limit)
            self.write(path, accented + "\n")
            self.assertEqual(submission.check(self.root), [], path)
            self.write(path, accented + "a\n")
            self.assert_one_problem(path, f"{limit + 1} {unit}")
            self.write(path, "Fits.\n")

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
        for version in ["", "1.0", 1]:
            self.release(version)
            self.assert_one_problem(submission.FIRST_RELEASE)


class RepositoryTests(unittest.TestCase):
    def test_whats_new_fits_the_version(self):
        self.assertIsNone(submission.whats_new_problem(ROOT))

    def test_the_texts_are_within_apples_limits(self):
        self.assertEqual(submission.limit_problems(ROOT), [])

    def test_the_setup_page_names_every_text_and_fact(self):
        page = submission.read(ROOT / submission.SETUP_PAGE)
        self.assertEqual(submission.page_problems(page), [])
        prose = "".join(line for line in page.splitlines() if not line.startswith("|"))
        self.assertIsNone(
            submission.check_store_links.PLACEHOLDER.search(prose), "the check would fail with every answer filled in")
        metadata = ROOT / submission.METADATA
        self.assertEqual(
            sorted(submission.TEXT_ROW.findall(page)),
            sorted(file.relative_to(metadata).as_posix() for file in metadata.rglob("*.txt")))


if __name__ == "__main__":
    unittest.main()
