# Dish glyphs

Every dish in the app is drawn, not photographed: a cuisine-colored
**placemat**, a **vessel** (bowl, plate, taco, cup...), and up to three
**toppings** set into the vessel. 18 vessels and 68 toppings cover the
catalogue. One dish map is four small fields:

```json
{ "vessel": "noodle_soup_bowl", "fill": "clear", "toppings": ["beef_slices", "bean_sprouts", "lime"], "placemat": "vietnamese" }
```

`map.schema.json` is the contract; `examples.json` has 20 worked maps.

## Files

| Path | What |
|---|---|
| `build.mjs` | The only source. Draws every SVG, writes everything below. `node design/glyphs/build.mjs`; `--check` fails if anything is stale. No dependencies. |
| `vessels/<id>.<fill>.back.svg` | Vessel layer under the toppings, one per fill. 200 x 200 viewBox. |
| `vessels/<id>.<fill>.front.svg` | Vessel layer over the toppings (bowl lip, bun top, taco shell). Only for vessels that have one. |
| `toppings/<id>.svg` | One topping in its own 48 x 48 box, viewBox `-24 -24 48 48`. |
| `glyphs.json` | The index the app reads: vessels (name, formats, fills, files, slots) and toppings (name, group, file). |
| `map.schema.json` | JSON Schema (2020-12) for one dish map. Checks the fill against the vessel. |
| `examples.json` | 20 dishes across 18 cuisines; the build fails if any is invalid. |
| `contact.html`, `render.mjs`, `contact-sheet.png` | The review sheet: dishes at 44 and 120 pt, every vessel fill, every topping, light above dark. `node design/glyphs/render.mjs` (needs `npm install` in `design/`). |

Inks come from `glyphInk` in `design/tokens.json`. Change a color there and
rebuild; never edit an SVG by hand.

## The grid

- Canvas 200 x 200. The placemat is a circle of radius 96 at (100, 100). The
  app draws it from the `placemat` token, not from an SVG, so it follows
  light and dark mode.
- Vessels sit low: most rest on a line near y = 150 with a soft shadow, and
  their food surface sits between y = 70 and y = 130.
- A topping is drawn in a 48 x 48 box centred on (0, 0). A vessel **slot**
  places that box: `x`, `y` (grid units), `scale` (1 = 48 units wide) and
  `rotation` (degrees). The app's transform for topping *i* is: translate to
  the slot, rotate, scale, all about the box centre.

## Draw order

1. Placemat circle (token color).
2. Vessel back for the chosen fill.
3. Toppings in map order: topping 0 in slot 0, 1 in slot 1, 2 in slot 2.
4. Vessel front, if the vessel has one.

The reveal animation plates in this order too (DesignDoc.md, Reveal), so
**list the main item first and the garnish last**. Each vessel names its slot
roles in `glyphs.json`; most are `main`, `side`, `garnish`. Two are
different: `rice_plate` slot 1 is `top` (the egg on the rice), and `cup`
slots are `top`, `garnish`, `bottom` (boba goes third).

## Vessels

| Vessel | Fills (first is the default) | Catalogue formats |
|---|---|---|
| `rice_plate` | white, fried, yellow | rice, plate |
| `plate` | plain | plate |
| `rice_bowl` | white, fried, yellow | bowl, rice |
| `noodle_soup_bowl` | rich, clear, red, creamy, curry, green | noodle_soup |
| `soup_bowl` | rich, clear, red, creamy, curry, green, brown | soup |
| `noodle_plate` | wheat, rice, pasta, red, brown | noodles |
| `taco` | corn, flour | handheld |
| `wrap` | flour | handheld |
| `sandwich` | roll | handheld, bread |
| `burger` | sesame, plain | handheld |
| `slice` | red, white | handheld, bread |
| `skewer` | plain | shareable, plate |
| `steamer` | dumpling, bao | shareable |
| `salad_bowl` | greens | salad |
| `flatbread` | injera, naan, pupusa | bread, plate |
| `pastry` | empanada, bun, flan | pastry |
| `cup` | milk_tea, coffee, matcha, mango, ube, ice | pastry (drinks and cold desserts) |
| `board` | wood | shareable |

