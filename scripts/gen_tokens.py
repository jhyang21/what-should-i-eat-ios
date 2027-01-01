"""Generate the Swift design tokens and the contrast report from design/tokens.json.

    python scripts/gen_tokens.py            write the outputs
    python scripts/gen_tokens.py --check    fail if any output is stale or any pair fails contrast

Outputs:
    Packages/WSIEKit/Sources/WSIEDesign/Tokens.generated.swift
    Packages/WSIEKit/Sources/TourAudit/AuditTokens.generated.swift
    App/Assets.xcassets/LaunchBackground.colorset/Contents.json
    design/contrast.md

TourAudit cannot import WSIEDesign (it builds without UIKit, on Windows and
Linux too), so the tokens the screenshot tour's audit reads are copied into it
(AUDIT_SIZES). The system draws the launch screen before any Swift runs, so the
background color is copied into the app's asset catalog too, where
App/Info.plist names it (UILaunchScreen, UIColorName).

Also fails when the cuisines in Packages/WSIEKit/Catalogue/enums.json (if that file
exists) do not match the placemat list one for one. Pass --enums PATH to check
against another copy. The file arrives with the catalogue-foundations branch;
until then the check prints a note and skips. Owner: whoever merges the second
of that branch and design-module; once both are on main, make a missing file
an error in check_cuisines.

Standard library only.
"""

import argparse
import json
import re
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import strict_json  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
TOKENS = ROOT / "design" / "tokens.json"
FONTS = ROOT / "design" / "fonts"
SWIFT_OUT = ROOT / "Packages" / "WSIEKit" / "Sources" / "WSIEDesign" / "Tokens.generated.swift"
AUDIT_OUT = ROOT / "Packages" / "WSIEKit" / "Sources" / "TourAudit" / "AuditTokens.generated.swift"
LAUNCH_OUT = ROOT / "App" / "Assets.xcassets" / "LaunchBackground.colorset" / "Contents.json"
CONTRAST_OUT = ROOT / "design" / "contrast.md"
ENUMS = ROOT / "Packages" / "WSIEKit" / "Catalogue" / "enums.json"

TEXT_STYLES = [
    "largeTitle", "title", "title2", "title3", "headline", "subheadline",
    "body", "callout", "footnote", "caption", "caption2",
]
# The size tokens TourAudit reads: minTapTarget for the clear-top check
# (ClearTop.sitsAbove, DesignDoc.md section 9).
AUDIT_SIZES = ["minTapTarget"]
IMPACT_STYLES = ["light", "medium", "heavy", "soft", "rigid"]
NOTIFICATION_TYPES = ["success", "warning", "error"]
# text and ui: WCAG 2.1 (1.4.3, 1.4.11). shape: skeleton rows, which carry
# no information and only need to be seen; 1.25:1 is the lowest the design
# module accepts for "visible" on the page and on a card (DesignDoc.md, 9).
MIN_RATIO = {"text": 4.5, "ui": 3.0, "shape": 1.25}


class TokenError(Exception):
    pass


# ---------------------------------------------------------------- helpers

def entries(obj):
    """Items of a token group, skipping _rule and other notes."""
    return [(k, v) for k, v in obj.items() if not k.startswith("_")]


def camel(token_id):
    head, *rest = token_id.split("_")
    return head + "".join(part[:1].upper() + part[1:] for part in rest)


def rgba(hex_value, where):
    m = re.fullmatch(r"#([0-9A-Fa-f]{6})([0-9A-Fa-f]{2})?", hex_value)
    if not m:
        raise TokenError(f"{where}: {hex_value!r} is not #RRGGBB or #RRGGBBAA")
    return int(m.group(1) + (m.group(2) or "FF"), 16)


def swift_hex(value):
    return f"0x{value:08X}"


def number(value):
    text = f"{value:.4f}".rstrip("0").rstrip(".")
    return text if text not in ("", "-0") else "0"


# ---------------------------------------------------------------- contrast

