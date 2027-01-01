#!/usr/bin/env python3
"""Fail while a store text is not ready to paste into App Store Connect.

  python -I -B scripts/check_store_submission.py

Run it by hand before each submission (docs/store/app-store-connect.md). It
wants what the TestFlight build wants (scripts/ci/check_store_links.py), and:
- no empty file and no placeholder under fastlane/metadata/, and no answer the
  owner still owes in docs/store/app-store-connect.md;
- "What's New" text from the second version on, and none for the first, where
  App Store Connect has no such field.

No workflow runs the whole check, since a TestFlight build does not need every
text. CI's script tests hold the "What's New" rule.
Tests: scripts/tests/test_store_submission.py.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "scripts" / "ci"))
import check_store_links  # noqa: E402

METADATA = "fastlane/metadata"
SETUP_PAGE = "docs/store/app-store-connect.md"
WHATS_NEW = f"{METADATA}/en-US/release_notes.txt"
# The first version in the App Store.
FIRST_VERSION = (1, 0, 0)


def whats_new_problem(root: Path) -> str | None:
    """Why the "What's New" file does not fit the version, or None."""
    project = (root / "project.yml").read_text(encoding="utf-8")
    versions = re.findall(r'^\s*MARKETING_VERSION: "(\d+)\.(\d+)\.(\d+)"\s*$', project, re.MULTILINE)
    if len(versions) != 1:
        return f"project.yml sets MARKETING_VERSION as \"x.y.z\" {len(versions)} times, not once"
    file = root / WHATS_NEW
    if tuple(map(int, versions[0])) <= FIRST_VERSION:
        return f"{WHATS_NEW} exists, but the first version has no \"What's New\" field" if file.exists() else None
    if not file.exists():
        return f"{WHATS_NEW} is missing; every version after the first needs it"
    return None


def check(root: Path = REPO) -> list[str]:
    problems = check_store_links.check(root)
    texts = [root / SETUP_PAGE, *sorted((root / METADATA).rglob("*.txt"))]
    for file in texts:
        path = file.relative_to(root).as_posix()
        if path in check_store_links.LINKS:
            continue
        text = file.read_text(encoding="utf-8")
        if not text.strip():
            problems.append(f"{path} is empty")
        elif left := text.count(check_store_links.PLACEHOLDER):
            problems.append(f"{path} still holds {left} placeholder(s)")
    if why := whats_new_problem(root):
        problems.append(why)
    return problems


def main() -> int:
    problems = check()
    for line in problems:
        print(line)
    if not problems:
        print("The store texts are ready to paste.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
