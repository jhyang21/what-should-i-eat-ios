#!/usr/bin/env bash
# Runs the screenshot tour once, for one configuration, on a freshly
# booted simulator (one configuration per job). Called by
# .github/workflows/screenshots.yml, which unpacks the products its `build`
# job built.
#
#   UDID        simulator to run on
#   CONFIG      output subfolder, e.g. large-dark
#   APPEARANCE  light or dark
#   TEXT_SIZE   UIContentSizeCategory raw value, empty for the default size
#   ONLY        comma-separated state names, empty for every state
#   SHARD       k-of-n to run shard k of n (TourAudit/TourShard.swift),
#               empty for the whole tour
#   TOUR_OUT    host folder the tour writes into
#   DERIVED_DATA  holds the unpacked Build/Products; the tour runs from the
#                 one .xctestrun file there
#   SIM_LOG_ONLY_ON_STALL  "on": the check before the tour skips the
#                 simulator's log, so only a stall reads it (DesignDoc.md,
#                 section 9); anything else reads it as before
#   SIM_BOOTED_AT  Unix seconds when the boot step began; a capture's host
#                 log reaches back to it
#   AUDIT_TEXT_LOG  "on": while the tour runs, the audit's own log lines
#                 that quote text it reports as inaccessible go to
#                 build/logs/audit-text-<name>.log (docs/app-spec.md, 7.5);
#                 anything else keeps no such file. A failure there warns and
#                 never fails the job
#
# The tour also gets the Xcode version this runner selected, so it can fail
# when an audit exemption was probed on another (AuditPolicy.xcodeProblems).
#
# xcodebuild passes TEST_RUNNER_<NAME> to the test runner as <NAME>, which
# is how ScreenshotTour.swift sees WSIE_TOUR_*.
set -euo pipefail

: "${UDID:?}" "${CONFIG:?}" "${APPEARANCE:?}" "${TOUR_OUT:?}" "${DERIVED_DATA:?}"

# Names carry the shard, as the tour's own files do.
NAME="$CONFIG${SHARD:+-$SHARD}"

# A simulator that shut down before the tour (run 49211831478, small-ax3
# 2-of-2; run 49420479748, large-light and large-dark 2-of-2) gets a
# capture of the host's CoreSimulator log back to the boot, then a second
# boot; the tour goes on if that leaves it Booted, and the note tells the
# contact sheet. Without this the first simctl call failed with no record
# of why. --last sets the host log's own window, as in the check below;
# SIM_BOOTED_AT adds a second record back to the boot.
python3 -I -B scripts/screenshots/stall_capture.py --udid "$UDID" \
  --out "build/logs/not-booted-$NAME" --last 360 --require-booted \
  --note "$TOUR_OUT/$CONFIG/rebooted${SHARD:+.$SHARD}.txt"

# A fixed status bar keeps screens comparable run to run.
xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi \
  --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 \
  --batteryState charged --batteryLevel 100
xcrun simctl ui "$UDID" appearance "$APPEARANCE"
mkdir -p "$TOUR_OUT" build/logs build/results

XCODE=$(xcodebuild -version | awk 'NR == 1 { print $2 }')
BASELINE="$TOUR_OUT/$CONFIG/baseline${SHARD:+.$SHARD}.json"
TIMING="$TOUR_OUT/$CONFIG/timing${SHARD:+.$SHARD}.json"

# Run from the .xctestrun file, not -project/-scheme: opening the project
# resolves the package graph again (DesignDoc.md, section 9).
XCTESTRUN=$(find "$DERIVED_DATA/Build/Products" -maxdepth 1 -name '*.xctestrun' 2>/dev/null || true)
found=$(printf '%s' "$XCTESTRUN" | grep -c . || true)
if [ "$found" -ne 1 ]; then
  echo "::error::$NAME: expected one .xctestrun in $DERIVED_DATA/Build/Products, found $found."
  exit 1
fi

