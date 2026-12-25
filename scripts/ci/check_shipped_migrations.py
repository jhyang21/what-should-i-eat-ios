#!/usr/bin/env python3
"""Keep every migration listed in `shipped-migrations` as it shipped, and
fail a release build that would ship one main does not list.

A listed migration is frozen: a schema change is a new migration after it.

  python3 -I -B scripts/ci/check_shipped_migrations.py --frozen-only
  python3 -I -B scripts/ci/check_shipped_migrations.py

With --frozen-only (CI, on every pull request and push to main):
- the list only grows. The trusted copy is the list's own history on main,
  in the commits of main that HEAD has (`main_versions`, `frozen_list`):
  each line there must still be in the list, unedited and in its place. On
  main that is every commit up to HEAD, so an edit fails there too. It
  needs the full history (`fetch-depth: 0`); a shallow clone is an error.
- each listed migration has its listed fingerprint, and the listed ones come
  first in `Schema.migrations`, in the list's order.
- `Schema.migrator` registers each migration's statements as they stand,
  and nothing else in the app registers one (`migrator_problems`).
Without it (the TestFlight workflow, before it builds) also:
- while the app links WSIEData, every migration in the schema is listed, on
  main too. A build can put its migrations on a device, and a line only a
  branch has could still be edited there.

A dispatched build waits for no test, so nothing here leans on one.
`fingerprint` must match the tests' Swift `Fingerprint.of`.

It reads project.yml (the WSIEKit products each application target links),
Packages/WSIEKit/Package.swift (which of those reach WSIEData, directly or
through other targets), the Swift sources, the list, and git. Anything it
cannot read is an error, never a pass.
Tests: scripts/ci/test_check_shipped_migrations.py.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
PROJECT = "project.yml"
PACKAGE_NAME = "WSIEKit"
PACKAGE = "Packages/WSIEKit/Package.swift"
SCHEMA = "Packages/WSIEKit/Sources/WSIEData/Schema.swift"
# Its history on main is the trusted copy, so a move needs this script to
# read the old path's history too; until it does, `main_versions` fails.
LISTING = "Packages/WSIEKit/Tests/WSIEDataTests/shipped-migrations"
SOURCE_ROOTS = ("Packages/WSIEKit/Sources", "App")
MAIN = "origin/main"
DATA_TARGET = "WSIEData"
# Stands for a `- package:` entry with no `product:`: the check cannot
# tell which products it links, so it counts as linking WSIEData.
EVERY_PRODUCT = "*"


# --- project.yml ------------------------------------------------------------

def yaml_lines(text: str) -> list[tuple[int, str]]:
    """(indent, text) for each line that is not blank or a comment, with a
    trailing ` # comment` removed."""
    out = []
    for raw in text.splitlines():
        line = re.sub(r"(^|\s)#.*$", "", raw).rstrip()
        if line.strip():
            out.append((len(line) - len(line.lstrip(" ")), line.strip()))
    return out


def children(lines: list[tuple[int, str]], i: int) -> list[tuple[int, str]]:
    """The lines indented under line i."""
    indent = lines[i][0]
    out = []
    for line in lines[i + 1:]:
        if line[0] <= indent:
            break
        out.append(line)
    return out


def app_products(project_yml: str) -> list[str]:
    """The products of the WSIEKit package that the application targets
    list under `dependencies:`, EVERY_PRODUCT for an entry with none."""
    lines = yaml_lines(project_yml)
    top = [i for i, (indent, text) in enumerate(lines) if indent == 0 and text == "targets:"]
    if len(top) != 1:
        raise ValueError(f"{PROJECT}: expected one top-level `targets:`")
    targets = children(lines, top[0])
    if not targets:
        raise ValueError(f"{PROJECT}: `targets:` is empty")
    name_indent = targets[0][0]
    products: list[str] = []
    apps = 0
    for t, (indent, _) in enumerate(targets):
        if indent != name_indent:
            continue
        body = children(targets, t)
        if not body:
            continue
        keys = dict(text.partition(":")[::2] for ind, text in body if ind == body[0][0])
        if keys.get("type", "").strip() != "application":
            continue
        apps += 1
        dep_at = next((k for k, (ind, text) in enumerate(body) if ind == body[0][0] and text == "dependencies:"), None)
        if dep_at is None:
            if "dependencies" in keys:
                raise ValueError(f"{PROJECT}: an application's `dependencies:` is not a list with one item per line")
            continue
        entries: list[dict[str, str]] = []
        for _, text in children(body, dep_at):
            if text.startswith("- "):
                entries.append({})
                text = text[2:]
            if not entries or text.startswith("{"):
                raise ValueError(f"{PROJECT}: cannot read the dependency line '{text}'")
            key, _, value = text.partition(":")
            entries[-1][key.strip()] = value.strip().strip("\"'")
        for entry in entries:
            if entry.get("package") == PACKAGE_NAME:
                products.append(entry.get("product", EVERY_PRODUCT))
    if apps == 0:
        raise ValueError(f"{PROJECT}: no target has `type: application`")
    return products


# --- Package.swift ----------------------------------------------------------

def strip_comments(src: str, path: str) -> str:
    """`src` with // comments removed, outside string literals."""
    out = []
    for line in src.splitlines():
        in_string, kept = False, []
        for i, c in enumerate(line):
            if c == '"' and (i == 0 or line[i - 1] != "\\"):
                in_string = not in_string
            elif not in_string and line.startswith("//", i):
                break
            kept.append(c)
        out.append("".join(kept))
    if "/*" in "\n".join(out):
        raise ValueError(f"{path}: /* comments are not read; use //")
    return "\n".join(out)


