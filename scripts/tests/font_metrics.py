"""The width of a line of text, read from a TrueType font file.

Advances come from `hmtx` and kerning from the `kern` feature in `GPOS`, as
the iPhone draws them, in whole font units. Not Pillow, whose kerning depends
on the machine (design/DesignDoc.md, section 6).

Covers what the bundled fonts use: one glyph a character (no ligature, no
mark placed by the font), Latin text, left to right. A character the font
lacks raises, and so does a table of a form they do not use.
"""
import functools
import struct


class Font:
    def __init__(self, path):
        self.data = path.read_bytes()
        count = self.u16(4)
        self.tables = {self.data[at:at + 4].decode("ascii"): self.u32(at + 8)
                       for at in range(12, 12 + 16 * count, 16)}
        self.units = self.u16(self.tables["head"] + 18)
        self.long_metrics = self.u16(self.tables["hhea"] + 34)
        self.glyphs = self.read_cmap()
        self.kerns = self.read_kerns()

    def u16(self, at):
        return struct.unpack_from(">H", self.data, at)[0]

    def i16(self, at):
        return struct.unpack_from(">h", self.data, at)[0]

    def u32(self, at):
        return struct.unpack_from(">I", self.data, at)[0]

    def u16s(self, at, count):
        return struct.unpack_from(f">{count}H", self.data, at)

    def width(self, text):
        """`text` on one line, in font units."""
        glyphs = [self.glyph(c) for c in text]
        return sum(map(self.advance, glyphs)) + sum(map(self.kern, glyphs, glyphs[1:]))

    def glyph(self, character):
        if ord(character) not in self.glyphs:
            raise ValueError(f"the font has no glyph for {character!r}")
        return self.glyphs[ord(character)]

    def advance(self, glyph):
        return self.u16(self.tables["hmtx"] + 4 * min(glyph, self.long_metrics - 1))

    def read_cmap(self):
        """{code point: glyph} from the Unicode subtable of format 4."""
        cmap = self.tables["cmap"]
        subtables = {cmap + self.u32(cmap + 8 + 8 * i) for i in range(self.u16(cmap + 2))
                     if self.u16(cmap + 4 + 8 * i) in (0, 3)}
        at = next((s for s in sorted(subtables) if self.u16(s) == 4), None)
        if at is None:
            raise ValueError("the font has no Unicode cmap subtable of format 4")
        count = self.u16(at + 6) // 2
        ends, starts = at + 14, at + 16 + 2 * count
        deltas, offsets = starts + 2 * count, starts + 4 * count
        found = {}
        for i in range(0, 2 * count, 2):
            offset = self.u16(offsets + i)
            for code in range(self.u16(starts + i), self.u16(ends + i) + 1):
                glyph = code if not offset else self.u16(offsets + i + offset + 2 * (code - self.u16(starts + i)))
                if glyph and (glyph := (glyph + self.u16(deltas + i)) & 0xFFFF):
                    found[code] = glyph
        return found

    def read_kerns(self):
        """The `kern` lookups for Latin text, in order, each its pair subtables."""
        gpos = self.tables["GPOS"]
        scripts, features, lookups = (gpos + self.u16(gpos + at) for at in (4, 6, 8))
        by_tag = {self.data[at:at + 4]: scripts + self.u16(at + 4)
                  for at in range(scripts + 2, scripts + 2 + 6 * self.u16(scripts), 6)}
        script = by_tag[b"latn"]
        language = script + self.u16(script)
        wanted = set()
        for index in self.u16s(language + 6, self.u16(language + 4)):
            record = features + 2 + 6 * index
            if self.data[record:record + 4] == b"kern":
                feature = features + self.u16(record + 4)
                wanted.update(self.u16s(feature + 4, self.u16(feature + 2)))
        return [self.pair_subtables(lookups + self.u16(lookups + 2 + 2 * index)) for index in sorted(wanted)]

    def pair_subtables(self, lookup):
        if self.u16(lookup) != 2:
            raise ValueError(f"kerning lookup of type {self.u16(lookup)}, not a pair adjustment")
        found = [lookup + offset for offset in self.u16s(lookup + 6, self.u16(lookup + 4))]
        if any(self.u16s(at + 4, 2) != (4, 0) for at in found):
            raise ValueError("a kerning pair changes more than the first glyph's advance")
        return found

    @functools.cache
    def kern(self, first, second):
        """The kerning between two glyphs: each lookup's first subtable that covers the pair."""
        return sum(next((k for at in subtables if (k := self.pair(at, first, second)) is not None), 0)
                   for subtables in self.kerns)

    def pair(self, at, first, second):
        covered = self.glyph_range(at + self.u16(at + 2), first)
        if covered is None:
            return None
        if self.u16(at) == 1:
            start, index = covered
            pairs = at + self.u16(at + 10 + 2 * (index + first - start))
            for record in range(pairs + 2, pairs + 2 + 4 * self.u16(pairs), 4):
                if self.u16(record) == second:
                    return self.i16(record + 2)
            return None
        row = self.glyph_class(at + self.u16(at + 8), first)
        column = self.glyph_class(at + self.u16(at + 10), second)
        return self.i16(at + 16 + 2 * (row * self.u16(at + 14) + column))

    def glyph_class(self, at, glyph):
        found = self.glyph_range(at, glyph)
        return found[1] if found else 0

    def glyph_range(self, at, glyph):
        """(first glyph, value) of the range that holds the glyph in a coverage or class table, or None."""
        if self.u16(at) != 2:
            raise ValueError("a coverage or class table not of format 2")
        for record in range(at + 4, at + 4 + 6 * self.u16(at + 2), 6):
            start, end, value = self.u16s(record, 3)
            if start <= glyph <= end:
                return start, value
        return None
