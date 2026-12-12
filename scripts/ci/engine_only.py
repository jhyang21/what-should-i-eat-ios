#!/usr/bin/env python3
"""Decide whether a pull request touches only engine paths.

The list of engine paths is .github/engine-paths.txt (its header gives the
pattern rules). A pull request whose changed files all match it skips the
`macos` job in ci.yml. Anything else takes the full path: a push, a manual
run, a file off the list, an empty diff, or any error at all.

Two kinds of engine change still take the full path, because only the
macOS build can catch what they break:
- a change to the interface of the Foundation-only libraries, which the
  macOS-only targets and the app import. When a file under
  Packages/WSIEKit/Sources/ changed, compare_interfaces() builds the package
  at base and at head in the `linux` job's Swift image, dumps the symbol
  graph of each library (`package` access and up) and compares them, leaving
  out where each declaration sits and its doc comment. A library source with
  `#if` takes the full path: the Linux build cannot see the other branch;
- an added code line under Sources/ or Tests/ that names a CoreGraphics type
  (CG_TYPE). Foundation on Linux and Windows supplies CGRect, CGFloat and
  their operators; Foundation on Apple platforms does not.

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

import io
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import time
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
LIST_FILE = ".github/engine-paths.txt"
CI_FILE = ".github/workflows/ci.yml"  # its `linux` job names the Swift image
PACKAGE_DIR = "Packages/WSIEKit"
SHOWN_FILES = 30  # files listed in the job summary; the rest are counted
SOURCES_DIR = f"{PACKAGE_DIR}/Sources/"
TESTS_DIR = f"{PACKAGE_DIR}/Tests/"

# An added code line naming one of these compiles on Linux but may not on
# macOS without `import CoreGraphics`.
CG_TYPE = re.compile(r"\bCG[A-Z]\w+")

# The interface dump. A hosted runner takes about a minute; the limit allows
# for a cold image pull. Owner: this script; raise it only if healthy runs
# hit it. The `changes` job's timeout-minutes must stay above it.
DUMP_TIMEOUT = 600  # seconds, the pull and both dumps together
# A line starting with one of these hides declarations from the Linux build.
CONDITIONAL_COMPILE = re.compile(r"^\s*#(?:if|elseif|else)\b", re.M)
# Where a declaration sits and what its doc comment says: not interface, so a
# moved or re-commented declaration is no change.
UNSTABLE_SYMBOL_KEYS = ("location", "docComment")
# Runs in the Swift image with the package at /pkg and writes one symbol graph
# per module named in "$@" to /out. `package` and up, because the macOS-only
# targets live in the same package and may use `package` declarations.
DUMP_SCRIPT = r"""
set -eu
swift build --scratch-path /tmp/build
bin=$(swift build --scratch-path /tmp/build --show-bin-path)
triple=$(swiftc -print-target-info | sed -n 's/^ *"triple": *"\([^"]*\)".*/\1/p' | head -n 1)
for module in "$@"; do
  swift-symbolgraph-extract -module-name "$module" -target "$triple" \
    -I "$bin/Modules" -I "$bin" -minimum-access-level package \
    -include-spi-symbols -omit-extension-block-symbols -output-dir /out