def closing(src: str, open_at: int, path: str = PACKAGE) -> int:
    """The index of the bracket that closes the one at open_at."""
    depth, in_string = 0, False
    for i in range(open_at, len(src)):
        c = src[i]
        if in_string:
            in_string = not (c == '"' and src[i - 1] != "\\")
        elif c == '"':
            in_string = True
        elif c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth == 0:
                return i
    raise ValueError(f"{path}: unbalanced brackets")


def split_top(body: str) -> list[str]:
    """The comma-separated items of a list body, split outside brackets
    and strings."""
    items, depth, in_string, start = [], 0, False, 0
    for i, c in enumerate(body):
        if in_string:
            in_string = not (c == '"' and body[i - 1] != "\\")
        elif c == '"':
            in_string = True
        elif c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        elif c == "," and depth == 0:
            items.append(body[start:i])
            start = i + 1
    items.append(body[start:])
    return [item.strip() for item in items if item.strip()]


DECLARATIONS = ("library", "target", "executableTarget", "testTarget", "macro", "plugin")


def declarations(src: str) -> list[tuple[str, str]]:
    """(kind, argument text) of each product and target declaration. A
    call inside another (`.target(name:)` in a dependency list) is a
    reference, not a declaration, and is skipped."""
    found, end = [], -1
    for m in re.finditer(r"\.(" + "|".join(DECLARATIONS) + r")\s*\(", src):
        if m.start() < end:
            continue
        end = closing(src, m.end() - 1)
        found.append((m.group(1), src[m.end():end]))
    return found


def name_of(args: str) -> str:
    m = re.match(r'\s*name\s*:\s*"([^"]+)"', args)
    if not m:
        raise ValueError(f"{PACKAGE}: a declaration that does not start with a quoted name: {args[:60]}")
    return m.group(1)


