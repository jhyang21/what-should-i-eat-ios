"""Design lint: keeps views on tokens and every gallery page on the tour.

    python scripts/lint_design.py

Fails (exit 1) when a view file:

  - builds a color, material or gradient, names a system color, or passes
    a style argument that is not a WSIE name or `.clear` (use WSIEColor),
  - uses a number other than 0 or 1 anywhere but a count: in a call (size,
    spacing, padding, margin, ratio, delay, sleep...), as a bare literal,
    or in a named constant that reaches such a call in any scanned file
    (use WSIESize, WSIESpace, WSIERadius, WSIEMove, WSIEDuration...),
  - calls SwiftUI motion API outside Motion.swift, PressStyle.swift and
    RevealTimeline.swift unless its argument is a `.wsie` name, or builds
    an animation curve or calls withAnimation outside Motion.swift (use
    WSIEMotion with wsieAnimation or withWSIEAnimation),
  - sets or builds a font outside Typography.swift and the generated tokens
    (use .wsieText, or .wsieStressed for a bold run inside a line),
  - sets a line limit or truncation, or clamps Dynamic Type, outside
    Typography.swift (use .wsieLineLimit, which lifts the limit at
    accessibility sizes),
  - sets a fixed `height:` or a finite `maxHeight:` in `.frame`, or a
    vertical containerRelativeFrame, on a view that may hold text (anything
    but a shape, image, symbol, color, divider or spacer whose overlays and
    backgrounds hold no text; use minHeight),
  - applies `.wsieShadow` to anything but a filled shape, right after its
    `.fill` (on a view with content, each text and image casts its own
    shadow; DesignDoc.md, section 1), or calls `.shadow` outside
    Elevation.swift,
  - sets a sheet's detents: every sheet opens at full height, the system's
    default (DesignDoc.md, section 2, Sheet),
  - reads Reduce Motion outside Motion.swift (CLAUDE.md, Design),
  - has copy (a string literal) that makes a diet claim: "safe", "free
    from", "allergy-friendly" or "<x>-free" (CLAUDE.md, Diet safety), that
    builds an "Ask without" line ("Usually made with", "Ask for it
    without", "Ask for the ... version") outside
    Components/Diet.swift (use WSIEDietCopy), or joins a figure to its unit
    with a plain space ("6 min"; use U+00A0),
  - scrolls vertically (a `ScrollView` that is not horizontal only, a
    `List` or a `Form`) outside WSIEScrollPage (Components/ScrollPage.swift),
    which puts a solid backdrop over the status bar (DesignDoc.md, section 2,
    Scrolling); a scroll view that never reaches the status bar gives its
    reason on the line,
  - names `LazyVStack` or `LazyHStack`: text rows in a lazy stack fail the
    dynamicType audit (DesignDoc.md, section 6); a stack that holds no text
    gives its reason on the line,
  - is a gallery file with a line of code outside a `#if DEBUG` block, or
    names a gallery symbol outside a `#if DEBUG` block, so no gallery code
    reaches Release,

and when a view draws a color pair that design/tokens.json does not declare
(so gen_tokens.py's contrast math covers every pair that ships; see
check_color_pairs), when the screenshot tour misses a gallery page or its
copied identifiers drift from the app's, or when a clipped-text waiver
(UITests/AuditWaivers.json) lacks a field or has an unknown one, names an
identifier no view passes to .wsieLineLimit, names an unknown configuration or one at an
accessibility text size, repeats, or the list grows past MAX_WAIVERS; when
an audit baseline entry (UITests/AuditBaseline.json) lacks a field or has
an unknown one, gives no reason, names a state the tour lacks, a type the
policy does not ratchet, no element type, a label not in lower case with
single spaces or a configuration the tour matrix lacks, or repeats; when the
audit policy (Packages/WSIEKit/Sources/TourAudit/AuditPolicy.swift)
records a probe on an Xcode that .github/macos.env no longer names, its
copy of the line-limited identifiers drifts from WSIELineLimitID or its
primary-button prefix from WSIEPrimaryID, or a timeout names a state, type or
configuration the tour lacks; when the gallery's longest place list differs
from PlaceFilters.maximumLimit; and when UITests/TourWeights.json misses a tour state or weighs an unknown one,
or the heaviest shard it predicts breaks the 30-minute rule (check_tour_time);
when a row of UITests/TourMatrix.json is malformed (check_tour_matrix); and
when an entry of UITests/TourPending.json is malformed or names a registered
state (check_tour_pending); when a feature fixture and the tour's
.fixture lines or the areas' copied ids disagree (check_feature_tour);
when a UI test finds an element by its words, or by an area's id that
is not declared, when no view carries an area's id, and when the tour's
copy of a primary button's id is built without its prefix, or another id
with it (check_ui_test_ids);
when feature code breaks a rule of docs/app-spec.md, section 5, or
builds a second telemetry queue store (check_feature_rules); when an
area's seam and the seam table of docs/app-spec.md, 3.2 disagree on a name
or a label (check_seams); when RootScene stops hosting the shell's haptics
player once, or other code hosts or makes one (check_haptics_host);
when an HStack holds two text buttons (check_text_button_rows);
when an Identifiable type in WSIEFeatures is not nonisolated
(check_nonisolated_identifiable); when a function there saves or removes a
saved meal and does not raise mealsChanged (check_saved_meal_writes); when shipped
code outside WSIEData and a *Fixtures.swift file calls HistoryMark's
.unbound( (check_unbound_marks); when a rule of UITests/AuditComponents.json
is malformed, states a token pair that misses its bar or its computed ratio,
shares its identifier with other code, or accepts clipped text that an
accessibility size does not judge (check_accepted_components); when a
catalogue dish's art breaks one of the seven checks of
scripts/gen_dish_art.py (food the dish lacks, a class its claims exclude, no
food at all and so on), or WSIEDesign's DishArt.json is stale
(check_dish_art); and when a UI test forms a key path to a screen element's
property (check_ui_test_key_paths).

Scanned: Swift files in App/ and in WSIEDesign and every Package.swift
target that depends on it (not *.generated.swift); a file elsewhere that
imports SwiftUI fails. String literals and comments are blanked for the code rules, so copy
and doc comments may hold numbers; the diet rule reads string literals only.

To allow one line, end it with `// design-lint: allow <reason>`. The reason
is required and shows in review.

Standard library only.
"""

import json
import re
import sys
from pathlib import Path

# -I leaves the script's folder off sys.path; gen_dish_art sits beside this file.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_dish_art  # noqa: E402
import gen_tokens  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
KIT = ROOT / "Packages" / "WSIEKit"
SOURCES = KIT / "Sources"
PACKAGE = KIT / "Package.swift"
APP_DIR = ROOT / "App"
DESIGN_DIR = SOURCES / "WSIEDesign"
MOTION_FILE = DESIGN_DIR / "Motion.swift"
# The files that may build motion: the named motions and transitions, the
# press sink, and the reveal's staged timeline (DesignDoc.md, section 4).
PRESS_FILE = DESIGN_DIR / "Components" / "PressStyle.swift"
DIET_FILE = DESIGN_DIR / "Components" / "Diet.swift"
MOTION_FILES = {MOTION_FILE, PRESS_FILE, DESIGN_DIR / "RevealTimeline.swift"}
TYPOGRAPHY_FILE = DESIGN_DIR / "Typography.swift"
ELEVATION_FILE = DESIGN_DIR / "Elevation.swift"
SCROLL_PAGE_FILE = DESIGN_DIR / "Components" / "ScrollPage.swift"
GALLERY_DIR = DESIGN_DIR / "Gallery"
GALLERY_ROUTE = GALLERY_DIR / "GalleryRoute.swift"
GALLERY_PAGES = GALLERY_DIR / "GalleryPages.swift"
TOUR_REGISTRY = ROOT / "UITests" / "TourRegistry.swift"
STATES_FILE = DESIGN_DIR / "Components" / "States.swift"
BUTTONS_FILE = DESIGN_DIR / "Components" / "Buttons.swift"
CHIPS_FILE = DESIGN_DIR / "Components" / "Chips.swift"
TOKENS_FILE = DESIGN_DIR / "Tokens.generated.swift"
SEGMENTED_FILE = DESIGN_DIR / "Components" / "Segmented.swift"
ANNOUNCE_FILE = DESIGN_DIR / "Announce.swift"
YELP_FILE = DESIGN_DIR / "Components" / "Yelp.swift"
AUDIT_WAIVERS = ROOT / "UITests" / "AuditWaivers.json"
AUDIT_BASELINE = ROOT / "UITests" / "AuditBaseline.json"
AUDIT_COMPONENTS = ROOT / "UITests" / "AuditComponents.json"
AUDIT_POLICY = SOURCES / "TourAudit" / "AuditPolicy.swift"
PLACE_FILTERS = SOURCES / "WSIEServices" / "Places" / "PlaceFilters.swift"
GALLERY_SAMPLES = GALLERY_DIR / "GallerySamples.swift"
MACOS_ENV = ROOT / ".github" / "macos.env"
TOKENS = ROOT / "design" / "tokens.json"
TOUR_WEIGHTS = ROOT / "UITests" / "TourWeights.json"
# The full tour's jobs, one row each, in the shape of a workflow matrix:
# screenshots.yml's scope job hands them to its tour job
# (scripts/screenshots/tour_scope.py), and check_tour_matrix holds them to
# one shape.
TOUR_MATRIX = ROOT / "UITests" / "TourMatrix.json"
MATRIX_FIELDS = {"device": ("large", "small"), "config": None, "appearance": ("light", "dark"), "text_size": None}
# Planned tour states that wait on a lower-layer change, each with its gap
# (docs/app-spec.md, Gaps). check_full_tour.py fails a ready pull request
# while any is listed.
TOUR_PENDING = ROOT / "UITests" / "TourPending.json"
PENDING_FIELDS = ("name", "area", "gap")
FEATURES_DIR = SOURCES / "WSIEFeatures"
UI_TESTS_DIR = ROOT / "UITests"
TOUR_AREAS_DIR = UI_TESTS_DIR / "Areas"
# Area: the prefixes of its tour state names (docs/app-spec.md, 3.3 and 7.1).
# The shell's own screens (the launch failure screen, D7) are an area too.
# A draft pull request from the branch named for an area tours only these.
TOUR_AREAS = {
    "shell": ("shell-",),
    "decide": ("decide-", "reveal-"),
    "nearby": ("nearby-",),
    "meals": ("meals-",),
    "settings": ("settings-",),
}
# An area's folder in WSIEFeatures is its name capitalised; its ids are the
# enum `<Folder>ID` in `<Folder>/<Folder>IDs.swift`, mirrored by
# `TourID.<Folder>` in UITests/Areas/<Folder>Tour.swift (app-spec 3.3).
# `FeatureTourID` sits beside the shell's ids.
AREA_FOLDERS = {area.capitalize(): area for area in TOUR_AREAS}
FEATURE_TOUR_ID_FILE = Path("Shell/ShellIDs.swift")
# A feature fixture in a *Fixtures.swift: `FeatureFixture(` or an area's
# own helper (a free function, lower case, not a member call) whose first
# argument is a name with an area's prefix: `decide("decide-home", ...)`.
# A view's `Text("decide-x")` or `.accessibilityIdentifier("meals-row")`
# is not one.
FIXTURE_NAME = re.compile(
    r"(?<![\w.])(?:FeatureFixture|[a-z]\w*)\(\s*\"((?:" + "|".join(re.escape(p) for ps in TOUR_AREAS.values() for p in ps) + r")[a-z0-9-]+)\"")
# A registry line for a feature state, and the same with its ready id.
FIXTURE_LINE = r"\.fixture\(\s*\"([\w-]+)\""
TOUR_FIXTURE = re.compile(r"^\s*" + FIXTURE_LINE + r"\s*,\s*ready:\s*TourID\.(\w+)\.(\w+)", re.M)
# The longest a tour step may run before its configuration needs another
# shard: the 30-minute rule (DesignDoc.md, section 10, Workflow), well
# inside the step's 55-minute limit in screenshots.yml. check_tour_time
# holds the predicted split to it, and contact_sheet.py warns when a run
# passes it.
TOUR_STEP_BUDGET = 30 * 60
# Seconds a tour step spends outside its states: starting xcodebuild and the
# app, the second clear-top read and writing the result bundle. The evidence,
# owner and change condition are in DesignDoc.md, section 10, Workflow.
TOUR_OVERHEAD = 420
# The most audit calls, per configuration in one screenshots run, that
# AuditLedger.retry may give a second call after the audit's time limit;
# contact_sheet.py fails a run over it. The evidence, owner and removal
# condition are in DesignDoc.md, section 9.
AUDIT_RETRY_CEILING = 1
# contact_sheet.py warns when a state's measured seconds and its weight
# differ by more than this factor either way, so stale weights are seen.
# The evidence, owner and change condition are in DesignDoc.md, section 10.
STALE_WEIGHT_FACTOR = 2
WAIVER_FIELDS = ("state", "type", "identifier", "configs", "reason")
BASELINE_FIELDS = ("state", "type", "element", "identifier", "label", "configs", "reason")
# The design owner reviews the list once it passes this many entries
# (DesignDoc.md, section 9). Raise it only with that review on record.
MAX_WAIVERS = 10

# A fixture's list of places with names past two lines.
LONG_PLACES = re.compile(r"\blong\w*Places\b")

ALLOW = re.compile(r"//\s*design-lint:\s*allow\b(.*)$")

# Color: an allowlist. Only the generated tokens (not scanned) build colors.
# Any constructor or member of a color or shape-style type is refused, except
# Color.clear, the absence of a fill. A style argument must be a WSIEColor
# role, a variable, `.clear` or a `.wsie*` name (STYLE_CALLS below).
COLOR_TYPES = (
    "Color|UIColor|CGColor|NSColor|Material|Gradient|LinearGradient|RadialGradient|AngularGradient|"
    "EllipticalGradient|MeshGradient|AnyGradient|HierarchicalShapeStyle|ForegroundStyle|BackgroundStyle|"
    "TintShapeStyle|SeparatorShapeStyle|SelectionShapeStyle|ImagePaint"
)
COLOR_MESSAGE = "color or style built outside the tokens; use a WSIEColor role"
# Calls whose unlabeled arguments are a color or style (`shadow` takes it as
# `color:`). `background`, `overlay` and the like also take views; a view
# argument is not an implicit member, so the same test serves.
STYLE_CALLS = {
    "foregroundStyle", "foregroundColor", "fill", "stroke", "strokeBorder", "tint", "accentColor", "border",
    "backgroundStyle", "colorMultiply", "listItemTint", "listRowBackground", "toolbarBackground", "AnyShapeStyle",
    "background", "overlay", "presentationBackground", "containerBackground", "shadow",
}
STYLE_CALL = re.compile(rf"(?<!\w)\.?({'|'.join(sorted(STYLE_CALLS))})\s*\(")
# An implicit member at the top of an expression: `.red`, `cond ? .a : .b`.
# A member after `==` or `!=` is a compared value, so `=` is not a start.
IMPLICIT_MEMBER = re.compile(r"(?:^|[(\[,?:{])\s*\.(\w+)")
STYLE_OK_MEMBER = re.compile(r"wsie\w*|clear")
# A color constant declared with an implicit member: `let c: Color = .red`,
# `var c: some ShapeStyle { .tint }`.
COLOR_CONSTANT = re.compile(
    r"(?::\s*(?:Color|some\s+ShapeStyle|any\s+ShapeStyle|AnyShapeStyle)\??\s*(?:=|\{)"
    r"|->\s*(?:Color|some\s+ShapeStyle|any\s+ShapeStyle|AnyShapeStyle)\??\s*\{)\s*\.(?!wsie|clear\b)\w+"
)

# Only Typography.swift may do this (the generated tokens are not scanned).
FONT_OUTSIDE_TYPOGRAPHY = "font set outside Typography.swift; use .wsieText or .wsieStressed"
LINES_OUTSIDE_TYPOGRAPHY = "line limit set outside Typography.swift; use .wsieLineLimit, which lifts it at accessibility sizes"
CLAMP_OUTSIDE_TYPOGRAPHY = ("Dynamic Type clamped outside Typography.swift; text grows with the reader's setting "
                            "(DesignDoc.md, section 6)")
TYPOGRAPHY_ONLY = {FONT_OUTSIDE_TYPOGRAPHY, LINES_OUTSIDE_TYPOGRAPHY, CLAMP_OUTSIDE_TYPOGRAPHY}
LAZY_STACK = ("lazy stack; text rows in one fail the dynamicType audit, so use a plain stack and build a long list "
              "a window at a time (DesignDoc.md, section 6)")

SHEET_DETENTS = ("sheet height set by detents; leave them out, so the sheet opens at full height: iOS draws a lower one "
                 "scaled down, which takes its tap targets under the 44 pt minimum")

RAW_SHADOW = "shadow built outside Elevation.swift; use .wsieShadow with a WSIEShadow, on a filled shape"

# (pattern, message). Run on text with strings and comments blanked.
FORBIDDEN = [
    (re.compile(r"\bshadow\s*\("), RAW_SHADOW),
    (re.compile(rf"\b(?:{COLOR_TYPES})\s*(?:\.\s*init\s*)?\("), COLOR_MESSAGE),
    (re.compile(rf"\b(?:{COLOR_TYPES})\s*\.\s*(?!clear\b)\w+"), COLOR_MESSAGE),
    (re.compile(r"#colorLiteral"), "color literal; use a WSIEColor role"),
    (COLOR_CONSTANT, "color constant from a system style; use a WSIEColor role"),
    # Any `.font(...)` modifier or `.font` property: type is set only by
    # .wsieText / .wsieStressed, so Bold Text and tracking cannot be skipped.
    (re.compile(r"(?<!\w)\.font\b"), FONT_OUTSIDE_TYPOGRAPHY),
    (re.compile(r"\bFont\s*\.\s*(?:system|custom)\s*\("), FONT_OUTSIDE_TYPOGRAPHY),
    # Weight, design and width changes skip the Bold Text face swap too.
    (re.compile(r"\.(?:fontWeight|fontDesign|fontWidth|bold|italic)\s*\("), FONT_OUTSIDE_TYPOGRAPHY),
    (re.compile(r"\bUIFont\s*\.\s*(?:systemFont|boldSystemFont)\b"), "system font; use .wsieText"),
    # A line cap must lift at accessibility sizes (DesignDoc.md, section 6).
    (re.compile(r"\.(?:lineLimit|truncationMode)\s*\("), LINES_OUTSIDE_TYPOGRAPHY),
    # Text follows the reader's size; nothing clamps or shrinks it.
    (re.compile(r"(?<!\w)\.(?:dynamicTypeSize|minimumScaleFactor)\s*\("), CLAMP_OUTSIDE_TYPOGRAPHY),
    (re.compile(r"\.(?:environment|transformEnvironment)\s*\(\s*\\\s*\.\s*(?:dynamicTypeSize|sizeCategory)\b"),
     CLAMP_OUTSIDE_TYPOGRAPHY),
    (re.compile(r"\bLazy[VH]Stack\b"), LAZY_STACK),
    (re.compile(r"\bpresentationDetents\s*\("), SHEET_DETENTS),
]

