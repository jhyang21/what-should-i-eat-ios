#!/usr/bin/env python3
"""Fail when the Mac build log warns that code in UITests/ uses the main
actor from outside it. Swift only warns today and may make it an error.

  python3 -I -B scripts/ci/check_ui_test_isolation.py build/logs/app-build.log

UITests/ is compiled only on a Mac, so the `macos` job runs this on its build
log. A log that shows no UITests/ file being compiled is an error, never a
pass. The job runs it after its tests, so a warning does not hide their
results. Tests: scripts/tests/test_check_ui_test_isolation.py.
"""

import re
import sys
from pathlib import Path

COMPILED = re.compile(r"\bSwiftCompile\b.*/UITests/\S+\.swift\b")
WARNING = re.compile(r"/(UITests/\S+\.swift):(\d+):(\d+): warning: (.*\bmain ?actor\b.*)", re.IGNORECASE)


def problems(log):
    """One line for each distinct warning, in the log's order."""
    if not COMPILED.search(log):
        return ["the log shows no UITests/ file being compiled, so it proves nothing"]
    found = dict.fromkeys(hit.groups() for hit in WARNING.finditer(log))
    return [f"{path}:{line}:{column}: {message}; put the code on the main actor"
            for path, line, column, message in found]


def main(argv):
    if len(argv) != 1:
        print("usage: check_ui_test_isolation.py <build log>", file=sys.stderr)
        return 2
    try:
        log = Path(argv[0]).read_text(encoding="utf-8", errors="replace")
    except OSError as error:
        print(f"::error::cannot read the build log: {error}", file=sys.stderr)
        return 1
    found = problems(log)
    for problem in found:
        print(f"::error::{problem}", file=sys.stderr)
    if not found:
        print("UITests/: no main-actor warning in the build log")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