def labelled_list(args: str, label: str, required: bool) -> list[str]:
    """The names in the `label: [...]` argument. An item is a quoted name,
    `.target(name:)`, `.byName(name:)`, or another package's `.product(...)`,
    which is left out; any other shape is an error, never a pass."""
    m = re.search(r"\b" + label + r"\s*:", args)
    if not m:
        if required:
            raise ValueError(f"{PACKAGE}: {name_of(args)} has no `{label}:`")
        return []
    if not args[m.end():].lstrip().startswith("["):
        raise ValueError(f"{PACKAGE}: {name_of(args)}'s `{label}:` is not a list written out")
    open_at = args.index("[", m.end())
    names = []
    for item in split_top(args[open_at + 1:closing(args, open_at)]):
        quoted = re.fullmatch(r'"([^"]+)"', item)
        wrapped = re.fullmatch(r'\.(?:target|byName)\s*\(\s*name\s*:\s*"([^"]+)"\s*\)', item)
        if quoted or wrapped:
            names.append((quoted or wrapped).group(1))
        elif not re.match(r"\.product\s*\(", item):
            raise ValueError(f"{PACKAGE}: cannot read the `{label}` item {item[:60]} in {name_of(args)}")
    return names


def reaching_products(package_swift: str, target: str = DATA_TARGET) -> tuple[set[str], set[str]]:
    """(every library product, the products that reach `target`)."""
    deps: dict[str, list[str]] = {}
    libraries: dict[str, list[str]] = {}
    for kind, args in declarations(strip_comments(package_swift, PACKAGE)):
        table = libraries if kind == "library" else deps
        name = name_of(args)
        if name in table:
            raise ValueError(f"{PACKAGE}: {name} is declared twice")
        table[name] = labelled_list(args, "targets", True) if kind == "library" \
            else labelled_list(args, "dependencies", False)
    if target not in deps:
        raise ValueError(f"{PACKAGE}: no target named {target}")

    def reaches(name: str, seen: set[str]) -> bool:
        if name == target:
            return True
        if name in seen:
            return False
        seen.add(name)
        return any(reaches(d, seen) for d in deps.get(name, []))

    return set(libraries), {p for p, ts in libraries.items() if any(reaches(t, set()) for t in ts)}


# --- Schema and list --------------------------------------------------------

# What may follow a list's `]`: the next member or the type's end. An
# operator there (`] + more`) would add items the list does not show.
AFTER_LIST = re.compile(r"\s*(?:\}|(?:private )?static )")


def migrations(schema_swift: str) -> list[tuple[str, str]]:
    """(id, name of its statements) for each item of `static let
    migrations`. Every item must be `Migration(id: "...", statements:
    <name>)`; any other shape is an error, never a pass."""
    code = strip_comments(schema_swift, SCHEMA)
    heads = list(re.finditer(r"static let migrations: \[Migration\] = \[", code))
    if len(heads) != 1:
        raise ValueError(f"{SCHEMA}: expected one `static let migrations: [Migration] = [`")
    end = closing(code, heads[0].end() - 1, SCHEMA)
    if not AFTER_LIST.match(code, end + 1):
        raise ValueError(f"{SCHEMA}: cannot read what follows the `migrations` list")
    out = []
    for item in split_top(code[heads[0].end():end]):
        m = re.fullmatch(r'Migration\(\s*id:\s*"([^"]+)",\s*statements:\s*(\w+)\s*\)', item)
        if not m:
            raise ValueError(f"{SCHEMA}: cannot read the migration {item[:60]}")
        out.append((m.group(1), m.group(2)))
    if not out or len(dict(out)) != len(out):
        raise ValueError(f"{SCHEMA}: `migrations` is empty or has an id twice")
    return out


