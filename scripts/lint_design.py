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
  - sets a line limit or truncation outside Typography.swift (use
    .wsieLineLimit, which lifts the limit at accessibility sizes),
  - sets a fixed `height:` or a finite `maxHeight:` in `.frame` on a view
    that may hold text (anything but a shape, image, symbol, color, divider
    or spacer; use
    minHeight),
  - reads Reduce Motion outside Motion.swift (CLAUDE.md, Design),
  - has copy (a string literal) that makes a diet claim: "safe", "free
    from", "allergy-friendly" or "<x>-free" (CLAUDE.md, Diet safety), or
    joins a figure to its unit with a plain space ("6 min"; use U+00A0),
  - is a gallery file with a line of code outside a `#if DEBUG` block, or
    names a gallery symbol outside a `#if DEBUG` block, so no gallery code
    reaches Release,

and when a view draws a color pair that design/tokens.json does not declare
(so gen_tokens.py's contrast math covers every pair that ships; see
check_color_pairs), when the screenshot tour misses a gallery page or its
copied identifiers drift from the app's, or when a clipped-text waiver
(UITests/AuditWaivers.json) lacks a field or has an unknown one, names an
identifier no view sets, names an unknown configuration or one at an
accessibility text size, repeats, or the list grows past MAX_WAIVERS; when
a noElement entry in the same file lacks a field or has an unknown one,
names a state the tour lacks or a configuration screenshots.yml lacks, has
a count below 1 or a probe run that is not a run id, repeats a state and
configuration, records another Xcode than .github/macos.env, or the list
grows past MAX_NO_ELEMENT; and when the audit policy
(UITests/AuditPolicy.swift) records a probe on an Xcode that
.github/macos.env no longer names, or its copy of the line-limited
identifiers drifts from WSIELineLimitID.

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
AUDIT_POLICY = ROOT / "UITests" / "AuditPolicy.swift"
MACOS_ENV = ROOT / ".github" / "macos.env"
SCREENSHOTS_WORKFLOW = ROOT / ".github" / "workflows" / "screenshots.yml"
TOKENS = ROOT / "design" / "tokens.json"
WAIVER_FIELDS = ("identifier", "configs", "reason")
NO_ELEMENT_FIELDS = ("state", "config", "text", "count", "probeRun", "owner", "probedOnXcode", "reason")
# The design owner reviews the list once it passes this many entries
# (DesignDoc.md, section 9). Raise it only with that review on record.
MAX_WAIVERS = 10
# Same owner and rule for the noElement list: each entry is a probe-backed
# exception to "a finding with no element fails", so the list stays short.
MAX_NO_ELEMENT = 3

ALLOW = re.compile(r"//\s*design-lint:\s*allow\b(.*)$")

SYSTEM_COLORS = (
    "red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|"
    "white|gray|black|primary|secondary|accentColor"
)
# Color.clear is allowed: it is the absence of a fill, not a color choice.

# Only Typography.swift may do this (the generated tokens are not scanned).
FONT_OUTSIDE_TYPOGRAPHY = "font set outside Typography.swift; use .wsieText or .wsieStressed"
LINES_OUTSIDE_TYPOGRAPHY = "line limit set outside Typography.swift; use .wsieLineLimit, which lifts it at accessibility sizes"
TYPOGRAPHY_ONLY = {FONT_OUTSIDE_TYPOGRAPHY, LINES_OUTSIDE_TYPOGRAPHY}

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
    # A line cap must lift at accessibility sizes (DesignDoc.md, section 6).
    (re.compile(r"\.(?:lineLimit|truncationMode)\s*\("), LINES_OUTSIDE_TYPOGRAPHY),
]

