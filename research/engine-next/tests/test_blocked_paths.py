"""Which folders the runner blocks for engines (run.blocked_paths)."""
import os
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

import run  # noqa: E402


class BlockedPaths(unittest.TestCase):
    def test_private_test_set_blocks_its_private_folder(self):
        private = os.path.join(os.path.dirname(os.path.dirname(run.ROOT)), "elsewhere", "priv")
        self.assertIn(private, run.blocked_paths(os.path.join(private, "test")))

    def test_dev_truth_in_another_letter_case_blocks_nothing_more(self):
        swapped = run.ROOT[0].swapcase() + run.ROOT[1:]
        got = run.blocked_paths(os.path.join(swapped, "truth"))
        self.assertEqual(len(got), 3)
        self.assertNotIn(os.path.normcase(run.ROOT), map(os.path.normcase, got))

    def test_parent_that_holds_the_repo_is_not_blocked(self):
        outer = os.path.dirname(run.ROOT)
        got = run.blocked_paths(os.path.join(outer, "sibling"))
        self.assertNotIn(outer, got)


if __name__ == "__main__":
    unittest.main()