def channel(c):
    c /= 255
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def luminance(rgb):
    r, g, b = (channel(x) for x in rgb)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def split(value):
    return ((value >> 24) & 0xFF, (value >> 16) & 0xFF, (value >> 8) & 0xFF, (value & 0xFF) / 255)


def over(fg, bg):
    r, g, b, a = split(fg)
    br, bgg, bb, _ = split(bg)
    return tuple(round(a * x + (1 - a) * y) for x, y in ((r, br), (g, bgg), (b, bb)))


def ratio(fg, bg):
    lf = luminance(over(fg, bg))
    lb = luminance(split(bg)[:3])
    hi, lo = max(lf, lb), min(lf, lb)
    return (hi + 0.05) / (lo + 0.05)


def is_clear(palette, role):
    """True when a color token is fully transparent, so nothing is drawn."""
    return split(rgba(palette[role], role))[3] == 0


def token_ratio(palette, foreground, background):
    """The WCAG contrast ratio of two color tokens in one mode's palette. A
    translucent background has no ratio of its own: what shows through it
    is not known here."""
    ground = rgba(palette[background], background)
    if split(ground)[3] != 1:
        raise TokenError(f"contrast: background {background} is translucent, so {foreground} on it has no one ratio")
    return ratio(rgba(palette[foreground], foreground), ground)


def edge_pairs(tokens):
    """The pairs each edge in contrastEdges makes: the edge against every fill
    it outlines and every color around it, all as UI parts. A primary button's
    edge touches its fill as well as the page; checking only the page let a
    2.6:1 edge-on-fill pair ship (screenshots run 48685613226).
    An edge whose colors already form a text pair needs no row of its own:
    text's 4.5:1 is stricter than a UI part's 3:1. Its use goes on the text
    pair's row instead (`edge_uses_on_text`)."""
    on_text = edge_uses_on_text(tokens)
    return [{"fg": fg, "bg": bg, "kind": "ui", "use": use, "edge": True}
            for fg, bg, use in edge_uses(tokens) if (fg, bg) not in on_text]


def edge_uses(tokens):
    """(edge, color, use) for each color each edge in contrastEdges meets."""
    return [(edge["edge"], bg, f"{edge['use']} ({'fill' if bg in edge['fills'] else 'around'})")
            for edge in tokens["contrastEdges"]["edges"] for bg in [*edge["fills"], *edge["around"]]]


def edge_uses_on_text(tokens):
    """{(fg, bg): [use]} for the edges whose colors already form a text pair,
    so the report shows where else that pair is drawn."""
    text = {(p["fg"], p["bg"]) for p in tokens["contrastPairs"] if p["kind"] == "text"}
    uses = {}
    for fg, bg, use in edge_uses(tokens):
        if (fg, bg) in text:
            uses.setdefault((fg, bg), []).append(use)
    return uses


def contrast_report(tokens):
    colors = tokens["color"]
    rows, failures, seen = [], [], set()
    on_text = edge_uses_on_text(tokens)
    for pair in [*tokens["contrastPairs"], *edge_pairs(tokens)]:
        key = (pair["fg"], pair["bg"])
        if key in seen:
            raise TokenError(f"contrast: {pair['fg']} on {pair['bg']} is listed twice; merge the uses")
        seen.add(key)
        need = MIN_RATIO[pair["kind"]]
        cells = []
        for mode in ("light", "dark"):
            palette = colors[mode]
            for role in (pair["fg"], pair["bg"]):
                if role not in palette:
                    raise TokenError(f"contrast: {role} missing from color.{mode}")
            if pair.get("edge") and is_clear(palette, pair["fg"]):
                cells.append("not drawn")
                continue
            value = token_ratio(palette, pair["fg"], pair["bg"])
            ok = value >= need
            cells.append(f"{value:.2f} {'ok' if ok else 'FAIL'}")
            if not ok:
                failures.append(f"{mode}: {pair['fg']} on {pair['bg']} = {value:.2f}, needs {need}")
        use = "; ".join([pair["use"], *on_text.get(key, [])])
        rows.append(f"| {pair['fg']} on {pair['bg']} | {pair['kind']} {need}:1 | {cells[0]} | {cells[1]} | {use} |")
    lines = [
        "# Contrast report",
        "",
        "Generated by `scripts/gen_tokens.py` from `design/tokens.json`. Do not edit.",
        "WCAG 2.1 ratios. Text needs 4.5:1; large text and UI parts (outlines, pins) need 3:1;",
        "shapes that carry no information (skeleton rows) need 1.25:1. Edges are checked",
        "against their fill and the colors around them (`contrastEdges`).",
        "",
        "| Pair | Needs | Light | Dark | Used for |",
        "|---|---|---|---|---|",
        *rows,
        "",
        "## Notes",
        "",
        *[f"- {note}" for note in tokens.get("contrastNotes", [])],
        "",
    ]
    return "\n".join(lines), failures


