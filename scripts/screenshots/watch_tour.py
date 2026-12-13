"""Runs the tour's xcodebuild, copies its output to stdout and a log file,
and stops it when the simulator stops answering (DesignDoc.md, section 9).

XCTest prints a step line (`t = 12.34s ...`) for every step it takes. When
none comes for SILENCE_LIMIT seconds before the test case ends, the
simulator has stopped answering: run 49073425243 waited 2461 s on one app
launch before XCTest gave up. The script then stops the xcodebuild it
started, names the tour state it was in (the tour runs each state as a
top-level activity named after it), and exits 1 well before the step limit,
so the job's uploads still run.

    python3 watch_tour.py --name small-default --log build/logs/x.log -- xcodebuild ...
"""

import argparse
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
CASE_ENDED = re.compile(r"^Test Case '.*' (passed|failed)")
# Time xcodebuild gets after SIGTERM before SIGKILL, to finish the result
# bundle the error points to: writing it took 100 s after a failed tour
# (run 49073425243). Owner: design module; raise it if a stopped run's
# bundle comes out cut short.
STOP_GRACE = 150.0


class Silence:
    """Reads the tour's output line by line and says when it has gone quiet
    too long, and in which state. Times are seconds on any one clock."""

    def __init__(self, states, limit, now):
        self.states, self.limit = states, limit
        self.last, self.state, self.step, self.armed = now, None, None, True

    def feed(self, line, now):
        match = STEP.match(line)
        if match:
            self.last = now
            if match.group(2) == " ":
                self.step = match.group(3).strip()
                if self.step in self.states:
                    self.state = self.step
        elif CASE_ENDED.match(line):
            # xcodebuild then writes the result bundle, which logs no steps
            # and took 100 s for a failed tour.
            self.armed = False

    def deadline(self):
        """When the silence runs out, or None once the test case has ended."""
        return self.last + self.limit if self.armed else None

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


def message(name, silence):
    return (f"::error::{name}: the simulator did not answer for {silence.limit:g} s "
            f"{silence.where()}, so the tour stopped there (DesignDoc.md, section 9).")


def watch(command, log, name, limit=SILENCE_LIMIT, out=sys.stdout, states=None):
    """Run `command` and return its exit status, or 1 after stopping it for
    silence."""
    silence = Silence(tour_state_names() if states is None else states, limit, time.monotonic())
    proc = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, encoding="utf-8", errors="replace")
    lines = queue.Queue()

    def read():
        with proc.stdout:
            for line in proc.stdout:
                lines.put(line)
        lines.put(None)

    threading.Thread(target=read, daemon=True).start()
    with open(log, "w", encoding="utf-8") as sink:
        while True:
            deadline = silence.deadline()
            wait = None if deadline is None else max(0.0, deadline - time.monotonic())
            try:
                line = lines.get(timeout=wait)
            except queue.Empty:
                stop(proc)
                for stream in (out, sink):
                    print(message(name, silence), file=stream, flush=True)
                return 1
            if line is None:
                return proc.wait()
            out.write(line)
            out.flush()
            sink.write(line)
            silence.feed(line, time.monotonic())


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
    parser.add_argument("command", nargs=argparse.REMAINDER, help="-- then the command")
    args = parser.parse_args(argv)
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        parser.error("no command after --")
    return watch(command, args.log, args.name)


if __name__ == "__main__":
    sys.exit(main())