def statements(schema_swift: str, name: str) -> list[str]:
    """The strings of `static let <name>: [String] = [...]`. It reads one
    literal per line, plain or triple-quoted, and `//` comment lines; any
    other shape is an error, never a pass."""
    lines = schema_swift.split("\n")
    heads = [i for i, line in enumerate(lines)
             if re.fullmatch(r"\s*(?:private )?static let " + re.escape(name) + r": \[String\] = \[", line)]
    if len(heads) != 1:
        raise ValueError(f"{SCHEMA}: expected one `static let {name}: [String] = [`")
    out: list[str] = []
    block: list[str] | None = None
    for at, line in enumerate(lines[heads[0] + 1:], heads[0] + 2):
        text = line.strip()
        if block is None and (not text or text.startswith("//")):
            continue
        if "\\" in text:
            raise ValueError(f"{SCHEMA}: {name} has a backslash, which is not read: {text[:60]}")
        if block is not None:
            if '"""' not in text:
                block.append(line)
            elif text in ('"""', '""",'):
                indent = line[:line.index('"')]
                if any(row.strip() and not row.startswith(indent) for row in block):
                    raise ValueError(f"{SCHEMA}: a string in {name} is indented less than its closing quotes")
                out.append("\n".join(row[len(indent):] for row in block))
                block = None
            else:
                raise ValueError(f"{SCHEMA}: cannot read the line in {name}: {text[:60]}")
        elif text == '"""':
            block = []
        elif text == "]":
            if not out:
                raise ValueError(f"{SCHEMA}: {name} is empty")
            rest = (row for row in lines[at:] if row.strip() and not row.strip().startswith("//"))
            if not AFTER_LIST.match(next(rest, "")):
                raise ValueError(f"{SCHEMA}: cannot read what follows the list {name}")
            return out
        elif m := re.fullmatch(r'"([^"]+)",?', text):
            out.append(m.group(1))
        else:
            raise ValueError(f"{SCHEMA}: cannot read the line in {name}: {text[:60]}")
    raise ValueError(f"{SCHEMA}: {name} has no closing `]`")


# Unicode White_Space, as Swift's `isWhitespace`; `str.isspace` differs.
WHITE_SPACE = frozenset(map(chr, [*range(0x9, 0xE), 0x20, 0x85, 0xA0, 0x1680, *range(0x2000, 0x200B),
                                  0x2028, 0x2029, 0x202F, 0x205F, 0x3000]))


def normalized(sql: str) -> str:
    """`sql` with each run of white space outside '...' and "..." made one
    space, and none at either end."""
    out, quote, space = [], None, False
    for c in sql:
        if quote:
            out.append(c)
            if c == quote:
                quote = None
        elif c in WHITE_SPACE:
            space = bool(out)
        else:
            if space:
                out.append(" ")
            space = False
            out.append(c)
            if c in "'\"":
                quote = c
    return "".join(out)


# SQL that `normalized` would read wrongly, so that two schemas could share
# a fingerprint: a `--` comment ends at a newline, a quote in a comment opens
# no string, white space counts inside [...] and `...` names, and SQLite takes
# white space outside ASCII as part of a name. Comments go in the Swift. All
# of it is refused inside quotes too; it costs nothing.
UNREAD_SQL = re.compile(r"--|/\*|\[|`|[^\t\n\f\r -~]")


def fingerprint(sql: list[str]) -> int:
    """64-bit FNV-1a over the normalized statements, joined by newlines."""
    for statement in sql:
        if m := UNREAD_SQL.search(statement):
            raise ValueError(f"{SCHEMA}: a statement has `{m.group()}`, which the fingerprint cannot read: use "
                             f"ASCII, put comments in the Swift and quote names with \"...\": {statement.strip()[:60]}")
    value = 0xCBF29CE484222325
    for byte in "\n".join(map(normalized, sql)).encode("utf-8"):
        value = ((value ^ byte) * 0x100000001B3) % 2**64
    return value


def schema_fingerprints(schema_swift: str) -> dict[str, int]:
    """Each migration's id and fingerprint, in schema order."""
    return {i: fingerprint(statements(schema_swift, name)) for i, name in migrations(schema_swift)}


def listed_migrations(listing: str) -> list[tuple[str, int]]:
    out = []
    for line in listing.splitlines():
        text = line.strip()
        if text and not text.startswith("#"):
            m = re.fullmatch(r"(\S+) +0x([0-9a-f]{1,16})", text)
            if not m:
                raise ValueError(f"{LISTING}: cannot read the line '{text}'")
            out.append((m.group(1), int(m.group(2), 16)))
    return out


