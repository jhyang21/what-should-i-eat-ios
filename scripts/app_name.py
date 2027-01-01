#!/usr/bin/env python3
"""The app's public name: one source, every surface written from it or checked against it.

    python scripts/app_name.py           write every surface from Config/name.json
    python scripts/app_name.py --check   CI: write nothing; fail on any problem

Config/name.json holds the App Store name and subtitle, the Home Screen label
and the retired names. To rename the app, edit that file (add the old name to
`retired`, unless only its capitals or its question mark change), then run this
script. It works out every new text first and writes only if the result has no
problem, and it puts the old files back if a write fails, so a failed run
changes nothing.

What fails:
- a field of the source that is malformed, too long, or against Apple's rules;
- a generated value (Info.plist's display name, the listing's name.txt and
  subtitle.txt) or a line in LINES that differs from the source;
- a listing keyword that repeats a word of the name or subtitle;
- a retired name in any tracked file outside INTERNAL;
- a current or retired name in address encoding (Plate%20Pal) outside INTERNAL,
  which a rename does not rewrite;
- the current name or label written out in the app's Swift sources, which must
  read it from the bundle.

A name matches in any capitals, anywhere, through Markdown marks and over a
line break. A retired name that is also an ordinary phrase carries `copy`, the
one exact form that is plain copy; every other form is the name. A one-word
name does not match inside an identifier, address or path (foo_bar, foo.app),
and it must be a made-up word: every use of an ordinary one would count as the
name. Marks inside a word (**P**late) hide a name.

Tests: scripts/tests/test_app_name.py.
"""

import argparse
import html
import plistlib
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote
from xml.sax.saxutils import escape

sys.path.insert(0, str(Path(__file__).resolve().parent))
import strict_json  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
SOURCE = "Config/name.json"
PLIST = "App/Info.plist"
LISTING = "fastlane/metadata/en-US/"
LISTED = {"storeName": LISTING + "name.txt", "subtitle": LISTING + "subtitle.txt"}
LABEL = re.compile(r"(<key>CFBundleDisplayName</key>\s*<string>)([^<]*)(</string>)")

# App Store Connect takes 30 characters for each of the first two. iOS sets no
# limit on the label; a longer one is cut off under the icon.
LIMITS = {"storeName": 30, "subtitle": 30, "homeScreenLabel": 12}
FILLER = re.compile(r"\bapp\b|(?<!-)\bfree\b|[$€£¥]", re.IGNORECASE)
# Characters that would need escaping in Swift, JSON or Markdown.
UNSAFE = re.compile(r'["“”\\`*_~\[\]]')

# Lines that carry the name, each found exactly once in its file.
LINES = {
    "README.md": ("# {name}",),
    "docs/PLAN.md": ("# {name} — native iPhone app: autonomous build plan",),
    "docs/store/privacy-policy.md": (
        "# {name} Privacy Policy",
        'This policy covers the {name} iPhone app ("the app") and the',
    ),
    "docs/store/support.md": ("# {name} Support",),
}

# Tracked paths where a retired name may stay, with the reason. An entry that
# no longer covers one fails, so the list only shrinks.
INTERNAL = {
    "design/directions/": "the frozen mockups the owner chose from",
    "scripts/tests/fixtures/": "logs recorded from real runs",
    "supabase/": "comments in server code; no user or reviewer sees them",
}
SWIFT_SOURCES = re.compile(r"(?:App|Packages/[^/]+/Sources)/.*\.swift")
MARKUP = {".html", ".plist", ".svg", ".xcprivacy", ".xml"}

# Marks that dress words without being part of them: those that open a line, and
# those that come in pairs. An apostrophe inside a word is no mark.
LEAD = r"[#>/]"
PAIR = (r"""(?:[*_`~"“”\[]|(?<![^\W_])['‘’]|(?<=[^\W_])['’](?![^\W_])|\\(?![nrt])|\](?:\([^()\n]*\))?"""
        r"""|</?(?:a|b|code|em|i|mark|small|span|strong|u)\b[^<>\n]*>)""")