A dish's catalogue `format` suggests the vessel; the map decides. Gumbo is a
`soup` and gets `soup_bowl` with the `brown` fill; a curry with naan is a
`soup_bowl` with the `curry` fill, not a flatbread.

## Toppings

68 toppings in eight groups. Names are plain food words so a catalogue author
can guess them.

- **protein** (24): minced_chicken, ground_beef, chicken_pieces, fried_chicken,
  beef_slices, beef_chunks, chashu, pulled_pork, bacon, sausage, lamb_chunks,
  meatballs, shrimp, fish_fillet, salmon, tuna, calamari, tofu_cubes,
  fried_tofu, fried_egg, soft_egg, falafel, beans, chickpeas
- **garnish** (11): basil, cilantro, mint, scallion, chili_slices, dried_chili,
  lime, lemon, nori, sesame, peanuts
- **vegetable** (13): tomato, cucumber, carrot, bean_sprouts, lettuce,
  cabbage_slaw, avocado, red_onion, corn, peas, mushroom, kimchi, olives
- **side** (2) and **fruit** (2): fries, plantain; mango, berries
- **dairy** (3): cheese_shreds, melted_cheese, feta
- **sauce** (9): sour_cream, guacamole, salsa, white_drizzle, red_drizzle,
  brown_drizzle, gravy, curry, stew
- **sweet** (4): chocolate, whipped_cream, ice_cream, boba

`glyphs.json` is the full, exact list.

## Style rules (for new glyphs)

- Flat fills from `glyphInk` only. One shade step for form (a darker side, a
  lighter top), no gradients, no outlines for their own sake.
- A thin `chinaDeep` edge only where the food would vanish on white rice or
  china: egg white, feta, sour cream, whipped cream, buns.
- Nothing thinner than 2.5 grid units in a topping box (about 0.6 pt when the
  glyph is 44 pt). Detail below that is invisible; leave it out.
- Bold, known silhouettes over accuracy. A topping should read as its color
  and shape at 15 pt; the vessel's outline carries the dish at 44 pt.
- Glyph inks are the same in light and dark mode. Only the placemat changes.
- If a new topping needs a color, add it to `glyphInk` in `tokens.json`.

## Sizes

| Where | Placemat diameter | Token |
|---|---|---|
| Reveal hero | 180 pt | `WSIESize.glyphHero` |
| Answer card | 148 pt | `WSIESize.glyphAnswer` |
| Alternative tile, place row | 64 pt | `WSIESize.glyphTile` |
| Inline (So far stickers, sheet titles) | 30 pt | `WSIESize.glyphInline` |

44 pt is the smallest size checked on the contact sheet. At 30 pt only the
vessel outline and placemat color are expected to read; the dish name is
always printed next to it.

## Building it in SwiftUI

Load `glyphs.json` once. Put the SVGs in an asset catalog with "Preserve
Vector Data" on (see `design/compile-risk-notes.md`, item 11). Draw a dish as
a `ZStack` in a square frame: `Circle().fill(WSIEPlacemat.color(forCuisine:))`,
the back image, each topping image sized to `side * 48 / 200 * slot.scale`,
rotated by `slot.rotation` and offset to `(slot.x - 100, slot.y - 100) * side / 200`,
then the front image. The glyph is decorative:
`.accessibilityHidden(true)`; the dish name beside it is the label.

## What the review found

I rendered the contact sheet in light and dark and fixed what read badly:

- The first taco (one wide shell with a rim) read as a bowl. It is now a pair
  of narrow shells, tilted apart, with a crust edge so the tortilla separates
  from the Mexican placemat.
- A slice of layer cake read as a burger. The `pastry` fill is now `flan`,
  which also fits more of the catalogue's cuisines.
- Sliced avocado read as leaves; it is now a half avocado with the pit.
- Two overlapping shrimp became a knot; it is now one shrimp.
- Sauce pools looked like rocks; they are now smoother and flattened.
- Fries ran together into a block; there are now four spaced sticks with a
  shaded side.

Known limits: sesame and peanuts read only as speckle below about 60 pt, by
design. The four bowl-based vessels share a silhouette; the fill color,
toppings and placemat tell them apart, and the name always sits beside the
glyph.