# A fixed or capped height on a view with text clips the text when it grows
# (DesignDoc.md, section 6). `.infinity` is a fill, not a cap.
FRAME_CALL = re.compile(r"\.frame\s*\(")
FIXED_HEIGHT = re.compile(r"(?<!\w)(?:height|maxHeight)\s*:\s*([^,]+)")
# Chain heads that cannot hold text. Anything else (Text, a stack, a scroll
# view, a custom view) may.
TEXT_FREE_HEADS = {
    "Circle", "Rectangle", "RoundedRectangle", "UnevenRoundedRectangle", "Capsule", "Ellipse",
    "Image", "WSIESymbol", "Color", "WSIEColor", "Divider", "Spacer",
}
FIRST_WORD = re.compile(r"\s*(\w*)")
MODIFIER_LINE = re.compile(r"[ \t]*\.")
FIXED_HEIGHT_MESSAGE = "fixed height on a view that may hold text; use minHeight so the text can grow"

# Run on string literal contents only. A figure and its unit joined by a
# plain space can break apart at the end of a line (DesignDoc.md, section 6).
SPLIT_UNIT = re.compile(r"(?:\d|\))[ ](?:mi|km|m|ft|min|mins|h|hr|hrs|s|ms)\b")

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


def chain_head(code, index):
    """The first word of the view a modifier at `index` applies to: walks
    back over `.modifier` lines and bracketed blocks to the line that starts
    the chain, or to the bracket the chain sits in."""
    depth = 0
    i = index - 1
    while i >= 0:
        ch = code[i]
        if ch in ")]}":
            depth += 1
        elif ch in "([{":
            if depth == 0:
                break
            depth -= 1
        elif ch == "\n" and depth == 0 and not MODIFIER_LINE.match(code, i + 1):
            break
        i -= 1
    return FIRST_WORD.match(code, i + 1).group(1)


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
        if message in TYPOGRAPHY_ONLY and path == TYPOGRAPHY_FILE:
            continue
        for match in pattern.finditer(code):
            report(match.start(), message)

    if path != MOTION_FILE:
        for pattern, message in MOTION_ONLY:
            for match in pattern.finditer(code):
                report(match.start(), message)

    for match in FRAME_CALL.finditer(code):
        argument = argument_after(code, match.end(), whole_call=True)
        capped = any(value.strip() != ".infinity" for value in FIXED_HEIGHT.findall(argument))
        if capped and chain_head(code, match.start()) not in TEXT_FREE_HEADS:
            report(match.start(), FIXED_HEIGHT_MESSAGE)

    for match in MEASURE.finditer(code):
        argument = argument_after(code, match.end(), whole_call=match.group(0).endswith("("))
        for number in NUMBER.finditer(argument):
            if number.group(1) not in ALLOWED_NUMBERS:
                report(match.end() + number.start(), f"literal {number.group(1)} in {match.group(0).strip(' :(')}; use a token")

    for start, text in strings:
        for claim in DIET_CLAIM.finditer(text):
            report(start + claim.start(), f"diet claim \"{claim.group(0)}\" in copy; diet lines come from the catalogue "
                          "and say \"typical recipe; confirm with the restaurant\"")
        for split in SPLIT_UNIT.finditer(text):
            report(start + split.start(), f"figure and unit \"{split.group(0)}\" joined by a plain space; "
                                          "use a non-breaking space (\\u{00A0}) so they stay on one line")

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


def toured_pages(registry):
    """The gallery pages in TourRegistry.swift, one per `.gallery("<page>")`
    line, in order (a repeat stays, so check_tour can report it)."""
    return re.findall(r"\.gallery\(\s*\"(\w+)\"", registry)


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
    toured = toured_pages(registry)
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


def tour_configs():
    """{config: True when it runs at an accessibility text size} from the
    screenshots.yml matrix."""
    rows = re.findall(r"\bconfig:\s*([\w-]+)[^}\n]*?\btext_size:\s*\"?(\w*)", SCREENSHOTS_WORKFLOW.read_text(encoding="utf-8"))
    return {config: "Accessibility" in size for config, size in rows}


def line_limit_ids(typography=None):
    """The WSIELineLimitID raw values: the elements .wsieLineLimit caps."""
    typography = TYPOGRAPHY_FILE.read_text(encoding="utf-8") if typography is None else typography
    enum = re.search(r"enum WSIELineLimitID\b[^{]*\{(.*?)\n\}", typography, re.S)
    return set(re.findall(r"\bcase\s+\w+\s*=\s*\"([^\"]+)\"", enum.group(1))) if enum else set()


