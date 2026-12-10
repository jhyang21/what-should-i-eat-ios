# Visual directions

Three directions for What Should I Eat?, each on the same four screens in
light and dark. Open `index.html` from disk to compare them.

| Folder | Direction |
|---|---|
| `a/` | Plateful: drawn dish glyphs, Bricolage Grotesque, saffron |
| `b/` | Specials Board: dish names as type on cuisine colors, Archivo |
| `c/` | Golden Hour: photos, system font with Instrument Serif, aubergine |

Each folder holds `tokens.json` (the source), `tokens.css` and `contrast.md`
(both generated), and `index.html` (board, imagery study, reveal demo).

## Build and render

```sh
npm install                      # Playwright, once
npx playwright install chromium  # once
node build.mjs                   # tokens.json -> tokens.css + contrast.md; fails on a contrast miss
node render.mjs [a b c]          # build, then PNGs into out/
```

`out/<id>-board.png` is the full board. `out/<id>/` holds each screen at 2x,
the reveal at 120, 320, 520, 760 and 1400 ms, and the Reduce Motion end
state. `out/compare.png` is the comparison page.

Fonts, photos and licences: `CREDITS.md`.
