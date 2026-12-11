#!/usr/bin/env bash
# Runs the screenshot tour once, for one configuration, on a freshly
# booted simulator (one configuration per job). Called by
# .github/workflows/screenshots.yml after build-for-testing.
#
#   UDID        simulator to run on
#   CONFIG      output subfolder, e.g. large-dark
#   APPEARANCE  light or dark
#   TEXT_SIZE   UIContentSizeCategory raw value, empty for the default size
#   ONLY        comma-separated state names, empty for every state
#   TOUR_OUT    host folder the tour writes into
#   DERIVED_DATA  the build-for-testing derived data
#
# The tour also gets the Xcode version this runner selected, so it can fail
# when an audit exemption was probed on another (AuditPolicy.xcodeProblems).
#
# xcodebuild passes TEST_RUNNER_<NAME> to the test runner as <NAME>, which
# is how ScreenshotTour.swift sees WSIE_TOUR_*.
set -euo pipefail

: "${UDID:?}" "${CONFIG:?}" "${APPEARANCE:?}" "${TOUR_OUT:?}" "${DERIVED_DATA:?}"

# A fixed status bar keeps screens comparable run to run.
xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi \
  --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 \
  --batteryState charged --batteryLevel 100
xcrun simctl ui "$UDID" appearance "$APPEARANCE"
mkdir -p "$TOUR_OUT" build/logs build/results

XCODE=$(xcodebuild -version | awk 'NR == 1 { print $2 }')

status=0
TEST_RUNNER_WSIE_TOUR_XCODE="$XCODE" \
TEST_RUNNER_WSIE_TOUR_OUT="$TOUR_OUT" \
TEST_RUNNER_WSIE_TOUR_CONFIG="$CONFIG" \
TEST_RUNNER_WSIE_TOUR_TEXT_SIZE="${TEXT_SIZE:-}" \
TEST_RUNNER_WSIE_TOUR_ONLY="${ONLY:-}" \
xcodebuild test-without-building \
  -project WhatShouldIEat.xcodeproj \
  -scheme WhatShouldIEat \
  -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath "$DERIVED_DATA" \
  -resultBundlePath "build/results/tour-$CONFIG.xcresult" \
  -only-testing:WhatShouldIEatUITests/ScreenshotTour/testTour \
  2>&1 | tee "build/logs/tour-$CONFIG.log" || status=$?

# A skipped tour (the variables did not reach the runner) passes in
# xcodebuild but writes nothing. Treat that as a failure.
count=$(find "$TOUR_OUT/$CONFIG" -name '*.png' 2>/dev/null | wc -l | tr -d ' ')
if [ "$count" -eq 0 ]; then
  echo "::error::$CONFIG: the tour wrote no screenshots to $TOUR_OUT/$CONFIG (skipped, or the runner could not write there; see the result bundle's attachments)."
  exit 1
fi
echo "$CONFIG: $count screenshots" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
exit "$status"
