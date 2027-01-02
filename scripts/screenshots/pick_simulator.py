"""Pick the iPhone simulator a macOS job runs on.

    python3 scripts/screenshots/pick_simulator.py large
    python3 scripts/screenshots/pick_simulator.py small
    python3 scripts/screenshots/pick_simulator.py newest
    python3 scripts/screenshots/pick_simulator.py --pixels 1206x2622

`large` and `small` are the screenshot tour's two phones. `newest` is the
last phone in simctl's list, for ci.yml, whose tests do not mind the size.
When the newest iOS runtime holds no phone it can use (a runner image with a
half-installed runtime), `newest` takes the next one down; every other mode
fails, as the pictures must come from the newest iOS.
`--pixels` is a phone whose screen is exactly that many pixels, for the
store shots (docs/store/screenshot-plan.md): it takes no near size, and
fails with every phone it saw.

No mode picks a phone that folds (`folds`): its screen is two screens of
two shapes, so it is neither the largest nor the smallest phone, and the
app's pictures and baselines are of phones with one.

Prints `udid=`, `name=` and `runtime=` lines (for $GITHUB_OUTPUT). Uses the
newest iOS runtime, never one below the deployment target, so both legs of
the tour run the same iOS. Screen size comes from each device type's
profile.plist or capabilities.plist (points = pixels / scale), not from
names, so a new iPhone or a new Xcode needs no edit here. Fails, listing what
it saw, if no device or no screen size can be read.

Standard library only; runs on the macOS runner.
"""

import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

MIN_IOS = (26, 0)
RUNTIME_ID = re.compile(r"SimRuntime\.iOS-(\d+)-(\d+)(?:-(\d+))?$")
# Older Xcode keeps the screen in profile.plist as mainScreenWidth/Height/
# Scale; newer device types may keep it in capabilities.plist, nested and
# spelled main-screen-width. Both files are read and searched at any depth,
# and key spelling is compared without case or punctuation.
PLISTS = [Path("Contents") / "Resources" / name for name in ("profile.plist", "capabilities.plist")]
SIZE_KEYS = ("mainscreenwidth", "mainscreenheight", "mainscreenscale")
# The phone that folds, by name, because its plists may give no one size; and
# by shape, for the next one under another name. Each display of iPhone Duo
# is 0.69 or 0.70 as wide as it is high (1398 x 2034 and 2007 x 2853 pixels);
# the widest other iPhone is 0.56 (750 x 1334).
FOLDING_NAME = re.compile(r"iPhone Duo\b")
FOLDING_SHAPE = 0.6
MODES = ("large", "small", "newest")


class PickError(Exception):
    pass


def ios_version(runtime_id):
    match = RUNTIME_ID.search(runtime_id)
    return tuple(int(part or 0) for part in match.groups()) if match else None


def normal(key):
    return re.sub(r"[^a-z]", "", str(key).lower())


def find_numbers(value, found):
    """Collect the first number under each SIZE_KEYS key, at any depth."""
    if isinstance(value, dict):
        for key, item in value.items():
            name = normal(key)
            if name in SIZE_KEYS and name not in found and isinstance(item, (int, float)):
                found[name] = float(item)
            else:
                find_numbers(item, found)
    elif isinstance(value, list):
        for item in value:
            find_numbers(item, found)
    return found


def screen(profile):
    """(width, height, scale), in pixels, from a device type's plists, or None."""
    found = find_numbers(profile, {})
    return tuple(found[key] for key in SIZE_KEYS) if all(key in found for key in SIZE_KEYS) else None


def screen_points(profile):
    """(width, height) in points from a device type's plists, or None."""
    size = screen(profile)
    return size and (size[0] / (size[2] or 1.0), size[1] / (size[2] or 1.0))


def folds(name, profile):
    """Whether this is a phone that folds, which no mode picks."""
    size = screen(profile)
    return bool(FOLDING_NAME.match(name) or size and min(size[:2]) / max(size[:2]) > FOLDING_SHAPE)


def key_outline(value, prefix="", depth=0):
    """Key paths of a plist, for the error message when no size is found."""
    if not isinstance(value, dict) or depth > 2:
        return []
    paths = []
    for key, item in value.items():
        paths.append(prefix + str(key))
        paths.extend(key_outline(item, prefix + str(key) + ".", depth + 1))
    return paths


