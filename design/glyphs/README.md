# Dish glyphs

Every dish in the app is drawn, not photographed: a cuisine-colored
**placemat**, a **vessel** (bowl, plate, taco, cup...), and up to three
**toppings** set into the vessel. 18 vessels and 68 toppings cover the
catalogue. One dish map is four small fields:

```json
{ "vessel": "noodle_soup_bowl", "fill": "clear", "toppings": ["beef_slices", "bean_sprouts", "lime"], "placemat": "vietnamese" }
```

`map.schema.json` is the contract; `examples.json` has 20 worked maps.
Every catalogue dish gets one (Dish art, below).

## Files

| Path | What |
|---|---|
| `build.mjs` | The only source. Draws every SVG, writes everything below. `node design/glyphs/build.mjs`; `--check` fails if anything is stale. No dependencies. |
| `vessels/<id>.<fill>.back.svg` | Vessel layer under the toppings, one per fill. 200 x 200 viewBox. |
| `vessels/<id>.<fill>.front.svg` | Vessel layer over the toppings (bowl lip, bun top, taco shell). Only for vessels that have one. |
| `toppings/<id>.svg` | One topping in its own 48 x 48 box, viewBox `-24 -24 48 48`. |
| `glyphs.json` | The index the app reads: vessels (name, formats, fills, files, slots) and toppings (name, group, file). |
| `map.schema.json` | JSON Schema (2020-12) for one dish map. Checks the fill against the vessel. |
| `examples.json` | 20 dishes across 18 cuisines; the build fails if any is invalid. An `id` makes the map that catalogue dish's art. |
| `dish-art.json` | The rules that draw a dish with no hand map (Dish art). Hand-written. |
| `edge-check.mjs` | Checks toppings stay visible on dark fills (see Dark toppings). |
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

| Vessel | Fills (first is the default) | Catalogue match |
|---|---|---|
| `rice_plate` | white, fried, yellow | rice, plate |
| `plate` | plain | plate |
| `rice_bowl` | white, fried, yellow | bowl, rice |
| `noodle_soup_bowl` | rich, clear, red, creamy, curry, green | noodle_soup |
| `soup_bowl` | rich, clear, red, creamy, curry, green, brown | soup |
| `noodle_plate` | wheat, rice, pasta, red, brown | noodles |
| `wrap` | flour | handheld |
| `taco` | corn, flour | handheld |
| `sandwich` | roll | handheld, bread |
| `burger` | sesame, plain | handheld |
| `slice` | red, white | handheld, bread, plate |
| `board` | wood | shareable |
| `skewer` | plain | shareable, plate |
| `steamer` | dumpling, bao | shareable |
| `salad_bowl` | greens | salad |
| `flatbread` | injera, naan, pupusa | bread, plate |
| `pastry` | empanada, bun, flan | pastry |
| `cup` | milk_tea, coffee, matcha, mango, ube, ice | course `drink`; course `dessert` with `temp` 0 |

## Dish art

Every catalogue dish has a map. `scripts/gen_dish_art.py` writes them all to
WSIEDesign's `Resources/DishArt.json`, and the app reads a dish's map with
`WSIEDishArtMap.art(forDish:)`. The rules live only in the script and
`dish-art.json`; Swift holds none. Run the script after a catalogue or glyph
change; the design lint (`scripts/lint_design.py`) fails while the file is
stale or a dish has no map.

A dish's map is its **hand map** if an example in `build.mjs` carries its
`id`. Otherwise the rules give one, and stay shallow: no research per dish.

The vessel, first rule that matches:

1. Course `drink` (`cupCourses`): `cup`.
2. Course `dessert` with attribute `temp` 0 (`cupFrozenDessert`: halo-halo,
   shave ice): `cup`.
3. A whole word of the dish's name in `nameWords`, if that vessel lists the
   dish's format: a Cheeseburger (`handheld`) gets `burger`, not the
   handheld default; a Margherita pizza (`plate`) gets `slice`. The format
   guard keeps a taco salad out of a taco shell. Two words that give
   different vessels fail the check; give that dish a hand map.
4. The dish's `format`: the first vessel in the table above whose **first**
   format it is. Table order breaks ties, so `wrap` stands before `taco`
   (rolls, tamales and spring rolls read better as a wrap than a shell) and
   `board` before `skewer` (most shareables are not on sticks).

No vessel is an error, not a fallback: give the dish a hand map or give a
vessel that format first.

The rest: the vessel's first fill; one topping, the first entry of the
dish's first protein's row in `proteins` (none for `none`, and none for
desserts and drinks, `noToppingCourses`, where a protein is a custard's egg,
not a garnish); the dish's first cuisine as placemat.

**Art never shows a protein the dish lacks.** Each `proteins` row lists the
toppings that may stand for that protein. A map that draws a topping in the
`protein` group must find it in the row of one of the dish's own proteins, or
the check fails. Every `protein` topping must sit in some row, and every
catalogue protein needs a row.

**Nor anything a diet claim rules out.** `toppingClasses` gives the
allergen class (the catalogue's `allergenClasses`) of each topping outside
the `protein` group that stands for one: cheese for dairy, peanuts, sesame.
A map fails if one of its toppings has a class that a restriction the dish
claims excludes, so no dairy-free or vegan dish shows cheese. The catalogue's
`excludesTogether` pairs (kosher's meat with dairy) are not checked.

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
- Dark toppings get a light rim instead (next section). Don't draw it by hand;
  add the topping to `RIMMED` in `build.mjs`.
- Nothing thinner than 2.5 grid units in a topping box (about 0.6 pt when the
  glyph is 44 pt). Detail below that is invisible; leave it out.
- Bold, known silhouettes over accuracy. A topping should read as its color
  and shape at 15 pt; the vessel's outline carries the dish at 44 pt.
- Glyph inks are the same in light and dark mode. Only the placemat changes.
- If a new topping needs a color, add it to `glyphInk` in `tokens.json`.

## Dark toppings: the light rim

Glyph inks are fixed, but the surfaces under a topping are not all light:
brown soup, coffee, red sauce, ube and every dark-mode placemat are dark.
Dark toppings (beans, nori, chocolate, boba, olives, beef, dried chili and
others, 24 in all; `rim: true` in `glyphs.json`) are drawn over a copy of
themselves in `chinaShade`, widened 1.2 units on each side. On light fills
the rim disappears into the fill and the dark body does the work; on dark
fills the rim does.

`node design/glyphs/edge-check.mjs` measures this. It samples the colors
under every slot of every vessel fill (on the darkest and lightest dark-mode
placemats), then checks each topping's outline against them at 3:1. It
fails when a topping without a rim is lost on the darkest dark-mode
placemat, or when a rimmed topping is lost on any dark fill. Mid-tone
toppings on mid-tone fills (pork on brown soup, chili on red sauce) are
listed with `--verbose` but allowed: 3:1 there would need an outline on
every topping, which turns the set into stickers. Hue and the dish name
carry those.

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
Vector Data" on (see `docs/compile-risk.md`, "Glyph SVGs"). Draw a dish as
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
- Dark toppings nearly vanished on dark fills and dark-mode placemats; they
  now carry the light rim above.

Known limits: sesame and peanuts read only as speckle below about 60 pt, by
design. The four bowl-based vessels share a silhouette; the fill color,
toppings and placemat tell them apart, and the name always sits beside the
glyph.