def check_waivers(waivers=None, identifiers=None, configs=None):
    """Every clipped-text waiver has the fields DesignDoc.md section 9 asks
    for, names a capped element (only those can fail the tour), and lists
    only configurations that exist and run at default text sizes."""
    if waivers is None:
        waivers = json.loads(AUDIT_WAIVERS.read_text(encoding="utf-8"))["waivers"]
    if identifiers is None:
        identifiers = line_limit_ids()
    configs = tour_configs() if configs is None else configs
    where = "AuditWaivers.json"
    problems = []
    if len(waivers) > MAX_WAIVERS:
        problems.append(f"{where}: {len(waivers)} waivers, more than {MAX_WAIVERS}; send the list for design review")
    seen = set()
    for number, waiver in enumerate(waivers, 1):
        unknown = sorted(set(waiver) - set(WAIVER_FIELDS))
        if unknown:
            problems.append(f"{where}: waiver {number} has unknown field {', '.join(unknown)}; only textClipped "
                            "findings can be waived, keyed by identifier and configs")
        missing = [field for field in WAIVER_FIELDS if not waiver.get(field)]
        if missing:
            # An empty configs list would apply nowhere and never be reported unused.
            problems.append(f"{where}: waiver {number} has no {', '.join(missing)}")
            continue
        if waiver["identifier"] not in identifiers:
            problems.append(f"{where}: waiver {number} names identifier '{waiver['identifier']}', which is not a "
                            "WSIELineLimitID value; only capped text fails the tour")
        for config in waiver["configs"]:
            if config not in configs:
                problems.append(f"{where}: waiver {number} names configuration '{config}', which screenshots.yml lacks")
            elif configs[config]:
                problems.append(f"{where}: waiver {number} names {config}, an accessibility text size; "
                                "nothing truncates there, so fix the view")
            key = (waiver["identifier"], config)
            if key in seen:
                problems.append(f"{where}: waiver {number} repeats {waiver['identifier']} in {config}")
            seen.add(key)
    return problems


def tour_state_names(registry=None):
    """The TourState names in TourRegistry.swift: `name: "..."` lines and
    `.gallery("<page>")` lines, which name gallery-<page>."""
    registry = TOUR_REGISTRY.read_text(encoding="utf-8") if registry is None else registry
    named = re.findall(r"^\s*name:\s*\"([\w-]+)\"", registry, re.M)
    return set(named) | {f"gallery-{page}" for page in toured_pages(registry)}


def xcode_version(macos_env=None):
    """XCODE_VERSION from .github/macos.env, or None when it names none."""
    macos_env = MACOS_ENV.read_text(encoding="utf-8") if macos_env is None else macos_env
    match = re.search(r"^XCODE_VERSION=(\S+)", macos_env, re.M)
    return match.group(1) if match else None


