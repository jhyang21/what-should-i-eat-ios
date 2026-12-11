"""Design lint: keeps views on tokens and every gallery page on the tour.

    python scripts/lint_design.py

Fails (exit 1) when a view file:

  - builds a color from numbers or names a system color (use WSIEColor),
  - passes a number other than 0 or 1 to a size, spacing, radius, offset,
    shadow, opacity, scale, angle, font size or duration (use WSIESize,
    WSIESpace, WSIERadius, WSIEShadow, WSIEMove, WSIEDuration...),
  - builds an animation curve or calls withAnimation outside Motion.swift
    (use WSIEMotion with wsieAnimation or withWSIEAnimation),
  - sets or builds a font outside Typography.swift and the generated tokens
    (use .wsieText, or .wsieStressed for a bold run inside a line),
  - reads Reduce Motion outside Motion.swift (CLAUDE.md, Design),
  - has copy (a string literal) that makes a diet claim: "safe", "free
    from", "allergy-friendly" or "<x>-free" (CLAUDE.md, Diet safety),
  - is a gallery file with a line of code outside a `#if DEBUG` block, or
    names a gallery symbol outside a `#if DEBUG` block, so no gallery code
    reaches Release,

and when the screenshot tour misses a gallery page, its copied identifiers
drift from the app's, or an audit waiver (UITests/AuditWaivers.json) lacks
a field, names an unknown audit type, state or configuration, or the list
grows past MAX_WAIVERS.

Scanned: Swift files in WSIEDesign (not *.generated.swift), WSIEFeatures and
App/. String literals and comments are blanked for the code rules, so copy
and doc comments may hold numbers; the diet rule reads string literals only.

To allow one line, end it with `// design-lint: allow <reason>`. The reason
is required and shows in review.

Standard library only.
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Packages" / "WSIEKit" / "Sources"
SCAN_DIRS = [SOURCES / "WSIEDesign", SOURCES / "WSIEFeatures", ROOT / "App"]
MOTION_FILE = SOURCES / "WSIEDesign" / "Motion.swift"
TYPOGRAPHY_FILE = SOURCES / "WSIEDesign" / "Typography.swift"
GALLERY_DIR = SOURCES / "WSIEDesign" / "Gallery"
GALLERY_ROUTE = GALLERY_DIR / "GalleryRoute.swift"
TOUR_REGISTRY = ROOT / "UITests" / "TourRegistry.swift"
STATES_FILE = SOURCES / "WSIEDesign" / "Components" / "States.swift"
AUDIT_WAIVERS = ROOT / "UITests" / "AuditWaivers.json"
AUDIT_WAIVERS_SWIFT = ROOT / "UITests" / "AuditWaivers.swift"
SCREENSHOTS_WORKFLOW = ROOT / ".github" / "workflows" / "screenshots.yml"
WAIVER_FIELDS = ("audit", "states", "element", "reason", "owner", "removeWhen")
# The design owner reviews the list once it passes this many entries
# (DesignDoc.md, section 9). Raise it only with that review on record.
MAX_WAIVERS = 10

ALLOW = re.compile(r"//\s*design-lint:\s*allow\b(.*)$")

SYSTEM_COLORS = (
    "red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|"
    "white|gray|black|primary|secondary|accentColor"
)
# Color.clear is allowed: it is the absence of a fill, not a color choice.

# Only Typography.swift may do this (the generated tokens are not scanned).
FONT_OUTSIDE_TYPOGRAPHY = "font set outside Typography.swift; use .wsieText or .wsieStressed"

# (pattern, message). Run on text with strings and comments blanked.
FORBIDDEN = [
    (re.compile(r"\b(?:Color|UIColor)\s*\(\s*(?:red|hue|white|displayP3|\.sRGB|\.displayP3|\.linearSRGB|hex)\b"),
     "color built from numbers; use a WSIEColor role"),
    (re.compile(r"#colorLiteral"), "color literal; use a WSIEColor role"),
    (re.compile(r"\b(?:Color|UIColor)\s*\(\s*(?:\"|named\s*:)"), "asset color; use a WSIEColor role"),
    (re.compile(rf"\b(?:Color|UIColor)\s*\.\s*(?:{SYSTEM_COLORS}|system\w+|label|secondaryLabel)\b"),
     "system color; use a WSIEColor role"),
    (re.compile(rf"\.(?:foregroundStyle|foregroundColor|background|fill|stroke|strokeBorder|tint|overlay|shadow)\s*\(\s*\.(?:{SYSTEM_COLORS})\b"),
     "system color; use a WSIEColor role"),
    # Any `.font(...)` modifier or `.font` property: type is set only by
    # .wsieText / .wsieStressed, so Bold Text and tracking cannot be skipped.
    (re.compile(r"(?<!\w)\.font\b"), FONT_OUTSIDE_TYPOGRAPHY),
    (re.compile(r"\bFont\s*\.\s*(?:system|custom)\s*\("), FONT_OUTSIDE_TYPOGRAPHY),
    # Weight, design and width changes skip the Bold Text face swap too.
    (re.compile(r"\.(?:fontWeight|fontDesign|fontWidth|bold|italic)\s*\("), FONT_OUTSIDE_TYPOGRAPHY),
    (re.compile(r"\bUIFont\s*\.\s*(?:systemFont|boldSystemFont)\b"), "system font; use .wsieText"),
]

# Run on string literal contents only. Diet lines come from catalogue data
# and always say "typical recipe; confirm with the restaurant".
DIET_CLAIM = re.compile(r"\bsafe\b|\bfree\s+from\b|\ballergy[-\s]friendly\b|\b\w+-free\b", re.I)

# The same names the ci.yml step "Release build has no gallery" searches for.
GALLERY_SYMBOL = re.compile(r"\bWSIE(?:Component)?Gallery\w*")

# Only Motion.swift may do these.
MOTION_ONLY = [
    (re.compile(r"\bwithAnimation\b"), "withAnimation; use withWSIEAnimation"),
    (re.compile(r"\.\s*(?:spring|interpolatingSpring|interactiveSpring|easeIn|easeOut|easeInOut|linear|bouncy|snappy|smooth|timingCurve)\b(?!\s*:)"),
     "animation curve; use a WSIEMotion"),
    (re.compile(r"\baccessibilityReduceMotion\b|\bisReduceMotionEnabled\b"),
     "Reduce Motion read outside Motion.swift; use @WSIEReduceMotion or a WSIEMotion"),
]

# A label or call whose argument must not be a bare number other than 0 or 1.
MEASURE_KEYS = (
    "padding|frame|spacing|lineSpacing|cornerRadius|radius|lineWidth|offset|shadow|"
    "opacity|scaleEffect|degrees|radians|width|height|minWidth|minHeight|maxWidth|"
    "maxHeight|idealWidth|idealHeight|size|tracking|kerning|blur|minimumScaleFactor|"
    "duration|delay|seconds|milliseconds|bounce|response|dampingFraction|x|y|"
    "topLeadingRadius|topTrailingRadius|bottomLeadingRadius|bottomTrailingRadius|"
    "minimum|maximum|minLength|top|bottom|leading|trailing|horizontal|vertical"
)
# A call `.padding(` or a label `width:`. Labels are written with no space
# before the colon, which keeps a ternary like `a ? size.width : 0` out.
MEASURE = re.compile(rf"(?<!\w)\.?(?:{MEASURE_KEYS})(?:\s*\(|:(?!:))")
NUMBER = re.compile(r"(?<![\w.])(\d+(?:\.\d+)?)(?![\w.])")
ALLOWED_NUMBERS = {"0", "1", "0.0", "1.0"}


def blank_strings_and_comments(text, strings=None):
    """Replace string contents and comments with spaces, keeping line breaks
    and columns, so positions still map to the source. When `strings` is a
    list, append (index of the contents, contents) for each string literal."""
    out = []
    i, n = 0, len(text)
    while i < n:
        if text.startswith('"""', i):
            end = text.find('"""', i + 3)
            end = n if end < 0 else end + 3
            if strings is not None:
                strings.append((i + 3, text[i + 3:end - 3]))
            out.append(re.sub(r"[^\n]", " ", text[i:end]))
            i = end
        elif text[i] == '"':
            j = i + 1
            while j < n and text[j] != '"' and text[j] != "\n":
                j += 2 if text[j] == "\\" else 1
            j = min(j + 1, n)
            if strings is not None:
                strings.append((i + 1, text[i + 1:j - 1]))
            out.append('"' + " " * (j - i - 2) + '"' if j - i >= 2 else text[i:j])
            i = j
        elif text.startswith("//", i):
            end = text.find("\n", i)
            end = n if end < 0 else end
            out.append(" " * (end - i))
            i = end
        elif text.startswith("/*", i):
            end = text.find("*/", i + 2)
            end = n if end < 0 else end + 2
            out.append(re.sub(r"[^\n]", " ", text[i:end]))
            i = end
        else:
            out.append(text[i])
            i += 1
    return "".join(out)