# ---------------------------------------------------------------- font metrics

def font_line_height_em(path):
    """(ascender - descender + lineGap) / unitsPerEm from hhea: the line height
    CoreText gives the face before any lineSpacing is added."""
    data = path.read_bytes()
    num_tables = struct.unpack(">H", data[4:6])[0]
    tables = {}
    for i in range(num_tables):
        tag, _, offset, _ = struct.unpack(">4sIII", data[12 + 16 * i: 28 + 16 * i])
        tables[tag.decode("latin-1")] = offset
    upm = struct.unpack(">H", data[tables["head"] + 18: tables["head"] + 20])[0]
    asc, desc, gap = struct.unpack(">hhh", data[tables["hhea"] + 4: tables["hhea"] + 10])
    return (asc - desc + gap) / upm


# ---------------------------------------------------------------- swift

HEADER = """\
// Tokens.generated.swift
// GENERATED by scripts/gen_tokens.py from design/tokens.json. Do not edit.
// Change design/tokens.json, then run: python scripts/gen_tokens.py
// How to use each token: design/DesignDoc.md.
//
// WSIEDesign builds with default MainActor isolation. Every type and helper
// here is `nonisolated`: tokens are plain values, and UIKit may call a dynamic
// color's provider off the main thread.

import SwiftUI
import UIKit
"""

HELPERS = """\
// MARK: - Color plumbing

/// A color that follows light and dark mode. Values are 0xRRGGBBAA.
nonisolated private func dynamicColor(light: UInt32, dark: UInt32) -> Color {
    Color(uiColor: UIColor { traits in
        uiColor(rgba: traits.userInterfaceStyle == .dark ? dark : light)
    })
}

nonisolated private func uiColor(rgba: UInt32) -> UIColor {
    UIColor(
        red: CGFloat((rgba >> 24) & 0xFF) / 255,
        green: CGFloat((rgba >> 16) & 0xFF) / 255,
        blue: CGFloat((rgba >> 8) & 0xFF) / 255,
        alpha: CGFloat(rgba & 0xFF) / 255
    )
}
"""


def gen_colors(tokens):
    light, dark = tokens["color"]["light"], tokens["color"]["dark"]
    if set(light) != set(dark):
        raise TokenError(f"color.light and color.dark differ: {sorted(set(light) ^ set(dark))}")
    out = ["// MARK: - Color roles", "",
           "/// Semantic colors. Features name a role, never a hue.",
           "public nonisolated enum WSIEColor {"]
    for role, lv in entries(light):
        dv = dark[role]
        lhex, dhex = rgba(lv, f"color.light.{role}"), rgba(dv, f"color.dark.{role}")
        out.append(f"    /// light `{lv}` · dark `{dv}`")
        out.append(f"    public static var {camel(role)}: Color {{ dynamicColor(light: {swift_hex(lhex)}, dark: {swift_hex(dhex)}) }}")
    out += ["",
            "    /// Every role by token name, in token order. For the component gallery.",
            "    public static var all: [(name: String, color: Color)] {",
            "        ["]
    out += [f"            (\"{role}\", {camel(role)})," for role, _ in entries(light)]
    out += ["        ]", "    }", "}"]
    return out


