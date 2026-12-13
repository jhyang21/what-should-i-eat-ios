"""Runs the tour's xcodebuild, copies its output to stdout and a log file,
and stops it when the simulator stops answering (DesignDoc.md, section 9).

XCTest prints a step line (`t = 12.34s ...`) for every step it takes. When
none comes for SILENCE_LIMIT seconds before the test case ends, the
simulator has stopped answering: run 49073425243 waited 2461 s on one app
launch before XCTest gave up. The script then stops the xcodebuild it
started, names the tour state it was in (the tour runs each state as a
top-level activity named after it), and exits 1 well before the step limit,
so the job's uploads still run. After the test case ends, xcodebuild writes
the result bundle and prints no steps; if its output is still open
END_LIMIT seconds later (a hung bundle, or a child holding the pipe), the
script stops xcodebuild and exits with its status.

With --timing it also writes the run's seconds, in all and per tour state,
which the contact sheet compares with UITests/TourWeights.json
(DesignDoc.md, section 10, Workflow).

    python3 watch_tour.py --name small-default --log build/logs/x.log \
        --timing build/tour/small-default/timing.json -- xcodebuild ...
"""

import argparse
import json
import math
import queue
import re
import subprocess
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from lint_design import tour_state_names  # noqa: E402

# Seconds without a step line before the tour counts as hung. The evidence,
# owner and change condition are in DesignDoc.md, section 9.
SILENCE_LIMIT = 300.0

STEP = re.compile(r"^\s*t =\s+(\S+)s( +)(\S.*)$")
# A skipped case ends too; run 49080437058 printed "Test Case
# '-[WhatShouldIEatUITests.ScreenshotTour testTour]' skipped (0.262 seconds)."
CASE_ENDED = re.compile(r"^Test Case '.*' (passed|failed|skipped) \(")
# Time xcodebuild gets after SIGTERM before SIGKILL, to finish the result
# bundle the error points to: writing it took 100 s after a failed tour
# (run 49073425243). Owner: design module; raise it if a stopped run's
# bundle comes out cut short.
STOP_GRACE = 150.0
# Time the output may stay open after the test case ends, for the same
# result bundle (100 s in run 49073425243). Owner: design module; raise it
# with STOP_GRACE.
END_LIMIT = STOP_GRACE
# Time the reader gets, after xcodebuild has stopped, to hand on what it
# printed in its grace period (the result bundle's path among it), so the
# lines reach stdout and the log before the error. The pipe closes when the
# process ends, so this only matters if a child of xcodebuild still holds
# it. Owner: design module; raise it if a stopped run's log ends before
# xcodebuild's last lines.
DRAIN_WAIT = 10.0


class Silence:
    """Reads the tour's output line by line and says when it has gone quiet
    too long, and in which state. Times are seconds on any one clock."""

    def __init__(self, states, limit, now, end_limit=END_LIMIT):
        self.states, self.limit, self.end_limit = states, limit, end_limit
        self.last, self.state, self.step, self.ended = now, None, None, None

    def feed(self, line, now):
        match = STEP.match(line)
        if match:
            self.last = now
            if match.group(2) == " ":
                self.step = match.group(3).strip()
                if self.step in self.states:
                    self.state = self.step
        elif CASE_ENDED.match(line) and self.ended is None:
            # xcodebuild then writes the result bundle, which logs no steps
            # and took 100 s for a failed tour.
            self.ended = now

    def deadline(self):
        """When the watch stops the run: `limit` after the last step line
        until the test case ends, then `end_limit` after it ended."""
        return self.last + self.limit if self.ended is None else self.ended + self.end_limit

    def where(self):
        # Inside a state every step is nested, so the last top-level step is
        # the state's own name.
        if self.step in self.states:
            return f"during '{self.step}'"
        if self.state:
            return f"after tour state '{self.state}', at '{self.step}'"
        if self.step:
            return f"before the first tour state, at '{self.step}'"
        return "before the test runner's first step"


