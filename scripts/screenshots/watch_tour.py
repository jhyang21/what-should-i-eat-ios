"""Runs the tour's xcodebuild, copies its output to stdout and a log file,
and stops it when no test step comes in time (DesignDoc.md, section 9).

XCTest prints a step line (`t = 12.34s ...`) for every step it takes. When
none comes for SILENCE_LIMIT seconds before the test case ends, the run is
hung: run 49073425243 waited 2461 s on one app launch before XCTest gave up.
The script then stops the xcodebuild it started and exits 1 well before the
step limit, so the job's uploads still run. Its message names the tour
state it was in (the tour runs each state as a top-level activity named
after it) and the last step inside it; before the first step, when
xcodebuild's own setup is what went quiet, it names the setup phase that
held the longest wait instead.
After the test case ends, xcodebuild writes the result bundle and prints
no steps; if its output is still open END_LIMIT seconds later, the script
stops waiting. If xcodebuild has exited
(a child holds the pipe), its status stands; if not, the bundle did not
close: the script stops xcodebuild and exits 1, and its message gives the
test case's verdict, so a passed tour with a hung bundle says so.

With --udid and --stall-dir it records the host's and the simulator's
state (stall_capture.py) before it stops a hung xcodebuild, since the
result bundle does not keep the simulator's own log. At the start of every
tour state it adds a line with the host's load and free memory, so a
stalled run and a clean one can be compared.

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

# -I leaves the script's folder off the path.
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import stall_capture  # noqa: E402
from lint_design import tour_state_names  # noqa: E402

# Seconds without a step line before the tour counts as hung. The evidence,
# owner and change condition are in DesignDoc.md, section 9.
SILENCE_LIMIT = 300.0

# Seconds of simulator log the stall capture keeps from before the silence
# began, so the log shows the last step that answered. Owner: design
# module; raise it if a stall's simulator-log file starts after that step.
LOG_LEAD = 60.0

STEP = re.compile(r"^\s*t =\s+(\S+)s( +)(\S.*)$")
# A skipped case ends too; run 49080437058 printed "Test Case
# '-[WhatShouldIEatUITests.ScreenshotTour testTour]' skipped (0.262 seconds)."
CASE_ENDED = re.compile(r"^Test Case '.*' (passed|failed|skipped) \(")
# Before the first step xcodebuild names its phases on lines of their own,
# such as "Resolve Package Graph" and "Writing result bundle at path:";
# its warnings carry more than words on the line.
PHASE = re.compile(r"^[A-Z][A-Za-z ]*[a-z]:?$")
# The test runner's first line once it has started, before its first step.
RUNNER_STARTED = re.compile(r"-Runner\[\d+:\d+\] .*Running tests\.\.\.$")
# Seconds the output may stay open after the test case ends, while
# xcodebuild writes the result bundle and prints nothing. Like the silence
# limit it is four times the longest normal wait: the bundle took 100 s
# after a failed tour (run 49073425243). Owner: design module. Raise it only
# with a run whose bundle took longer and then closed, never to let a hung
# bundle pass.
END_LIMIT = 400.0
# Seconds xcodebuild gets after SIGTERM before SIGKILL, to finish the result
# bundle the error points to. Apart from END_LIMIT on purpose: END_LIMIT
# decides whether a healthy run fails, so it takes the four-times margin;
# this grace acts only on a run already being stopped, where a short one at
# worst cuts the bundle short and a long one only delays the failure. It is
# 1.5 times the 100 s write of run 49073425243. Owner: design module; raise
# it if a stopped run's bundle comes out cut short.
STOP_GRACE = 150.0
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
        self.last, self.state, self.step, self.ended, self.verdict = now, None, None, None, None
        # The last step at any depth: inside a state, what the tour was doing.
        self.inner = None
        # For a stop before the first step (`before_first_step`): when
        # xcodebuild started, when it last printed, its current phase, its
        # longest wait between lines and the phase that wait fell in, and
        # when the test runner started.
        self.started, self.said, self.phase, self.wait, self.runner = now, now, None, (0.0, None), None

    def feed(self, line, now):
        match = STEP.match(line)
        self.setup(line, now)
        if match:
            self.last = now
            self.inner = match.group(3).strip()
            if match.group(2) == " ":
                self.step = match.group(3).strip()
                if self.step in self.states:
                    self.state = self.step
        elif (ended := CASE_ENDED.match(line)) and self.ended is None:
            # xcodebuild then writes the result bundle, which logs no steps
            # and took 100 s for a failed tour.
            self.ended, self.verdict = now, ended.group(1)

    def setup(self, line, now):
        if now - self.said > self.wait[0]:
            self.wait = (now - self.said, self.phase)
        self.said = now
        text = line.strip()
        if PHASE.match(text):
            self.phase = text.rstrip(":")
        elif self.runner is None and RUNNER_STARTED.search(text):
            self.runner = now - self.started

    def before_first_step(self):
        """Where the time before the first step went: the longest wait
        between xcodebuild's lines, the last one counted up to the
        deadline, and the phase it fell in."""
        wait, phase = max(self.wait, (self.deadline() - self.said, self.phase), key=lambda wait: wait[0])
        where = f"in its phase '{phase}'" if phase else "before it named a phase"
        runner = ("; the test runner never started" if self.runner is None
                  else f"; the test runner started at {self.runner:.0f} s")
        return f"xcodebuild's longest wait, {wait:.0f} s, came {where}{runner}"

    def deadline(self):
        """When the watch stops the run: `limit` after the last step line
        until the test case ends, then `end_limit` after it ended."""
        return self.last + self.limit if self.ended is None else self.ended + self.end_limit

    def where(self):
        # Inside a state every step is nested, so the last top-level step is
        # the state's own name.
        if self.step in self.states:
            inside = f", at '{self.inner}'" if self.inner != self.step else ""
            return f"during '{self.step}'{inside}"
        if self.state:
            return f"after tour state '{self.state}', at '{self.step}'"
        return f"before the first tour state, at '{self.step}'"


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
    if silence.step is None:
        # The silence includes xcodebuild's own setup (job 151245140691
        # resolved packages for 224 s), so it names no simulator.
        return (f"::error::{name}: no test step came in the {silence.limit:g} s after xcodebuild started "
                f"({silence.before_first_step()}), so the tour stopped before the test runner's first "
                "step (DesignDoc.md, section 9).")
    return (f"::error::{name}: the simulator did not answer for {silence.limit:g} s "
            f"{silence.where()}, so the tour stopped there (DesignDoc.md, section 9).")


def end_outcome(name, silence, status, exited):
    """(exit status, message) when the output is still open `end_limit`
    after the test case ended. If xcodebuild had exited, it wrote the result
    bundle and a child holds the pipe: its own status stands. If the watch
    had to stop it, the bundle did not close, and the job fails with 1
    whatever the verdict, since the bundle is the run's evidence; the
    message keeps the verdict and the stopped status, so a passed tour does
    not read as a bare -15."""
    case = f"the test case {silence.verdict}"
    if exited:
        kind = "warning" if status == 0 else "error"
        return status, (f"::{kind}::{name}: {case} and xcodebuild exited {status}, but the output stayed open "
                        f"{silence.end_limit:g} s after the test case ended (a child held it), so the watch "
                        "stopped reading (DesignDoc.md, section 9).")
    return 1, (f"::error::{name}: {case}, but the result bundle did not close within {silence.end_limit:g} s "
               f"after it, so the watch stopped xcodebuild (it exited {status}) and fails the job: the bundle is "
               "the run's evidence (DesignDoc.md, section 9).")


def watch(command, log, name, limit=SILENCE_LIMIT, out=sys.stdout, states=None, timing=None, end_limit=END_LIMIT,
          on_stall=None, on_state=None):
    """Run `command` and return its exit status, or 1 after stopping it for
    silence or for a result bundle still open `end_limit` seconds past the
    test case's end (end_outcome). With `timing`, write the run's seconds
    there however it ends. `on_stall`, if given, runs on a silence stop
    before the stop, while the hang can still be seen, and returns lines
    for the log. `on_state`, if given, runs as each tour state starts and
    returns a line for the log."""
    states = tour_state_names() if states is None else states
    started = time.monotonic()
    times = StateTimes(states)
    try:
        return follow(command, log, name, limit, out, Silence(states, limit, started, end_limit), times, on_stall,
                      on_state)
    finally:
        if timing:
            Path(timing).parent.mkdir(parents=True, exist_ok=True)
            Path(timing).write_text(json.dumps({"seconds": round(time.monotonic() - started, 1),
                                                "states": times.finish()}, indent=2) + "\n", encoding="utf-8")


def follow(command, log, name, limit, out, silence, times, on_stall=None, on_state=None):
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
                exited = proc.poll() is not None
                if silence.ended is None and on_stall and not exited:
                    # A capture that fails must not keep xcodebuild running
                    # or lose the stop's message.
                    try:
                        captured = on_stall()
                    except Exception as error:
                        captured = [f"{name}: the stall capture failed: {error!r}"]
                    for text in captured:
                        copy(text + "\n")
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
                    status, text = end_outcome(name, silence, proc.returncode, exited)
                for stream in (out, sink):
                    print(text, file=stream, flush=True)
                return status
            if line is None:
                return proc.wait()
            copy(line)
            state = silence.state
            silence.feed(line, time.monotonic())
            times.feed(line)
            if on_state and silence.state != state:
                try:
                    host = on_state()
                except Exception as error:  # the watch must outlive its diagnostics
                    host = f"not recorded ({error!r})"
                copy(f"{name}: host at the start of '{silence.state}': {host}\n")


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
    parser.add_argument("--udid", help="the simulator, for the stall capture")
    parser.add_argument("--stall-dir", help="folder that gets the stall capture (stall_capture.py)")
    parser.add_argument("command", nargs=argparse.REMAINDER, help="-- then the command")
    args = parser.parse_args(argv)
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        parser.error("no command after --")
    if bool(args.udid) != bool(args.stall_dir):
        parser.error("--udid and --stall-dir go together")
    on_stall = None
    if args.udid and args.stall_dir:
        def on_stall():
            problems = stall_capture.capture(args.udid, args.stall_dir, SILENCE_LIMIT + LOG_LEAD)
            return [f"{args.name}: the simulator's state while hung is in {args.stall_dir}"] + [
                f"{args.name}: stall capture: {problem}" for problem in problems]
    return watch(command, args.log, args.name, timing=args.timing, on_stall=on_stall,
                 on_state=stall_capture.host_now)


if __name__ == "__main__":
    sys.exit(main())
