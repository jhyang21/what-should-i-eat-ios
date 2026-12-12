#!/usr/bin/env python3
"""Decide whether a pull request touches only engine paths.

The list of engine paths is .github/engine-paths.txt (its header gives the
pattern rules). A pull request whose changed files all match it skips the
`macos` job in ci.yml. Anything else takes the full path: a push, a manual
run, a file off the list, an empty diff, or any error at all.

Two kinds of engine change still take the full path, because only the
macOS build can catch what they break (see the constants below):
- a line added or removed under Packages/WSIEKit/Sources/ that declares
  public API, which the macOS-only targets and the app import;
- a line added under Sources/ or Tests/ that names a CoreGraphics type
  (CG_TYPE). Foundation on Linux and Windows supplies CGRect, CGFloat and
  their operators; Foundation on Apple platforms does not.
Comments and string literals do not count. Other engine changes keep the
fast path.

  python3 -I -B scripts/ci/engine_only.py decide

`decide` writes `engine_only=true|false` to $GITHUB_OUTPUT and a note to
$GITHUB_STEP_SUMMARY (stdout when they are unset) and always exits 0. On a
pull request, actions/checkout puts HEAD on GitHub's merge commit, so
HEAD^1..HEAD is exactly what the pull request changes (fetch-depth: 2).

check_list() finds a fault if a target that Package.swift declares outside every `#if`
(the Foundation-only ones the `linux` job builds) is neither on the list
nor taken out by name (`!folder/**`, for one that the app or its tests
link), if the list reaches into a target declared inside an `#if`, or if it
names a folder that does not exist. scripts/ci/test_engine_only.py runs it
on the real list and Package.swift.
"""

import os
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
LIST_FILE = ".github/engine-paths.txt"
PACKAGE_DIR = "Packages/WSIEKit"
SHOWN_FILES = 30  # files listed in the job summary; the rest are counted
SOURCES_DIR = f"{PACKAGE_DIR}/Sources/"
TESTS_DIR = f"{PACKAGE_DIR}/Tests/"

# An added code line naming one of these compiles on Linux but may not on
# macOS without `import CoreGraphics`.
CG_TYPE = re.compile(r"\bCG[A-Z]\w+")

# A changed code line (comments and string literals removed) declares public
# API when it holds one of these. Always a keyword: any use counts.
PUBLIC_ACCESS = ("public",)
API_ATTRIBUTES = ("@inlinable", "@usableFromInline")
# Contextual keywords, also used as plain names (`func open()`, `let
# package`). They count when followed by `(set)`, by one of DECL_WORDS or an
# attribute, or by the end of the line.
CONTEXTUAL_ACCESS = ("package", "open")
DECL_WORDS = (
    "func", "var", "let", "class", "struct", "enum", "protocol", "actor",
    "typealias", "associatedtype", "init", "deinit", "subscript", "extension",
    "import", "case", "macro", "operator", "precedencegroup", "static",
    "final", "override", "convenience", "required", "mutating",
    "nonmutating", "nonisolated", "lazy", "weak", "unowned", "dynamic",
    "indirect", "distributed", "consuming", "borrowing", "prefix", "postfix",
    "infix", "package", "open", "internal", "fileprivate", "private",
)


def _word(w: str) -> str:
    return r"(?<![\w.`])" + re.escape(w) + r"(?![\w`])"


API_TOKEN = re.compile("|".join(
    [_word(w) for w in PUBLIC_ACCESS]
    + [re.escape(a) + r"(?![\w])" for a in API_ATTRIBUTES]
    + [_word(w) + r"(?:\s*\(\s*set\s*\)|\s+(?:@|(?:" + "|".join(DECL_WORDS) + r")\b)|\s*\Z)"
       for w in CONTEXTUAL_ACCESS]))


# --- Patterns ---------------------------------------------------------------

@dataclass(frozen=True)
class Pattern:
    text: str
    negated: bool
    regex: re.Pattern