MARK = rf"(?:{LEAD}|{PAIR})"
# Space on one line, as text, HTML or an escape in a string literal writes it.
BLANK = r"(?:[^\S\n]|&nbsp;|&#160;|\\[nrt]|<br\s*/?>)"
# Between two words of a name: space and marks, over at most one line break.
GAP = rf"(?={MARK}*(?:{BLANK}|\n))(?:{MARK}|{BLANK})*(?:\n(?:{MARK}|{BLANK})*)?"
# A name's edges: no letter or digit. A one-word name also may not be joined to
# one, since it is then part of an identifier, address or path.
BEFORE = r"(?:(?<=\\[nrt])|(?<![^\W_]))"
AFTER = r"(?![^\W_])"
WORD_BEFORE = r"(?<![^\W_][_./])(?<!@)"
WORD_AFTER = r"(?![_./@][^\W_])"
SPELLINGS = {
    "&": "&(?:amp;|#38;|#x26;)?",
    "<": "(?:<|&lt;)",
    ">": "(?:>|&gt;)",
    "'": "(?:['’]|&#0?39;|&#x27;|&apos;|&rsquo;|&#8217;|&#x2019;)",
}


def plain(text):
    """`text` without marks, entities, curly apostrophes or extra space."""
    text = re.sub(MARK, "", re.sub(BLANK, " ", text))
    return " ".join(html.unescape(text).replace("’", "'").split())


def words(text):
    return set(re.findall(r"[^\W_]+(?:'[^\W_]+)*", text.replace("’", "'").lower()))


def pattern(name):
    """A regex for `name` in any dress; a final question mark is optional."""
    parts = ["".join(SPELLINGS.get(c, re.escape(c)) for c in word)
             for word in name.replace("’", "'").rstrip("?").split()]
    before, after = (BEFORE, AFTER) if len(parts) > 1 else (BEFORE + WORD_BEFORE, AFTER + WORD_AFTER)
    return before + GAP.join(parts) + after + (rf"(?:{MARK}*\?)?" if name.endswith("?") else "")


def same_name(one, other):
    """Whether the matcher takes either name for the other; a final question mark does not count."""
    one, other = one.rstrip("?"), other.rstrip("?")
    return any(re.fullmatch(pattern(a), b, re.IGNORECASE) for a, b in ((one, other), (other, one)))


def retired_problems(retired):
    if not isinstance(retired, list):
        return [f"{SOURCE}: retired must be a list"]
    problems = []
    for entry in retired:
        if not isinstance(entry, dict) or not {"name"} <= set(entry) <= {"name", "copy"} or not all(
                isinstance(value, str) and value.isprintable() and words(value) for value in entry.values()):
            problems.append(f"{SOURCE}: retired entry {entry!r} needs a name, and may have copy, each with words")
        elif "copy" in entry and (entry["copy"] == entry["name"] or not re.fullmatch(
                pattern(entry["name"]), entry["copy"], re.IGNORECASE)):
            problems.append(f"{SOURCE}: copy {entry['copy']!r} must be {entry['name']!r} in other capitals")
    return problems


def source_problems(source):
    """What is wrong with the source itself."""
    if not isinstance(source, dict) or set(source) != {*LIMITS, "retired"}:
        return [f"{SOURCE}: needs exactly these keys: {', '.join([*LIMITS, 'retired'])}"]
    problems = retired_problems(source["retired"])
    for key, limit in LIMITS.items():
        value = source[key]
        if not isinstance(value, str) or not words(value) or not value.isprintable() or (
                value != " ".join(value.split())):
            problems.append(f"{SOURCE}: {key} is no text, has no words, or has stray spaces or unprintable characters")
        elif len(value) > limit:
            problems.append(f"{SOURCE}: {key} has {len(value)} characters; the limit is {limit}")
        elif UNSAFE.search(value):
            problems.append(f"{SOURCE}: {key} holds one of \" “ ” \\ ` * _ ~ [ ]")
    if problems:
        return problems
    for key in ("storeName", "subtitle"):
        if FILLER.search(source[key]):
            problems.append(f"{SOURCE}: {key} holds a price or a filler word")
    if shared := words(source["storeName"]) & words(source["subtitle"]):
        problems.append(f"{SOURCE}: the subtitle repeats the name's {', '.join(sorted(shared))}")
    problems += [f"{SOURCE}: {entry['name']!r} is both current and retired"
                 for entry in source["retired"]
                 if any(same_name(entry["name"], source[key]) for key in ("storeName", "homeScreenLabel"))]
    return problems


