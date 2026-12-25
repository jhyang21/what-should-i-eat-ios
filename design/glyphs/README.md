# Dish glyphs

Every dish in the app is drawn, not photographed: a cuisine-colored
**placemat**, a **vessel** (bowl, plate, taco, cup...), and up to three
**toppings** set into the vessel. 21 vessels and 82 toppings cover the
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
| `glyphs.json` | The index the app reads: vessels (name, fills, files, slots) and toppings (name, group, file). |
| `map.schema.json` | JSON Schema (2020-12) for one dish map. Checks the fill against the vessel. |
| `examples.json` | 20 dishes across 18 cuisines; the build fails if any is invalid. For the gallery and the contact sheet; a catalogue dish never uses them. |
| `dish-art.json` | The data of the rule that draws every catalogue dish (Dish art). Hand-written. |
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
slots are `top`, `garnish`, `bottom`. A boba drink has its pearls in the
fill, at the bottom of the cup; the `boba` topping is for bowls.

## Vessels

| Vessel | Fills (first is the default) |
|---|---|
| `rice_plate` | white, fried, yellow |
| `plate` | plain |
| `rice_bowl` | white |
| `bowl` | plain |
| `noodle_soup_bowl` | rich, clear, red, creamy, curry |
| `soup_bowl` | clear, red, creamy, curry, green, brown |
| `noodle_plate` | wheat, rice, pasta, red, brown |
| `wrap` | flour |
| `taco` | corn, flour |
| `roll` | nori |
| `sandwich` | roll |
| `burger` | sesame, plant |
| `slice` | red, plain |
| `board` | wood |
| `skewer` | plain |
| `steamer` | dumpling, bao |
| `salad_bowl` | greens |
| `flatbread` | injera, naan, pupusa, toast, pancake |
| `pastry` | empanada, flan, round, pie, cookie, pudding, churro, cannoli, truffle |
| `cup` | milk_tea, coffee, matcha, mango, milk, ube, ice, tea, red, milk_boba, fruit_boba |
| `mug` | clear, coffee, milky |

Which dish gets which fill is in `dish-art.json`, not here.

## Dish art

Every catalogue dish has a map. `scripts/gen_dish_art.py` writes them all to
WSIEDesign's `Resources/DishArt.json`, and the app reads a dish's map with
`WSIEDishArtMap.art(forDish:)`. One rule draws them all from the dish's
ingredients. **No dish has a map of its own**: to change a picture, change a
row, which changes every dish like it. The rule is in the script, its data in
`dish-art.json`; Swift holds none. Run the script after a catalogue or glyph
change; the design lint (`scripts/lint_design.py`) fails while the file is
stale or a check breaks.

**The base** (vessel and fill). `bases` is an ordered list. A row takes a dish
when the dish has the row's format, one ingredient or more of every group in
`shows`, and meets the row's `when`. The first row that does wins. If none
does, the dish gets its format's vessel in `fallbacks`, which shows no food;
a format not listed there gets the empty plate.

**The toppings.** Each ingredient the base does not already show looks up its
topping. `cases` come first (an egg is fried in one dish and boiled in
another: the first case that holds decides). A case with no topping says the
food is in the dish but not in sight: yogurt that marinates a meat, cream
cheese baked into a cake. Then come `toppings`, where `draws` lists the foods
the glyph was drawn for and `likeness` the near kinds it may stand for
(DesignDoc.md, Accepted likenesses). A base row may list its own near kinds in
`likeness`; they are foods in its `shows`. A filling out of sight goes in the
row's `when.holds`, not in `shows`, so a topping can still draw it. A base
with `tints` only colors the food (a coconut soup), so its ingredients may
still be drawn. Toppings then go by rank until the vessel's slots are full,
and by recipe order within a rank:

1. `named`: a word of the ingredient or the topping is in the dish's name
   (`notNames` lists words that are no food, such as "hot").
2. `main`: what the dish is about, such as meat, tofu, beans.
3. `part`: vegetables, cheese, sides.
4. `garnish`: herbs, sauces, seeds. A dish shows at most `maxGarnishes`, not
   counting one its name asks for.
5. `filler`: onion, which is in so many dishes that it says little. It counts
   as a garnish.

`"sauce": true` on a topping row marks a drizzle, dollop or dip that is not
food on its own: on an empty vessel it needs other food (the Bare check).

An ingredient the diner can leave out (`adaptable`, `remove`) is never drawn,
by a topping or a base.
A course in `courseToppings` shows only the toppings listed there: a drink
gets its lime, not its milk. The placemat is the dish's first cuisine.

**Conditions** (`when`, in `bases` and `cases`; all must hold):

| Condition | Holds when |
|---|---|
| `courses`, `formats` | the dish's course or format is in the list |
| `minTemp`, `maxTemp` | the attribute `temp` is at least, or at most, the number |
| `firstProtein`, `protein` | the dish's first protein, or any of them, is the one named |
| `holds` | the dish has an ingredient of every group that a diner cannot leave out |
| `lacks` | the dish has no ingredient of the list |
| `named` | a word in `nameWords` for this row's vessel is in the dish's name |
| `noOtherMain` | the dish has no ingredient in a `main` topping row |