def gen_placemats(tokens, cuisine_ids):
    mats = entries(tokens["placemat"])
    out = ["// MARK: - Placemats", "",
           "/// The placemat behind a dish glyph, one per cuisine. Never put text on a placemat;",
           "/// print the cuisine name beside the glyph.",
           "public nonisolated enum WSIEPlacemat {",
           "    /// Every cuisine id with a placemat, in catalogue order. `neutral` is not a cuisine.",
           "    public static let cuisineIDs: [String] = ["]
    out += [f"        \"{cid}\"," for cid in cuisine_ids]
    out.append("    ]")
    out.append("")
    for cid, v in mats:
        lhex, dhex = rgba(v["light"], f"placemat.{cid}.light"), rgba(v["dark"], f"placemat.{cid}.dark")
        out.append(f"    /// light `{v['light']}` · dark `{v['dark']}`")
        out.append(f"    public static var {camel(cid)}: Color {{ dynamicColor(light: {swift_hex(lhex)}, dark: {swift_hex(dhex)}) }}")
    out += ["",
            "    /// The placemat for a catalogue cuisine id; `neutral` for an unknown id.",
            "    public static func color(forCuisine id: String) -> Color {",
            "        switch id {"]
    for cid in cuisine_ids:
        out.append(f"        case \"{cid}\": return {camel(cid)}")
    out += ["        default: return neutral", "        }", "    }", "}"]
    return out


def gen_type(tokens):
    faces = tokens["fonts"]["faces"]
    out = ["// MARK: - Type", "",
           "/// Bundled font faces. The app registers the files (UIAppFonts); this package only names them.",
           "public nonisolated enum WSIEFontFace {"]
    for name, face in faces.items():
        out.append(f"    /// {face['file']}, weight {face['weight']}, optical size {face['opticalSize']}")
        out.append(f"    public static let {camel(name)} = \"{face['postScript']}\"")
    out.append("")
    out.append("    /// Every PostScript name the type styles use.")
    out.append("    public static let all: [String] = [" + ", ".join(camel(n) for n in faces) + "]")
    out.append("}")
    out += ["",
            "/// One text style: a bundled face anchored to a Dynamic Type text style.",
            "public nonisolated struct WSIETextStyle: Sendable, Hashable {",
            "    /// PostScript name of the face.",
            "    public let face: String",
            "    /// Point size at the default (Large) Dynamic Type setting.",
            "    public let size: CGFloat",
            "    /// Designed line height in points at the default size.",
            "    public let lineHeight: CGFloat",
            "    /// Extra space between lines to reach `lineHeight` with this face, for `.lineSpacing(_:)`.",
            "    public let lineSpacing: CGFloat",
            "    /// Letter spacing in points at the default size, for `.tracking(_:)`.",
            "    public let tracking: CGFloat",
            "    /// Set the text in capitals (`.textCase(.uppercase)`).",
            "    public let isUppercase: Bool",
            "    let anchor: Anchor",
            "",
            "    enum Anchor: Sendable, Hashable {",
            "        case " + ", ".join(TEXT_STYLES),
            "    }",
            "}",
            "",
            "nonisolated extension WSIETextStyle.Anchor {",
            "    var textStyle: Font.TextStyle {",
            "        switch self {"]
    out += [f"        case .{s}: return .{s}" for s in TEXT_STYLES]
    out += ["        }", "    }", "}", "",
            "/// The type scale. Set type only with `.wsieText(_:)` (Typography.swift), which applies",
            "/// font, Bold Text, tracking, lineSpacing and textCase together (design/DesignDoc.md, Type).",
            "public nonisolated enum WSIEType {"]
    for name, st in entries(tokens["type"]):
        face = faces.get(st["face"])
        if face is None:
            raise TokenError(f"type.{name}: unknown face {st['face']}")
        if st["textStyle"] not in TEXT_STYLES:
            raise TokenError(f"type.{name}: unknown textStyle {st['textStyle']}")
        natural = font_line_height_em(FONTS / face["file"]) * st["size"]
        spacing = max(0.0, st["lineHeight"] - natural)
        tracking = st["tracking"] * st["size"]
        upper = "true" if st.get("uppercase") else "false"
        out.append(f"    /// {st['size']}/{st['lineHeight']} {face['postScript']}, relative to .{st['textStyle']}. {st['use']}.")
        out.append(
            f"    public static let {camel(name)} = WSIETextStyle(face: \"{face['postScript']}\", size: {number(st['size'])}, "
            f"lineHeight: {number(st['lineHeight'])}, lineSpacing: {number(round(spacing, 2))}, tracking: {number(round(tracking, 3))}, "
            f"isUppercase: {upper}, anchor: .{st['textStyle']})"
        )
    out.append("}")
    return out