def argument_after(code, start, whole_call):
    """The text after `start` up to the closing bracket at depth 0: all of a
    call's arguments when `whole_call`, else one labeled argument (up to the
    first comma at depth 0)."""
    depth = 0
    i = start
    while i < len(code):
        ch = code[i]
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            if depth == 0:
                break
            depth -= 1
        elif ch == "," and depth == 0 and not whole_call:
            break
        i += 1
    return code[start:i]


def line_of(code, index):
    return code.count("\n", 0, index) + 1


IF_DEBUG = re.compile(r"#if\s+DEBUG")


def debug_flags(code):
    """For each line, whether it sits in the true branch of a `#if DEBUG`."""
    flags, stack = [], []
    for line in code.split("\n"):
        directive = line.strip()
        if directive.startswith("#if"):
            stack.append(bool(IF_DEBUG.fullmatch(directive)))
        elif directive.startswith("#else") and stack:  # and #elseif
            stack[-1] = False
        flags.append(any(stack))
        if directive.startswith("#endif") and stack:
            stack.pop()
    return flags


def check_debug_wrap(code):
    """Every line of a gallery file holding code sits in the true branch of
    a `#if DEBUG`. Reports the first line that does not."""
    for line_no, (line, in_debug) in enumerate(zip(code.split("\n"), debug_flags(code)), start=1):
        if line.strip() and not in_debug:
            return [(line_no, "gallery code outside #if DEBUG; put it inside a #if DEBUG block")]
    return []


