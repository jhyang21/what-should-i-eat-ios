"""Fails when an archive's Yelp switch is not the one Config/App.xcconfig sets.

The store texts describe that file's value (docs/app-spec.md, 2.1), and a
conditional line in the generated Secrets.xcconfig could still change what
ships. fastlane's beta lane runs this before it uploads:
python3 scripts/ci/check_archive_switch.py <path>.xcarchive
"""

import plistlib
import re
import sys
from pathlib import Path

CONFIG = Path(__file__).resolve().parents[2] / "Config" / "App.xcconfig"


def problem(archive, config=CONFIG):
    """What is wrong with the archive, or None."""
    wanted = re.findall(r"^YELP_PROVIDER_ENABLED = (YES|NO)$", config.read_text(encoding="utf-8"), re.MULTILINE)
    if len(wanted) != 1:
        return f"{config.name} does not set the Yelp switch once"
    plists = list(Path(archive).glob("Products/Applications/*.app/Info.plist"))
    if len(plists) != 1:
        return f"{archive}: wants one app, found {len(plists)}"
    shipped = plistlib.loads(plists[0].read_bytes()).get("YelpProviderEnabled")
    if shipped != wanted[0]:
        return f"the archive's Yelp switch is {shipped!r}, but {config.name} sets {wanted[0]!r}"
    return None


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(problem(sys.argv[1]))
