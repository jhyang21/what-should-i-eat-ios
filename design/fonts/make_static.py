"""Cut the static Bricolage Grotesque faces the app bundles from the OFL variable font.

Run once, when the source font or the face list changes:

    pip install fonttools
    python design/fonts/make_static.py

Reads design/directions/fonts/BricolageGrotesque.ttf (Google Fonts, OFL 1.1, no
Reserved Font Name) and writes one TTF per face into design/fonts/. Static faces
keep Font.custom name matching simple: each file has exactly one PostScript name.
"""

from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

HERE = Path(__file__).resolve().parent
SOURCE = HERE.parent / "directions" / "fonts" / "BricolageGrotesque.ttf"

# PostScript name, typographic family, style, optical size, weight axis, usWeightClass
FACES = [
    ("BricolageGrotesque-Regular", "Bricolage Grotesque", "Regular", 14, 400, 400),
    ("BricolageGrotesque-Medium", "Bricolage Grotesque", "Medium", 14, 500, 500),
    ("BricolageGrotesque-Bold", "Bricolage Grotesque", "Bold", 14, 700, 700),
    ("BricolageGrotesqueDisplay-Bold", "Bricolage Grotesque Display", "Bold", 36, 750, 700),
]

KEEP_NAME_IDS = {0, 5, 7, 8, 9, 11, 12, 13, 14}


def cut(ps, family, style, opsz, wght, weight_class):
    font = instancer.instantiateVariableFont(
        TTFont(SOURCE), {"opsz": opsz, "wght": wght, "wdth": 100}
    )
    if "STAT" in font:
        del font["STAT"]
    names = font["name"]
    names.names = [r for r in names.names if r.nameID in KEEP_NAME_IDS]
    ribbi = style in ("Regular", "Bold")
    legacy_family = family if ribbi else f"{family} {style}"
    legacy_style = style if ribbi else "Regular"
    for name_id, value in [
        (1, legacy_family),
        (2, legacy_style),
        (3, f"{ps};static cut opsz {opsz} wght {wght} wdth 100"),
        (4, f"{family} {style}"),
        (6, ps),
        (16, family),
        (17, style),
    ]:
        names.setName(value, name_id, 3, 1, 0x409)
    os2 = font["OS/2"]
    os2.usWeightClass = weight_class
    bold = style == "Bold"
    # fsSelection: bit 0 italic, bit 5 bold, bit 6 regular
    os2.fsSelection = (os2.fsSelection & ~0b1100001) | (0b100000 if bold else 0b1000000)
    font["head"].macStyle = 1 if bold else 0
    out = HERE / f"{ps}.ttf"
    font.save(out)
    check = TTFont(out)
    assert check["name"].getDebugName(6) == ps and "fvar" not in check
    print(f"{out.name}: {ps}, weight {weight_class}, {out.stat().st_size // 1024} KB")


if __name__ == "__main__":
    for face in FACES:
        cut(*face)