def check_no_element(entries=None, states=None, xcode=None, configs=None):
    """Every noElement entry (textClipped findings with no element, accepted
    on one state in one configuration) names a toured state and a tour
    configuration, has every field DesignDoc.md section 9 asks for, a
    positive count, a numeric probe run, and was probed on the Xcode that
    .github/macos.env names."""
    if entries is None:
        # The key is required: the tour's decoder throws without it.
        entries = json.loads(AUDIT_WAIVERS.read_text(encoding="utf-8"))["noElement"]
    states = tour_state_names() if states is None else states
    xcode = xcode_version() if xcode is None else xcode
    configs = tour_configs() if configs is None else configs
    where = "AuditWaivers.json"
    problems = []
    if len(entries) > MAX_NO_ELEMENT:
        problems.append(f"{where}: {len(entries)} noElement entries, more than {MAX_NO_ELEMENT}; "
                        "send the list for design review")
    seen = set()
    for number, entry in enumerate(entries, 1):
        label = f"{where}: noElement entry {number}"
        unknown = sorted(set(entry) - set(NO_ELEMENT_FIELDS))
        if unknown:
            problems.append(f"{label} has unknown field {', '.join(unknown)}")
        missing = [field for field in NO_ELEMENT_FIELDS if field not in entry or entry[field] in ("", None)]
        if missing:
            problems.append(f"{label} has no {', '.join(missing)}")
            continue
        strings = [field for field in NO_ELEMENT_FIELDS if field != "count" and not isinstance(entry[field], str)]
        if strings:
            problems.append(f"{label}: {', '.join(strings)} must be text")
            continue
        if entry["state"] not in states:
            problems.append(f"{label} names state '{entry['state']}', which TourRegistry.swift lacks")
        if entry["config"] not in configs:
            problems.append(f"{label} names configuration '{entry['config']}', which screenshots.yml lacks")
        count = entry["count"]
        if isinstance(count, bool) or not isinstance(count, int) or count < 1:
            problems.append(f"{label}: count must be a whole number of findings, 1 or more")
        if not entry["probeRun"].isdigit():
            problems.append(f"{label}: probeRun must be the screenshots run id, digits only")
        if entry["probedOnXcode"] != xcode:
            problems.append(f"{label} was probed on Xcode {entry['probedOnXcode']}, but .github/macos.env names "
                            f"{xcode or 'no XCODE_VERSION'}; rerun the probe on that Xcode and update the entry")
        key = (entry["state"], entry["config"])
        if key in seen:
            problems.append(f"{label} repeats {entry['state']} in {entry['config']}")
        seen.add(key)
    return problems


def check_audit_policy(policy=None, macos_env=None, typography=None):
    """Every report-only audit rule was probed on the Xcode that
    .github/macos.env names, and the policy's copy of the line-limited
    identifiers matches WSIELineLimitID."""
    policy = AUDIT_POLICY.read_text(encoding="utf-8") if policy is None else policy
    where = "AuditPolicy.swift"
    problems = []

    named = xcode_version(macos_env) or "no XCODE_VERSION"
    probes = re.findall(r"\bprobedOnXcode:\s*\"([^\"]*)\"", policy)
    if not probes:
        problems.append(f"{where}: no probedOnXcode found; every AuditExemption records the Xcode it was probed on")
    for probe in sorted(set(probes)):
        if probe != named:
            problems.append(f"{where}: an exemption was probed on Xcode {probe}, but .github/macos.env names {named}; "
                            "rerun the probe on that Xcode and update reason and probedOnXcode")

    capped = line_limit_ids(typography)
    copy = re.search(r"\blineLimited:\s*Set<String>\s*=\s*\[([^\]]*)\]", policy)
    copied = set(re.findall(r"\"([^\"]+)\"", copy.group(1))) if copy else set()
    if not capped:
        problems.append("Typography.swift: WSIELineLimitID not found or empty")
    if capped != copied:
        problems.append(f"{where}: lineLimited {sorted(copied)} must equal WSIELineLimitID's values {sorted(capped)}")
    return problems


# ---------------------------------------------------------------- color pairs

COLOR_TOKEN = re.compile(r"\bWSIEColor\s*\.\s*(\w+)")
COLOR_VIEW = re.compile(r"\{?\s*WSIEColor\s*\.\s*\w+\s*\}?")
STRUCT = re.compile(r"\bstruct\s+(\w+)[^{]*\{")
# The call a color sits in says what the color does there.
FILL_CALLS = {"background", "fill", "presentationBackground"}
EDGE_CALLS = {"strokeBorder", "stroke", "overlay"}
MARK_CALLS = {"WSIESymbol", "tint"}
TEXT_CALL = re.compile(r"\.wsieText\s*\(")
PRESS_STYLE = re.compile(r"\bWSIEPressStyle\s*\(")
PRESS_FILE = SOURCES / "WSIEDesign" / "Components" / "PressStyle.swift"
# Draws the pressable surfaces; their fills count where WSIEPressStyle is used.
PRESS_BODY = "WSIEPressBody"
# The pair kinds that cover each use: text needs a text pair; a symbol or
# spinner (mark) a UI pair or better. Fills and edges are checked apart.
COVERS = {"text": {"text"}, "mark": {"text", "ui"}}