def gen_numbers(enum_name, doc, group):
    out = [f"/// {doc}", f"public nonisolated enum {enum_name} {{"]
    for key, value in entries(group):
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            out.append(f"    public static let {camel(key)}: CGFloat = {number(value)}")
    out.append("}")
    return out


def gen_shadows(tokens):
    out = ["/// One shadow. Apply with `.wsieShadow(_:)`.",
           "public nonisolated struct WSIEShadowStyle: Sendable, Hashable {",
           "    public let color: Color",
           "    public let radius: CGFloat",
           "    public let x: CGFloat",
           "    public let y: CGFloat",
           "}",
           "",
           "/// Elevation. Geometry is shared; the color follows the mode.",
           "public nonisolated enum WSIEShadow {"]
    for name, s in entries(tokens["shadow"]):
        lhex, dhex = rgba(s["light"], f"shadow.{name}.light"), rgba(s["dark"], f"shadow.{name}.dark")
        out.append(f"    /// radius {s['radius']}, y {s['y']} · light `{s['light']}` · dark `{s['dark']}`")
        out.append(
            f"    public static var {camel(name)}: WSIEShadowStyle {{ WSIEShadowStyle(color: dynamicColor(light: {swift_hex(lhex)}, dark: {swift_hex(dhex)}), "
            f"radius: {number(s['radius'])}, x: {number(s['x'])}, y: {number(s['y'])}) }}"
        )
    out.append("}")
    return out


def gen_motion(tokens):
    motion = tokens["motion"]
    out = ["// MARK: - Motion", "",
           "/// Durations in seconds. Views animate through WSIEDesign's motion helpers, which handle",
           "/// Reduce Motion; use these directly only to sequence work against an animation.",
           "public nonisolated enum WSIEDuration {"]
    for key, value in entries(motion["duration"]):
        out.append(f"    public static let {camel(key)}: TimeInterval = {number(value)}")
    out += ["}", "",
            "/// A spring as SwiftUI's duration and bounce.",
            "public nonisolated struct WSIESpringSpec: Sendable, Hashable {",
            "    public let duration: TimeInterval",
            "    public let bounce: Double",
            "",
            "    public var animation: Animation {",
            "        Animation.spring(duration: duration, bounce: bounce)",
            "    }",
            "}",
            "",
            "public nonisolated enum WSIESpring {"]
    for key, s in entries(motion["spring"]):
        out.append(f"    /// {s['use']}.")
        out.append(f"    public static let {camel(key)} = WSIESpringSpec(duration: {number(s['duration'])}, bounce: {number(s['bounce'])})")
    out += ["",
            "    /// How far a pressed card or button sinks, in points.",
            f"    public static let pressDepth: CGFloat = {number(motion['pressDepth'])}",
            "}"]
    out += [""] + gen_measures("WSIEReveal", "The reveal timeline and shapes. Read through WSIERevealTimeline.", motion["reveal"], "motion.reveal")
    out += [""] + gen_measures("WSIEMove", "Shapes of the named transitions. Read through WSIEDesign's motion helpers.", motion["move"], "motion.move")
    return out