def lint_file(path):
    raw = path.read_text(encoding="utf-8")
    raw_lines = raw.splitlines()
    strings = []
    code = blank_strings_and_comments(raw, strings)
    problems = []

    def allowed(line_no):
        line = raw_lines[line_no - 1] if line_no - 1 < len(raw_lines) else ""
        match = ALLOW.search(line)
        if not match:
            return False
        if not match.group(1).strip():
            problems.append((line_no, "design-lint allow needs a reason"))
        return True

    def report(index, message):
        line_no = line_of(code, index)
        if not allowed(line_no):
            problems.append((line_no, message))

    for pattern, message in FORBIDDEN:
        if message == FONT_OUTSIDE_TYPOGRAPHY and path == TYPOGRAPHY_FILE:
            continue
        for match in pattern.finditer(code):
            report(match.start(), message)

    if path != MOTION_FILE:
        for pattern, message in MOTION_ONLY:
            for match in pattern.finditer(code):
                report(match.start(), message)

    for match in MEASURE.finditer(code):
        argument = argument_after(code, match.end(), whole_call=match.group(0).endswith("("))
        for number in NUMBER.finditer(argument):
            if number.group(1) not in ALLOWED_NUMBERS:
                report(match.end() + number.start(), f"literal {number.group(1)} in {match.group(0).strip(' :(')}; use a token")

    for start, text in strings:
        for claim in DIET_CLAIM.finditer(text):
            report(start + claim.start(), f"diet claim \"{claim.group(0)}\" in copy; diet lines come from the catalogue "
                          "and say \"typical recipe; confirm with the restaurant\"")

    if GALLERY_DIR in path.parents:
        problems.extend(check_debug_wrap(code))
    else:
        in_debug = debug_flags(code)
        for match in GALLERY_SYMBOL.finditer(code):
            if not in_debug[line_of(code, match.start()) - 1]:
                report(match.start(), f"{match.group(0)} outside #if DEBUG; the gallery must not reach Release")
    return sorted(set(problems))


def swift_files():
    for directory in SCAN_DIRS:
        if not directory.exists():
            continue
        for path in sorted(directory.rglob("*.swift")):
            if path.name.endswith(".generated.swift"):
                continue
            yield path


def string_constant(text, name):
    match = re.search(rf"\b{name}\s*=\s*\"([^\"]*)\"", text)
    return match.group(1) if match else None