def compile_pattern(line: str) -> Pattern:
    negated = line.startswith("!")
    body = line[1:] if negated else line
    if not body or body.startswith("/") or body.endswith("/"):
        raise ValueError(f"bad pattern {line!r}")
    out = []
    i = 0
    while i < len(body):
        if body.startswith("**", i):
            out.append(".*")
            i += 2
        elif body[i] == "*":
            out.append("[^/]*")
            i += 1
        elif body[i] == "?":
            out.append("[^/]")
            i += 1
        else:
            out.append(re.escape(body[i]))
            i += 1
    core = "".join(out)
    # No slash: a file name at any depth.
    regex = f"(?:.*/)?{core}" if "/" not in body else core
    return Pattern(line, negated, re.compile(regex + r"\Z"))


def parse_list(text: str) -> list[Pattern]:
    patterns = [compile_pattern(line.strip()) for line in text.splitlines()
                if line.strip() and not line.strip().startswith("#")]
    if not any(not p.negated for p in patterns):
        raise ValueError("the engine path list has no pattern")
    return patterns


def is_engine_path(path: str, patterns: list[Pattern]) -> bool:
    result = False
    for p in patterns:
        if p.regex.match(path):
            result = not p.negated
    return result


def literal_prefix(pattern: Pattern) -> str | None:
    """The folder a pattern starts in, or None for a file-name pattern."""
    body = pattern.text.lstrip("!")
    if "/" not in body:
        return None
    head = re.split(r"[*?]", body, maxsplit=1)[0]
    return head.rsplit("/", 1)[0] if "/" in head else ""


# --- Deciding ---------------------------------------------------------------

def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=REPO, check=True,
                          capture_output=True, text=True).stdout


def changed_files() -> list[str]:
    git("rev-parse", "--verify", "--quiet", "HEAD^2")  # fails unless a merge commit
    out = git("diff", "--no-renames", "--name-only", "-z", "HEAD^1", "HEAD")
    return [p for p in out.split("\0") if p]


def code_diff(paths: list[str]) -> str:
    # Bytes, so a lone CR stays inside its line; a file that is not UTF-8
    # raises, which means the full run.
    return subprocess.run(
        ["git", "--literal-pathspecs", "diff", "--no-renames", "--no-color",
         "--no-ext-diff", "--src-prefix=a/", "--dst-prefix=b/", "-U0",
         "HEAD^1", "HEAD", "--", *paths],
        cwd=REPO, check=True, capture_output=True).stdout.decode("utf-8")


def code_part(line: str) -> str:
    """A Swift line without its comments and string literals. When in doubt
    (a multi-line string delimiter) the rest of the line stays as code."""
    out = []
    i = 0
    while i < len(line):
        if line.startswith('"""', i):
            out.append(line[i:])
            break
        c = line[i]
        if c == '"':
            j = i + 1
            while j < len(line) and line[j] != '"':
                j += 2 if line[j] == "\\" else 1
            if j >= len(line):  # unclosed: keep it as code
                out.append(line[i:])
                break
            out.append('""')
            i = j + 1
        elif line.startswith("//", i):
            break
        elif line.startswith("/*", i):
            end = line.find("*/", i + 2)
            if end == -1:
                break
            out.append(" ")
            i = end + 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


HUNK = re.compile(r"@@ -\d+(?:,(\d+))? \+\d+(?:,(\d+))? @@")
FILE_HEADER = ("diff --git ", "index ", "--- ", "+++ ", "new file mode ",
               "deleted file mode ", "old mode ", "new mode ")


def full_run_lines(diff: str) -> list[str]:
    """Changed lines that need the macOS build, as `path: line (why)`: public
    API added or removed outside Tests/, a CoreGraphics type added anywhere.
    Raises ValueError on anything it cannot read."""
    found = []
    path = "?"
    old_left = new_left = 0
    lines = diff.split("\n")  # not splitlines(): a form feed is no line break
    if lines[-1] == "":
        lines.pop()
    for raw in lines:
        if old_left or new_left:
            sign, text = raw[:1], raw[1:]
            if sign == "-" and old_left:
                old_left -= 1
            elif sign == "+" and new_left:
                new_left -= 1
            elif sign == " " and old_left and new_left:
                old_left -= 1
                new_left -= 1
                continue
            elif raw.startswith("\\"):
                continue
            else:
                raise ValueError(f"unexpected line in a hunk of {path}: {raw[:60]!r}")
            code = code_part(text)
            if not path.startswith(TESTS_DIR) and API_TOKEN.search(code):
                found.append(f"{path}: {text.strip()} (public API)")
            elif sign == "+" and CG_TYPE.search(code):
                found.append(f"{path}: {text.strip()} (CoreGraphics type)")
            continue
        if raw.startswith("\\"):
            continue
        m = HUNK.match(raw)
        if m:
            old_left = 1 if m.group(1) is None else int(m.group(1))
            new_left = 1 if m.group(2) is None else int(m.group(2))
        elif raw.startswith("diff --git "):
            if '"' in raw:
                raise ValueError(f"quoted path in {raw[:80]!r}")
            path = raw.rsplit(" b/", 1)[-1]
        elif raw.startswith("Binary files ") or raw.startswith("GIT binary patch"):
            raise ValueError(f"binary change in {path}")
        elif not raw.startswith(FILE_HEADER):
            raise ValueError(f"unexpected line in the diff of {path}: {raw[:60]!r}")
    if old_left or new_left:
        raise ValueError(f"the diff of {path} ends inside a hunk")
    return found


