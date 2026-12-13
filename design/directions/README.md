# Visual directions

Three directions for What Should I Eat?, each on the same four screens in
light and dark. Open `index.html` from disk to compare them.

**The owner picked A, Plateful, on 2026-12-10.** Its tokens now live in
`design/tokens.json` and the rules in `design/DesignDoc.md`; `a/` here is
the frozen mockup. Where the app departs from it (for example, the place
row's Directions is now an icon-only button), `DesignDoc.md` lists the
departure and wins. This folder is the record of the choice. To keep the
repo small, the single-screen PNGs for B and C, C's imagery study and C's
photos were removed; `out/a-board.png`, `out/b-board.png`,
`out/c-board.png` and `out/compare.png` remain, with A's screens and
imagery study. `c/index.html` no longer
shows its photos, and `node render.mjs c` will not work.

| Folder | Direction |
|---|---|
| `a/` | Plateful: drawn dish glyphs, Bricolage Grotesque, saffron |
| `b/` | Specials Board: dish names as type on cuisine colors, Archivo |
| `c/` | Golden Hour: photos, system font with Instrument Serif, aubergine |

Each folder holds `tokens.json` (the source), `tokens.css` and `contrast.md`
(both generated), and `index.html` (board, imagery study, reveal demo).

## Build and render

Run from `design/` (the Playwright install is shared with `design/glyphs/`):

```sh
npm install                      # Playwright, once
npx playwright install chromium  # once
npm run directions:build         # each tokens.json -> tokens.css + contrast.md; fails on a contrast miss
npm run directions:render -- a   # build, then PNGs into directions/out/
```

`out/<id>-board.png` is the full board. `out/<id>/` holds each screen at 2x,
the reveal at 120, 320, 520, 760 and 1400 ms, and the Reduce Motion end
state. `out/compare.png` is the comparison page.

Fonts, photos and licences: `CREDITS.md`.