MEASURE_TYPES = {"s": "TimeInterval", "pt": "CGFloat", "scale": "CGFloat", "deg": "Double", "count": "Int"}


def gen_measures(enum_name, doc, group, where):
    """A group of {value, unit, use} entries as typed constants."""
    out = [f"/// {doc}", f"public nonisolated enum {enum_name} {{"]
    for key, m in entries(group):
        unit = m.get("unit")
        if unit not in MEASURE_TYPES:
            raise TokenError(f"{where}.{key}: unit {unit!r} is not one of {sorted(MEASURE_TYPES)}")
        value = m["value"]
        if unit == "count" and value != int(value):
            raise TokenError(f"{where}.{key}: a count must be a whole number")
        literal = str(int(value)) if unit == "count" else number(value)
        out.append(f"    /// {m['use']}.")
        out.append(f"    public static let {camel(key)}: {MEASURE_TYPES[unit]} = {literal}")
    out.append("}")
    return out


def gen_haptics(tokens):
    events = entries(tokens["haptics"])
    out = ["// MARK: - Haptics", "",
           "public nonisolated enum WSIEImpactStyle: Sendable, Hashable {",
           "    case " + ", ".join(IMPACT_STYLES),
           "}",
           "",
           "public nonisolated enum WSIENotificationType: Sendable, Hashable {",
           "    case " + ", ".join(NOTIFICATION_TYPES),
           "}",
           "",
           "/// What the phone plays. The haptics player (Haptics.swift) plays these through SwiftUI sensoryFeedback.",
           "public nonisolated enum WSIEHapticFeedback: Sendable, Hashable {",
           "    case selection",
           "    case impact(WSIEImpactStyle, intensity: Double)",
           "    case notification(WSIENotificationType)",
           "}",
           "",
           "/// Moments that get a haptic. Features name the event, never the feedback.",
           "public nonisolated enum WSIEHapticEvent: String, Sendable, Hashable, CaseIterable {"]
    out += [f"    case {camel(name)}" for name, _ in events]
    out += ["",
            "    public var feedback: WSIEHapticFeedback {",
            "        switch self {"]
    for name, h in events:
        kind = h["kind"]
        if kind == "selection":
            value = ".selection"
        elif kind == "impact":
            if h["style"] not in IMPACT_STYLES:
                raise TokenError(f"haptics.{name}: unknown impact style {h['style']}")
            value = f".impact(.{h['style']}, intensity: {number(h['intensity'])})"
        elif kind == "notification":
            if h["type"] not in NOTIFICATION_TYPES:
                raise TokenError(f"haptics.{name}: unknown notification type {h['type']}")
            value = f".notification(.{h['type']})"
        else:
            raise TokenError(f"haptics.{name}: unknown kind {kind}")
        out.append(f"        case .{camel(name)}: return {value}")
    out += ["        }", "    }", "}"]
    return out


def generate_swift(tokens, cuisine_ids):
    parts = [
        HEADER,
        "\n".join(gen_colors(tokens)),
        "\n".join(gen_placemats(tokens, cuisine_ids)),
        "\n".join(gen_type(tokens)),
        "// MARK: - Layout\n\n" + "\n".join(gen_numbers("WSIESpace", "4 pt spacing grid.", tokens["space"])),
        "\n".join(gen_numbers("WSIERadius", "Corner radii. Use with RoundedRectangle(cornerRadius:style: .continuous).", tokens["radius"])),
        "\n".join(gen_numbers("WSIESize", "Fixed sizes. Glyph sizes are placemat diameters at the default text size.", tokens["size"])),
        "\n".join(gen_shadows(tokens)),
        "\n".join(gen_motion(tokens)),
        "\n".join(gen_haptics(tokens)),
        HELPERS,
    ]
    return "\n\n".join(p.rstrip("\n") for p in parts) + "\n"


