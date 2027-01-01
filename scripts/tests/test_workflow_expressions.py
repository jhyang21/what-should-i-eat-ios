"""Status functions in workflow expressions: GitHub takes them in an `if:`
alone, and refuses the whole workflow for one anywhere else, so no run shows
the fault (docs.github.com, Contexts, "Context availability")."""

import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import ci_workflow  # noqa: E402

STATUS_CALL = re.compile(r"\$\{\{(?:(?!\}\}).)*?\b(success|failure|always|cancelled)\(", re.S)


def misplaced(value, where=""):
    """Where a status function stands in `value` outside an `if`."""
    if isinstance(value, dict):
        return [found for key, item in value.items() if key != "if" for found in misplaced(item, f"{where}/{key}")]
    if isinstance(value, list):
        return [found for index, item in enumerate(value) for found in misplaced(item, f"{where}/{index}")]
    return [where] if isinstance(value, str) and STATUS_CALL.search(value) else []


class StatusFunctions(unittest.TestCase):
    def test_every_workflow_keeps_them_in_an_if(self):
        paths = sorted((ROOT / ".github" / "workflows").glob("*.yml"))
        self.assertTrue(paths)
        for path in paths:
            with self.subTest(path.name):
                self.assertEqual(misplaced(ci_workflow.load(path.read_text(encoding="utf-8"), path.name)), [])

    def test_one_elsewhere_is_caught(self):
        step = {"if": "${{ always() }}", "with": {"path": "${{ failure() && 'a' || '' }}", "name": "always() ${{ a }}"}}
        self.assertEqual(misplaced({"steps": [step]}), ["/steps/0/with/path"])


if __name__ == "__main__":
    unittest.main()