def decide(event: str, read_files, read_diff, list_text: str) -> tuple[bool, str]:
    """(engine_only, Markdown note). Never raises."""
    try:
        if event != "pull_request":
            return False, f"Full run: `{event}` always runs everything."
        patterns = parse_list(list_text)
        files = read_files()
        if not files:
            return False, "Full run: the diff lists no changed file."
        outside = [f for f in files if not is_engine_path(f, patterns)]
        if outside:
            return False, (
                f"Full run: {len(outside)} of {len(files)} changed files are not "
                f"on `{LIST_FILE}`.\n\n" + bullet_list(outside))
        code = [f for f in files if f.startswith((SOURCES_DIR, TESTS_DIR))]
        flagged = full_run_lines(read_diff(code)) if code else []
        if flagged:
            return False, (
                f"Full run: {len(flagged)} changed engine lines need the macOS "
                "build (public API that the macOS-only targets and the app use, "
                "or a CoreGraphics type that Foundation on Linux supplies but "
                "Apple's does not).\n\n" + bullet_list(flagged))
        return True, (
                f"**Engine-only pull request.** All {len(files)} changed files "
                f"match `{LIST_FILE}` and no changed line declares public API "
                "or names a CoreGraphics type, so the `macos` job is skipped (GitHub "
                "counts a job skipped by its `if` as passed). The other jobs "
                "ran as usual; the push to main runs everything.\n\n"
                + bullet_list(files))
    except Exception as error:  # noqa: BLE001 — any doubt means the full path
        return False, f"Full run: could not decide ({type(error).__name__}: {error})."


def bullet_list(files: list[str]) -> str:
    lines = [f"- `{f}`" for f in files[:SHOWN_FILES]]
    if len(files) > SHOWN_FILES:
        lines.append(f"- and {len(files) - SHOWN_FILES} more")
    return "\n".join(lines) + "\n"


def write(env_name: str, text: str) -> None:
    target = os.environ.get(env_name)
    if target:
        with open(target, "a", encoding="utf-8") as fh:
            fh.write(text)
    else:
        sys.stdout.write(text)


def run_decide() -> int:
    try:
        list_text = (REPO / LIST_FILE).read_text(encoding="utf-8")
    except OSError as error:
        list_text = ""
        print(f"::warning::cannot read {LIST_FILE}: {error}")
    engine_only, note = decide(os.environ.get("GITHUB_EVENT_NAME", ""),
                               changed_files, code_diff, list_text)
    write("GITHUB_OUTPUT", f"engine_only={'true' if engine_only else 'false'}\n")
    write("GITHUB_STEP_SUMMARY", "## macOS job\n\n" + note + "\n")
    if engine_only:
        print("::notice title=macos skipped::Engine-only pull request; see the job summary.")
    return 0


# --- Package.swift ----------------------------------------------------------

@dataclass(frozen=True)
class Target:
    name: str
    folder: str        # relative to the package folder
    conditional: bool  # declared inside an `#if`


TARGET_CALL = re.compile(
    r"\.(target|executableTarget|testTarget|macro|plugin|systemLibrary|binaryTarget)\s*\(")
DEFAULT_ROOT = {"testTarget": "Tests", "plugin": "Plugins"}