`@rice` in a list stands for the set `rice` in `sets`.

**An ingredient no picture shows** is in one of two lists. `undrawn`: a diner
would see it, but the set has no glyph for it yet; to add the glyph, move the
food to a row. `unseen`: it dissolves or is too small to see, such as stock,
oil or a spice.

**The seven checks.** Each reads the finished maps and has a planted fault in
`scripts/tests/test_gen_dish_art.py`.

| Check | Fails when |
|---|---|
| Bare | a dish shows no food, or an empty vessel holds only toppings marked `sauce` |
| Base | a vessel shows food the dish lacks; a group in `shows` holds a `main` food beside a food its topping does not draw, which would hide the meat of a filled pastry (a base with `tints` is exempt) |
| Trace | a topping draws none of the dish's ingredients |
| Class | a fill or topping depicts a class that one of the dish's claims excludes; `fillClasses` or `depicts` differs from the classes its foods share; a likeness lacks a class the drawn foods share |
| Coverage | an ingredient a dish uses is in no row and no list, or in two |
| Dead data | a fill or topping no dish shows, a base row or case no dish gets, a set no row uses, an unknown name, a case with only one of topping and rank, a base row's likeness that is not in its `shows` |
| Placeholder | a dish's picture is the empty plate (`noDish`), or a base row says that plate shows food |

The Class check reads what the foods of a row have in common, near kinds left
out. `cup.milk` and `mug.milky` are drawn for dairy and soy milk, so they
depict no class. The catalogue's `excludesTogether` pairs (kosher's meat with
dairy) are not checked.

What the checks cannot see, so a person looks at the contact sheet: whether a
glyph looks like the foods its row lists (Trace believes the row), and whether
a food that has a row in one format is missing in another (Coverage asks for
one row anywhere). A lone garnish passes Bare.

## Toppings

82 toppings in 9 groups. Names are plain food words.

- **protein** (25): ground_beef, chicken_pieces, fried_chicken, beef_slices,
  beef_chunks, chashu, pulled_pork, bacon, sausage, lamb_chunks, meatballs,
  shrimp, fish_fillet, salmon, tuna, calamari, tofu_cubes, fried_tofu,
  fried_egg, soft_egg, beans, chickpeas, lentils, clams, claw
- **bread** (2): fritter, rice_balls
- **garnish** (12): basil, cilantro, mint, scallion, chili_slices,
  dried_chili, lime, lemon, nori, sesame, peanuts, tree_nuts
- **vegetable** (22): tomato, cucumber, carrot, bean_sprouts, lettuce,
  cabbage_slaw, avocado, red_onion, corn, potato, peppers, pickled_radish,
  peas, cooked_greens, green_beans, broccoli, cauliflower, eggplant, squash,
  mushroom, kimchi, olives
- **side** (3): fries, chips, plantain
- **fruit** (4): mango, banana, citrus, berries
- **dairy** (3): cheese_shreds, melted_cheese, feta
- **sauce** (7): sour_cream, salsa, white_drizzle, red_drizzle, brown_drizzle,
  gravy, spread
- **sweet** (4): chocolate, whipped_cream, ice_cream, boba

`glyphs.json` is the full, exact list.

## Style rules (for new glyphs)

The grammar, so a new piece sits with the old ones:

- Round line caps and joins. Vessel strokes are 2.2 to 6 units (the mug's
  handle is 9), their detail 1.4 to 3.
- A topping is three to six repeated pieces, or one bold shape, and fills
  about 20 units each way from the centre of its box.
- Flat fills from `glyphInk` only. One shade step for form (a darker side, a
  lighter top) and one highlight (`opacity` .5 to .7), no gradients, no
  outlines for their own sake. A vessel's shadow is `ink` at `opacity` .13,
  through `shadow()`.
- A thin `chinaDeep` edge only where the food would vanish on white rice or
  china: egg white, feta, sour cream, whipped cream, buns.
- Dark toppings get a light rim instead (next section). Don't draw it by hand;
  add the topping to `RIMMED` in `build.mjs`.
- No shape thinner than 2.5 grid units in a topping box (about 0.6 pt when the
  glyph is 44 pt); it would be invisible. A fold, vein or edge line inside a
  shape may be 1.4 or more: it shows at 120 pt, and the shape must read
  without it.
- Bold, known silhouettes over accuracy. A topping should read as its color
  and shape at 15 pt; the vessel's outline carries the dish at 44 pt.
- Glyph inks are the same in light and dark mode. Only the placemat changes.
- If a new topping needs a color, add it to `glyphInk` in `tokens.json`.

## Dark toppings: the light rim

Glyph inks are fixed, but the surfaces under a topping are not all light:
brown soup, coffee, red sauce, ube and every dark-mode placemat are dark.
Dark toppings (beans, nori, chocolate, boba, olives, beef, dried chili and
others, 25 in all; `rim: true` in `glyphs.json`) are drawn over a copy of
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
