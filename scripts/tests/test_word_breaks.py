"""Every word the app ships fits its narrowest column, whole or in syllables.

SwiftUI breaks a word wider than its column after any letter, with no
hyphen. `WSIEWords` breaks it at a syllable instead, from the table in
`Sources/WSIEDesign/WordBreaks.swift` (design/DesignDoc.md, section 6). This
test keeps that table: it measures each dish name, search term, question,
fixed title and licence word in the bundled fonts, at each text size, on the
narrowest iPhone at its standard zoom, and fails for a word that overflows
and has no break point, for a piece that still overflows, and for an entry
nothing needs.

Run from the repo root: python3 -m unittest discover -s scripts/tests
"""
import functools
import pathlib
import re
import sys
import unittest

import font_metrics

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))

import lint_design  # noqa: E402
import strict_json  # noqa: E402

REPO = pathlib.Path(__file__).resolve().parents[2]
KIT = REPO / "Packages/WSIEKit"
DESIGN = KIT / "Sources/WSIEDesign"
FEATURES = KIT / "Sources/WSIEFeatures"
BREAKS = DESIGN / "WordBreaks.swift"

# The narrowest iPhone iOS 26 runs on, at its standard zoom. Display Zoom
# (320 pt) is a known limit, written in DesignDoc.md, section 6.
SCREEN = 375
# The widest iPhone the tour runs on ("large", pick_simulator.py).
WIDEST_SCREEN = 440

SIZES = ("L", "xL", "xxL", "xxxL", "AX1", "AX2", "AX3", "AX4", "AX5")
STANDARD, ACCESSIBILITY = SIZES[:4], SIZES[4:]

# Apple's published Dynamic Type sizes (Human Interface Guidelines,
# Typography): point size and leading of each text style at each of SIZES.
DYNAMIC_TYPE = {
    "largeTitle": ((34, 41), (36, 43), (38, 46), (40, 48), (44, 52), (48, 57), (52, 61), (56, 66), (60, 70)),
    "title": ((28, 34), (30, 37), (32, 39), (34, 41), (38, 46), (43, 51), (48, 57), (53, 62), (58, 68)),
    "title3": ((20, 25), (22, 28), (24, 30), (26, 32), (31, 38), (37, 44), (43, 52), (49, 59), (55, 66)),
    "body": ((17, 22), (19, 24), (21, 26), (23, 29), (28, 34), (33, 40), (40, 48), (47, 56), (53, 62)),
    "headline": ((17, 22), (19, 24), (21, 26), (23, 29), (28, 34), (33, 40), (40, 48), (47, 56), (53, 62)),
    "callout": ((16, 21), (18, 23), (20, 25), (22, 28), (26, 32), (32, 39), (38, 46), (44, 52), (51, 60)),
    "footnote": ((13, 18), (15, 20), (17, 22), (19, 24), (23, 29), (27, 33), (33, 40), (38, 46), (44, 52)),
}
# A custom font scales by a curve Apple does not publish; it is taken as the
# larger of the point size and leading ratios, plus this much.
SCALE_MARGIN = 1.05

# With Bold Text on, WSIEDesign draws the next heavier face (WSIEBoldText).
BOLD_TEXT = {
    "BricolageGrotesque-Regular": "BricolageGrotesque-Medium",
    "BricolageGrotesque-Medium": "BricolageGrotesque-Bold",
}


def read(path):
    return path.read_text(encoding="utf-8")


def size_token(name):
    return float(re.search(rf"static let {name}: CGFloat = ([\d.]+)", read(DESIGN / "Tokens.generated.swift")).group(1))


MARGIN, GLYPH = size_token("screenMargin"), size_token("glyphInline")
S2, S3, S4 = size_token("s2"), size_token("s3"), size_token("s4")
PAGE = SCREEN - 2 * MARGIN
TILES = int(lint_design.number_constant(read(lint_design.ENGINE_CONFIG_FILE), "alternatives"))
TILE = (PAGE - (TILES - 1) * S3) / TILES - 2 * S2
TILE_ROW = PAGE - 2 * S2 - GLYPH - S3
MENU = size_token("minTapTarget") + S3
OPTION = (PAGE - S3) / 2 - 2 * S4
OPTION_ROW = PAGE - 2 * S4 - GLYPH - S3


def columns(standard, accessibility):
    return {**dict.fromkeys(STANDARD, standard), **dict.fromkeys(ACCESSIBILITY, accessibility)}


@functools.cache
def style(name):
    m = re.search(rf'let {name} = WSIETextStyle\(face: "([^"]+)", size: ([\d.]+).*?tracking: (-?[\d.]+), '
                  r"isUppercase: (\w+), anchor: \.(\w+)", read(DESIGN / "Tokens.generated.swift"))
    return m[1], float(m[2]), float(m[3]), m[4] == "true", m[5]


