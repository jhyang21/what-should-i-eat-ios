#!/usr/bin/env python3
"""Fail while a store text or the app icon is not ready for App Store Connect.

  python -I -B scripts/check_store_submission.py

Run it by hand before each submission (docs/store/app-store-connect.md). It
wants what the TestFlight build wants (scripts/ci/check_store_links.py), and:
- every listing text (TEXTS), none of them empty or holding a placeholder, and
  a row for each in the setup page's table;
- one of the allowed answers to each of the owner's facts on that page (FACTS),
  and `ready` for each fact that Apple checks for every trader (TRADER_NEEDS);
- each text within Apple's limit (LIMITS); scripts/app_name.py holds the name
  and subtitle to theirs;
- no "What's New" text for the first version, where App Store Connect has no
  such field, and one for each version after it. docs/store/first-release.json
  says which version was first; it holds null until the app is in the store;
- an app icon that passes every rule of scripts/ci/check_app_icon.py. The
  workflows let a placeholder through with a warning; this check does not.

No workflow runs the whole check, since a TestFlight build does not need every
text. CI's script tests hold the "What's New" rule, the limits and the setup
page's tables.
Needs Pillow. Tests: scripts/tests/test_store_submission.py.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(REPO / "scripts"), str(REPO / "scripts" / "ci")]
import check_app_icon  # noqa: E402
import check_store_links  # noqa: E402
import strict_json  # noqa: E402

METADATA = "fastlane/metadata"
SETUP_PAGE = "docs/store/app-store-connect.md"
FIRST_RELEASE = "docs/store/first-release.json"
WHATS_NEW = f"{METADATA}/en-US/release_notes.txt"
TEXT_ROW = re.compile(r"^\| `([^`]+\.txt)` \|", re.MULTILINE)
VERSION = re.compile(r"(\d+)\.(\d+)\.(\d+)")
# The texts every submission needs; "What's New" has its own rule.
TEXTS = (
    f"{METADATA}/copyright.txt",
    f"{METADATA}/primary_category.txt",
    f"{METADATA}/secondary_category.txt",
    f"{METADATA}/en-US/description.txt",
    f"{METADATA}/en-US/keywords.txt",
    f"{METADATA}/en-US/name.txt",
    f"{METADATA}/en-US/privacy_url.txt",
    f"{METADATA}/en-US/promotional_text.txt",
    f"{METADATA}/en-US/subtitle.txt",
    f"{METADATA}/en-US/support_url.txt",
    f"{METADATA}/review_information/notes.txt",
)
# The owner's facts on the setup page, and the answers each may have. The
# repo is public, so a contact detail itself is never an answer.
DETAIL = ("ready", "not needed")
TRADER = "Trader or not a trader"
PHONE = "Phone number to show in the EU"
EMAIL = "Email to show in the EU"
TRADER_NEEDS = (PHONE, EMAIL)
FACTS = {
    "Price": ("free",),
    "Seller: a person or an organization": ("person", "organization"),
    TRADER: ("trader", "not a trader"),
    "Address to show in the EU": DETAIL,
    PHONE: DETAIL,
    EMAIL: DETAIL,
    "Documents that prove the name and address": DETAIL,
}
# Apple's limits, read 2027-01-01, by file: (how many, of what).
# https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information
LIMITS = {
    f"{METADATA}/en-US/promotional_text.txt": (170, "characters"),
    f"{METADATA}/en-US/description.txt": (4000, "characters"),
    f"{METADATA}/en-US/keywords.txt": (100, "bytes"),
    WHATS_NEW: (4000, "characters"),
    f"{METADATA}/review_information/notes.txt": (4000, "bytes"),
}


def answers(page: str, fact: str) -> list[str]:
    """The answers in the rows for one fact; one row is right."""
    return [answer.strip() for answer in re.findall(rf"^\| {re.escape(fact)} \|(.*)\|$", page, re.MULTILINE)]


def table_problems(page: str) -> list[str]:
    """The listing texts the setup page's table leaves out."""
    rows = {f"{METADATA}/{name}" for name in TEXT_ROW.findall(page)}
    return [f"{SETUP_PAGE} has no row for {path}" for path in TEXTS if path not in rows]


