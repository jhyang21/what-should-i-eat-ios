#!/usr/bin/env bash
# Takes one size of the App Store screenshots on a simulator it boots and
# shuts down. .github/workflows/store-shots.yml calls it once for each size.
#
#   SET           a set name of UITests/StoreShots.json
#   SHOTS_OUT     host folder; the PNGs go to $SHOTS_OUT/$SET
#   DERIVED_DATA  holds Build/Products, with one .xctestrun file
#
# The simulator is the newest-iOS iPhone whose screen has the set's exact
# pixels (pick_simulator.py --pixels), which fails and lists what it saw
# when there is none. xcodebuild passes TEST_RUNNER_<NAME> to the test
# runner as <NAME>.
set -euo pipefail

: "${SET:?}" "${SHOTS_OUT:?}" "${DERIVED_DATA:?}"

PIXELS=$(python3 -I -B scripts/screenshots/store_shots.py pixels "$SET")
PICKED=$(python3 -I -B scripts/screenshots/pick_simulator.py --pixels "$PIXELS")
echo "$PICKED"
UDID=$(printf '%s\n' "$PICKED" | sed -n 's/^udid=//p')
echo "$SET: $PIXELS on $(printf '%s\n' "$PICKED" | sed -n 's/^name=//p')" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

XCTESTRUN=$(find "$DERIVED_DATA/Build/Products" -maxdepth 1 -name '*.xctestrun' 2>/dev/null || true)
if [ "$(printf '%s' "$XCTESTRUN" | grep -c . || true)" -ne 1 ]; then
  echo "::error::$SET: expected one .xctestrun in $DERIVED_DATA/Build/Products."
  exit 1
fi

trap 'xcrun simctl shutdown "$UDID" || true' EXIT
xcrun simctl bootstatus "$UDID" -b
mkdir -p "$SHOTS_OUT/$SET" build/logs build/results

# As screenshots.yml's "Quiet the simulator": a fault here never costs the
# shots. quiet_sim.worst() bounds it.
python3 -I -B scripts/screenshots/quiet_sim.py --udid "$UDID" --out "build/logs/quiet-sim-store-$SET.txt" \
  || echo "::warning::$SET: the simulator was not quieted."

xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi \
  --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 \
  --batteryState charged --batteryLevel 100
xcrun simctl ui "$UDID" appearance light

TEST_RUNNER_WSIE_SHOTS_OUT="$SHOTS_OUT/$SET" \
xcodebuild test-without-building \
  -xctestrun "$XCTESTRUN" \
  -destination "platform=iOS Simulator,id=$UDID" \
  -resultBundlePath "build/results/store-$SET.xcresult" \
  -only-testing:WhatShouldIEatUITests/StoreShotCapture/testStoreShots \
  2>&1 | tee "build/logs/store-$SET.log"