@functools.cache
def font(face):
    return font_metrics.Font(REPO / f"design/fonts/{face}.ttf")


@functools.cache
def width(text, style_name, size):
    face, points, tracking, upper, anchor = style(style_name)
    rows = DYNAMIC_TYPE[anchor]
    now, base = rows[SIZES.index(size)], rows[0]
    scale = 1 if size == SIZES[0] else max(now[0] / base[0], now[1] / base[1]) * SCALE_MARGIN
    drawn = text.upper() if upper else text
    return max(font(f).width(drawn) / font(f).units for f in {face, BOLD_TEXT.get(face, face)}) * points * scale \
        + tracking * len(drawn)


# The rows of `shipped()` a plain `Text` draws: each word must fit whole.
# Only the eyebrow's row is checked against its view.
EYEBROW = "the answer card's eyebrow"
PLAIN = {EYEBROW}


def table_entries():
    """The entries of the one Swift string, as written: "pump-kin"."""
    return re.search(r'static let table = """\n(.*?)"""', read(BREAKS), re.S).group(1).split()


def table():
    """{plain word: its pieces}."""
    return {entry.replace("-", ""): entry.split("-") for entry in table_entries()}


def words(text):
    """What a line never breaks inside, as `WSIEWordBreaks.words`."""
    return [t for t in re.split(r"[ \n]+|(?<=-)", text) if t]


def pieces(text, breaks):
    """As `WSIEWordBreaks.pieces`: every piece but a word's last ends in a hyphen."""
    def cut(match):
        word, out, at = match[0], [], 0
        for part in breaks.get(match[0].lower(), [match[0]]):
            out.append(word[at:at + len(part)])
            at += len(part)
        return "\u00ad".join(out)
    out = []
    for word in words(re.sub(r"[^\W\d_]+", cut, text)):
        parts = word.split("\u00ad")
        out += [p + "-" for p in parts[:-1]] + parts[-1:]
    return out


def readable(value):
    return value.replace("_", " ").capitalize()


# "typePlaceField", "WSIEFeatures": a name in the code, never a word on screen.
CODE_NAME = re.compile(r"[a-z][A-Z]|WSIE")


def literals():
    """Every fixed word on a screen; comments, `\\(...)` and symbol names left
    out. A word counts as a title, the largest it can be drawn."""
    found = set()
    for path in [*FEATURES.rglob("*.swift"), *(DESIGN / "Components").glob("*.swift")]:
        if "Fixture" in path.name or path.name == "Icons.swift":
            continue
        code = re.sub(r"(?m)^\s*//.*$", "", read(path))
        code = re.sub(r"\\\n\s*", "", code)
        for match in re.finditer(r'"""(.*?)"""|"((?:[^"\\\n]|\\.)*)"', code, re.S):
            text = re.sub(r"\\\(.*?\)", " ", match[1] or match[2] or "").replace("\\n", " ")
            found |= {w for w in text.split() if re.fullmatch(r"[\"'(]?[^\W\d_]+\W*", w) and not CODE_NAME.search(w)}
    return found


def shipped():
    """[(what, style, column at each size, texts)]."""
    catalogue = strict_json.read(KIT / "Sources/DishCatalogue/Resources/catalogue.json")
    dishes, vocabulary = catalogue["dishes"], catalogue["vocabulary"]
    names = [d["name"] for d in dishes]
    searches = [d["search"] for d in dishes]
    terms = [t for s in searches for t in (s["term"], s["fallback"], *s["alt"])]
    cuisines = [c["label"] for c in vocabulary["cuisines"]]
    formats = [readable(f) for f in vocabulary["formats"]]
    questions = vocabulary["questions"]
    options = [o["label"] for q in questions for o in q["options"]]
    detail = [*cuisines, *formats, "Closest match"]
    full = columns(PAGE, PAGE)
    row = columns(TILE_ROW, TILE_ROW)
    return [
        ("the reveal's dish name", "display", full, names),
        ("a Meals row's dish name", "headline", columns(PAGE - MENU, PAGE), names),
        ("a tile's dish name, side by side", "callout", {SIZES[0]: TILE}, names),
        ("a tile's detail, side by side", "footnote", {SIZES[0]: TILE}, detail),
        ("a tile's Wildcard tag, side by side", "eyebrow", {SIZES[0]: TILE}, ["Wildcard"]),
        ("a tile's dish name, in a row", "callout", row, names),
        ("a tile's detail, in a row", "footnote", row, detail),
        ("a tile's Wildcard tag, in a row", "eyebrow", row, ["Wildcard"]),
        (EYEBROW, "eyebrow", full, cuisines + formats),
        ("the places title", "title", full, terms + cuisines),
        ("a question", "title", full, [q["prompt"] for q in questions]),
        ("an answer", "headline", columns(OPTION, OPTION_ROW), options),
        ("a fixed title or a licence word", "title", full, sorted(literals())),
    ]