def enclosing_call(code, index):
    """The name before the innermost open parenthesis around `index`, or ''."""
    depth = 0
    i = index - 1
    while i >= 0:
        ch = code[i]
        if ch in ")]}":
            depth += 1
        elif ch in "([{":
            if depth == 0:
                if ch != "(":
                    return ""
                name = re.search(r"(\w+)\s*$", code[:i])
                return name.group(1) if name else ""
            depth -= 1
        i -= 1
    return ""


def scopes(code):
    """(name, start, end) for each struct body, innermost found by span."""
    found = []
    for match in STRUCT.finditer(code):
        start = match.end() - 1
        depth, i = 0, start
        while i < len(code):
            if code[i] == "{":
                depth += 1
            elif code[i] == "}":
                depth -= 1
                if depth == 0:
                    break
            i += 1
        found.append((match.group(1), start, i))
    return found


def scope_of(found, index, fallback):
    inside = [s for s in found if s[1] <= index <= s[2]]
    return min(inside, key=lambda s: s[2] - s[1])[0] if inside else fallback


def press_surfaces(code):
    """{surface case: fill roles} from WSIEPressBody's `background`, or None
    when the file no longer has the shape this reads, so the check fails
    instead of dropping the press fills without a word."""
    body = re.search(r"private var background\b(.*?)\n    }\n", code, re.S)
    resting = re.search(r"private var restingFill\b(.*?)\n    }\n", code, re.S)
    if not body or not resting:
        return None
    resting_roles = COLOR_TOKEN.findall(resting.group(1))
    surfaces = {}
    parts = re.split(r"\bcase\s+\.(\w+)", body.group(1))
    for name, text in zip(parts[1::2], parts[2::2]):
        roles = [m.group(1) for m in COLOR_TOKEN.finditer(text) if enclosing_call(text, m.start()) in FILL_CALLS]
        if "restingFill" in text:
            roles += resting_roles
        surfaces[name] = set(roles)
    return surfaces


def color_uses(path, surfaces):
    """[(scope, role, use, line)] where use is text, mark, fill or edge."""
    raw = path.read_text(encoding="utf-8")
    code = blank_strings_and_comments(raw)
    raw_lines = raw.splitlines()
    found = scopes(code)
    fallback = f"<{path.name}>"
    uses = []

    def add(index, role, use):
        line_no = line_of(code, index)
        if ALLOW.search(raw_lines[line_no - 1] if line_no - 1 < len(raw_lines) else ""):
            return
        scope = scope_of(found, index, fallback)
        if scope != PRESS_BODY:
            uses.append((scope, role, use, line_no))

    code_lines = code.split("\n")
    for match in COLOR_TOKEN.finditer(code):
        call = enclosing_call(code, match.start())
        # A color alone on its line is a view: it fills the space it is given.
        alone = COLOR_VIEW.fullmatch(code_lines[line_of(code, match.start()) - 1].strip())
        use = ("fill" if call in FILL_CALLS or alone else "edge" if call in EDGE_CALLS
               else "mark" if call in MARK_CALLS else "text")
        add(match.start(), match.group(1), use)
    for match in TEXT_CALL.finditer(code):
        if "color:" not in argument_after(code, match.end(), whole_call=True):
            add(match.start(), "textPrimary", "text")
    for match in PRESS_STYLE.finditer(code):
        argument = argument_after(code, match.end(), whole_call=True)
        for name in re.findall(r"\.(\w+)", argument):
            for role in sorted(surfaces.get(name, ())):
                add(match.start(), role, "fill")
    return uses


