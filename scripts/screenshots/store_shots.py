#!/usr/bin/env python3
"""The App Store shots: what they are, and whether a set is right.

    python3 -I -B scripts/screenshots/store_shots.py pixels <set>
    python3 -I -B scripts/screenshots/store_shots.py flatten <folder>
    python3 -I -B scripts/screenshots/store_shots.py check <folder>

`UITests/StoreShots.json` lists the sets (name and exact pixels) and the
shots in store order (tour state, fixture, caption).
docs/store/screenshot-plan.md gives the reasons. `pixels` prints a set's size
as `pick_simulator.py --pixels` reads it. `flatten` rewrites each planned PNG
that has an alpha channel without it, and refuses one with a pixel that is
not opaque. `check` reads <folder>/<set>/ for
every set and exits 1 unless each holds exactly the planned PNGs, each of the
set's exact size and with no alpha channel, as App Store Connect asks.
`flatten` needs Pillow. Tests: scripts/tests/test_store_shots.py.
"""

import re
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import strict_json  # noqa: E402

PLAN = ROOT / "UITests" / "StoreShots.json"

# App Store Connect Help, "Screenshot specifications", read 2027-01-01:
# portrait sizes of each display class. Apple's medium and large classes are
# the iPhones with Dynamic Island. Owner: release engineer; read the page
# again before each submission.
APPLE_SIZES = {
    "medium": {(1179, 2556), (1206, 2622)},
    "large": {(1260, 2736), (1290, 2796), (1320, 2868)},
}
MOST_SHOTS = 10
MOST_CAPTION_WORDS = 4

STORE_PREFIX = "store-"

PNG_MAGIC = b"\x89PNG\r\n\x1a\n"
ALPHA_COLOR_TYPES = (4, 6)


def load(path=PLAN):
    return strict_json.read(path)


def plan_problems(plan):
    """What is wrong with the list itself. Which states and fixtures exist is
    the design lint's question (`check_store_shots`)."""
    if not isinstance(plan, dict) or set(plan) != {"sets", "shots"}:
        return ["StoreShots.json: must hold `sets` and `shots`, and nothing else"]
    problems = []
    for entry in plan["sets"]:
        if set(entry) != {"name", "width", "height"}:
            problems.append(f"StoreShots.json: a set has name, width and height, not {sorted(entry)}")
        elif (entry["width"], entry["height"]) not in APPLE_SIZES.get(entry["name"], ()):
            problems.append(f"StoreShots.json: {entry['width']}x{entry['height']} is not a size Apple takes "
                            f"for the {entry['name']} set")
    names = [entry.get("name") for entry in plan["sets"]]
    if sorted(map(str, names)) != sorted(APPLE_SIZES):
        problems.append(f"StoreShots.json: the sets must be {sorted(APPLE_SIZES)}, each once, not {names}")
    shots = plan["shots"]
    if not 1 <= len(shots) <= MOST_SHOTS:
        problems.append(f"StoreShots.json: {len(shots)} shots; App Store Connect takes 1 to {MOST_SHOTS} a size")
    for shot in shots:
        if set(shot) != {"state", "fixture", "caption"}:
            problems.append(f"StoreShots.json: a shot has state, fixture and caption, not {sorted(shot)}")
            continue
        if shot["fixture"] not in (shot["state"], STORE_PREFIX + shot["state"]):
            problems.append(f"StoreShots.json: {shot['state']} is shot from '{shot['fixture']}'; use the state's own "
                            f"fixture or {STORE_PREFIX}{shot['state']}")
        words = len(shot["caption"].split())
        if not 1 <= words <= MOST_CAPTION_WORDS:
            problems.append(f"StoreShots.json: the caption of {shot['state']} has {words} words; "
                            f"1 to {MOST_CAPTION_WORDS}")
    states = [shot.get("state") for shot in shots]
    for state in sorted({str(s) for s in states if states.count(s) > 1}):
        problems.append(f"StoreShots.json: {state} is listed twice")
    return problems