# A fixed or capped height on a view with text clips the text when it grows
# (DesignDoc.md, section 6). `.infinity` is a fill, not a cap.
FRAME_CALL = re.compile(r"\.frame\s*\(")
FIXED_HEIGHT = re.compile(r"(?<!\w)(?:height|maxHeight)\s*:\s*([^,]+)")
# A frame sized from its container's height is a fixed height too.
CONTAINER_FRAME = re.compile(r"\.containerRelativeFrame\s*\(")
SHAPE_TYPES = ("Circle", "Rectangle", "RoundedRectangle", "UnevenRoundedRectangle", "Capsule", "Ellipse")
# Chain heads that cannot hold text. Anything else (Text, a stack, a scroll
# view, a custom view) may.
TEXT_FREE_HEADS = {
    *SHAPE_TYPES, "Image", "WSIESymbol", "Color", "WSIEColor", "Divider", "Spacer",
}
# Names that may appear in a text-free overlay or background besides the
# heads above: token enums and shape strokes.
TEXT_FREE_NAMES = TEXT_FREE_HEADS | {
    "WSIESize", "WSIESpace", "WSIERadius", "WSIEMove", "StrokeStyle", "true", "false", "nil",
}
# Content a text-free chain may still hold: `Capsule().overlay(Text(x))`.
CONTENT_CALL = re.compile(r"\.(?:overlay|background)\b")
FIRST_WORD = re.compile(r"\s*(\w*)")
MODIFIER_LINE = re.compile(r"\s*\.")
FIXED_HEIGHT_MESSAGE = "fixed height on a view that may hold text; use minHeight so the text can grow"

SHADOW_CALL = re.compile(r"(?<!func )\bwsieShadow\s*\(")
SHAPE_PROPERTY = re.compile(rf"\b(?:var|let)\s+(\w+)\s*(?::\s*(?:some\s+)?|=\s*)(?:{'|'.join(SHAPE_TYPES)}|InsettableShape|Shape)\b")
SHADOW_MESSAGE = ("shadow on a view that is not a filled shape; put .wsieShadow right after the .fill of the shape "
                  "in its background, or its content casts shadows too")
SHAPE_PREFIX = re.compile(r"\s*(?:return\s+|(?:\w+\s+)*(?:let|var)\s+\w+\s*(?::[^=]*)?=\s*)?(?:self\s*\.\s*)?")

# Run on string literal contents only. A figure and its unit joined by a
# plain space can break apart at the end of a line (DesignDoc.md, section 6).
SPLIT_UNIT = re.compile(r"(?:\d|\))[ ](?:mi|km|m|ft|min|mins|h|hr|hrs|s|ms)\b")

# Run on string literal contents only. Diet lines come from catalogue data
# and always say "typical recipe; confirm with the restaurant".
DIET_CLAIM = re.compile(r"\bsafe\b|\bfree\s+from\b|\ballergy[-\s]friendly\b|\b\w+-free\b", re.I)

# Run on string literal contents only, outside DIET_FILE. The "Ask without"
# lines come only from WSIEDietCopy (docs/engine-spec.md, "Ask without").
# The pattern is the two line shapes, not the bare words, so copy such as
# "Ask for help" or "Made with love" passes; a restriction name is one to
# four words.
ASK_COPY = re.compile(r"\b(?:usually|sometimes)\s+made\s+with\b"
                      r"|\bask\s+for\s+(?:it\s+without|the\s+[^\s,.;:!?]+(?:\s+[^\s,.;:!?]+){0,3}\s+version)\b", re.I)

# The same names the ci.yml step "Release build has no gallery or fixtures"
# searches for.
GALLERY_SYMBOL = re.compile(r"\bWSIE(?:Component)?Gallery\w*|\bFeatureFixtures\b|\bPlainMap\w*")

# Only Motion.swift may do these.
MOTION_ONLY = [
    (re.compile(r"\bwithAnimation\b"), "withAnimation; use withWSIEAnimation"),
    (re.compile(r"\.\s*(?:spring|interpolatingSpring|interactiveSpring|easeIn|easeOut|easeInOut|linear|bouncy|snappy|smooth|timingCurve)\b(?!\s*:)"),
     "animation curve; use a WSIEMotion"),
    (re.compile(r"\b(?:Animation|AnyTransition|Transaction|ContentTransition|KeyframeAnimator|PhaseAnimator)\s*[.(]"),
     "motion built outside Motion.swift; use a WSIEMotion or a .wsie transition"),
    (re.compile(r"\baccessibilityReduceMotion\b|\bisReduceMotionEnabled\b"),
     "Reduce Motion read outside Motion.swift; use @WSIEReduceMotion or a WSIEMotion"),
]

# Only Announce.swift posts a VoiceOver announcement; everything else calls
# WSIEAnnounce.post(_:).
ANNOUNCEMENT = re.compile(r"\bAccessibilityNotification\s*\.\s*Announcement\b"
                          r"|\bUIAccessibility\s*\.\s*post\s*\(\s*notification\s*:\s*(?:UIAccessibility\s*\.\s*Notification\s*)?\.announcement\b")
ANNOUNCEMENT_MESSAGE = "VoiceOver announcement outside Announce.swift; use WSIEAnnounce.post(_:)"

# Views that set their own identifier, which one chained onto them would
# replace. Yelp's attribution views set their WSIEYelpID (Yelp.swift); a
# wrapper that hides the view from this pattern is caught by the tour's Yelp
# check instead. WSIEPrimaryButton sets WSIEPrimaryID's prefix, by which
# the UI tests find it; it takes `identifier:` instead.
YELP_ID_VIEWS = {"WSIEYelpAttribution", "WSIEYelpLogo", "WSIEYelpStars", "WSIEProviderAttribution"}
IDENTIFIER_CALL = re.compile(r"\.\s*(?:accessibilityIdentifier|wsieIdentifier)\s*\(")
YELP_ID_MESSAGE = ("accessibilityIdentifier on a Yelp attribution view; it sets its own WSIEYelpID, "
                   "which the tour looks for")
PRIMARY_ID_MESSAGE = ("accessibilityIdentifier on WSIEPrimaryButton; pass identifier: instead, so the button "
                      "keeps WSIEPrimaryID's prefix, by which the UI tests find it")
OWN_ID_VIEWS = {**{view: YELP_ID_MESSAGE for view in YELP_ID_VIEWS}, "WSIEPrimaryButton": PRIMARY_ID_MESSAGE}

# Vertical scrolling: only WSIEScrollPage builds it.
SCROLL_CONTAINER = re.compile(r"(?<![\w.])(ScrollView|List|Form)\s*(?=[({])")
DECLARATION_BEFORE = re.compile(r"\b(?:enum|struct|class|actor|protocol|extension)\s+$")
SCROLL_MESSAGE = ("vertical scroll container outside WSIEScrollPage; use WSIEScrollPage, which keeps scrolled "
                  "text off the status bar")

# Motion modifiers: an allowlist. Outside MOTION_FILES their argument must be
# a `.wsie*` name; the ones with no `.wsie*` form are refused there.
MOTION_CALL = re.compile(
    r"(?<!\w)(?:\.\s*(animation|transition|contentTransition|symbolEffect)\s*\("
    r"|\.\s*(transaction|phaseAnimator|keyframeAnimator)\b|\b(withTransaction)\b)"
)
WSIE_ARGUMENT = re.compile(r"\s*\.wsie\w*\s*(?:\([^()]*\))?\s*")
LABELED = re.compile(r"\s*\w+\s*:(?!:)")
MOTION_MESSAGE = "motion outside the motion files; use .wsieAnimation, withWSIEAnimation or a .wsie transition"

# Numbers: an allowlist. A literal other than 0 or 1 is refused unless it
# sits directly in one of these calls (counts and formats, not sizes or
# times), is the value of one of these labels (data, not layout), or is a
# constant whose name never reaches another call (check in lint_file).
NUMBER = re.compile(r"(?<!\w)(?<![^.]\.)(0x[0-9a-fA-F_]+|0o[0-7_]+|0b[01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)(?!\w|\.(?!\.))")
NUMBER_OK_CALLS = {"prefix", "suffix", "dropFirst", "dropLast", "isMultiple", "fractionLength", "wsieLineLimit", "ForEach"}
NUMBER_OK_LABELS = {"number", "count"}
DECLARATION = re.compile(
    r"^\s*(?:(?:@\w+(?:\([^)]*\))?|public|private|fileprivate|internal|static|nonisolated|lazy|final|override)\s+)*"
    r"(?:let|var)\s+(\w+)|^\s*(?:self\s*\.\s*)?(\w+)\s*=(?!=)"
)


def number_value(literal):
    text = literal.replace("_", "")
    try:
        return float(int(text, 0)) if text[:2].lower() in ("0x", "0o", "0b") else float(text)
    except ValueError:
        return None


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


def chain_start(code, index):
    """Where the view a modifier at `index` applies to starts: walks back
    over `.modifier` lines and bracketed blocks to the line that starts the
    chain, or to the bracket the chain sits in."""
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
    return i + 1


def chain_head(code, index):
    """The first word of the view a modifier at `index` applies to."""
    return FIRST_WORD.match(code, chain_start(code, index)).group(1)


def chain_end(code, index):
    """Where the chain holding `index` ends: the bracket it sits in closes,
    or a line that does not start with `.`."""
    depth = 0
    i = index
    while i < len(code):
        ch = code[i]
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            if depth == 0:
                break
            depth -= 1
        elif ch == "\n" and depth == 0 and not MODIFIER_LINE.match(code, i + 1):
            break
        i += 1
    return i


def groups_after(code, start):
    """(text, end): the bracketed argument list and trailing closures right
    after `start`, joined, and the index just past the last of them."""
    i, parts = start, []
    while True:
        j = i
        while j < len(code) and code[j] in " \t":
            j += 1
        # A labeled trailing closure: `} action: {`.
        label = re.compile(r"\s*\w+\s*:\s*(?=\{)").match(code, j) if parts else None
        if label:
            j = label.end()
        if j >= len(code) or code[j] not in "({":
            return " ".join(parts), i
        body = argument_after(code, j + 1, whole_call=True)
        parts.append(body)
        i = j + len(body) + 2


def may_hold_text(code, index):
    """Whether the view a modifier at `index` applies to may show text: its
    chain head is not a shape, image, symbol, color, divider or spacer, or an
    overlay or background in the chain holds anything else."""
    if chain_head(code, index) not in TEXT_FREE_HEADS:
        return True
    start, end = chain_start(code, index), chain_end(code, index)
    for match in CONTENT_CALL.finditer(code, start, end):
        content, _ = groups_after(code, match.end())
        names = re.findall(r"(?<![\w.])([A-Za-z_]\w*)\b(?!\s*:(?!:))", content)
        if any(name not in TEXT_FREE_NAMES for name in names):
            return True
    return False


def on_filled_shape(code, index):
    """Whether the modifier at `index` comes right after the `.fill` of a
    shape: a SwiftUI shape, or a constant or property of this file that is
    one. Some correct code still fails and needs a `design-lint: allow`: a
    shape on one line after `case x:` or a closure's `size in`, as a labelled
    argument or a ternary's branch, `Self.shape`, `.rect`, a custom or
    generic shape, and `.inset(by:)` before the `.fill`. Some wrong code
    passes: a property name counts as a shape in the whole file, so another
    type's view of the same name does too."""
    shapes = {*SHAPE_TYPES, *SHAPE_PROPERTY.findall(code)}
    chain = SHAPE_PREFIX.sub("", top_level(code[chain_start(code, index):index]), count=1)
    return FIRST_WORD.match(chain).group(1) in shapes and re.findall(r"\.\s*(\w+)", chain) == ["fill"]


def context_at(code, index):
    """(opener, call, label) for the innermost bracket around `index`: the
    bracket character or '', the name before a `(`, and the label of the
    argument `index` sits in."""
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
        i -= 1
    if i < 0:
        return "", "", ""
    opener = code[i]
    call = ""
    if opener == "(":
        name = re.search(r"(\w+)\s*$", code[:i])
        call = name.group(1) if name else ""
    # The label of this argument: text since the last comma at depth 0.
    depth, j = 0, i + 1
    segment_start = j
    while j < index:
        ch = code[j]
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        elif ch == "," and depth == 0:
            segment_start = j + 1
        j += 1
    label = LABELED.match(code, segment_start)
    return opener, call, label.group(0).strip(" \t\n:") if label else ""


def split_arguments(arguments):
    """A call's arguments, split at the commas at depth 0."""
    parts, depth, start = [], 0, 0
    for i, ch in enumerate(arguments):
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        elif ch == "," and depth == 0:
            parts.append(arguments[start:i])
            start = i + 1
    parts.append(arguments[start:])
    return parts


def top_level(text):
    """`text` with everything inside brackets blanked, so only the outer
    expression is read."""
    out, depth = [], 0
    for ch in text:
        if ch in ")]}":
            depth -= 1
        out.append(ch if depth == 0 or ch == "\n" else " ")
        if ch in "([{":
            depth += 1
    return "".join(out)


def declared_name(code, index):
    """The constant the statement holding `index` declares or assigns, if
    any. A statement starts after the last line break, `{` or `;`; a
    computed property (`var rows: Int { 2 }`) declares its getter's value."""
    start = max(code.rfind(mark, 0, index) for mark in "\n{;") + 1
    match = DECLARATION.match(code[start:index])
    if match:
        return match.group(1) or match.group(2)
    if start and code[start - 1] == "{" and not code[start:index].strip():
        getter = declared_name(code, start - 1)
        if getter and re.search(r"\bvar\s+\w+\s*:[^=]*$", code[:start - 1].rsplit("\n", 1)[-1]):
            return getter
    return None


def feeding_call(name, sources, seen=None):
    """The call a constant reaches, directly or through other constants, in
    any of `sources` (blanked code), or None when it only reaches counts,
    formats and data labels."""
    seen = set() if seen is None else seen
    if name in seen:
        return None
    seen.add(name)
    use = re.compile(rf"(?<!\w){re.escape(name)}\b(?!\s*:(?!:))")
    for code in sources:
        for match in use.finditer(code):
            owner = declared_name(code, match.start())
            if owner == name:
                continue
            opener, call, label = context_at(code, match.start())
            if opener == "(":
                if call not in NUMBER_OK_CALLS and label not in NUMBER_OK_LABELS:
                    return call or "an expression"
                continue
            if owner:
                reached = feeding_call(owner, sources, seen)
                if reached:
                    return reached
    return None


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


def lint_file(path, others=()):
    """Problems in one file as (line, message). `others` is the blanked code
    of the other scanned files, where a constant's uses are also followed."""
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
        if message == RAW_SHADOW and path == ELEVATION_FILE:
            continue
        for match in pattern.finditer(code):
            report(match.start(), message)

    for match in STYLE_CALL.finditer(code):
        for argument in split_arguments(argument_after(code, match.end(), whole_call=True)):
            label = LABELED.match(argument)
            if match.group(1) == "shadow":
                if not label or label.group(0).strip(" \t\n:") != "color":
                    continue
                argument = argument[label.end():]
            elif label:
                continue
            for member in IMPLICIT_MEMBER.finditer(top_level(argument)):
                if not STYLE_OK_MEMBER.fullmatch(member.group(1)):
                    report(match.start(), f"style .{member.group(1)} in {match.group(1)}; use a WSIEColor role")

    if path != MOTION_FILE:
        for pattern, message in MOTION_ONLY:
            for match in pattern.finditer(code):
                report(match.start(), message)

    if path not in MOTION_FILES:
        for match in MOTION_CALL.finditer(code):
            if match.group(1):
                argument = argument_after(code, match.end(), whole_call=False)
                if LABELED.match(argument) or WSIE_ARGUMENT.fullmatch(argument):
                    continue
            report(match.start(), MOTION_MESSAGE)

    if path != ANNOUNCE_FILE:
        for match in ANNOUNCEMENT.finditer(code):
            report(match.start(), ANNOUNCEMENT_MESSAGE)

    for match in IDENTIFIER_CALL.finditer(code):
        message = OWN_ID_VIEWS.get(chain_head(code, match.start()))
        if message:
            report(match.start(), message)

    if path != SCROLL_PAGE_FILE:
        for match in SCROLL_CONTAINER.finditer(code):
            if DECLARATION_BEFORE.search(code, 0, match.start()):
                continue  # a type of that name, not SwiftUI's view
            opener = match.end()
            axes = argument_after(code, opener + 1, whole_call=True) if code[opener] == "(" else ""
            if match.group(1) == "ScrollView" and ".horizontal" in axes and ".vertical" not in axes:
                continue
            report(match.start(), SCROLL_MESSAGE)

    for match in FRAME_CALL.finditer(code):
        argument = argument_after(code, match.end(), whole_call=True)
        capped = any(value.strip() != ".infinity" for value in FIXED_HEIGHT.findall(argument))
        if capped and may_hold_text(code, match.start()):
            report(match.start(), FIXED_HEIGHT_MESSAGE)
    for match in CONTAINER_FRAME.finditer(code):
        argument = argument_after(code, match.end(), whole_call=False)
        if "vertical" in argument and may_hold_text(code, match.start()):
            report(match.start(), FIXED_HEIGHT_MESSAGE)

    for match in SHADOW_CALL.finditer(code):
        if not on_filled_shape(code, match.start()):
            report(match.start(), SHADOW_MESSAGE)

    constants = {}
    for match in NUMBER.finditer(code):
        literal = match.group(1)
        if number_value(literal) in (0.0, 1.0):
            continue
        opener, call, label = context_at(code, match.start())
        if opener == "(":
            if call not in NUMBER_OK_CALLS and label not in NUMBER_OK_LABELS:
                report(match.start(), f"literal {literal} in {call or 'an expression'}; use a token")
            continue
        name = declared_name(code, match.start())
        if name:
            constants.setdefault(name, (match.start(), literal))
        else:
            report(match.start(), f"literal {literal}; use a token, or a named constant for a count")
    for name, (index, literal) in sorted(constants.items()):
        call = feeding_call(name, [code, *others])
        if call:
            report(index, f"constant {name} holds literal {literal} and reaches {call}; use a token")

    for start, text in strings:
        for claim in DIET_CLAIM.finditer(text):
            report(start + claim.start(), f"diet claim \"{claim.group(0)}\" in copy; diet lines come from the catalogue "
                          "and say \"typical recipe; confirm with the restaurant\"")
        if path != DIET_FILE:
            for ask in ASK_COPY.finditer(text):
                report(start + ask.start(), f"\"{ask.group(0)}\" in copy; the \"Ask without\" lines come only from "
                                            "WSIEDietCopy.askWithout(item:sometimes:) and .askVersion(restriction:)")
        for split in SPLIT_UNIT.finditer(text):
            report(start + split.start(), f"figure and unit \"{split.group(0)}\" joined by a plain space; "
                                          "use a non-breaking space (\\u{00A0}) so they stay on one line")

    if GALLERY_DIR in path.parents:
        problems.extend(check_debug_wrap(code))
    else:
        in_debug = debug_flags(code)
        for match in GALLERY_SYMBOL.finditer(code):
            if not in_debug[line_of(code, match.start()) - 1]:
                report(match.start(), f"{match.group(0)} outside #if DEBUG; the gallery and the fixtures must not "
                                          "reach Release")
    return sorted(set(problems))