done
"""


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


def cg_lines(diff: str) -> list[str]:
    """Added code lines that name a CoreGraphics type, as `path: line`.
    Raises ValueError on anything in the diff it cannot read."""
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
            if sign == "+" and CG_TYPE.search(code_part(text)):
                found.append(f"{path}: {text.strip()}")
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


# --- Public interface -------------------------------------------------------

def swift_image(ci_text: str) -> str:
    """The `container:` of the `linux` job in ci.yml."""
    job = re.search(r"^  linux:[ \t]*\n((?:(?:    .*)?\n)*)", ci_text, re.M)
    image = job and re.search(r"^    container:[ \t]*(\S+)[ \t]*$", job.group(1), re.M)
    if not image or not re.fullmatch(r"[\w./-]+:[\w.-]+", image.group(1)):
        raise ValueError(f"cannot read the `linux` job's container image in {CI_FILE}")
    return image.group(1)


def libraries() -> list["Target"]:
    """The Foundation-only libraries: what the macOS-only targets import."""
    targets = parse_targets((REPO / PACKAGE_DIR / "Package.swift").read_text(encoding="utf-8"))
    found = [t for t in targets if t.kind == "target" and not t.conditional]
    if not found:
        raise ValueError("Package.swift declares no library target outside an #if")
    return found


def check_no_conditional_code(package: Path, targets: list["Target"]) -> None:
    for t in targets:
        for source in sorted((package / t.folder).rglob("*.swift")):
            if CONDITIONAL_COMPILE.search(source.read_text(encoding="utf-8")):
                raise ValueError(f"{t.folder}/{source.name} uses #if, so the Linux "
                                 "build cannot show its whole interface")


def export_package(rev: str, dest: Path) -> Path:
    data = subprocess.run(["git", "archive", "--format=tar", rev, "--", PACKAGE_DIR],
                          cwd=REPO, check=True, capture_output=True).stdout
    with tarfile.open(fileobj=io.BytesIO(data)) as tar:
        tar.extractall(dest, filter="data")
    return dest / PACKAGE_DIR


def docker_dump(image: str, jobs: list[tuple[Path, Path]], modules: list[str]) -> None:
    """Dump each (package, output folder) pair, one after the other, with the
    package always at /pkg. Output goes to the job log."""
    deadline = time.monotonic() + DUMP_TIMEOUT
    subprocess.run(["docker", "pull", "--quiet", image], check=True, timeout=DUMP_TIMEOUT)
    for tree, out in jobs:
        print(f"::group::Interface dump into {out.name}", flush=True)
        subprocess.run(["docker", "run", "--rm", "-v", f"{tree}:/pkg", "-v", f"{out}:/out",
                        "-w", "/pkg", image, "bash", "-c", DUMP_SCRIPT, "dump", *modules],
                       check=True, timeout=max(1.0, deadline - time.monotonic()))
        print("::endgroup::", flush=True)


def canonical(value) -> str:
    return json.dumps(value, sort_keys=True, ensure_ascii=False)


def normalise(graph: dict) -> dict:
    """A symbol graph as sorted, comparable strings, without UNSTABLE_SYMBOL_KEYS."""
    symbols = [canonical({k: v for k, v in s.items() if k not in UNSTABLE_SYMBOL_KEYS})
               for s in graph["symbols"]]
    return {"module": canonical(graph["module"]),
            "symbols": sorted(symbols),
            "relationships": sorted(canonical(r) for r in graph["relationships"])}


def load_graphs(folder: Path, modules: list[str]) -> dict[str, dict]:
    """File name to normalised graph. Extension graphs (Module@Other) count too."""
    graphs = {p.name: normalise(json.loads(p.read_text(encoding="utf-8")))
              for p in sorted(folder.glob("*.symbols.json"))}
    missing = [m for m in modules if f"{m}.symbols.json" not in graphs]
    if missing:
        raise ValueError(f"no symbol graph for {', '.join(missing)}")
    return graphs


def describe_symbol(text: str) -> str:
    s = json.loads(text)
    decl = "".join(f["spelling"] for f in s.get("declarationFragments", []))
    return f"{s['kind']['displayName']} {'.'.join(s['pathComponents'])}: {decl}"


def interface_changes(base: dict[str, dict], head: dict[str, dict]) -> list[str]:
    """What differs between two load_graphs() results, one line per change."""
    changes = []
    for name in sorted(base.keys() | head.keys()):
        module = name.removesuffix(".symbols.json")
        if name not in head or name not in base:
            changes.append(f"{module}: symbol graph {'added' if name in head else 'removed'}")
            continue
        old, new = base[name], head[name]
        if old["module"] != new["module"]:
            changes.append(f"{module}: module record changed")
        paths = {}
        for text in old["symbols"] + new["symbols"]:
            s = json.loads(text)
            paths[s["identifier"]["precise"]] = ".".join(s["pathComponents"])

        def relationship(text: str) -> str:
            r = json.loads(text)
            target = paths.get(r["target"]) or r.get("targetFallback") or r["target"]
            return f"{paths.get(r['source'], r['source'])} {r['kind']} {target}"

        for key, describe in (("symbols", describe_symbol), ("relationships", relationship)):
            before, after = Counter(old[key]), Counter(new[key])
            changes += [f"{module}: - {describe(t)}" for t in sorted((before - after).elements())]
            changes += [f"{module}: + {describe(t)}" for t in sorted((after - before).elements())]
    return changes


def compare_interfaces(dump=docker_dump) -> list[str]:
    """Interface changes of the Foundation-only libraries from HEAD^1 to HEAD."""
    image = swift_image((REPO / CI_FILE).read_text(encoding="utf-8"))
    targets = libraries()
    modules = [t.name for t in targets]
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
        jobs = []
        for name, rev in (("base", "HEAD^1"), ("head", "HEAD")):
            out = Path(tmp, f"{name}-graphs")
            out.mkdir()
            package = export_package(rev, Path(tmp, name))
            check_no_conditional_code(package, targets)
            jobs.append((package, out))
        dump(image, jobs, modules)
        base, head = (load_graphs(out, modules) for _, out in jobs)
        return interface_changes(base, head)


# --- Deciding, continued ------------------------------------------------------

def decide(event: str, read_files, read_diff, list_text: str, compare) -> tuple[bool, str]:
    """(engine_only, Markdown note). Never raises. compare() returns the
    interface changes; it runs only when an engine source changed."""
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
        cg = cg_lines(read_diff(code)) if code else []
        if cg:
            return False, (
                f"Full run: {len(cg)} added engine lines name a CoreGraphics type, "
                "which Foundation on Linux supplies and Apple's does not.\n\n"
                + bullet_list(cg))
        interface = "no engine source changed"
        if any(f.startswith(SOURCES_DIR) for f in files):
            changes = compare()
            if changes:
                return False, (
                    f"Full run: the interface of the engine libraries changed "
                    f"({len(changes)} differences), and the macOS-only targets "
                    "and the app use it.\n\n" + bullet_list(changes))
            interface = "the engine libraries' interface is the same at base and head"
        return True, (
                f"**Engine-only pull request.** All {len(files)} changed files "
                f"match `{LIST_FILE}`, no added line names a CoreGraphics type, "
                f"and {interface}. So the `macos` job is skipped (GitHub counts "
                "a job skipped by its `if` as passed). The other jobs ran as "
                "usual; the push to main runs everything.\n\n" + bullet_list(files))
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
                               changed_files, code_diff, list_text, compare_interfaces)
    write("GITHUB_OUTPUT", f"engine_only={'true' if engine_only else 'false'}\n")
    write("GITHUB_STEP_SUMMARY", "## macOS job\n\n" + note + "\n")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        print(note)  # the job log keeps the reason too
    if engine_only:
        print("::notice title=macos skipped::Engine-only pull request; see the job summary.")
    return 0


# --- Package.swift ----------------------------------------------------------

@dataclass(frozen=True)
class Target:
    name: str
    kind: str          # target, testTarget, executableTarget, ...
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
        targets.append(Target(named["name"], kind, folder.rstrip("/"), if_depth_at(src, m.start()) > 0))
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