# `Migration` and `Schema.migrator` as they must stand, comments and layout
# aside: what is registered is what `schema_fingerprints` read, in order.
PINNED = (
    ("struct Migration: Sendable {", "let id: String let statements: [String]"),
    ("static var migrator: DatabaseMigrator {",
     "var migrator = DatabaseMigrator() for migration in migrations { let statements = migration.statements "
     "migrator.registerMigration(migration.id) { db in for statement in statements { "
     "try db.execute(sql: statement) } } } return migrator"),
)
# Any other way to add a migration, or to wipe the store when one changed.
# Comments outside Schema.swift count too: name `Schema.migrator` there.
MIGRATOR_USE = re.compile(r"\b(?:DatabaseMigrator|registerMigration\w*|eraseDatabaseOnSchemaChange)\b")


def migrator_problems(sources: dict[str, str]) -> list[str]:
    """Where a migration is registered other than `Schema.migrations` as it
    stands. `sources` is every shipped Swift file, by path. It does not read
    the `migrate` call or SQL run outside a migration."""
    problems = []
    rest = strip_comments(sources[SCHEMA], SCHEMA)
    for head, body in PINNED:
        if rest.count(head) != 1:
            problems.append(f"{SCHEMA}: expected one `{head}`")
            continue
        start = rest.index(head) + len(head)
        end = closing(rest, start - 1, SCHEMA)
        if " ".join(rest[start:end].split()) != body:
            problems.append(f"{SCHEMA}: `{head} ...` is not as the check pins it. It registers each migration's "
                            f"statements as they stand; a schema change is a new `Schema.migrations` item")
        rest = rest[:start] + rest[end:]
    # Schema.swift without the pinned bodies; the migrator's own type is left.
    rest = rest.replace(PINNED[1][0], "")
    for path, text in sorted({**sources, SCHEMA: rest}.items()):
        problems += [f"{path}: {name} is only for `Schema.migrator`; add a migration to `Schema.migrations`"
                     for name in sorted(set(MIGRATOR_USE.findall(text)))]
    return problems


def frozen_list(versions: list[str]) -> list[tuple[str, int]]:
    """The lines main froze: `versions` is the list at each commit that
    changed it, oldest first. A version that edits, moves or drops a line
    broke the rule (or cannot be read) and does not count, so one bad commit
    neither thaws a line nor blocks the commit that puts it back."""
    frozen: list[tuple[str, int]] = []
    for text in versions:
        try:
            listed = listed_migrations(text)
        except ValueError:
            continue
        if listed[:len(frozen)] == frozen:
            frozen = listed
    return frozen


def list_problems(listing: str, frozen: list[tuple[str, int]]) -> list[str]:
    """Lines of `frozen` that the list no longer has, unedited and in place."""
    listed = listed_migrations(listing)
    return [f"{LISTING}: line {at + 1} on main is `{i} {value:#x}`, and here it is edited, moved or gone. A listed "
            "migration may be on a device: put the line and its SQL back as main has them, and make the schema "
            "change in a new migration, listed after it"
            for at, (i, value) in enumerate(frozen) if listed[at:at + 1] != [(i, value)]]


