#!/usr/bin/env bash
# Selects the Xcode that ci.yml and testflight.yml build with, from the
# values in .github/macos.env (the one place that picks the runner and
# Xcode). Two modes:
#
#   XCODE_VERSION=27.2   Select /Applications/Xcode_27.2.app exactly; fail
#                        if it is missing or reports an older version.
#   XCODE_SERIES=26      Select the newest release Xcode_26.x.app; fail if
#   MIN_XCODE=26.4       it is older than MIN_XCODE.
set -euo pipefail

set -a
# shellcheck source=/dev/null
. "$(dirname "$0")/../../.github/macos.env"
set +a

# True when $1 >= $2, comparing up to three numeric fields.
version_at_least() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    split(a, x, "."); split(b, y, ".")
    for (i = 1; i <= 3; i++) {
      if (x[i] + 0 > y[i] + 0) exit 0
      if (x[i] + 0 < y[i] + 0) exit 1
    }
    exit 0
  }'
}

echo "Xcode bundles on this runner:"
ls -1 /Applications | grep '^Xcode' || true

if [ -n "${XCODE_VERSION:-}" ]; then
  APP="/Applications/Xcode_${XCODE_VERSION}.app"
  MIN="$XCODE_VERSION"
  if [ ! -d "$APP" ]; then
    echo "::error::$APP is not installed on this runner."
    exit 1
  fi
else
  SERIES="${XCODE_SERIES:?set XCODE_VERSION or XCODE_SERIES}"
  MIN="${MIN_XCODE:?set MIN_XCODE with XCODE_SERIES}"
  # Release builds only (Xcode_26.4.app, Xcode_26.4.1.app). Betas and
  # release candidates carry a name suffix and do not match.
  NEWEST=$(ls -1 /Applications \
    | sed -nE "s/^Xcode_(${SERIES}(\.[0-9]+)*)\.app\$/\1/p" \
    | sort -t. -k1,1n -k2,2n -k3,3n \
    | tail -n1)
  if [ -z "$NEWEST" ]; then
    echo "::error::No release Xcode ${SERIES}.x is installed on this runner."
    exit 1
  fi
  APP="/Applications/Xcode_${NEWEST}.app"
fi

sudo xcode-select -s "$APP"
xcodebuild -version

ACTUAL=$(xcodebuild -version | awk 'NR == 1 { print $2 }')
if ! version_at_least "$ACTUAL" "$MIN"; then
  echo "::error::Selected Xcode is $ACTUAL; this repo needs $MIN or later."
  exit 1
fi

echo "Selected Xcode $ACTUAL at $APP"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "Xcode selected: **$ACTUAL** ($APP)" >> "$GITHUB_STEP_SUMMARY"
fi