class StateTimes:
    """Seconds per tour state on the test runner's clock (`t =`): a state
    runs from its own top-level step to the next top-level step. A state
    still open when the output ends runs to the last step line."""

    def __init__(self, states):
        self.states, self.seconds, self.open, self.latest = states, {}, None, None

    def feed(self, line):
        match = STEP.match(line)
        if not match:
            return
        try:
            at = float(match.group(1))
        except ValueError:
            return
        if not math.isfinite(at):
            return
        self.latest = at
        if match.group(2) == " ":
            self.close(at)
            step = match.group(3).strip()
            if step in self.states:
                self.open = (step, at)

    def close(self, at):
        if self.open:
            state, start = self.open
            self.seconds[state] = round(self.seconds.get(state, 0) + at - start, 1)
            self.open = None

    def finish(self):
        if self.latest is not None:
            self.close(self.latest)
        return self.seconds


def message(name, silence):
    return (f"::error::{name}: the simulator did not answer for {silence.limit:g} s "
            f"{silence.where()}, so the tour stopped there (DesignDoc.md, section 9).")


def end_message(name, silence, status):
    kind = "warning" if status == 0 else "error"
    return (f"::{kind}::{name}: the output stayed open {silence.end_limit:g} s after the test case ended, "
            f"so the watch stopped xcodebuild, which exited {status} (DesignDoc.md, section 9).")


def watch(command, log, name, limit=SILENCE_LIMIT, out=sys.stdout, states=None, timing=None, end_limit=END_LIMIT):
    """Run `command` and return its exit status, or 1 after stopping it for
    silence; after stopping it `end_limit` seconds past the test case's end,
    its own status. With `timing`, write the run's seconds there however it ends."""
    states = tour_state_names() if states is None else states
    started = time.monotonic()
    times = StateTimes(states)
    try:
        return follow(command, log, name, limit, out, Silence(states, limit, started, end_limit), times)
    finally:
        if timing:
            Path(timing).parent.mkdir(parents=True, exist_ok=True)
            Path(timing).write_text(json.dumps({"seconds": round(time.monotonic() - started, 1),
                                                "states": times.finish()}, indent=2) + "\n", encoding="utf-8")


def follow(command, log, name, limit, out, silence, times):
    proc = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, encoding="utf-8", errors="replace")
    lines = queue.Queue()

    def read():
        with proc.stdout:
            for line in proc.stdout:
                lines.put(line)
        lines.put(None)

    reader = threading.Thread(target=read, daemon=True)
    reader.start()
    with open(log, "w", encoding="utf-8") as sink:
        def copy(line):
            out.write(line)
            out.flush()
            sink.write(line)

        while True:
            try:
                line = lines.get(timeout=max(0.0, silence.deadline() - time.monotonic()))
            except queue.Empty:
                stop(proc)
                reader.join(DRAIN_WAIT)
                while True:
                    try:
                        line = lines.get_nowait()
                    except queue.Empty:
                        break
                    if line is not None:
                        copy(line)
                if silence.ended is None:
                    status, text = 1, message(name, silence)
                else:
                    status = proc.returncode
                    text = end_message(name, silence, status)
                for stream in (out, sink):
                    print(text, file=stream, flush=True)
                return status
            if line is None:
                return proc.wait()
            copy(line)
            silence.feed(line, time.monotonic())
            times.feed(line)


def stop(proc):
    """Stops the xcodebuild this script started, and nothing else."""
    proc.terminate()
    try:
        proc.wait(timeout=STOP_GRACE)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--name", required=True, help="the configuration, with its shard")
    parser.add_argument("--log", required=True, help="file that gets a copy of the output")
    parser.add_argument("--timing", help="file that gets the run's seconds, in all and per tour state")
    parser.add_argument("command", nargs=argparse.REMAINDER, help="-- then the command")
    args = parser.parse_args(argv)
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        parser.error("no command after --")
    return watch(command, args.log, args.name, timing=args.timing)


if __name__ == "__main__":
    sys.exit(main())
