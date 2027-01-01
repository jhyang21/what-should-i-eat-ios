#!/usr/bin/env python3
"""Fail while the app icon is not one the App Store can show.

  python3 -I -B scripts/ci/check_app_icon.py               every rule
  python3 -I -B scripts/ci/check_app_icon.py --known-gap   CI and TestFlight, until real art lands

The icon must be a 1024 x 1024 PNG with no alpha channel, and not a
placeholder. App Review Guideline 2.1(a) wants placeholder content gone
before submission, so scripts/check_store_submission.py asks release_problems
for every rule. A TestFlight build for the internal group may carry a
placeholder.

A placeholder is an image whose colors barely vary: the standard deviation
of each of its red, green and blue channels (0 to 255) is under MIN_SPREAD.
A flat color measures 0. The icons of the US App Store's top 100 free and top
100 paid apps (199 apps, measured 2027-01-01) start at 34.6, so 10 is far
from both. A count of colors would not do: one of those icons has three. A
placeholder with a gradient or a drawing on it gets past this.

With --known-gap a placeholder is a warning, and every other fault still
fails. So does a real icon: the "App icon" to-do in docs/PROGRESS.md is then
done, and the flag must go.

Needs Pillow. Tests: scripts/tests/test_app_icon.py.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from PIL import Image, ImageStat

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts"))
import strict_json  # noqa: E402

ICON_SET = "App/Assets.xcassets/AppIcon.appiconset"
SIDE = 1024
MIN_SPREAD = 10
GAP = "The app icon is a placeholder"


def faults(image: Image.Image) -> list[str]:
    """What the App Store would refuse in the file, whatever it shows."""
    found = []
    if image.format != "PNG":
        found.append(f"is {image.format}, not PNG")
    if image.size != (SIDE, SIDE):
        found.append(f"is {image.width} x {image.height}, not {SIDE} x {SIDE}")
    if image.has_transparency_data:
        found.append("has an alpha channel")
    return found


def spread(image: Image.Image) -> float:
    """The largest standard deviation of the red, green and blue channels."""
    return max(ImageStat.Stat(image.convert("RGB")).stddev)


def check(root: Path = REPO) -> tuple[list[str], bool]:
    """The icon's faults, and whether it is a placeholder."""
    entries = strict_json.read(root / ICON_SET / "Contents.json")["images"]
    names = [entry.get("filename") for entry in entries if "appearances" not in entry]
    if len(names) != 1 or not names[0]:
        return [f"{ICON_SET}/Contents.json must name one default icon; it names {names}"], False
    path = f"{ICON_SET}/{names[0]}"
    if not (root / path).is_file():
        return [f"{path} is missing"], False
    with Image.open(root / path) as image:
        return [f"{path} {fault}" for fault in faults(image)], spread(image) < MIN_SPREAD


def release_problems(root: Path = REPO) -> list[str]:
    """Why the icon is not ready for the App Store; a placeholder is one reason."""
    problems, placeholder = check(root)
    if placeholder:
        problems.append(f"{GAP}: no channel varies by {MIN_SPREAD} or more. Commit the real art in {ICON_SET}")
    return problems


def main(arguments: list[str] | None = None, root: Path = REPO) -> int:
    parser = argparse.ArgumentParser(description="Check the app icon.")
    parser.add_argument("--known-gap", action="store_true", help="a placeholder warns; a real icon fails")
    known_gap = parser.parse_args(arguments).known_gap
    problems, placeholder = check(root) if known_gap else (release_problems(root), False)
    if placeholder:
        print(f"::warning title=Known gap::{GAP} (docs/PROGRESS.md, Waiting on the owner; owner: repo owner). "
              f"scripts/check_store_submission.py fails until real art is committed.")
    elif known_gap and not problems:
        problems.append("The app icon is real now. Drop --known-gap in .github/workflows/ci.yml, "
                        ".github/workflows/testflight.yml and scripts/preflight.py, and tick the App icon to-do in docs/PROGRESS.md")
    for line in problems:
        print(f"::error::{line}")
    if not problems and not placeholder:
        print("The app icon is ready to ship.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
