"""Tests for scripts/lint_design.py. Run: python -m unittest discover -s scripts/tests"""

import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import lint_design  # noqa: E402


def lint(source):
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "View.swift"
        path.write_text(source, encoding="utf-8")
        return lint_design.lint_file(path)


class Flags(unittest.TestCase):
    """Each line is a mistake the lint must catch."""

    CASES = [
        "Color(red: 1, green: 0.5, blue: 0)",
        "Color(.sRGB, red: 1, green: 0, blue: 0)",
        "UIColor(red: 1, green: 0, blue: 0, alpha: 1)",
        "Color(hex: 0xFF0000)",
        'Color("Brand")',
        "Color.red",
        "Text(x).foregroundStyle(.blue)",
        "Text(x).font(.system(size: 12))",
        "Text(x).font(.headline)",
        "Font.custom(name, size: size)",
        "x.padding(16)",
        "x.padding(.horizontal, 12)",
        "x.frame(width: 44, height: 44)",
        "VStack(spacing: 8) { }",
        "RoundedRectangle(cornerRadius: 12)",
        "x.offset(y: -4)",
        "x.opacity(0.5)",
        "x.scaleEffect(0.98)",
        "x.shadow(color: c, radius: 4, x: 0, y: 2)",
        "x.animation(.spring(duration: 0.3), value: v)",
        "x.animation(.easeInOut, value: v)",
        "withAnimation { flag = true }",
        "try await Task.sleep(for: .seconds(0.3))",
        "@Environment(\\.accessibilityReduceMotion) var reduceMotion",
        "x.rotationEffect(.degrees(4))",
        "Text(x).font(style.font)",
        "Text(x).font(font)",
        "Text(x).fontWeight(.bold)",
        "Text(x).bold()",
        'Text("Safe for you")',
        'Text("Free from nuts")',
        'Text("Peanut-free")',
        'Text("Allergy friendly")',
        "let v = WSIEComponentGallery(route: r)",
        "#if DEBUG\n#else\nlet v = WSIEGalleryRoute(arguments: a)\n#endif",
        "x.lineLimit(2)",
        "x.truncationMode(.middle)",
        'Text("0.3 mi · 6 min walk")',
        'Text("Done after \\(total) s")',
    ]

    def test_each_case_is_flagged(self):
        for line in self.CASES:
            with self.subTest(line=line):
                self.assertNotEqual(lint(line + "\n"), [], f"not flagged: {line}")


class Passes(unittest.TestCase):
    """Each line is correct token use and must pass."""

    CASES = [
        "x.padding(WSIESpace.s4)",
        "x.padding(.horizontal, -WSIESize.screenMargin)",
        "x.frame(minWidth: WSIESize.minTapTarget, maxWidth: .infinity)",
        "VStack(spacing: 0) { }",
        "Spacer(minLength: 0)",
        "x.opacity(isShown ? 1 : 0)",
        "x.wsieAnimation(.press, value: v)",
        "withWSIEAnimation(.drop) { flag = true }",
        "Color.clear",
        "x.foregroundStyle(WSIEColor.textPrimary)",
        'Text("Ready in 30 minutes, serves 2")',
        "// .padding(16) in a comment",
        "ForEach(1...3) { n in WSIEMapPin(number: n) }",
        "x.wsieLineLimit(2)",
        'Text("0.3\\u{00A0}mi · 6\\u{00A0}min walk")',
        'Text("Rated 5 stars by 2 most recent")',
        "x.padding(13) // design-lint: allow matches the system list inset",
        "Text(x).wsieStressed(WSIEType.footnote)",
        "x.safeAreaInset(edge: .bottom) { }",
        'Text("Typical recipe; confirm with the restaurant.")',
        "// safe in a comment is not copy",
        "#if DEBUG\nlet v = WSIEGalleryRoute(arguments: a)\n#endif",
    ]

    def test_each_case_passes(self):
        for line in self.CASES:
            with self.subTest(line=line):
                self.assertEqual(lint(line + "\n"), [], f"flagged: {line}")

    def test_allow_without_reason_is_flagged(self):
        problems = lint("x.padding(13) // design-lint: allow\n")
        self.assertTrue(any("needs a reason" in message for _, message in problems), problems)

    def test_line_numbers_point_at_the_problem(self):
        problems = lint("let a = 1\n\nx.padding(16)\n")
        self.assertEqual([line for line, _ in problems], [3])

    def test_multiline_string_is_ignored(self):
        self.assertEqual(lint('let s = """\n.padding(16) Color.red\n"""\n'), [])

    def test_diet_claim_line_is_the_claim_line(self):
        problems = lint('let s = """\nTypical recipe.\nNut-free.\n"""\n')
        self.assertEqual([line for line, _ in problems], [3])