class Names:
    """Finds the current and the retired names in a text."""

    def __init__(self, source, former=()):
        entries = dict.fromkeys([source["storeName"], source["homeScreenLabel"], *former])
        entries |= {entry["name"]: entry for entry in source["retired"]}
        self.entries = sorted(entries.items(), key=lambda item: len(item[0]), reverse=True)
        self.regex = re.compile("|".join(f"({pattern(name)})" for name, _ in self.entries), re.IGNORECASE)

    def uses(self, text):
        """(match, name, whether it is retired) for each use; the longest name wins at a place."""
        for match in self.regex.finditer(text):
            name, entry = self.entries[match.lastindex - 1]
            if not entry or "copy" not in entry or plain(match[0]) != plain(entry["copy"]):
                yield match, name, entry is not None


def spelled(name, path):
    """The name as a file of this type writes it."""
    suffix = Path(path).suffix
    if suffix in MARKUP:
        return escape(name)
    return name.replace("<", "&lt;") if suffix == ".md" else name


def marked_inside(match, name):
    """Whether marks split the name, so that replacing it could leave half a pair."""
    return len(re.findall(PAIR, match[0])) > len(re.findall(PAIR, name))


def internal_entry(path):
    return next((e for e in INTERNAL if path == e or e.endswith("/") and path.startswith(e)), None)


def tracked(root):
    out = subprocess.run(["git", "ls-files", "-z"], cwd=root, capture_output=True, check=True).stdout
    return [path for path in out.decode("utf-8").split("\0") if path]


def read_tree(root, paths):
    """The text of each path that holds UTF-8; the source is left out."""
    tree = {}
    for path in paths:
        if path != SOURCE and (root / path).is_file():
            try:
                tree[path] = (root / path).read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue
    return tree


def label_of(tree):
    """The display name in Info.plist, or None."""
    found = LABEL.findall(tree.get(PLIST, ""))
    return html.unescape(found[0][1]) if len(found) == 1 else None


def renamed(tree, source):
    """The tree with every surface written from the source.

    A new name or label that differs from the old only in dress replaces the old one's
    exact form; the same words in other capitals stay, as ordinary prose. The
    check cannot see a use left behind, so one that marks split is an error here.
    """
    name, label = source["storeName"], source["homeScreenLabel"]
    old, shown = tree.get(LISTING + "name.txt", "").strip(), label_of(tree) or ""
    restyled = {was: now for was, now in ((shown, label), (old, name)) if was != now and same_name(was, now)}
    names = Names(source, restyled)
    restyled = {plain(was).rstrip("?"): now for was, now in restyled.items()}
    new = dict(tree)
    for path, text in tree.items():
        if internal_entry(path):
            continue
        for template in LINES.get(path, ()):
            before, after = (template.format(name=spelled(value, path)) for value in (old, name))
            text = re.sub(rf"^{re.escape(before)}$", lambda _: after, text, flags=re.MULTILINE)
        for match, used, retired in reversed(list(names.uses(text))):
            value = name if retired else restyled.get(plain(match[0]).rstrip("?"))
            if value and not marked_inside(match, used):
                text = text[:match.start()] + spelled(value, path) + text[match.end():]
            elif value and not retired:
                raise SystemExit(f"app_name: {path}: marks split {plain(match[0])!r}, so edit it by hand; wrote nothing")
        new[path] = text
    new[LISTING + "name.txt"] = name + "\n"
    new[LISTING + "subtitle.txt"] = source["subtitle"] + "\n"
    if PLIST in new:
        new[PLIST] = LABEL.sub(lambda m: m[1] + escape(label) + m[3], new[PLIST])
    return new


