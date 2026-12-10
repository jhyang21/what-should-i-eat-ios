# Credits and licences

Everything in `design/directions/` is either made for this repo or licensed for
redistribution. Sources below.

## Fonts

All from the Google Fonts repository (`github.com/google/fonts`, `ofl/`
folder), under the SIL Open Font License 1.1. Each licence text sits next to
its font in `fonts/`.

| File | Family | Used by | Upstream | Licence |
|---|---|---|---|---|
| `BricolageGrotesque.ttf` | Bricolage Grotesque (variable) | A · Plateful | github.com/ateliertriay/bricolage | OFL 1.1 (`OFL-BricolageGrotesque.txt`) |
| `Archivo.ttf` | Archivo (variable, width and weight) | B · Specials Board | github.com/Omnibus-Type/Archivo | OFL 1.1 (`OFL-Archivo.txt`) |
| `InstrumentSerif-Regular.ttf`, `InstrumentSerif-Italic.ttf` | Instrument Serif | C · Golden Hour (dish names) | github.com/Instrument/instrument-serif | OFL 1.1 (`OFL-InstrumentSerif.txt`) |
| `Inter.ttf` | Inter (variable) | Board captions; C mockups as a stand-in for SF Pro | github.com/rsms/inter | OFL 1.1 (`OFL-Inter.txt`) |

Direction C uses the iOS system font (SF Pro) in the app. SF Pro may not be
redistributed, so the mockups draw that text in Inter. Inter is not shipped
in the app for C.

## Photos (direction C only)

The photo files were removed from the repo after direction A was picked.
They still appear in `out/c-board.png` and `out/compare.png`, so the
credits below stay.

Six photos from Wikimedia Commons, all released under CC0 1.0 (public domain
dedication). Resized to 960 px wide; no other edits in the files. The grade
seen in the mockups is a CSS filter. Machine-readable copy:
`c/photo-sources.json`.

| File | Commons title | Author | Page |
|---|---|---|---|
| `c/photos/hero-krapao.jpg` | Kao Rad Pad Kra-pao with chicken and fried egg - Unithai 2025-07-30 | Andy Li | https://commons.wikimedia.org/wiki/File:Kao_Rad_Pad_Kra-pao_with_chicken_and_fried_egg_-_Unithai_2025-07-30.jpg |
| `c/photos/alt-pho.jpg` | Beef Pho (M) - Milk No Sugar | Andy Li | https://commons.wikimedia.org/wiki/File:Beef_Pho_(M)_-_Milk_No_Sugar.jpg |
| `c/photos/alt-bibimbap.jpg` | Beef Bibimbap - SAERO 2025-11-06 | Andy Li | https://commons.wikimedia.org/wiki/File:Beef_Bibimbap_-_SAERO_2025-11-06.jpg |
| `c/photos/alt-tacos.jpg` | Valentines's Day is for Shrimp Tacos! | Alan Levine | https://commons.wikimedia.org/wiki/File:Valentines%27s_Day_is_for_Shrimp_Tacos!.jpg |
| `c/photos/q-noodles.jpg` | Prawn Stir Fry Egg Noodles with Dark Soy sauce - Tookta's Thai Food | Andy Li | https://commons.wikimedia.org/wiki/File:Prawn_Stir_Fry_Egg_Noodles_with_Dark_Soy_sauce_-_Tookta%27s_Thai_Food.jpg |
| `c/photos/q-rice.jpg` | Chicken fried rice - Stir Fry by CK 2023-12-02 | Andy Li | https://commons.wikimedia.org/wiki/File:Chicken_fried_rice_-_Stir_Fry_by_CK_2023-12-02.jpg |

CC0 needs no credit; it is given here as a courtesy.

## Made for this repo

- Dish glyphs (`a/glyphs.js`), icons (`shared/frame.js`) and the placeholder
  map (`shared/map.js`): drawn in code for these mockups.
- Phone frame, status bar and Dynamic Island: plain shapes, not Apple artwork.

## Not included

- **Yelp.** No Yelp logo, star images or data are in this folder. The dashed
  boxes mark where Yelp's own artwork goes; Yelp's display rules require it.
  Place names, ratings and review counts are made up.
- **Maps.** The maps are drawn placeholders. The app uses an Apple map.