# Yelp's star image at `providerArtHeight`, as the tour's element trees give it.
YELP_STARS = 108


def widest_count():
    return int(re.search(r"static let widestReviewCount = ([\d_]+)", read(DESIGN / "Gallery/GallerySamples.swift"))[1])


class RatingLineTests(unittest.TestCase):
    def test_the_tour_looks_for_the_widest_count_the_page_shows(self):
        self.assertIn(f'static let widestReviewCount = "{widest_count():,}\\u{{00A0}}reviews"',
                      read(REPO / "UITests/TourRegistry.swift"))

    def test_the_widest_count_fits_beside_the_stars_at_every_standard_size(self):
        count = widest_count()
        for size in STANDARD:
            with self.subTest(size=size):
                self.assertLessEqual(YELP_STARS + S2 + width(f"{count:,}\u00a0reviews", "footnote", size), PAGE)


class WordBreakTests(unittest.TestCase):
    maxDiff = None

    @classmethod
    def setUpClass(cls):
        cls.breaks = table()
        cls.shipped = shipped()

    def test_every_word_fits_whole_or_in_syllables(self):
        self.assertLessEqual(PLAIN, {what for what, *_ in self.shipped})
        problems = {}
        for what, style_name, by_size, texts in self.shipped:
            breaks = {} if what in PLAIN else self.breaks
            for text in texts:
                for piece in pieces(text, breaks):
                    over = [f"{s} {width(piece, style_name, s):.0f} of {c:.0f} pt" for s, c in by_size.items()
                            if width(piece, style_name, s) > c]
                    if over:
                        problems.setdefault((what, piece), over)
        self.assertEqual([], [f"{what}: {piece!r} is too wide at {', '.join(over)}; "
                              + ("draw it with WSIEWords and take it out of PLAIN" if what in PLAIN
                                 else f"add or move a break in {BREAKS.name}")
                              for (what, piece), over in sorted(problems.items())])

    def test_the_eyebrow_is_measured_as_it_is_drawn(self):
        card = read(DESIGN / "Components/Dish.swift")
        drawn = re.findall(r"\b(Text|WSIEWords)\(eyebrow\b", card)
        self.assertEqual(["Text" if EYEBROW in PLAIN else "WSIEWords"], drawn)

    def test_the_table_holds_only_words_that_need_it(self):
        needed = {re.sub(r"^\W+|\W+$", "", word).lower() for _, style_name, by_size, texts in self.shipped
                  for text in texts for word in words(text)
                  if any(width(word, style_name, s) > c for s, c in by_size.items())}
        needed = {part for word in needed for part in re.findall(r"[^\W\d_]+", word)}
        self.assertEqual([], sorted(set(self.breaks) - needed))

    def test_breaks_are_between_syllables(self):
        for word, parts in self.breaks.items():
            with self.subTest(word=word):
                self.assertGreater(len(parts), 1)
                self.assertTrue(all(len(p) >= 2 for p in parts), "a piece under two letters")
                self.assertTrue(all(re.search(r"[aeiouyáéíóúñ]", p) for p in parts), "a piece with no vowel")
                self.assertRegex(word, r"\A[^\W\d_]+\Z")
                self.assertEqual(word, word.lower())
        self.assertEqual(len(table_entries()), len(self.breaks), "a word is in the table twice")

    def test_a_word_that_overflows_with_no_break_is_caught(self):
        without = {k: v for k, v in self.breaks.items() if k != "acknowledgements"}
        self.assertGreater(max(width(p, "title", "AX5") for p in pieces("Acknowledgements", without)), PAGE)
        self.assertLess(max(width(p, "title", "AX5") for p in pieces("Acknowledgements", self.breaks)), PAGE)

    def test_the_gallery_sample_breaks_in_every_tour_configuration(self):
        sample = re.search(r'static let wordBrokenText = "([^"]+)"', read(DESIGN / "Gallery/GalleryRoute.swift"))[1]
        self.assertGreater(width(sample, "display", SIZES[0]), WIDEST_SCREEN - 2 * MARGIN)
        self.assertLess(max(width(p, "display", s) for p in pieces(sample, self.breaks) for s in SIZES), PAGE)

    def test_the_pieces_of_a_text(self):
        breaks = {"california": ["cali", "for", "nia"]}
        self.assertEqual(["(Cali-", "for-", "nia)", "stir-", "fry"], pieces("(California) stir-fry", breaks))


if __name__ == "__main__":
    unittest.main()