def file_names(plan):
    """The PNG of each shot, in store order. `StoreShot.fileName(_:)`
    (TourAudit) writes the same names."""
    return [f"{index:02d}-{shot['state']}.png" for index, shot in enumerate(plan["shots"], start=1)]


def png_header(data):
    """(width, height, has alpha) of a PNG, or None. A `tRNS` chunk is alpha
    too; it must come before the image data."""
    if len(data) < 33 or data[:8] != PNG_MAGIC or data[12:16] != b"IHDR":
        return None
    width, height, _, color = struct.unpack(">IIBB", data[16:26])
    alpha = color in ALPHA_COLOR_TYPES
    at = 8
    while at + 8 <= len(data):
        length, kind = struct.unpack(">I4s", data[at:at + 8])
        if kind == b"IDAT":
            break
        alpha = alpha or kind == b"tRNS"
        at += 12 + length
    return width, height, alpha


def set_problems(folder, size, names):
    """What is wrong with one set's folder."""
    label = Path(folder).name
    if not Path(folder).is_dir():
        return [f"{label}: no such folder"]
    found = {path.name for path in Path(folder).iterdir()}
    problems = [f"{label}: {name} is missing" for name in names if name not in found]
    problems += [f"{label}: {name} is not in the plan" for name in sorted(found - set(names))]
    for name in names:
        if name not in found:
            continue
        header = png_header((Path(folder) / name).read_bytes())
        if header is None:
            problems.append(f"{label}: {name} is not a PNG")
            continue
        if header[:2] != size:
            problems.append(f"{label}: {name} is {header[0]}x{header[1]}, not {size[0]}x{size[1]}")
        if header[2]:
            problems.append(f"{label}: {name} has an alpha channel")
    return problems


def flatten(folder, plan):
    """A simulator screenshot can carry an alpha channel that is opaque
    throughout. Dropping it changes no color; the color profile stays."""
    from PIL import Image
    problems = []
    for path in (Path(folder) / entry["name"] / name for entry in plan["sets"] for name in file_names(plan)):
        header = png_header(path.read_bytes()) if path.is_file() else None
        if header is None or not header[2]:
            continue
        with Image.open(path) as image:
            rgba = image.convert("RGBA")
            profile = image.info.get("icc_profile")
        if rgba.getchannel("A").getextrema() != (255, 255):
            problems.append(f"{path.parent.name}: {path.name} has pixels that are not opaque")
            continue
        rgba.convert("RGB").save(path, format="PNG", icc_profile=profile)
    return problems


def check(folder, plan):
    problems = []
    for entry in plan["sets"]:
        problems += set_problems(Path(folder) / entry["name"], (entry["width"], entry["height"]), file_names(plan))
    return problems


def table(text):
    """[(number, state, caption)] of the plan document's shot table."""
    return re.findall(r"^\| (\d+) \| `([a-z0-9-]+)` \| ([^|]+?) \|", text, re.M)


def main(arguments):
    plan = load()
    problems = plan_problems(plan)
    if not problems and len(arguments) == 2 and arguments[0] == "pixels":
        for entry in plan["sets"]:
            if entry["name"] == arguments[1]:
                print(f"{entry['width']}x{entry['height']}")
                return 0
        problems = [f"no set named {arguments[1]}"]
    elif not problems and len(arguments) == 2 and arguments[0] == "check":
        problems = check(arguments[1], plan)
        if not problems:
            print(f"store shots: {len(plan['sets'])} sets of {len(plan['shots'])}, exact sizes, no alpha")
            return 0
    elif not problems and len(arguments) == 2 and arguments[0] == "flatten":
        problems = flatten(arguments[1], plan)
        if not problems:
            return 0
    elif not problems:
        print(__doc__, file=sys.stderr)
        return 2
    print("\n".join(problems), file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
