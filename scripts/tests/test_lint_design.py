"""Tests for scripts/lint_design.py. Run: python -m unittest discover -s scripts/tests"""

import copy
import json
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import gen_tokens  # noqa: E402
import lint_design  # noqa: E402
import strict_json  # noqa: E402
import tour_plan  # noqa: E402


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
        'Text("Ask for the vegan version.")',
        'let line = "Sometimes made with " + item',
        'Text("Usually made with bacon.")',
        'Text("Ask for it without.")',
        'Text("Ask for the \\(restriction) version.")',
        'Text("ask for the gluten free version")',
        'Text("Ask for the dairy free vegan version.")',
        'Text("Allergy friendly")',
        "let v = WSIEComponentGallery(route: r)",
        "#if DEBUG\n#else\nlet v = WSIEGalleryRoute(arguments: a)\n#endif",
        "let fixture = FeatureFixtures.named(name)",
        "let surface = PlainMap(pins: pins)",
        "x.lineLimit(2)",
        "x.truncationMode(.middle)",
        'Text("Thai · $$")',
        'Text("Thai\\u{00A0}· $$")',
        'Text("restric\\u{00AD}tions")',
        'Text("restric\u00adtions")',
        "Text(WSIEWordBreaks.drawn(name))",
        "WSIEWords(name, style: WSIEType.title).textSelection(.enabled)",
        "Text(name).wsieText(WSIEType.title)",
        "Text(name).wsieText(WSIEType.display, color: ink)",
        'Text("0.3 mi · 6 min walk")',
        'Text("Done after \\(total) s")',
        "Text(x).frame(height: WSIESize.row)",
        "Text(x).frame(maxHeight: fills ? .infinity : WSIESize.row)",
        "Text(x).frame(maxHeight: fills ? WSIESize.row : nil)",
        "Text(x)\n    .padding(WSIESpace.s2)\n    .frame(maxHeight: h)",
        "VStack {\n    Text(x)\n}\n.frame(width: w, height: h)",
        "ScrollView {\n    card\n}\n.frame(maxHeight: h)",
        "HStack { Text(x).frame(height: h) }",
        # Motion: only .wsie names reach a motion modifier outside the motion files.
        ".animation(.default, value: v)",
        ".animation(Animation.default.speed(2), value: v)",
        ".animation(nil, value: v)",
        ".transaction { $0.animation = .default }",
        "withTransaction(t) { flag = true }",
        ".transition(.slide)",
        ".transition(.move(edge: .bottom))",
        ".transition(.scale)",
        ".transition(.wsieChipChange.combined(with: .slide))",
        ".contentTransition(.numericText())",
        ".symbolEffect(.bounce, value: v)",
        ".phaseAnimator([0, 1]) { content, phase in content }",
        ".keyframeAnimator(initialValue: v) { c, v in c } keyframes: { _ in }",
        # Colors: style arguments are WSIE names; no system styles or built colors.
        ".foregroundStyle(.tertiary)",
        ".foregroundStyle(.tint)",
        ".foregroundStyle(cond ? .primary : WSIEColor.textPrimary)",
        ".background(.ultraThinMaterial)",
        ".shadow(color: .black, radius: WSIEShadow.r)",
        "Color(.systemRed)",
        "Color(uiColor: .systemBlue)",
        "Color.init(red: 1, green: 0, blue: 0)",
        "Color(cgColor: CGColor(red: 1, green: 0, blue: 0, alpha: 1))",
        ".fill(LinearGradient(colors: cs, startPoint: .top, endPoint: .bottom))",
        "let c: Color = .red",
        "var c: some ShapeStyle { .secondary }",
        # Sizes and durations: numbers only as counts, never in layout or time.
        "private let gap: CGFloat = 16\nvar body: some View { x.padding(gap) }",
        "let a = 16\nlet b = a\nx.padding(b)",
        ".safeAreaPadding(16)",
        ".contentMargins(.horizontal, 16)",
        ".aspectRatio(1.5, contentMode: .fit)",
        "x.padding(WSIESpace.s4 * 2)",
        "x.frame(width: 1e2)",
        "func f(gap: CGFloat = 12) {}",
        "if items.count > 3 { }",
        "#colorLiteral(red: 1, green: 0, blue: 0, alpha: 1)",
        "let f = UIFont.systemFont(ofSize: size)",
        "let a = Animation.default",
        "let t = AnyTransition.opacity",
        "DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { }",
        "try await Task.sleep(nanoseconds: 300_000_000)",
        "private static let delay = 0.3\nfunc f() async { try? await Task.sleep(for: .seconds(Self.delay)) }",
        # Dynamic Type: text grows; a shape with text content counts as text.
        'Capsule().frame(height: WSIESize.chip).overlay(Text("Noodles"))',
        "Circle()\n    .frame(height: h)\n    .background { label }",
        ".dynamicTypeSize(...DynamicTypeSize.large)",
        ".environment(\\.dynamicTypeSize, .large)",
        ".transformEnvironment(\\.dynamicTypeSize) { $0 = .large }",
        ".minimumScaleFactor(WSIEScale.x)",
        "Text(x).containerRelativeFrame(.vertical)",
        "VStack { Text(x) }.containerRelativeFrame([.horizontal, .vertical])",
        # Scrolling: only WSIEScrollPage scrolls a screen vertically.
        "ScrollView {\n    Text(x)\n}",
        "ScrollView(.vertical) { rows }",
        "ScrollView([.horizontal, .vertical]) { grid }",
        "ScrollView(showsIndicators: false) { rows }",
        "List { Text(x) }",
        "List(items) { Text($0.name) }",
        "Form { Toggle(isOn: $on) { Text(x) } }",
        "LazyVStack { rows }",
        "LazyHStack { chips }",
        "SwiftUI.LazyVStack\n{\n    rows\n}",
        "let stack = LazyVStack<Rows>.self",
        "// design-lint: allow holds images only\nLazyVStack { images }",
    ]

    def test_each_case_is_flagged(self):
        for line in self.CASES:
            with self.subTest(line=line):
                self.assertNotEqual(lint(line + "\n"), [], f"not flagged: {line}")


class SheetHeight(unittest.TestCase):
    """Every sheet opens at full height (DesignDoc.md, section 2, Sheet)."""

    def test_no_sheet_sets_its_detents(self):
        for source in ("NearbyTypePlace(model: model)\n    .presentationDetents([.medium, .large])",
                       "content.presentationDetents([.medium])",
                       "self.presentationDetents([.medium, .large])",
                       "extension View {\n    func half() -> some View { presentationDetents([.medium]) }\n}"):
            with self.subTest(source=source):
                self.assertEqual([message for _, message in lint(source)], [lint_design.SHEET_DETENTS])


class Shadows(unittest.TestCase):
    """`.wsieShadow` goes on a filled shape alone (DesignDoc.md, section 1)."""

    PASS = [
        "x.background { Capsule().fill(WSIEColor.surface).wsieShadow(WSIEShadow.card) }",
        "UnevenRoundedRectangle(\n    topLeadingRadius: WSIERadius.sheet,\n    style: .continuous\n)\n"
        ".fill(WSIEColor.surface)\n.wsieShadow(WSIEShadow.float)\n.ignoresSafeArea(edges: .bottom)",
        "private var shape: RoundedRectangle {\n    made\n}\nvar body: some View {\n    shape\n"
        "        .fill(on ? WSIEColor.accentFill : WSIEColor.surface)\n        .wsieShadow(WSIEShadow.card)\n"
        "        .overlay { Text(name) }\n}",
        "let shape = Capsule()\nvar body: some View {\n    self.shape.fill(WSIEColor.surface).wsieShadow(WSIEShadow.card)\n}",
        "return Capsule().fill(WSIEColor.surface).wsieShadow(WSIEShadow.card)",
        "let raised = Capsule().fill(WSIEColor.surface).wsieShadow(WSIEShadow.card)",
        "private static let raised: some View = Capsule().fill(WSIEColor.surface).wsieShadow(WSIEShadow.card)",
        "Capsule()\n    .fill(WSIEColor.surface)\n    // The edge comes after.\n\n    .wsieShadow(WSIEShadow.card)",
    ]
    FAIL = [
        "ScrollView(.horizontal) { rows }\n    .background { Capsule().fill(WSIEColor.surface) }\n"
        "    .wsieShadow(WSIEShadow.float)",
        "Text(name).wsieShadow(WSIEShadow.card)",
        "return Text(name).wsieShadow(WSIEShadow.card)",
        "extension View {\n    func raised() -> some View { wsieShadow(WSIEShadow.card) }\n}",
        "badge\n    .overlay { Capsule().strokeBorder(WSIEColor.surface) }\n    .wsieShadow(WSIEShadow.card)",
        "Capsule()\n    .fill(WSIEColor.surface)\n    .overlay { Text(name) }\n    .wsieShadow(WSIEShadow.card)",
        "let shape = Capsule()\nvar body: some View {\n    shape\n        .strokeBorder(WSIEColor.control)\n"
        "        .wsieShadow(WSIEShadow.card)\n}",
        "shape\n    .fill(WSIEColor.surface)\n    .wsieShadow(WSIEShadow.card)",
        "WSIEColor.surface\n    .wsieShadow(WSIEShadow.card)",
    ]

    def test_a_filled_shape_may_cast_one(self):
        for source in self.PASS:
            with self.subTest(source=source):
                self.assertEqual(lint(source), [])

    def test_only_elevation_builds_a_shadow(self):
        call = "shadow(color: style.color, radius: style.radius, x: style.x, y: style.y)"
        for source in (f"content.{call}", f"Capsule()\n    .fill(WSIEColor.surface)\n    .{call}",
                       f"extension View {{\n    func raised() -> some View {{ {call} }}\n}}"):
            with self.subTest(source=source):
                self.assertEqual([message for _, message in lint(source)], [lint_design.RAW_SHADOW])
        self.assertEqual(lint_design.lint_file(lint_design.ELEVATION_FILE), [])

    def test_anything_else_may_not(self):
        for source in self.FAIL:
            with self.subTest(source=source):
                self.assertEqual([message for _, message in lint(source)], [lint_design.SHADOW_MESSAGE])


