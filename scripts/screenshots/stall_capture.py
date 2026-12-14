"""Records the host's and the simulator's state while the tour is hung,
before watch_tour.py stops xcodebuild. The hangs so far sat in the
simulator's app launch, whose log the result bundle does not keep
(DesignDoc.md, section 9).

Every command runs at once, each in its own file under --out, and each is
stopped after LIMIT seconds: a simctl call that hangs too is itself a
finding, and the file says so.

    python3 stall_capture.py --udid <udid> --out build/logs/stall-large-light --last 360
    python3 stall_capture.py --udid <udid> --out build/logs/stall-check --last 10 --check

With --check it exits 1 when a command fails or runs out of time; the tour
runs it before every tour so a broken capture shows before a stall needs it.
"""

import argparse
import subprocess
import sys
import threading
import time
from pathlib import Path

# Seconds every command together gets. The simulator log of six minutes is
# the slow one. Owner: design module; raise it when a stall's
# simulator-log file (stall-<config>, not stall-check-<config>, whose log
# is 10 s) says it ran out of time.
LIMIT = 120.0


def commands(udid, last):
    """(file name, command) for each record. `last` is the seconds of
    simulator log to keep."""
    return [
        ("host-processes", ["ps", "-axo", "pid,ppid,stat,pcpu,pmem,etime,command"]),
        ("host-memory", ["vm_stat"]),
        ("host-load", ["sysctl", "vm.loadavg", "hw.memsize", "hw.ncpu"]),
        ("host-disk", ["df", "-h"]),
        ("simulators", ["xcrun", "simctl", "list", "devices"]),
        ("simulator-jobs", ["xcrun", "simctl", "spawn", udid, "launchctl", "list"]),
        ("simulator-log", ["xcrun", "simctl", "spawn", udid, "log", "show", "--last", f"{int(last)}s",
                           "--style", "compact", "--info"]),
        ("coresimulator-sample", ["sample", "CoreSimulatorService", "5"]),
    ]


def run_one(name, command, out, deadline, problems):
    try:
        record(name, command, out, deadline, problems)
    except Exception as error:  # a record that could not be written still counts
        problems.append(f"{name}: {error}")


def record(name, command, out, deadline, problems):
    began = time.monotonic()
    path = out / f"{name}.txt"
    with open(path, "w", encoding="utf-8", errors="replace") as sink:
        sink.write(f"$ {' '.join(command)}\n\n")
        sink.flush()
        try:
            proc = subprocess.Popen(command, stdout=sink, stderr=subprocess.STDOUT)
        except OSError as error:
            sink.write(f"\ncould not start: {error}\n")
            problems.append(f"{name}: could not start ({error})")
            return
        try:
            status = proc.wait(timeout=max(0.0, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            sink.write(f"\ndid not finish in {LIMIT:g} s; stopped\n")
            problems.append(f"{name}: did not finish in {LIMIT:g} s")
            return
        sink.write(f"\nexit {status} after {time.monotonic() - began:.1f} s\n")
        if status != 0:
            problems.append(f"{name}: exited {status}")


def capture(udid, out, last, command_list=None):
    """Runs every command at once and returns the problems, empty when each
    exited 0 in time."""
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    deadline = time.monotonic() + LIMIT
    problems = []
    threads = [threading.Thread(target=run_one, args=(name, command, out, deadline, problems))
               for name, command in (command_list or commands(udid, last))]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    return sorted(problems)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--udid", required=True)
    parser.add_argument("--out", required=True, help="folder that gets one file per record")
    parser.add_argument("--last", type=float, required=True, help="seconds of simulator log to keep")
    parser.add_argument("--check", action="store_true", help="exit 1 when a record failed")
    args = parser.parse_args(argv)
    problems = capture(args.udid, args.out, args.last)
    for problem in problems:
        print(f"{'::error::' if args.check else ''}stall capture: {problem} (see {args.out})")
    return 1 if args.check and problems else 0


if __name__ == "__main__":
    sys.exit(main())
