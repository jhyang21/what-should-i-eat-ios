#!/usr/bin/env python3
"""Refuse a WSIEFeatures test outside `MainActorTests` that may run on the main actor.

    python3 -I -B scripts/lint_main_actor_tests.py

Swift Testing starts tests in parallel, and a test's time limit counts its wait for the main
actor. So a main-actor test of a few milliseconds can report, and fail on, the time of the
whole bundle. `MainActorTests` is `.serialized`, which its nested suites inherit: a test in
it starts once the one before has ended.

The rule, over every .swift file under TESTS:
- each `@Test` sits in `MainActorTests` (its declaration or an extension of it), or says that
  it is off the main actor: `nonisolated` on the test, or on the nearest type or extension
  around it, or an actor as that type. A test that is neither is a finding even if it is not
  on the main actor: isolation can come from an extension, a conformance or a build setting
  that this does not read;
- `MainActorTests` is declared once, `.serialized`, and sets no `.timeLimit`, since the
  shortest limit that applies wins;
- each file's braces balance once comments and strings are blanked. The blanking is
  lint_test_waits.py's and cannot read a raw string or a quoted string inside `\\(...)`; a
  brace left over from one would hide the tests after it.

Not caught: a `nonisolated` test that waits for the main actor in its body (`WaitTests` does,
on purpose). Flagged though off the main actor: a test in a `nonisolated` type with a
`@MainActor` closure in its own or the type's attributes, or whose type has a name in
backticks or attributes with parentheses more than three deep.

Prints one `path:line:` per finding and exits 1 if any. Standard library only.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

from lint_test_waits import blank, body_end, body_start  # noqa: E402

TESTS = "Packages/WSIEKit/Tests/WSIEFeaturesTests"
PARENT = "MainActorTests"

ATTRIBUTE = r"@[\w.]+(?:\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))?"
MODIFIERS = rf"(?:(?:{ATTRIBUTE}|\b(?:nonisolated|public|internal|package|private|fileprivate|final|static|indirect))\s+)*"
TYPE = re.compile(rf"({MODIFIERS})\b(struct|class|enum|actor|extension)\s+([\w.]+)")
TEST = re.compile(r"@(?:Testing\.)?Test\b")
FUNC = re.compile(r"\bfunc\b")
MODIFIERS_AT_END = re.compile(rf"{MODIFIERS}$")
MAIN_ACTOR = re.compile(r"@(?:Swift\.)?MainActor\b")
NONISOLATED = re.compile(r"\bnonisolated\b")


def types(code):
    """(start, end, modifiers, keyword, name) of each type and extension with a body."""
    found = []
    for match in TYPE.finditer(code):
        start = body_start(code, match.end())
        if start >= 0:
            found.append((start, body_end(code, start), match[1], match[2], match[3]))
    return found


def in_parent(around):
    """Whether one of the types is `MainActorTests`, or an extension of it or of a type in it.
    Any, not the outermost: `import struct` reads as a type that takes the next body."""
    return any(kind[4].split(".")[0] == PARENT for kind in around)


def off_main_actor(around, own):
    """Whether the test's own modifiers, or else its nearest type, say it is not on the main actor."""
    if MAIN_ACTOR.search(own):
        return False
    if NONISOLATED.search(own):
        return True
    if not around:
        return False
    _, _, modifiers, keyword, _ = around[-1]
    return keyword == "actor" or bool(NONISOLATED.search(modifiers))


def outside(text):
    """Line numbers of each `@Test` that is neither in the parent nor `nonisolated`."""
    code = blank(text)
    kinds = types(code)
    found = []
    for test in TEST.finditer(code):
        around = [kind for kind in kinds if kind[0] < test.start() < kind[1]]
        func = FUNC.search(code, test.end())
        after_last_member = max(code.rfind(end, 0, test.start()) for end in "{};") + 1
        before = MODIFIERS_AT_END.search(code, after_last_member, test.start())[0]
        own = before + code[test.end():func.start() if func else len(code)]
        if not in_parent(around) and not off_main_actor(around, own):
            found.append(code.count("\n", 0, test.start()) + 1)
    return found


def balanced(text):
    code = blank(text)
    return code.count("{") == code.count("}")


def parents(text):
    """(line, modifiers) of each declaration of the parent, not its extensions."""
    code = blank(text)
    return [(code.count("\n", 0, start) + 1, modifiers)
            for start, _, modifiers, keyword, name in types(code)
            if name == PARENT and keyword != "extension"]


def main(root=ROOT):
    failures = []
    declared = []
    for path in sorted((root / TESTS).rglob("*.swift")):
        text = path.read_text(encoding="utf-8")
        name = path.relative_to(root).as_posix()
        failures += [f"{name}:{line}: a test outside {PARENT}; put it in `extension {PARENT}`, or mark the "
                     "test, or its nearest type or extension, `nonisolated` if it needs no main actor (scripts/lint_main_actor_tests.py says why)"
                     for line in outside(text)]
        if not balanced(text):
            failures.append(f"{name}:1: its braces do not balance once strings are blanked, so a test could be "
                            "missed; write the brace in the string another way")
        declared += [(f"{name}:{line}", modifiers) for line, modifiers in parents(text)]
    if len(declared) != 1:
        failures.append(f"{TESTS}:1: {PARENT} is declared {len(declared)} times, not once")
    for place, modifiers in declared:
        if not re.search(r"\.serialized\b", modifiers):
            failures.append(f"{place}: {PARENT} is not `.serialized`, so its tests queue for the main actor")
        if re.search(r"\.timeLimit\b", modifiers):
            failures.append(f"{place}: {PARENT} sets a time limit, which cuts a suite that sets a longer one")
    if failures:
        print("\n".join(failures))
        print(f"{len(failures)} finding(s)")
        return 1
    print(f"every main-actor feature test is in {PARENT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