AUDIT_HEADER = """\
// AuditTokens.generated.swift
// GENERATED by scripts/gen_tokens.py from design/tokens.json. Do not edit.
// Change design/tokens.json, then run: python scripts/gen_tokens.py
// TourAudit builds without UIKit, so it cannot import WSIEDesign.

import Foundation
"""


def generate_audit_swift(tokens):
    out = ["/// Design tokens the screenshot tour's audit reads. Same values as WSIESize.",
           "public enum AuditTokens {"]
    for key in AUDIT_SIZES:
        out.append(f"    public static let {camel(key)}: CGFloat = {number(tokens['size'][key])}")
    out.append("}")
    return AUDIT_HEADER + "\n" + "\n".join(out) + "\n"


def generate_launch_color(tokens):
    """The launch screen's color set: the background role, light and dark."""
    def slot(scheme, **appearance):
        value = rgba(tokens["color"][scheme]["background"], f"color.{scheme}.background")
        red, green, blue, alpha = (round(byte / 255, 4) for byte in value.to_bytes(4, "big"))
        components = {"red": red, "green": green, "blue": blue, "alpha": alpha}
        return {"idiom": "universal", **appearance, "color": {"color-space": "srgb", "components": components}}

    dark = [{"appearance": "luminosity", "value": "dark"}]
    colors = [slot("light"), slot("dark", appearances=dark)]
    return json.dumps({"colors": colors, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n"


# ---------------------------------------------------------------- checks

def check_cuisines(tokens, enums_path):
    mats = [k for k, _ in entries(tokens["placemat"]) if k != "neutral"]
    if not enums_path.exists():
        print(f"note: {enums_path.relative_to(ROOT) if enums_path.is_relative_to(ROOT) else enums_path} not found; cuisine list not cross-checked")
        return mats
    catalogue = [c["id"] for c in strict_json.read(enums_path)["cuisines"]]
    if catalogue != mats:
        missing, extra = set(catalogue) - set(mats), set(mats) - set(catalogue)
        raise TokenError(
            f"placemats must list the catalogue cuisines in catalogue order: "
            f"missing {sorted(missing)}, extra {sorted(extra)}"
        )
    print(f"cuisines: {len(catalogue)} match {enums_path.name}")
    return mats


def normalized(text):
    return text.replace("\r\n", "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="fail if outputs are stale; write nothing")
    parser.add_argument("--enums", type=Path, default=ENUMS, help="catalogue enums.json to cross-check cuisines")
    args = parser.parse_args()

    try:
        tokens = strict_json.read(TOKENS)
        cuisine_ids = check_cuisines(tokens, args.enums)
        swift = generate_swift(tokens, cuisine_ids)
        audit = generate_audit_swift(tokens)
        launch = generate_launch_color(tokens)
        report, failures = contrast_report(tokens)
    except (TokenError, KeyError, ValueError) as err:
        print(f"error: {err}", file=sys.stderr)
        return 1

    status = 0
    for failure in failures:
        print(f"contrast FAIL {failure}", file=sys.stderr)
        status = 1
    if not failures:
        count = len(tokens["contrastPairs"]) + len(edge_pairs(tokens))
        print(f"contrast: all {count} pairs pass in light and dark")

    for path, text in ((SWIFT_OUT, swift), (AUDIT_OUT, audit), (LAUNCH_OUT, launch), (CONTRAST_OUT, report)):
        rel = path.relative_to(ROOT).as_posix()
        if args.check:
            current = normalized(path.read_text(encoding="utf-8")) if path.exists() else None
            if current != text:
                print(f"stale: {rel} (run python scripts/gen_tokens.py)", file=sys.stderr)
                status = 1
            else:
                print(f"up to date: {rel}")
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8", newline="\n")
            print(f"wrote {rel}")
    return status


if __name__ == "__main__":
    sys.exit(main())
