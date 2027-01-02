#!/usr/bin/env python3
"""Fail a TestFlight build while the privacy policy or support address is
still a placeholder.

  python3 -I -B scripts/ci/check_store_links.py

Each address has one source, the file App Store Connect takes it from
(fastlane/metadata/en-US/). project.yml copies both files into the app, and
Settings links to them (WSIEFeatures/Settings/SettingsLinks.swift). Settings
leaves out a link whose file holds no address, so without this check a build
could ship with no way to reach the policy (App Review Guideline 5.1.1(i)).

The text of both pages is in docs/store/. A page that is missing,
empty or holds a placeholder is not ready to link to, so that fails too.

unready() knows these marks only, in any capitals: "placeholder", "place
holder", "TODO", "TBD", "FIXME" and "lorem ipsum". A text with no letter or
digit is empty. "Todo" is a common word in Spanish and
Portuguese, so a listing in either needs this rule changed. Unfinished text in
other words passes, so a person still reads
every text before it goes out.

Only the TestFlight workflow runs it: until the pages are hosted, the
placeholders are right everywhere else.
Tests: scripts/tests/test_store_links.py.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
LINKS = {
    "fastlane/metadata/en-US/privacy_url.txt": "docs/store/privacy-policy.md",
    "fastlane/metadata/en-US/support_url.txt": "docs/store/support.md",
}
PLACEHOLDER = re.compile(r"placeholder|\bplace\s+holder\b|\b(?:todo|tbd|fixme)\b|\blorem\s+ipsum\b", re.IGNORECASE)
# One https address whose host is a public name, with no spaces. Stricter
# than SettingsLinks.page, which takes any https URL with a host.
ADDRESS = re.compile(r"https://(?P<host>[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z][A-Za-z0-9-]+)(?::\d+)?(?:[/?#]\S*)?")
# Names set aside for examples (RFC 2606), which the app's fixtures use.
EXAMPLE_HOST = re.compile(r"(?:^|\.)(?:example(?:\.(?:com|net|org))?|test|invalid|localhost)$", re.IGNORECASE)


def problem(text: str) -> str | None:
    """Why a metadata file's text is no address to ship, or None."""
    address = text.strip()
    match = ADDRESS.fullmatch(address)
    if not match or PLACEHOLDER.search(address):
        return f"holds {address[:60]!r}, not one https address"
    if EXAMPLE_HOST.search(match["host"]):
        return f"holds an example address, {address}"
    return None


def read(file: Path) -> str:
    """A text without the byte order mark some editors add."""
    return file.read_text(encoding="utf-8-sig")


def unready(file: Path) -> str | None:
    """Why a text is not ready to publish, or None."""
    if not file.is_file():
        return "is missing"
    text = read(file)
    if not re.search(r"[^\W_]", text):
        return "is empty"
    if left := len(PLACEHOLDER.findall(text)):
        return f"still holds {left} placeholder(s)"
    return None


def check(root: Path = REPO) -> list[str]:
    problems = []
    for path, page in LINKS.items():
        file = root / path
        if not file.is_file():
            problems.append(f"{path} is missing")
        elif why := problem(file.read_text(encoding="utf-8")):
            problems.append(f"{path} {why}. Host {page} and put its address there")
        if why := unready(root / page):
            problems.append(f"{page} {why}. Fix it and host the page again")
    return problems


def main() -> int:
    problems = check()
    for line in problems:
        print(f"::error::{line}")
    if not problems:
        print("The privacy policy and support pages are filled in and have addresses.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