def check_color_pairs(tokens=None, files=None):
    """Every color a view draws is a declared pair (tokens.json), so the
    contrast math in gen_tokens.py covers what ships:

      - text and symbols in a view with no fill of its own beyond the page
        grounds must be declared on every page ground;
      - a view that draws its own non-page fill (a pin, a diet box, a primary
        button) names itself in the `views` of each pair it draws, and every
        such fill is in one of those pairs;
      - an edge is an edge in contrastEdges or a decorative color;
      - every `views` entry is a view that still draws that pair."""
    if tokens is None:
        tokens = json.loads(TOKENS.read_text(encoding="utf-8"))
    if files is None:
        files = list(swift_files())
    roles = set(tokens["color"]["light"])
    grounds = tokens["contrastGrounds"]
    page = set(grounds["page"])
    decorative = {entry["color"] for entry in grounds["decorative"]}
    edges = {edge["edge"] for edge in tokens["contrastEdges"]["edges"]}
    # gen_tokens.py checks each edge against its fills and surroundings as
    # UI pairs, so a symbol in an edge color on those grounds is covered too.
    pairs = tokens["contrastPairs"] + [
        {"fg": edge["edge"], "bg": bg, "kind": "ui"}
        for edge in tokens["contrastEdges"]["edges"] for bg in [*edge["fills"], *edge["around"]]
    ]
    problems = []
    surfaces = press_surfaces(blank_strings_and_comments(PRESS_FILE.read_text(encoding="utf-8")))
    if not surfaces:
        problems.append(f"{PRESS_FILE.name}: no `background` switch or `restingFill` found; "
                        "update press_surfaces in lint_design.py so press fills stay checked")
        surfaces = {}

    views = {}
    for path in files:
        where = path.relative_to(ROOT).as_posix() if ROOT in path.parents else path.name
        for scope, role, use, line_no in color_uses(path, surfaces):
            if role in roles:
                views.setdefault(scope, []).append((role, use, f"{where}:{line_no}"))

    def kinds(fg, bg, claimed_by=None):
        return {p["kind"] for p in pairs if p["fg"] == fg and p["bg"] == bg
                and (claimed_by is None or claimed_by in p.get("views", []))}

    for scope, used in sorted(views.items()):
        fills = {role for role, use, _ in used if use == "fill"}
        own = fills - page - decorative
        claims = [p for p in pairs if scope in p.get("views", [])]
        claimed_fg = {p["fg"] for p in claims}
        for role, use, where in used:
            if use == "edge":
                if role not in edges and role not in decorative:
                    problems.append(f"{where}: {role} drawn as an edge; add it to contrastEdges")
                continue
            if use == "fill":
                if role in page or role in decorative:
                    continue
                if not any(p["bg"] == role or p["fg"] == role for p in claims):
                    problems.append(f"{where}: {scope} fills with {role} but names no pair on it; "
                                    f"add {scope} to the views of a contrastPairs entry")
                continue
            need = COVERS[use]
            if role in claimed_fg:
                if not any(kinds(role, bg, scope) & need for bg in fills | page):
                    problems.append(f"{where}: {scope} claims {role} only on grounds it does not draw on, "
                                    f"or with a pair too weak for {use}")
                continue
            if own:
                problems.append(f"{where}: {scope} draws {role} {use} and fills {', '.join(sorted(own))}; "
                                f"name the pair it sits on with views: [\"{scope}\"]")
                continue
            missing = [bg for bg in sorted(page) if not kinds(role, bg) & need]
            if missing:
                problems.append(f"{where}: {role} {use} on the page grounds needs a {'/'.join(sorted(need))} pair "
                                f"on {', '.join(missing)}")
        drawn = {role for role, use, _ in used if use != "edge"}
        for pair in claims:
            if pair["fg"] not in drawn or (pair["bg"] not in fills and pair["bg"] not in page):
                problems.append(f"tokens.json: {pair['fg']} on {pair['bg']} names {scope}, which no longer draws it")
    for pair in pairs:
        for scope in pair.get("views", []):
            if scope not in views:
                problems.append(f"tokens.json: {pair['fg']} on {pair['bg']} names {scope}, which draws no color")
    return sorted(set(problems))


def main():
    failures = 0
    files = list(swift_files())
    for path in files:
        for line_no, message in lint_file(path):
            print(f"{path.relative_to(ROOT).as_posix()}:{line_no}: {message}")
            failures += 1
    for message in [*check_tour(), *check_waivers(), *check_no_element(), *check_audit_policy(),
                    *check_color_pairs(files=files)]:
        print(message)
        failures += 1
    if failures:
        print(f"design lint: {failures} problem(s)", file=sys.stderr)
        return 1
    print(f"design lint: {len(files)} files clean; every color pair declared; every gallery page is on the tour; audit waivers and policy well formed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