def phones_on_newest(listing, profiles, fall_back=False):
    """(version, phones): every available iPhone that does not fold, in
    simctl's order, on the newest iOS runtime; with `fall_back`, on the
    newest one that holds such a phone."""
    runtimes = sorted(
        (version, runtime_id)
        for runtime_id in listing.get("devices", {})
        if (version := ios_version(runtime_id)) and version[:2] >= MIN_IOS
    )
    if not runtimes:
        raise PickError(f"no iOS runtime at or above {MIN_IOS[0]}.{MIN_IOS[1]}: {sorted(listing.get('devices', {}))}")
    tried = runtimes[::-1] if fall_back else runtimes[-1:]
    for version, runtime_id in tried:
        phones = [
            device for device in listing["devices"][runtime_id]
            if device.get("isAvailable") and device.get("name", "").startswith("iPhone")
            and not folds(device["name"], profiles.get(device.get("deviceTypeIdentifier", ""), {}))
        ]
        if phones:
            return version, phones
    raise PickError(f"no available iPhone that does not fold on {', '.join(runtime_id for _, runtime_id in tried)}")


def choose(listing, profiles, mode):
    """The device to use and its iOS version. `listing` is `simctl list -j`
    output; `profiles` maps a device type identifier to its profile dict;
    `mode` is one of MODES or a (width, height) in pixels."""
    version, phones = phones_on_newest(listing, profiles, fall_back=mode == "newest")
    major, minor, patch = version
    version = f"{major}.{minor}" + (f".{patch}" if patch else "")
    if mode == "newest":
        return phones[-1], version
    measured, unknown = [], []
    for device in phones:
        profile = profiles.get(device.get("deviceTypeIdentifier", ""), {})
        points = screen_points(profile)
        if points is None:
            unknown.append(device["name"])
        else:
            measured.append((points[0] * points[1], device["name"], device, screen(profile)[:2]))
    if unknown:
        first = next(d for d in phones if d["name"] == sorted(unknown)[0])
        keys = key_outline(profiles.get(first.get("deviceTypeIdentifier", ""), {}))
        raise PickError(f"no screen size in the profile of: {', '.join(sorted(unknown))}. "
                        f"Keys for {first['name']}: {', '.join(keys) or 'none (no plist found)'}")
    measured.sort(key=lambda item: (item[0], item[1]))
    if mode == "large":
        return measured[-1][2], version
    if mode == "small":
        return measured[0][2], version
    exact = [device for _, _, device, pixels in measured if pixels == mode]
    if not exact:
        saw = ", ".join(f"{name} {width:g}x{height:g}" for _, name, _, (width, height) in measured)
        raise PickError(f"no iPhone on iOS {version} has a screen of {mode[0]}x{mode[1]} pixels. Saw: {saw}")
    return exact[-1], version


def load_profiles(listing):
    """Device type identifier -> {plist file name: contents}."""
    profiles = {}
    for device_type in listing.get("devicetypes", []):
        bundle = Path(device_type.get("bundlePath", ""))
        plists = {}
        for relative in PLISTS:
            if (bundle / relative).is_file():
                with (bundle / relative).open("rb") as handle:
                    plists[relative.name] = plistlib.load(handle)
        profiles[device_type["identifier"]] = plists
    return profiles


def read_mode(arguments):
    """The mode the command line asks for, or None for a wrong one."""
    if len(arguments) == 1 and arguments[0] in MODES:
        return arguments[0]
    if len(arguments) == 2 and arguments[0] == "--pixels" and (size := re.fullmatch(r"(\d+)x(\d+)", arguments[1])):
        return int(size[1]), int(size[2])
    return None


def main():
    mode = read_mode(sys.argv[1:])
    if mode is None:
        print(f"usage: pick_simulator.py {'|'.join(MODES)} or --pixels <width>x<height>", file=sys.stderr)
        return 2
    listing = json.loads(subprocess.run(
        # No filter: one filter argument is allowed, and a second word would
        # be read as a search term. The full listing has both sections.
        ["xcrun", "simctl", "list", "-j"],
        check=True, capture_output=True, text=True,
    ).stdout)
    try:
        device, version = choose(listing, load_profiles(listing), mode)
    except PickError as err:
        print(f"::error::{err}", file=sys.stderr)
        return 1
    print(f"udid={device['udid']}")
    print(f"name={device['name']}")
    print(f"runtime=iOS {version}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
