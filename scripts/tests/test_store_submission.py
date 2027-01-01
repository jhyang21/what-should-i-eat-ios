"""The store texts are ready to paste before a submission, and the page that
says how to paste them names every one.

Run: python -m unittest discover -s scripts/tests
"""

import re
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import check_store_submission as submission  # noqa: E402

LINKS = submission.check_store_links.LINKS
COPYRIGHT = "fastlane/metadata/copyright.txt"


def write(root, path, text):
    (root / path).parent.mkdir(parents=True, exist_ok=True)
    (root / path).write_text(text, encoding="utf-8")


def project(version):
    return f'settings:\n  MARKETING_VERSION: "{version}"\n'


class SubmissionTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.good = {
            **{path: "https://whatshouldieat.app/page\n" for path in LINKS},
            **{page: "# A page\n" for page in LINKS.values()},
            submission.SETUP_PAGE: "# Setup\n",
            COPYRIGHT: "2027 A Seller\n",
            "fastlane/metadata/en-US/description.txt": "An app.\n",
        }
        write(self.root, "project.yml", project("1.0.0"))
        for path, text in self.good.items():
            write(self.root, path, text)

    def test_ready_texts_pass(self):
        self.assertEqual(submission.check(self.root), [])

    def test_an_unready_text_fails_once(self):
        for path, text in self.good.items():
            bad = ["PLACEHOLDER-OWNER: to fill in.\n"]
            if path.startswith(submission.METADATA):
                bad.append(" \n")
            for unready in bad:
                write(self.root, path, unready)
                found = submission.check(self.root)
                self.assertEqual(len(found), 1, (path, unready))
                self.assertIn(path, found[0])
            write(self.root, path, text)

    def test_whats_new_waits_for_the_second_version(self):
        for version, text, fits in [
            ("0.1.0", None, True), ("1.0.0", None, True), ("1.0.0", "New.\n", False),
            ("1.0.1", None, False), ("1.0.1", " \n", False), ("1.0.1", "New.\n", True), ("1.10.0", "New.\n", True),
        ]:
            write(self.root, "project.yml", project(version))
            (self.root / submission.WHATS_NEW).unlink(missing_ok=True)
            if text is not None:
                write(self.root, submission.WHATS_NEW, text)
            self.assertEqual(submission.check(self.root) == [], fits, (version, text))

    def test_an_unreadable_version_fails(self):
        for text in ["settings:\n", project("1.0"), project("1.0.0") * 2]:
            write(self.root, "project.yml", text)
            self.assertEqual(len(submission.check(self.root)), 1, text)


class RepositoryTests(unittest.TestCase):
    def test_whats_new_fits_the_version(self):
        self.assertIsNone(submission.whats_new_problem(ROOT))

    def test_the_setup_page_names_every_text(self):
        page = (ROOT / submission.SETUP_PAGE).read_text(encoding="utf-8")
        metadata = ROOT / submission.METADATA
        self.assertEqual(
            sorted(re.findall(r"^\| `([^`]+\.txt)` \|", page, re.MULTILINE)),
            sorted(file.relative_to(metadata).as_posix() for file in metadata.rglob("*.txt")))


if __name__ == "__main__":
    unittest.main()
