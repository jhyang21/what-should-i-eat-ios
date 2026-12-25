#!/usr/bin/env python3
"""Refuse a hand-made wait in the Swift tests: a `for`, `while` or `repeat` loop whose body
awaits `Task.yield()` (a spin), anywhere, or calls a `.sleep(` (a poll: `Task.sleep`,
`Task<Never, Never>.sleep`, a clock's `sleep`) outside a file named `Wait.swift`. Every
`Wait.swift` must also hold the same bytes.

    python3 -I -B scripts/lint_test_waits.py

A spin holds a core at the test's priority and lends the task it waits for none, so on a
loaded runner a detached `.utility` task can wait minutes for a turn. `Task.yield()` also
ignores cancellation, so the spin runs on past the suite's time limit. A test waits through
its target's `Wait.until` instead (`AppTests/Wait.swift`,
`Packages/WSIEKit/Tests/WSIEFeaturesTests/Wait.swift`,
`Packages/WSIEKit/Tests/WSIEServicesTests/Wait.swift`): it sleeps between checks, so the
awaited task gets the core, the sleep throws once a time limit cancels the test, and a step
that never comes fails at the deadline with an issue that names it. The copies exist because
no test-support target is shared by the kit's test targets and the app tests; keeping them
the same keeps one interval and one default deadline.

Outside the rule: a loop of `await Task.detached {}.value` (the `poolTurns` loops in
`AppTests/AppEnvironmentTests.swift`, the `settleTurns` loops in
`Packages/WSIEKit/Tests/WSIEFeaturesTests/Shell/AppShellTests.swift`), which gives the pool
turns to show that a step does not happen, something `Wait.until` cannot show.

Not caught: a poll by other means (a timer, a free `sleep()` or `usleep()` call, a recursive
function). Flagged though not a spin: a `Task.yield()` inside a closure that a loop only
creates, such as `for x in xs { Task { await Task.yield() } }`; no test does that today. The
blanking of comments and strings does not handle raw strings (`#"..."#`) or a quoted string
inside `\\(...)`; neither holds a loop in the tests today.

Reads every .swift file under ROOTS; prints one `path:line:` per finding and exits 1 if any.
Standard library only.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ROOTS = ("AppTests", "Packages/WSIEKit/Tests")
# The one file name in a test target allowed to poll with a sleep.
WAIT_FILE = "Wait.swift"

YIELD = re.compile(r"\bTask\s*\.\s*yield\s*\(\s*\)")
SLEEP = re.compile(r"\.\s*sleep\s*\(")
# A loop keyword; `for` followed by `:` is an argument label, as in `sleep(for:)`.
LOOP = re.compile(r"\b(for|while|repeat)\b(?!\s*:)")
TRAILING_WHILE = re.compile(r"\s*while\b")
# Comments and string literals, each replaced by spaces of the same shape so offsets and
# line numbers hold. Multi-line strings first, so their quotes are not read as one-line
# ones.
NOISE = re.compile(r'"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*[\s\S]*?\*/')


def blank(text):
    return NOISE.sub(lambda m: re.sub(r"[^\n]", " ", m.group()), text)


def body_start(code, start):
    """Offset of the loop body's `{`: the first one outside parentheses and brackets, since
    a closure in a loop condition must sit inside them. -1 if none, or if a `)` or `]` closes
    a list the keyword sits in, as with an argument label (`f(for x: T)`) or `repeat each T`."""
    depth = 0
    for i in range(start, len(code)):
        if code[i] in "([":
            depth += 1
        elif code[i] in ")]":
            depth -= 1
            if depth < 0:
                return -1
        elif code[i] == "{" and depth == 0:
            return i
    return -1


def body_end(code, start):
    """Offset just past the `}` that closes the `{` at `start`, or len(code)."""
    depth = 0
    for i in range(start, len(code)):
        if code[i] == "{":
            depth += 1
        elif code[i] == "}":
            depth -= 1
            if depth == 0:
                return i + 1
    return len(code)


def loops_awaiting(text, call):
    """Line numbers of each loop whose body holds `call` (a compiled pattern)."""
    code = blank(text)
    found = []
    # The `while` that ends a `repeat { } while` loop is not a loop of its own.
    trailing = set()
    for loop in LOOP.finditer(code):
        if loop.start() in trailing:
            continue
        start = body_start(code, loop.end())
        if start < 0:
            continue
        end = body_end(code, start)
        if loop.group(1) == "repeat":
            after = TRAILING_WHILE.match(code, end)
            if after:
                trailing.add(after.end() - len("while"))
        if call.search(code, start, end):
            found.append(code.count("\n", 0, loop.start()) + 1)
    return found


def spins(text):
    """Line numbers of each loop whose body awaits `Task.yield()`."""
    return loops_awaiting(text, YIELD)


def polls(text):
    """Line numbers of each loop whose body calls a `.sleep(`."""
    return loops_awaiting(text, SLEEP)


def main(root=ROOT, roots=ROOTS):
    failures = 0
    waits = {}
    for folder in roots:
        for path in sorted((root / folder).rglob("*.swift")):
            text = path.read_text(encoding="utf-8")
            name = path.relative_to(root).as_posix()
            for line in spins(text):
                failures += 1
                print(f"{name}:{line}: a loop awaits Task.yield(); use this target's "
                      "Wait.until (scripts/lint_test_waits.py says why)")
            if path.name == WAIT_FILE:
                waits[name] = path.read_bytes()
                continue
            for line in polls(text):
                failures += 1
                print(f"{name}:{line}: a loop polls with a sleep; use this target's "
                      "Wait.until (scripts/lint_test_waits.py says why)")
    if len(set(waits.values())) > 1:
        first = next(iter(waits))
        for name, data in waits.items():
            if data != waits[first]:
                failures += 1
                print(f"{name}:1: differs from {first}; every {WAIT_FILE} holds the same bytes")
    if failures:
        print(f"{failures} finding(s)")
        return 1
    print("no yield or sleep loops in the Swift tests")
    return 0


if __name__ == "__main__":
    sys.exit(main())