def fact_problems(page: str) -> list[str]:
    """The facts with no allowed answer. It never prints the answer."""
    problems = []
    for fact, allowed in FACTS.items():
        found = answers(page, fact)
        if len(found) != 1:
            problems.append(f"{SETUP_PAGE} has {len(found)} rows for {fact!r}, not one")
        elif found[0] not in allowed:
            problems.append(f"{SETUP_PAGE} does not answer {fact!r} with {' or '.join(map(repr, allowed))}")
    if answers(page, TRADER) == ["trader"]:
        problems += [f"{SETUP_PAGE} says {fact!r} is not needed, but Apple checks it for every trader"
                     for fact in TRADER_NEEDS if answers(page, fact) == ["not needed"]]
    return problems


def limit_problems(root: Path) -> list[str]:
    """The texts that are longer than Apple takes."""
    problems = []
    for path, (limit, unit) in LIMITS.items():
        if (root / path).is_file():
            text = check_store_links.read(root / path).strip()
            size = len(text.encode()) if unit == "bytes" else len(text)
            if size > limit:
                problems.append(f"{path} has {size} {unit}; Apple takes {limit}")
    return problems


def first_release(root: Path) -> str | None:
    """The first version in the store, or None; ValueError if unreadable."""
    try:
        first = strict_json.loads(check_store_links.read(root / FIRST_RELEASE))["firstReleasedVersion"]
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise ValueError(f"{FIRST_RELEASE} does not say which version was first ({error!r})") from error
    if first is not None and not (isinstance(first, str) and VERSION.fullmatch(first)):
        raise ValueError(f'{FIRST_RELEASE} holds {first!r}, not null or a version "x.y.z"')
    return first


def whats_new_problem(root: Path) -> str | None:
    """Why the "What's New" file does not fit the version, or None."""
    project = check_store_links.read(root / "project.yml")
    versions = re.findall(r'^\s*MARKETING_VERSION: "([^"]*)"\s*$', project, re.MULTILINE)
    if len(versions) != 1 or not VERSION.fullmatch(versions[0]):
        return f'project.yml must set MARKETING_VERSION once, as "x.y.z"; found {versions}'
    try:
        first = first_release(root)
    except ValueError as error:
        return str(error)
    exists = (root / WHATS_NEW).exists()
    if first is None or first == versions[0]:
        return f"{WHATS_NEW} exists, but the first version has no \"What's New\" field" if exists else None
    if tuple(map(int, versions[0].split("."))) < tuple(map(int, first.split("."))):
        return f"project.yml is at {versions[0]}, before the first release, {first} ({FIRST_RELEASE})"
    return None if exists else f"{WHATS_NEW} is missing; every version after the first needs it"


def check(root: Path = REPO) -> list[str]:
    problems = check_store_links.check(root)
    setup = root / SETUP_PAGE
    if setup.is_file():
        page = check_store_links.read(setup)
        problems += table_problems(page) + fact_problems(page)
    else:
        problems.append(f"{SETUP_PAGE} is missing")
    texts = {*TEXTS, *(file.relative_to(root).as_posix() for file in (root / METADATA).rglob("*.txt"))}
    for path in sorted(texts - set(check_store_links.LINKS)):
        if why := check_store_links.unready(root / path):
            problems.append(f"{path} {why}")
    problems += limit_problems(root)
    if why := whats_new_problem(root):
        problems.append(why)
    return problems + check_app_icon.release_problems(root)


def main() -> int:
    problems = check()
    for line in problems:
        print(line)
    if not problems:
        print("The store texts are ready to paste, and the icon is ready to ship.")
        if first_release(REPO) is None:
            print(f"No version is recorded as released. If one is in the store, set {FIRST_RELEASE} and run this again.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