def check(project_yml: str, package_swift: str, schema_swift: str, listing: str,
          frozen: list[tuple[str, int]] | None = None, frozen_only: bool = False) -> list[str]:
    """The problems; empty means this build may ship, or with `frozen_only`
    that no listed migration changed. `frozen` is main's list
    (`frozen_list`); None leaves main out."""
    linked = app_products(project_yml)
    declared, reaching = reaching_products(package_swift)
    unknown = sorted(set(linked) - declared - {EVERY_PRODUCT})
    if unknown:
        return [f"{PROJECT} links {', '.join(unknown)}, which {PACKAGE} does not declare"]
    current = schema_fingerprints(schema_swift)
    listed = listed_migrations(listing)
    problems = []
    for i, value in listed:
        if i not in current:
            problems.append(f"shipped migration {i} is listed but not in the schema: put it back")
        elif current[i] != value:
            problems.append(f"shipped migration {i} changed: fingerprint {current[i]:#x}, listed {value:#x}. "
                            "Put its SQL back and make the change in a new migration after it")
    order = [i for i, _ in listed if i in current]
    if list(current)[:len(order)] != order:
        problems.append(f"{SCHEMA}: `migrations` must start with the listed ones in the list's order "
                        f"({', '.join(order)}); it has {', '.join(current)}. A new migration goes last")
    if frozen_only or not (EVERY_PRODUCT in linked or reaching & set(linked)):
        return problems
    on_main = dict(listed if frozen is None else frozen)
    for i, value in current.items():
        if i in on_main:
            continue
        if i in dict(listed):
            problems.append(f"migration {i} is listed here but not on main. A TestFlight build ships it, and only "
                            "main's list is frozen: merge the line first")
        else:
            problems.append(f"migration {i} is in the schema but not in {LISTING}. This build links {DATA_TARGET}, "
                            f"so it ships {i}: add the line `{i} {value:#x}` at the end of the list. From then on "
                            f"{i} is frozen")
    return problems


# --- git and the files ------------------------------------------------------

def git(repo: Path, *args: str) -> str:
    done = subprocess.run(["git", "-C", str(repo), *args], capture_output=True)
    if done.returncode:
        raise ValueError(f"git {' '.join(args)} failed: {done.stderr.decode('utf-8', 'replace').strip()}")
    return done.stdout.decode("utf-8")


def main_versions(repo: Path) -> list[str]:
    """The list at each commit of main that changed it and that HEAD has,
    oldest first. The walk starts at main, not at the merge base, and takes
    first parents only: a merged branch's own commits were never main's
    list, and its tip can be the merge base."""
    if git(repo, "rev-parse", "--is-shallow-repository").strip() != "false":
        raise ValueError("this clone is shallow, so main's copies of the list are not all here: check out with "
                         "fetch-depth: 0")
    base = git(repo, "merge-base", "HEAD", MAIN).strip()
    if not git(repo, "ls-tree", base, "--", LISTING).strip():
        raise ValueError(f"main has no {LISTING}, so there is no trusted copy to compare with")
    here = set(git(repo, "rev-list", "HEAD").split())
    commits = git(repo, "rev-list", "--first-parent", "--reverse", MAIN, "--", LISTING).split()
    return [git(repo, "show", f"{c}:{LISTING}") for c in commits
            if c in here and git(repo, "ls-tree", c, "--", LISTING).strip()]


def shipped_sources(repo: Path) -> dict[str, str]:
    return {p.relative_to(repo).as_posix(): p.read_text(encoding="utf-8")
            for root in SOURCE_ROOTS for p in (repo / root).rglob("*.swift")}


def problems_in(repo: Path, frozen_only: bool) -> list[str]:
    def read(path: str) -> str:
        return (repo / path).read_text(encoding="utf-8")

    schema, listing = read(SCHEMA), read(LISTING)
    frozen = frozen_list(main_versions(repo))
    return (list_problems(listing, frozen) + migrator_problems(shipped_sources(repo))
            + check(read(PROJECT), read(PACKAGE), schema, listing, frozen, frozen_only))


def main(args: list[str]) -> int:
    if args not in ([], ["--frozen-only"]):
        print(f"usage: {Path(__file__).name} [--frozen-only]")
        return 2
    try:
        problems = problems_in(REPO, frozen_only=bool(args))
    except (OSError, ValueError) as error:
        problems = [str(error)]
    for problem in problems:
        print(f"::error::{problem}")
    print("Shipped-migrations check " + ("FAILED." if problems else "passed."))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