def forgotten(tree, source):
    """The public names a rename would replace that the source does not know."""
    known = [source["storeName"], source["homeScreenLabel"], *(entry["name"] for entry in source["retired"])]
    old = {tree.get(LISTING + "name.txt", "").strip(), label_of(tree) or ""} - {""}
    return [f"{SOURCE}: the name was {name!r}; add it to retired, or restore the file if that was a mistake"
            for name in sorted(old) if not any(same_name(name, other) for other in known)]


def listing_problems(tree, source):
    """The listing's name and subtitle files that differ from a sound source."""
    return [f"{path}: differs from {SOURCE}; run python scripts/app_name.py"
            for key, path in LISTED.items() if tree.get(path) != source[key] + "\n"]


def tree_problems(tree, source):
    """What is wrong with the files, given a sound source."""
    problems = listing_problems(tree, source)
    try:
        shown = plistlib.loads(tree.get(PLIST, "").encode("utf-8")).get("CFBundleDisplayName")
    except Exception as error:
        shown = f"unreadable: {error}"
    if shown != source["homeScreenLabel"]:
        problems.append(f"{PLIST}: display name is {shown!r}, not {SOURCE}'s; run python scripts/app_name.py")
    for path, templates in LINES.items():
        lines = tree.get(path, "").splitlines()
        for template in templates:
            line = template.format(name=spelled(source["storeName"], path))
            if lines.count(line) != 1:
                problems.append(f"{path}: needs this line once: {line}")
    taken = words(source["storeName"]) | words(source["subtitle"])
    if repeated := taken & words(tree.get(LISTING + "keywords.txt", "")):
        problems.append(f"{LISTING}keywords.txt: repeats {', '.join(sorted(repeated))} from the name or subtitle")
    names = Names(source)
    stale = set(INTERNAL)
    for path, text in tree.items():
        entry = internal_entry(path)
        swift = SWIFT_SOURCES.fullmatch(path)
        for match, used, retired in names.uses(text):
            where = f"{path}:{text.count(chr(10), 0, match.start()) + 1}"
            if retired and entry:
                stale.discard(entry)
            elif retired:
                hint = "; marks split it, so edit it by hand" if marked_inside(match, used) else ""
                problems.append(f"{where}: retired name {plain(match[0])!r}{hint}")
            elif swift:
                problems.append(f"{where}: writes out the app's name; read CFBundleDisplayName from the bundle")
        for number, line in enumerate(text.splitlines() if "%" in text and not entry else (), 1):
            if len(list(names.uses(unquote(line)))) > len(list(names.uses(line))):
                problems.append(f"{path}:{number}: a name in address encoding, which a rename cannot reach; remove it")
    problems += [f"scripts/app_name.py: INTERNAL lists {entry}, which holds no retired name; remove it"
                 for entry in sorted(stale)]
    return problems


def write_all(root, texts):
    """Write every text, or put back what was there and raise."""
    files = {root / path: text.encode("utf-8") for path, text in texts.items()}
    before = {file: file.read_bytes() for file in files}
    try:
        for file, data in files.items():
            file.write_bytes(data)
    except BaseException:
        for file, data in before.items():
            if file.read_bytes() != data:
                file.write_bytes(data)
        raise


def main(argv=None, root=ROOT, paths=None):
    parser = argparse.ArgumentParser(description="Write or check every place that carries the app's name.")
    parser.add_argument("--check", action="store_true", help="write nothing; exit 1 on any problem")
    args = parser.parse_args(argv)
    source = strict_json.read(root / SOURCE)
    problems = source_problems(source)
    if not problems:
        tree = read_tree(root, tracked(root) if paths is None else paths)
        new = tree if args.check else renamed(tree, source)
        problems = tree_problems(new, source) + ([] if args.check else forgotten(tree, source))
    if problems:
        for problem in problems:
            print(f"app_name: {problem}", file=sys.stderr)
        if not args.check:
            print("app_name: wrote nothing", file=sys.stderr)
        return 1
    changed = {path: text for path, text in new.items() if text != tree.get(path)}
    write_all(root, changed)
    for path in changed:
        print(f"wrote {path}")
    print(f"app_name: every surface says {source['storeName']!a}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
