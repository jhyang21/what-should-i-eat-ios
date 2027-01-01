#!/usr/bin/env python3
"""Fail while a store text is not ready to paste into App Store Connect.

  python -I -B scripts/check_store_submission.py

Run it by hand before each submission (docs/store/app-store-connect.md). It
wants what the TestFlight build wants (scripts/ci/check_store_links.py), and:
- every file the setup page's table names, none of them empty, and no
  placeholder on that page or under fastlane/metadata/;
- an answer to each of the owner's facts on that page (FACTS);
- each text within Apple's limit (LIMITS); scripts/app_name.py holds the name
  and subtitle to theirs;
- no "What's New" text for the first version, where App Store Connect has no
  such field, and one for each version after it. docs/store/first-release.json
  says which version was first; it holds null until the app is in the store.

No workflow runs the whole check, since a TestFlight build does not need every
text. CI's script tests hold the "What's New" rule and the limits.
Tests: scripts/tests/test_store_submission.py.
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "scripts" / "ci"))
import check_store_links  # noqa: E402

METADATA = "fastlane/metadata"
SETUP_PAGE = "docs/store/app-store-connect.md"
FIRST_RELEASE = "docs/store/first-release.json"
WHATS_NEW = f"{METADATA}/en-US/release_notes.txt"
TEXT_ROW = re.compile(r"^\| `([^`]+\.txt)` \|", re.MULTILINE)
VERSION = re.compile(r"(\d+)\.(\d+)\.(\d+)")
# The rows of the setup page's fact table.
FACTS = (
    "Seller: a person or an organization",
    "Trader or not a trader",
    "Address to show in the EU",
    "Phone number to show in the EU",
    "Email to show in the EU",
    "Documents that prove the name and address",
)
# Apple's limits, read 2027-01-01, by file: (how many, of what).
# https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information
LIMITS = {
    f"{METADATA}/en-US/promotional_text.txt": (170, "characters"),
    f"{METADATA}/en-US/description.txt": (4000, "characters"),
    f"{METADATA}/en-US/keywords.txt": (100, "bytes"),
    WHATS_NEW: (4000, "characters"),
    f"{METADATA}/review_information/notes.txt": (4000, "bytes"),
}


def read(file: Path) -> str:
    return file.read_text(encoding="utf-8-sig")


def page_problems(page: str) -> list[str]:
    """What the setup page's two tables lack."""
    problems = [] if TEXT_ROW.search(page) else [f"{SETUP_PAGE} names no text to paste"]
    for fact in FACTS:
        row = re.search(rf"^\| {re.escape(fact)} \|([^|\n]*)\|", page, re.MULTILINE)
        if not row:
            problems.append(f"{SETUP_PAGE} has no row for the fact {fact!r}")
        elif not row[1].strip():
            problems.append(f"{SETUP_PAGE} has no answer to {fact!r}")
    return problems


def limit_problems(root: Path) -> list[str]:
    """The texts that are longer than Apple takes."""
    problems = []
    for path, (limit, unit) in LIMITS.items():
        if (root / path).is_file():
            text = read(root / path).strip()
            size = len(text.encode()) if unit == "bytes" else len(text)
            if size > limit:
                problems.append(f"{path} has {size} {unit}; Apple takes {limit}")
    return problems


def whats_new_problem(root: Path) -> str | None:
    """Why the "What's New" file does not fit the version, or None."""
    versions = re.findall(r'^\s*MARKETING_VERSION: "([^"]*)"\s*$', read(root / "project.yml"), re.MULTILINE)
    if len(versions) != 1 or not VERSION.fullmatch(versions[0]):
        return f"project.yml must set MARKETING_VERSION once, as \"x.y.z\"; found {versions}"
    first = json.loads(read(root / FIRST_RELEASE))["firstReleasedVersion"]
    if first is not None and not (isinstance(first, str) and VERSION.fullmatch(first)):
        return f"{FIRST_RELEASE} holds {first!r}, not null or a version \"x.y.z\""
    exists = (root / WHATS_NEW).exists()
    if first is None or first == versions[0]:
        return f"{WHATS_NEW} exists, but the first version has no \"What's New\" field" if exists else None
    return None if exists else f"{WHATS_NEW} is missing; every version after the first needs it"


def check(root: Path = REPO) -> list[str]:
    problems = check_store_links.check(root)
    setup = root / SETUP_PAGE
    page = read(setup) if setup.is_file() else ""
    problems += page_problems(page)
    texts = {f"{METADATA}/{name}" for name in TEXT_ROW.findall(page)}
    texts |= {file.relative_to(root).as_posix() for file in (root / METADATA).rglob("*.txt")}
    for path in [SETUP_PAGE, *sorted(texts - set(check_store_links.LINKS))]:
        if why := check_store_links.unready(root / path):
            problems.append(f"{path} {why}")
    problems += limit_problems(root)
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