class Exemptions(unittest.TestCase):
    def test_motion_file_may_build_curves(self):
        source = lint_design.MOTION_FILE.read_text(encoding="utf-8")
        self.assertIn("accessibilityReduceMotion", source)
        self.assertEqual(lint_design.lint_file(lint_design.MOTION_FILE), [])

    def test_typography_file_may_set_fonts(self):
        self.assertIn(".font(", lint_design.TYPOGRAPHY_FILE.read_text(encoding="utf-8"))
        self.assertEqual(lint_design.lint_file(lint_design.TYPOGRAPHY_FILE), [])

    def test_generated_files_are_skipped(self):
        names = [p.name for p in lint_design.swift_files()]
        self.assertFalse(any(n.endswith(".generated.swift") for n in names))
        self.assertIn("Motion.swift", names)


class GalleryWrap(unittest.TestCase):
    """Every line of gallery code must sit inside a #if DEBUG block."""

    def lint_gallery(self, source):
        with tempfile.TemporaryDirectory() as tmp:
            gallery = Path(tmp) / "Gallery"
            gallery.mkdir()
            path = gallery / "Page.swift"
            path.write_text(source, encoding="utf-8")
            with mock.patch.object(lint_design, "GALLERY_DIR", gallery):
                return lint_design.lint_file(path)

    def test_wrapped_file_passes(self):
        source = "#if DEBUG\nimport SwiftUI\n#if os(iOS)\nlet a = 0\n#endif\nstruct WSIEGalleryX {}\n#endif\n"
        self.assertEqual(self.lint_gallery(source), [])

    def test_unwrapped_file_is_flagged(self):
        self.assertNotEqual(self.lint_gallery("import SwiftUI\nstruct WSIEGalleryX {}\n"), [])

    def test_block_closed_early_is_flagged(self):
        source = "#if DEBUG\nimport SwiftUI\n#endif\nstruct WSIEGalleryX {}\n#if DEBUG\n#endif\n"
        self.assertEqual(self.lint_gallery(source), [(4, mock.ANY)])

    def test_else_branch_is_flagged(self):
        source = "#if DEBUG\nimport SwiftUI\n#else\nstruct WSIEGalleryX {}\n#endif\n"
        self.assertEqual(self.lint_gallery(source), [(3, mock.ANY)])

    def test_repository_gallery_is_wrapped(self):
        files = sorted(lint_design.GALLERY_DIR.glob("*.swift"))
        self.assertTrue(files)
        for path in files:
            with self.subTest(path=path.name):
                self.assertEqual(lint_design.check_debug_wrap(lint_design.blank_strings_and_comments(
                    path.read_text(encoding="utf-8"))), [])


class Repository(unittest.TestCase):
    def test_sources_are_clean(self):
        problems = {p: lint_design.lint_file(p) for p in lint_design.swift_files()}
        self.assertEqual({str(p): v for p, v in problems.items() if v}, {})

    def test_tour_covers_every_page(self):
        self.assertEqual(lint_design.check_tour(), [])

    def test_missing_tour_line_is_caught(self):
        registry = lint_design.TOUR_REGISTRY.read_text(encoding="utf-8")
        self.assertIn('.gallery("map")', registry)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "TourRegistry.swift"
            path.write_text(registry.replace('        .gallery("map"),\n', ""), encoding="utf-8")
            with mock.patch.object(lint_design, "TOUR_REGISTRY", path):
                problems = lint_design.check_tour()
        self.assertTrue(any("'map'" in p for p in problems), problems)

    def test_drifted_identifier_is_caught(self):
        registry = lint_design.TOUR_REGISTRY.read_text(encoding="utf-8")
        self.assertIn('"tour.end"', registry)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "TourRegistry.swift"
            path.write_text(registry.replace('"tour.end"', '"tour.finish"'), encoding="utf-8")
            with mock.patch.object(lint_design, "TOUR_REGISTRY", path):
                problems = lint_design.check_tour()
        self.assertTrue(any("TourID.end" in p for p in problems), problems)

    def test_drifted_pinned_bar_identifier_is_caught(self):
        registry = lint_design.TOUR_REGISTRY.read_text(encoding="utf-8")
        self.assertIn('"pinned.action.bar"', registry)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "TourRegistry.swift"
            path.write_text(registry.replace('"pinned.action.bar"', '"pinned.bar"'), encoding="utf-8")
            with mock.patch.object(lint_design, "TOUR_REGISTRY", path):
                problems = lint_design.check_tour()
        self.assertTrue(any("TourID.pinnedActionBar" in p for p in problems), problems)