class Passes(unittest.TestCase):
    """Each line is correct token use and must pass."""

    CASES = [
        "x.padding(WSIESpace.s4)",
        "x.padding(.horizontal, -WSIESize.screenMargin)",
        "WSIEScrollPage { rows }",
        "WSIEScrollPage(bottomMargin: barHeight) { rows }",
        "ScrollView(.horizontal) { chips }",
        "ScrollView(.horizontal, showsIndicators: false) { chips }",
        "ScrollView { // design-lint: allow scrolls inside a card below the map\n    rows\n}",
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
        "x.wsieLineLimit(2, id: .placeMeta)",
        "Text(x).frame(minHeight: WSIESize.minTapTarget)",
        "x.frame(maxWidth: .infinity, maxHeight: .infinity)",
        "Rectangle()\n    .fill(WSIEColor.hairline)\n    .frame(height: WSIESize.hairlineWidth)",
        "HStack {\n    Circle()\n        .frame(width: s, height: s)\n    Text(x)\n}",
        "x.overlay { Image(n).frame(width: s, height: s) }",
        "x.frame(height: h) // design-lint: allow a glyph; no text",
        'Text("0.3\\u{00A0}mi")',
        "x.frame(maxHeight: fills ? .infinity : nil)",
        "WSIEWords(name, style: WSIEType.title)",
        "Text(x).wsieText(WSIEType.headline)",
        'let mark = "\\u{00A0}"',
        'Text("Rated 5 stars by 2 most recent")',
        "x.padding(13) // design-lint: allow matches the system list inset",
        "Text(x).wsieStressed(WSIEType.footnote)",
        "x.safeAreaInset(edge: .bottom) { }",
        'Text("Typical recipe; confirm with the restaurant.")',
        'Text("Ask for help")',
        'Text("Ask for a table by the window")',
        'Text("Ask for the bill, then update to the latest version.")',
        'Text("Made with love in the kitchen")',
        'Text("Ask the staff what they made with the leftovers")',
        "// safe in a comment is not copy",
        "#if DEBUG\nlet v = WSIEGalleryRoute(arguments: a)\n#endif",
        "#if DEBUG\nlet fixture = FeatureFixtures.named(name)\n#endif",
        "#if DEBUG\nlet surface = PlainMap(pins: pins)\n#endif",
        ".transition(.wsieChipChange)",
        "Text(count, format: .number).wsieContentTransition(.number)",
        "store.transition(to: .next)",
        "machine\n    .transition(to: .next)",
        "let presentationDetents = kinds",
        ".background(status == .pass ? WSIEColor.positiveFill : WSIEColor.cautionFill, in: Capsule())",
        ".overlay(alignment: .topTrailing) { check }",
        ".fill(.clear)",
        "x.foregroundStyle(color)",
        ".background(WSIEPlacemat.color(for: .thai))",
        "let columnCount = big ? 1 : 2\nlet cols = Array(repeating: g, count: columnCount)\nLazyVGrid(columns: cols) {}",
        "private static var maxTextLines: Int { 2 }\nx.wsieLineLimit(Self.maxTextLines, id: .placeMeta)",
        "ForEach(0..<3) { _ in }",
        "let maxRefines = 3",
        "pair.0 + pair.1",
        "Text(value, format: .number.precision(.fractionLength(2)))",
        "x.overlay { Capsule().strokeBorder(WSIEColor.surface, lineWidth: WSIESize.pinRingWidth) }",
        "Capsule().frame(height: WSIESize.chip).overlay { Capsule().strokeBorder(WSIEColor.edge, lineWidth: WSIESize.hairlineWidth) }",
        "@Environment(\\.dynamicTypeSize) private var dynamicTypeSize",
        "Text(x).containerRelativeFrame(.horizontal)",
        "LazyVStack { images } // design-lint: allow holds images only",
        "/// Not a `LazyVStack`: its rows fail the audit.",
        'let name = "LazyVStack"',
    ]

    def test_each_case_passes(self):
        for line in self.CASES:
            with self.subTest(line=line):
                self.assertEqual(lint(line + "\n"), [], f"flagged: {line}")

    def test_allow_without_reason_is_flagged(self):
        problems = lint("x.padding(13) // design-lint: allow\n")
        self.assertTrue(any("needs a reason" in message for _, message in problems), problems)

    def test_lazy_stack_names_the_way_out_once(self):
        self.assertEqual(lint("\nLazyVStack(spacing: WSIESpace.s4) { rows }\n"), [(2, lint_design.LAZY_STACK)])

    def test_line_numbers_point_at_the_problem(self):
        problems = lint("let a = 1\n\nx.padding(16)\n")
        self.assertEqual([line for line, _ in problems], [3])

    def test_multiline_string_is_ignored(self):
        self.assertEqual(lint('let s = """\n.padding(16) Color.red\n"""\n'), [])

    def test_constant_reaching_a_layout_call_in_another_file_is_flagged(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "View.swift"
            path.write_text("enum Gap { static let row = 12 }\n", encoding="utf-8")
            self.assertEqual(lint_design.lint_file(path), [])
            other = lint_design.blank_strings_and_comments("x.padding(Gap.row)\n")
            problems = lint_design.lint_file(path, [other])
        self.assertEqual([line for line, _ in problems], [1], problems)

    def test_constant_flagged_at_its_declaration(self):
        problems = lint("let gap = 16\n\nx.padding(gap)\n")
        self.assertEqual([line for line, _ in problems], [1])

    def test_diet_claim_line_is_the_claim_line(self):
        problems = lint('let s = """\nTypical recipe.\nNut-free.\n"""\n')
        self.assertEqual([line for line, _ in problems], [3])


class Exemptions(unittest.TestCase):
    def test_motion_file_may_build_curves(self):
        source = lint_design.MOTION_FILE.read_text(encoding="utf-8")
        self.assertIn("accessibilityReduceMotion", source)
        self.assertEqual(lint_design.lint_file(lint_design.MOTION_FILE), [])

    def test_press_and_reveal_files_may_animate(self):
        for name in ("Components/PressStyle.swift", "RevealTimeline.swift"):
            path = lint_design.DESIGN_DIR / name
            with self.subTest(file=name):
                self.assertIn(path, lint_design.MOTION_FILES)
                self.assertIn(".animation(", path.read_text(encoding="utf-8"))
                self.assertEqual(lint_design.lint_file(path), [])

    def test_animation_curves_stay_in_motion_swift(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "RevealTimeline.swift"
            path.write_text("withAnimation { flag = true }\n", encoding="utf-8")
            with mock.patch.object(lint_design, "MOTION_FILES", lint_design.MOTION_FILES | {path}):
                self.assertNotEqual(lint_design.lint_file(path), [])

    def test_announce_file_may_announce(self):
        self.assertIn("AccessibilityNotification.Announcement", lint_design.ANNOUNCE_FILE.read_text(encoding="utf-8"))
        self.assertEqual(lint_design.lint_file(lint_design.ANNOUNCE_FILE), [])

    def test_announcements_stay_in_announce_swift(self):
        for source in ("AccessibilityNotification.Announcement(text).post()\n",
                       "UIAccessibility.post(notification: .announcement, argument: text)\n",
                       "UIAccessibility.post(notification: UIAccessibility.Notification.announcement, argument: text)\n"):
            with self.subTest(source=source), tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / "Announce.swift"
                path.write_text(source, encoding="utf-8")
                messages = [message for _, message in lint_design.lint_file(path)]
                self.assertIn(lint_design.ANNOUNCEMENT_MESSAGE, messages)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "Saved.swift"
            path.write_text("UIAccessibility.post(notification: .layoutChanged, argument: nil)\nWSIEAnnounce.post(text)\n",
                            encoding="utf-8")
            self.assertEqual(lint_design.lint_file(path), [])

    def test_identifier_on_a_yelp_view_is_caught(self):
        cases = {
            "WSIEYelpLogo(business: link)\n    .accessibilityIdentifier(\"row.1\")\n": True,
            "WSIEYelpStars(rating: 4).accessibilityIdentifier(\"stars\")\n": True,
            "WSIEProviderAttribution(reviewCount: nil, link: nil, linkTitle: nil) {\n    art\n} logo: {\n    logo\n}\n"
            ".accessibilityIdentifier(\"line\")\n": True,
            "WSIEYelpAttribution(rating: 4, reviewCount: count, business: link)\n"
            "    .accessibilityIdentifier(\"line\")\n": True,
            "WSIEYelpLogo(business: link)\n    .wsieIdentifier(\"row.1\")\n": True,
            "WSIEChip(item) {}\n    .accessibilityIdentifier(\"chip\")\n": False,
            "WSIEChip(item) {}\n    .wsieIdentifier(\"chip\")\n": False,
        }
        for source, flagged in cases.items():
            with self.subTest(source=source), tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / "Row.swift"
                path.write_text(source, encoding="utf-8")
                messages = [message for _, message in lint_design.lint_file(path)]
                self.assertEqual(lint_design.YELP_ID_MESSAGE in messages, flagged, messages)

    def test_identifier_on_a_primary_button_is_caught(self):
        cases = {
            "WSIEPrimaryButton(\"Done\") {}\n    .accessibilityIdentifier(\"done\")\n": True,
            "WSIEPrimaryButton(title, action: run).wsieIdentifier(\"retry\")\n": True,
            "WSIEPrimaryButton(\"Done\", identifier: \"done\") {}\n": False,
            "WSIESecondaryButton(\"Done\") {}\n    .wsieIdentifier(\"done\")\n": False,
        }
        for source, flagged in cases.items():
            with self.subTest(source=source), tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / "Row.swift"
                path.write_text(source, encoding="utf-8")
                messages = [message for _, message in lint_design.lint_file(path)]
                self.assertEqual(lint_design.PRIMARY_ID_MESSAGE in messages, flagged, messages)
                self.assertNotIn(lint_design.YELP_ID_MESSAGE, messages)

    def test_scroll_page_file_may_scroll(self):
        self.assertIn("ScrollView {", lint_design.SCROLL_PAGE_FILE.read_text(encoding="utf-8"))
        self.assertEqual(lint_design.lint_file(lint_design.SCROLL_PAGE_FILE), [])

    def test_scroll_views_stay_in_scroll_page(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "ScrollPage.swift"
            path.write_text("ScrollView { rows }\n", encoding="utf-8")
            self.assertNotEqual(lint_design.lint_file(path), [])
            # A type that shares a container's name is not the container.
            path.write_text("private enum Form {\n    case a\n}\nstruct List {}\nextension List {}\n", encoding="utf-8")
            self.assertEqual(lint_design.lint_file(path), [])

    def test_diet_file_may_build_the_ask_lines(self):
        self.assertIn("made with", lint_design.DIET_FILE.read_text(encoding="utf-8"))
        self.assertEqual(lint_design.lint_file(lint_design.DIET_FILE), [])

    def test_ask_lines_stay_in_diet_swift(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "Diet.swift"
            path.write_text('let line = "Ask for the vegan version."\n', encoding="utf-8")
            self.assertNotEqual(lint_design.lint_file(path), [])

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


class Repository(unittest.TestCase):
    def test_sources_are_clean(self):
        problems = {p: lint_design.lint_file(p) for p in lint_design.swift_files()}
        self.assertEqual({str(p): v for p, v in problems.items() if v}, {})

    def test_tour_covers_every_page(self):
        self.assertEqual(lint_design.check_tour(), [])

    def test_missing_tour_line_is_caught(self):
        problems = self.edited_registry('        .gallery("colors"),\n', "")
        self.assertTrue(any("'colors'" in p for p in problems), problems)

    def test_drifted_identifier_is_caught(self):
        problems = self.edited_registry('"tour.end"', '"tour.finish"')
        self.assertTrue(any("TourID.end" in p for p in problems), problems)

    def edited_registry(self, old, new):
        registry = tour_plan.TOUR_REGISTRY.read_text(encoding="utf-8")
        self.assertIn(old, registry)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "TourRegistry.swift"
            path.write_text(registry.replace(old, new, 1), encoding="utf-8")
            with mock.patch.object(lint_design, "TOUR_REGISTRY", path):
                return lint_design.check_tour()

    def test_unknown_tour_page_is_caught(self):
        problems = self.edited_registry('        .gallery("colors"),\n', '        .gallery("colors"),\n        .gallery("ghost"),\n')
        self.assertTrue(any('"ghost"' in p for p in problems), problems)

    def test_duplicate_tour_page_is_caught(self):
        problems = self.edited_registry('        .gallery("colors"),\n', '        .gallery("colors"),\n        .gallery("colors"),\n')
        self.assertTrue(any("listed twice" in p for p in problems), problems)

    def test_drifted_page_id_prefix_is_caught(self):
        problems = self.edited_registry('readyIdentifier: "gallery.\\(page)"', 'readyIdentifier: "page.\\(page)"')
        self.assertTrue(any("readyIdentifier prefix" in p for p in problems), problems)

    def test_drifted_yelp_identifier_is_caught(self):
        problems = self.edited_registry('"yelp.stars"', '"yelp.rating"')
        self.assertTrue(any("WSIEYelpID" in p for p in problems), problems)

    def test_unchecked_field_state_is_caught(self):
        problems = self.edited_registry('("long", "Where', '("longer", "Where')
        self.assertTrue(any("fieldsReadTheirMessage" in p for p in problems), problems)
        problems = self.edited_registry("for (state, spoken) in fieldLabels", "for (state, spoken) in [(\"empty\", \"\")]")
        self.assertTrue(any("fieldsReadTheirMessage" in p for p in problems), problems)
        problems = self.edited_registry('fieldPrefix = "gallery.field."', 'fieldPrefix = "gallery.fields."')
        self.assertTrue(any("TourID.fieldPrefix" in p for p in problems), problems)

    def test_the_top_bar_check_names_every_button_the_gallery_shows(self):
        for old, new, expected in (
                ('"home.meals", "home.settings",', '"home.meals",', "over topBarButtons"),
                ('.gallery("buttons", check: TourChecks.topBarLabelsStayOnOneLine)', '.gallery("buttons")', "over topBarButtons"),
                ("for name in topBarButtons", 'for name in ["home.meals"]', "over topBarButtons"),
                ('topBarPrefix = "gallery.topBar."', 'topBarPrefix = "gallery.bar."', "TourID.topBarPrefix"),
                ('"gallery.textButton.oneLine"', '"gallery.textButton"', "TourID.oneLineTextButton")):
            with self.subTest(new=new):
                problems = self.edited_registry(old, new)
                self.assertTrue(any(expected in problem for problem in problems), problems)

    def test_drifted_chip_state_is_caught(self):
        problems = self.edited_registry('chipStateOn = "On"', 'chipStateOn = "Selected"')
        self.assertTrue(any("TourID.chipStateOn" in p for p in problems), problems)

    def test_drifted_word_place_and_tile_ids_are_caught(self):
        for name, value in (("wordWhole", "gallery.word.whole"), ("wordBroken", "gallery.word.broken"),
                            ("wordBrokenText", "ACKNOWLEDGEMENTS"), ("placeName", "place.row.name"),
                            ("placeMeta", "place.row.meta"),
                            ("countLine", "gallery.countLine"),
                            ("placeRowNumber", "place.row.number"), ("mapPin", "map.pin"),
                            ("alternativeTile", "alternative.tile"), ("alternativeRow", "alternative.row")):
            with self.subTest(name=name):
                problems = self.edited_registry(f'let {name} = "{value}"', f'let {name} = "other"')
                self.assertTrue(any(f"TourID.{name} " in p for p in problems), problems)

    def test_drifted_numbers_are_caught(self):
        for name, app_file in (("chipHeight", "TOKENS_FILE"), ("alternatives", "ENGINE_CONFIG_FILE"),
                               ("savedRows", "MEALS_FIXTURES_FILE"), ("placedRows", "MEALS_FIXTURES_FILE")):
            for side in ("TOUR_REGISTRY", app_file):
                with self.subTest(name=name, side=side), tempfile.TemporaryDirectory() as tmp:
                    source = getattr(lint_design, side)
                    text, changed = re.subn(rf"(\b(?:let|var) {name}(?:: \w+)? = )\d+", r"\g<1>99",
                                            source.read_text(encoding="utf-8"))
                    self.assertEqual(changed, 1)
                    path = Path(tmp) / source.name
                    path.write_text(text, encoding="utf-8")
                    with mock.patch.object(lint_design, side, path):
                        problems = lint_design.check_tour()
                    self.assertTrue(any(f"TourID.{name} " in p for p in problems), problems)

    def test_a_chip_without_its_label_layout_is_caught(self):
        self.assertEqual(lint_design.check_chip_label(), [])
        source = lint_design.CHIPS_FILE.read_text(encoding="utf-8")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "Chips.swift"
            path.write_text(source.replace("WSIEChipLabelLayout() {", "Group {"), encoding="utf-8")
            with mock.patch.object(lint_design, "CHIPS_FILE", path):
                self.assertEqual(len(lint_design.check_chip_label()), 1)

    def test_drifted_pinned_bar_identifier_is_caught(self):
        problems = self.edited_registry('"pinned.action.bar"', '"pinned.bar"')
        self.assertTrue(any("TourID.pinnedActionBar" in p for p in problems), problems)


class Main(unittest.TestCase):
    CHECKS = ("check_ui_imports", "check_foundation_geometry", "check_ui_test_key_paths", "check_tour", "check_chip_label", "check_waivers", "check_place_name", "check_baseline", "check_audit_policy", "check_live_map", "check_store_shots",
              "check_long_list", "check_color_pairs", "check_tour_time",
              "check_tour_pending", "check_tour_matrix", "check_feature_tour", "check_ui_test_ids", "check_feature_rules",
              "check_unbound_marks", "check_seams",
              "check_haptics_host", "check_text_button_rows", "check_nonisolated_identifiable", "check_saved_meal_writes", "check_dish_art")

    def test_each_check_fails_the_run(self):
        for name in self.CHECKS:
            with self.subTest(check=name), mock.patch.object(lint_design, name, return_value=["problem"]), \
                    mock.patch("sys.stdout"), mock.patch("sys.stderr"):
                self.assertEqual(lint_design.main(), 1)

    def test_clean_repository_passes(self):
        with mock.patch("sys.stdout"), mock.patch("sys.stderr"):
            self.assertEqual(lint_design.main(), 0)


class ScanList(unittest.TestCase):
    PACKAGE = """
    let package = Package(targets: [
        .target(name: "DishEngine", dependencies: ["DishCatalogue"]),
        .target(name: "WSIEDesign", dependencies: ["WSIEServices"]),
        .target(name: "WSIEFeatures", dependencies: ["WSIEDesign", "WSIEData"]),
        .target(name: "WSIEWidgets", dependencies: [
            "WSIEFeatures", // a comment "WSIEMaps"
        ]),
        .testTarget(name: "WSIEDesignTests", dependencies: ["WSIEDesign"]),
    ])
    """

    def test_targets_that_depend_on_design_are_scanned(self):
        names = [path.name for path in lint_design.scan_dirs(self.PACKAGE)]
        self.assertEqual(names, ["App", "WSIEDesign", "WSIEFeatures", "WSIEWidgets"])

    def test_repository_scan_list_holds_the_ui_targets(self):
        names = {path.name for path in lint_design.scan_dirs()}
        self.assertTrue({"App", "WSIEDesign", "WSIEFeatures"} <= names, names)
        self.assertEqual(lint_design.check_ui_imports(), [])

    def test_swiftui_outside_the_scan_list_is_caught(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "Scanned").mkdir()
            (root / "Other").mkdir()
            (root / "Scanned" / "A.swift").write_text("import SwiftUI\n", encoding="utf-8")
            (root / "Other" / "B.swift").write_text("@preconcurrency import SwiftUI\n", encoding="utf-8")
            (root / "Other" / "C.swift").write_text("import Foundation\n// import SwiftUI\n", encoding="utf-8")
            problems = lint_design.check_ui_imports([root / "Scanned"], roots=(root,))
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("B.swift", problems[0])


class FoundationGeometry(unittest.TestCase):
    def test_repository_is_clean(self):
        self.assertEqual(lint_design.check_foundation_geometry(), [])

    def test_coregraphics_initializer_without_its_import_is_caught(self):
        files = {
            "Bad.swift": "import Foundation\nlet a = 1\nlet r = CGRect (x: 1, y: 2, width: 3, height: 4)\n",
            "Init.swift": "import Foundation\nlet r = CGRect.init(x: 1, y: 2, width: 3, height: 4)\n",
            "Edge.swift": "import Foundation\nlet a = 1\nlet b = 2\nlet x = r.maxY + r . minX + r.midY\n",
            "Ui.swift": "import SwiftUI\nlet r = CGRect(x: 1, y: 2, width: 3, height: 4)\nlet x = r.maxY\n",
            "Tests.swift": "@preconcurrency import XCTest\nlet r = CGRect(x: 1, y: 2, width: 3, height: 4)\n",
            "Noted.swift": "import Foundation\n/// `CGRect(x:y:width:height:)` and r.minX\nlet s = \"CGRect(x: 1\"\n",
            "Good.swift": "import Foundation\nlet r = CGRect(origin: .zero, size: CGSize(width: 1, height: 2))\n"
                          "let w = r.size.width + r.maxim\n",
            # Fourth blind review of PR 3, L6.
            "Implicit.swift": "import Foundation\nlet r: CGRect = .init(x: 1, y: 2, width: 3, height: 4)\n"
                              "let p: CGPoint = .init(x: 1, y: 2)\nlet q = CGPoint(x: 1, y: 2)\n",
            "Methods.swift": "import Foundation\nlet a = r.insetBy(dx: 1, dy: 1).offsetBy(dx: 1, dy: 1)\n"
                             "let b = r.intersects(s) || r . isNull || r.integral == r\nlet c = r.divided(atDistance: 1, from: .minXEdge)\n",
            "Named.swift": "import Foundation\nfunc f(frame: CGRect, bar: CGRect?, keys: Set<Int>) -> Bool {\n"
                           "    var whole = CGRect(origin: .zero, size: .zero)\n"
                           "    return frame.contains(whole) || bar?.intersection(frame) == nil || whole.isEmpty\n"
                           "        || frame.width > 0 || keys.contains(1) || keys.isEmpty || frame.size.width > 0\n}\n",
            "Shared.swift": "import Foundation\nlet keys: Set<Int> = []\nlet ok = keys.contains(1) && url.standardized == url\n",
        }
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, text in files.items():
                (root / name).write_text(text, encoding="utf-8")
            problems = lint_design.check_foundation_geometry(roots=(root,))
        where = sorted(problem.split(": ")[0] for problem in problems)
        self.assertEqual(where, ["Bad.swift:3", "Edge.swift:4", "Edge.swift:4", "Edge.swift:4", "Implicit.swift:2",
                                 "Init.swift:2", "Methods.swift:2", "Methods.swift:2", "Methods.swift:3",
                                 "Methods.swift:3", "Methods.swift:3", "Methods.swift:4", "Named.swift:4",
                                 "Named.swift:4", "Named.swift:4", "Named.swift:5"], problems)

    def geometry(self, files):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, text in files.items():
                (root / name).write_text("import Foundation\n" + text, encoding="utf-8")
            problems = lint_design.check_foundation_geometry(roots=(root,))
        return sorted(problem.split(": ")[0] for problem in problems)

    def test_misses_from_the_pr_33_review_are_caught(self):
        # Blind review of PR 33, L5: none of these was flagged.
        files = {
            "Closure.swift": "let a = frames.filter { $0.width > 0 }\nlet b = frames.map { $1 . height }\n",
            "Zero.swift": "let w = CGRect.zero.width\nlet e = CGRect . null . isEmpty\n",
            "Forced.swift": "func f(r: CGRect?) -> Double {\n    r!.height\n}\n",
        }
        self.assertEqual(self.geometry(files), ["Closure.swift:2", "Closure.swift:3", "Forced.swift:3",
                                                "Zero.swift:2", "Zero.swift:3"])

    def test_false_alarms_from_the_pr_33_review_pass(self):
        # Blind review of PR 33, L5: each of these was flagged.
        files = {
            "IndexSets.swift": "let a = IndexSet().intersects(integersIn: 1..<3)\n"
                               "let b = NSIndexSet().intersects(in: NSRange())\n",
            # A CGRect parameter of one function does not make another
            # function's parameter of the same name a CGRect.
            "Scoped.swift": "func g(r: CGRect) -> Bool { r.origin.x > 0 }\n"
                            "func h(r: Set<Int>) -> Bool {\n    r.contains(1) || r.isEmpty\n}\n",
            "Locals.swift": "func g() -> Double {\n    let r = CGRect(origin: .zero, size: .zero)\n"
                            "    return r.origin.x\n}\nfunc h(r: [Int]) -> Bool { r.isEmpty }\n",
            "Closures.swift": "let a = rects.map { (r: CGRect) in r.origin.x }\nlet b = sets.map { r in r.isEmpty }\n",
            # An argument label is not a declaration.
            "Label.swift": "func k(frame: Set<Int>) -> Bool {\n"
                           "    if f(frame: CGRect(origin: .zero, size: .zero)) { return frame.isEmpty }\n"
                           "    if g(frame: CGRect.zero) { return frame.contains(1) }\n    return false\n}\n",
        }
        self.assertEqual(self.geometry(files), [])

    def test_a_declared_cgrect_is_still_caught_where_it_is_in_force(self):
        files = {
            # A property holds in the whole file, an extension included.
            "Property.swift": "struct A {\n    let frame: CGRect\n}\nextension A {\n    var w: Double { frame.width }\n}\n",
            "Param.swift": "func g(r: CGRect) -> Bool {\n    r.isEmpty\n}\n",
            "Closure.swift": "let a = rects.map { (r: CGRect) -> Bool in r.isEmpty }\n",
            "Local.swift": "func g() -> Bool {\n    let r = CGRect(origin: .zero, size: .zero)\n    return r.isEmpty\n}\n",
            "Top.swift": "let r: CGRect = .zero\nfunc g() -> Bool { r.isEmpty }\n",
            "Init.swift": "struct B {\n    init(r: CGRect) throws {\n        _ = r.width\n    }\n}\n",
            # Parentheses or `==` between the parameter list and the body.
            "Returns.swift": "func g(r: CGRect) -> (Int, Int) {\n    (Int(r.width), 0)\n}\n"
                             "func h<T>(r: CGRect, t: T) throws(E) -> Bool where T == Int {\n    r.isEmpty\n}\n",
        }
        self.assertEqual(self.geometry(files), ["Closure.swift:2", "Init.swift:4", "Local.swift:4", "Param.swift:3",
                                                "Property.swift:6", "Returns.swift:3", "Returns.swift:6",
                                                "Top.swift:3"])

    def test_a_synthesized_conformance_over_stored_geometry_is_caught(self):
        """Row.swift is the shape that failed CI run 52196109871."""
        files = {
            "Row.swift": "public struct Row: Equatable, Sendable {\n    public struct Item: Equatable, Sendable {\n"
                         "        public let label: String\n        public let frame: CGRect\n    }\n"
                         "    public let frame: CGRect\n    public let items: [Item]\n}\n",
            "Forms.swift": "struct A: Hashable { let p: CGPoint? }\nstruct B: Equatable { var all: [String: CGSize] = [:] }\n"
                           "struct C: Comparable {\n    var r = CGRect(origin: a, size: b)\n"
                           "    static func < (a: C, b: C) -> Bool { true }\n}\n"
                           "struct D: Equatable { var r: CGRect { didSet { count += 1 } } }\n",
            "Values.swift": "struct A: Equatable { var r = CGRect.zero }\nstruct B<T>: Equatable where T: Equatable {\n"
                            "    var r = CGRect(origin: CGPoint(x: f(1), y: 2), size: s)\n}\n"
                            "enum E: Equatable { case a(Int = 1, r: CGRect) }\n",
            "Case.swift": "enum E: Equatable {\n    case none\n    case shown(\n        frame: CGRect\n    )\n}\n",
            "Extension.swift": "struct F {\n    struct G {\n        let p: CGPoint\n    }\n}\nextension F.G: Equatable {}\n",
            "HalfWritten.swift": "struct H: Hashable {\n    let p: CGPoint\n"
                                 "    static func == (a: H, b: H) -> Bool { a.p.x == b.p.x }\n}\n",
        }
        self.assertEqual(self.geometry(files), ["Case.swift:2", "Extension.swift:3", "Forms.swift:2", "Forms.swift:3",
                                                "Forms.swift:4", "Forms.swift:8", "HalfWritten.swift:2",
                                                "Row.swift:2", "Row.swift:3", "Values.swift:2", "Values.swift:3",
                                                "Values.swift:6"])

    def test_a_type_that_needs_no_equality_of_its_geometry_passes(self):
        files = {
            "None.swift": "struct A: Sendable {\n    let frame: CGRect\n}\nclass B: Equatable {\n    var r: CGRect\n}\n",
            "Written.swift": "struct A: Equatable {\n    let frame: CGRect\n"
                             "    static func == (a: A, b: A) -> Bool { a.frame.origin.x == b.frame.origin.x }\n}\n"
                             "struct B {\n    let frame: CGRect\n}\nextension B: Hashable {\n"
                             "    static func == (a: B, b: B) -> Bool { true }\n    func hash(into h: inout Hasher) {}\n}\n",
            "Unstored.swift": "struct A: Equatable {\n    let x: CGFloat\n    static let start: CGPoint = p\n"
                              "    var frame: CGRect { make() }\n    init(r: CGRect) { let q: CGRect = r; x = q.origin.x }\n"
                              "    func f(r: CGRect) -> CGSize { r.size }\n    struct Inner { let r: CGRect }\n"
                              "    let wide = CGSize(width: 1, height: 2).width\n"
                              "    let far = CGPoint(x: 1, y: 2)\n        .x\n"
                              "    static private let end: CGPoint = p\n}\n"
                              "enum E: Equatable {\n    case one, two(Int)\n    func f(r: CGRect) {}\n}\n",
            "Named.swift": "struct A { struct Item { let r: CGRect } }\nstruct B { struct Item { let n: Int } }\n"
                           "extension B.Item: Equatable {}\n",
        }
        self.assertEqual(self.geometry(files), [])

    def test_comparing_geometry_values_is_caught(self):
        files = {
            "Names.swift": "func f(a: CGRect, b: CGRect?, p: CGPoint) -> Bool {\n    a == b\n        || x != p\n"
                           "        || a.size == s\n        || t == a.origin\n        || b!.size != t\n        || a == .zero\n}\n",
            "Chain.swift": "struct A { let frame: CGRect }\nlet same = x.frame == y.frame\nlet zero = v == CGPoint.zero\n"
                           "let last = v == rows[0].item.frame\n",
            "Left.swift": "let a = CGPoint.zero == v\nlet b = CGPoint(x: 1, y: 2) != v\n",
        }
        self.assertEqual(self.geometry(files), ["Chain.swift:3", "Chain.swift:4", "Chain.swift:5", "Left.swift:2",
                                                "Left.swift:3", "Names.swift:3",
                                                "Names.swift:4", "Names.swift:5", "Names.swift:6", "Names.swift:7",
                                                "Names.swift:8"])

    def test_comparing_fields_or_with_nil_passes(self):
        files = {
            "Fields.swift": "func f(a: CGRect, b: CGRect?) -> Bool {\n    a.origin.x == b!.origin.x && b == nil && nil != b\n"
                            "        && 1 == a.size.width && a.size.height != 2\n}\nfunc g(a: Int) -> Bool { a == 1 }\n",
            "Where.swift": "extension Array where Element == CGRect {}\n",
            "Nil.swift": "func f(b: CGRect?) -> Bool {\n    nil  == b || nil\n        == b\n}\n",
            "Number.swift": "let a = n == CGPoint(x: 1, y: 2).x\nlet b = n == CGRect(origin: o, size: s).size.width\n",
            "Shared.swift": "struct A { let size: CGSize }\nstruct Font { let size: Int }\nlet a = font.size == 12\n"
                            "struct B { let frame: CGRect }\nfunc f(frame: Int) -> Bool { frame == 3 }\n",
            "Value.swift": "struct A { let size: CGSize }\nfunc f() -> Bool {\n    let size = 3\n    return size == 3\n}\n",
            "Bound.swift": "struct A { let size: CGSize }\nlet a = numbers.filter { size in size == 3 }\n",
            "Case.swift": "struct A { let frame: CGRect }\nlet a = kind == Kind.frame || Kind.frame != kind\n",
        }
        self.assertEqual(self.geometry(files), [])


class UITestKeyPaths(unittest.TestCase):
    def check(self, code):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "Areas").mkdir()
            (Path(tmp) / "Areas" / "Tour.swift").write_text(code, encoding="utf-8")
            return lint_design.check_ui_test_key_paths(Path(tmp))

    def test_repository_is_clean(self):
        self.assertEqual(lint_design.check_ui_test_key_paths(), [])

    def test_a_key_path_to_an_element_property_is_caught(self):
        for code in (r"let a = tags.map(\.label)", r"let a = tags.map(\XCUIElement.identifier)",
                     r"let a = tags.sorted(using: KeyPathComparator(\.frame.minY))",
                     r"let a = rows.map(\.element.label)", r"let a = pairs.map(\.[0].label)",
                     r"let a = tags.map(\(any XCUIElementSnapshot).label)",
                     r'let a = "\(tags.map(\.label))"'):
            with self.subTest(code=code):
                problems = self.check("import XCTest\n" + code)
                self.assertEqual(len(problems), 1, problems)
                self.assertIn("Tour.swift:2: a key path to a screen element's ", problems[0])

    def test_closures_and_other_key_paths_pass(self):
        for code in ("let a = tags.map { $0.label }", r"let a = states.map(\.name)", r"let a = rows.map(\.labels)",
                     r'let a = "\(tag.label)"', r"/// tags.map(\.label)"):
            with self.subTest(code=code):
                self.assertEqual(self.check(code), [])


class PlaceName(unittest.TestCase):
    """No line limit reaches the place name."""

    ROW = "Text(name)\n    .wsieText(WSIEType.headline)\n    .accessibilityIdentifier(WSIEPlaceID.name)\n"

    def check(self, source, capped=()):
        return lint_design.check_place_name([("Places.swift", source)], capped)

    def test_an_uncapped_name_passes(self):
        self.assertEqual(self.check(self.ROW), [])
        self.assertEqual(self.check(self.ROW + "Text(meta).wsieLineLimit(2, id: .placeMeta)\n"), [])

    def test_a_limit_before_or_after_the_id_is_caught(self):
        for limit in (".wsieLineLimit(2, id: .placeMeta)", ".lineLimit(2)"):
            for source in (self.ROW + "    " + limit + "\n", self.ROW.replace("Text(name)", "Text(name)" + limit)):
                with self.subTest(source=source):
                    problems = self.check(source)
                    self.assertEqual(len(problems), 1, problems)
                    self.assertIn("a line limit on the place name", problems[0])

    def test_a_limit_id_with_its_value_is_caught(self):
        problems = self.check(self.ROW, {"place.row.name": "placeName"})
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("never cut", problems[0])

    def test_one_view_carries_the_id(self):
        for source, count in (("Text(name)\n", "0"), (self.ROW * 2, "2")):
            with self.subTest(count=count):
                problems = self.check(source)
                self.assertEqual(len(problems), 1, problems)
                self.assertIn(f"{count} views carry", problems[0])

    def test_the_shipped_row_passes(self):
        self.assertEqual(lint_design.check_place_name(), [])


class LiveMap(unittest.TestCase):
    """One state shows Apple's map, and only it may report map text."""

    POLICY = ('static let liveMap = AcceptedMapText(\n    state: "nearby-apple-map",\n    twin: "nearby-apple",\n'
              '    type: "elementDetection",\n    exemption: e)\n')
    SOURCE = 'apple("nearby-apple", on: .plain),\napple("nearby-apple-map", on: .mapKit),\n'
    STATES = {"nearby-apple", "nearby-apple-map", "nearby-yelp"}

    def check(self, policy=POLICY, source=SOURCE):
        return lint_design.check_live_map(policy, {"NearbyFixtures.swift": source}, self.STATES)

    def assert_one(self, problems, words):
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(words, problems[0])

    def test_the_named_state_passes(self):
        self.assertEqual(self.check(), [])
        self.assertEqual(lint_design.check_live_map(), [])

    def test_the_names_are_checked(self):
        for old, new, words in (('twin: "nearby-apple"', 'twin: "nearby-nowhere"', "TourRegistry.swift lacks"),
                                ('twin: "nearby-apple"', 'twin: "nearby-apple-map"', "its own twin"),
                                ('"elementDetection"', '"trait"', "only elementDetection")):
            with self.subTest(new=new):
                self.assert_one(self.check(self.POLICY.replace(old, new)), words)

    def test_a_second_entry_is_caught(self):
        self.assert_one(self.check(self.POLICY * 2), "2 AcceptedMapText entries")

    def test_another_shape_is_caught(self):
        problems = self.check(self.POLICY.replace('state: "nearby-apple-map"', "state: name"))
        self.assertTrue(any("in that order" in p for p in problems), problems)

    def test_another_fixture_on_apples_map_is_caught(self):
        for call in ('nearby("nearby-yelp", parts: { $0.map = .mapKit })',
                     'FeatureFixture("nearby-yelp") {\n    parts.map = .mapKit\n}'):
            with self.subTest(call=call):
                self.assert_one(self.check(source=self.SOURCE + call), "fixture nearby-yelp shows Apple's map")

    def test_only_the_named_states_store_twin_may_show_it_too(self):
        twin = 'apple("store-nearby-apple-map", on: .mapKit),\n'
        self.assertEqual(self.check(source=self.SOURCE + twin), [])
        self.assert_one(self.check(source=self.SOURCE + twin.replace("apple-map", "yelp")),
                        "fixture store-nearby-yelp shows Apple's map")

    def test_apples_map_as_a_default_is_caught(self):
        self.assert_one(self.check(source=self.SOURCE + "var map = MapSurface.mapKit\n"), "outside a fixture's own call")

    def test_a_map_built_past_the_surface_is_caught(self):
        for view in ("NearbyMap(pins: $0)", "Map(position: $position) { }", "Map { }", "MKMapView()"):
            with self.subTest(view=view):
                source = self.SOURCE + 'nearby("nearby-yelp", parts: { $0.map = MapSurface { ' + view + " } })\n"
                self.assert_one(self.check(source=source), "builds Apple's map itself")

    def test_a_comment_or_the_declaration_is_no_use(self):
        self.assertEqual(self.check(source=self.SOURCE + "/// `.mapKit`\nstatic let mapKit = MapSurface { }\n"), [])

    def test_an_entry_with_no_fixture_is_caught(self):
        self.assert_one(self.check(source='apple("nearby-apple", on: .plain)'), "accepts nothing")

    def test_a_fixture_with_no_entry_is_caught(self):
        self.assert_one(self.check(policy=""), "fixture nearby-apple-map shows Apple's map")


class StoreShots(unittest.TestCase):
    SETS = [{"name": "medium", "width": 1206, "height": 2622}, {"name": "large", "width": 1320, "height": 2868}]
    SHOTS = [{"state": "reveal-guided", "fixture": "reveal-guided", "caption": "One dish."},
             {"state": "meals-apple", "fixture": "store-meals-apple", "caption": "Keep it"}]
    FIXTURES = {"store-meals-apple": ["MealsFixtures.swift"]}

    def check(self, shots=SHOTS, fixtures=FIXTURES, states=("reveal-guided", "meals-apple")):
        return lint_design.check_store_shots({"sets": self.SETS, "shots": shots}, fixtures, set(states))

    def test_the_shipped_shots_pass(self):
        self.assertEqual(self.check(), [])
        self.assertEqual(lint_design.check_store_shots(), [])
        self.assertTrue(lint_design.feature_fixtures(pattern=lint_design.STORE_FIXTURE_NAME))

    def test_each_fault_is_caught(self):
        """The last case shows that `plan_problems` is asked."""
        for words, change in (("has no state 'meals-apple'", {"states": ("reveal-guided",)}),
                              ("no *Fixtures.swift names the fixture 'store-meals-apple'", {"fixtures": {}}),
                              ("shoots no 'store-nearby-apple'",
                               {"fixtures": {**self.FIXTURES, "store-nearby-apple": ["NearbyFixtures.swift"]}}),
                              ("is named 2 times", {"fixtures": {"store-meals-apple": ["A.swift", "B.swift"]}}),
                              ("is shot from 'meals-saved'",
                               {"shots": [{**self.SHOTS[0], "fixture": "meals-saved"}, self.SHOTS[1]]})):
            with self.subTest(words):
                problems = self.check(**change)
                self.assertEqual(len(problems), 1, problems)
                self.assertIn(words, problems[0])


class Waivers(unittest.TestCase):
    GOOD = {"state": "gallery-places", "type": "textClipped", "identifier": "place.row.meta",
            "configs": ["large-dark"], "reason": "r"}

    CONFIGS = {"large-light": False, "large-dark": False, "small-default": False, "small-ax3": True}

    def check(self, waivers):
        return lint_design.check_waivers(waivers, identifiers={"place.row.meta": "placeMeta"}, configs=self.CONFIGS,
                                         called={"placeMeta"}, states={"gallery-places", "gallery-map"},
                                         capped_types={"textClipped"})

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
        for key, value in (("identifier", "place.nowhere"), ("configs", ["huge-light"]), ("state", "gallery-nowhere"),
                           ("type", "contrast")):
            problems = self.check([dict(self.GOOD, **{key: value})])
            self.assertEqual(len(problems), 1, (key, problems))

    def test_uncapped_identifier_cannot_be_waived(self):
        # A view sets "gallery.title", but only capped text can fail the tour.
        problems = lint_design.check_waivers([dict(self.GOOD, identifier="gallery.title")])
        self.assertTrue(any("not a WSIELineLimitID value" in p for p in problems), problems)

    def test_identifier_without_a_caller_is_caught(self):
        # The case exists, but no view caps text with it, so the waiver
        # could never apply.
        problems = lint_design.check_waivers([dict(self.GOOD)], identifiers={"place.row.meta": "placeMeta"},
                                             configs=self.CONFIGS, called={"chip"}, states={"gallery-places"},
                                             capped_types={"textClipped"})
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("id: .placeMeta", problems[0])

    def test_line_limit_callers_are_read_from_code(self):
        code = lint_design.blank_strings_and_comments(
            'Text(name)\n    .wsieLineLimit(Self.maxTextLines, id: .placeMeta)\n'
            '// .wsieLineLimit(1, id: .chip)\n'
        )
        self.assertEqual(lint_design.line_limit_callers([code]), {"placeMeta"})

    def test_line_limit_ids_map_raw_value_to_case(self):
        typography = 'public nonisolated enum WSIELineLimitID: String, Sendable {\n    case placeMeta = "place.row.meta"\n}\n'
        self.assertEqual(lint_design.line_limit_ids(typography), {"place.row.meta": "placeMeta"})

    def test_unknown_field_is_caught(self):
        problems = self.check([dict(self.GOOD, audit="contrast")])
        self.assertTrue(any("unknown field audit" in p for p in problems), problems)

    def test_only_a_capped_type_can_be_waived(self):
        problems = self.check([dict(self.GOOD, type="contrast")])
        self.assertTrue(any("only a ratchetedUnlessCapped type" in p for p in problems), problems)
        # The shipped policy waives only textClipped.
        problems = lint_design.check_waivers([dict(self.GOOD, type="contrast")])
        self.assertTrue(any("(textClipped)" in p for p in problems), problems)

    def test_accessibility_size_cannot_be_waived(self):
        problems = self.check([dict(self.GOOD, configs=["small-ax3"])])
        self.assertTrue(any("accessibility text size" in p for p in problems), problems)

    def test_repeat_is_caught(self):
        problems = self.check([dict(self.GOOD), dict(self.GOOD, configs=["large-light", "large-dark"])])
        self.assertTrue(any("repeats" in p for p in problems), problems)
        # The same element on another state is another waiver.
        self.assertEqual(self.check([dict(self.GOOD), dict(self.GOOD, state="gallery-map")]), [])

    def test_long_list_goes_to_review(self):
        waivers = [dict(self.GOOD) for _ in range(lint_design.MAX_WAIVERS + 1)]
        problems = self.check(waivers)
        self.assertTrue(any("design review" in p for p in problems), problems)


class Baseline(unittest.TestCase):
    GOOD = {"state": "gallery-places", "type": "contrast", "element": "staticText", "identifier": "",
            "label": "finding places", "configs": ["large-light"], "reason": "why"}

    CONFIGS = {"large-light": False, "small-ax3": True}

    def check(self, entries):
        return lint_design.check_baseline(entries, states={"gallery-places"}, ratcheted={"contrast", "textClipped"},
                                          configs=self.CONFIGS)

    def test_shipped_baseline_is_well_formed(self):
        self.assertEqual(lint_design.check_baseline(), [])

    def test_good_entry_passes(self):
        self.assertEqual(self.check([dict(self.GOOD), dict(self.GOOD, label="", identifier="tour.end",
                                                           configs=["small-ax3"])]), [])

    def test_missing_field_is_caught(self):
        for field in lint_design.BASELINE_FIELDS:
            entry = dict(self.GOOD)
            del entry[field]
            problems = self.check([entry])
            self.assertTrue(any(f"no {field}" in p for p in problems), (field, problems))

    def test_unknown_field_is_caught(self):
        problems = self.check([dict(self.GOOD, key="x")])
        self.assertTrue(any("unknown field key" in p for p in problems), problems)

    def test_text_fields_must_be_text(self):
        for field in ("label", "identifier", "element", "reason"):
            problems = self.check([dict(self.GOOD, **{field: 3})])
            self.assertTrue(any("must be text" in p for p in problems), (field, problems))

    def test_reason_is_required(self):
        for reason in ("", "  "):
            problems = self.check([dict(self.GOOD, reason=reason)])
            self.assertEqual(len(problems), 1, problems)
            self.assertIn("gives no reason", problems[0])

    def test_label_must_be_normal(self):
        for label in ("Finding places", "finding  places", " finding places"):
            problems = self.check([dict(self.GOOD, label=label)])
            self.assertEqual(len(problems), 1, (label, problems))
            self.assertIn("lower case", problems[0])

    def test_unknown_names_are_caught(self):
        cases = (("state", "gallery-nowhere", "TourRegistry"), ("type", "trait", "does not ratchet"),
                 ("element", "", "no element type"),
                 ("configs", ["huge-light"], "TourMatrix.json"), ("configs", [], "no configs"),
                 ("configs", "large-light", "no configs"))
        for key, value, word in cases:
            problems = self.check([dict(self.GOOD, **{key: value})])
            self.assertEqual(len(problems), 1, (key, value, problems))
            self.assertIn(word, problems[0])

    def test_entry_an_accepted_component_covers_is_caught(self):
        component = {"name": "go button edge", "type": "contrast", "element": "button",
                     "identifier": "wsie.primary", "identifierMatch": "exactOrDotted",
                     "configs": ["large-light", "small-ax3"]}
        primary = dict(self.GOOD, element="button", identifier="wsie.primary.retry", label="try again")

        configs = dict(self.CONFIGS, **{"large-dark": False})

        def check(entry):
            return lint_design.check_baseline([entry], states={"gallery-places"}, ratcheted={"contrast", "textClipped"},
                                              configs=configs, components=[component])

        # Covered in any config the rule names, even beside one it does not.
        for changes, covered in (({"identifier": "wsie.primary"}, "large-light"), ({}, "large-light"),
                                 ({"configs": ["large-dark", "small-ax3"]}, "small-ax3"),
                                 ({"configs": ["large-light", "small-ax3"]}, "large-light, small-ax3")):
            problems = check(dict(primary, **changes))
            self.assertEqual(len(problems), 1, (changes, problems))
            self.assertIn(f"'go button edge' accepts it in {covered},", problems[0])
        # Not covered: another identifier, element or type, or only configs
        # the rule does not name.
        for changes in ({"identifier": "wsie.primaryx"}, {"identifier": ""}, {"element": "staticText"},
                        {"type": "textClipped"}, {"configs": ["large-dark"]}):
            self.assertEqual(check(dict(primary, **changes)), [], changes)
        component["identifierMatch"] = "exact"
        self.assertEqual(check(primary), [])
        self.assertEqual(len(check(dict(primary, identifier="wsie.primary"))), 1)
        # An entry with no configs is only that fault.
        self.assertEqual(len(check(dict(primary, configs=[]))), 1)

    def test_repeat_is_caught(self):
        problems = self.check([dict(self.GOOD), dict(self.GOOD, configs=["small-ax3"])])
        self.assertTrue(any("repeats" in p for p in problems), problems)
        # Another element type, identifier or label is another entry.
        for field, value in (("element", "button"), ("identifier", "place.row.meta"), ("label", "lotus thai")):
            self.assertEqual(self.check([dict(self.GOOD), dict(self.GOOD, **{field: value})]), [], field)

    def test_ratcheted_types_are_read_from_the_policy(self):
        policy = ('AuditTypePolicy(name: "contrast", rule: .ratcheted(AuditExemption(\n'
                  'AuditTypePolicy(name: "trait", rule: .failing),\n')
        self.assertEqual(lint_design.policy_types(policy), {"contrast": "ratcheted", "trait": "failing"})
        self.assertEqual({n for n, r in lint_design.policy_types().items() if r != "failing"},
                         {"contrast", "textClipped"})
        for type_name, count in (("trait", 1), ("textClipped", 0)):
            problems = lint_design.check_baseline([dict(self.GOOD, type=type_name)], states={"gallery-places"},
                                                  configs=self.CONFIGS)
            self.assertEqual(len(problems), count, (type_name, problems))

    def test_state_names_are_read_from_the_registry(self):
        registry = 'TourState(\n    name: "gallery-index",\n)\n.gallery("dish"),\n.gallery("coveredEnd", endLineIsCovered: true),\n'
        self.assertEqual(tour_plan.tour_state_names(registry), {"gallery-index", "gallery-dish", "gallery-coveredEnd"})


class LongList(unittest.TestCase):
    def test_shipped_lengths_match(self):
        self.assertEqual(lint_design.check_long_list(), [])

    def test_drift_is_caught(self):
        filters = "public static let maximumLimit = 20\n"
        self.assertEqual(lint_design.check_long_list(filters, "static let longestPlaceList = 20\n"), [])
        for samples in ("static let longestPlaceList = 5\n", ""):
            problems = lint_design.check_long_list(filters, samples)
            self.assertEqual(len(problems), 1, (samples, problems))


class AcceptedComponents(unittest.TestCase):
    """The rules of UITests/AuditComponents.json (check_accepted_components):
    each test plants one fault in a good rule, its tokens or its sources."""

    DESIGN = "Packages/WSIEKit/Sources/WSIEDesign/"
    BUTTONS = DESIGN + "Components/Buttons.swift"
    STYLE = DESIGN + "Components/Style.swift"
    FEATURE = "Packages/WSIEKit/Sources/WSIEFeatures/Home.swift"
    APPLIED = "        .accessibilityIdentifier(WSIEGoID.identifier(id))\n"
    RULE = {
        "name": "go button edge", "type": "contrast", "element": "button", "identifier": "wsie.go",
        "identifierMatch": "exactOrDotted", "component": "Components/Buttons.swift",
        "configs": ["large-light", "large-dark"],
        "pairs": [{"foreground": "ink", "background": "fill", "bar": "text", "computed": {"light": 5.10, "dark": 5.10}},
                  {"foreground": "edge", "background": "fill", "bar": "ui",
                   "computed": {"light": 4.12, "dark": "not drawn"}},
                  {"foreground": "edge", "background": "page", "bar": "ui",
                   "computed": {"light": 4.12, "dark": "not drawn"}}],
        "drawnIn": {"ink": "Components/Buttons.swift", "fill": "Components/Style.swift",
                    "edge": "Components/Style.swift", "page": "Components/Style.swift"},
        "reason": "why", "owner": "who", "removeWhen": "when",
    }
    TOKENS = {
        "color": {"_rule": "notes",
                  "light": {"ink": "#000000", "fill": "#7D7D7D", "page": "#7D7D7D", "edge": "#FFFFFF"},
                  "dark": {"ink": "#000000", "fill": "#7D7D7D", "page": "#7D7D7D", "edge": "#FFFFFF00"}},
        "contrastPairs": [{"fg": "ink", "bg": "fill", "kind": "text", "use": "label"}],
        "contrastEdges": {"edges": [{"edge": "edge", "fills": ["fill"], "around": ["page"], "use": "edge"}]},
    }
    SOURCES = {
        BUTTONS: ("/// The button carries `wsie.go` (`WSIEGoID`).\n"
                  'public nonisolated enum WSIEGoID {\n    public static let prefix = "wsie.go"\n}\n'
                  "        Button(action: action) { label(WSIEColor.ink) }\n" + APPLIED),
        STYLE: "shape.fill(WSIEColor.fill).stroke(WSIEColor.edge).background(WSIEColor.page)\n",
        FEATURE: "Text(title)\n",
    }
    APPEARANCES = {"large-light": "light", "small-default": "light", "large-dark": "dark"}

    def check(self, *rules, tokens=TOKENS, sources=SOURCES):
        return lint_design.check_accepted_components(list(rules) or [self.RULE], sources, self.APPEARANCES,
                                                     {"contrast"}, tokens)

    def one(self, word, *rules, **inputs):
        problems = self.check(*rules, **inputs)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(word, problems[0])

    def rule(self, **changes):
        return {**copy.deepcopy(self.RULE), **changes}

    def with_pair(self, number, **changes):
        rule = self.rule()
        rule["pairs"][number].update(changes)
        return rule

    def with_color(self, mode, **colors):
        tokens = copy.deepcopy(self.TOKENS)
        tokens["color"][mode].update(colors)
        return tokens

    def with_source(self, path, *swap, add=""):
        text = self.SOURCES.get(path, "")
        if swap:
            self.assertIn(swap[0], text)
            text = text.replace(*swap)
        return {**self.SOURCES, path: text + add}

    def test_shipped_rules_pass(self):
        self.assertEqual(lint_design.check_accepted_components(), [])

    def test_the_good_rule_passes(self):
        self.assertEqual(self.check(), [])

    def test_a_field_missing_unknown_empty_or_of_another_type_is_caught(self):
        for field in self.RULE:
            rule = self.rule()
            del rule[field]
            self.one(f"rule 1 has no {field}", rule)
            self.one(f"rule 1 has an empty {field}", self.rule(**{field: type(self.RULE[field])()}))
            self.one(f"rule 1 gives {field} as int", self.rule(**{field: 3}))
        self.one("rule 1 has unknown field measured", self.rule(measured=[]))
        self.one("rule 1 is not an object", "wsie.go")
        self.one("a configuration that is not text", self.rule(configs=["large-light", 3]))
        self.one("a drawnIn file that is not text", self.rule(drawnIn={"ink": 3}))

    def test_a_malformed_pair_is_caught(self):
        for field in self.RULE["pairs"][0]:
            rule = self.rule()
            del rule["pairs"][0][field]
            self.one(f"rule 1 pair 1 has no {field}", rule)
        self.one("pair 1 has unknown field light", self.with_pair(0, light=5.10))
        self.one("pair 1 is not an object", self.rule(pairs=["ink on fill"]))
        for value in ("5.10", "15.0.6", None, True, [5.10], "undrawn"):
            self.one("neither a ratio nor 'not drawn'", self.with_pair(0, computed={"light": value, "dark": 5.10}))

    def test_a_malformed_file_is_caught(self):
        for text in ('{"components": {}}', '{"components": [], "more": 1}', '{"_rule": "x"}', "[]", "{", '{"components": '
                     '[{"name": "a", "name": "b"}]}'):
            with self.subTest(text=text), self.assertRaises(ValueError):
                lint_design.accepted_components(text)
            with tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / "AuditComponents.json"
                path.write_text(text, encoding="utf-8")
                with mock.patch.object(lint_design, "AUDIT_COMPONENTS", path):
                    self.assertEqual(len(lint_design.check_accepted_components()), 1)
                    self.assertEqual(lint_design.readable_components(), [])

    def test_a_malformed_rule_is_left_out_where_rules_are_only_consulted(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "AuditComponents.json"
            path.write_text(json.dumps({"components": [{"name": "half a rule"}, self.RULE]}), encoding="utf-8")
            with mock.patch.object(lint_design, "AUDIT_COMPONENTS", path):
                self.assertEqual(lint_design.readable_components(), [self.RULE])

    def test_unknown_names_are_caught(self):
        for field, value, word in (("type", "trait", "does not ratchet"), ("element", "image", "element type 'image'"),
                                   ("element", "staticText", "once, on Text; it is set on Button"),
                                   ("identifierMatch", "prefix", "identifierMatch 'prefix'"),
                                   ("component", "Components/Gone.swift", "which WSIEDesign lacks"),
                                   ("component", "Components/Style.swift", "no enum in Components/Style.swift"),
                                   ("identifier", "wsie.stop", "no enum in Components/Buttons.swift"),
                                   ("configs", ["large-light", "huge-dark"], "'huge-dark', which TourMatrix.json"),
                                   ("configs", ["large-light", "large-dark", "large-dark"], "twice")):
            self.one(word, self.rule(**{field: value}))

    def test_two_rules_may_not_share_a_name_or_an_identifier(self):
        problems = self.check(self.rule(), self.rule())
        self.assertEqual([problem.split("the ")[1] for problem in problems],
                         ["name 'go button edge'", "identifier 'wsie.go'"])

    def test_an_unknown_token_is_caught_on_either_side(self):
        for side in ("foreground", "background"):
            rule = self.with_pair(0, **{side: "rim"})
            self.assertTrue(any("names color token rim, which tokens.json lacks" in problem
                                for problem in self.check(rule)), side)
        tokens = copy.deepcopy(self.TOKENS)
        del tokens["color"]["dark"]["ink"]
        self.one("names color token ink", tokens=tokens)

    def test_a_bar_must_be_the_one_the_tokens_declare(self):
        self.one("does not declare", self.with_pair(0, bar="ui"))
        for bar in ("largeText", "shape"):
            self.one(f"the bar '{bar}'", self.with_pair(0, bar=bar))
        tokens = copy.deepcopy(self.TOKENS)
        tokens["contrastPairs"] = []
        self.one("states ink on fill as a text pair, which tokens.json does not declare", tokens=tokens)

    def test_every_pair_speaks_for_every_appearance_covered_and_no_other(self):
        self.one("gives ink on fill for light", self.with_pair(0, computed={"light": 5.10}))
        self.one("gives edge on fill for light", self.with_pair(1, computed={"light": 4.12}))
        light = self.rule(configs=["large-light", "small-default"])
        self.assertEqual(len(self.check(light)), 3)
        for pair in light["pairs"]:
            del pair["computed"]["dark"]
        self.assertEqual(self.check(light), [])

    def test_a_rule_with_no_text_pair_drawn_is_caught(self):
        rule = self.rule(pairs=self.RULE["pairs"][1:])
        del rule["drawnIn"]["ink"]
        self.assertEqual([problem.split(" states ")[1] for problem in self.check(rule)],
                         ["no drawn text pair for dark mode, which its configs cover",
                          "no drawn text pair for light mode, which its configs cover"])

    def test_not_drawn_goes_with_a_clear_foreground_only(self):
        self.one("states 4.12 for edge on fill in dark", self.with_pair(1, computed={"light": 4.12, "dark": 4.12}))
        self.one("states not drawn for edge on fill in light",
                 self.with_pair(1, computed={"light": "not drawn", "dark": "not drawn"}))

    def test_a_true_ratio_under_its_bar_is_caught(self):
        for number, token, color, need, stated in ((0, "ink", "#141414", "4.5:1 text", 4.48),
                                                   (1, "edge", "#DBDBDB", "3.0:1 ui", 2.97)):
            tokens = self.with_color("light", **{token: color})
            rule = self.with_pair(number, computed={**self.RULE["pairs"][number]["computed"], "light": stated})
            if token == "edge":
                tokens["color"]["light"]["page"] = "#000000"
                page = gen_tokens.token_ratio(tokens["color"]["light"], "edge", "page")
                rule["pairs"][2]["computed"]["light"] = round(page, 2)
            self.one(f"tokens.json puts at {stated:.2f}:1, under the {need} bar", rule, tokens=tokens)

    def test_a_stated_ratio_off_by_a_hundredth_is_caught(self):
        for stated in (5.09, 5.11):
            self.one("tokens.json gives 5.10:1", self.with_pair(0, computed={"light": stated, "dark": 5.10}))

    def test_a_translucent_background_is_caught(self):
        self.one("background fill is translucent", self.rule(pairs=self.RULE["pairs"][:1], drawnIn={
            token: self.RULE["drawnIn"][token] for token in ("ink", "fill")}),
                 tokens=self.with_color("dark", fill="#7D7D7DFE"))

    def test_an_edge_must_be_stated_on_every_color_it_touches(self):
        rule = self.rule(pairs=self.RULE["pairs"][:2])
        del rule["drawnIn"]["page"]
        self.one("states edge but not on page", rule)

    def test_a_pair_stated_twice_is_caught(self):
        self.one("states ink on fill twice", self.rule(pairs=[*self.RULE["pairs"], self.RULE["pairs"][0]]))

    def test_other_code_that_spells_the_identifier_is_caught(self):
        for path in (self.FEATURE, self.STYLE, self.BUTTONS, "App/RootView.swift", "UITests/Areas/HomeTour.swift"):
            for literal in ('"wsie.go"', '"wsie.go.retry"', '"wsie.go.\\(id)"', '"\\(join("wsie.go"))"',
                            '"""\n    wsie.go\n    """'):
                with self.subTest(path=path, literal=literal):
                    self.one(f"but {path}:", sources=self.with_source(path, add=f"let id = {literal}\n"))

    def test_other_code_that_names_the_enum_is_caught(self):
        for path in (self.FEATURE, self.STYLE, self.BUTTONS):
            for use in ("Text(hint)\n    .accessibilityIdentifier(WSIEGoID.other)\n", "let id = WSIEGoID.prefix\n",
                        "typealias Go = WSIEGoID\n", 'let id = "\\(WSIEGoID.prefix)"\n'):
                with self.subTest(path=path, use=use):
                    self.one(f"but {path}:", sources=self.with_source(path, add=use))

    def test_a_comment_or_a_longer_word_is_not_a_use(self):
        self.assertEqual(self.check(sources=self.with_source(
            self.FEATURE, add='// "wsie.go" and WSIEGoID\n/* wsie.go */\nlet a = "wsie.gong"\nlet b = WSIEGoIDs.a\n')), [])

    def test_a_second_enum_with_the_identifier_is_caught_before_or_after(self):
        second = 'enum Dup {\n    static let prefix = "wsie.go"\n}\n'
        before = {**self.SOURCES, self.BUTTONS: second + self.SOURCES[self.BUTTONS]}
        for sources in (before, self.with_source(self.BUTTONS, add=second), self.with_source(self.STYLE, add=second)):
            self.assertTrue(any("uses it too" in problem for problem in self.check(sources=sources)))

    def test_the_component_must_set_the_identifier_once_on_its_view(self):
        on_text = "        Text(hint)\n" + self.APPLIED
        for swap, add, found in (
                ((self.APPLIED, ""), "", "nothing"), ((self.APPLIED, "        //" + self.APPLIED.strip() + "\n"), "", "nothing"),
                (("Button(action: action)", "Text(title)"), "", "Text"), ((), on_text, "Button, Text"),
                ((), "        Button(action: other) {}\n" + self.APPLIED, "Button, Button")):
            with self.subTest(found=found):
                self.one(f"once, on Button; it is set on {found}", sources=self.with_source(self.BUTTONS, *swap, add=add))
        moved = self.with_source(self.BUTTONS, "identifier(id))", "other)")
        self.assertIn("it is set on nothing", self.check(sources=moved)[0])

    def test_a_commented_out_enum_is_not_the_owner(self):
        self.one("which no enum", sources=self.with_source(
            self.BUTTONS, "public nonisolated enum", "// public nonisolated enum"))

    def test_an_exact_rule_takes_the_bare_identifier_only(self):
        exact = self.rule(identifierMatch="exact")
        self.assertIn("it is set on nothing", self.check(exact)[0])
        self.assertEqual(self.check(exact, sources=self.with_source(self.BUTTONS, "identifier(id))", "prefix)")), [])

    NOTICE = DESIGN + "Components/Notice.swift"
    CLIP_RULE = {
        "name": "notice line", "type": "textClipped", "element": "staticText", "identifier": "wsie.notice",
        "identifierMatch": "exact", "component": "Components/Notice.swift", "configs": ["large-light", "large-dark"],
        "gate": "what still fails", "probedOnXcode": "27.2", "reason": "why", "owner": "who", "removeWhen": "when",
    }
    CLIP_SOURCES = {NOTICE: ('enum WSIENoticeID {\n    static let prefix = "wsie.notice"\n}\n'
                             "        Text(line)\n            .accessibilityIdentifier(WSIENoticeID.prefix)\n")}
    CLIP_ENTRY = {"state": "home", "type": "textClipped", "element": "staticText", "identifier": "wsie.notice",
                  "label": "ask", "configs": ["small-ax3"], "reason": "why"}

    def check_clip(self, sizes=None, baseline=(), timeouts=(), sources=None, **changes):
        sizes = {"large-light": False, "large-dark": False, "small-ax3": True} if sizes is None else sizes
        return lint_design.check_accepted_components(
            [{**self.CLIP_RULE, **changes}], sources or self.CLIP_SOURCES, {**self.APPEARANCES, "small-ax3": "light"},
            {"textClipped"}, self.TOKENS, sizes, list(baseline), list(timeouts), "27.2")

    def one_clip(self, word, **inputs):
        problems = self.check_clip(**inputs)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(word, problems[0])

    def test_a_clip_rule_gives_its_gate_and_xcode_instead_of_pairs(self):
        self.assertEqual(self.check_clip(), [])
        self.one_clip("rule 1 has an empty gate", gate=" ")
        self.one_clip("rule 1 has unknown field pairs", pairs=self.RULE["pairs"])
        self.one("rule 1 has unknown field gate", self.rule(gate="what still fails"))
        self.one_clip("was probed on Xcode 27.1", probedOnXcode="27.1")

    def test_a_clip_rule_leaves_every_accessibility_size_to_judge_its_text(self):
        self.one_clip("accepts clipped text in small-ax3", configs=["large-light", "small-ax3"])
        self.one_clip("runs no accessibility text size", sizes={"large-light": False, "large-dark": False})
        self.one_clip("AuditBaseline.json accepts 'ask' on home", baseline=[self.CLIP_ENTRY])
        self.one_clip("lets the textClipped call on home not run", timeouts=[("home", "textClipped", ["small-ax3"])])
        self.one_clip("AuditBaseline.json accepts 'ask'", baseline=[{**self.CLIP_ENTRY, "element": "other"}])
        for other in ({"identifier": "wsie.notices"}, {"type": "contrast"}, {"configs": ["small-default"]},
                      {"configs": None}, {"configs": [["small-ax3"]]}):
            self.assertEqual(self.check_clip(baseline=[{**self.CLIP_ENTRY, **other}]), [], other)
        self.assertEqual(self.check_clip(timeouts=[("home", "contrast", ["small-ax3"]),
                                                   ("home", "textClipped", ["large-light"])]), [])

    def test_a_clip_rules_identifier_has_one_owner(self):
        self.one_clip(f"but {self.FEATURE}:1",
                      sources={**self.CLIP_SOURCES, self.FEATURE: "let id = WSIENoticeID.prefix\n"})

    def test_every_token_is_referred_to_in_the_file_named_for_it(self):
        for path, swap in ((self.BUTTONS, ("WSIEColor.ink", "WSIEColor.inkSoft")), (self.BUTTONS, ("WSIEColor.ink", "ink")),
                           (self.STYLE, ("WSIEColor.fill", "WSIEColor.page")),
                           (self.STYLE, ("shape.fill(WSIEColor.fill)", "shape /* WSIEColor.fill */"))):
            self.one("does not refer to WSIEColor.", sources=self.with_source(path, *swap))
        files = self.RULE["drawnIn"]
        self.one("in 'Components/Gone.swift', which WSIEDesign lacks", self.rule(drawnIn={
            **files, "ink": "Components/Gone.swift"}))
        self.one("names a drawnIn file for halo", self.rule(drawnIn={**files, "halo": files["fill"]}),
                 sources=self.with_source(self.STYLE, add="stroke(WSIEColor.halo)\n"))
        self.one("drawnIn names no file for it", self.rule(drawnIn={
            token: file for token, file in files.items() if token != "page"}))

    def test_shipped_pairs_are_the_ones_the_components_can_show(self):
        pairs = {rule["name"]: [(pair["foreground"], pair["background"], pair["bar"])
                                for pair in rule["pairs"]] for rule in lint_design.accepted_components()
                 if "pairs" in rule}
        self.assertEqual(pairs, {
            "plate button title": [("textPrimary", "background", "text")]})

    def test_a_shipped_token_that_fades_fails_its_rule(self):
        for foreground, background, mode, name in (("textPrimary", "background", "light", "plate button title"),
                                                   ("textPrimary", "background", "dark", "plate button title")):
            with self.subTest(token=foreground, mode=mode):
                tokens = strict_json.read(lint_design.TOKENS)
                tokens["color"][mode][foreground] = tokens["color"][mode][background]
                problems = lint_design.check_accepted_components(tokens=tokens)
                self.assertTrue(any(f"'{name}' covers {foreground} on {background} in {mode} mode, which tokens.json "
                                    "puts at 1.00:1" in problem for problem in problems), problems)

    def test_shipped_text_that_borrows_an_identifier_or_a_color_fails(self):
        questions = self.DESIGN + "Components/Questions.swift"
        title = "Text(title)\n                        .wsieText(WSIEType.headline, color: WSIEColor.textPrimary)"
        subtitle = ".wsieText(WSIEType.callout, color: WSIEColor.textSecondary)\n"
        cases = ((questions, title, title.replace("textPrimary", "hairline"), "does not refer to WSIEColor.textPrimary"),
                 (questions, subtitle, subtitle + "    .accessibilityIdentifier(WSIEPlateID.prefix)\n", "Text, Text"),
                 (self.DESIGN + "Components/Chips.swift", "import SwiftUI\n",
                  'import SwiftUI\nlet borrowed = "wsie.plate"\n', "uses it too"),
                 ("App/RootView.swift", "import SwiftUI\n", 'import SwiftUI\nlet borrowed = "wsie.plate"\n',
                  "uses it too"))
        for path, old, new, word in cases:
            sources = lint_design.audited_sources()
            self.assertIn(old, sources[path])
            sources[path] = sources[path].replace(old, new, 1)
            problems = lint_design.check_accepted_components(sources=sources)
            self.assertEqual(len(problems), 1, problems)
            self.assertIn(word, problems[0])


class AuditPolicy(unittest.TestCase):
    POLICY = 'probedOnXcode: "27.2"\nprobedOnXcode: "27.2"\nstatic let lineLimited: Set<String> = ["a.b", "c.d"]\n' \
             'static let primaryPrefix = "a.go"\n'
    ENV = "MACOS_RUNNER=xcode-27\nXCODE_VERSION=27.2\n"
    TYPOGRAPHY = 'enum WSIELineLimitID: String {\n    case one = "a.b"\n    case two = "c.d"\n}\n'
    BUTTONS = 'enum WSIEPrimaryID {\n    static let prefix = "a.go"\n}\n'

    TIMEOUT = 'AuditTimeout(\n    state: "gallery-places",\n    type: "contrast",\n    configs: ["large-light"],\n'
    TYPES = 'AuditTypePolicy(name: "contrast", rule: .ratcheted(\n'

    def check(self, policy=POLICY, env=ENV, typography=TYPOGRAPHY, buttons=BUTTONS):
        return lint_design.check_audit_policy(policy, env, typography, states={"gallery-places"},
                                              configs={"large-light": False}, buttons=buttons)

    def test_shipped_policy_is_well_formed(self):
        self.assertEqual(lint_design.check_audit_policy(), [])

    def test_matching_policy_passes(self):
        self.assertEqual(self.check(), [])

    def test_new_xcode_needs_a_new_probe(self):
        problems = self.check(env="XCODE_VERSION=27.3\n")
        self.assertTrue(any("rerun the probe" in p for p in problems), problems)

    def test_fallback_without_a_version_needs_a_new_probe(self):
        problems = self.check(env="MACOS_RUNNER=macos-26\nXCODE_SERIES=26\n")
        self.assertTrue(any("no XCODE_VERSION" in p for p in problems), problems)

    def test_missing_probe_is_caught(self):
        problems = self.check(policy='static let lineLimited: Set<String> = ["a.b", "c.d"]\n')
        self.assertTrue(any("no probedOnXcode" in p for p in problems), problems)

    def test_empty_line_limit_enum_is_caught(self):
        problems = self.check(policy='probedOnXcode: "27.2"\nstatic let lineLimited: Set<String> = []\n', typography="")
        self.assertTrue(any("WSIELineLimitID not found" in p for p in problems), problems)

    def test_good_timeout_passes(self):
        self.assertEqual(self.check(self.POLICY + self.TYPES + self.TIMEOUT), [])

    def test_timeout_names_are_checked(self):
        cases = (('"gallery-places"', '"gallery-nowhere"', "TourRegistry"), ('type: "contrast"', 'type: "colors"', "AuditPolicy.types"),
                 ('["large-light"]', '["huge-light"]', "TourMatrix.json"), ('["large-light"]', '[]', "no configs"))
        for old, new, word in cases:
            problems = self.check(self.POLICY + self.TYPES + self.TIMEOUT.replace(old, new))
            self.assertEqual(len(problems), 1, (new, problems))
            self.assertIn(word, problems[0])

    def test_timeout_in_another_shape_is_caught(self):
        # With its fields in another order, or configs not a literal, the
        # regex would skip the timeout and neither this lint nor the contact
        # sheet's floor would see it.
        for old, new in (('state: "gallery-places",\n    type: "contrast"',
                          'state: "gallery-places",\n    configs: [], type: "contrast"'),
                         ('configs: ["large-light"]', "configs: lightConfigs")):
            problems = self.check(self.POLICY + self.TYPES + self.TIMEOUT.replace(old, new))
            self.assertTrue(any("in that order" in p for p in problems), (new, problems))

    def test_audit_timeouts_reads_state_type_and_configs(self):
        self.assertEqual(tour_plan.audit_timeouts(self.TIMEOUT), [("gallery-places", "contrast", ["large-light"])])
        shipped = {(state, type_name) for state, type_name, _ in tour_plan.audit_timeouts()}
        self.assertEqual(shipped, {("gallery-places", "contrast"), ("gallery-longPlaces", "contrast")})

    KNOWN = ('    knownNonRuns: [\n        KnownNonRun(config: "large-light", screen: "gallery-places-02", '
             'measuredInRun: "49211831478",\n                    measured: "lowest 6.12:1"),\n    ],\n')

    def test_known_non_runs_are_read_per_timeout(self):
        self.assertEqual(tour_plan.known_non_runs(self.TIMEOUT + self.KNOWN), {
            ("large-light", "gallery-places", "contrast", "gallery-places-02"): ("49211831478", "lowest 6.12:1")})
        shipped = tour_plan.known_non_runs()
        self.assertEqual({(state, type_name) for _, state, type_name, _ in shipped},
                         {("gallery-longPlaces", "contrast")})

    def test_known_non_runs_are_checked(self):
        timeout = self.POLICY + self.TYPES + self.TIMEOUT
        self.assertEqual(self.check(timeout + self.KNOWN), [])
        cases = (('config: "large-light"', 'config: "large-dark"', "a configuration its contrast timeout"),
                 ('"gallery-places-02"', '"gallery-index-02"', "a screen of gallery-places"),
                 ('"gallery-places-02"', '"gallery-places-2"', "a screen of gallery-places"),
                 ('"49211831478"', '"latest"', "the screenshots run"),
                 ('"lowest 6.12:1"', '"fine"', "the contrast ratios"),
                 ('"lowest 6.12:1"', '"lowest 3.20:1; names 15.06:1"', "measured 3.2:1, under the 4.5:1"))
        for old, new, words in cases:
            with self.subTest(new=new):
                problems = self.check(timeout + self.KNOWN.replace(old, new))
                self.assertEqual(len(problems), 1, problems)
                self.assertIn(words, problems[0])
        # Outside a timeout, in another order, or twice: neither the lint
        # nor the floor would see it as written.
        for policy in (self.POLICY + self.TYPES + self.KNOWN + self.TIMEOUT,
                       timeout + self.KNOWN.replace('screen: "gallery-places-02", measuredInRun: "49211831478"',
                                                    'measuredInRun: "49211831478", screen: "gallery-places-02"'),
                       timeout + self.KNOWN + self.KNOWN):
            with self.subTest(policy=policy):
                self.assertTrue(any("must sit in an AuditTimeout" in p for p in self.check(policy)))

    def test_drifted_line_limited_copy_is_caught(self):
        problems = self.check(typography=self.TYPOGRAPHY.replace('"c.d"', '"e.f"'))
        self.assertTrue(any("lineLimited" in p for p in problems), problems)

    def test_drifted_primary_prefix_is_caught(self):
        for changes, word in (({"buttons": self.BUTTONS.replace("a.go", "b.go")}, "primaryPrefix 'a.go' must equal"),
                              ({"policy": self.POLICY.replace("primaryPrefix", "other")}, "primaryPrefix None must equal"),
                              ({"buttons": ""}, "WSIEPrimaryID's prefix not found")):
            with self.subTest(word=word):
                problems = self.check(**changes)
                self.assertEqual(len(problems), 1, problems)
                self.assertIn(word, problems[0])


class ColorPairs(unittest.TestCase):
    """The lint fails a view that draws a color pair tokens.json does not
    declare, so gen_tokens.py's contrast math covers what ships."""

    TOKENS = {
        "color": {"light": {r: "#000000" for r in (
            "background", "surface", "textPrimary", "textSecondary", "accentText", "pin", "onPin", "selected",
            "onSelected", "edge", "hairline")}},
        "contrastGrounds": {"page": ["background", "surface"], "decorative": [{"color": "hairline", "reason": "r"}]},
        "contrastEdges": {"edges": [{"edge": "edge", "fills": ["surface"], "around": ["background"]}]},
        "contrastPairs": [
            {"fg": "textPrimary", "bg": "background", "kind": "text"},
            {"fg": "textPrimary", "bg": "surface", "kind": "text"},
            {"fg": "accentText", "bg": "background", "kind": "text"},
            {"fg": "textSecondary", "bg": "background", "kind": "text"},
            {"fg": "textSecondary", "bg": "surface", "kind": "text"},
            {"fg": "edge", "bg": "background", "kind": "ui"},
            {"fg": "edge", "bg": "surface", "kind": "ui"},
        ],
    }
    PIN_CLAIM = {"fg": "onPin", "bg": "pin", "kind": "text", "views": ["Pin"]}

    # The review's probe: text in a child view sits on its parent's fill.
    PROBE = (
        "struct ProbeOuter: View { var body: some View {\n"
        "    HStack { Text(\"Picked\").wsieText(.body, color: WSIEColor.onSelected); ProbeInner() }\n"
        "        .padding(WSIESpace.s4).background(WSIEColor.selected) } }\n"
        "struct ProbeInner: View { var body: some View {\n"
        "    Text(\"detail\").wsieText(.body, color: WSIEColor.textSecondary) } }\n"
    )
    PROBE_CLAIM = {"fg": "onSelected", "bg": "selected", "kind": "text", "views": ["ProbeOuter"]}

    def check(self, source, claim=False, extra=(), design=True):
        pairs = self.TOKENS["contrastPairs"] + ([self.PIN_CLAIM] if claim else []) + list(extra)
        tokens = dict(self.TOKENS, contrastPairs=pairs)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "View.swift"
            path.write_text(source, encoding="utf-8")
            design_dir = Path(tmp) if design else Path(tmp) / "WSIEDesign"
            return lint_design.check_color_pairs(tokens, [path], design_dir=design_dir)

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

    def test_claim_on_a_ground_the_view_does_not_draw_is_caught(self):
        claim = {"fg": "onPin", "bg": "selected", "kind": "text", "views": ["Pin"]}
        source = ("struct Pin: View { var body: some View {\n"
                  "Text(n).wsieText(s, color: WSIEColor.onPin).background(WSIEColor.pin, in: Circle()) } }\n")
        problems = self.check(source, extra=[claim, dict(claim, fg="textPrimary", bg="pin")])
        self.assertTrue(any("claims onPin only on grounds" in p for p in problems), problems)

    def test_claim_too_weak_for_text_is_caught(self):
        claim = dict(self.PIN_CLAIM, kind="ui")
        source = ("struct Pin: View { var body: some View {\n"
                  "Text(n).wsieText(s, color: WSIEColor.onPin).background(WSIEColor.pin, in: Circle()) } }\n")
        problems = self.check(source, extra=[claim])
        self.assertTrue(any("too weak for text" in p for p in problems), problems)

    def test_symbol_takes_a_ui_pair(self):
        claim = dict(self.PIN_CLAIM, kind="ui")
        source = ("struct Pin: View { var body: some View {\n"
                  "WSIESymbol(n, style: s, color: WSIEColor.onPin).background(WSIEColor.pin, in: Circle()) } }\n")
        self.assertEqual(self.check(source, extra=[claim]), [])

    def test_words_are_text(self):
        source = "struct A: View { var body: some View { WSIEWords(x, style: s, color: WSIEColor.onPin) } }\n"
        tokens_pairs = [{"fg": "onPin", "bg": g, "kind": "ui"} for g in ("background", "surface")]
        self.assertTrue(self.check(source, extra=tokens_pairs))

    def test_text_needs_a_text_pair_on_the_page(self):
        tokens_pairs = [{"fg": "onPin", "bg": g, "kind": "ui"} for g in ("background", "surface")]
        source = "struct A: View { var body: some View { Text(x).wsieText(s, color: WSIEColor.onPin) } }\n"
        self.assertTrue(self.check(source, extra=tokens_pairs))
        symbol = "struct A: View { var body: some View { WSIESymbol(n, style: s, color: WSIEColor.onPin) } }\n"
        self.assertEqual(self.check(symbol, extra=tokens_pairs), [])

    def test_claim_by_a_view_that_draws_nothing_is_caught(self):
        problems = self.check("struct A: View { var body: some View { Text(x).wsieText(s) } }\n",
                              extra=[dict(self.PIN_CLAIM, views=["Ghost"])])
        self.assertTrue(any("Ghost, which draws no color" in p for p in problems), problems)

    def test_press_style_reshaped_is_caught(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "PressStyle.swift"
            path.write_text("struct WSIEPressBody {}\n", encoding="utf-8")
            with mock.patch.object(lint_design, "PRESS_FILE", path):
                problems = self.check("struct A: View { var body: some View { Text(x).wsieText(s) } }\n")
        self.assertTrue(any("press_surfaces" in p for p in problems), problems)

    def test_child_text_on_a_parent_fill_is_caught(self):
        problems = self.check(self.PROBE, extra=[self.PROBE_CLAIM])
        self.assertTrue(any("ProbeOuter" in p and "textSecondary" in p and "ProbeInner" in p for p in problems), problems)

    def test_child_text_passes_when_the_parent_names_its_pair(self):
        claim = {"fg": "textSecondary", "bg": "selected", "kind": "text", "views": ["ProbeOuter"]}
        self.assertEqual(self.check(self.PROBE, extra=[self.PROBE_CLAIM, claim]), [])

    def test_grandchild_text_is_caught(self):
        source = self.PROBE.replace("ProbeInner()", "ProbeMiddle()") + (
            "struct ProbeMiddle: View { var body: some View { VStack { ProbeInner() } } }\n")
        problems = self.check(source, extra=[self.PROBE_CLAIM])
        self.assertTrue(any("ProbeOuter" in p and "textSecondary" in p for p in problems), problems)

    def test_child_with_its_own_fill_checks_itself(self):
        source = (
            "struct Outer: View { var body: some View {\n"
            "    HStack { Text(x).wsieText(s, color: WSIEColor.onSelected); Pin() }.background(WSIEColor.selected) } }\n"
            "struct Pin: View { var body: some View {\n"
            "    Text(n).wsieText(s, color: WSIEColor.onPin).background(WSIEColor.pin, in: Circle()) } }\n"
        )
        outer = {"fg": "onSelected", "bg": "selected", "kind": "text", "views": ["Outer"]}
        self.assertEqual(self.check(source, claim=True, extra=[outer]), [])

    BOX = (
        "struct Box<Content: View>: View {\n"
        "    let content: Content\n"
        "    var body: some View { content.background(WSIEColor.selected) } }\n"
    )
    BOX_CLAIM = {"fg": "onSelected", "bg": "selected", "kind": "text", "views": ["Box"]}

    def test_content_passed_to_a_filled_view_is_caught(self):
        source = self.BOX + (
            "struct Screen: View { var body: some View {\n"
            "    VStack { Box { Text(x).wsieText(s, color: WSIEColor.onSelected)\n"
            "        Text(y).wsieText(s, color: WSIEColor.textSecondary) }\n"
            "    Text(z).wsieText(s, color: WSIEColor.accentText) } } }\n"
        )
        problems = self.check(source, extra=[self.BOX_CLAIM])
        self.assertTrue(any("Box" in p and "textSecondary" in p for p in problems), problems)
        self.assertFalse(any("Box" in p and "accentText" in p for p in problems), problems)

    def test_custom_view_passed_as_content_is_caught(self):
        source = self.BOX + (
            "struct Screen: View { var body: some View { Box(content: Detail()) } }\n"
            "struct Detail: View { var body: some View { Text(x).wsieText(s, color: WSIEColor.textSecondary) } }\n"
        )
        problems = self.check(source, extra=[self.BOX_CLAIM])
        self.assertTrue(any("Box" in p and "textSecondary" in p and "Detail" in p for p in problems), problems)

    def test_labeled_trailing_closure_counts_as_content(self):
        source = self.BOX + (
            "struct Screen: View { var body: some View {\n"
            "    Box { EmptyView() } label: { Text(y).wsieText(s, color: WSIEColor.textSecondary) } } }\n"
        )
        problems = self.check(source, extra=[self.BOX_CLAIM])
        self.assertTrue(any("Box" in p and "textSecondary" in p for p in problems), problems)

    def test_fill_outside_the_design_module_is_caught(self):
        source = ("struct Pin: View { var body: some View {\n"
                  "Text(n).wsieText(s, color: WSIEColor.onPin).background(WSIEColor.pin, in: Circle()) } }\n")
        problems = self.check(source, claim=True, design=False)
        self.assertTrue(any("outside WSIEDesign" in p for p in problems), problems)

    def test_allow_comment_skips_a_line(self):
        source = "struct A: View { var body: some View { Text(x).wsieText(s, color: WSIEColor.accentText) // design-lint: allow r\n } }\n"
        self.assertEqual(self.check(source), [])


class TourTime(unittest.TestCase):
    """UITests/TourWeights.json and the predicted shard split
    (check_tour_time)."""

    ORDER = ["gallery-a", "gallery-b", "gallery-c"]
    CONFIGS = {"small-ax3": True, "large-light": False}

    FAST = {"gallery-a": 30, "gallery-b": 20, "gallery-c": 10}

    @staticmethod
    def entry(seconds, run):
        """A configuration whose every state `run` measured."""
        return {"runs": {state: run for state in seconds}, "seconds": dict(seconds)}

    def check(self, seconds=None, shards=({"small-ax3": [1, 2]}, {"small-ax3": {2}}), small=None, light=None,
              **fields):
        """small-ax3 weighs `seconds` (run 1); large-light weighs FAST (run
        2). `small` and `light` override fields of either."""
        small_seconds = {"gallery-a": 100, "gallery-b": 50, "gallery-c": 40} if seconds is None else seconds
        light_seconds = (light or {}).get("seconds", self.FAST)
        weights = {"configs": {
            "small-ax3": {**self.entry(small_seconds, 1), **(small or {})},
            "large-light": {**self.entry(light_seconds, 2), **(light or {})},
        }, "estimates": {}, **fields}
        return lint_design.check_tour_time(weights, self.ORDER, set(self.ORDER), self.CONFIGS, shards)

    def test_shipped_weights_fit(self):
        self.assertEqual(lint_design.check_tour_time(), [])

    def test_well_formed_weights_pass(self):
        self.assertEqual(self.check(), [])

    def test_the_split_matches_the_shared_cases(self):
        # TourShard.split runs the same file (TourAuditTests).
        path = lint_design.ROOT / "Packages" / "WSIEKit" / "Tests" / "TourAuditTests" / "tour-shard-cases.json"
        cases = strict_json.read(path)["cases"]
        self.assertTrue(cases)
        for case in cases:
            with self.subTest(case["name"]):
                self.assertEqual(tour_plan.split_tour(case["weights"], case["count"]), case["shards"])

    def test_registry_order_is_read_from_the_states_array(self):
        registry = ("struct TourState {\n    let name: String\n}\n"
                    "enum TourRegistry {\n    static let states: [TourState] = [\n"
                    "        TourState(\n            name: \"gallery-index\",\n            launchArguments: [x],\n"
                    "        ),\n        .gallery(\"type\", check: y),\n        .gallery(\"colors\"),\n    ]\n}\n"
                    ".gallery(\"stray\")\n")
        self.assertEqual(tour_plan.tour_state_order(registry), ["gallery-index", "gallery-type", "gallery-colors"])

    def test_matrix_shards_are_read_per_row(self):
        rows = [{"config": "large-light", "text_size": ""},
                {"config": "small-ax3", "text_size": "X", "shard": "1-of-2"},
                {"config": "small-ax3", "text_size": "X", "shard": "2-of-2"}]
        self.assertEqual(tour_plan.tour_shards(rows), ({"small-ax3": [1, 2]}, {"small-ax3": {2}}))

    def test_appearances_are_read_per_configuration(self):
        # check_tour_matrix keeps one appearance, light or dark, per configuration.
        rows = [{"config": "large-dark", "appearance": "dark"},
                {"config": "small-ax3", "appearance": "light", "shard": "1-of-2"},
                {"config": "small-ax3", "appearance": "light", "shard": "2-of-2"}]
        self.assertEqual(tour_plan.tour_appearances(rows), {"large-dark": "dark", "small-ax3": "light"})
        self.assertEqual(set(tour_plan.tour_appearances().values()), {"light", "dark"})

    def test_weights_must_cover_the_registry_exactly(self):
        problems = self.check({"gallery-a": 100, "gallery-b": 50, "gallery-z": 40})
        self.assertIn("TourWeights.json small-ax3 has no weight for 'gallery-c'; add an estimate (stamped "
                      "\"estimate\") and copy the measured value from the next run's TourWeights.proposed.json",
                      problems)
        self.assertIn("TourWeights.json small-ax3 weighs 'gallery-z', which TourRegistry.swift lacks", problems)

    def test_weights_are_whole_positive_seconds(self):
        for bad in (0, 1.5, True, "40"):
            with self.subTest(bad=bad):
                self.assertEqual(self.check({"gallery-a": 100, "gallery-b": 50, "gallery-c": bad}), [
                    "TourWeights.json small-ax3: the weight of 'gallery-c' must be a whole number of seconds, "
                    "at least 1"])

    def test_each_weight_names_the_run_that_measured_it(self):
        stamped = {"gallery-a": 2, "gallery-b": "estimate", "gallery-c": 3}
        estimates = {"owner": "app shell", "removal": "the first full tour"}
        self.assertEqual(self.check(light={"runs": stamped}, estimates=estimates), [])
        for bad in (None, "7", 1.5):
            with self.subTest(bad=bad):
                self.assertEqual(self.check(light={"runs": {**stamped, "gallery-a": bad}}, estimates=estimates), [
                    "TourWeights.json large-light: the run of 'gallery-a' must be the id of the run that measured "
                    "it, or \"estimate\""])
        self.assertEqual(self.check(light={"runs": {"gallery-a": 2}}), [
            "TourWeights.json large-light: runs must stamp each weighed state with the run that measured it, "
            "or \"estimate\""])
        self.assertEqual(self.check(light={"run": 2, "runs": None}), [
            "TourWeights.json large-light: unknown field run",
            "TourWeights.json large-light: runs must stamp each weighed state with the run that measured it, "
            "or \"estimate\""])
        self.assertEqual(self.check(small={"extra": 1}), ["TourWeights.json small-ax3: unknown field extra"])
        self.assertEqual(self.check(extra=1), ["TourWeights.json: unknown field extra"])

    def test_every_configuration_the_matrix_runs_is_weighed_and_no_other(self):
        weights = {"configs": {"small-ax3": self.entry(self.FAST, 1), "medium": self.entry(self.FAST, 1)},
                   "estimates": {}}
        problems = lint_design.check_tour_time(weights, self.ORDER, set(self.ORDER), self.CONFIGS, ({}, {}))
        self.assertEqual(problems, [
            "TourWeights.json has no weights for large-light, which TourMatrix.json runs; each configuration splits "
            "by its own seconds",
            "TourWeights.json: config 'medium' is not a configuration TourMatrix.json runs"])

    def test_any_weighed_configuration_may_run_as_shards(self):
        shards = ({"small-ax3": [1, 2], "large-light": [1, 2]}, {"small-ax3": {2}, "large-light": {2}})
        self.assertEqual(self.check(shards=shards), [])

    def test_each_configuration_is_split_by_its_own_seconds(self):
        limit = tour_plan.TOUR_SHARD_LIMIT
        # small-ax3 fits in two shards; large-light runs whole and its own
        # seconds pass the rule, though small-ax3's would not.
        heavy = {"gallery-a": limit - 300, "gallery-b": limit - 480, "gallery-c": 480}
        self.assertEqual(self.check(heavy), [])
        problems = self.check(light={"seconds": {"gallery-a": limit, "gallery-b": 1, "gallery-c": 1}}, shards=(
            {"small-ax3": [1, 2]}, {"small-ax3": {2}}))
        self.assertEqual(len(problems), 1)
        self.assertRegex(problems[0], r"^TourWeights.json: large-light the whole tour is predicted")

    def test_estimates_name_an_owner_and_a_removal_while_any_is_stamped(self):
        good = {"owner": "app shell", "removal": "the first full tour"}
        estimated = {"runs": {"gallery-a": "estimate", "gallery-b": 2, "gallery-c": 2}}
        self.assertEqual(self.check(light=estimated, estimates=good), [])
        self.assertEqual(self.check(light=estimated, estimates={**good, "owner": " "}),
                         ["TourWeights.json estimates: owner must name a role"])
        self.assertEqual(self.check(light=estimated, estimates={**good, "removal": None}),
                         ["TourWeights.json estimates: removal must name what ends them"])
        self.assertEqual(self.check(light=estimated, estimates={}),
                         ["TourWeights.json estimates: owner must name a role",
                          "TourWeights.json estimates: removal must name what ends them"])
        self.assertEqual(self.check(light=estimated, estimates={**good, "states": {}}),
                         ["TourWeights.json estimates: unknown field states"])
        self.assertEqual(self.check(estimates=good),
                         ["TourWeights.json estimates: no state is stamped \"estimate\", so estimates must be {}"])

    def test_estimated_states_lists_each_configuration_s_stamps(self):
        weights = {"configs": {"a": {"runs": {"x": "estimate", "y": 1, "w": "estimate"}}, "b": {"runs": {"x": 1}}}}
        self.assertEqual(tour_plan.estimated_states(weights), {"a": ["w", "x"]})

    def test_shard_rows_are_one_to_n(self):
        for shards in (({"small-ax3": [1, 3]}, {"small-ax3": {3}}), ({"small-ax3": [1, 2]}, {"small-ax3": {2, 3}}),
                       ({"small-ax3": [1, 1, 2]}, {"small-ax3": {2}})):
            with self.subTest(shards=shards):
                self.assertEqual(self.check(shards=shards), [
                    "TourMatrix.json: the small-ax3 rows must be shards 1-of-n to n-of-n of one n"])

    def test_the_heaviest_shard_must_fit_the_rule(self):
        limit = tour_plan.TOUR_SHARD_LIMIT
        # Two shards: a alone, b and c together.
        self.assertEqual(self.check({"gallery-a": limit - 300, "gallery-b": limit - 480, "gallery-c": 480}), [])
        problems = self.check({"gallery-a": limit - 300, "gallery-b": limit - 480, "gallery-c": 481})
        self.assertEqual(len(problems), 1)
        self.assertRegex(problems[0], r"^TourWeights.json: small-ax3 2-of-2 is predicted at \d+ s, over the "
                                      r"\d+ s limit: the 30-minute rule .* margin .*; add a shard row")

    def test_the_shard_limit_leaves_the_margin_free(self):
        room = tour_plan.TOUR_STEP_BUDGET - tour_plan.TOUR_OVERHEAD
        self.assertGreater(tour_plan.TOUR_MARGIN_PERCENT, 0)
        self.assertGreaterEqual((room - tour_plan.TOUR_SHARD_LIMIT) * 100, room * tour_plan.TOUR_MARGIN_PERCENT)

    def test_a_state_too_long_for_any_shard_is_named(self):
        limit = tour_plan.TOUR_SHARD_LIMIT
        problems = self.check({"gallery-a": limit + 1, "gallery-b": 50, "gallery-c": 40})
        self.assertEqual(len(problems), 1)
        self.assertRegex(problems[0], r"^TourWeights.json: small-ax3 gallery-a alone is predicted .* no shard count "
                                      r"fixes that, so split the state$")

    def test_a_configuration_that_runs_whole_is_held_to_the_rule_whole(self):
        limit = tour_plan.TOUR_SHARD_LIMIT
        self.assertEqual(self.check({"gallery-a": limit - 90, "gallery-b": 50, "gallery-c": 40}, shards=({}, {})), [])
        self.assertRegex(self.check({"gallery-a": limit - 89, "gallery-b": 50, "gallery-c": 40}, shards=({}, {}))[0],
                         r"small-ax3 the whole tour is predicted")

    def test_an_unreadable_registry_is_reported(self):
        problems = lint_design.check_tour_time({"configs": {}, "estimates": {}}, [],
                                               {"gallery-a"}, self.CONFIGS, ({}, {}))
        self.assertIn("TourRegistry.swift: the states array does not read as one line per state, so the shard split "
                      "cannot be predicted; keep one `name:`, `.gallery(` or `.fixture(` line per state", problems)



class TourMatrix(unittest.TestCase):
    """UITests/TourMatrix.json, the full tour's jobs (check_tour_matrix)."""

    LIGHT = {"device": "large", "config": "large-light", "appearance": "light", "text_size": ""}
    AX3 = {"device": "small", "config": "small-ax3", "appearance": "light",
           "text_size": "UICTContentSizeCategoryAccessibilityXL"}

    def check(self, *rows):
        return tour_plan.check_tour_matrix({"include": list(rows)})

    def test_shipped_matrix_is_well_formed(self):
        shipped = strict_json.read(tour_plan.TOUR_MATRIX)
        self.assertEqual(tour_plan.check_tour_matrix(shipped), [])
        # Only a matrix object passes; nothing stands in for the file.
        for bad in (None, [], "rows"):
            self.assertEqual(tour_plan.check_tour_matrix(bad, where="PLAN"),
                             ['PLAN: must be {"include": [rows]} with at least one row'])
        self.assertEqual(tour_plan.tour_configs(),
                         {"large-light": False, "large-dark": False, "small-default": False, "small-ax3": True})

    def test_whole_and_sharded_rows_pass(self):
        self.assertEqual(self.check(self.LIGHT, {**self.AX3, "shard": "1-of-2"}, {**self.AX3, "shard": "2-of-2"}), [])

    def test_the_file_is_one_list_of_rows(self):
        for matrix in ([], {"include": []}, {"include": [self.LIGHT], "exclude": []}, {"rows": [self.LIGHT]}):
            with self.subTest(matrix=matrix):
                self.assertEqual(tour_plan.check_tour_matrix(matrix),
                                 ['TourMatrix.json: must be {"include": [rows]} with at least one row'])

    def test_rows_name_each_field_once_and_no_other(self):
        no_device = {key: value for key, value in self.LIGHT.items() if key != "device"}
        self.assertEqual(self.check(no_device), ["TourMatrix.json: row 1 needs device (a string)"])
        self.assertEqual(self.check({**self.LIGHT, "os": "26"}), ["TourMatrix.json: row 1 has unknown field os"])
        self.assertEqual(self.check({**self.LIGHT, "device": "tablet"}),
                         ["TourMatrix.json: row 1 device must be one of large, small"])
        self.assertEqual(self.check({**self.LIGHT, "appearance": "dim"}),
                         ["TourMatrix.json: row 1 appearance must be one of light, dark"])
        self.assertEqual(self.check({**self.LIGHT, "config": "Large Light"}),
                         ["TourMatrix.json: row 1 config 'Large Light' must be lower-case words and hyphens"])
        self.assertEqual(self.check({**self.AX3, "shard": "2"}), ["TourMatrix.json: row 1 shard must read k-of-n"])

    def test_the_rows_of_one_configuration_agree(self):
        self.assertEqual(self.check({**self.AX3, "shard": "1-of-2"}, {**self.AX3, "device": "large", "shard": "2-of-2"}),
                         ["TourMatrix.json: the rows of small-ax3 differ in more than their shard"])
        self.assertEqual(self.check(self.AX3, {**self.AX3, "shard": "1-of-1"}),
                         ["TourMatrix.json: small-ax3 runs both whole and as shards"])

    def test_a_malformed_matrix_stops_the_lint(self):
        with mock.patch.object(lint_design, "check_tour_matrix", return_value=["bad"]), \
                mock.patch.object(lint_design, "tour_configs", side_effect=AssertionError("read the matrix")), \
                mock.patch("sys.stdout"), mock.patch("sys.stderr"):
            self.assertEqual(lint_design.main(), 1)


class FeatureTour(unittest.TestCase):
    """Feature fixtures against the tour's .fixture lines and the areas'
    copied ids (check_feature_tour)."""

    REGISTRY = 'static let end = "tour.end"\n.fixture("decide-home", ready: TourID.Decide.home),\n'

    def tree(self, tmp, decide_ids='static let home = "decide.home"', tour_ids=None, end="tour.end"):
        """A WSIEFeatures and a UITests/Areas folder with one id per area."""
        features, areas = Path(tmp) / "features", Path(tmp) / "areas"
        for folder, area in tour_plan.AREA_FOLDERS.items():
            ids = decide_ids if area == "decide" else f'static let one = "{area}.one"'
            (features / folder).mkdir(parents=True, exist_ok=True)
            (features / folder / f"{folder}IDs.swift").write_text(f"enum {folder}ID {{\n    {ids}\n}}\n",
                                                                  encoding="utf-8")
            copied = tour_ids if area == "decide" and tour_ids is not None else ids
            areas.mkdir(exist_ok=True)
            (areas / f"{folder}Tour.swift").write_text(
                f"extension TourID {{\n    enum {folder} {{\n        {copied}\n    }}\n}}\n", encoding="utf-8")
        with (features / "Shell" / "ShellIDs.swift").open("a", encoding="utf-8") as ids:
            ids.write(f'enum FeatureTourID {{\n    static let end = "{end}"\n}}\n')
        return features, areas

    def check(self, registry=None, fixtures=None, pending=(), **tree):
        with tempfile.TemporaryDirectory() as tmp:
            features, areas = self.tree(tmp, **tree)
            return lint_design.check_feature_tour(
                self.REGISTRY if registry is None else registry,
                {"decide-home": ["DecideFixtures.swift"]} if fixtures is None else fixtures,
                set(pending), features, areas)

    def test_shipped_tree_is_clean(self):
        self.assertEqual(lint_design.check_feature_tour(), [])

    def test_a_matching_tree_passes(self):
        self.assertEqual(self.check(), [])

    def test_fixture_names_are_read_from_fixture_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "A").mkdir()
            (Path(tmp) / "A" / "AFixtures.swift").write_text(
                'decide("decide-home", wanted: "home")\nlet id = "00000000-0000"\nText("decide-x")\n'
                '.accessibilityIdentifier("meals-row")\ncatalogue.dish("decide-y")\nlookup("pho-ga")\n',
                encoding="utf-8")
            self.assertEqual(lint_design.feature_fixtures(Path(tmp)), {"decide-home": ["AFixtures.swift"]})

    def test_a_commented_fixture_line_is_neither_counted_nor_read(self):
        registry = self.REGISTRY + '// .fixture("decide-gone", ready: TourID.Decide.home),\n'
        self.assertEqual(self.check(registry=registry), [])

    def test_every_fixture_has_one_line_and_one_name(self):
        fixtures = {"decide-home": ["DecideFixtures.swift"], "decide-other": ["A.swift", "B.swift"]}
        self.assertEqual(self.check(fixtures=fixtures), [
            "A.swift, B.swift: fixture decide-other is named 2 times",
            "TourRegistry.swift: fixture 'decide-other' has no .fixture(\"decide-other\", ...) line",
        ])
        self.assertEqual(self.check(registry=self.REGISTRY * 2),
                         ['TourRegistry.swift: .fixture("decide-home") is listed twice'])

    def test_every_line_names_a_fixture(self):
        self.assertEqual(self.check(fixtures={}),
                         ['TourRegistry.swift: .fixture("decide-home") names no fixture in a *Fixtures.swift'])

    def test_a_pending_state_has_no_fixture(self):
        self.assertEqual(self.check(pending={"decide-home"}),
                         ["TourPending.json: decide-home has a fixture; register it and take it off the list"])

    def test_a_line_reads_name_then_ready_id(self):
        registry = 'static let end = "tour.end"\n.fixture("decide-home", ready: "decide.home"),\n'
        problems = self.check(registry=registry)
        self.assertIn("TourRegistry.swift: every .fixture( line reads .fixture(\"<name>\", ready: TourID.<Area>.<id>",
                      problems)

    def test_the_state_and_its_ready_id_share_an_area(self):
        registry = 'static let end = "tour.end"\n.fixture("meals-home", ready: TourID.Decide.home),\n'
        self.assertEqual(self.check(registry=registry, fixtures={"meals-home": ["MealsFixtures.swift"]}),
                         ["TourRegistry.swift: meals-home waits for a decide id, so it must start with decide- or reveal-"])
        registry = 'static let end = "tour.end"\n.fixture("decide-home", ready: TourID.Map.home),\n'
        self.assertEqual(self.check(registry=registry), [
            "TourRegistry.swift: decide-home waits for TourID.Map, which is no area's; "
            "areas are Shell, Decide, Nearby, Meals, Settings"])
        registry = 'static let end = "tour.end"\n.fixture("decide-home", ready: TourID.Decide.away),\n'
        self.assertEqual(self.check(registry=registry), [
            "TourRegistry.swift: decide-home waits for TourID.Decide.away, which UITests/Areas/DecideTour.swift "
            "does not declare"])

    def test_copied_ids_equal_the_areas(self):
        self.assertEqual(self.check(tour_ids='static let home = "decide.house"'), [
            "UITests/Areas/DecideTour.swift: TourID.Decide [('home', 'decide.house')] must equal "
            "DecideID [('home', 'decide.home')]"])

    def test_a_primary_buttons_tour_id_is_compared_without_its_prefix(self):
        self.assertEqual(self.check(tour_ids='static let home = AuditPolicy.primaryID("decide.home")'), [])
        self.assertEqual(self.check(tour_ids='static let home = AuditPolicy.primaryID("decide.house")'), [
            "UITests/Areas/DecideTour.swift: TourID.Decide [('home', 'decide.house')] must equal "
            "DecideID [('home', 'decide.home')]"])

    def test_feature_end_equals_the_tours(self):
        self.assertEqual(self.check(end="feature.end"),
                         ["ShellIDs.swift: FeatureTourID.end must equal TourID.end ('tour.end')"])


class UITestIds(unittest.TestCase):
    """What the UI tests look for, against the features (check_ui_test_ids)."""

    def check(self, test, view="Text(title).accessibilityIdentifier(DecideID.home)", file="DecideArea.swift", area="",
              tour_id='"decide.home"'):
        with tempfile.TemporaryDirectory() as tmp:
            ui_tests, features = Path(tmp) / "UITests", Path(tmp) / "features"
            (ui_tests / "Areas").mkdir(parents=True)
            for folder in ("Decide", "Meals"):
                (features / folder).mkdir(parents=True)
            ids = 'static let home = "decide.home"'
            (ui_tests / "Areas" / "DecideTour.swift").write_text(
                f"extension TourID {{\n    enum Decide {{\n        static let home = {tour_id}\n    }}\n}}\n{area}",
                encoding="utf-8")
            (ui_tests / "NavigationTests.swift").write_text(test, encoding="utf-8")
            (features / "Decide" / "DecideIDs.swift").write_text(f"enum DecideID {{\n    {ids}\n}}\n", encoding="utf-8")
            (features / "Decide" / file).write_text(view, encoding="utf-8")
            return lint_design.check_ui_test_ids(ui_tests, features)

    UNCARRIED = ("DecideIDs.swift: no view of the area carries DecideID.home; put it on the element, or delete it "
                 "here, in UITests/Areas/DecideTour.swift and in the UI tests")

    def test_shipped_tree_is_clean(self):
        self.assertEqual(lint_design.check_ui_test_ids(), [])

    def test_an_element_named_by_its_words_is_caught(self):
        for query in ('tap("Close", in: app, then: TourID.Decide.home)', 'expect("Close", in: app)',
                      'app.buttons["Close"].tap()', 'app.descendants(matching: .any)["Close"]',
                      'apps[0]["Close"]', 'app?["Close"]', 'app.buttons.matching(identifier: "Close")',
                      'app.buttons[\n    "Close"\n]'):
            with self.subTest(query=query):
                self.assertEqual(self.check(query), [
                    'NavigationTests.swift:1: a UI test finds an element by its TourID, not by "Close"'])

    def test_an_areas_own_checks_may_read_the_words_its_sources_hold(self):
        check = 'app.staticTexts["Offline"]'
        self.assertEqual(self.check("", view='Text("Offline").accessibilityIdentifier(DecideID.home)', area=check), [])
        for view in ('Text("Offline now").accessibilityIdentifier(DecideID.home)',
                     'Text(DecideID.home) /// "Offline"'):
            with self.subTest(view=view):
                self.assertEqual(self.check("", view=view, area=check), [
                    'DecideTour.swift:6: "Offline" is an id, or no string in the area\'s sources reads it'])
        self.assertEqual(self.check("", area='app.buttons["decide.home"]'), [
            'DecideTour.swift:6: "decide.home" is an id, or no string in the area\'s sources reads it'])

    def test_ids_arguments_and_the_environment_pass(self):
        for line in ('tap(TourID.Decide.home, in: app)', 'app.buttons[TourID.Decide.home].tap()',
                     'app.launchArguments = [TourID.fixtureArgument, "decide-home"]', 'env["WSIE_TOUR_OUT"]',
                     'app.launchEnvironment["X"] = "1"', 'ProcessInfo.processInfo.environment["X"]',
                     '/// app.buttons["Close"]', 'target.tap()'):
            with self.subTest(line=line):
                self.assertEqual(self.check(line), [])

    PRIMARY_ID = 'AuditPolicy.primaryID("decide.home")'

    def test_a_primary_buttons_id_is_built_with_its_prefix(self):
        for view in ('WSIEPrimaryButton("Go", identifier: DecideID.home) { go() }',
                     'WSIEPrimaryButton(title(for: kind(of: x)), identifier: DecideID.home, action: go)',
                     'WSIEPrimaryButton(names.map { $0 } ?? "x", identifier: DecideID.home) {}',
                     'WSIEPrimaryButton.init("Go", identifier: ok ? DecideID.home : nil) {}',
                     'WSIEStateView(title: "Offline", primary: .init("Go", identifier: DecideID.home) {})',
                     'WSIEStateView(primary: ok ? WSIEStateAction("Go", identifier: DecideID.home) {} : nil)',
                     'WSIEStateView(title: "Offline", primary: WSIEStateAction("Go", identifier: DecideID.home) {})'):
            with self.subTest(view=view):
                self.assertEqual(self.check("", view=view, tour_id=self.PRIMARY_ID), [])
                self.assertEqual(self.check("", view=view), [
                    "DecideTour.swift: DecideID.home is on a primary button, which prefixes it; build "
                    "TourID.Decide.home with AuditPolicy.primaryID(_:)"])

    def test_no_other_id_is_built_with_the_primary_prefix(self):
        for view in ('Text(title).accessibilityIdentifier(DecideID.home)',
                     'WSIEPrimaryButton("Go", action: go)\nWSIEOther(identifier: DecideID.home)',
                     'WSIEPrimaryButton("Go", identifier: MealsID.home) {}\nWSIEOther(identifier: DecideID.home)',
                     'WSIEStateView(primary: retry, secondary: .init("Go", identifier: DecideID.home) {})',
                     'WSIEPrimaryButton("Go", identifier: nil, action: { show(DecideID.home) })',
                     'WSIEPrimaryButton("Go", action: { open(identifier: DecideID.home) })',
                     'WSIEStateView(primary: WSIEStateAction("Go") { open(identifier: DecideID.home) })',
                     'let primary: WSIEStateAction?\nvar body: some View { Row(identifier: DecideID.home) }',
                     'case .primary: go()\ncase .other: Row(identifier: DecideID.home)',
                     'var primary: some View { Text(title) }\nvar row: some View { Row(identifier: DecideID.home) }',
                     'Swatch(primary: Row(identifier: DecideID.home))',
                     'WSIEPrimaryButton(title(identifier: DecideID.home), action: go)',
                     'WSIEStateView(title: "Offline", secondary: WSIEStateAction("Go", identifier: DecideID.home) {})'):
            with self.subTest(view=view):
                self.assertEqual(self.check("", view=view), [])
                self.assertEqual(self.check("", view=view, tour_id=self.PRIMARY_ID), [
                    "DecideTour.swift: TourID.Decide.home is built with AuditPolicy.primaryID(_:), but no primary "
                    "button gets DecideID.home in its own arguments"])

    def test_an_undeclared_id_is_caught(self):
        self.assertEqual(self.check("tap(TourID.Decide.away, in: app)"), [
            "NavigationTests.swift:1: TourID.Decide.away is not declared in UITests/Areas/DecideTour.swift"])

    def test_an_id_no_view_carries_is_caught(self):
        for view in ("Text(title)", "/// DecideID.home", "DecideID.homeCard"):
            with self.subTest(view=view):
                self.assertEqual(self.check("", view=view), [self.UNCARRIED])
        for file in ("DecideFixtures.swift", "../Meals/MealsArea.swift"):
            with self.subTest(file=file):
                self.assertEqual(self.check("", view="DecideID.home", file=file), [self.UNCARRIED])


class FieldAnnouncement(unittest.TestCase):
    """VoiceOver does not read a field's label again while focus stays on
    it, so WSIETextField posts a new problem itself (DesignDoc.md, section
    2, Text field). The tour cannot hear an announcement; this holds the
    wiring that WSIEFieldCopy.announcement's unit test cannot."""

    def test_the_field_posts_what_announcement_returns(self):
        code = lint_design.blank_strings_and_comments(
            (lint_design.DESIGN_DIR / "Components" / "Fields.swift").read_text(encoding="utf-8"))
        self.assertRegex(code, r"\.onChange\(of:\s*message\)\s*\{\s*(\w+),\s*(\w+)\s+in\s*"
                               r"if\s+let\s+(\w+)\s*=\s*WSIEFieldCopy\.announcement\(from:\s*\1,\s*to:\s*\2\)\s*\{"
                               r"\s*WSIEAnnounce\.post\(\3\)")


class UnboundMarks(unittest.TestCase):
    """HistoryMark.unbound( only in *Fixtures.swift and tests
    (check_unbound_marks)."""

    def check(self, name, code):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "WSIEFeatures"
            root.mkdir()
            (root / name).write_text(code, encoding="utf-8")
            return lint_design.check_unbound_marks([root])

    def test_shipped_sources_are_clean(self):
        self.assertEqual(lint_design.check_unbound_marks(), [])

    def test_a_fixture_may_use_it(self):
        self.assertEqual(self.check("NearbyFixtures.swift", "let mark = HistoryMark.unbound(startedAt: x)\n"
                                    "let other: HistoryMark = .unbound(startedAt: x)\n"), [])

    def test_shipped_code_may_not(self):
        problems = self.check("DecideModel.swift", "let a = 1\nlet mark = HistoryMark.unbound(startedAt: x)\n")
        self.assertEqual(problems, [f"DecideModel.swift:2: {lint_design.UNBOUND_MESSAGE}"])
        # The message cites no spec section; the rule's source is the type's
        # doc comment, on the data layer's branch.
        self.assertNotIn("app-spec", lint_design.UNBOUND_MESSAGE)
        self.assertEqual(len(self.check("DecideModel.swift", "let mark: HistoryMark = .unbound (startedAt: x)\n")), 1)

    def test_strings_and_comments_are_not_code(self):
        self.assertEqual(self.check("DecideModel.swift", 'let note = "HistoryMark.unbound(startedAt:)"\n'
                                    "// never HistoryMark.unbound(startedAt: x) here\n"), [])

    def test_the_declaring_target_is_not_scanned(self):
        code = "let mark = HistoryMark.unbound(startedAt: x)\n"
        with tempfile.TemporaryDirectory() as tmp:
            sources, app = Path(tmp) / "Sources", Path(tmp) / "App"
            for folder in (sources / "WSIEData", sources / "WSIEFeatures", app):
                folder.mkdir(parents=True)
                (folder / "Mark.swift").write_text(code, encoding="utf-8")
            with mock.patch.object(lint_design, "SOURCES", sources), mock.patch.object(lint_design, "APP_DIR", app):
                problems = lint_design.check_unbound_marks()
        self.assertEqual(len(problems), 2, problems)


class FeatureRules(unittest.TestCase):
    """docs/app-spec.md, section 5, and the presentation rule of 4.1, over
    WSIEFeatures and App (check_feature_rules)."""

    def check(self, code, folder="Meals"):
        with tempfile.TemporaryDirectory() as tmp:
            features = Path(tmp) / "WSIEFeatures"
            (features / folder).mkdir(parents=True)
            (features / folder / "View.swift").write_text(code, encoding="utf-8")
            with mock.patch.object(lint_design, "FEATURES_DIR", features):
                return lint_design.check_feature_rules((features,))

    def test_shipped_sources_are_clean(self):
        self.assertEqual(lint_design.check_feature_rules(), [])

    def test_the_rules_skip_debug_code_only(self):
        code = "#if DEBUG\nlet a = GeoPoint(0, 0)\n#else\nlet b = GeoPoint(0, 0)\n#endif\n#if os(iOS)\nlet c = GeoPoint(0, 0)\n#endif"
        self.assertEqual([problem.split(": ", 1)[0] for problem in self.check(code)], ["View.swift:4", "View.swift:7"])

    def test_diet_lists_reach_the_screen_through_the_diet_views(self):
        for code in ("WSIEDietNotices(asks: asks, notices: pick.notices, disclosures: result.disclosures)",
                     "#if DEBUG\nlet seen = pick.disclosures.isEmpty\n#endif"):
            with self.subTest(code=code):
                self.assertEqual(self.check(code), [])
        problems = self.check("Text(pick.notices.joined())\nForEach(pick.disclosures, id: \\.self) { Text($0) }")
        self.assertEqual([problem.split(": ", 1)[0] for problem in problems], ["View.swift:1", "View.swift:2"])
        self.assertIn(".notices reaches the screen only as an argument of WSIEDietNotices or WSIEDietNote", problems[0])

    def test_a_diet_pass_only_under_decide(self):
        code = "WSIEDietNote(.pass, subject: subject)"
        self.assertEqual(self.check(code, folder="Decide"), [])
        self.assertEqual(self.check(code, folder="Nearby"), [
            "View.swift:1: WSIEDietNote(.pass only under WSIEFeatures/Decide/; places are suggestions, not a diet pass"])

    def test_no_made_up_location_outside_debug(self):
        self.assertEqual(self.check("#if DEBUG\nlet here = GeoPoint(0, 0)\n#endif"), [])
        self.assertEqual(self.check("let here = GeoPoint(0, 0)"), [
            "View.swift:1: GeoPoint( outside #if DEBUG; the app never makes up a location (docs/app-spec.md, 5)"])

    def test_one_queue_store_and_the_rest_are_successors(self):
        self.assertEqual(self.check("let first = DataTelemetryQueueStore(store)\nlet next = first.successor()\n"
                                    "#if DEBUG\nlet spare = DataTelemetryQueueStore(store)\n#endif"), [])
        self.assertEqual(self.check("let a = DataTelemetryQueueStore(store)\nlet b = DataTelemetryQueueStore(store)"), [
            "View.swift:1, View.swift:2: one DataTelemetryQueueStore( call, the root's first store; take every later "
            "one from successor() (docs/app-spec.md, 2.1)"])

    def test_the_data_sharing_setting_changes_only_through_the_shell(self):
        for code in ("try await env.setTelemetryEnabled(false)",
                     "try await env\n    .setTelemetryEnabled(on)",
                     "try await hooks.setTelemetryEnabled(on)",
                     "#if DEBUG\ntry deps.store.settings.setTelemetryEnabled(true)\n#endif"):
            with self.subTest(code=code):
                self.assertEqual(self.check(code, folder="Settings"), [])
        problems = self.check("try deps.store.settings.setTelemetryEnabled(false)\n"
                              "let s = deps.store.settings\ntry s.setTelemetryEnabled(true)\n"
                              "try environment.setTelemetryEnabled(true)", folder="Settings")
        self.assertEqual([problem.split(": ", 1)[0] for problem in problems],
                         ["View.swift:1", "View.swift:3", "View.swift:4"])
        self.assertIn("only through the shell's hook (env.setTelemetryEnabled)", problems[0])

    def test_the_shell_may_write_the_data_sharing_setting(self):
        with tempfile.TemporaryDirectory() as tmp:
            features = Path(tmp) / "WSIEFeatures"
            (features / "Shell").mkdir(parents=True)
            (features / "Shell" / "AppShell.swift").write_text(
                "try store.settings.setTelemetryEnabled(on)", encoding="utf-8")
            with mock.patch.object(lint_design, "FEATURES_DIR", features), \
                    mock.patch.object(lint_design, "TELEMETRY_OWNER", features / "Shell" / "AppShell.swift"):
                self.assertEqual(lint_design.check_feature_rules((features,)), [])

    def test_the_data_sharing_setting_is_read_only_through_the_marker(self):
        for code in ("telemetryEnabled = env.telemetryEnabled()",
                     "let on = hooks.telemetryEnabled()",
                     "enabled: sharingOff.telemetryEnabled(store)",
                     "func telemetryEnabled() -> Bool { true }",
                     "#if DEBUG\nlet on = try deps.store.settings.telemetryEnabled()\n#endif"):
            with self.subTest(code=code):
                self.assertEqual(self.check(code, folder="Settings"), [])
        problems = self.check("let a = try deps.store.settings.telemetryEnabled()\n"
                              "let s = store.settings\nlet b = try s.telemetryEnabled()\n"
                              "let c = (try? store.settings\n    .telemetryEnabled()) ?? false\n"
                              "let d = self.telemetryEnabled()\n"
                              "let e = store.settings.telemetryEnabledOrOff()", folder="Settings")
        self.assertEqual([problem.split(": ", 1)[0] for problem in problems],
                         ["View.swift:1", "View.swift:3", "View.swift:5", "View.swift:6", "View.swift:7"])
        self.assertIn("through the shell's hook (env.telemetryEnabled)", problems[0])

    def test_the_marker_and_the_shell_may_read_the_data_sharing_setting(self):
        with tempfile.TemporaryDirectory() as tmp:
            features = Path(tmp) / "WSIEFeatures"
            (features / "Shell").mkdir(parents=True)
            (features / "Shell" / "SharingOffMarker.swift").write_text(
                "!isSet && store.settings.telemetryEnabledOrOff()", encoding="utf-8")
            (features / "Shell" / "AppShell.swift").write_text(
                "{ [weak self] in self?.telemetryEnabled() ?? false }", encoding="utf-8")
            with mock.patch.object(lint_design, "FEATURES_DIR", features), \
                    mock.patch.object(lint_design, "TELEMETRY_OWNER", features / "Shell" / "AppShell.swift"), \
                    mock.patch.object(lint_design, "TELEMETRY_READ_OWNER", features / "Shell" / "SharingOffMarker.swift"):
                self.assertEqual(lint_design.check_feature_rules((features,)), [])

    def test_the_marker_takes_a_setting_read_that_fails_as_off(self):
        with tempfile.TemporaryDirectory() as tmp:
            features = Path(tmp) / "WSIEFeatures"
            marker = features / "Shell" / "SharingOffMarker.swift"
            marker.parent.mkdir(parents=True)
            marker.write_text("!isSet && ((try? store.settings.telemetryEnabled()) ?? true)", encoding="utf-8")
            with mock.patch.object(lint_design, "FEATURES_DIR", features), \
                    mock.patch.object(lint_design, "TELEMETRY_READ_OWNER", marker):
                problems = lint_design.check_feature_rules((features,))
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("with telemetryEnabledOrOff()", problems[0])

    def test_telemetry_is_recorded_without_a_hop(self):
        self.assertEqual(self.check("deps.telemetry.record(event)\nawait telemetry.flush()"), [])
        for code in ("Task { await telemetry.record(event) }", "await deps.telemetry.record(event)",
                     "await self?.telemetry?.record(event)"):
            with self.subTest(code=code):
                problems = self.check(code)
                self.assertEqual(len(problems), 1, problems)
                self.assertIn("telemetry.record( is synchronous", problems[0])

    def test_a_presenting_view_leaves_the_tree_behind_it(self):
        good = "Screen()\n    .behindPresentation(model.sheet != nil)\n    .sheet(item: $model.sheet) { _ in Text(\"\") }"
        self.assertEqual(self.check(good), [])
        self.assertEqual(self.check("MealsArea.sheet(deps: deps)"), [])
        problems = self.check("Screen()\n    .padding()\n    .fullScreenCover(item: $route) { _ in Text(\"\") }")
        self.assertEqual(len(problems), 1)
        self.assertTrue(problems[0].startswith("View.swift:3: .fullScreenCover needs .behindPresentation("), problems)

    def test_no_view_asks_with_a_system_dialog(self):
        for dialog in ("confirmationDialog", "alert"):
            with self.subTest(dialog=dialog):
                problems = self.check(f"Screen()\n    .{dialog}(title, isPresented: $asking) {{ }}")
                self.assertEqual(len(problems), 1, problems)
                self.assertTrue(problems[0].startswith(
                    f"View.swift:2: ask on a screen of our own, not .{dialog}("), problems)


class Seams(unittest.TestCase):
    """The seam table of docs/app-spec.md, 3.2 against each area's
    `*Area.swift` (check_seams)."""

    SPEC = """### 3.2 Seams per area

| Area | Seam the shell calls | What the area may call |
|---|---|---|
| B | `NearbyArea.cover(route:events:save:)`; on the model, `hook(for:)` | `router.closeNearby()` |

`NearbyArea.later(x:)` is after the table, so it is no seam.
"""
    CODE = """enum NearbyArea {
    /// `NearbyArea.inAComment(x:)`
    static func cover(
        route: NearbyRoute, events: StoreEvents,
        save: @escaping @MainActor (NearbySaved) -> Void
    ) -> some View {
        helper(route)
    }

    private static func helper(_ route: NearbyRoute) -> some View { Text("") }
    fileprivate static func other(_ route: NearbyRoute) -> some View { Text("") }
}
"""

    def seams(self, code):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp) / "Nearby"
            folder.mkdir()
            (folder / "NearbyArea.swift").write_text(code, encoding="utf-8")
            return lint_design.code_seams(Path(tmp))

    def test_the_table_and_the_code_agree(self):
        spec = lint_design.spec_seams(self.SPEC)
        self.assertEqual(spec, {"NearbyArea.cover(route:events:save:)"})
        self.assertEqual(lint_design.check_seams(self.SPEC, self.seams(self.CODE)), [])

    def test_a_label_the_table_lacks_fails_both_ways(self):
        code = self.CODE.replace("route: NearbyRoute,", "route: NearbyRoute, deps: FeatureDependencies,")
        problems = lint_design.check_seams(self.SPEC, self.seams(code))
        self.assertEqual(len(problems), 2, problems)
        self.assertIn("NearbyArea.cover(route:events:save:) has no matching static func", problems[0])
        self.assertIn("NearbyArea.cover(route:deps:events:save:) is not in the seam table", problems[1])
        self.assertTrue(problems[1].endswith("docs/app-spec.md, 3.2"), problems[1])

    def test_an_external_label_counts(self):
        code = self.CODE.replace("route: NearbyRoute,", "for route: NearbyRoute,")
        self.assertIn("NearbyArea.cover(for:events:save:)", self.seams(code))

    def test_a_seam_with_modifiers_counts(self):
        for modifier in ("public ", "@MainActor ", "nonisolated ", "@MainActor public "):
            with self.subTest(modifier=modifier):
                code = self.CODE.replace("    static func cover(", f"    {modifier}static func cover(")
                self.assertEqual(set(self.seams(code)), {"NearbyArea.cover(route:events:save:)"})

    def test_a_missing_heading_fails(self):
        self.assertEqual(lint_design.check_seams("no table here", {}),
                         ["docs/app-spec.md: no '### 3.2 Seams per area' heading to read the seams from"])

    def test_the_shipped_spec_and_areas_agree(self):
        self.assertEqual(lint_design.check_seams(), [])


class NonisolatedIdentifiable(unittest.TestCase):
    """An Identifiable type in WSIEFeatures is nonisolated, since the
    target's main-actor default isolates the conformance and Swift 6
    rejects it (check_nonisolated_identifiable)."""

    def check(self, code):
        with tempfile.TemporaryDirectory() as tmp:
            features = Path(tmp) / "WSIEFeatures"
            (features / "Nearby").mkdir(parents=True)
            (features / "Nearby" / "Route.swift").write_text(code, encoding="utf-8")
            return lint_design.check_nonisolated_identifiable(features)

    def test_shipped_sources_are_clean(self):
        self.assertEqual(lint_design.check_nonisolated_identifiable(), [])

    def test_a_conformance_without_nonisolated_fails(self):
        for code in ("struct Row: Identifiable {\n    let id: String\n}",
                     "enum Sheet: Hashable, Identifiable { case a }",
                     "final class Box: Swift.Identifiable { let id = 0 }",
                     "open class Box: Identifiable { let id = 0 }",
                     "public struct Row<T>: Identifiable where T: Hashable { let id: T }",
                     "struct Row: @MainActor Identifiable { let id = 0 }",
                     "extension Place: Identifiable {}",
                     "private struct Row:\n    Hashable,\n    Identifiable\n{\n    let id = 0\n}",
                     "#if DEBUG\nstruct Row: Identifiable { let id = 0 }\n#endif"):
            with self.subTest(code=code):
                problems = self.check(code)
                self.assertEqual(len(problems), 1, problems)
                self.assertIn("conforms to Identifiable, so mark it nonisolated", problems[0])

    def test_nonisolated_passes(self):
        for code in ("nonisolated struct Row: Identifiable { let id = 0 }",
                     "public nonisolated enum Sheet: Hashable, Identifiable { case a }",
                     "nonisolated extension Place: Identifiable {}",
                     "@available(iOS 26, *)\nnonisolated struct Row: Identifiable { let id = 0 }",
                     "struct Row: Hashable { let id = 0 }",
                     "struct Row: IdentifiableThing { let id = 0 }",
                     "// struct Row: Identifiable {}\nlet text = \"struct Row: Identifiable {\""):
            with self.subTest(code=code):
                self.assertEqual(self.check(code), [])

    def test_the_problem_names_the_line_and_type(self):
        self.assertEqual(self.check("import SwiftUI\n\nstruct Row: Identifiable { let id = 0 }"), [
            "Route.swift:3: struct Row conforms to Identifiable, so mark it nonisolated; under the target's "
            "main-actor default the conformance is isolated and Swift 6 rejects it (docs/app-spec.md, 1.2)"])


class SavedMealWrites(unittest.TestCase):
    """A function that saves or removes a saved meal raises `mealsChanged`
    (check_saved_meal_writes)."""

    REMOVE = "func remove() {\n    try store.savedMeals.remove(dishId: id, place: nil)\n%s}\n"
    RAISE = "    events.mealsChanged += 1\n"

    def check(self, code):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "Model.swift").write_text(code, encoding="utf-8")
            return lint_design.check_saved_meal_writes(Path(tmp))

    def test_shipped_sources_are_clean(self):
        self.assertEqual(lint_design.check_saved_meal_writes(), [])

    def test_a_write_that_raises_nothing_fails(self):
        silent = self.REMOVE % ""
        for code in (silent, silent.replace("remove(dishId", "save(dishId"),
                     self.REMOVE % "    // events.mealsChanged += 1\n",
                     self.REMOVE % ("#if DEBUG\n" + self.RAISE + "#endif\n"),
                     silent + "func other() {\n" + self.RAISE + "}\n"):
            with self.subTest(code=code):
                self.assertEqual(self.check(code), [
                    "Model.swift:2: saves or removes a saved meal and does not raise mealsChanged; another area "
                    "then shows the old state (docs/app-spec.md, 1.4)"])

    def test_a_debug_write_does_not_hide_a_shipped_one(self):
        write = "    try store.savedMeals.save(dishId: id)\n"
        problems = self.check("func save() {\n#if DEBUG\n" + write + "#endif\n" + write + "}\n")
        self.assertEqual(len(problems), 1, problems)
        self.assertTrue(problems[0].startswith("Model.swift:5: "), problems)

    def test_a_raise_a_read_and_debug_code_pass(self):
        for code in (self.REMOVE % self.RAISE, "func load() { try store.savedMeals.all() }",
                     "func remove() { try store.history.remove(id) }",
                     "#if DEBUG\n" + self.REMOVE % "" + "#endif\n"):
            with self.subTest(code=code):
                self.assertEqual(self.check(code), [])


class TextButtonRows(unittest.TestCase):
    """No plain row of text buttons (check_text_button_rows)."""

    def check(self, code):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "View.swift").write_text(code, encoding="utf-8")
            return lint_design.check_text_button_rows((Path(tmp),))

    def test_shipped_sources_are_clean(self):
        self.assertEqual(lint_design.check_text_button_rows(), [])

    def test_two_text_buttons_in_a_plain_row_fail(self):
        for row in ("HStack {", "HStack(spacing: WSIESpace.s2) {"):
            with self.subTest(row=row):
                problems = self.check(row + "\n    if on { WSIETextButton(\"Start over\") {} }\n    Spacer()\n"
                                      "    WSIETextButton(Copy.meals, action: open)\n}")
                self.assertEqual([problem.split(": ", 1)[0] for problem in problems], ["View.swift:1"])

    def test_one_button_or_a_layout_that_changes_shape_passes(self):
        pair = "{\n    WSIETextButton(\"Yes\") {}\n    WSIETextButton(\"No\") {}\n}"
        for code in ("HStack {\n    Text(title)\n    WSIETextButton(\"Close\") {}\n}\nWSIETextButton(\"Undo\") {}",
                     "WSIEAdaptiveStack " + pair,
                     "WSIETopBar() " + pair,
                     "HStack {\n    Text(title)\n    WSIEAdaptiveStack " + pair + "\n}",
                     "HStack { // design-lint: allow only one of the two ever shows\n    " + pair[1:]):
            with self.subTest(code=code):
                self.assertEqual(self.check(code), [])

    def test_a_nested_layout_beside_a_text_button_fails_once(self):
        yes, no = "WSIETextButton(\"Yes\") {}", "WSIETextButton(\"No\") {}"
        for body in (f"{yes}\n    HStack {{ {no} }}",
                     f"HStack {{ {yes}\n    {no} }}",
                     f"VStack {{ {yes} }}\n    VStack {{ {no} }}",
                     f"{yes}\n    WSIEFlowLayout() {{ {no} }}",
                     f"VStack {{ Text(title) }}\n    {yes}\n    {no}"):
            with self.subTest(body=body):
                self.assertEqual([problem.split(": ", 1)[0] for problem in self.check("HStack {\n    " + body + "\n}")],
                                 ["View.swift:1"])

    def test_an_allow_marker_covers_its_own_row_only(self):
        code = ("HStack { // design-lint: allow one shows\n    WSIETextButton(\"Undo\") {}\n"
                "    HStack {\n        WSIETextButton(\"Yes\") {}\n        WSIETextButton(\"No\") {}\n    }\n}")
        self.assertEqual([problem.split(": ", 1)[0] for problem in self.check(code)], ["View.swift:3"])

    def test_an_allow_marker_needs_a_reason(self):
        code = "HStack { // design-lint: allow\n    WSIETextButton(\"Yes\") {}\n    WSIETextButton(\"No\") {}\n}"
        self.assertEqual(len(self.check(code)), 1)


class HapticsHost(unittest.TestCase):
    """One haptics player, hosted once at the root (check_haptics_host)."""

    HOST = "var body: some View {\n    Group { areas }\n        .wsieHaptics(shell.haptics)\n}"
    OWNER = "let haptics: WSIEHaptics\ninit() { haptics = WSIEHaptics(isEnabled: true) }"

    def check(self, host=HOST, owner=OWNER, others=None):
        with tempfile.TemporaryDirectory() as tmp:
            features = Path(tmp) / "WSIEFeatures"
            (features / "Shell").mkdir(parents=True)
            (features / "Decide").mkdir()
            (features / "Shell" / "RootScene.swift").write_text(host, encoding="utf-8")
            (features / "Shell" / "AppShell.swift").write_text(owner, encoding="utf-8")
            for name, code in (others or {}).items():
                (features / "Decide" / name).write_text(code, encoding="utf-8")
            return lint_design.check_haptics_host((features, Path(tmp) / "App"))

    def test_shipped_sources_are_clean(self):
        self.assertEqual(lint_design.check_haptics_host(), [])

    def test_the_root_host_and_the_shells_player_pass(self):
        self.assertEqual(self.check(), [])
        reader = "@Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?\nhaptics?.play(.undo)"
        self.assertEqual(self.check(others={"View.swift": reader}), [])

    def test_a_missing_or_doubled_host_fails(self):
        for host in ("var body: some View { areas }",
                     "// .wsieHaptics(shell.haptics)\nvar body: some View { areas }",
                     "#if DEBUG\nvar body: some View { areas.wsieHaptics(shell.haptics) }\n#endif",
                     self.HOST + "\n.wsieHaptics(shell.haptics)"):
            with self.subTest(host=host):
                problems = self.check(host=host)
                self.assertEqual(len(problems), 1, problems)
                self.assertIn("RootScene.swift: hosts .wsieHaptics(shell.haptics)", problems[0])
                self.assertIn("not once", problems[0])

    def test_another_host_fails_outside_debug_code(self):
        problems = self.check(others={"View.swift": "Text(\"a\").wsieHaptics(player)"})
        self.assertEqual(problems, [
            "View.swift:1: .wsieHaptics( only in RootScene, on shell.haptics; a second host plays each event "
            "twice (docs/app-spec.md, 3.2)"])
        self.assertEqual(self.check(host=self.HOST + "\nsheet.wsieHaptics(other)"), [
            "RootScene.swift:5: .wsieHaptics( only in RootScene, on shell.haptics; a second host plays each "
            "event twice (docs/app-spec.md, 3.2)"])
        self.assertEqual(self.check(others={"Preview.swift": "#if DEBUG\nText(\"a\").wsieHaptics(WSIEHaptics(isEnabled: false))\n#endif"}), [])

    def test_a_host_or_player_in_the_app_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            features, app = Path(tmp) / "WSIEFeatures", Path(tmp) / "App"
            (features / "Shell").mkdir(parents=True)
            app.mkdir()
            (features / "Shell" / "RootScene.swift").write_text(self.HOST, encoding="utf-8")
            (app / "RootView.swift").write_text("RootScene(shell: shell).wsieHaptics(WSIEHaptics())", encoding="utf-8")
            problems = lint_design.check_haptics_host((features, app))
        self.assertEqual([problem.split(": ", 1)[0] for problem in problems], ["RootView.swift:1", "RootView.swift:1"])

    def test_a_player_outside_the_shell_fails(self):
        problems = self.check(others={"Model.swift": "let haptics = WSIEHaptics()"})
        self.assertEqual(problems, [
            "Model.swift:1: WSIEHaptics( only in AppShell; read the player from the environment "
            "(docs/app-spec.md, 3.2)"])


class TourPending(unittest.TestCase):
    """UITests/TourPending.json, planned states that wait on a gap
    (check_tour_pending)."""

    NAMES = {"gallery-index", "decide-home"}
    ENTRY = {"name": "nearby-loading", "area": "nearby", "gap": "G6"}

    def check(self, *entries):
        return lint_design.check_tour_pending({"states": list(entries)}, self.NAMES)

    def test_shipped_list_is_well_formed(self):
        self.assertEqual(lint_design.check_tour_pending(), [])

    def test_a_good_entry_passes(self):
        self.assertEqual(self.check(self.ENTRY, {"name": "reveal-x", "area": "decide", "gap": "G12"}), [])
        self.assertEqual(tour_plan.tour_pending({"states": [self.ENTRY]}), [self.ENTRY])

    def test_the_file_is_one_list(self):
        for data in ([], {"states": {}}, {"states": [], "note": ""}):
            with self.subTest(data=data):
                self.assertEqual(lint_design.check_tour_pending(data, self.NAMES),
                                 ['TourPending.json: must be {"states": [...]}; with none pending, the list is empty'])

    def test_entries_name_a_state_an_area_and_a_gap(self):
        for entry in ({"name": "nearby-loading", "area": "nearby"}, {**self.ENTRY, "why": ""}, {**self.ENTRY, "gap": 6},
                      "nearby-loading"):
            with self.subTest(entry=entry):
                self.assertEqual(self.check(entry), ["TourPending.json: entry 1 needs exactly name, area, gap, each a "
                                                     "string"])
        self.assertEqual(self.check({**self.ENTRY, "area": "map"}),
                         ["TourPending.json: nearby-loading names area 'map'; areas are shell, decide, nearby, meals, settings"])
        self.assertEqual(self.check({**self.ENTRY, "area": "meals"}),
                         ["TourPending.json: nearby-loading must start with meals-, as meals states do"])
        self.assertEqual(self.check({**self.ENTRY, "gap": "gap 6"}),
                         ["TourPending.json: nearby-loading gap must name a gap of docs/app-spec.md, such as G3"])

    def test_a_state_is_pending_or_registered_never_both(self):
        self.assertEqual(self.check({"name": "decide-home", "area": "decide", "gap": "G5"}),
                         ["TourPending.json: decide-home is registered in TourRegistry.swift; take it off the pending "
                          "list"])
        self.assertEqual(self.check(self.ENTRY, self.ENTRY), ["TourPending.json: nearby-loading is listed twice"])


class GalleryStatesPage(unittest.TestCase):
    def test_no_two_state_actions_share_a_key(self):
        """Two actions on the states page with one label, in the audit's
        lower-case form, need identifiers of their own (DesignDoc.md,
        section 9)."""
        source = (lint_design.GALLERY_DIR / "GalleryPages.swift").read_text(encoding="utf-8")
        page = source[source.index("struct WSIEGalleryStatesPage"):source.index("// MARK: - Map")]
        keys = [(lint_design.normal_label(title), identifier.strip()) for title, identifier in
                re.findall(r'WSIEStateAction\("([^"]+)"(?:,\s*identifier:\s*([^{]+?))?\)\s*\{', page)]
        self.assertGreater(len(keys), 5, "the pattern still finds the page's actions")
        self.assertEqual(len(keys), page.count("WSIEStateAction("), "every action on the page is read")
        repeated = sorted({key for key in keys if keys.count(key) > 1})
        self.assertEqual(repeated, [], "give each repeat an identifier (WSIEGalleryID.stateAction)")


if __name__ == "__main__":
    unittest.main()