TARGET = re.compile(r"\.target\s*\(")
UI_IMPORT = re.compile(r"^\s*(?:@\w+\s+)*import\s+SwiftUI\b", re.M)


def scan_dirs(package=None):
    """The folders the lint scans: App/, WSIEDesign and every Package.swift
    target that depends on it, directly or not."""
    package = PACKAGE.read_text(encoding="utf-8") if package is None else package
    strings = []
    code = blank_strings_and_comments(package, strings)
    texts = {index: text for index, text in strings}
    depends = {}
    for match in TARGET.finditer(code):
        arguments = argument_after(code, match.end(), whole_call=True)
        name = re.search(r"\bname\s*:\s*\"", arguments)
        if not name:
            continue
        target = texts.get(match.end() + name.end())
        listed = re.search(r"\bdependencies\s*:\s*\[", arguments)
        deps = set()
        if listed:
            block = argument_after(arguments, listed.end(), whole_call=True)
            offset = match.end() + listed.end()
            deps = {texts[offset + m.start() + 1] for m in re.finditer(r"\"", block) if offset + m.start() + 1 in texts}
        depends[target] = deps
    design = DESIGN_DIR.name
    found = {design}
    grew = True
    while grew:
        grew = False
        for target, deps in depends.items():
            if target not in found and deps & found:
                found.add(target)
                grew = True
    return [APP_DIR] + [SOURCES / name for name in sorted(found)]


def shown(path):
    """`path` as the lint prints it: relative to the repository, or the
    bare name for a file outside it (the tests' temporary files)."""
    return path.relative_to(ROOT).as_posix() if ROOT in path.parents else path.name


def swift_files():
    for directory in scan_dirs():
        if not directory.exists():
            continue
        for path in sorted(directory.rglob("*.swift")):
            if path.name.endswith(".generated.swift"):
                continue
            yield path


def check_ui_imports(dirs=None, roots=(SOURCES, APP_DIR)):
    """Every Swift file that imports SwiftUI sits in a scanned folder, so a
    new UI target cannot slip past the lint."""
    dirs = scan_dirs() if dirs is None else dirs
    problems = []
    for root in roots:
        for path in sorted(root.rglob("*.swift")) if root.exists() else []:
            if any(directory == path.parent or directory in path.parents for directory in dirs):
                continue
            if UI_IMPORT.search(blank_strings_and_comments(path.read_text(encoding="utf-8"))):
                where = shown(path)
                problems.append(f"{where}: imports SwiftUI, but its target does not depend on WSIEDesign, so the "
                                "design lint does not scan it; make the target depend on WSIEDesign or move the view")
    return problems


# A file that imports one of these sees CoreGraphics' additions to CGRect.
APPLE_GEOMETRY_IMPORT = re.compile(r"^\s*(?:@\w+\s+)*import\s+(?:CoreGraphics|UIKit|SwiftUI|XCTest|MapKit)\b", re.M)
# CoreGraphics' additions to CGRect that a pattern can find on any
# receiver: the initializer, spelled with the type or as `.init(x:` on a
# name declared CGRect (CGPoint's `init(x:y:)` builds without CoreGraphics), and the
# members no other Foundation type has (docs/compile-risk.md).
CGRECT_SHARED_MEMBERS = r"contains|intersection|union|isEmpty|standardized|width|height"
CGRECT_ADDITIONS = (
    (re.compile(r"\bCGRect\s*(?:\.\s*init\s*)?\(\s*x\s*:|:\s*CGRect\??\s*=\s*\.init\s*\(\s*x\s*:"),
     "CGRect(x:y:width:height:)", "CGRect(origin:size:)"),
    # IndexSet's `intersects(integersIn:)` and NSIndexSet's `intersects(in:)`
    # take a label; CGRect's takes none.
    (re.compile(r"\.\s*(?:(?:min|max|mid)[XY]|insetBy|offsetBy|isNull|integral|divided)\b"
                r"|\.\s*intersects\b(?!\s*\(\s*\w+\s*:)"),
     "CGRect's minX, insetBy and the like", "origin and size"),
    # The shared names below on a value that can only be a CGRect.
    (re.compile(rf"\bCGRect\s*\.\s*(?:zero|null|infinite)\s*\.\s*(?:{CGRECT_SHARED_MEMBERS})\b"),
     "CGRect's contains, width and the like", "origin and size"),
    # A closure's `$0.width`: the element is most often a frame. A CGSize
    # element is flagged too; name the parameter (`{ size in size.width }`).
    (re.compile(r"\$\d+\s*[?!]?\s*\.\s*(?:width|height)\b"),
     "CGRect's width and height", "origin and size"),
)
# Additions whose names Set, String, URL or CGSize share (`contains`,
# `width`): found only on a name declared as a CGRect where that
# declaration is in force (cgrect_scopes). A CGRect reached another way (an
# array element, a property chain, a loop variable, a typealias) is not
# found (docs/compile-risk.md). A name followed by `(` or `.` is an
# argument label (`f(frame: CGRect(...))`), not a declaration.
def geometry_name(types):
    return re.compile(rf"\b(\w+)\s*:\s*{types}\b(?!\s*[(.])|\b(?:let|var)\s+(\w+)\s*=\s*{types}\s*\(")


GEOMETRY_TYPES = r"CG(?:Rect|Point|Size)"
CGRECT_NAME = geometry_name("CGRect")
GEOMETRY_NAME = geometry_name(GEOMETRY_TYPES)
TYPE_BODY = re.compile(r"\b(?:struct|class|enum|extension|actor|protocol)\b[^{};]*$")
# Between a parameter list and the next `{`: a declaration or an
# assignment there means the list had no body (a protocol requirement, a
# tuple type). A return type's or typed throws' parentheses and a where
# clause's `==` do not.
DECLARATION_START = re.compile(r"\b(?:func|var|let|init|subscript)\b|[};]|(?<![=!<>])=(?!=)")


def bracket_pairs(code, opener, closer):
    """{index of each opener: index of its closer}; an unclosed one closes
    at the end of the code."""
    pairs, stack = {}, []
    for i, ch in enumerate(code):
        if ch == opener:
            stack.append(i)
        elif ch == closer and stack:
            pairs[stack.pop()] = i
    for i in stack:
        pairs[i] = len(code)
    return pairs


def cgrect_scopes(code, declaration=CGRECT_NAME):
    """{name: [(start, end)]}: where each name declared as a CGRect, or as
    what `declaration` finds, is in force. A property (a declaration
    directly in a type body, or at the top level) holds in the whole file; a
    local in the rest of its block; a closure's parameter in the closure; a
    function's parameter in the body that follows its parameter list."""
    braces, parens = bracket_pairs(code, "{", "}"), bracket_pairs(code, "(", ")")
    scopes = {}
    for match in declaration.finditer(code):
        at = match.start()
        block = max((o for o, c in braces.items() if o < at < c), default=None)
        paren = max((o for o, c in parens.items() if o < at < c and (block is None or o > block)), default=None)
        end = len(code) if block is None else braces[block]
        if paren is not None and block is not None and not code[block + 1:paren].strip():
            scope = (block, end)  # `{ (r: CGRect) in`
        elif paren is not None:
            body = code.find("{", parens[paren])
            between = code[parens[paren] + 1:body]
            if body < 0 or DECLARATION_START.search(between):
                continue  # a requirement with no body, or a tuple type
            scope = (body, braces[body])
        elif block is None or TYPE_BODY.search(code[:block]):
            scope = (0, len(code))
        else:
            scope = (at, end)
        scopes.setdefault(match.group(1) or match.group(2), []).append(scope)
    return scopes


# A geometry value written out, up to two brackets deep, and not a member
# read on it (`CGRect(...).size.width` is a number).
GEOMETRY_VALUE = (rf"\b{GEOMETRY_TYPES}\s*(?:\.\s*(?:zero|null|infinite)\b"
                  r"|(?:\.\s*init\s*)?\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))(?!\s*\.)")


def geometry_comparisons(code):
    """The index of each `==` or `!=` with a geometry value on one side:
    one written out, a name declared as one, where it is in force, or its
    `origin` or `size`. A comparison with nil needs no `==`. A name the file
    also writes with another type, value or label, or binds with `in`, and an
    enum case are left to the compiler (docs/compile-risk.md).

    Still flagged though valid: a name declared as geometry here and read as
    something else that the file never says, such as another file's `size: Int`
    (`font.size == 12`), a closure's first of two parameters
    (`{ size, n in size == n }`) or a pattern's (`case .big(let size)`)."""
    scopes = {name: spans for name, spans in cgrect_scopes(code, GEOMETRY_NAME).items()
              if not re.search(rf"\b{name}(?:\s*:\s*[\[(]*(?!{GEOMETRY_TYPES}\b)(?:any\s|some\s|[A-Z])|\s+in\b)"
                               rf"|\b(?:let|var)\s+{name}\s*=\s*(?!{GEOMETRY_TYPES}\b)", code)}
    names = "|".join(sorted(scopes)) or "(?!)"
    value = rf"(?:{GEOMETRY_VALUE}|\b(?P<name>{names})\b\s*[?!]?(?:\s*\.\s*(?:origin|size)\b)?)"
    found = set()
    for pattern in (rf"{value}\s*(?P<operator>[=!]=)(?!\s*nil\b)",
                    rf"(?P<operator>[=!]=)\s*(?:[\w$]+(?:\[[^\]\n]*\])?[?!]?\s*\.\s*)*{value}(?!\s*[?!]?\s*[.(\[])"):
        found |= {hit.start("operator") for hit in re.finditer(pattern, code)
                  if not re.search(r"\bnil\s*$", code[:hit.start("operator")])
                  and (hit["name"] is None or not re.search(r"\b[A-Z]\w*\s*\.\s*$", code[:hit.start("name")])
                       and any(start < hit.start("name") < end for start, end in scopes[hit["name"]]))}
    return found


# A type or extension: group 1 the keyword, group 2 the name, group 3 the
# inheritance clause, if any.
TYPE_HEADER = re.compile(r"\b(struct|enum|class|actor|extension)\s+([\w.]+)\s*(?:<[^>{]*>)?\s*"
                         r"(?::([^{]*?))?(?:\bwhere\b[^{]*)?\{")
MEMBER_START = re.compile(r"(?=\b(?:case|let|var|func|init|subscript|typealias|struct|enum|class)\b)")
STORED_GEOMETRY = re.compile(
    rf"case\b[^{{]*\b{GEOMETRY_TYPES}\b"
    rf"|(?:let|var)\b[^={{]*:[^={{]*\b{GEOMETRY_TYPES}\b[^={{]*(?:=|$|\{{\s*(?:didSet|willSet)\b)"
    rf"|(?:let|var)\s+\w+\s*=\s*{GEOMETRY_VALUE}")


def synthesized_geometry_equality(code):
    """(index, type name) of each struct or enum whose `==` or `hash(into:)`
    the compiler must write over a stored geometry value. The conformance
    may stand on an extension: Swift writes it only in the type's file."""
    braces = bracket_pairs(code, "{", "}")
    bodies = [(header, header.end() - 1, braces[header.end() - 1]) for header in TYPE_HEADER.finditer(code)]
    types = {}
    for header, start, end in bodies:
        outer = [h.group(2) for h, s, e in bodies if s < header.start() < e]
        name = ".".join([*outer, header.group(2)])
        own = list(code[start + 1:end])
        for o, c in braces.items():
            if start < o and c < end and not re.match(r"\{\s*(?:didSet|willSet)\b", code[o:]):
                own[o - start:c - start - 1] = " " * (c - o - 1)
        types.setdefault(name, []).append((header, "".join(own)))
    found = []
    for name, parts in types.items():
        clauses = " ".join(header.group(3) or "" for header, _ in parts)
        bodies_text = "\n".join(own for _, own in parts)
        writes = ((r"\b(?:Equatable|Hashable|Comparable)\b", r"\bfunc\s*==\s*\("),
                  (r"\bHashable\b", r"\bfunc\s+hash\s*\(\s*into\b"))
        if not any(re.search(asks, clauses) and not re.search(hand, bodies_text) for asks, hand in writes):
            continue
        found += [(header.start(), name) for header, own in parts if header.group(1) in ("struct", "enum")
                  and any(STORED_GEOMETRY.match(member)
                          for member in MEMBER_START.split(re.sub(r"\bstatic\b[^\n={]*?\b(?:let|var)\b", "func", own)))]
    return found


def check_foundation_geometry(roots=(SOURCES, KIT / "Tests")):
    """A Swift file that imports Foundation but no Apple graphics module
    sees CGRect without CoreGraphics' additions on Apple platforms. Windows
    and Linux Foundation have them, so the file builds locally and fails on
    macOS (docs/compile-risk.md)."""
    problems = []
    for root in roots:
        for path in sorted(root.rglob("*.swift")) if root.exists() else []:
            code = blank_strings_and_comments(path.read_text(encoding="utf-8"))
            if APPLE_GEOMETRY_IMPORT.search(code):
                continue
            found = [(hit.start(), name, instead) for pattern, name, instead in CGRECT_ADDITIONS
                     for hit in pattern.finditer(code)]
            scopes = cgrect_scopes(code)
            if scopes:
                shared = re.compile(rf"\b({'|'.join(sorted(scopes))})\s*[?!]?\s*\.\s*(?:{CGRECT_SHARED_MEMBERS})\b")
                found += [(hit.start(), "CGRect's contains, width and the like", "origin and size")
                          for hit in shared.finditer(code)
                          if any(start < hit.start() < end for start, end in scopes[hit.group(1)])]
            found += [(at, "`==` on CGRect, CGPoint and CGSize", "their fields: compare each one")
                      for at in geometry_comparisons(code)]
            found += [(at, f"the Equatable that {name}'s synthesized conformance needs of its stored geometry",
                       "no conformance, or write `==` over the fields")
                      for at, name in synthesized_geometry_equality(code)]
            for at, name, instead in sorted(found):
                problems.append(f"{shown(path)}:{line_of(code, at)}: {name} comes from CoreGraphics, "
                                f"which this file does not import, so macOS fails to build it; use {instead}")
    return problems


XCUI_ELEMENT_KEY_PATH = re.compile(
    r"\\(?:\(any [\w.]+\))?[\w.?!<>\[\]]*\.(label|identifier|value|elementType|frame|title|placeholderValue|children"
    r"|isEnabled|isSelected|hasFocus|exists|isHittable|horizontalSizeClass|verticalSizeClass)\b")


def check_ui_test_key_paths(ui_tests=UI_TESTS_DIR):
    """A UI test reads a screen element's property in a closure, never by key
    path. XCTest isolates those properties to the main actor, and Swift 6
    refuses the key path in code that is not, such as a function nested in a
    closure. The closure itself must be on the main actor, which only the Mac
    build can tell (scripts/ci/check_ui_test_isolation.py).
    The check reads names, not types, so a plain struct's `label` needs the
    closure too. It reads all of a string for interpolated code, so plain
    text such as `\\n.value` is flagged too."""
    problems = []
    for path in sorted(ui_tests.rglob("*.swift")):
        strings = []
        code = blank_strings_and_comments(path.read_text(encoding="utf-8"), strings)
        for start, part in [(0, code), *strings]:
            for hit in XCUI_ELEMENT_KEY_PATH.finditer(part):
                name = hit.group(1)
                problems.append(f"{shown(path)}:{line_of(code, start + hit.start())}: a key path to a screen element's "
                                f"{name} fails to build off the main actor; use a closure, {{ $0.{name} }}, in code on "
                                "the main actor")
    return problems


def string_constant(text, name):
    match = re.search(rf"\b{name}\s*=\s*\"([^\"]*)\"", text)
    return match.group(1) if match else None


def toured_pages(registry):
    """The gallery pages in TourRegistry.swift, one per `.gallery("<page>")`
    line, in order (a repeat stays, so check_tour can report it)."""
    return re.findall(r"\.gallery\(\s*\"(\w+)\"", registry)