class Waivers(unittest.TestCase):
    GOOD = {"identifier": "place.row.name", "configs": ["large-dark"], "reason": "r"}

    def check(self, waivers):
        return lint_design.check_waivers(waivers, identifiers={"place.row.name"})

    def test_shipped_waivers_are_well_formed(self):
        self.assertEqual(lint_design.check_waivers(), [])

    def test_good_waiver_passes(self):
        self.assertEqual(self.check([dict(self.GOOD)]), [])

    def test_missing_field_is_caught(self):
        for field in lint_design.WAIVER_FIELDS:
            waiver = dict(self.GOOD)
            del waiver[field]
            problems = self.check([waiver])
            self.assertTrue(any(field in p for p in problems), (field, problems))

    def test_empty_configs_is_caught(self):
        problems = self.check([dict(self.GOOD, configs=[])])
        self.assertTrue(any("no configs" in p for p in problems), problems)

    def test_unknown_names_are_caught(self):
        for key, value in (("identifier", "place.nowhere"), ("configs", ["huge-light"])):
            problems = self.check([dict(self.GOOD, **{key: value})])
            self.assertEqual(len(problems), 1, (key, problems))

    def test_other_audit_types_cannot_be_waived(self):
        problems = self.check([dict(self.GOOD, audit="contrast")])
        self.assertTrue(any("only textClipped" in p for p in problems), problems)

    def test_accessibility_size_cannot_be_waived(self):
        problems = self.check([dict(self.GOOD, configs=["small-ax3"])])
        self.assertTrue(any("accessibility text size" in p for p in problems), problems)

    def test_repeat_is_caught(self):
        problems = self.check([dict(self.GOOD), dict(self.GOOD, configs=["large-light", "large-dark"])])
        self.assertTrue(any("repeats" in p for p in problems), problems)

    def test_long_list_goes_to_review(self):
        waivers = [dict(self.GOOD) for _ in range(lint_design.MAX_WAIVERS + 1)]
        problems = self.check(waivers)
        self.assertTrue(any("design review" in p for p in problems), problems)


class ColorPairs(unittest.TestCase):
    """The lint fails a view that draws a color pair tokens.json does not
    declare, so gen_tokens.py's contrast math covers what ships."""

    TOKENS = {
        "color": {"light": {r: "#000000" for r in (
            "background", "surface", "textPrimary", "accentText", "pin", "onPin", "edge", "hairline")}},
        "contrastGrounds": {"page": ["background", "surface"], "decorative": [{"color": "hairline", "reason": "r"}]},
        "contrastEdges": {"edges": [{"edge": "edge", "fills": ["surface"], "around": ["background"]}]},
        "contrastPairs": [
            {"fg": "textPrimary", "bg": "background", "kind": "text"},
            {"fg": "textPrimary", "bg": "surface", "kind": "text"},
            {"fg": "accentText", "bg": "background", "kind": "text"},
        ],
    }
    PIN_CLAIM = {"fg": "onPin", "bg": "pin", "kind": "text", "views": ["Pin"]}

    def check(self, source, claim=False):
        tokens = dict(self.TOKENS, contrastPairs=self.TOKENS["contrastPairs"] + ([self.PIN_CLAIM] if claim else []))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "View.swift"
            path.write_text(source, encoding="utf-8")
            return lint_design.check_color_pairs(tokens, [path])

    def test_repository_pairs_are_declared(self):
        self.assertEqual(lint_design.check_color_pairs(), [])

    def test_press_style_shape_is_read(self):
        code = lint_design.blank_strings_and_comments(lint_design.PRESS_FILE.read_text(encoding="utf-8"))
        self.assertTrue(lint_design.press_surfaces(code))
        self.assertIsNone(lint_design.press_surfaces("struct WSIEPressBody {}\n"))

    def test_declared_text_on_the_page_passes(self):
        self.assertEqual(self.check("struct A: View { var body: some View { Text(x).wsieText(s) } }\n"), [])

    def test_text_missing_a_page_ground_is_caught(self):
        problems = self.check("struct A: View { var body: some View { Text(x).wsieText(s, color: WSIEColor.accentText) } }\n")
        self.assertTrue(any("accentText" in p and "surface" in p for p in problems), problems)

    def test_claimed_fill_passes(self):
        source = ("struct Pin: View { var body: some View {\n"
                  "Text(n).wsieText(s, color: WSIEColor.onPin).background(WSIEColor.pin, in: Circle()) } }\n")
        self.assertEqual(self.check(source, claim=True), [])

    def test_unclaimed_fill_is_caught(self):
        source = ("struct Badge: View { var body: some View {\n"
                  "Text(n).wsieText(s, color: WSIEColor.onPin).background(WSIEColor.pin, in: Circle()) } }\n")
        problems = self.check(source)
        self.assertTrue(any("Badge fills with pin" in p for p in problems), problems)

    def test_undeclared_edge_is_caught(self):
        problems = self.check("struct A: View { var body: some View { Circle().strokeBorder(WSIEColor.accentText) } }\n")
        self.assertTrue(any("as an edge" in p for p in problems), problems)

    def test_declared_and_decorative_edges_pass(self):
        source = ("struct A: View { var body: some View {\n"
                  "Circle().strokeBorder(WSIEColor.edge).overlay(Circle().stroke(WSIEColor.hairline)) } }\n")
        self.assertEqual(self.check(source), [])

    def test_stale_claim_is_caught(self):
        problems = self.check("struct Pin: View { var body: some View { Text(n).wsieText(s) } }\n", claim=True)
        self.assertTrue(any("no longer draws it" in p for p in problems), problems)

    def test_allow_comment_skips_a_line(self):
        source = "struct A: View { var body: some View { Text(x).wsieText(s, color: WSIEColor.accentText) // design-lint: allow r\n } }\n"
        self.assertEqual(self.check(source), [])


if __name__ == "__main__":
    unittest.main()