def strip_comments(src: str) -> str:
    """Blank out // and /* */ comments, keeping string literals and offsets."""
    out = []
    i = 0
    in_string = False
    while i < len(src):
        c = src[i]
        if in_string:
            out.append(c)
            if c == "\\" and i + 1 < len(src):
                out.append(src[i + 1])
                i += 2
                continue
            if c == '"':
                in_string = False
            i += 1
        elif c == '"':
            in_string = True
            out.append(c)
            i += 1
        elif src.startswith("//", i):
            end = src.find("\n", i)
            end = len(src) if end == -1 else end
            out.append(" " * (end - i))
            i = end
        elif src.startswith("/*", i):
            end = src.find("*/", i + 2)
            if end == -1:
                raise ValueError("unclosed /* comment in Package.swift")
            out.append(re.sub(r"[^\n]", " ", src[i:end + 2]))
            i = end + 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def top_level_args(src: str, open_paren: int) -> list[str]:
    """The arguments of the call whose `(` is at open_paren."""
    depth = 0
    in_string = False
    args, start = [], open_paren + 1
    for i in range(open_paren, len(src)):
        c = src[i]
        if in_string:
            if c == '"' and src[i - 1] != "\\":
                in_string = False
            continue
        if c == '"':
            in_string = True
        elif c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth == 0:
                args.append(src[start:i])
                return [a.strip() for a in args if a.strip()]
        elif c == "," and depth == 1:
            args.append(src[start:i])
            start = i + 1
    raise ValueError("unbalanced brackets in Package.swift")


def if_depth_at(src: str, pos: int) -> int:
    depth = 0
    for line in src[:pos].splitlines():
        word = line.strip().split(" ", 1)[0]
        if word == "#if":
            depth += 1
        elif word == "#endif":
            depth -= 1
    return depth


def parse_targets(package_swift: str) -> list[Target]:
    src = strip_comments(package_swift)
    targets = []
    for m in TARGET_CALL.finditer(src):
        kind = m.group(1)
        args = top_level_args(src, m.end() - 1)
        named = {}
        for arg in args:
            label = re.match(r'(name|path)\s*:\s*"([^"]*)"\s*\Z', arg)
            if label:
                named[label.group(1)] = label.group(2)
        if "name" not in named:
            raise ValueError(f"cannot read the name of .{kind}( at offset {m.start()}")
        folder = named.get("path") or f"{DEFAULT_ROOT.get(kind, 'Sources')}/{named['name']}"
        targets.append(Target(named["name"], folder.rstrip("/"), if_depth_at(src, m.start()) > 0))
    if not any(not t.conditional for t in targets):
        raise ValueError("Package.swift declares no target outside an #if")
    return targets


def inside(a: str, b: str) -> bool:
    """True when folder a is folder b or inside it ("" is the repo root)."""
    return b == "" or a == b or a.startswith(b + "/")


def check_list(patterns: list[Pattern], targets: list[Target], folder_exists) -> list[str]:
    """Faults in the list, given Package.swift's targets."""
    faults = []
    excluded = {literal_prefix(p) for p in patterns if p.negated}
    for t in targets:
        folder = f"{PACKAGE_DIR}/{t.folder}"
        listed = is_engine_path(f"{folder}/Probe.swift", patterns)
        if not t.conditional and not listed and folder not in excluded:
            faults.append(f"target {t.name} is declared outside every #if in Package.swift: "
                          f"add {folder}/** to {LIST_FILE}, or !{folder}/** with the "
                          "reason if something built on macOS uses it")
        if t.conditional and listed:
            faults.append(f"{LIST_FILE} lets {folder} skip the macos job, "
                          f"but target {t.name} is declared inside an #if")
    for p in patterns:
        prefix = literal_prefix(p)
        if prefix is None:
            continue
        if not folder_exists(prefix):
            faults.append(f"{LIST_FILE}: {p.text} names {prefix}, which does not exist")
        if p.negated:
            continue
        for t in targets:
            folder = f"{PACKAGE_DIR}/{t.folder}"
            if t.conditional and (inside(prefix, folder) or inside(folder, prefix)):
                faults.append(f"{LIST_FILE}: {p.text} reaches into {folder}, "
                              f"which belongs to target {t.name} (declared inside an #if)")
    return faults


def main() -> int:
    if sys.argv[1:] == ["decide"]:
        return run_decide()
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