def check_tour():
    """Every WSIEGalleryPage case has a `.gallery("<case>")` line in the tour
    registry, and the identifiers the tour copies match the app's."""
    problems = []
    route = GALLERY_ROUTE.read_text(encoding="utf-8")
    registry = TOUR_REGISTRY.read_text(encoding="utf-8")

    enum = re.search(r"enum WSIEGalleryPage\b[^{]*\{(.*?)\n\s*public var id", route, re.S)
    if not enum:
        return ["GalleryRoute.swift: WSIEGalleryPage not found"]
    pages = re.findall(r"^\s*case\s+(\w+)\s*$", enum.group(1), re.M)
    toured = re.findall(r"\.gallery\(\s*\"(\w+)\"", registry)
    for page in pages:
        if page not in toured:
            problems.append(f"TourRegistry.swift: gallery page '{page}' has no .gallery(\"{page}\") line")
    for page in toured:
        if page not in pages:
            problems.append(f"TourRegistry.swift: .gallery(\"{page}\") names no WSIEGalleryPage case")
    if len(toured) != len(set(toured)):
        problems.append("TourRegistry.swift: a gallery page is listed twice")

    route_file = (GALLERY_ROUTE.name, route)
    states_file = (STATES_FILE.name, STATES_FILE.read_text(encoding="utf-8"))
    pairs = [
        ("fixtureArgument", "fixtureArgument", route_file),
        ("fixtureName", "galleryFixture", route_file),
        ("pageArgument", "galleryPageArgument", route_file),
        ("index", "galleryIndex", route_file),
        ("end", "end", route_file),
        ("fonts", "fonts", route_file),
        ("pinnedActionBar", "pinnedActionBar", states_file),
    ]
    for app_name, tour_name, (app_file, app_text) in pairs:
        app_value = string_constant(app_text, app_name)
        tour_value = string_constant(registry, tour_name)
        if app_value is None or tour_value is None or app_value != tour_value:
            problems.append(
                f"TourRegistry.swift: TourID.{tour_name} ({tour_value!r}) must equal "
                f"{app_file} {app_name} ({app_value!r})"
            )
    page_id = re.search(r"func page\([^)]*\)\s*->\s*String\s*\{\s*\"([^\"\\]*)\\\(", route)
    tour_page_id = re.search(r"readyIdentifier:\s*\"([^\"\\]*)\\\(page\)", registry)
    if not page_id or not tour_page_id or page_id.group(1) != tour_page_id.group(1):
        problems.append("TourRegistry.swift: gallery readyIdentifier prefix must match WSIEGalleryID.page")
    return problems


def tour_state_names(registry):
    names = re.findall(r"\bname:\s*\"([\w-]+)\"", registry)
    return set(names) | {f"gallery-{page}" for page in re.findall(r"\.gallery\(\s*\"(\w+)\"", registry)}


def check_waivers(waivers=None):
    """Every audit waiver has the fields DesignDoc.md section 9 asks for and
    names only audit types, tour states and configurations that exist."""
    if waivers is None:
        waivers = json.loads(AUDIT_WAIVERS.read_text(encoding="utf-8"))["waivers"]
    audits = set(re.findall(r"\(\"(\w+)\",\s*\.\w+\)", AUDIT_WAIVERS_SWIFT.read_text(encoding="utf-8")))
    states = tour_state_names(TOUR_REGISTRY.read_text(encoding="utf-8"))
    configs = set(re.findall(r"\bconfig:\s*([\w-]+)", SCREENSHOTS_WORKFLOW.read_text(encoding="utf-8")))
    where = "AuditWaivers.json"
    problems = []
    if len(waivers) > MAX_WAIVERS:
        problems.append(f"{where}: {len(waivers)} waivers, more than {MAX_WAIVERS}; send the list for design review")
    seen = set()
    for number, waiver in enumerate(waivers, 1):
        missing = [field for field in WAIVER_FIELDS if not waiver.get(field)]
        if missing:
            problems.append(f"{where}: waiver {number} has no {', '.join(missing)}")
            continue
        if waiver["audit"] not in audits:
            problems.append(f"{where}: waiver {number} names audit '{waiver['audit']}'; use one of {sorted(audits)}")
        if waiver["states"] != ["*"]:
            for state in waiver["states"]:
                if state not in states:
                    problems.append(f"{where}: waiver {number} names tour state '{state}', which TourRegistry.swift lacks")
        if waiver.get("configs") == []:
            # The tour would apply it nowhere and never report it unused.
            problems.append(f"{where}: waiver {number} has an empty configs list; leave configs out for every configuration")
        for config in waiver.get("configs") or []:
            if config not in configs:
                problems.append(f"{where}: waiver {number} names configuration '{config}', which screenshots.yml lacks")
        key = (waiver["audit"], waiver["element"], tuple(waiver["states"]), tuple(waiver.get("configs") or []))
        if key in seen:
            problems.append(f"{where}: waiver {number} repeats an earlier entry")
        seen.add(key)
    return problems


def main():
    failures = 0
    files = list(swift_files())
    for path in files:
        for line_no, message in lint_file(path):
            print(f"{path.relative_to(ROOT).as_posix()}:{line_no}: {message}")
            failures += 1
    for message in [*check_tour(), *check_waivers()]:
        print(message)
        failures += 1
    if failures:
        print(f"design lint: {failures} problem(s)", file=sys.stderr)
        return 1
    print(f"design lint: {len(files)} files clean; every gallery page is on the tour; audit waivers well formed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
