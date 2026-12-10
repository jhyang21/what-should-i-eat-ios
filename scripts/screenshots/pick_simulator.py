"""Pick the largest or smallest iPhone simulator for the screenshot tour.

    python3 scripts/screenshots/pick_simulator.py large
    python3 scripts/screenshots/pick_simulator.py small

Prints `udid=`, `name=` and `runtime=` lines (for $GITHUB_OUTPUT). Uses the
newest iOS runtime at or above the deployment target, so both legs of the
tour run the same iOS. Screen size comes from each device type's
profile.plist (points = pixels / scale), not from names, so a new iPhone
or a new Xcode needs no edit here. Fails, listing what it saw, if no
device or no screen size can be read.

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
PROFILE = Path("Contents") / "Resources" / "profile.plist"
SIZE_KEYS = ("mainScreenWidth", "mainScreenHeight", "mainScreenScale")


class PickError(Exception):
    pass


def ios_version(runtime_id):
    match = RUNTIME_ID.search(runtime_id)
    return tuple(int(part or 0) for part in match.groups()) if match else None


def screen_points(profile):
    """(width, height) in points from a device type profile, or None."""
    if not all(key in profile for key in SIZE_KEYS):
        return None
    scale = float(profile["mainScreenScale"]) or 1.0
    return float(profile["mainScreenWidth"]) / scale, float(profile["mainScreenHeight"]) / scale


def choose(listing, profiles, size):
    """The device to use. `listing` is `simctl list -j` output; `profiles`
    maps a device type identifier to its profile dict."""
    runtimes = sorted(
        (version, runtime_id)
        for runtime_id in listing.get("devices", {})
        if (version := ios_version(runtime_id)) and version[:2] >= MIN_IOS
    )
    if not runtimes:
        raise PickError(f"no iOS runtime at or above {MIN_IOS[0]}.{MIN_IOS[1]}: {sorted(listing.get('devices', {}))}")
    version, runtime_id = runtimes[-1]
    phones = [
        device for device in listing["devices"][runtime_id]
        if device.get("isAvailable") and device.get("name", "").startswith("iPhone")
    ]
    if not phones:
        raise PickError(f"no available iPhone on {runtime_id}")
    measured, unknown = [], []
    for device in phones:
        points = screen_points(profiles.get(device.get("deviceTypeIdentifier", ""), {}))
        if points is None:
            unknown.append(device["name"])
        else:
            measured.append((points[0] * points[1], device["name"], device))
    if unknown:
        raise PickError(f"no screen size in the profile of: {', '.join(sorted(unknown))}")
    measured.sort(key=lambda item: (item[0], item[1]))
    _, _, device = measured[-1] if size == "large" else measured[0]
    major, minor, patch = version
    return device, f"{major}.{minor}" + (f".{patch}" if patch else "")


def load_profiles(listing):
    profiles = {}
    for device_type in listing.get("devicetypes", []):
        path = Path(device_type.get("bundlePath", "")) / PROFILE
        if path.is_file():
            with path.open("rb") as handle:
                profiles[device_type["identifier"]] = plistlib.load(handle)
    return profiles


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("large", "small"):
        print("usage: pick_simulator.py large|small", file=sys.stderr)
        return 2
    listing = json.loads(subprocess.run(
        # No filter: one filter argument is allowed, and a second word would
        # be read as a search term. The full listing has both sections.
        ["xcrun", "simctl", "list", "-j"],
        check=True, capture_output=True, text=True,
    ).stdout)
    try:
        device, version = choose(listing, load_profiles(listing), sys.argv[1])
    except PickError as err:
        print(f"::error::{err}", file=sys.stderr)
        return 1
    print(f"udid={device['udid']}")
    print(f"name={device['name']}")
    print(f"runtime=iOS {version}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