def check_tour():
    """Every WSIEGalleryPage case has a `.gallery("<case>")` line in the tour
    registry, and the identifiers the tour copies match the app's. Feature
    states are check_feature_tour's."""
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
    chips_file = (CHIPS_FILE.name, CHIPS_FILE.read_text(encoding="utf-8"))
    segmented_file = (SEGMENTED_FILE.name, SEGMENTED_FILE.read_text(encoding="utf-8"))
    pairs = [
        ("fixtureArgument", "fixtureArgument", route_file),
        ("fixtureName", "galleryFixture", route_file),
        ("pageArgument", "galleryPageArgument", route_file),
        ("index", "galleryIndex", route_file),
        ("end", "end", route_file),
        ("fonts", "fonts", route_file),
        ("chipAction", "chipAction", route_file),
        ("oneLineTextButton", "oneLineTextButton", route_file),
        ("chipOff", "chipOff", route_file),
        ("chipOn", "chipOn", route_file),
        ("on", "chipStateOn", chips_file),
        ("off", "chipStateOff", chips_file),
        ("segmentedTwo", "segmentedTwo", route_file),
        ("segmentedThree", "segmentedThree", route_file),
        ("segmentedThreeShort", "segmentedThreeShort", route_file),
        ("segmentedPressed", "segmentedPressed", route_file),
        ("iconMenu", "iconMenu", route_file),
        ("iconMenuLabel", "iconMenuLabel", route_file),
        ("positionJoin", "segmentPositionJoin", segmented_file),
        ("identifierJoin", "segmentIdentifierJoin", segmented_file),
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
    chip_heights = [re.search(r"static let chipHeight: CGFloat = ([\d.]+)", text)
                    for text in (TOKENS_FILE.read_text(encoding="utf-8"), registry)]
    if not all(chip_heights) or chip_heights[0].group(1) != chip_heights[1].group(1):
        problems.append("TourRegistry.swift: TourID.chipHeight must equal Tokens.generated.swift chipHeight")
    yelp = re.search(r"enum WSIEYelpID\b[^{]*\{(.*?)\n\}", YELP_FILE.read_text(encoding="utf-8"), re.S)
    yelp_ids = dict(re.findall(r"^\s*case\s+(\w+)\s*=\s*\"([^\"]*)\"", yelp.group(1), re.M)) if yelp else {}
    if not yelp_ids:
        problems.append("Yelp.swift: WSIEYelpID cases not found")
    tour_yelp = dict(re.findall(r"static\s+let\s+(yelp\w+)\s*=\s*\"([^\"]*)\"", registry))
    wanted = {"yelp" + case[0].upper() + case[1:]: value for case, value in yelp_ids.items()}
    if tour_yelp != wanted:
        problems.append(f"TourRegistry.swift: TourID's yelp ids {sorted(tour_yelp.items())} must mirror "
                        f"Yelp.swift WSIEYelpID {sorted(wanted.items())}")
    field_id = re.search(r"func field\([^)]*\)\s*->\s*String\s*\{\s*\"([^\"\\]*)\\\(", route)
    field_states = re.search(r"enum WSIEGalleryFieldState\b[^{]*\{\s*case\s+([\w\s,]+?)\s*\}", route)
    toured_fields = re.search(r"static\s+let\s+fieldLabels\s*=\s*\[(.*?)\n\s*\]", registry, re.S)
    if not re.search(r"func fieldsReadTheirMessage\b(?:(?!\bfunc\b).)*?\bin\s+fieldLabels\b", registry, re.S):
        toured_fields = None
    if not field_id or field_id.group(1) != string_constant(registry, "fieldPrefix"):
        problems.append("TourRegistry.swift: TourID.fieldPrefix must match WSIEGalleryID.field's prefix")
    if (not field_states or not toured_fields
            or sorted(re.split(r"\s*,\s*", field_states.group(1)))
            != sorted(re.findall(r"\(\s*\"(\w+)\",", toured_fields.group(1)))):
        problems.append("TourRegistry.swift: TourChecks.fieldsReadTheirMessage must check every WSIEGalleryFieldState")
    top_bar_id = re.search(r"func topBar\([^)]*\)\s*->\s*String\s*\{\s*\"([^\"\\]*)\\\(", route)
    if not top_bar_id or top_bar_id.group(1) != string_constant(registry, "topBarPrefix"):
        problems.append("TourRegistry.swift: TourID.topBarPrefix must match WSIEGalleryID.topBar's prefix")
    shown_bars = re.findall(r"WSIEGalleryID\.topBar\(\"([^\"]*)\"\)", GALLERY_PAGES.read_text(encoding="utf-8"))
    toured_bars = re.search(r"static\s+let\s+topBarButtons\s*=\s*\[(.*?)\]", registry, re.S)
    if not re.search(r"\.gallery\(\"buttons\", check: TourChecks\.topBarLabelsStayOnOneLine\)", registry) \
            or not re.search(r"func topBarLabelsStayOnOneLine\b(?:(?!\bfunc\b).)*?\bin\s+topBarButtons\b", registry, re.S):
        toured_bars = None
    if not toured_bars or sorted(shown_bars) != sorted(re.findall(r"\"([^\"]*)\"", toured_bars.group(1))):
        problems.append("TourRegistry.swift: the buttons page must run TourChecks.topBarLabelsStayOnOneLine over "
                        "topBarButtons, which must name every WSIEGalleryID.topBar button")
    page_id = re.search(r"func page\([^)]*\)\s*->\s*String\s*\{\s*\"([^\"\\]*)\\\(", route)
    tour_page_id = re.search(r"readyIdentifier:\s*\"([^\"\\]*)\\\(page\)", registry)
    if not page_id or not tour_page_id or page_id.group(1) != tour_page_id.group(1):
        problems.append("TourRegistry.swift: gallery readyIdentifier prefix must match WSIEGalleryID.page")
    return problems


def check_chip_label():
    """WSIEChip lays its label out in WSIEChipLabelLayout, which alone gives a
    wrapped label space above and below it. The tour cannot see that space:
    the label's element has the chip's own frame."""
    if re.search(r"struct WSIEChip: View\b(?:(?!\n\}).)*?\n\s*WSIEChipLabelLayout\(\)",
                 CHIPS_FILE.read_text(encoding="utf-8"), re.S):
        return []
    return ["Chips.swift: WSIEChip must put its label in WSIEChipLabelLayout, or a label that wraps touches the chip's edges"]


def feature_fixtures(features_dir=None):
    """{fixture name: [files naming it]} from every *Fixtures.swift in
    WSIEFeatures (each area owns its list, app-spec 3.3)."""
    features_dir = FEATURES_DIR if features_dir is None else features_dir
    found = {}
    for path in sorted(features_dir.rglob("*Fixtures.swift")):
        for name in FIXTURE_NAME.findall(path.read_text(encoding="utf-8")):
            found.setdefault(name, []).append(path.name)
    return found


def enum_constants(text, enum):
    """{name: value} of `static let name = "value"` lines in `enum <enum>`'s
    braces, or None when the enum is not there. A tour id written
    `AuditPolicy.primaryID("value")` reads as "value": the app's id for a
    primary button, which WSIEPrimaryButton prefixes."""
    match = re.search(rf"\benum\s+{enum}\b[^{{]*\{{(.*?)^\s*\}}", text, re.S | re.M)
    if not match:
        return None
    return dict(re.findall(r"static\s+let\s+(\w+)\s*=\s*(?:AuditPolicy\.primaryID\(\s*)?\"([^\"]*)\"",
                           match.group(1)))


def file_constants(path, enum):
    """enum_constants of a file, or None when there is no file."""
    return enum_constants(path.read_text(encoding="utf-8"), enum) if path.exists() else None


def check_feature_tour(registry=None, fixtures=None, pending=None, features_dir=None, areas_dir=None):
    """The feature half of check_tour (docs/app-spec.md, 3.3 and 3.4):
    every `.fixture("x", ready: TourID.<Area>.<id>)` line in TourRegistry.swift
    names a fixture of some *Fixtures.swift; every fixture has one line and
    one name; a state starts with its area's prefix and waits for an id of
    that area's TourID enum; each `TourID.<Area>` in UITests/Areas equals its
    area's ids in WSIEFeatures; and `FeatureTourID.end` equals `TourID.end`."""
    registry = TOUR_REGISTRY.read_text(encoding="utf-8") if registry is None else registry
    fixtures = feature_fixtures(features_dir) if fixtures is None else fixtures
    pending = {entry["name"] for entry in tour_pending()} if pending is None else pending
    features_dir = FEATURES_DIR if features_dir is None else features_dir
    areas_dir = TOUR_AREAS_DIR if areas_dir is None else areas_dir
    problems = []
    lines = TOUR_FIXTURE.findall(registry)
    if len(lines) != len(re.findall(r"^\s*\.fixture\(", registry, re.M)):
        problems.append("TourRegistry.swift: every .fixture( line reads .fixture(\"<name>\", ready: TourID.<Area>.<id>")
    toured = [name for name, _, _ in lines]
    for name, files in sorted(fixtures.items()):
        if len(files) > 1:
            problems.append(f"{', '.join(files)}: fixture {name} is named {len(files)} times")
        if name not in toured:
            problems.append(f"TourRegistry.swift: fixture '{name}' has no .fixture(\"{name}\", ...) line")
        if name in pending:
            problems.append(f"TourPending.json: {name} has a fixture; register it and take it off the list")
    for name in sorted({name for name in toured if toured.count(name) > 1}):
        problems.append(f"TourRegistry.swift: .fixture(\"{name}\") is listed twice")
    tour_ids = {folder: file_constants(areas_dir / f"{folder}Tour.swift", folder) for folder in AREA_FOLDERS}
    for name, folder, ident in lines:
        if name not in fixtures:
            problems.append(f"TourRegistry.swift: .fixture(\"{name}\") names no fixture in a *Fixtures.swift")
        area = AREA_FOLDERS.get(folder)
        if area is None:
            problems.append(f"TourRegistry.swift: {name} waits for TourID.{folder}, which is no area's; "
                            f"areas are {', '.join(AREA_FOLDERS)}")
            continue
        if not name.startswith(TOUR_AREAS[area]):
            problems.append(f"TourRegistry.swift: {name} waits for a {area} id, so it must start with "
                            f"{' or '.join(TOUR_AREAS[area])}")
        if ident not in (tour_ids[folder] or {}):
            problems.append(f"TourRegistry.swift: {name} waits for TourID.{folder}.{ident}, which "
                            f"UITests/Areas/{folder}Tour.swift does not declare")
    for folder in AREA_FOLDERS:
        app_ids = file_constants(features_dir / folder / f"{folder}IDs.swift", f"{folder}ID")
        if app_ids is None:
            problems.append(f"WSIEFeatures/{folder}/{folder}IDs.swift: enum {folder}ID not found")
        elif tour_ids[folder] is None:
            problems.append(f"UITests/Areas/{folder}Tour.swift: extension TourID {{ enum {folder} }} not found")
        elif app_ids != tour_ids[folder]:
            problems.append(f"UITests/Areas/{folder}Tour.swift: TourID.{folder} {sorted(tour_ids[folder].items())} "
                            f"must equal {folder}ID {sorted(app_ids.items())}")
    feature_end = file_constants(features_dir / FEATURE_TOUR_ID_FILE, "FeatureTourID")
    tour_end = string_constant(registry, "end")
    if not feature_end or feature_end.get("end") != tour_end:
        problems.append(f"{FEATURE_TOUR_ID_FILE.name}: FeatureTourID.end must equal TourID.end ({tour_end!r})")
    return problems


UI_TEST_LITERAL = re.compile(r'\b(?:tap|expect)\(\s*"|\bidentifier:\s*"|(?P<owner>\w+|[)\]])[?!]?\[\s*"')
ENVIRONMENT_NAMES = ("env", "environment", "launchEnvironment")
UI_TEST_AREA_ID = re.compile(rf"\bTourID\.({'|'.join(AREA_FOLDERS)})\.(\w+)")
PRIMARY_BUTTON = re.compile(r"\bWSIEPrimaryButton(?:\.init)?\(")
PRIMARY_ACTION = re.compile(r"(?<!\.)(?<!let )(?<!var )\bprimary:")
STATE_ACTION = re.compile(r"\bWSIEStateAction(?:\.init)?\(|(?<!\w)\.init\(")
TOUR_PRIMARY = re.compile(r"\bstatic\s+let\s+(\w+)\s*=\s*AuditPolicy\.primaryID\(")


def primary_button_ids(code, enum):
    """The names of `enum` that `code` passes as `identifier:` in the own
    arguments of a WSIEPrimaryButton, or of the action given to a state
    view's `primary:`."""
    calls = [argument_after(code, match.end(), whole_call=True) for match in PRIMARY_BUTTON.finditer(code)]
    for label in PRIMARY_ACTION.finditer(code):
        value = argument_after(code, label.end(), whole_call=False)
        calls += [argument_after(value, match.end(), whole_call=True) for match in STATE_ACTION.finditer(value)]
    return {ident for call in calls for argument in split_arguments(call)
            if argument.strip().startswith("identifier:")
            for ident in re.findall(rf"\b{enum}\.(\w+)", argument)}


def check_ui_test_ids(ui_tests_dir=UI_TESTS_DIR, features_dir=FEATURES_DIR):
    """The UI tests run only on a Mac, so what they look for is checked here
    (docs/app-spec.md, 3.3, "Ids"). A UI test names an element by an id, not
    by a string literal, since a feature may reword a button. An area's own
    UITests/Areas file may check words, not ids, that a string in the area's
    sources spells in full. Each `TourID.<Area>.<id>` is declared. The area's
    code outside its fixtures reads each id of `<Area>ID`, so a feature that
    drops a button drops its id, and the test that taps it is caught. The
    tour's copy of an id is built with `AuditPolicy.primaryID` when a view
    passes the id to a primary button, and only then, since that button
    prefixes it. Any subscript with a literal key counts, except on
    ENVIRONMENT_NAMES. Not seen: a literal in a variable, a raw string, a
    predicate or another helper, or not first in its brackets; an id that
    reaches a primary button through a variable, or is shared with another
    element; an id that moved to another screen; and one element of several
    that lost a shared id."""
    problems = []
    declared, words = {}, {}
    for folder in AREA_FOLDERS:
        declared[folder] = file_constants(ui_tests_dir / "Areas" / f"{folder}Tour.swift", folder) or {}
        ids = file_constants(features_dir / folder / f"{folder}IDs.swift", f"{folder}ID") or {}
        strings, views = [], []
        for path in sorted((features_dir / folder).rglob("*.swift")):
            code = blank_strings_and_comments(path.read_text(encoding="utf-8"), strings)
            if path.name != f"{folder}Fixtures.swift":
                views.append(code)
        words[f"{folder}Tour.swift"] = {contents for _, contents in strings} - set(ids.values())
        for ident in ids:
            if not re.search(rf"\b{folder}ID\.{ident}\b", "\n".join(views)):
                problems.append(f"{folder}IDs.swift: no view of the area carries {folder}ID.{ident}; put it on the "
                                f"element, or delete it here, in UITests/Areas/{folder}Tour.swift and in the UI tests")
        tour = ui_tests_dir / "Areas" / f"{folder}Tour.swift"
        built = set(TOUR_PRIMARY.findall(blank_strings_and_comments(tour.read_text(encoding="utf-8")))
                    ) if tour.exists() else set()
        named = primary_button_ids("\n".join(views), f"{folder}ID")
        for ident in sorted(named - built):
            problems.append(f"{tour.name}: {folder}ID.{ident} is on a primary button, which prefixes it; build "
                            f"TourID.{folder}.{ident} with AuditPolicy.primaryID(_:)")
        for ident in sorted(built - named):
            problems.append(f"{tour.name}: TourID.{folder}.{ident} is built with AuditPolicy.primaryID(_:), but no "
                            f"primary button gets {folder}ID.{ident} in its own arguments")
    for path in sorted(ui_tests_dir.rglob("*.swift")):
        strings = []
        code = blank_strings_and_comments(path.read_text(encoding="utf-8"), strings)
        contents = dict(strings)
        for match in UI_TEST_LITERAL.finditer(code):
            if match["owner"] in ENVIRONMENT_NAMES:
                continue
            where, literal = f"{shown(path)}:{line_of(code, match.start())}", contents[match.end()]
            if path.name not in words:
                problems.append(f"{where}: a UI test finds an element by its TourID, not by \"{literal}\"")
            elif literal not in words[path.name]:
                problems.append(f"{where}: \"{literal}\" is an id, or no string in the area's sources reads it")
        if path.name == TOUR_REGISTRY.name:
            continue
        for match in UI_TEST_AREA_ID.finditer(code):
            folder, ident = match.groups()
            if ident not in declared[folder]:
                problems.append(f"{shown(path)}:{line_of(code, match.start())}: TourID.{folder}.{ident} is not "
                                f"declared in UITests/Areas/{folder}Tour.swift")
    return problems


DIET_LIST = re.compile(r"\.(notices|disclosures)\b")
DIET_VIEWS = ("WSIEDietNotices", "WSIEDietNote")
DIET_PASS = re.compile(r"\bWSIEDietNote\(\s*(?:WSIEDietNote\.Status)?\.pass\b")
GEO_POINT = re.compile(r"\bGeoPoint\(")
# A modifier, not a member call such as `MealsArea.sheet(`.
PRESENTATION = re.compile(r"(?<!\w)\.(sheet|fullScreenCover)\(")
SYSTEM_DIALOG = re.compile(r"(?<!\w)\.(confirmationDialog|alert)\(")
QUEUE_STORE = re.compile(r"\bDataTelemetryQueueStore\(")
# Group 1 is set on the shell's hook, as Settings holds it (`env`) or the
# shell names it (`hooks`).
TELEMETRY_WRITE = re.compile(r"(\b(?:env|hooks)\s*)?\.setTelemetryEnabled\(")
TELEMETRY_OWNER = FEATURES_DIR / "Shell" / "AppShell.swift"
# A read of the setting: through the shell's hook, the shell itself (`self`,
# in TELEMETRY_OWNER only) or the marker, which all count a waiting "off"
# (app-spec 2.1).
TELEMETRY_READ = re.compile(r"(?:\b(env|hooks|sharingOff|self)\s*\??\s*)?\.telemetryEnabled(?:OrOff)?\(")
TELEMETRY_READ_OWNER = FEATURES_DIR / "Shell" / "SharingOffMarker.swift"
# `record` is synchronous, so an `await` on it is left from a Task hop.
TELEMETRY_HOP = re.compile(r"\bawait\s+(?:\w+\??\s*\.\s*)*telemetry\??\s*\.\s*record\(")


def check_feature_rules(roots=(FEATURES_DIR, APP_DIR)):
    """The shell's rules from docs/app-spec.md, section 5, over WSIEFeatures
    and App, outside `#if DEBUG`:
    - an engine pick's `.notices` and `.disclosures` reach the screen only
      as an argument of WSIEDietNotices or WSIEDietNote;
    - `WSIEDietNote(.pass` only under WSIEFeatures/Decide/ (places are
      suggestions, never a diet pass);
    - no `GeoPoint(` (no default location);
    - one `DataTelemetryQueueStore(` call in all of them, the root's first
      store; every later store is the one before's `successor()`, so one
      install id's events are never saved under another (app-spec 2.1);
    - `.setTelemetryEnabled(` only in Shell/AppShell.swift or on the
      shell's hook (`env.` or `hooks.`), so the live client hears of every
      change to the setting (app-spec 2.1, "The data-sharing switch");
    - `.telemetryEnabled(` and `.telemetryEnabledOrOff(` only in
      Shell/SharingOffMarker.swift or on the shell's hook, the shell or the
      marker (`env.`, `hooks.`, `sharingOff.`, and `self.` in
      Shell/AppShell.swift), so no client starts and no screen shows "on"
      while an "off" waits outside the store (same section). The marker reads
      only `.telemetryEnabledOrOff(`, so a read that fails counts as off;
    - no `await` on `telemetry.record(`: it is synchronous, so the event is
      in the client before a later "off" (app-spec 2.1).
    And everywhere: a view that presents a sheet or cover applies
    `.behindPresentation(` earlier in the same chain, so the screen under it
    leaves the accessibility tree (app-spec 4.1). No view asks with the
    system's `.confirmationDialog(` or `.alert(` (DesignDoc.md, Copy, rule 7)."""
    problems = []
    queue_stores = []
    for root in roots:
        for path in sorted(root.rglob("*.swift")) if root.exists() else []:
            code = blank_strings_and_comments(path.read_text(encoding="utf-8"))
            in_debug = debug_flags(code)
            where = shown(path)

            def shipped(index):
                return not in_debug[line_of(code, index) - 1]

            for match in DIET_LIST.finditer(code):
                if not shipped(match.start()):
                    continue
                _, call, _ = context_at(code, match.start())
                if call in DIET_VIEWS:
                    continue
                problems.append(f"{where}:{line_of(code, match.start())}: .{match.group(1)} reaches the screen only "
                                f"as an argument of {' or '.join(DIET_VIEWS)} (docs/app-spec.md, 5)")
            if FEATURES_DIR / "Decide" not in path.parents:
                for match in DIET_PASS.finditer(code):
                    if shipped(match.start()):
                        problems.append(f"{where}:{line_of(code, match.start())}: WSIEDietNote(.pass only under "
                                        "WSIEFeatures/Decide/; places are suggestions, not a diet pass")
            for match in GEO_POINT.finditer(code):
                if shipped(match.start()):
                    problems.append(f"{where}:{line_of(code, match.start())}: GeoPoint( outside #if DEBUG; the app "
                                    "never makes up a location (docs/app-spec.md, 5)")
            queue_stores += [f"{where}:{line_of(code, match.start())}" for match in QUEUE_STORE.finditer(code)
                             if shipped(match.start())]
            if path != TELEMETRY_OWNER:
                for match in TELEMETRY_WRITE.finditer(code):
                    if shipped(match.start()) and match.group(1) is None:
                        problems.append(f"{where}:{line_of(code, match.start())}: the data-sharing setting changes "
                                        "only through the shell's hook (env.setTelemetryEnabled), which also turns "
                                        "the live client (docs/app-spec.md, 2.1)")
            if path == TELEMETRY_READ_OWNER:
                for match in TELEMETRY_READ.finditer(code):
                    if shipped(match.start()) and "OrOff" not in match.group():
                        problems.append(f"{where}:{line_of(code, match.start())}: read the data-sharing setting with "
                                        "telemetryEnabledOrOff(), so a read that fails counts as off "
                                        "(docs/app-spec.md, 2.1)")
            else:
                for match in TELEMETRY_READ.finditer(code):
                    receiver = match.group(1)
                    if shipped(match.start()) and (receiver is None or (receiver == "self"
                                                                         and path != TELEMETRY_OWNER)):
                        problems.append(f"{where}:{line_of(code, match.start())}: read the data-sharing setting "
                                        "through the shell's hook (env.telemetryEnabled) or "
                                        "SharingOffMarker.telemetryEnabled(_:), which count an off the store could "
                                        "not keep (docs/app-spec.md, 2.1)")
            for match in TELEMETRY_HOP.finditer(code):
                if shipped(match.start()):
                    problems.append(f"{where}:{line_of(code, match.start())}: telemetry.record( is synchronous: call "
                                    "it where the event happens, with no await and no Task around it, or an event "
                                    "from before an off can land after the next on (docs/app-spec.md, 2.1)")
            for match in SYSTEM_DIALOG.finditer(code):
                problems.append(f"{where}:{line_of(code, match.start())}: ask on a screen of our own, not "
                                f".{match.group(1)}(: the app cannot fix a system dialog's text when it fails "
                                "the audit (DesignDoc.md, Copy, rule 7)")
            for match in PRESENTATION.finditer(code):
                if ".behindPresentation(" not in code[chain_start(code, match.start()):match.start()]:
                    problems.append(f"{where}:{line_of(code, match.start())}: .{match.group(1)} needs "
                                    ".behindPresentation( earlier in its chain, so the screen under it leaves the "
                                    "accessibility tree (docs/app-spec.md, 4.1)")
    if len(queue_stores) > 1:
        problems.append(f"{', '.join(queue_stores)}: one DataTelemetryQueueStore( call, the root's first store; "
                        "take every later one from successor() (docs/app-spec.md, 2.1)")
    return problems


# HistoryMark.unbound(startedAt:) names no live start: a save under it is
# refused and a rebuild through it throws. Fixtures and tests may use it;
# shipped code takes its mark from the data store's session start. The
# rule is HistoryMark's own doc comment (data layer); it is here before
# that type reaches main so no feature starts to depend on it.
UNBOUND_MARK = re.compile(r"\.unbound\s*\(")
UNBOUND_MESSAGE = ("HistoryMark.unbound( only in *Fixtures.swift and tests; shipped code takes its mark from the "
                   "data store's session start (HistoryMark's doc comment)")


def check_unbound_marks(roots=None):
    """`.unbound(` only in files named *Fixtures.swift, over every target in
    Sources but WSIEData (which declares it) and App/. Test targets are not
    scanned."""
    if roots is None:
        roots = [path for path in sorted(SOURCES.iterdir()) if path.is_dir() and path.name != "WSIEData"] + [APP_DIR]
    problems = []
    for root in roots:
        for path in sorted(root.rglob("*.swift")) if root.exists() else []:
            if path.name.endswith("Fixtures.swift"):
                continue
            code = blank_strings_and_comments(path.read_text(encoding="utf-8"))
            for match in UNBOUND_MARK.finditer(code):
                problems.append(f"{shown(path)}:{line_of(code, match.start())}: {UNBOUND_MESSAGE}")
    return problems


APP_SPEC = ROOT / "docs" / "app-spec.md"
SEAM_HEADING = "### 3.2 Seams per area"
SPEC_SEAM = re.compile(r"`(\w+Area)\.(\w+)\(((?:\w+:)*)\)`")
AREA_ENUM = re.compile(r"\benum\s+(\w+Area)\b")
# Group 1 is set for a private or fileprivate func, which is no seam.
SEAM_FUNC = re.compile(r"^[ \t]*(?:@\w+\s+|(?:public|internal|nonisolated)\s+)*((?:file)?private\s+)?"
                       r"(?:(?:nonisolated|@\w+)\s+)*static\s+func\s+(\w+)\s*\(", re.MULTILINE)


def spec_seams(text=None):
    """The seams in the table of docs/app-spec.md, 3.2: `Area.name(a:b:)`
    in the rows of the first table after the heading."""
    text = APP_SPEC.read_text(encoding="utf-8") if text is None else text
    start = text.find(SEAM_HEADING)
    if start < 0:
        return None
    rows, in_table = [], False
    for line in text[start:].splitlines()[1:]:
        if line.startswith("|"):
            in_table = True
            cells = line.split("|")
            rows.append(cells[2] if len(cells) > 2 else "")
        elif in_table:
            break
    return {f"{area}.{name}({labels})" for row in rows for area, name, labels in SPEC_SEAM.findall(row)}


def code_seams(features_dir=None):
    """The seams the areas declare: each `static func` of the `<Name>Area`
    enum in `<Folder>/<Name>Area.swift` that is not private or fileprivate,
    as `Area.name(a:b:)`."""
    features_dir = FEATURES_DIR if features_dir is None else features_dir
    seams = {}
    for path in sorted(features_dir.glob("*/*Area.swift")):
        code = blank_strings_and_comments(path.read_text(encoding="utf-8"))
        area = AREA_ENUM.search(code)
        if not area:
            continue
        for match in SEAM_FUNC.finditer(code):
            if match.group(1):
                continue
            parameters = [part.strip() for part in split_arguments(argument_after(code, match.end(), True))
                          if part.strip()]
            labels = "".join(part.split(":")[0].split()[0] + ":" for part in parameters)
            seams[f"{area.group(1)}.{match.group(2)}({labels})"] = f"{shown(path)}:{line_of(code, match.start())}"
    return seams


def check_seams(spec_text=None, code=None):
    """Each seam the shell calls (docs/app-spec.md, 3.2) is declared in its
    area's `*Area.swift` with the labels the table gives, and each seam an
    area declares is in the table, so an area agent coding against the spec
    and the shell calling the code agree."""
    spec = spec_seams(spec_text)
    code = code_seams() if code is None else code
    if spec is None:
        return [f"docs/app-spec.md: no '{SEAM_HEADING}' heading to read the seams from"]
    problems = [f"docs/app-spec.md, 3.2: {seam} has no matching static func in an *Area.swift"
                for seam in sorted(spec - code.keys())]
    problems += [f"{code[seam]}: {seam} is not in the seam table of docs/app-spec.md, 3.2"
                 for seam in sorted(code.keys() - spec)]
    return problems


# A type or extension with an inheritance clause: group 1 its modifiers and
# attributes, group 2 the keyword, group 3 the name, group 4 the clause.
TYPE_DECLARATION = re.compile(
    r"^[ \t]*((?:(?:@[\w.]+(?:\([^()]*\))?|open|public|internal|package|private|fileprivate|final|indirect|nonisolated)"
    r"\s+)*)(struct|enum|class|extension)\s+([\w.]+)(?:<[^>{]*>)?\s*:([^{]*)\{", re.MULTILINE)


def check_nonisolated_identifiable(features_dir=None):
    """Each type or extension in WSIEFeatures that conforms to
    `Identifiable` is marked `nonisolated`. The target runs on the main
    actor by default, which makes such a conformance main-actor isolated,
    and Swift 6 rejects it where SwiftUI needs an `Identifiable` item
    (`.sheet(item:)`, `ForEach`) (docs/app-spec.md, 1.2 and section 5)."""
    features_dir = FEATURES_DIR if features_dir is None else features_dir
    problems = []
    for path in sorted(features_dir.rglob("*.swift")) if features_dir.exists() else []:
        code = blank_strings_and_comments(path.read_text(encoding="utf-8"))
        for match in TYPE_DECLARATION.finditer(code):
            clause = re.split(r"\bwhere\b", match.group(4))[0]
            if re.search(r"\bIdentifiable\b", clause) and not re.search(r"\bnonisolated\b", match.group(1)):
                problems.append(f"{shown(path)}:{line_of(code, match.start(2))}: {match.group(2)} {match.group(3)} "
                                "conforms to Identifiable, so mark it nonisolated; under the target's main-actor "
                                "default the conformance is isolated and Swift 6 rejects it (docs/app-spec.md, 1.2)")
    return problems


SAVED_MEAL_WRITE = re.compile(r"\bsavedMeals\s*\.\s*(?:save|remove)\s*\(")
MEALS_CHANGED = re.compile(r"\bmealsChanged\s*\+=\s*1\b")
FUNCTION = re.compile(r"\bfunc\s")


def check_saved_meal_writes(features_dir=None):
    """Each function of shipped code in WSIEFeatures that saves or removes a
    saved meal also raises `mealsChanged`, so every area that shows the
    state hears of it (docs/app-spec.md, 1.4).

    Not seen: where a function ends, since the check cuts at each `func`; a
    second write with no raise of its own, since one raise clears the
    function (`NearbyModel.toggleSave` has two:
    `NearbyModelTests.aSaveOrUnsaveTellsMealsOnceItIsWritten`); a raise that
    runs when the write throws; a write through an alias or in App/."""
    features_dir = FEATURES_DIR if features_dir is None else features_dir
    problems = []
    for path in sorted(features_dir.rglob("*.swift")) if features_dir.exists() else []:
        code = blank_strings_and_comments(path.read_text(encoding="utf-8"))
        in_debug = debug_flags(code)
        starts = [0, *(match.start() for match in FUNCTION.finditer(code)), len(code)]

        def shipped(pattern, start, end):
            lines = (line_of(code, match.start()) for match in pattern.finditer(code, start, end))
            return [line for line in lines if not in_debug[line - 1]]

        for start, end in zip(starts, starts[1:]):
            writes = shipped(SAVED_MEAL_WRITE, start, end)
            if not writes or shipped(MEALS_CHANGED, start, end):
                continue
            problems.append(f"{shown(path)}:{writes[0]}: saves or removes a saved meal and does "
                            "not raise mealsChanged; another area then shows the old state (docs/app-spec.md, 1.4)")
    return problems


HAPTICS_HOST = re.compile(r"\.wsieHaptics\(")
SHELL_HAPTICS_HOST = re.compile(r"\.wsieHaptics\(\s*shell\.haptics\s*\)")
HAPTICS_PLAYER = re.compile(r"\bWSIEHaptics\(")


def check_haptics_host(roots=None):
    """One haptics player for the app, hosted once: `RootScene` applies
    `.wsieHaptics(shell.haptics)`, only `AppShell` makes a `WSIEHaptics(`,
    and no other shipped code in WSIEFeatures or App/ hosts one, so every
    area's haptics reach the phone and none plays twice (docs/app-spec.md,
    3.2). `roots[0]` is WSIEFeatures."""
    roots = (FEATURES_DIR, APP_DIR) if roots is None else roots
    host = roots[0] / "Shell" / "RootScene.swift"
    owner = roots[0] / "Shell" / "AppShell.swift"
    problems = []
    hosted = 0
    for root in roots:
        for path in sorted(root.rglob("*.swift")) if root.exists() else []:
            code = blank_strings_and_comments(path.read_text(encoding="utf-8"))
            in_debug = debug_flags(code)
            where = shown(path)

            def shipped(index):
                return not in_debug[line_of(code, index) - 1]

            for match in HAPTICS_HOST.finditer(code):
                if not shipped(match.start()):
                    continue
                if path == host and SHELL_HAPTICS_HOST.match(code, match.start()):
                    hosted += 1
                else:
                    problems.append(f"{where}:{line_of(code, match.start())}: .wsieHaptics( only in RootScene, on "
                                    "shell.haptics; a second host plays each event twice (docs/app-spec.md, 3.2)")
            for match in HAPTICS_PLAYER.finditer(code):
                if path != owner and shipped(match.start()):
                    problems.append(f"{where}:{line_of(code, match.start())}: WSIEHaptics( only in AppShell; "
                                    "read the player from the environment (docs/app-spec.md, 3.2)")
    if hosted != 1:
        problems.append(f"{shown(host)}: hosts .wsieHaptics(shell.haptics) {hosted} times, not once; without it every "
                        "area's haptics are silent (docs/app-spec.md, 3.2)")
    return problems


TEXT_BUTTON_ROW = re.compile(r"\b(?:Lazy)?HStack\b")
TEXT_BUTTON = re.compile(r"\bWSIETextButton\s*\(")
NESTED_LAYOUT = re.compile(r"\b(?:Lazy[HV]Stack|[HVZ]Stack|WSIEAdaptiveStack|WSIEFlowLayout|WSIETopBar)\b")


def text_buttons_side_by_side(content):
    """How many text buttons claim the width of a row that holds `content`:
    its own and a nested row's each count, any other nested layout counts
    once when it holds one."""
    count, start = 0, 0
    for match in NESTED_LAYOUT.finditer(content):
        if match.start() < start:
            continue
        count += len(TEXT_BUTTON.findall(content[start:match.start()]))
        inner, start = groups_after(content, match.end())
        beside = text_buttons_side_by_side(inner)
        count += beside if TEXT_BUTTON_ROW.fullmatch(match.group()) else min(beside, 1)
    return count + len(TEXT_BUTTON.findall(content[start:]))


def check_text_button_rows(roots=None):
    """No row (`HStack`) in the app or its design module puts two or more text
    buttons side by side (DesignDoc.md, section 2, Top bar; its limits are
    in section 10's denylists). A nested row is part of the outer one."""
    problems = []
    for root in (DESIGN_DIR, FEATURES_DIR, APP_DIR) if roots is None else roots:
        for path in sorted(root.rglob("*.swift")) if root.exists() else []:
            raw = path.read_text(encoding="utf-8")
            raw_lines = raw.splitlines()
            code = blank_strings_and_comments(raw)
            reported_to = 0
            for match in TEXT_BUTTON_ROW.finditer(code):
                if match.start() < reported_to:
                    continue
                content, end = groups_after(code, match.end())
                if text_buttons_side_by_side(content) < 2:
                    continue
                line_no = line_of(code, match.start())
                allow = ALLOW.search(raw_lines[line_no - 1])
                if not (allow and allow.group(1).strip()):
                    reported_to = end
                    problems.append(f"{shown(path)}:{line_no}: two text buttons in an HStack break inside a word at "
                                    "large text; use WSIETopBar, or WSIEFlowLayout elsewhere (DesignDoc.md, "
                                    "section 2, Top bar)")
    return problems


def tour_matrix():
    """The rows of UITests/TourMatrix.json, one per full-tour job."""
    return json.loads(TOUR_MATRIX.read_text(encoding="utf-8"))["include"]


def tour_configs(rows=None):
    """{config: True when it runs at an accessibility text size} from the
    tour matrix."""
    rows = tour_matrix() if rows is None else rows
    return {row["config"]: "Accessibility" in row["text_size"] for row in rows}


SHARD = re.compile(r"^(\d+)-of-(\d+)$")


def tour_appearances(rows=None):
    """{config: "light" or "dark"} from the tour matrix; check_tour_matrix
    keeps one appearance per configuration. The run summary reads it to say
    which colour scheme judged a screen (DesignDoc.md, section 9)."""
    rows = tour_matrix() if rows is None else rows
    return {row["config"]: row["appearance"] for row in rows}


def tour_shards(rows=None):
    """{config: [k for each `shard: k-of-n` row]} and {config: {n}} from the
    tour matrix; a configuration with no shard rows runs whole and is in
    neither."""
    rows = tour_matrix() if rows is None else rows
    indexes, counts = {}, {}
    for row in rows:
        shard = SHARD.match(str(row.get("shard", "")))
        if shard:
            indexes.setdefault(row["config"], []).append(int(shard.group(1)))
            counts.setdefault(row["config"], set()).add(int(shard.group(2)))
    return indexes, counts


def check_tour_matrix(matrix, where="TourMatrix.json"):
    """UITests/TourMatrix.json is {"include": rows}, the shape a workflow
    matrix takes. Each row names a device, a configuration, an appearance
    and a text size, and a shard (`k-of-n`) when its configuration runs as
    shards; every row of a configuration agrees on the rest, so a shard
    tours the same screens as its siblings. `where` names the source in
    each problem."""
    if not isinstance(matrix, dict) or set(matrix) != {"include"} or not isinstance(matrix["include"], list) \
            or not matrix["include"]:
        return [f"{where}: must be {{\"include\": [rows]}} with at least one row"]
    problems, seen, sharded = [], {}, {}
    for number, row in enumerate(matrix["include"], 1):
        if not isinstance(row, dict):
            problems.append(f"{where}: row {number} must be an object")
            continue
        missing = [field for field in MATRIX_FIELDS if not isinstance(row.get(field), str)]
        unknown = sorted(set(row) - set(MATRIX_FIELDS) - {"shard"})
        if missing or unknown:
            problems += [f"{where}: row {number} needs {field} (a string)" for field in missing]
            problems += [f"{where}: row {number} has unknown field {field}" for field in unknown]
            continue
        problems += [f"{where}: row {number} {field} must be one of {', '.join(allowed)}"
                     for field, allowed in MATRIX_FIELDS.items() if allowed and row[field] not in allowed]
        if not re.fullmatch(r"[a-z]+(-[a-z0-9]+)*", row["config"]):
            problems.append(f"{where}: row {number} config '{row['config']}' must be lower-case words and hyphens")
        if "shard" in row and not SHARD.match(str(row["shard"])):
            problems.append(f"{where}: row {number} shard must read k-of-n")
        rest = {field: row[field] for field in MATRIX_FIELDS}
        if seen.setdefault(row["config"], rest) != rest:
            problems.append(f"{where}: the rows of {row['config']} differ in more than their shard")
        sharded.setdefault(row["config"], set()).add("shard" in row)
    problems += [f"{where}: {config} runs both whole and as shards"
                 for config, kinds in sharded.items() if len(kinds) > 1]
    return problems


def tour_pending(data=None):
    """The planned states of UITests/TourPending.json."""
    data = json.loads(TOUR_PENDING.read_text(encoding="utf-8")) if data is None else data
    return data["states"]


def check_tour_pending(data=None, names=None):
    """UITests/TourPending.json lists the planned tour states that wait on a
    lower-layer change: each names a state of an area (TOUR_AREAS, by its
    prefix) and the gap it waits on (`G<n>`, docs/app-spec.md). A state is
    pending or registered, never both, so registering one means taking it
    off the list."""
    where = "TourPending.json"
    data = json.loads(TOUR_PENDING.read_text(encoding="utf-8")) if data is None else data
    names = tour_state_names() if names is None else names
    if not isinstance(data, dict) or set(data) != {"states"} or not isinstance(data["states"], list):
        return [f"{where}: must be {{\"states\": [...]}}; with none pending, the list is empty"]
    problems, seen = [], set()
    for number, entry in enumerate(data["states"], 1):
        if not isinstance(entry, dict) or set(entry) != set(PENDING_FIELDS) \
                or not all(isinstance(entry[field], str) for field in PENDING_FIELDS):
            problems.append(f"{where}: entry {number} needs exactly {', '.join(PENDING_FIELDS)}, each a string")
            continue
        name, area = entry["name"], entry["area"]
        if area not in TOUR_AREAS:
            problems.append(f"{where}: {name} names area '{area}'; areas are {', '.join(TOUR_AREAS)}")
        elif not name.startswith(TOUR_AREAS[area]):
            problems.append(f"{where}: {name} must start with {' or '.join(TOUR_AREAS[area])}, as {area} states do")
        if not re.fullmatch(r"G\d+", entry["gap"]):
            problems.append(f"{where}: {name} gap must name a gap of docs/app-spec.md, such as G3")
        if name in names:
            problems.append(f"{where}: {name} is registered in TourRegistry.swift; take it off the pending list")
        if name in seen:
            problems.append(f"{where}: {name} is listed twice")
        seen.add(name)
    return problems


def tour_state_order(registry=None):
    """The TourRegistry.states names in array order, which the shard split
    breaks ties by."""
    registry = TOUR_REGISTRY.read_text(encoding="utf-8") if registry is None else registry
    array = re.search(r"static let states:\s*\[TourState\]\s*=\s*\[\n(.*?)^\s*\]\s*$", registry, re.S | re.M)
    if not array:
        return []
    found = re.findall(r"\bname:\s*\"([\w-]+)\"|\.gallery\(\s*\"(\w+)\"|" + FIXTURE_LINE, array.group(1))
    return [name or fixture or f"gallery-{page}" for name, page, fixture in found]


def split_tour(weights, count):
    """For each of `count` shards, the positions in `weights` it gets, in
    ascending order: TourShard.split in TourAudit, which the tour runs.
    Heaviest first, ties in position order, each goes to the shard with the
    least weight so far, ties to the lower shard. Both test against
    Packages/WSIEKit/Tests/TourAuditTests/tour-shard-cases.json."""
    loads, shards = [0] * count, [[] for _ in range(count)]
    for position in sorted(range(len(weights)), key=lambda p: (-weights[p], p)):
        lightest = min(range(count), key=lambda k: (loads[k], k))
        shards[lightest].append(position)
        loads[lightest] += weights[position]
    return [sorted(shard) for shard in shards]


def check_tour_time(weights=None, order=None, names=None, configs=None, shards=None):
    """UITests/TourWeights.json gives every tour state a whole number of
    seconds in every configuration UITests/TourMatrix.json runs, each
    stamped with the run that measured that state there, or "estimate"
    (seconds no run has measured yet), which needs an owner and a removal
    condition; each sharded
    configuration's matrix rows are shards 1 to n of one n; and in every
    configuration the heaviest shard its own weights predict, plus
    TOUR_OVERHEAD, stays under TOUR_STEP_BUDGET. Deterministic, so a slow
    runner cannot fail it; contact_sheet.py compares the weights with each
    run and warns."""
    if weights is None:
        weights = json.loads(TOUR_WEIGHTS.read_text(encoding="utf-8"))
    order = tour_state_order() if order is None else order
    names = tour_state_names() if names is None else names
    configs = tour_configs() if configs is None else configs
    indexes, counts = tour_shards() if shards is None else shards
    where = "TourWeights.json"
    problems = []
    if set(order) != names or len(order) != len(names):
        problems.append("TourRegistry.swift: the states array does not read as one line per state, so the "
                        "shard split cannot be predicted; keep one `name:`, `.gallery(` or `.fixture(` line per state")
    unknown = sorted(set(weights) - {"configs", "estimates"})
    if unknown:
        problems.append(f"{where}: unknown field {', '.join(unknown)}")
    weighed = weights.get("configs")
    if not isinstance(weighed, dict):
        return problems + [f"{where}: configs must map each configuration to its runs and seconds"]
    for config in sorted(set(configs) - set(weighed)):
        problems.append(f"{where} has no weights for {config}, which TourMatrix.json runs; each configuration "
                        "splits by its own seconds")
    for config in sorted(set(weighed) - set(configs)):
        problems.append(f"{where}: config '{config}' is not a configuration TourMatrix.json runs")
    for config in sorted(set(weighed) & set(configs)):
        problems += config_weight_problems(f"{where} {config}", weighed[config], order, names)
    problems += estimate_problems(weights.get("estimates"), weighed)
    for sharded in sorted(counts):
        if len(counts[sharded]) != 1 or sorted(indexes[sharded]) != list(range(1, max(counts[sharded]) + 1)):
            problems.append(f"TourMatrix.json: the {sharded} rows must be shards 1-of-n to n-of-n of one n")
    if problems:
        return problems
    for config in sorted(configs):
        problems += shard_time_problems(config, weighed[config]["seconds"], order, max(counts.get(config, {1})))
    return problems


# The stamp of seconds no run has measured yet.
ESTIMATE = "estimate"


def config_weight_problems(where, entry, order, names):
    """One configuration's `{"runs": {state: run id or "estimate"},
    "seconds": {state: seconds}}`. Each state carries the run that measured
    it in this configuration, since a scoped run measures only some."""
    if not isinstance(entry, dict):
        return [f"{where}: must hold runs and seconds"]
    problems = []
    unknown = sorted(set(entry) - {"runs", "seconds"})
    if unknown:
        problems.append(f"{where}: unknown field {', '.join(unknown)}")
    seconds, runs = entry.get("seconds"), entry.get("runs")
    if not isinstance(seconds, dict):
        return problems + [f"{where}: seconds must map each tour state to its seconds"]
    if not isinstance(runs, dict) or set(runs) != set(seconds):
        problems.append(f"{where}: runs must stamp each weighed state with the run that measured it, "
                        f"or \"{ESTIMATE}\"")
    else:
        for state, run in sorted(runs.items()):
            if type(run) is not int and run != ESTIMATE:
                problems.append(f"{where}: the run of '{state}' must be the id of the run that measured it, "
                                f"or \"{ESTIMATE}\"")
    for state in order:
        if state not in seconds:
            problems.append(f"{where} has no weight for '{state}'; add an estimate (stamped \"{ESTIMATE}\") and "
                            "copy the measured value from the next run's TourWeights.proposed.json")
    for state, value in seconds.items():
        if state not in names:
            problems.append(f"{where} weighs '{state}', which TourRegistry.swift lacks")
        if type(value) is not int or value < 1:
            problems.append(f"{where}: the weight of '{state}' must be a whole number of seconds, at least 1")
    return problems


ESTIMATE_FIELDS = ("owner", "removal")


def estimated_states(weights):
    """{config: [states stamped "estimate"]}, configurations with none left
    out. check_full_tour.py fails a ready pull request while any is left."""
    found = {}
    for config, entry in (weights.get("configs") or {}).items():
        runs = entry.get("runs") if isinstance(entry, dict) else None
        if not isinstance(runs, dict):
            continue
        listed = sorted(state for state, run in runs.items() if run == ESTIMATE)
        if listed:
            found[config] = listed
    return found


def estimate_problems(estimates, weighed):
    """`estimates` is {} when no state is stamped "estimate", else {"owner":
    a role, "removal": the condition that ends them} (DesignDoc.md,
    section 10)."""
    where = "TourWeights.json estimates"
    stamped = estimated_states({"configs": weighed})
    if not stamped:
        return [] if estimates == {} else [f"{where}: no state is stamped \"{ESTIMATE}\", so estimates must be {{}}"]
    if not isinstance(estimates, dict):
        return [f"{where}: must be an object with {', '.join(ESTIMATE_FIELDS)} while a state is stamped "
                f"\"{ESTIMATE}\""]
    problems = []
    unknown = sorted(set(estimates) - set(ESTIMATE_FIELDS))
    if unknown:
        problems.append(f"{where}: unknown field {', '.join(unknown)}")
    for field in ESTIMATE_FIELDS:
        if not isinstance(estimates.get(field), str) or not estimates[field].strip():
            problems.append(f"{where}: {field} must name {'a role' if field == 'owner' else 'what ends them'}")
    return problems


def shard_time_problems(config, seconds, order, count):
    """The heaviest of `count` shards split by this configuration's seconds,
    plus TOUR_OVERHEAD, against TOUR_STEP_BUDGET."""
    where = "TourWeights.json"
    values = [seconds[state] for state in order]
    loads = [sum(values[p] for p in shard) for shard in split_tour(values, count)]
    heaviest = max(range(count), key=lambda k: loads[k])
    if loads[heaviest] + TOUR_OVERHEAD <= TOUR_STEP_BUDGET:
        return []
    alone = [state for state in order if seconds[state] + TOUR_OVERHEAD > TOUR_STEP_BUDGET]
    budget = f"over the {TOUR_STEP_BUDGET // 60}-minute rule (DesignDoc.md, section 10, Workflow)"
    if alone:
        return [f"{where}: {config} {state} alone is predicted at {minutes(seconds[state] + TOUR_OVERHEAD)} min with "
                f"the {TOUR_OVERHEAD} s overhead allowance, {budget}; no shard count fixes that, so split "
                "the state" for state in alone]
    tag = f"{heaviest + 1}-of-{count}" if count > 1 else "the whole tour"
    return [f"{where}: {config} {tag} is predicted at {minutes(loads[heaviest] + TOUR_OVERHEAD)} min "
            f"with the {TOUR_OVERHEAD} s overhead allowance, {budget}; add a shard row to TourMatrix.json"]


def minutes(seconds):
    return f"{seconds / 60:.1f}"


LINE_LIMIT_CALL = re.compile(r"\.wsieLineLimit\s*\([^()]*\bid\s*:\s*\.(\w+)")


def line_limit_ids(typography=None):
    """The WSIELineLimitID values, raw value to case name: the elements
    .wsieLineLimit caps."""
    typography = TYPOGRAPHY_FILE.read_text(encoding="utf-8") if typography is None else typography
    enum = re.search(r"enum WSIELineLimitID\b[^{]*\{(.*?)\n\}", typography, re.S)
    if not enum:
        return {}
    return {raw: case for case, raw in re.findall(r"\bcase\s+(\w+)\s*=\s*\"([^\"]+)\"", enum.group(1))}


def line_limit_callers(sources=None):
    """The WSIELineLimitID case names some view passes to .wsieLineLimit."""
    if sources is None:
        sources = [blank_strings_and_comments(path.read_text(encoding="utf-8")) for path in swift_files()]
    return {case for code in sources for case in LINE_LIMIT_CALL.findall(code)}


def check_waivers(waivers=None, identifiers=None, configs=None, called=None, states=None, capped_types=None):
    """Every clipped-text waiver has the fields DesignDoc.md section 9 asks
    for, names a toured state, a type the policy waives on capped text and a
    capped element that some view caps (only those can fail the tour), and
    lists only configurations that exist and run at default text sizes."""
    if waivers is None:
        waivers = json.loads(AUDIT_WAIVERS.read_text(encoding="utf-8"))["waivers"]
    if identifiers is None:
        identifiers = line_limit_ids()
    called = line_limit_callers() if called is None else called
    configs = tour_configs() if configs is None else configs
    states = tour_state_names() if states is None else states
    if capped_types is None:
        capped_types = {name for name, rule in policy_types().items() if rule == "ratchetedUnlessCapped"}
    where = "AuditWaivers.json"
    problems = []
    if len(waivers) > MAX_WAIVERS:
        problems.append(f"{where}: {len(waivers)} waivers, more than {MAX_WAIVERS}; send the list for design review")
    seen = set()
    for number, waiver in enumerate(waivers, 1):
        unknown = sorted(set(waiver) - set(WAIVER_FIELDS))
        if unknown:
            problems.append(f"{where}: waiver {number} has unknown field {', '.join(unknown)}; a waiver is keyed "
                            "by state, type, identifier and configs")
        missing = [field for field in WAIVER_FIELDS if not waiver.get(field)]
        if missing:
            # An empty configs list would apply nowhere and never be reported unused.
            problems.append(f"{where}: waiver {number} has no {', '.join(missing)}")
            continue
        if waiver["state"] not in states:
            problems.append(f"{where}: waiver {number} names state '{waiver['state']}', which TourRegistry.swift lacks")
        if waiver["type"] not in capped_types:
            problems.append(f"{where}: waiver {number} names type '{waiver['type']}'; only a ratchetedUnlessCapped "
                            f"type ({', '.join(sorted(capped_types))}) can be waived")
        if waiver["identifier"] not in identifiers:
            problems.append(f"{where}: waiver {number} names identifier '{waiver['identifier']}', which is not a "
                            "WSIELineLimitID value; only capped text fails the tour")
        elif identifiers[waiver["identifier"]] not in called:
            problems.append(f"{where}: waiver {number} names identifier '{waiver['identifier']}', but no view "
                            f"calls .wsieLineLimit(..., id: .{identifiers[waiver['identifier']]}); delete the waiver")
        for config in waiver["configs"]:
            if config not in configs:
                problems.append(f"{where}: waiver {number} names configuration '{config}', which TourMatrix.json lacks")
            elif configs[config]:
                problems.append(f"{where}: waiver {number} names {config}, an accessibility text size; "
                                "nothing truncates there, so fix the view")
            key = (waiver["state"], waiver["type"], waiver["identifier"], config)
            if key in seen:
                problems.append(f"{where}: waiver {number} repeats {waiver['state']} {waiver['type']} "
                                f"{waiver['identifier']} in {config}")
            seen.add(key)
    return problems


def tour_state_names(registry=None):
    """The TourState names in TourRegistry.swift: `name: "..."` lines,
    `.gallery("<page>")` lines, which name gallery-<page>, and
    `.fixture("<name>"` lines."""
    registry = TOUR_REGISTRY.read_text(encoding="utf-8") if registry is None else registry
    named = re.findall(r"^\s*name:\s*\"([\w-]+)\"", registry, re.M)
    fixtures = re.findall(r"^\s*" + FIXTURE_LINE, registry, re.M)
    return set(named) | set(fixtures) | {f"gallery-{page}" for page in toured_pages(registry)}


def xcode_version(macos_env=None):
    """XCODE_VERSION from .github/macos.env, or None when it names none."""
    macos_env = MACOS_ENV.read_text(encoding="utf-8") if macos_env is None else macos_env
    match = re.search(r"^XCODE_VERSION=(\S+)", macos_env, re.M)
    return match.group(1) if match else None


def check_long_names(sources=None, waivers=None, configs=None):
    """Every toured feature fixture that shows long place names has a
    clipped-text waiver for the place name in every configuration at default
    text sizes: a name stops at two lines there, and the tour fails on it
    only on a Mac. The check goes by name: it sees a fixture whose own call,
    trailing closures included, uses a list named `long...Places`."""
    if sources is None:
        sources = [path.read_text(encoding="utf-8") for path in sorted(FEATURES_DIR.rglob("*Fixtures.swift"))]
    if waivers is None:
        waivers = json.loads(AUDIT_WAIVERS.read_text(encoding="utf-8"))["waivers"]
    configs = tour_configs() if configs is None else configs
    waived = {(waiver["state"], config) for waiver in waivers
              if (waiver["type"], waiver["identifier"]) == ("textClipped", "place.row.name")
              for config in waiver["configs"]}
    toured = tour_state_names()
    problems = []
    for source in sources:
        code = blank_strings_and_comments(source)
        for match in FIXTURE_NAME.finditer(source):
            call, _ = groups_after(code, source.index("(", match.start()))
            if match.group(1) not in toured or not LONG_PLACES.search(call):
                continue
            missing = [config for config, accessibility in configs.items()
                       if not accessibility and (match.group(1), config) not in waived]
            if missing:
                problems.append(f"AuditWaivers.json: {match.group(1)} shows long place names and needs a textClipped "
                                f"waiver for place.row.name in {', '.join(missing)}")
    return problems


def policy_types(policy=None):
    """{type name: rule case} from the AuditPolicy.types table."""
    policy = AUDIT_POLICY.read_text(encoding="utf-8") if policy is None else policy
    return dict(re.findall(r"AuditTypePolicy\(\s*name:\s*\"(\w+)\",\s*rule:\s*\.(\w+)", policy))


COMPONENT_FIELDS = {"name": str, "type": str, "element": str, "identifier": str, "identifierMatch": str,
                    "component": str, "configs": list, "reason": str, "owner": str, "removeWhen": str}
PAIR_EVIDENCE = {"pairs": list, "drawnIn": dict}
CLIP_TYPE = "textClipped"
CLIP_EVIDENCE = {"gate": str, "probedOnXcode": str}
PAIR_FIELDS = {"foreground": str, "background": str, "bar": str, "computed": dict}
PAIR_BARS = {bar: gen_tokens.MIN_RATIO[bar] for bar in ("text", "ui")}
NOT_DRAWN = "not drawn"
ELEMENT_VIEWS = {"button": "Button", "staticText": "Text"}
IDENTIFIER_CALLS = {"exact": r"prefix\s*\)", "exactOrDotted": r"(?:prefix\s*\)|identifier\()"}
# An enum whose body opens with `static let prefix = "..."`, as WSIEPrimaryID.
ID_PREFIX = re.compile(r"\benum\s+(\w+)[^{]*\{\s*(?:public\s+)?static\s+let\s+prefix\s*=\s*\"([^\"]+)\"")
PRIMARY_COPY = re.compile(r"\bstatic\s+let\s+primaryPrefix\s*=\s*\"([^\"]+)\"")


def unique_keys(pairs):
    """An object_pairs_hook that refuses a key written twice, since readers
    differ on which one counts."""
    keys = [key for key, _ in pairs]
    repeated = sorted({key for key in keys if keys.count(key) > 1})
    if repeated:
        raise ValueError(f"key {', '.join(repeated)} is written twice in one object")
    return dict(pairs)


def field_problems(entry, fields):
    """Problems with one JSON object's shape: it holds exactly `fields`,
    each of its type and not empty."""
    if not isinstance(entry, dict):
        return ["is not an object"]
    problems = [f"has unknown field {field}" for field in sorted(set(entry) - set(fields))]
    for field, kind in fields.items():
        if field not in entry:
            problems.append(f"has no {field}")
        elif not isinstance(entry[field], kind):
            problems.append(f"gives {field} as {type(entry[field]).__name__}, not {kind.__name__}")
        elif not (entry[field].strip() if kind is str else entry[field]):
            problems.append(f"has an empty {field}")
    return problems


def component_shape_problems(rule):
    """Problems with the shape of one AuditComponents.json rule and of the
    pairs in it; the checks that follow read a rule only when it has none.
    A textClipped rule gives CLIP_EVIDENCE, any other PAIR_EVIDENCE."""
    clip = isinstance(rule, dict) and rule.get("type") == CLIP_TYPE
    problems = field_problems(rule, {**COMPONENT_FIELDS, **(CLIP_EVIDENCE if clip else PAIR_EVIDENCE)})
    if problems:
        return problems
    if not all(isinstance(config, str) for config in rule["configs"]):
        problems.append("lists a configuration that is not text")
    if clip:
        return problems
    if not all(isinstance(file, str) for file in rule["drawnIn"].values()):
        problems.append("names a drawnIn file that is not text")
    for number, pair in enumerate(rule["pairs"], 1):
        shape = field_problems(pair, PAIR_FIELDS)
        if not shape:
            shape = [f"gives {mode} as {value!r}, neither a ratio nor '{NOT_DRAWN}'"
                     for mode, value in pair["computed"].items()
                     if isinstance(value, bool) or not (isinstance(value, (int, float)) or value == NOT_DRAWN)]
        problems += [f"pair {number} {problem}" for problem in shape]
    return problems


def accepted_components(text=None):
    """The rules of UITests/AuditComponents.json, malformed ones too."""
    text = AUDIT_COMPONENTS.read_text(encoding="utf-8") if text is None else text
    data = json.loads(text, object_pairs_hook=unique_keys)
    if not isinstance(data, dict) or set(data) - {"_rule"} != {"components"} or not isinstance(data["components"], list):
        raise ValueError("the file must hold a components list and, besides it, only _rule")
    return data["components"]


def readable_components():
    """The well-formed rules, for checks that only consult them;
    check_accepted_components reports the rest."""
    try:
        return [rule for rule in accepted_components() if not component_shape_problems(rule)]
    except ValueError:
        return []


def check_token_pairs(rule, modes, tokens):
    """Problems with the pairs one accepted component states against
    WCAG 2.2 (SC 1.4.3 for text, 1.4.11 for a control's edge): every
    pair is one tokens.json declares, with that bar; it says for each
    appearance in `modes`, and no other, the ratio computed from the tokens
    or that its foreground is clear; each appearance has a drawn text pair;
    and an edge is stated against every color it touches."""
    declared = {(pair["fg"], pair["bg"]): pair["kind"]
                for pair in [*tokens["contrastPairs"], *gen_tokens.edge_pairs(tokens)]}
    pairs = [(pair["foreground"], pair["background"]) for pair in rule["pairs"]]
    problems = [f"states {fg} on {bg} twice" for fg, bg in sorted({pair for pair in pairs if pairs.count(pair) > 1})]
    text_modes = set()
    for pair, (foreground, background) in zip(rule["pairs"], pairs):
        what, bar, computed = f"{foreground} on {background}", pair["bar"], pair["computed"]
        if bar not in PAIR_BARS:
            problems.append(f"gives {what} the bar '{bar}', not one of {', '.join(PAIR_BARS)}")
            continue
        unknown = [token for token in dict.fromkeys((foreground, background))
                   if any(token not in tokens["color"][mode] for mode in ("light", "dark"))]
        if unknown:
            problems.append(f"names color token {', '.join(unknown)}, which tokens.json lacks")
            continue
        if declared.get((foreground, background)) != bar:
            problems.append(f"states {what} as a {bar} pair, which tokens.json does not declare")
            continue
        if set(computed) != modes:
            problems.append(f"gives {what} for {', '.join(sorted(computed))}, but its configs run in "
                            f"{', '.join(sorted(modes))}")
            continue
        for mode, stated in computed.items():
            palette = tokens["color"][mode]
            clear = gen_tokens.is_clear(palette, foreground)
            if clear or stated == NOT_DRAWN:
                if not (clear and stated == NOT_DRAWN):
                    problems.append(f"states {stated} for {what} in {mode} mode; '{NOT_DRAWN}' goes with a fully "
                                    "clear foreground and with no other")
                continue
            try:
                ratio = gen_tokens.token_ratio(palette, foreground, background)
            except gen_tokens.TokenError as error:
                problems.append(f"states {what} in {mode} mode: {error}")
                continue
            if bar == "text":
                text_modes.add(mode)
            if ratio < PAIR_BARS[bar]:
                problems.append(f"covers {what} in {mode} mode, which tokens.json puts at {ratio:.2f}:1, under the "
                                f"{PAIR_BARS[bar]}:1 {bar} bar; fix the colors, since the finding is then real")
            elif f"{ratio:.2f}" != f"{stated:.2f}":
                problems.append(f"states {stated:.2f}:1 for {what} in {mode} mode, but tokens.json gives "
                                f"{ratio:.2f}:1; look at the component again and update it")
    if not problems:
        problems += [f"states no drawn text pair for {mode} mode, which its configs cover"
                     for mode in sorted(modes - text_modes)]
    for edge in sorted({pair["foreground"] for pair in rule["pairs"] if pair["bar"] == "ui"}):
        missing = sorted({ground for touching, ground, _ in gen_tokens.edge_uses(tokens)
                          if touching == edge and (edge, ground) not in pairs})
        if missing:
            problems.append(f"states {edge} but not on {', '.join(missing)}, which contrastEdges says it touches")
    return problems


def live_matches(text, pattern):
    """Where `pattern` matches in Swift `text` outside its comments, string
    literals included."""
    matches = list(re.finditer(pattern, text))
    if not matches:
        return []
    strings = []
    code = blank_strings_and_comments(text, strings)
    return [match.start() for match in matches
            if not code[match.start()].isspace()
            or any(start <= match.start() < start + len(contents) for start, contents in strings)]


def design_path(name):
    """A path under Sources/WSIEDesign as `audited_sources` keys it."""
    return (DESIGN_DIR / name).relative_to(ROOT).as_posix()


def audited_sources():
    """{path from the root: text} of every Swift file that could set or
    spell an accepted identifier: the package's sources, the app and the UI
    tests."""
    return {path.relative_to(ROOT).as_posix(): path.read_text(encoding="utf-8")
            for root in (SOURCES, APP_DIR, ROOT / "UITests") for path in sorted(root.rglob("*.swift"))}


def check_identifier_owner(rule, sources):
    """Problems with who sets a rule's identifier. The rule's component file
    declares it once, as an enum's `static let prefix`, and applies that enum
    once, to the view that draws the rule's element type. No other code
    spells the identifier or names the enum, since the tour accepts the
    rule's finding on any view that carries it."""
    owner = design_path(rule["component"])
    if owner not in sources:
        return [f"names component file '{rule['component']}', which WSIEDesign lacks"]
    text = sources[owner]
    code = blank_strings_and_comments(text)
    held = [match for match in ID_PREFIX.finditer(text)
            if match.group(2) == rule["identifier"] and not code[match.start()].isspace()]
    if not held:
        return [f"names identifier '{rule['identifier']}', which no enum in {rule['component']} holds as its "
                "static let prefix"]
    enum = held[0].group(1)
    allowed = {(owner, held[0].start(2)), (owner, held[0].start(1))}
    applied = re.compile(rf"\.accessibilityIdentifier\(\s*({enum})\.{IDENTIFIER_CALLS[rule['identifierMatch']]}")
    views = []
    for match in applied.finditer(code):
        views.append(chain_head(code, match.start()))
        allowed.add((owner, match.start(1)))
    problems = []
    if views != [ELEMENT_VIEWS[rule["element"]]]:
        problems.append(f"must have {rule['component']} set {enum} once, on {ELEMENT_VIEWS[rule['element']]}; it is "
                        f"set on {', '.join(views) or 'nothing'}")
    spelled = rf"(?<![\w.]){re.escape(rule['identifier'])}(?!\w)|\b{enum}\b"
    for path, source in sources.items():
        problems += [f"owns '{rule['identifier']}' ({enum}), but {path}:{line_of(source, start)} uses it too"
                     for start in live_matches(source, spelled) if (path, start) not in allowed]
    return problems


def check_drawn_in(rule, sources):
    """Problems with where a rule says its tokens are: every token it states,
    and no other, names a WSIEDesign file whose code refers to it. This shows
    the token is present there, not that the component draws it
    (DesignDoc.md, section 9)."""
    stated = {token for pair in rule["pairs"] for token in (pair["foreground"], pair["background"])}
    problems = [f"states {token} but drawnIn names no file for it" for token in sorted(stated - set(rule["drawnIn"]))]
    problems += [f"names a drawnIn file for {token}, which no pair states"
                 for token in sorted(set(rule["drawnIn"]) - stated)]
    for token, file in rule["drawnIn"].items():
        source = sources.get(design_path(file))
        if source is None:
            problems.append(f"says {token} is drawn in '{file}', which WSIEDesign lacks")
        elif not re.search(rf"\bWSIEColor\.{re.escape(token)}\b", blank_strings_and_comments(source)):
            problems.append(f"says {token} is drawn in {file}, which does not refer to WSIEColor.{token}")
    return problems


def component_names(rule, identifier):
    """True when `identifier` is accepted component `rule`'s by its
    identifierMatch, as AcceptedComponentFinding.names says."""
    return identifier == rule["identifier"] or (
        rule["identifierMatch"] == "exactOrDotted" and identifier.startswith(rule["identifier"] + "."))


def component_covers(rule, entry):
    """The configurations of baseline `entry` in which accepted component
    `rule` accepts its finding, as AcceptedComponentFinding.accepts does. The
    ledger never matches an entry there, so the tour would call it stale."""
    if (entry["type"] != rule["type"] or entry["element"] != rule["element"]
            or not component_names(rule, entry["identifier"])):
        return []
    return [config for config in entry["configs"] if config in rule["configs"]]


def check_clip_rule(rule, sizes, baseline, timeouts, xcode):
    """Problems with a rule that accepts clipped text: the accessibility
    configurations in `sizes` (tour_configs) must judge the same words with
    nothing in the way (DesignDoc.md, section 9). check_waivers refuses a
    waiver there. An entry that leaves the identifier out is the ledger's to
    refuse (AuditLedger.sizeGate), since only a tour knows a line's words."""
    largest = {config for config, accessibility in sizes.items() if accessibility}
    problems = []
    if not largest:
        problems.append("accepts clipped text, but TourMatrix.json runs no accessibility text size to judge it")
    named = sorted(largest & set(rule["configs"]))
    if named:
        problems.append(f"accepts clipped text in {', '.join(named)}; an accessibility text size must judge it")
    for entry in baseline:
        same = entry["type"] == rule["type"] and component_names(rule, entry["identifier"])
        excused = sorted(largest & set(entry["configs"])) if same else []
        if excused:
            problems.append(f"needs {', '.join(excused)} to judge its text, but AuditBaseline.json accepts "
                            f"'{entry['label']}' on {entry['state']} there")
    for state, type_name, configs in timeouts:
        excused = sorted(largest & set(configs)) if type_name == rule["type"] else []
        if excused:
            problems.append(f"needs {', '.join(excused)} to judge its text, but an AuditTimeout lets the "
                            f"{type_name} call on {state} not run there")
    if rule["probedOnXcode"] != xcode:
        problems.append(f"was probed on Xcode {rule['probedOnXcode']}, but .github/macos.env names "
                        f"{xcode or 'no XCODE_VERSION'}; rerun "
                        "the probe there and update reason and probedOnXcode")
    return problems


def check_accepted_components(rules=None, sources=None, appearances=None, ratcheted=None, tokens=None, sizes=None,
                              baseline=None, timeouts=None, xcode=None):
    """Every rule of UITests/AuditComponents.json has exactly the known
    fields, names a ratcheted type, an element type and tour configurations
    the lint knows, has a name and an identifier of its own, and passes
    check_identifier_owner and, by its type, check_clip_rule or
    check_token_pairs and check_drawn_in (DesignDoc.md, section 9)."""
    where = "AuditComponents.json"
    if rules is None:
        try:
            rules = accepted_components()
        except ValueError as error:
            return [f"{where}: {error}"]
    sources = audited_sources() if sources is None else sources
    appearances = tour_appearances() if appearances is None else appearances
    if ratcheted is None:
        ratcheted = {name for name, rule in policy_types().items() if rule != "failing"}
    tokens = json.loads(TOKENS.read_text(encoding="utf-8")) if tokens is None else tokens
    sizes = tour_configs() if sizes is None else sizes
    if baseline is None:
        baseline = json.loads(AUDIT_BASELINE.read_text(encoding="utf-8"))["findings"]
    baseline = [entry for entry in baseline if set(BASELINE_FIELDS) <= set(entry) and isinstance(entry["configs"], list)
                and all(isinstance(text, str) for text in (entry["identifier"], *entry["configs"]))]
    timeouts = audit_timeouts() if timeouts is None else timeouts
    xcode = xcode_version() if xcode is None else xcode
    problems, sound = [], []
    for number, rule in enumerate(rules, 1):
        shape = component_shape_problems(rule)
        problems += [f"{where}: rule {number} {problem}" for problem in shape]
        if not shape:
            sound.append(rule)
    for field in ("name", "identifier"):
        values = [rule[field] for rule in sound]
        problems += [f"{where}: more than one rule has the {field} '{value}'"
                     for value in sorted({value for value in values if values.count(value) > 1})]
    for rule in sound:
        found = []
        if rule["type"] not in ratcheted:
            found.append(f"names type '{rule['type']}', which AuditPolicy does not ratchet")
        if rule["identifierMatch"] not in IDENTIFIER_CALLS:
            found.append(f"gives identifierMatch '{rule['identifierMatch']}', not one of {', '.join(IDENTIFIER_CALLS)}")
        elif rule["element"] not in ELEMENT_VIEWS:
            found.append(f"names element type '{rule['element']}', not one of {', '.join(ELEMENT_VIEWS)}")
        else:
            found += check_identifier_owner(rule, sources)
        unknown = [config for config in rule["configs"] if config not in appearances]
        found += [f"names configuration '{config}', which TourMatrix.json lacks" for config in unknown]
        if len(set(rule["configs"])) != len(rule["configs"]):
            found.append("lists a configuration twice")
        if rule["type"] == CLIP_TYPE:
            found += check_clip_rule(rule, sizes, baseline, timeouts, xcode)
        else:
            if not unknown:
                found += check_token_pairs(rule, {appearances[config] for config in rule["configs"]}, tokens)
            found += check_drawn_in(rule, sources)
        problems += [f"{where}: '{rule['name']}' {problem}" for problem in found]
    return problems


def normal_label(label):
    """The label as `AuditElementKey` keeps it: lower case, every run of
    white space one space."""
    return " ".join(label.lower().split())


def check_baseline(entries=None, states=None, ratcheted=None, configs=None, components=None):
    """Every audit baseline entry names a toured state, a ratcheted audit
    type, an element type, a label in its normal form and tour
    configurations, gives a reason, is the only entry for its state, type
    and element, and is not a finding UITests/AuditComponents.json
    already accepts on every state."""
    if entries is None:
        entries = json.loads(AUDIT_BASELINE.read_text(encoding="utf-8"))["findings"]
    states = tour_state_names() if states is None else states
    if ratcheted is None:
        ratcheted = {name for name, rule in policy_types().items() if rule != "failing"}
    configs = tour_configs() if configs is None else configs
    components = readable_components() if components is None else components
    where = "AuditBaseline.json"
    problems = []
    seen = set()
    for number, entry in enumerate(entries, 1):
        label = f"{where}: finding {number}"
        unknown = sorted(set(entry) - set(BASELINE_FIELDS))
        if unknown:
            problems.append(f"{label} has unknown field {', '.join(unknown)}")
        missing = [field for field in BASELINE_FIELDS if field not in entry]
        if missing:
            problems.append(f"{label} has no {', '.join(missing)}")
            continue
        text_fields = ("state", "type", "element", "identifier", "label", "reason")
        if not all(isinstance(entry[field], str) for field in text_fields):
            problems.append(f"{label}: {', '.join(text_fields)} must be text")
            continue
        if entry["state"] not in states:
            problems.append(f"{label} names state '{entry['state']}', which TourRegistry.swift lacks")
        if entry["type"] not in ratcheted:
            problems.append(f"{label} names type '{entry['type']}', which AuditPolicy does not ratchet")
        if not entry["element"]:
            problems.append(f"{label} names no element type")
        if entry["label"] != normal_label(entry["label"]):
            problems.append(f"{label}: label '{entry['label']}' must be in lower case with single spaces, "
                            f"'{normal_label(entry['label'])}'")
        if not entry["reason"].strip():
            problems.append(f"{label} gives no reason; say why the finding is accepted rather than fixed")
        if not isinstance(entry["configs"], list) or not entry["configs"]:
            problems.append(f"{label} lists no configs")
        else:
            for config in entry["configs"]:
                if config not in configs:
                    problems.append(f"{label} names configuration '{config}', which TourMatrix.json lacks")
            for component in components:
                covered = component_covers(component, entry)
                if covered:
                    problems.append(f"{label}: AuditComponents.json '{component['name']}' accepts it in "
                                    f"{', '.join(covered)}, where the tour would call the entry stale; remove "
                                    "those configs")
        key = (entry["state"], entry["type"], entry["element"], entry["identifier"], entry["label"])
        if key in seen:
            problems.append(f"{label} repeats {entry['state']} {entry['type']} {entry['element']} "
                            f"'{entry['identifier']}' '{entry['label']}'")
        seen.add(key)
    return problems


AUDIT_TIMEOUT = re.compile(r"AuditTimeout\(\s*state:\s*\"([^\"]*)\",\s*type:\s*\"([^\"]*)\",\s*configs:\s*\[([^\]]*)\],")


def audit_timeouts(policy=None):
    """[(state, type, [configs])] for each AuditTimeout in AuditPolicy.swift
    written in the shape check_audit_policy holds them to. contact_sheet.py
    reads it for the floor on calls that did not run (DesignDoc.md, section 9)."""
    policy = AUDIT_POLICY.read_text(encoding="utf-8") if policy is None else policy
    return [(state, type_name, re.findall(r"\"([^\"]*)\"", listed))
            for state, type_name, listed in AUDIT_TIMEOUT.findall(policy)]


KNOWN_NON_RUN = re.compile(r"KnownNonRun\(\s*config:\s*\"([^\"]*)\",\s*screen:\s*\"([^\"]*)\",\s*"
                           r"measuredInRun:\s*\"([^\"]*)\",\s*measured:\s*\"([^\"]*)\"\s*\)")


def known_non_runs(policy=None):
    """{(config, state, type, screen): (run, measured)} for each KnownNonRun
    of an AuditTimeout in AuditPolicy.swift: a screen whose call kept
    running out of time when it was listed, which contact_sheet.py's floor
    does not count (DesignDoc.md, section 9)."""
    policy = AUDIT_POLICY.read_text(encoding="utf-8") if policy is None else policy
    known = {}
    for block in re.split(r"(?=\bAuditTimeout\()", policy):
        header = AUDIT_TIMEOUT.match(block)
        if header:
            for config, screen, run, measured in KNOWN_NON_RUN.findall(block):
                known[(config, header[1], header[2], screen)] = (run, measured)
    return known


def check_audit_policy(policy=None, macos_env=None, typography=None, states=None, configs=None, buttons=None):
    """Every audit exemption and timeout was probed on the Xcode that
    .github/macos.env names, the policy's copy of the line-limited
    identifiers matches WSIELineLimitID and its primaryPrefix matches
    WSIEPrimaryID's, every timeout names a toured state, a policy type and
    tour configurations, and every known non-run sits in its timeout with
    one of its configurations, a screen of its state, a run and ratios that
    pass."""
    policy = AUDIT_POLICY.read_text(encoding="utf-8") if policy is None else policy
    states = tour_state_names() if states is None else states
    configs = tour_configs() if configs is None else configs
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

    capped = set(line_limit_ids(typography))
    copy = re.search(r"\blineLimited:\s*Set<String>\s*=\s*\[([^\]]*)\]", policy)
    copied = set(re.findall(r"\"([^\"]+)\"", copy.group(1))) if copy else set()
    if not capped:
        problems.append("Typography.swift: WSIELineLimitID not found or empty")
    if capped != copied:
        problems.append(f"{where}: lineLimited {sorted(copied)} must equal WSIELineLimitID's values {sorted(capped)}")

    buttons = BUTTONS_FILE.read_text(encoding="utf-8") if buttons is None else buttons
    prefix = dict(ID_PREFIX.findall(buttons)).get("WSIEPrimaryID")
    copy = PRIMARY_COPY.search(policy)
    if prefix is None:
        problems.append("Buttons.swift: WSIEPrimaryID's prefix not found")
    elif not copy or copy.group(1) != prefix:
        problems.append(f"{where}: primaryPrefix {copy and copy.group(1)!r} must equal WSIEPrimaryID's prefix '{prefix}'")

    types = policy_types(policy)
    timeouts = audit_timeouts(policy)
    # A timeout written in another shape would go unchecked, here and by the
    # contact sheet's floor.
    if len(timeouts) != len(re.findall(r"\bAuditTimeout\(\s*state:", policy)):
        problems.append(f"{where}: every AuditTimeout must give state, type and configs in that order, "
                        "each a literal, so the lint can read it")
    known = known_non_runs(policy)
    if len(known) != len(re.findall(r"\bKnownNonRun\(", policy)):
        problems.append(f"{where}: every KnownNonRun must sit in an AuditTimeout and give config, screen, "
                        "measuredInRun and measured in that order, each a literal, once per config and screen")
    for (config, state, type_name, screen), (run, measured) in sorted(known.items()):
        named = next(names for timeout_state, timeout_type, names in timeouts
                     if (timeout_state, timeout_type) == (state, type_name))
        what = f"the known non-run {config} {screen}"
        if config not in named:
            problems.append(f"{where}: {what} names a configuration its {type_name} timeout on {state} lacks")
        if not re.fullmatch(rf"{re.escape(state)}-\d{{2}}", screen):
            problems.append(f"{where}: {what} must name a screen of {state}, {state}-<nn>")
        if not run.isdigit():
            problems.append(f"{where}: {what} must give the screenshots run its PNG was measured in")
        ratios = [float(ratio) for ratio in re.findall(r"(\d+(?:\.\d+)?):1", measured)]
        if not ratios:
            problems.append(f"{where}: {what} must give the contrast ratios measured from its PNG")
        # The bar every declared text pair meets (gen_tokens.py --check), at
        # every text size.
        elif min(ratios) < gen_tokens.MIN_RATIO["text"]:
            problems.append(f"{where}: {what} measured {min(ratios)}:1, under the {gen_tokens.MIN_RATIO['text']}:1 "
                            "text needs; that is a contrast fault to fix, not a call to stop judging")
    for state, type_name, names in timeouts:
        if state not in states:
            problems.append(f"{where}: a timeout names state '{state}', which TourRegistry.swift lacks")
        if type_name not in types:
            problems.append(f"{where}: a timeout names type '{type_name}', which AuditPolicy.types lacks")
        if not names:
            problems.append(f"{where}: the {type_name} timeout on {state} lists no configs")
        for config in names:
            if config not in configs:
                problems.append(f"{where}: the {type_name} timeout on {state} names configuration '{config}', "
                                "which TourMatrix.json lacks")
    return problems


LIVE_MAP = re.compile(r"\bAcceptedMapText\(\s*state:\s*\"([^\"]*)\",\s*twin:\s*\"([^\"]*)\",\s*type:\s*\"([^\"]*)\",")
APPLE_MAP = re.compile(r"\.mapKit\b")
MAP_VIEW = re.compile(r"\b(?:NearbyMap|MKMapView)\b|\bMap\s*(?:<[^>]*>\s*)?[({]|\bMap\.init\b")

# The files that build Apple's map: NearbyMap's own body, and `.mapKit`.
MAP_VIEW_FILES = {"NearbyResults.swift", "MapSurface.swift"}


def live_map(policy=None):
    """(state, twin, type) of the AcceptedMapText in AuditPolicy.swift, None
    when there is none in the shape check_live_map holds it to.
    contact_sheet.py lists what the tour reports under it."""
    policy = AUDIT_POLICY.read_text(encoding="utf-8") if policy is None else policy
    found = LIVE_MAP.search(policy)
    return found.groups() if found else None


def check_live_map(policy=None, sources=None, states=None):
    """At most one state may report text on Apple's map: it and its twin are
    toured, its type is element detection, and it is the one feature fixture
    that names `.mapKit`, so the audit reads street names nowhere else
    (DesignDoc.md, section 9). No file but MAP_VIEW_FILES builds the map."""
    policy = AUDIT_POLICY.read_text(encoding="utf-8") if policy is None else policy
    if sources is None:
        sources = {path.name: path.read_text(encoding="utf-8") for path in sorted(FEATURES_DIR.rglob("*.swift"))}
    states = tour_state_names() if states is None else states
    where = "AuditPolicy.swift"
    problems = []
    written = len(re.findall(r"\bAcceptedMapText\(", policy))
    found = live_map(policy)
    if written > 1:
        problems.append(f"{where}: {written} AcceptedMapText entries; one state shows Apple's map")
    if written and not found:
        problems.append(f"{where}: AcceptedMapText must give state, twin and type in that order, each a literal")
    state, twin, type_name = found or (None, None, None)
    if found:
        for name in (state, twin):
            if name not in states:
                problems.append(f"{where}: AcceptedMapText names state '{name}', which TourRegistry.swift lacks")
        if state == twin:
            problems.append(f"{where}: AcceptedMapText names '{state}' as its own twin")
        if type_name != "elementDetection":
            problems.append(f"{where}: AcceptedMapText names type '{type_name}'; only elementDetection reads map text")
    named = []
    for name, source in sources.items():
        code = blank_strings_and_comments(source)
        in_fixtures = 0
        for match in FIXTURE_NAME.finditer(source):
            uses = len(APPLE_MAP.findall(groups_after(code, source.index("(", match.start()))[0]))
            in_fixtures += uses
            if uses:
                named.append(match.group(1))
        if MAP_VIEW.search(code) and name not in MAP_VIEW_FILES:
            problems.append(f"{name}: builds Apple's map itself; name MapSurface.mapKit, so this lint sees who shows it")
        if len(APPLE_MAP.findall(code)) > in_fixtures:
            problems.append(f"{name}: .mapKit outside a fixture's own call; the app names it in AppEnvironment.swift, "
                            "and a fixture names it where this lint can see which state it is")
    for name in named:
        if name != state:
            problems.append(f"fixture {name} shows Apple's map; only AuditPolicy.liveMap's state may, since the audit "
                            "reads the street names on it")
    if found and state not in named:
        problems.append(f"{where}: no fixture call for {state} names .mapKit, so AcceptedMapText accepts nothing; delete it")
    return problems


def check_dish_art():
    """Every catalogue dish has art that shows only its own food (app-spec G10)."""
    return gen_dish_art.problems()


def check_long_list(filters=None, samples=None):
    """The gallery's longest place list is as long as the service may return
    (PlaceFilters.maximumLimit), so the tour stresses the place row at that
    length; Nearby itself shows up to three rows."""
    filters = PLACE_FILTERS.read_text(encoding="utf-8") if filters is None else filters
    samples = GALLERY_SAMPLES.read_text(encoding="utf-8") if samples is None else samples
    limit = re.search(r"\bstatic let maximumLimit\s*=\s*(\d+)", filters)
    rows = re.search(r"\bstatic let longestPlaceList\s*=\s*(\d+)", samples)
    if not limit or not rows or limit.group(1) != rows.group(1):
        return [f"GallerySamples.swift: longestPlaceList ({rows and rows.group(1)}) must equal "
                f"PlaceFilters.maximumLimit ({limit and limit.group(1)})"]
    return []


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
# Draws the pressable surfaces; their fills count where WSIEPressStyle is used.
PRESS_BODY = "WSIEPressBody"
# The pair kinds that cover each use: text needs a text pair; a symbol or
# spinner (mark) a UI pair or better. Fills and edges are checked apart.
COVERS = {"text": {"text"}, "mark": {"text", "ui"}}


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
        roles = [m.group(1) for m in COLOR_TOKEN.finditer(text) if context_at(text, m.start())[1] in FILL_CALLS]
        if "restingFill" in text:
            roles += resting_roles
        surfaces[name] = set(roles)
    return surfaces


def color_uses(path, surfaces):
    """[(scope, role, use, line, index)] where use is text, mark, fill or edge."""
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
            uses.append((scope, role, use, line_no, index))

    code_lines = code.split("\n")
    for match in COLOR_TOKEN.finditer(code):
        call = context_at(code, match.start())[1]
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


VIEW_USE = re.compile(r"\b([A-Z]\w*)\s*(?:\.\s*init\s*)?[({]")
# A struct that takes views from its caller: a generic View parameter, a
# view builder or a type-erased view.
TAKES_CONTENT = re.compile(r"<[^>{]*:\s*View\b|@ViewBuilder\b|\bAnyView\b")


def check_color_pairs(tokens=None, files=None, design_dir=None):
    """Every color a view draws is a declared pair (tokens.json), so the
    contrast math in gen_tokens.py covers what ships:

      - text and symbols in a view with no fill of its own beyond the page
        grounds must be declared on every page ground;
      - a view that draws its own non-page fill (a pin, a diet box, a primary
        button) names itself in the `views` of each pair it draws, and every
        such fill is in one of those pairs;
      - such a fill is drawn only in WSIEDesign;
      - text and symbols that sit on such a fill count as the filled view's:
        those of the custom views it shows (and theirs, down to a view with a
        fill of its own), and, when it takes content from its caller, those
        inside each call of it. The filled view names their pairs too;
      - an edge is an edge in contrastEdges or a decorative color;
      - every `views` entry is a view that still draws that pair."""
    design_dir = DESIGN_DIR if design_dir is None else design_dir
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

    views, spans, homes = {}, {}, {}
    for path in files:
        where = shown(path)
        code = blank_strings_and_comments(path.read_text(encoding="utf-8"))
        for name, start, end in scopes(code):
            header = code[code.rfind("struct", 0, start):start]
            spans[name] = (code, start, end, bool(TAKES_CONTENT.search(header + code[start:end])))
            homes[name] = path
        for scope, role, use, line_no, index in color_uses(path, surfaces):
            if role in roles:
                views.setdefault(scope, []).append((role, use, f"{where}:{line_no}", path, index))

    def own_fills(scope):
        return {role for role, use, *_ in views.get(scope, ()) if use == "fill"} - page - decorative

    def shown_views(code, start, end):
        return {m.group(1) for m in VIEW_USE.finditer(code, start, end) if m.group(1) in spans}

    def inherited(children, seen):
        """Text and symbol uses of `children` and their own children, down to
        a view with a fill of its own (its text sits on that fill)."""
        found = []
        for child in sorted(children - seen):
            seen.add(child)
            if own_fills(child):
                continue
            found += [(role, use, f"{where} (in {child})") for role, use, where, *_ in views.get(child, ())
                      if use in COVERS]
            code, start, end, _ = spans[child]
            found += inherited(shown_views(code, start, end), seen)
        return found

    hosted = {}
    for scope in sorted(views):
        if not own_fills(scope) or scope not in spans:
            continue
        home = homes[scope]
        if design_dir not in home.parents:
            where = shown(home)
            problems.append(f"{where}: {scope} fills with {', '.join(sorted(own_fills(scope)))} outside WSIEDesign; "
                            "move the filled view into WSIEDesign")
        code, start, end, takes_content = spans[scope]
        children = shown_views(code, start, end) - {scope}
        extra = []
        if takes_content:
            # Each call of the view: its arguments and trailing closures.
            for other, (other_code, other_start, other_end, _) in spans.items():
                for call in re.finditer(rf"\b{scope}\s*(?=[({{])", other_code[:other_end]):
                    if call.start() < other_start or other == scope:
                        continue
                    _, stop = groups_after(other_code, call.end())
                    extra += [(role, use, where) for role, use, where, _, index in views.get(other, ())
                              if use in COVERS and call.end() <= index < stop]
                    children |= shown_views(other_code, call.end(), stop) - {scope}
        hosted[scope] = extra + inherited(children, {scope})

    def kinds(fg, bg, claimed_by=None):
        return {p["kind"] for p in pairs if p["fg"] == fg and p["bg"] == bg
                and (claimed_by is None or claimed_by in p.get("views", []))}

    for scope, used in sorted(views.items()):
        used = [(role, use, where) for role, use, where, *_ in used] + hosted.get(scope, [])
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
    # The checks below read the matrix's configurations, so a malformed
    # matrix stops here.
    matrix_problems = check_tour_matrix(json.loads(TOUR_MATRIX.read_text(encoding="utf-8")))
    if matrix_problems:
        print("\n".join(matrix_problems))
        print(f"design lint: {len(matrix_problems)} problem(s) in the tour matrix", file=sys.stderr)
        return 1
    failures = 0
    files = list(swift_files())
    blanked = {path: blank_strings_and_comments(path.read_text(encoding="utf-8")) for path in files}
    for path in files:
        others = [code for other, code in blanked.items() if other != path]
        for line_no, message in lint_file(path, others):
            print(f"{path.relative_to(ROOT).as_posix()}:{line_no}: {message}")
            failures += 1
    for message in [*check_ui_imports(), *check_foundation_geometry(), *check_ui_test_key_paths(), *check_tour(), *check_chip_label(), *check_feature_tour(), *check_ui_test_ids(), *check_feature_rules(), *check_unbound_marks(), *check_seams(), *check_haptics_host(), *check_text_button_rows(), *check_nonisolated_identifiable(), *check_saved_meal_writes(), *check_waivers(), *check_long_names(), *check_baseline(), *check_audit_policy(), *check_live_map(), *check_accepted_components(),
                    *check_long_list(), *check_color_pairs(files=files), *check_tour_time(),
                    *check_dish_art(), *check_tour_pending()]:
        print(message)
        failures += 1
    if failures:
        print(f"design lint: {failures} problem(s)", file=sys.stderr)
        return 1
    print(f"design lint: {len(files)} files clean; every color pair declared; every gallery page is on the tour; audit waivers, baseline, accepted components and policy well formed; tour matrix, weights and pending list well formed; tour weights fit the time rule; every dish has art")
    return 0


if __name__ == "__main__":
    sys.exit(main())