# Whether the scheme's captureScreenshotsAutomatically: false (project.yml)
# reached the .xctestrun file: its capture and attachment keys, if any.
echo "xctestrun capture settings:"
plutil -convert json -o - "$XCTESTRUN" | python3 -I -B -c '
import json, sys
def walk(node, path):
    if isinstance(node, dict):
        for key, value in node.items():
            walk(value, path + [key])
    elif isinstance(node, list):
        for index, value in enumerate(node):
            walk(value, path + [str(index)])
    elif any(word in path[-1].lower() for word in ("capture", "attachment", "screenshot", "recording")):
        print("  " + "/".join(path) + " = " + str(node))
walk(json.load(sys.stdin), [])
' || echo "::warning::$NAME: could not read the capture settings from $XCTESTRUN"

# The stall capture runs when the tour hangs (watch_tour.py). Run it once
# here, on the same log window (watch_tour.py's SILENCE_LIMIT + LOG_LEAD),
# so a command that no longer works on this runner shows now, as a
# warning, not when a stall needs it, and the log's time is measured
# (DesignDoc.md, section 9). With SIM_LOG_ONLY_ON_STALL on it skips the
# simulator's log.
SIM_LOG_FLAG=""
if [ "${SIM_LOG_ONLY_ON_STALL:-off}" = on ]; then SIM_LOG_FLAG="--no-sim-log"; fi
python3 -I -B scripts/screenshots/stall_capture.py --udid "$UDID" \
  --out "build/logs/stall-check-$NAME" --last 360 --check $SIM_LOG_FLAG

if [ "${AUDIT_TEXT_LOG:-off}" = on ]; then
  AUDIT_LOG="build/logs/audit-text-$NAME.log"
  xcrun simctl spawn "$UDID" log stream --level debug --style compact \
    --predicate 'eventMessage CONTAINS "Reporting the following feature as inaccessible"' \
    > "$AUDIT_LOG" 2>&1 &
  AUDIT_LOG_PID=$!
  stop_audit_log() {
    kill "$AUDIT_LOG_PID" 2>/dev/null \
      || echo "::warning::$NAME: the audit log stream ended before the tour, so $AUDIT_LOG may be short"
  }
  trap stop_audit_log EXIT
fi

# watch_tour.py copies the output to the log, stops the run when no test
# step comes in time (DesignDoc.md, section 9), and writes the run's
# seconds for the contact sheet (section 10, Workflow).
status=0
TEST_RUNNER_WSIE_TOUR_XCODE="$XCODE" \
TEST_RUNNER_WSIE_TOUR_OUT="$TOUR_OUT" \
TEST_RUNNER_WSIE_TOUR_CONFIG="$CONFIG" \
TEST_RUNNER_WSIE_TOUR_TEXT_SIZE="${TEXT_SIZE:-}" \
TEST_RUNNER_WSIE_TOUR_ONLY="${ONLY:-}" \
TEST_RUNNER_WSIE_TOUR_SHARD="${SHARD:-}" \
python3 -I -B scripts/screenshots/watch_tour.py --name "$NAME" --log "build/logs/tour-$NAME.log" --timing "$TIMING" \
  --udid "$UDID" --stall-dir "build/logs/stall-$NAME" -- \
xcodebuild test-without-building \
  -xctestrun "$XCTESTRUN" \
  -destination "platform=iOS Simulator,id=$UDID" \
  -resultBundlePath "build/results/tour-$NAME.xcresult" \
  -only-testing:WhatShouldIEatUITests/ScreenshotTour/testTour \
  || status=$?

# A skipped tour (the variables did not reach the runner) passes in
# xcodebuild but writes nothing. Treat that as a failure. The baseline file,
# not a screenshot, is the sign: a shard of a part run may have no state to
# visit, and the tour writes it after the last state.
if [ ! -f "$BASELINE" ]; then
  echo "::error::$NAME: the tour wrote no $BASELINE (skipped, stopped early, or the runner could not write there; see the result bundle's attachments)."
  exit 1
fi
count=$(find "$TOUR_OUT/$CONFIG" -name '*.png' 2>/dev/null | wc -l | tr -d ' ')
echo "$NAME: $count screenshots" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
exit "$status"
