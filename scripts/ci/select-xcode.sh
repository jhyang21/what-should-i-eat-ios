#!/usr/bin/env bash
# Selects the newest release Xcode 26.x on a GitHub macOS runner and fails
# when it is older than MIN_XCODE (default 26.4). Used by ci.yml and
# testflight.yml so both build with the same toolchain.
set -euo pipefail

MIN_XCODE="${MIN_XCODE:-26.4}"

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

# Release builds only (Xcode_26.4.app, Xcode_26.4.1.app). Betas and release
# candidates carry a name suffix and do not match.
NEWEST=$(ls -1 /Applications \
  | sed -nE 's/^Xcode_(26(\.[0-9]+)*)\.app$/\1/p' \
  | sort -t. -k1,1n -k2,2n -k3,3n \
  | tail -n1)

if [ -z "$NEWEST" ]; then
  echo "::error::No release Xcode 26.x is installed on this runner."
  exit 1
fi

sudo xcode-select -s "/Applications/Xcode_${NEWEST}.app"
xcodebuild -version

ACTUAL=$(xcodebuild -version | awk 'NR == 1 { print $2 }')
if ! version_at_least "$ACTUAL" "$MIN_XCODE"; then
  echo "::error::Newest Xcode 26.x here is $ACTUAL; this repo needs $MIN_XCODE or later."
  exit 1
fi

echo "Selected Xcode $ACTUAL at /Applications/Xcode_${NEWEST}.app"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "Xcode selected: **$ACTUAL** (/Applications/Xcode_${NEWEST}.app)" >> "$GITHUB_STEP_SUMMARY"
fi
