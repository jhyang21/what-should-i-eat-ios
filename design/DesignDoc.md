# Plateful: design rules

Direction A, "Plateful", picked by the owner on 2026-12-10. This file holds the
rules an engineer needs to build any screen without asking. The mockup it
came from is `design/directions/a/` (open `design/directions/index.html`);
where the two disagree, this file wins. Known departures: the place row's
Directions is an icon-only button at the trailing edge, not a labelled
button (section 2, Place row).

Source of truth: `design/tokens.json`. Generated Swift:
`Packages/WSIEKit/Sources/WSIEDesign/Tokens.generated.swift`, plus
`Packages/WSIEKit/Sources/TourAudit/AuditTokens.generated.swift` for the
tokens the screenshot tour's audit reads, and
`App/Assets.xcassets/LaunchBackground.colorset`, the `background` role the
launch screen shows before any Swift runs.

```
python scripts/gen_tokens.py           # regenerate Swift, the launch color and design/contrast.md
python scripts/gen_tokens.py --check   # CI: fail if any output is stale or a pair fails contrast
node design/glyphs/build.mjs [--check] # glyph SVGs, glyphs.json, map.schema.json
```

## 1. Tokens

Views use tokens only. No literal colors, sizes, durations or font names.

| Swift | What |
|---|---|
| `WSIEColor.*` | 22 color roles; each has a light and a dark value. |
| `WSIEPlacemat.color(forCuisine:)` | 24 cuisine colors plus `neutral` (fallback for unknown IDs). |
| `WSIEType.*` | 8 text styles (below). |
| `WSIESpace.*` | s1 4, s2 8, s3 12, s4 16, s5 20, s6 24, s8 32, s10 40, s12 48. `s6` is the screen margin. |
| `WSIERadius.*` | chip 22, button 22, card 26, tile 20, sheet 32. Use `.continuous` corners. |
| `WSIESize.*` | tap target, button and chip heights, edge widths, glyph sizes. |
| `WSIEShadow.*` | card, pressed, float, button. |
| `WSIEDuration.*`, `WSIESpring.*` | Motion (section 4). |
| `WSIEHapticEvent` | Haptics (section 5). |

A shadow goes on a surface's filled shape alone, right after its `.fill`.
On a view with content, each text, image and stroke inside casts its own
shadow on that surface; the map card did this (screenshots run 52202490380).
The design lint checks it.

The 24 placemat colors are new: the mockup tuned 8 by hand. All 24 come
from one OKLCH rule (hue 2 + 15k degrees for catalogue slot k, chroma 0.11,
lightness alternating between two steps so neighbours differ), so no
cuisine looks louder than another. The rule is in `tokens.json`. `gen_tokens.py`
fails if the placemat list and the catalogue's `cuisines` ever differ.

### Type

| Style | Face | Size / line | Anchored to | Use |
|---|---|---|---|---|
| `display` | Display Bold | 40 / 42 | largeTitle | Dish name on the reveal, "Hungry?" |
| `title` | Display Bold | 30 / 34 | title | Question text, screen titles |
| `headline` | Bold | 20 / 26 | title3 | Answer card labels, place names |
| `body` | Regular | 17 / 24 | body | The reason line, any reading text |
| `callout` | Medium | 15 / 20 | callout | Card subtext, chip labels, diet note |
| `footnote` | Medium | 13 / 18 | footnote | Distances, review counts, captions |
| `button` | Bold | 18 / 22 | headline | Primary and secondary buttons |
| `eyebrow` | Bold, caps | 13 / 16 | footnote | "THAI · RICE PLATE", "OR MAYBE" |

Each `WSIETextStyle` carries its face, size, `tracking`, `lineSpacing` and
`isUppercase`. Set type only with `.wsieText(_:)`, which applies all of
them plus Bold Text; a bold run inside a line uses `.wsieStressed(_:)`.
The design lint fails on any other `.font` outside `Typography.swift`.
Fonts are built with `Font.custom(_:size:relativeTo:)`, so every style
scales with Dynamic Type.

**Font.** Bricolage Grotesque, SIL Open Font License 1.1, no Reserved Font
Name. Files and licence are in `design/fonts/`. Four static faces are used:

| Face | PostScript name | Weight | Optical size |
|---|---|---|---|
| Regular | `BricolageGrotesque-Regular` | 400 | 14 |
| Medium | `BricolageGrotesque-Medium` | 500 | 14 |
| Bold | `BricolageGrotesque-Bold` | 700 | 14 |
| Display Bold | `BricolageGrotesqueDisplay-Bold` | 750 | 36 |

`design/fonts/make_static.py` cuts them from the Google Fonts variable file.
The app copies the four `.ttf` files into its bundle and lists them under
`UIAppFonts`. Ship `OFL.txt` with them and name the font on the
acknowledgements screen. A missing face falls back to the system font
without any error. The gallery's type page checks all four, and the tour
fails if one is missing.

## 2. Components

Every component lives in WSIEDesign and appears in the component gallery
tour with each state below, in light and dark, at default size and AX3.
Every tappable thing is at least `WSIESize.minTapTarget` (44 pt) in both
directions; grow the hit area with `.contentShape` when the drawing is
smaller.

**Press feedback (shared).** On touch down a card or button sinks
`WSIESpring.pressDepth` (2 pt) on the `press` spring and its shadow goes
from its resting style to `WSIEShadow.pressed`. On release it springs back.
Use one `ButtonStyle` for this; never animate press by hand in a feature.

### Primary button

The one "go" on a screen: "Just tell me" (the plate, below), "I'm having
this", Directions on the nearest place (icon only). Never two on one screen.
It carries the identifier `wsie.primary`, or `wsie.primary.<id>` given
`identifier:` (`WSIEPrimaryID`). The lint refuses `.accessibilityIdentifier`
or `.wsieIdentifier` chained onto the button, which would replace it, but not
one a helper modifier sets (`wsieGalleryPressed`). A UI test that finds a
primary by id builds it with `AuditPolicy.primaryID(_:)`, since it cannot
import WSIEDesign; the lint checks that the two prefixes match.

| State | Look |
|---|---|
| Rest | `accentFill`, `onAccent` label in `button` style, height `buttonHeight` (minimum, grows with text), radius `button`, `WSIEShadow.button`. Light mode adds a 2 pt `accentEdge` stroke inside the edge; the edge meets 3:1 against the page and against both fills, rest and pressed (`contrastEdges` in `tokens.json`). |
| Pressed | `accentFillPressed`, sinks 2 pt, `pressed` shadow. |
| Disabled | None: the style has no disabled look. Hide an action that cannot run; where a field blocks it, the field's own message says why, in 3 words or fewer. |
| Loading | Label stays; a small `ProgressView` tinted `onAccent` replaces the trailing icon. The button stays tappable only if a second tap is safe. |

**Secondary button.** `surface` fill, 1.5 pt `control` outline,
`textPrimary` label. Same sizes and press feedback. Quiet actions:
Directions on the 2nd and 3rd place, "Try again", "Type a place".

**Icon button.** A primary or secondary button that shows only a symbol,
44 pt minimum, with an accessibility label that names the target
("Directions to Thai Basil Kitchen"). Used where a row repeats one action
for each item: place rows.

**Icon menu.** `WSIEIconMenu`: a secondary icon button that opens a system
menu, labelled the same way ("More for Pho Saigon Noodle"). Its items are
plain system buttons; one that deletes takes the destructive role. The
tour checks it is a button that reads its label (`TourChecks.mealsParts`).
An entry with this menu, a saved meal or a history entry, is a
`WSIEMenuEntry`: the menu sits at the trailing edge of the heading, and at
accessibility sizes it comes last, after everything the entry holds, so it
never stands between a dish and its place (`TourChecks.mealsMenusFollowTheirEntry`).

**Text button.** `accentText` label, no fill. "Undo", "Not now".

**Top bar.** `WSIETopBar`: the text buttons at the top of a screen. One row,
the first button at the leading edge and the rest at the trailing edge, while
every label fits on one line. When they do not fit, the first takes its own
line and the rest wrap below it by whole buttons. The words, their order and
the 44 pt targets stay the same. It measures the labels instead of testing
the text size setting, so where the row gives way depends on the phone, the
words, the text size and Bold Text. A label wider than the screen would still
break; "Start over", "Meals" and "Settings" each fit the smallest iPhone at
AX5. Two text buttons never share a plain `HStack` (section 10).

### Chip

Refine choices ("Not this", "Lighter", "Cheaper", "Less spicy", "More like
this"; "Closer", "Cheaper", "Open now", "Another place").

| State | Look |
|---|---|
| Rest | `surface` fill, 1.5 pt `control` outline, `callout` label in `textPrimary`, height at least `chipHeight`, radius `chip`. A label that wraps gets `s2` above and below it; one line gets none, so its chip keeps its height. |
| Pressed | Sinks 2 pt. |
| Selected (toggle chips like "Open now") | `selected` fill, `onSelected` label, a leading checkmark. Never color alone. |
| Working | After a one-shot chip is tapped, its label stays and the result area shows the change; the chip does not spin. |

Chips sit in one horizontal scrolling row with `screenMargin` insets. At
accessibility sizes they wrap instead (section 6). A chip label never
breaks inside a word: when a chip is wider than the row, it takes the row
and its label wraps between words. `WSIEFlowLayout` holds this rule, so no
screen sets it; a chip group gets the whole row width, and anything beside
it goes above or below it at accessibility sizes. VoiceOver: each chip is
a button, except a toggle chip, which is a toggle: it carries the
`.isToggle` trait and says "On" or "Off" as its value (`WSIEChipState`),
so VoiceOver reads its state and that a tap changes it. XCUI reports the
trait as a switch (iOS 27.2, screenshots run 49464321026) or a toggle;
the tour checks the role, the value and a one-line chip's height on gallery-chips
(`TourChecks.toggleChips`).

**Tag.** `WSIETag(_:notApplied:)`: a short label on a place or a dish,
such as a source ("Apple Maps") or a diet or refine word. `footnote` in
`textPrimary` on a `surfaceSunken` capsule; not a button. With
`notApplied` it is struck through in `textSecondary` and the words are
VoiceOver's value, so the mark never comes without them (Copy, rule 5).
A word the user can take off is a `WSIERemovableTag`: the same tag, plain
or struck, with a cross (`WSIEIcon.dismiss`) after the word, the whole of
it a button at least `minTapTarget` tall. VoiceOver reads "Remove Open
now", then, when struck, "not applied to this search". Every refinement in
force gets one. A diet word's
tag is not a button, since the restrictions own it.

### Segmented control

`WSIESegmentedControl(selection:options:identifier:)`: two or three views
of one screen, such as Saved and History on Meals (section 3). It reads to
VoiceOver as the system segmented picker does.

| State | Look |
|---|---|
| Track | `surfaceSunken`, radius `button`, `s1` inside. |
| Rest | No fill; `callout` label in `textPrimary`. |
| Selected | `selected` fill, `onSelected` label and a leading checkmark, so color is never alone. The fill meets 3:1 against the track (`selected` on `surfaceSunken`). |
| Pressed | Sinks 2 pt. Under Reduce Motion an unselected segment takes the `surface` fill instead; a selected one keeps its fill, as a selected chip does. |

Each segment is a button at least 44 pt tall, `s2` from the next. In a
row every segment takes the widest one's width, so the segments sit side
by side only while the widest label fits its share on one line; when it
does not, they stack, each the full width, and a label wraps between
words, never truncates (`WSIESegmentLayout`). This is a fit rule, not
the size switch of section 6. Every segment keeps the checkmark's room
on both sides of its label, so labels sit centred and a tap never moves
the control between row and stack. A change of selection fades the
fill over `tap`.
VoiceOver: each segment is a button, with the selected trait on the
chosen one and its place, "1 of 2", as its value (`WSIESegmentState`).
The control's identifier is on the group and `<identifier>.<n>` on each
segment, counted from 1. A count other than two or three stops the app
(`WSIESegmentState.counts`). The tour checks each segment's role and
value and that only the chosen one is selected, on gallery-meals
(`TourChecks.mealsParts`).

### Answer card (question screen)

The either/or pair, e.g. "Noodles" vs "Rice". Two cards side by side,
each with a glyph at `glyphTile` and a `headline` label; no subline. An
option's `hint` is the VoiceOver hint only (Copy, rule 8). Below them:
"Either" as a secondary button. A second one, "Not sure", is
optional (`notSureTitle` and `onNotSure`, drawn only when both are set);
the Decide pair does not show it.

| State | Look |
|---|---|
| Rest | `surface`, radius `card`, `WSIEShadow.card`. |
| Pressed | Sinks 2 pt. |
| Picked | Lifts and leaves on the `choice` spring; the other card fades over `fade`. The answer flies into the "So far" row as a sticker on the `drop` spring. Haptic `answerPicked`. |
| Yes / no / not sure question | Same card shape, three full-width cards stacked. |
| Multi-choice question | Up to 6 cards in a 2-column grid; tapping toggles `selected` outline (2 pt `selected` stroke and a checkmark); a primary "Done" appears once one is chosen. |

**So far row.** The answers given, as small stickers (glyph at
`glyphInline` + label), not a bar or score. No heading on screen (Copy,
rule 4): its `label` ("So far") names the row to VoiceOver, read before
the stickers, and the row keeps one tap target's height with none. "Undo" (text button) takes the
last one back: the sticker drops out and the previous question returns.
Haptic `undo`.

### Dish plate (decide screen and reveal)

The empty plate on the decide screen is the "Just tell me" button: a
`neutral` placemat at `glyphHero` with an empty plate and the label "Just
tell me" under it, no caption (Copy, rule 2). It uses primary-button
semantics (VoiceOver: button, "Just tell me"). "Help me choose" sits under
it as a secondary button. The title carries the identifier `wsie.plate`
alone (`WSIEPlateID`), by which the tour accepts the contrast finding on it
(section 9); an identifier a caller sets names the button.

On the reveal the same spot shows the dish glyph at `glyphHero` (section
4). Glyph rules live in `design/glyphs/README.md`. The glyph is decorative
(`accessibilityHidden`); the dish name is the label.

**The picture is true.** One rule draws every dish from its ingredients; no
dish has a map of its own. The vessel and the toppings show only food the
typical recipe has, never a food the diner can leave out, and never a class
that one of the dish's diet claims excludes. A food with no drawing is left
out, not swapped for another, and so is one a diner would not see, such as
yogurt in a marinade. A sauce alone on an empty vessel is not a picture of a
dish. The fried or halved egg is the sign for "has egg": the catalogue does
not hold how the egg is cooked. The empty plate means "no dish", so no dish
looks like it.

**Accepted likenesses.** A drawing may stand for a near kind of the food it
was drawn for. A name with a dot is a vessel's fill: croissants, egg tarts
and beignets share one round pastry. The table is every likeness the data
declares; the names are catalogue ids. Foods that look the same at icon
size, such as a mussel and a clam, share a drawing without a line here. A
near kind must have every allergen and diet class that the drawn foods share
(the Class check), so a picture of meat, egg or dairy never stands for a
food without it. A script test holds the table to
`design/glyphs/dish-art.json`.

| Drawing | Also stands for |
|---|---|
| `chicken_pieces` | roast_duck |
| `beef_slices` | beef_heart, beef_tongue, beef_tripe |
| `beef_chunks` | veal |
| `lamb_chunks` | goat |
| `pulled_pork` | char_siu, chicharron, ground_pork, ham_hock, pork_ribs |
| `chashu` | cha_lua |
| `bacon` | ham, pancetta, serrano_ham |
| `sausage` | pepperoni, spam |
| `calamari` | octopus |
| `fish_fillet` | yellowtail |
| `claw` | imitation_crab |
| `clams` | oyster |
| `fried_tofu` | yuba |
| `soft_egg` | century_egg |
| `beans` | anko, red_bean_paste, urad_dal |
| `chickpeas` | butter_bean, fava_bean, soybean |
| `peas` | mung_bean |
| `fritter` | youtiao |
| `potato` | taro |
| `cooked_greens` | grape_leaves |
| `green_beans` | okra |
| `cucumber` | zucchini |
| `avocado` | guacamole |
| `fries` | tater_tots, yuca |
| `chips` | fried_pita, puri, saltine_cracker |
| `mango` | green_papaya, jackfruit, melon, peach, pineapple |
| `berries` | grape |
| `feta` | halloumi, paneer |
| `salsa` | marinara |
| `chocolate` | chocolate_sprinkles, hazelnut_spread |
| `red_onion` | shallot |
| `olives` | caper |
| `sour_cream` | cream_cheese, mascarpone, ricotta |
| `basil` | curry_leaf |
| `cilantro` | dill |
| `chili_slices` | scotch_bonnet |
| `nori` | seaweed_salad, wakame |
| `sandwich.roll` | bagel, bao_bun, biscuit, english_muffin, sourdough, white_bread |
| `wrap.flour` | bara, egg_roll_wrapper, lumpia_wrapper, pita, spring_roll_wrapper |
| `flatbread.toast` | english_muffin |
| `flatbread.pancake` | crepe, waffle_batter |
| `flatbread.pupusa` | dosa_batter, idli_batter |
| `pastry.round` | bagel, cornbread, cornmeal, croissant, pizza_dough, tapioca, biscuit, wheat_flour |
| `pastry.pie` | cake_batter, kataifi, ladyfinger |
| `cup.coffee` | chocolate_syrup, cola |

### Answer card (reveal screen)

Top to bottom: glyph, eyebrow (`CUISINE · FORMAT`), dish name (`display`),
the native name if any (`callout`, `textSecondary`), the reason line
(`body`), the diet note, the refine chips, "Or maybe" alternatives, then
"I'm having this". On small phones the content scrolls; the primary button
stays pinned to the bottom safe area on a `background` bar with a hairline
above it. Content that scrolls under the bar is on screen but covered, so
`WSIEPinnedActionLayout` tells its content where the bar starts
(`wsiePinnedBarTop`, a y in `.global` coordinates; nil at accessibility
sizes, where the action scrolls; `-infinity` until the bar is first
measured, so nothing counts as seen before then). A feature that counts
a tile as seen measures the part above the bar, never the tile's whole
frame: `WSIEPinnedBar.isSeen(_:barTop:)` is true when at least half of it
shows (`uncovered(_:barTop:)`), the same half as
`onScrollVisibilityChange`'s default threshold.

| State | Look |
|---|---|
| Revealed | As above. |
| Refining | After a dish chip, the new dish replays a short reveal (layers only, no placemat grow); the old dish fades. "Undo" appears in the So far row. |
| No dish fits | Empty state (below): "Nothing fits." with "Undo" and "Edit restrictions". When restrictions alone pass no dish, "Nothing fits your restrictions." with "Edit" opens the Restrictions sheet, and a save rebuilds the session. There is no chip that ignores a restriction for one session: one tap by mistake would break a diet rule (`docs/app-spec.md`, D10). |

### Alternative tile

Three tiles under "Or maybe": glyph at `glyphTile`, dish name (`callout`,
`textPrimary`), cuisine (`footnote`, `textSecondary`). The third is the
wildcard and says "Wildcard" in its eyebrow instead of the cuisine. `surface`,
radius `tile`, card shadow. Tap swaps it with the main dish (replays the
reveal, haptic `dishRevealed`). VoiceOver: "Beef pho, Vietnamese. Swap."
Tiles side by side are one width and as tall as the tallest, their words at
the top (`WSIEEqualColumns`). They become rows across the page at
accessibility sizes, and at any size where one syllable is wider than its
tile. `WSIEAlternativeTiles` is the one place that lays them out; the tour
measures the heights (`TourChecks.alternativesLineUp`).
Two tiles may show one cuisine, so each cuisine line's identifier is
`alternative.detail.<dish id>` (section 9, shared keys).

### Place row (nearby sheet)

Map on top, places in a sheet below; up to 3 rows, numbered to match their
map pins. Each row: number badge, place name (`headline`), one meta line
(`footnote`: distance · walk or drive time · price), and at the trailing
edge the bookmark (when the place can be saved) and an icon-only Directions
button (the standard directions symbol, 44 pt minimum, labelled "Directions
to <place name>"); then, below all of these and across the whole row, the
rating line. The nearest row's Directions is primary; others are secondary.
The number is the place's map pin number; where no map shows (Meals) there
is no pin, so the row has no number (`number: nil`) and the name takes the
badge's width; a row with no route to give has no Directions (`directions:
nil`), and a place with no figure to show has no meta line (`meta: []`).

Every row in a list has this one layout at every size, so the name column
keeps its width. At accessibility sizes the row stacks: the badge, then the
name and meta at the row's full width, then the bookmark and Directions
side by side, then the rating line (a trailing button column left the name
a third of the row at AX3 and broke it inside words; blind review of PR 3,
M3). The name has no line limit at any text size: it is what a person looks
for on the street, so it wraps to as many lines as it needs and never
truncates or scales down. The design lint refuses a line limit on it, and
the tour measures a long one (`TourChecks.longNamesShowWhole`). A place
name is data we do not control, so it has no syllables to break at (section
6): a word wider than the full row may break after any letter.

The meta line joins its facts in one place, `WSIEMetaLine`. At default
sizes a dot stands between two facts and stays with the second, so no line
ends in a dot; the line wraps to two at most, then ends in an ellipsis,
and VoiceOver reads it whole. At accessibility sizes each fact has its own
line, with no dot and no limit. A figure never splits from its unit
(section 6).

VoiceOver reads the number badge, then the name, so a listener can match a
row to its pin. The badge is not hidden: a hidden number is text with no
element, and the element-detection audit fails it once a list reaches two
digits (screenshots run 48873441880). The badge is never narrower than it is
tall (`WSIEAtLeastSquare`; the tour measures it), so it is a circle at one
digit at every text size. Past that it is a capsule, padded by `s2` on each
side, so a two-digit number at AX3 stays inside its fill. The map pin is
the same badge with a ring.

| State | Look |
|---|---|
| Rest | As above. |
| Open now / closed | "Closed now" in `caution` text with an icon, never red alone. |
| Loading | Three skeleton rows in `skeleton`, no shimmer (static). `skeleton` is checked at 1.25:1 against the page and the card in both modes, so the rows show in dark mode. |
| Saved | Save toggles a bookmark icon; haptic `save`. |

**Rating line, Yelp source** (Yelp display rules). Features show it only
through `WSIEYelpAttribution`, in one of two forms and no others: the full
line, `init(rating:reviewCount:business:)`, with stars, count and logo
together; and the link-only form, `init(business:linkTitle:)`, the logo
and a "View on Yelp" link, for a place Yelp gives without a rating or a
review count. A saved Yelp meal whose lookup fails, or that Yelp no longer
lists, shows a dish-only row and no Yelp line (app-spec 6.3, D9): it keeps
only the place's id, and no Yelp link is built from an id. `reviewCount`
is the number alone; the component writes the words (`WSIEReviewCopy`), so
no caller words a count of one wrong. Neither form shows stars without a
count or a count without stars. `WSIEYelpStars` and `WSIEYelpLogo` are
internal to
WSIEDesign on purpose, so no feature builds a part on its own; the
compiler is the check. To observe a tap on
either link, a feature puts `.environment(\.openURL, …)` on the whole
attribution.

- Yelp star image for the rating (Yelp's own artwork, from the asset
  catalog, chosen by the rating in half steps). Never draw our own stars.
  `WSIEYelpStars(rating:)` rounds a rating between steps down, so the
  image never shows more than Yelp gave, and VoiceOver reads the rating
  itself: "Rated 4.3 of 5 on Yelp".
- Review count as text: "128 reviews", "1 review"; the figure never splits
  from its noun (section 6).
- The Yelp logo (Yelp's artwork, `WSIEYelpLogo`) on the line below. Stars
  and logo are `providerArtHeight` (20 pt) tall, the height of Yelp's medium
  stars, and do not scale with Dynamic Type; the review count does.
- The Yelp logo is itself the link to the business's Yelp page, as the
  Display Requirements ask. `WSIEYelpLogo(business:)` cannot be built
  without a `WSIEYelpBusinessLink`, which takes only an https URL on
  yelp.com or a subdomain (the search result's `url`); its tap area is
  `minTapTarget` tall. In the link-only form a "View on Yelp" text link
  (`linkTitle`) sits beside it.
- Each Yelp part carries its accessibility identifier (`WSIEYelpID`):
  `yelp.logo`, `yelp.stars`, `yelp.reviewCount` and `yelp.link`.
  `WSIEYelpAttribution` sets all of them, by an explicit value, not by
  the type of the logo it holds, so no caller can drop one by wrapping a
  part; a `WSIEProviderAttribution` built directly (another provider)
  carries none. The lint fails an `.accessibilityIdentifier` chained onto
  `WSIEYelpAttribution`, `WSIEYelpLogo`, `WSIEYelpStars` or
  `WSIEProviderAttribution`, which could replace the part's own. The tour
  checks it on the places pages, where `TourChecks.yelpAttribution` fails
  unless each id is there with its element type (logo and link a link,
  stars an image, the count text); the places page shows both forms. The ids are the same on every
  row, and so are the logo's and the link's labels, so an audit finding on
  either cannot be baselined (section 9, shared keys): it must be fixed.
- Order: stars and count side by side on the first line, the logo on the
  line below, in every row at every size but for the known limit below.
  Yelp's Display Requirements ask for it: "Display aggregate star ratings
  side-by-side with the number of reviews on which they're based." They
  give the logo no place, only "prominently visible". With all three in one
  wrapping line, a long count or a narrow name column put the count under
  the stars in some rows and not in others. So the line spans the whole
  row, not the name column, and the logo never competes for its width. Each
  part is centred on its line. The tour checks every row of both places
  pages (`TourChecks.yelpAttribution`): count level with its stars and to
  their right, logo below both. The last row of the long places page has
  the widest count we build for, "99,999 reviews".
- The count never wraps, shrinks or loses a digit. The widest count fits
  beside the stars at every standard text size on the narrowest iPhone
  (`scripts/tests/test_word_breaks.py`), and at AX3 on the tour's 390 pt
  phone with about 14 pt to spare.
- **Known limit.** Where the count and stars together are wider than the
  row, the count goes whole to the line under the stars, and the logo stays
  below both. Nothing is cut, but the pair is no longer side by side as
  Yelp asks. Estimated from the widths the tour measured at AX3, on a 375
  pt phone it starts with five digits at AX3, four at AX4 and three at AX5;
  on a 390 pt phone, with five digits at AX4 and four at AX5, and with Bold
  Text one digit sooner. A cap on the text size is no way out: the
  `dynamicType` audit fails a clamp (section 6). No row shows it while Yelp
  is off. Owner: whoever turns Yelp on, who settles it with Yelp's rules in
  the check before that release (`docs/store/review-notes.md`, check 7).
- Show no other rating anywhere near it, and never sort or rank by a blend
  of Yelp and anything else.

**Yelp assets.** The images are Yelp's, and this public repo holds none
of them. Yelp licenses its marks to API users "non-exclusive, revocable,
non-sublicensable, non-transferable ... solely in order to comply with the
Display Requirements" (API Terms, section 4), and a public repo would hand
the files to anyone. So XcodeGen runs `scripts/fetch_yelp_assets.py`
before it writes the project (`preGenCommand` in `project.yml`). The
script downloads Yelp's two zips, checks each against a SHA-256 pinned in
the script, and writes only the files the app shows into
`WSIEDesign/Resources/Yelp.xcassets/`, which git ignores, as it does the
download cache `.yelp-cache/`. The app bundle carries them, which is the
licensed use. With no network or a changed zip the build fails and names
the URL and the terms pages. Read the terms again before you change a pin.

For a local macOS build, `xcodegen generate` fetches the images; to fetch
without generating, run `python3 -I -B scripts/fetch_yelp_assets.py`. The workflows that build (`ci.yml`,
`screenshots.yml`, `testflight.yml`) restore `.yelp-cache/` with
`actions/cache` before XcodeGen, keyed on the two pins
(`fetch_yelp_assets.py --cache-key`), so a Yelp outage does not fail a
build once a run has cached the zips; the script still checks a cached zip
against its pin. With Yelp on, the acknowledgements screen shows
`WSIEYelpArt.acknowledgement`, the one place that line is written.

| What | Source |
|---|---|
| Stars, iOS `medium_20`, @2x and @3x, 11 half steps | `https://terms.yelp.com/wp-content/uploads/2024/08/ReviewRibbon_v2.zip` |
| Logo, light and dark background, SVG | `https://s3-media0.fl.yelpcdn.com/assets/srv0/yelp_large_assets/3946379ffa69/assets/img/cookbook/yelp_logos.zip` |

Terms read on 2026-12-13: the Display Requirements
(https://terms.yelp.com/developers/display_requirements/: "Generic or
unbranded stars are not permitted"; stars beside the review count; "Make
the Yelp logo link to yelp.com or the business's Yelp page wherever and
whenever you use it"), the API Terms
(https://terms.yelp.com/developers/api_terms/, last updated 2026-09-22)
and the brand page (https://www.yelp.com/brand: "This is not a trademark
license"). The Fusion display page that older guides cite
(docs.developer.yelp.com/docs/fusion-display-requirements) returned 404.
`yelpImageIsInTheBundle` (WSIEDesignTests) fails when a build skipped the
fetch; `scripts/tests/test_fetch_yelp_assets.py` holds the script to the
pins, the member table, the git ignores and the workflows' cache steps.

**With Yelp off in the build** (app-spec 2.1, "The Yelp switch"; the first
release), nothing on screen may name or credit Yelp: no Yelp line, logo, star
or link in Nearby or Meals, no Yelp in "What's shared", and no Yelp entry in
Acknowledgements. Every place comes from Apple. Copy that would name Yelp
reads `FeatureDependencies.asksYelp`. Cheaper and Open now hide in Nearby,
since Apple can apply neither: each refine chip shows only when the provider
that answered supports it (`PlaceResults.supportedRefinements`). The logo
and star images stay in the bundle, unused: leaving resources out per
setting costs more than it saves.
Owner: the repo owner, who looks at this rule again when Yelp goes on.

**Rating line, Apple source**: no stars, no count. A source tag says
"Apple Maps" (`WSIETag`; Copy, rule 5). Apple and Yelp places never
share one list.

Map pins: `mapPin` fill with the number in `onMapPin`, a 2 pt `surface`
ring, identifier `map.pin` (the row badge is `place.row.number`, so the
audit tells a pin from a badge; `WSIEPlaceID`).

Map card (`WSIEMapCardShell`): the card sits at the bottom, its surface
filling the bottom safe area, and the map's safe area ends at the card's
top, so pins centre in the map that shows. The card is as tall as its
content but never taller than the screen's safe height less `mapPeek`
(120 pt, room for a pin and its ring at AX3); past that it scrolls inside
itself. So no card text reaches the status bar and some map always shows
(blind review of PR 3, M4: at AX3 the card had scrolled text under the
status bar, hidden the pins and left a map strip below it). The app draws
Apple's map there. A tour fixture draws the same pins on `surfaceSunken`
(`MapSurface`, docs/app-spec.md, 4.1), so the audit judges our screen and
not the street names on Apple's tiles.

### Diet note

Shown on the dish detail. The reveal shows no pass note: a line that
says a dish passed reads as a safety claim. The reveal shows only the
ask line ("Ask for it without", "Ask for the vegan version"), the
engine's notices and its disclosures, once, in that order
(`WSIEDietNotices`). The words of each line carry the identifier
`wsie.dietNotice` (`WSIEDietNoticeID`), by which the tour accepts the
clipped-text finding on them at default text sizes (section 9). A
rounded `positiveFill` box with a check icon and `positive` text,
or `cautionFill` with an alert icon and `caution` text when a restriction
could not be ruled out. Words, never color alone:

- Pass: "**No peanuts** in the typical recipe; confirm with the restaurant."
- Unknown: "**May contain shellfish** in the typical recipe; confirm with the
  restaurant."

Every disclosure names the typical recipe and says to confirm with the
restaurant. The exact sentence "Typical recipe; confirm with the
restaurant." shows at most once on a screen of notices: it is one of the
engine's disclosures, so no row repeats it. Never write "safe", "free from"
or "allergy-friendly".

Who writes what: the subject ("No peanuts") and every class-specific
notice (for example the catalogue's `crossContactNotice`, "May share a
fryer, grill or other equipment with {class}.", one row that lists every
class) and disclosure come from catalogue data through the engine as
finished strings. WSIEDesign adds only the framing of a diet note
(`WSIEDietCopy`): `WSIEDietNote(status, subject:)` ends the sentence with
"in the typical recipe; confirm with the restaurant."
`WSIEDietNotices(asks:notices:disclosures:)` adds no words, and always asks
for the disclosures. The design lint fails on "safe", "free from",
"allergy-friendly" or "<x>-free" in any string literal in WSIEDesign,
WSIEFeatures or the app.

The "Ask without" line under an *adaptable* dish (docs/engine-spec.md,
"Ask without") comes only from `WSIEDietCopy`:
`askWithout(item:sometimes:)` gives "Usually made with bacon. Ask for it
without." ("Sometimes made with" when the item is a `sometimes` id), and
`askVersion(restriction:)` gives "Ask for the vegan version." Callers pass
the catalogue's ingredient name or restriction label unchanged;
`midSentence(_:)` lower-cases its first letter unless its first word is on
`properNounFirstWords`, a short list beside the copy (Thai, Sichuan,
Worcestershire), or has two or more capitals (MSG, BBQ). A test runs every
catalogue ingredient name and restriction label through it. The design
lint fails on either line's shape ("Usually made with", "Ask for it
without", "Ask for the ... version") in a string literal anywhere but
`Diet.swift`, so a feature cannot build the line itself; other copy with
those words ("Ask for help") passes, and the lint's tests hold samples of
both.

### Scrolling

Every screen that scrolls vertically scrolls through `WSIEScrollPage`: a
scroll view on `background` with a `background` backdrop over the status
bar, so text scrolled up goes under a solid edge, never under the clock.
iOS 26 alone draws only a soft fade there; text under the clock was hard to
read, and the accessibility audit measured contrast against it (screenshots
run 49000989956; blind review of PR 3, L5). `scripts/lint_design.py` fails
a vertical `ScrollView`, a `List` or a `Form` anywhere else. The one other
scroll view is the map card's, which stops below the map's peek and so
never reaches the status bar; its line says so. Horizontal rows (refine
chips) are not screens and may scroll on their own.

### Sheet

Places, settings pickers and "Type a place". Radius `sheet` on the top
corners, `surface` fill, `float` shadow, `scrim` behind it. Presents on the
`sheet` spring. Use system sheets and set their background and corner
radius from tokens (`.wsieSheetChrome()`); do not build a custom sheet.

Every sheet opens at full height, the system's default; none sets
`.presentationDetents` (the design lint checks it). iOS 26 draws a
half-height sheet inset from the screen's edges by scaling its content: 0.964
on the large phone, so a 44 pt target is 42.4 pt, under the minimum of
section 6 (screenshots run 52202490380, nearby-type-place).

**Sheet top row.** `WSIESheetTopRow`: the sheet's title, then "Close" at the
trailing edge on the same first line. When the title's longest word does not
fit beside the button, the button takes its own line under the title. As in
the top bar, it measures the words instead of testing the text size, so the
row gives way only where it must ("Acknowledgements" at AX3).

### Text field

`WSIETextField(_:text:prompt:id:message:submitLabel:onSubmit:)`: "Type a
place" on Nearby, "Anything else to avoid?" in Restrictions. The label
sits above the field in `callout` and is always shown; a prompt inside the
field gives an example, never the label's job. The field is `surface` with
a 1.5 pt `control` outline, radius `tile`, `body` text, at least
`minTapTarget` tall, padded `s4` across and `s3` down. Under it, a
`WSIEFieldMessage`:

| State | Look |
|---|---|
| Empty | Label above; the prompt in `textSecondary`. |
| Filled | The text in `textPrimary`. A long entry scrolls inside the field. |
| Note | `.note`: one `footnote` line in `textSecondary` under the field. |
| Problem | `.problem`: the caution icon and a `footnote` line in `caution`, and the outline turns `caution`, so color is never alone. |

VoiceOver reads the field as one element: the label, then the message
("Town. No place by that name."), so the message is heard
wherever focus lands, and the visible label and message are hidden from it
to avoid reading them twice. A label that ends its own sentence ("Where
tonight?", "Search…") takes no second full stop. VoiceOver does not read a label
again while focus stays on the field, so the field itself announces a
problem set while it is on screen, or a change to its wording
(`WSIEAnnounce.post`); a field that first appears with a problem is read
with its label when focus reaches it; a
note, a cleared message or the same problem again says nothing, and the
feature posts nothing. The whole outlined box, padding included, takes
the tap that starts typing. The caution outline is caution on `surface`
and on the page, both already text pairs at 4.5:1 (`contrastEdges`).
Gallery: the fields page shows each state and a long label, entry and
note, which wrap at AX3; the tour checks each field is a text field and
reads its message (`TourChecks.fieldsReadTheirMessage`).

### Empty and error states

One layout for every state screen (`WSIEStateView`): a glyph (empty plate on a
`neutral` placemat at `glyphAnswer`, or a symbol in its place via
`symbol:`), one `title` line, the tags of what limited the search
(`tags:`), one primary action, and at most one
secondary (Copy, rules 1 and 6). No body line: `message:` is optional and
stays only for the launch failure screen until its copy is cut. Never a
dead end; every state has a way forward. Three rows are not state screens:
location denied puts the place field on the screen, and the two
type-a-place rows show their line as the sheet field's message.

| State | Title | Actions |
|---|---|---|
| No dish fits | Nothing fits. | "Undo"; "Edit restrictions" ("Start over" stays in the top bar) |
| No dish fits the restrictions alone (D10) | Nothing fits your restrictions. | "Edit" (no "Undo": nothing can be undone) |
| Location never asked | Places near you? | "Use my location" (then the system prompt); "Type a place" |
| Location denied | Where are you eating? | The place field and "Search" on the screen itself; "Open Settings" (back in the app with location on, the search runs again) |
| Location restricted | Location is off. | "Type a place" (no "Open Settings": the person cannot lift a restriction) |
| Location unavailable | Can't find you. | "Try again"; "Type a place" |
| Typed place not found | Can't find Nowhereville. | In the type-a-place sheet, as the field's message, with the text kept. The sheet stays up while its search runs, "Search" busy, and closes on any other answer. Behind it after Cancel: "Type a place"; "Use my location" |
| Place lookup failed | Can't search right now. | In the type-a-place sheet, as the field's message, with the text kept; the button reads "Try again"; "Use my location" |
| Offline (nearby) | Offline | The offline symbol (`WSIEIcon.offline`, via `symbol:`) in place of the plate; "Try again" |
| Dish not nearby, broader term found | Places for Thai | That term's places below; the changed term is the only sign the dish's own name found nothing. The term is the ladder's (`docs/app-spec.md`, D8): another name for the dish, or its cuisine |
| No places found | Nothing close by. | "Type a place" |
| Places service down | none | Apple's places under the "Apple Maps" tag (`WSIETag`), the whole signal; no haptic, since the user has places |
| No places service answered | Can't search right now. | "Try again" |
| No saved meals | Nothing saved yet. | none |
| No meals in History | No meals yet. | none |
| Meals can't be read | Can't load meals. | "Try again" |

"Close", at the top of every Nearby screen, goes back to the dish, so no
state adds a second way back. Whenever there is a step to undo, Undo is
the first of the chip row on the results card and a chip on a state
screen. A state screen also shows the tag of each refinement in force,
under its title, so a filter that found nothing can be taken off there.

Haptic `errorShown` on location denied, offline and no places service
answered; not on empty states, and not when a fallback service answered.
It plays once per new problem: a retry or chip that lands on the same
problem plays nothing.

Under every list of places, once: the diet line `WSIEDietCopy.standalone`
("Typical recipe; confirm with the restaurant."). A place is a suggestion,
never a claim that it serves the dish or suits a diet. A refinement in
force shows as a tag, struck when the provider could not apply it; a tap on
the tag takes the refinement off and searches again. A diet word the
provider could not apply shows as a struck tag too, under its label in the
restrictions list, and is not a button (section 2, Tag).

## 3. Screens (P0 flow)

1. **Decide.** "Hungry?" Plate button (Just tell me), Help
   me choose. Meals and Settings sit in the top corners.
2. **Question.** One question at a time, answer cards, So far row (no
   heading), Undo.
3. **Reveal.** Answer card (section 2).
4. **Nearby.** Map with up to 3 pins; sheet with place rows and place chips.
5. **Meals.** Saved and History in one screen with a segmented control.
   History rows ask "Did you eat it?" with Yes / No text buttons.
   "Forget this dish" asks first, in a sheet over the rows.
   A long list builds its rows a page at a time as you scroll, with no
   "show more" button (`docs/app-spec.md`, 2.2).
6. **Settings.** No captions, no group headings; once loaded, the home
   page has no primary button. Three groups, `s10` apart and `s3`
   inside. Food: Restrictions, one tappable card
   (`WSIEPressStyle(.card)`) with its value ("None" when empty). Data:
   the data switch, Reset taste, then "Delete everything", the larger
   erase last (`docs/app-spec.md`, D6). Links: "Privacy policy" and
   "Support", which open web pages (`WSIETextLink`: a text button's
   look, read as a link), and Acknowledgements, which shows each notice
   the app ships in full (`Acknowledgements.shown`). Reset taste and
   Delete everything are text buttons: rare actions, quieter than the
   card. The data switch is a toggle chip, "Share usage data"
   (`WSIEChip` carries the on/off semantics), with a "What's shared"
   text button beside it. That opens, in the same sheet, a list of short
   items naming everything sharing sends, one line of what it never
   sends and, with Yelp on, one of what the app sends with sharing off
   too (the install id); this disclosure is kept in full. The chip shows
   the value being set while the shell works and then what is true:
   after a failed "on" it springs back to off (`.tap` motion). A failed
   action shows one caution line of five words or fewer, under the
   control that failed, and scrolls it into view. A failed "off" is not
   one: the shell keeps "off" until the store holds it. Every Settings
   and Restrictions failure, a read error included, is also spoken with
   `WSIEAnnounce` each time it happens, a repeat included; a data switch
   failure is spoken with the switch's state. Reset taste and Delete
   everything each open a confirmation in the same sheet: the question,
   one line of what is lost, Cancel and one primary button naming the
   action, pinned at the bottom (`WSIEPinnedActionLayout`). The home
   page stays under a confirmation and "What's shared", so going back
   finds it where it was. The Restrictions sheet has two groups, spaced
   as above: the presets as toggle chips with the diet line
   (`WSIEDietCopy.standalone`, once), and the person's own: a custom
   entry field ("Add your own"; `WSIETextField`; a rejected entry is its
   problem message, "Too short."), then one `surface` card per stored
   restriction (radius `card`, `WSIEShadow.card`, no outline) with
   Remove and its lines (for a custom entry, one line per part: "x:
   checks y", the engine's notice, or "x: too short"; for a stored
   preset the catalogue no longer offers, "No longer offered.";
   VoiceOver adds that no dish shows while it is on). Save is pinned at
   the bottom and appears only once the stored restrictions are read.

## 4. Motion

All motion goes through WSIEDesign. Only `Motion.swift` reads Reduce
Motion; other WSIEDesign views read it through the `@WSIEReduceMotion`
property wrapper, and the design lint fails on any other reader. Features
ask for a named motion and get the right one:
`.wsieAnimation(_:value:)`, `withWSIEAnimation(_:_:)`,
`withoutWSIEAnimation(_:)` (a change with no motion), the transitions
`.wsieDishReveal`, `.wsieChipChange`, `.wsieQuestionAdvance` and `.wsieFade`,
`.wsieContentTransition(.number | .text)` for text that changes in place,
the reveal modifiers in `RevealTimeline.swift`, and `WSIEPressStyle`. Under
Reduce Motion every transition and content change becomes a fade.

Only `Motion.swift`, `Components/PressStyle.swift` and `RevealTimeline.swift`
may call SwiftUI's motion API. Everywhere else the lint refuses
`.animation(`, `.transition(`, `.contentTransition(` and `.symbolEffect(`
unless the argument is a `.wsie` name, and refuses `.transaction`,
`withTransaction`, `.phaseAnimator` and `.keyframeAnimator` outright. A
feature that needs a new motion adds a token here first.

| Token | Value | Use |
|---|---|---|
| `press` spring | 0.25 s, bounce 0.15 | Press sink and release |
| `choice` spring | 0.35 s, bounce 0.1 | Picked answer leaves, next pair arrives |
| `plate` spring | 0.55 s, bounce 0.38 | Placemat grows in |
| `drop` spring | 0.42 s, bounce 0.32 | Food layers, So far stickers |
| `sheet` spring | 0.5 s, bounce 0.08 | Sheets |
| `tap` | 0.1 s | Color change on touch |
| `fade` | 0.2 s | Text and secondary content |
| `stagger` | 0.07 s | Gap between layer drops |
| `reducedFade` | 0.18 s | The only motion under Reduce Motion |

### The reveal

Starts when the dish is chosen (plate tap, last answer, or a swap). Times
from the tap:

| Time | What | Haptic |
|---|---|---|
| 0 ms | Plate button sinks (`press`). | `justTellMe` |
| 100 ms | Placemat grows from 60% to 100% (`plate`), vessel back with it. | `plateLanded` as it lands |
| 200 ms | Topping 0 drops from 24 pt above its slot, scale 0.9 to 1, opacity 0 to 1 (`drop`). | `foodLayer` |
| 270 ms | Topping 1, same. | `foodLayer` |
| 340 ms | Topping 2, same; then the vessel front fades in. | `foodLayer` |
| 420 ms | Eyebrow, dish name, reason and diet note fade up 10 pt over `fade`, 60 ms apart. | `dishRevealed` when the name lands |
| 680 ms | Chips, alternatives and the button fade in over `fade`. | none |
| ~800 ms | Done. | |

Rules: under 0.9 s end to end; nothing loops or moves once text is on
screen; at most three `foodLayer` ticks. A dish with fewer toppings ends
sooner. The app posts one VoiceOver announcement once the dish is on
screen: "Thai basil chicken. Warm and spicy, and quick enough for a
Tuesday lunch." It does not move VoiceOver's focus (docs/app-spec.md,
D16). A reveal that ends under a sheet is announced when the sheet has
gone. A feature times the announcement with
`wsieRevealSettled(_:isRevealed:perform:)`, which runs its action once the
reveal has played: the timeline's whole length, or `reducedFade` under
Reduce Motion, so no feature reads Reduce Motion. It runs once per reveal,
as do the reveal's haptics: not again when the view comes back on screen
still revealed, and again only after the reveal is hidden and replayed;
a reveal cut short (the view left first) stays owed (`WSIERevealOnce`). The announcement goes
through `WSIEAnnounce.post` (section 9, Announcements).

**Reduce Motion.** The dish is drawn complete; the whole answer card
crossfades in over `reducedFade` (0.18 s). No scale, no drop, no slide,
anywhere in the app: every spring above becomes the same crossfade, and
the press sink becomes a `tap`-length darken. Haptics stay, but only
`dishRevealed` plays on the reveal.

## 5. Haptics

The haptics player lives in **WSIEDesign** (decided 2026-12-10). It plays
each `WSIEHapticEvent` through SwiftUI's `sensoryFeedback`, not UIKit
generators: the plain `UIImpactFeedbackGenerator(style:)` is deprecated
from iOS 17.5 in favour of a view-bound one, and SwiftUI owns the view.
The app attaches one `WSIEHaptics` at the root with `.wsieHaptics(_:)`.
Features call `haptics.play(.answerPicked)`; they never make a generator.
It cannot live in WSIEServices, because Services cannot import Design.

| Event | When | Feedback |
|---|---|---|
| `justTellMe` | Plate button tapped | impact medium |
| `answerPicked` | Answer card picked | selection |
| `eitherOrNotSure` | "Either" on an either/or pair (or its optional "Not sure") | selection |
| `undo` | Undo | impact rigid, 0.4 |
| `plateLanded` | Placemat lands on the reveal | impact soft |
| `foodLayer` | Each topping lands (max 3) | selection |
| `dishRevealed` | Dish name lands; swap | notification success |
| `refineChip` | Any refine chip | selection |
| `imHavingThis` | "I'm having this" | notification success |
| `save` | Save / unsave | impact light |
| `directions` | Directions tapped | impact light |
| `errorShown` | Location denied, offline, no places service answered | notification warning |

No haptic for scrolling, sheet presentation or navigation. The system
Haptics setting turns them all off; there is no in-app switch.

## 6. Size, tap targets and Dynamic Type

- Every tap target is at least 44 x 44 pt. Chips are 44 pt tall; spacing
  between targets is at least `s2` (8 pt).
- All text uses `WSIEType`, so it scales with Dynamic Type. Never set a fixed
  frame height on anything with text; use `minHeight`. The lint fails a
  `height:` or a finite `maxHeight:` in `.frame`, and a vertical
  `.containerRelativeFrame`, unless the view it sizes is a shape, image,
  symbol, color, divider or spacer with no `.overlay` or `.background` that
  may hold text in its chain.
- Never truncate a dish name, a place name or a diet note. Let them wrap.
  At default sizes the meta line of a place row wraps to two lines, then
  ends in an ellipsis at a word break where the system allows (section 2,
  Place row); the full text stays the accessibility label.
- A word wider than its whole column breaks at a syllable with a hyphen.
  Every other word stays whole, except beside such a word: that text has
  soft hyphens in each of its table words, so one that would fit a line of
  its own may break too, still at a syllable. SwiftUI alone breaks such a
  word after any letter and draws no hyphen, so titles and dish names go
  through `WSIEWords`, which draws the text plain while its longest word
  fits and with soft hyphens (U+00AD) where it does not. The syllables are
  data: `WSIEWordBreaks.table`. Nothing scales down. Catalogue text, copied
  text, shared text and VoiceOver keep the plain word.
  - It is one `Text` at every size; only its string changes. A word too
    wide may be drawn plain for a frame, until the layout has measured it.
  - Do not swap two texts, plain and hyphenated, with `ViewThatFits`. The
    audit then says the text cannot change size (`dynamicType`), as it did
    of "Acknowledgements" and a licence notice (screenshots run
    53090292508). Run 53096473945 drew "Acknowledgements" six ways on
    `gallery-type`. In three of the four configurations the audit flagged
    both rows that swapped two texts, with a VoiceOver label and without; at
    small-ax3 it flagged none. In no configuration did it flag a row with
    one text: one that never changed, and three whose string changed, with
    no label or with a label that came on at the change, set on the view (as
    `WSIEWords` does) or on the `Text` itself.
  - `scripts/tests/test_word_breaks.py` measures, in the shipped fonts,
    every dish name, fixed title and licence word against its narrowest
    column at each text size, and fails for one that overflows with no
    entry, whose longest piece still does not fit, or with a piece under two
    letters. A new dish cannot skip it. Its narrowest screen is 375 pt; on a
    320 pt screen (Display Zoom on the smallest iPhone) a long syllable at
    AX3 and above may still break after any letter. The test reads the
    widths from the font files themselves (`scripts/tests/font_metrics.py`)
    and counts the fonts' kerning, as the phone's text engine does. Do not
    measure with Pillow instead: without libraqm, which its Windows build
    lacked here (11.3.0 and 12.3.0), it leaves kerning out. "Fasolakia" at
    AX5 was then 328.3 pt of 327 on one machine and, with kerning, 326.2 on
    another, so the table was right on one and wrong on the other (CI run
    52877812409). On 2026-12-30 the reader gave HarfBuzz's width
    (uharfbuzz 0.57.0) in all 58,936 comparisons: every shipped word and
    piece and every pair of printable ASCII characters, in the four bundled
    faces. `test_font_metrics.py` keeps some of those widths for each face.
  - The answer card's eyebrow is plain text. On a 375 pt screen each of its
    words fits whole at every size, and the same test fails when a new
    cuisine or format does not. By the same measure, on a 320 pt screen
    (Display Zoom) "Salvadoran" at AX4 and AX5, and "Vietnamese",
    "Caribbean", "Taiwanese" and "Shareable" at AX5, may break after any
    letter.
  - The eyebrow's dot has a plain space on each side
    (`WSIEMetaLine.eyebrow`). With a no-break space after it the audit
    reported "VIETNAMESE · NOODLE SOUP" as clipped, with every letter drawn
    whole, through `WSIEWords` (screenshots run 53054772008) and as plain
    text (run 53090292508). Run 53096473945 drew that text three ways on
    `gallery-type`. In the same three configurations the audit flagged the
    one with the no-break space after the dot; at small-ax3 it flagged none.
    In no configuration did it flag the one with plain spaces or the one
    with the no-break space before the dot.
  - The lint refuses `title` or `display` text set with `.wsieText`, a soft
    hyphen in any other file, `WSIEWordBreaks` outside `WSIEWords`, and
    `.textSelection`, which would copy the soft hyphens.
  - The type page shows a word too wide for every toured screen. The tour
    checks that it takes more than one line, stays inside the screen and has
    the plain word as its label (`TourChecks.longWordBreaks`). It does not
    check where the word breaks or that a hyphen shows; only the picture
    does (`docs/PROGRESS.md`, Known gaps).
  - Not covered: place names, which are not ours, and body copy
    (`docs/PROGRESS.md`, Known gaps).
- At accessibility sizes nothing truncates: every text wraps to as many
  lines as it needs. Limit lines only with `.wsieLineLimit(n)`, which caps
  at default sizes and lifts the cap at accessibility sizes; the design
  lint refuses `.lineLimit` and `.truncationMode` outside `Typography.swift`.
  Each capped element takes an id from `WSIELineLimitID`, which the tour's
  audit policy copies (section 9).
- A figure never splits from its unit: join them with a non-breaking space
  (`\u{00A0}`), so "6 min walk" breaks only before "6". The lint fails on a
  figure and a unit joined by a plain space in copy.
- A price ("$$") is one figure and never splits. `Place.priceText` joins its
  signs with word joiners (`\u{2060}`), so every row drawn from a `Place`
  has them; a test holds the text.
- No chip or button label breaks inside a word. At large sizes a chip takes
  the row and its group wraps (section 2, Chip). At any size, a top bar that
  does not fit one row takes more lines (section 2, Top bar).
- Support every size through AX3 with a real layout, not just bigger text.
  When `dynamicTypeSize.isAccessibilitySize` is true:
  - Answer card pairs stack vertically; their glyphs drop to `glyphInline`.
  - Refine chips wrap into rows instead of scrolling.
  - The reveal glyph drops from `glyphHero` to `glyphTile`, so the name
    and reason come first.
  - Alternative tiles become a vertical list of rows.
  - Place rows stack: badge, then the name at full width, then each meta
    fact on its own line, then the bookmark and Directions in a row, then
    the rating line.
  - An entry's "More" menu follows the whole entry.
  - The pinned primary button scrolls with the content instead of pinning.
  Put this switch in WSIEDesign (one `AnyLayout` helper) so each screen does
  not invent its own.
- Never clamp the reader's text size. The lint refuses `.dynamicTypeSize(`,
  writing `\.dynamicTypeSize` or `\.sizeCategory` to the environment, and
  `.minimumScaleFactor(` outside `Typography.swift`. The tour's
  `dynamicType` audit also flags a clamp as a failure (probe run
  48773169558, every configuration).
- Put text rows in a plain stack, not a `LazyVStack` or `LazyHStack`. The
  lint refuses both names; a stack that holds no text takes
  `// design-lint: allow <reason>` on its line. The Meals rows
  failed the `dynamicType` audit in a lazy one (screenshots run
  51852284315) and passed in a plain one with the same frames
  (screenshots run 51870859196). A list with no small bound builds a window
  of its rows (`docs/app-spec.md`, 2.2).
- Above AX3 (AX4, AX5): the same layouts; content scrolls. Check, but the
  tour matrix covers default and AX3.

## 7. Dark mode

- Every color role and placemat has a dark value; `Color` tokens switch on
  their own. Glyph inks do not change.
- Yelp's logo switches to Yelp's dark-background version; Yelp's stars have
  no dark version and stay as Yelp drew them (section 2, Yelp assets).
- Shadows use near-black at higher opacity in dark mode; they read as
  depth, not glow.
- In dark mode saffron is 9.9:1 on the page, so the primary button needs no
  edge (`accentEdge` is transparent, and the contrast check skips it).
- `accentText` (links, Undo) changes from deep amber to pale gold in dark.
- Test every state in both modes; the tour runs both on the large phone.

## 8. Voice

Few words, short and warm, never cute; the design, motion and flow carry
the rest (Copy, below). The app never speaks as itself. Plain words.
Sentence case everywhere except eyebrows. No exclamation marks. Numbers as
digits.

The app's name has one source, `Config/name.json`. A view that shows it reads
`CFBundleDisplayName` from the bundle, never a literal. "What should I eat?"
in exactly this form is copy: the question the app answers, not its name.

| Do | Don't |
|---|---|
| Hungry? | Welcome to Cookie Says! Let's get started on your food journey. |
| Noodles or rice? | Which carbohydrate base do you prefer today? |
| The row of answers grows | I stop asking as soon as I know. |
| No peanuts in the typical recipe; confirm with the restaurant. | Peanut-free and safe for you. |
| Nothing fits. + Undo | Nothing fits all of that. Drop one answer and I'll look again. |
| Offline symbol + Offline | You're offline. Your dish is ready. / Network error (-1009). |
| I'm having this | Confirm selection |
| (the rows, no heading) | Three spots close by / Restaurants Near You (3 results) |
| Not this | Reject recommendation |

Never call the picker "AI". Never promise a place has the dish; say what it
serves ("does Thai"). Diet lines follow section 2, Diet note.

### Copy

Owner direction, 2026-12-14: "we want to have less words, and let the
design be user-intuitive that they just get it. Less words and simpler the
better, let the design, animation, and flow speak."

These rules apply to every screen state. Feature code cites them as
"DesignDoc, Copy". Until their checks land (a limits file, a lint on
feature strings and app voice, and visible words per state in the contact
sheet), the reviewer of each screen's PR applies them by hand; for a
design component that is the design module owner. Rules 4 and 10, and the
part of rule 8 that asks whether sight now carries a cut line's meaning,
stay review rules after the checks land. The components take no words they do not
need: `WSIEStateView`'s message and `WSIEPlateButton`'s subtitle are
optional, the So far row's label and an answer's hint are spoken only,
and a dropped word is a struck tag. Where app-spec quotes a string
that breaks these rules (on 2026-12-14: its Decide "No dish fits" row,
the Nearby state table, D8, and the tour states' expected text), these
rules win, and each feature owner fixes those lines in the commit that changes
the screen. The design module's next PR brings the rest of the gallery's
words under these rules and removes this sentence.

1. **One line per state.** Outside its controls, a screen state shows at
   most one line of text: a title of 4 words or fewer. No subtitle, no
   explainer under a title, no caption under a button. Rules 5 to 7 and 9
   set their own limits and win over this one. Dish and place data (dish
   and place names, the native name, the reason line, a place's details)
   are content, not copy: this rule covers the words around them. "Or
   maybe" stays (the lead's ruling).
2. **Controls.** 3 words or fewer, 2 where possible. No button subtitles.
3. **No app voice.** The app never says "I", "I'll", "me" or "my" about
   itself. First person is the user's voice only, on a control ("Just
   tell me", "I'm having this").
4. **Never describe what the screen shows.** No count of a list the user
   can see. No heading for a group the layout already groups. No sentence
   about how the flow works. No loading sentence: show a skeleton or
   motion.
5. **State is a symbol plus 3 words or fewer.** Offline, closed, updated,
   a source name. A change the user caused shows as motion or a haptic,
   not a sentence.
6. **Dead ends and errors.** One line of 5 words or fewer, plus one
   action. A second action only when it is a different way forward. Never
   say what did not change, and never say "try again" in text when a
   button says it.
7. **Confirmations.** A title that is the question, one line of
   consequence (what is lost), two buttons: Cancel in the top row, then
   the action, which repeats the question's words. When the question does
   not name its subject, the name is content under the title. A
   confirmation is one of our own screens, never the system's
   `confirmationDialog` or `alert`: the app cannot fix the text the system
   draws, and the `confirmationDialog` on Meals failed the Dynamic Type
   audit.
8. **Words leave the screen, not VoiceOver.** When a cut line carried
   meaning that sight now gets from layout or motion, keep it as the
   accessibility label, hint or announcement. The audit still passes.
9. **Kept in full:** the diet line `WSIEDietCopy.phrase` (once per screen,
   never twice), Yelp attribution, system permission strings, the font
   licence, and the data-sharing disclosure.
10. **When a cut makes a state unclear, the fix is a visual, not a
    sentence.** Propose the symbol, layout or motion. If it needs a new
    design component, ask the design owner. If it cannot be made clear
    without a sentence, ask the lead with the state named.

## 9. Accessibility checklist per state

- Passes `performAccessibilityAudit` in the tour under the audit policy,
  which is data in `Packages/WSIEKit/Sources/TourAudit/AuditPolicy.swift`,
  keyed by audit-type name, not a waiver per finding. `AuditLedger` in the
  same target applies it; `TourAuditTests` test it on every platform:
  - **Failing types:** element description, hit region, traits, Dynamic
    Type, and element detection ("potentially inaccessible text"). Fix
    each finding in a component. One finding is accepted: a hit region on
    a link labelled "Legal" whose audit text names the class
    `MKAttributionLabel` (`AuditPolicy.mapLegalLink`). Apple requires that
    link on a map and MapKit draws it, 28.6 by 10.7 pt, so it is not ours
    to resize (run 52202490380). Any other small link still fails, a
    "Legal" link of another class included. Owner: design module. The rule
    goes when a tour on a newer Xcode shows a map and no finding on it.
  - **A finding with no element fails** under every rule. Trace it to its
    elements and fix the layout, or take it to the design owner. Rule for
    views: never hide visible text from VoiceOver (section 2, Place row),
    and never swap a screen's scroll view on the text size, since the audit
    raises the text size as it checks (`WSIEPinnedActionLayout` keeps one
    scroll view and moves only the action; run 48880883893).
    One state has an exception, for element detection only:
    `nearby-apple-map` (`AuditPolicy.liveMap`), the one fixture on Apple's
    own map. The audit reads text in the pixels, street names on Apple's
    tiles included, and reports some with no element. There such a finding
    is reported, not failed; the tour prints it in the job log, and the run
    summary counts it per configuration ("Text on Apple's map"). A finding
    there that names an element fails, and so does one with no element of
    another type. `nearby-apple` is its twin, the same card and pins on a
    flat colour (`MapSurface.plain`), and fails on every finding, as every
    other state does. The design lint (`check_live_map`) allows one such
    state, and no other fixture on Apple's map but its `store-` twin, which
    the tour never visits. Evidence (probe,
    screenshots run 52255801288, large-light, Xcode 27.2; two rounds, each
    three screens down the card and five passes at the bottom, the second
    with five more at the top):

    | Card in the probe | Passes that reported text |
    |---|---|
    | as shipped, on Apple's map | 12 of 21 |
    | the same, "Close" and the heading cleared | 12 of 21 |
    | on a flat colour, two arms | 0 of 42 |
    | header pinned, on Apple's map | 1 of 21 |

    All 25 are one label, "SUTTER ST", in one place. "Close" is not the
    cause: it never covers the label, and clearing it changed nothing. The
    label shows in the same place on passes that report it and passes that
    do not; the audit's text reader read it in exactly the 25 that do.
    Scrolling the card changes what it reads. Why, and why it reads
    "POST ST" and never reports it, is not known. Other configurations
    were not probed. Owner: tour maintainer (a role). The exception goes
    when three full tours in a row report none in any configuration; both
    walks down the shipped card in the probe reported one, so three tours
    with none are not chance.
  - **Ratcheted types: contrast, and clipped text on uncapped text.** A
    finding passes only when `UITests/AuditBaseline.json` lists it: its
    state, its type, its element (`AuditElementKey`: the element type, the
    accessibility identifier, and the label in lower case with runs of
    white space joined; all three, so an entry for one place name does not
    cover another, and a pin "1" is not a badge "1"), the configurations it
    shows in, and a `reason`, the reviewer's own words on why the finding
    is accepted rather than fixed. The key must also tell the element
    apart from the rest of its screen: a finding on a key that two or more
    separate elements on that screen carry fails the tour, in the baseline
    or waived or not, since an entry written for one copy would pass a new
    fault on the other (blind review of PR 3, third round, H1: 156 of 293
    findings in run 49080437047 sat on such a key). Frames nested one in
    another, or equal, count as one element (`AuditScreen.separate`), so a
    combined cell and the text inside it are not copies. One snapshot
    gives frames at two precisions, so these frame tests allow
    `AuditScreen.frameNoise`: nesting (`AuditScreen.holds`), the
    containment part of showing whole, the clear-top rules
    (`frameNoiseHoldsForNestingShowingWholeAndTheClearTop`), the tour's
    rest test (`TourStep.rest`), its step and bottom tests
    (`TourStep.down`, `TourStep.isBottom`) and its cut-row test
    (`TourRow.isCut`). A page at rest reads the same to
    the bit: the 150 scroll logs of screenshots runs 49098849350,
    49104220515 and 49149211578 hold 1085 pairs of equal end-line reads and
    no two reads less than 4.33 pt apart but not equal (gallery-index-02's
    audit scroll, the same in every run), and the smallest step between two
    shown screens is 11 pt. So a drag that moves the end line one pixel is
    a scroll, not the bottom, and a rest that drifted would fail the state
    as stuck or never at its bottom. The tour's check that the end line
    is clear of the pinned bar allows frame noise too: at the bottom every
    page but the covered fixture keeps its end line 16 pt above the bar,
    and the fixture's sits 67 to 72 pt under it (the 17 trees with both in
    those three runs). The overlap and size parts of showing whole and the
    end-line check that the line is on screen (`CGRect.contains`) compare
    exactly, so a read a fraction of a point past an edge fails them: a
    false failure, never a false pass. The fix is an identifier or a label of
    its own: the gallery shows a pressed copy
    with `gallery.pressed`, gives a states page action whose title another
    action there shows `WSIEGalleryID.stateAction` (`WSIEStateAction`'s
    `identifier:`; `GalleryStatesPage` in `scripts/tests/test_lint_design.py`
    checks the page), names each sample row's Yelp stars and logo by
    its number, and gives each copy of a component its own sample, with text
    none of its twins shows (`sampleCopiesShowTheirOwnText`). That test is
    also the guard where the rule is blind: the rule sees one screen at a
    time, and a lazy container (`LazyVGrid`, `LazyVStack`) drops rows
    scrolled away from the tree (gallery-questions at small AX3, run
    49104220515), so two copies that no one screen loads together pass it
    (fourth blind review of PR 3, L3). A feature screen that repeats rows
    in a lazy container needs keys of its own, or a test like that one. Keys no
    finding lands on may repeat, such as a glyph's parts or a symbol in
    every row; making those unique would mean an identifier on every drawn
    part, and the first finding on one fails the tour and names the key.
    A new finding fails the tour. A baseline entry that no finding matched
    in a configuration it lists fails as stale, so the file only shrinks
    unless someone adds to it in a reviewed commit.
    Two findings pass on every state instead, each keyed on the component
    that draws it, never on its words. They are the rules of
    `UITests/AuditComponents.json`, one file that both sides read: the tour
    decodes each rule's key (`AcceptedComponentFinding`), and the design
    lint checks every field and refuses one it does not know. No Swift
    source holds a rule. Each rule also gives:
    - **Its owner in code.** The tour accepts the rule's finding on any
      element that carries the identifier, so `component` names the one file
      that may set it: once, through an enum's `static let prefix`, on the view that
      draws the rule's element type. The lint fails other code, in the
      package, the app or the UI tests, that spells the identifier or names
      the enum. The lint reads source text, so an identifier joined from parts passes it.
    - **Its pairs**, for a contrast rule. `pairs` states every token pair the audit could sample
      on the component, with the contrast ratio **computed** from
      `tokens.json`. That is not a measurement; a figure measured from a PNG
      stands only in `reason`, with its run. Each pair gives a ratio, or
      `not drawn` for a fully clear foreground, for each appearance the
      rule's configurations run in and for no other. The lint computes each
      again and fails one under its WCAG 2.2 bar (4.5:1 for text, SC 1.4.3;
      3:1 for an edge, SC 1.4.11), one that is not the ratio stated, one on
      a translucent background, and one `tokens.json` does not declare with
      that bar. Each appearance needs a drawn text pair, and an edge is
      stated against every color `contrastEdges` says it touches. There is
      no lower bar for large text: no rule needs one, and one would have to
      come with a check of the type size.
    - **Where its tokens are**, for a contrast rule. `drawnIn` names, for each token stated, a
      WSIEDesign file whose code refers to it. It may be another file than
      `component`: the scroll page draws the page behind the plate's title.
      This is a presence check, not proof of what is drawn. A finding names the element, not the colors sampled, so neither
      the lint nor the tour sees a component that draws another pair, as
      long as the stated tokens still stand in those files. What is left
      is `gen_tokens.py --check` and the undeclared-pair lint, which hold
      every declared pair to its bar, and the tour's finding count.
    - **Its gate and its Xcode**, for a clipped-text rule, in place of the two
      above. `gate` says what still fails on a real clip, and
      `probedOnXcode` must be the Xcode `.github/macos.env` names. The
      audit's message is that text "may be clipped at larger Dynamic Type
      sizes", so such a rule is honest only while the largest toured size
      judges the same words with no rule. The lint holds it to that: the rule
      names no configuration at an accessibility text size, the matrix has
      one, and there no baseline entry with the rule's identifier, waiver
      or `AuditTimeout` excuses the finding. The ledger refuses any other
      baseline entry there for an element with the same words as one that
      carries the identifier, since the audit may name the row around them.
      Every state is toured in every configuration, and the run summary fails
      when one lacks a state, so a state where the rule matched is judged at
      that size too. A finding there on a screen that cuts the words is owed
      like any other: it passes only when the audit finds nothing on a screen
      that shows them whole.

    The lint also fails a baseline entry that lists a finding a rule
    accepts, since the tour would call that entry stale. Each job writes how
    many findings each rule accepted to `components.txt`; the run summary
    sums them, which shows a jump, and warns for each configuration where a
    rule accepted none. On a full tour such a warning means that the finding
    is gone there, so the configuration or the rule goes, or that the
    identifier no longer reaches the element. In that last case the finding
    itself fails as new. Its line names the element, its identifier and its
    words, with its frame unless it was owed, and says which elements the tour has read on the
    state carry the rule's identifier. Once the rule has matched, it says so
    only when one of them has the same words.

    *Plate button title.* Contrast on a static text whose identifier is
    `wsie.plate`, that and no longer one, in all four configurations. The
    title is `textPrimary` on `background`, and the PNGs of run 49464321026
    show it whole, with the art 31.7 pt or more above it. The frame the
    audit gives the title is the whole button's, art included, so the art,
    which holds no text and is faint against the page, is most likely what
    it samples; no probe without the art has been run. A clip on the
    title still fails, and so does contrast on a subtitle, which carries no
    identifier. Owner: design module maintainer. The rule goes when the
    title's element gets a frame of its own, clear of the art, or when a
    probe on a newer Xcode shows no contrast finding on it.
    *Diet notice line.* Clipped text on a static text whose identifier is
    `wsie.dietNotice`, that and no longer one, in the three configurations at
    default text size. `WSIEDietNoticeRow` sets it on the words of each line.
    A probe (screenshots run 52348402679; the rule's `reason` gives its arms
    and results) showed that the flag varies with the string and the width,
    and that no change it tried to the row clears it, so an entry per string
    would grow with every new notice. Owner: tour maintainer. The rule goes when a rerun of the
    probe's arms n0 (as shipped) and n4 (50 pt narrower) shows no finding,
    when the row's shape changes, or when small-ax3 fails on the line. The
    PNG then decides: a cut line is fixed in the row, and for a whole one the
    tour maintainer reruns the probe at that size and decides what judges it.
    Before each screen's audit the tour reads the element tree and tells the ledger which
    elements the screen shows whole (the frames read inside the audit's
    handler come after the audit scrolls, so they are not what the
    screenshot shows). Whole means inside the clear part of
    the screen: below the status bar and the blur iOS draws under it,
    inside the window, and above a pinned action bar (`AuditFinding.
    clearPart`), or for the bar's own elements inside the bar; and inside
    every scroll view that holds the element (`AuditPlace`), since the tree
    gives a frame to text scrolled out of a card. On nearby-long-names the
    results card's "Close" and heading, scrolled up out of the card, had
    frames over the map, and the audit's contrast findings there were judged
    (screenshots run 52219475722). For the handler's frame only the
    outermost scroll view counts, since the audit's scroll moves the inner
    ones (`AuditScreen.measuredWhole`). Below, "outside the clear part"
    means outside it or outside that scroll view. An element longer than
    such a part, across or down, counts as whole that way, since no scroll
    shows more of it, but it still has to fit the other way. A finding on
    an element the screen does not show whole is owed, not judged: a later
    or earlier screen of the same state where the same audit type ran and
    showed the element whole pays it, and that screen's own finding, if
    any, is judged. At the state's end each unpaid finding goes through the
    baseline like any other, so a fault that is never whole on any screen
    fails unless a reviewer listed it (blind review of PR 3, H1: one name
    flagged under the status bar on 19 AX3 screens). Contrast also depends
    on what lies behind the element where the audit measured it, and the
    handler's frame is that place: in screenshots run 49000989956 it
    measured 30 of 34 new contrast findings under the status bar or at the
    window's bottom edge, on text our pairs put at 15:1. A contrast finding
    measured outside the clear part is therefore one of two kinds. On an
    element its screen does not show whole it is owed, as above. On an
    element its screen does show whole it is judged at once: it fails
    unless `UITests/AuditBaseline.json` lists it or a component rule accepts
    it, and the verdict says where it was measured. It is not owed, because
    the screen that made the finding would then pay it unjudged. An entry
    names the element, not the place, so it also accepts a finding measured
    inside the clear part; the reviewer reads the place from the audit log
    and gives it in the reason. Run 49000989956 had a finding of the second
    kind ('Lotus Thai' at y 2.7, under the clock). In run 51885996591 all 46
    findings measured outside were of the first kind, so no entry was needed
    when this rule came in, and it has not yet judged a real finding. If one
    comes and goes between runs, its entry would be needed in one and stale
    in the next: the design module maintainer then moves the text or probes
    the audit, and does not add and remove the entry by turns.
    The run summary's "Measured outside the clear part" table counts both
    kinds, per type and configuration (each such line in the audit logs
    carries `measured=outside`). The count fails nothing: it depends on
    which text a screen happens to cut, so it moves with the layout, and
    the ceilings it once had let a new fault take the place of one that
    went away. What this leaves open: a finding that is owed and then paid
    passes with no person judging it. In run 51885996591 that was 27 of the
    46; an entry or a component rule names the other 19.
    `gen_tokens.py --check` and the undeclared-pair lint catch such a fault
    only when the colors themselves are at fault, not when something behind
    the text is, and a rise past a ceiling, which failed the run while
    there were ceilings, now shows only in the table. The tag, the table and
    `AuditTypePolicy.judgedWhereMeasured` go when the table shows 0 in all
    four configurations of a tour run. Owner: design module. The count will
    not reach 0 while the audit measures text that the status-bar backdrop
    (section 2, Scrolling) hides. Run 49052112064 counted 57 (10 large
    light, 18 large dark, 13 small default, 16 small AX3): 33 under the
    backdrop and 24 at the window's bottom edge or under the pinned bar.
    Text clipping does not depend on what is behind the text, so a
    clipped-text verdict does not say where it was measured.
    Under the pinned action bar only the bar's own elements count as whole
    (`AuditScreen`): a page element under the opaque bar does not, as under
    the status bar. This rests on one assumption: the
    frame the handler reads is where the audit measured the element. Each
    finding's line in `<state>.audit.txt` gives that frame, the frames
    read before the audit (`before=`) and the outermost scroll view that
    held each (`outermostScrollViews=`); a contrast finding whose handler
    frame matches neither the pre-audit frame nor any position a scroll of
    the page could give, or a finding measured inside the clear part whose
    PNG shows clear contrast where the handler frame says it was measured,
    would show the assumption failing.
    The tour measures the clear part's top as the top of the gallery index
    heading right after launch (78 pt on the large phone, 63 pt on the
    small one, at every text size), at the start of a run and again at the
    end, and writes both reads to `clear-top.txt`. The measure assumes the
    heading is the first element below the status bar and stays put, and
    the tour holds it to that (`ClearTop`): it fails when an element starts
    above the heading without holding it, such as a navigation bar or a
    banner, or when the two reads differ by more than
    `AuditScreen.frameNoise`, so a move of one pixel (1/3 pt at 3x) fails. The
    same check runs on the first screen of every state, with the state's
    ready element in place of the index heading, so a page with a bar over
    its first heading fails there and not only on the index. An element
    whose frame holds the heading's is a container whatever its
    type: iOS 26 puts a full-window `Toolbar` in every page's tree (run
    49000989956), so a list of container types cannot stay complete. A
    ready element taller than the screen, such as Nearby's results card,
    counts only down to the window's bottom, since no frame of the window
    holds the rest (nearby-long-names, run 52202490380); a bar over its top
    does not reach that far, so it still fails. An
    element of type Other never counts in two cases, both from run
    49052112064: when it has no label and no identifier, which makes it
    layout or decoration such as the status-bar backdrop (section 2,
    Scrolling), and when it is narrower than `size.minTapTarget`, such as
    the scroll indicator and its thumb, since a strip that thin cannot be
    a bar over the heading. The second case goes by width, not by the
    indicator's label, so no list of system labels has to stay complete.
    Every other element counts, a labelled Other at least that wide
    included: SwiftUI shows a bar whose children are combined as one
    labelled Other. `gen_tokens.py` copies the token into TourAudit
    (`AuditTokens`), which cannot import WSIEDesign. A
    screen with a bar above its first heading needs its own probe. Where a
    drag stops varies by a few points, and findings on cut or covered
    elements came and went with it (runs 48893677803 and 48915843364);
    owing keys them to the element, not to the screen.
  - Each exemption records its reason, the gate that replaces the audit,
    its owner (design module), when it goes back to failing, and the Xcode
    it was probed on. The lint fails when `.github/macos.env` names another
    Xcode, and the tour fails when it runs on another Xcode
    (`WSIE_TOUR_XCODE`, set by `run_tour.sh`), until someone reruns the
    probe there and updates the record.
  - **Contrast.** Our own math gates contrast (next item). The audit's
    contrast check samples pixels at a scroll position it picks and flags
    pairs we compute at 7 to 15:1. It goes back to failing when a probe on
    a newer Xcode shows no contrast finding on a pair our math passes.
  - **Clipped text.** A finding fails when it names an element
    `.wsieLineLimit` caps in that configuration (an id in
    `WSIELineLimitID`, at default text sizes), unless a waiver names it.
    On other text it is ratcheted. The audit predicts clipping; the tour
    measures it. It flagged uncapped text that wraps in full at AX3 and
    fits its frame at default sizes, and a probe (screenshots run
    48734451280) showed the flag follows the string, not its position,
    font or grouping, and clears with tracking or uppercase off while other
    strings in the same style pass. The gate instead: the AX3 tour
    configuration, the lint refusing `.lineLimit`, `.truncationMode` and
    fixed heights on text (section 6), and the baseline, which fails on
    every new finding. It goes back to failing when a probe on a newer
    Xcode shows no finding on uncapped text that the PNGs show whole.
    A gallery section title (`WSIEGallerySection`) names a sample and never
    ships, so it is `callout`, in sentence case with no tracking, rather
    than the shipped `eyebrow`: as an eyebrow, one title in five needed a
    baseline entry for this false flag, and so would new ones. Setting
    the titles as eyebrows again fails the tour with those findings. The
    shipped eyebrows stay as designed and are still audited, in the type
    page's sample and in the components that draw them.
  - **Clipped-text waivers** live in one data file,
    `UITests/AuditWaivers.json`, never in code comments, and only for an
    element that truncates by design at default sizes (a place's meta line at
    two lines). Each entry gives the state and the type, as a baseline entry
    does, the element's accessibility identifier, the tour configurations
    (default text sizes only; nothing truncates at accessibility sizes)
    and the reason, so a waiver for a line on one page does not cover the
    same line on another. Its `type` must be one the policy ratchets
    unless capped (`textClipped`), and its `identifier` a
    `WSIELineLimitID` value. The tour fails on a clipped-text finding on
    capped text that no entry names, and, at the end of each state it ran,
    on an entry for that state that matched nothing in a listed
    configuration.
    The lint checks the fields, the state and the type,
    that some view passes the id's case to `.wsieLineLimit(…, id:)`, and
    fails past 10 entries; a longer list goes to the design owner first.
  - **An audit call that does not finish** (the audit gives up on its own
    clock) fails the tour, unless an `AuditTimeout` in the policy names
    its state, type and configuration, with an owner and a removal
    condition. An entry means "this call may fail to run here", on any
    screen of the state. Each entry gives its cause as far as it is
    known. On gallery-places it goes with where the page rests: in the
    jobs at hand from four runs, over every state, 10 of the 128
    contrast calls with a text wholly under the status bar (its whole
    frame between the top of the screen and the bar's lower edge) ran
    out of time, two of them on gallery-places-06 in small-ax3, and none
    of the 798 with no text even partly under it. What else it takes is
    not known (the entry's reason gives the runs and the rest of the
    count). On gallery-longPlaces the call ran out of time on the same
    three screens in run after run, at recorded loads from 14 to 486,
    and has since run on two of them (the entry's reason gives the
    runs). Where a call keeps running out of time on the same screen,
    the entry names that screen, per configuration, as a known non-run
    (`KnownNonRun`), with the run whose PNG was measured and its text
    contrast measured by hand from that PNG (every text shown whole
    below the status bar, its glyph pixels against its frame's commonest
    colour), in its `measured`; the entry's reason gives the lowest. The
    floor below does not count a screen whose call ran out of time in
    every configuration that has it, each naming it as a known non-run;
    a screen whose call left no row still fails, since no timeout allows
    a call that never logged.
    The tour reports such a call as "a known non-run in
    AuditPolicy.swift; not judged by the audit; measured by hand in run
    N", and the run summary lists it every run the same way. The summary
    also lists a known non-run whose first call ran, or whose screen is
    no longer on the page, so the entry can shrink, and says when the
    run is not full and so counts toward none. One whose call ran only
    as a second one (below) it lists as staying. A non-run on any other
    screen of the state still falls under the floor. The design lint
    checks that each known non-run sits in its timeout, names one of the
    timeout's configurations and a screen of its state, and gives the
    run and the ratios, the lowest at least 4.5:1: a lower ratio is a
    contrast fault to fix, not a call to stop judging. Owner: design
    module maintainer. A known non-run goes when a probe finds the cause
    and the page or the tour changes so the first call runs, or after
    two full runs in a row that run the first call on its screen or no
    longer have the screen. While its screen needs a second call it
    stays, and so does its timeout: without the entry those retries
    would count toward the ceiling. In a row means consecutive full runs
    of the page as it now stands, on any branch; a later run of that
    same page, full or not, where the first call times out there breaks
    the row. A timeout's own `removeWhen` counts runs the same way, over
    every screen of the page; a single known non-run goes by its own
    rule, whatever that says. A second call that ran on any other screen
    counts as run for the timeout: its retry counts toward the ceiling
    with or without it. A call that ran where a timeout allows it not to
    is no fault. A call that did not run skips the stale check only for
    the elements that screen showed, so the rest of the state is still
    checked. Fix the page first where
    it shows more than an app screen would. The contrast call's time
    rises with the answer cards with a glyph shown whole: on the largest
    phone, gallery-questions-04 took 8.0 and 8.9 s with 8 of them (run
    49464321026). Taller titles then moved the page down 12 pt and put
    10 whole on that screen, and the call ran out of time there in both
    large configurations, retry included (run 51852284315). A question
    asks with at most six cards (section 2), so the page is now two,
    `questions` and `answers`, with at most six such cards whole on any
    screen; screens with six took 3.1 to 7.4 s on that phone, the three
    plain yes, no and not sure rows above them included.
    Only the time-limit error counts
    (`AuditCallError.timeLimit`, the domain and code such calls threw in
    runs 49098849350 and 49104220515); a call that ends with any other
    error, or on a state, type or configuration no timeout names, fails
    the tour.
    **The floor.** Across the configurations of one run, each screen of a
    state a timeout names must run the timeout's type in at least one
    configuration that has the screen (screens are matched by PNG name;
    a screen only small-ax3 reaches has only small-ax3 to cover it), or
    `contact_sheet.py` fails the run. The floor is weaker than one check
    per configuration: a dark screen whose contrast call did not run counts
    as covered when the light configuration ran its screen of the same
    name, though the colours differ. The run summary marks such a call
    "not judged in dark (or light) this run" when no configuration of its
    colour scheme (`appearance` in UITests/TourMatrix.json) ran the
    screen; a configuration the matrix does not name counts as a scheme of
    its own. The design lint checks that every matrix row gives
    `appearance: light` or `dark`, the same in every row of one
    configuration. A floor failure names the tour jobs that have the
    screen: for a sharded configuration, the shards whose timing file
    names the state, or every shard when none does. The remedy is to rerun
    each of those jobs once with its own "Re-run this job", which also
    reruns the contact sheet; "Re-run failed jobs" reruns only the sheet,
    since the tour jobs passed. A screen that fails again at a low load
    suggests the page. The floor reads the timeouts from `AuditPolicy.swift`
    with the parser the lint uses (`audit_timeouts` in `tour_plan.py`), so
    an entry the lint cannot read fails the lint, not the floor. The run summary lists
    every call that did not run, in any state, with the host's one-minute
    load when it ended. Then, for each timeout, it says whether every
    screen of the timeout's state ran the timeout's type in every
    configuration that has the screen, the fact the timeout's removal
    condition reads. It says so only for a full run, where every
    configuration in the matrix logged calls for every tour state and
    every job left its baseline; an `only:` run, a run with a job's
    artifact missing, one with a job that stopped partway through a
    state, or one with a job whose simulator booted a second time
    counts toward no timeout. Owner: design module maintainer, who removes a timeout after
    two full runs in a row meet its removal condition. The floor goes
    with the last timeout.
    Each state's `<state>.calls.tsv` records every call's screen, type,
    time, result (ran, did not run or retried) and the host's one-minute
    load (`getloadavg`; the simulator shares the host's kernel), and the run
    summary shows the slowest call and the calls that did not run or were
    retried per type. A row in another shape stops the contact sheet, since
    dropping it could hide a call that did not run. The `longPlaces` gallery
    page is a stress page for the place row, not a screen: it shows as many
    rows as the service can return (`PlaceFilters.maximumLimit`; the lint
    checks the two match), while Nearby shows up to three (sections 2 and
    3). The tour times the audit on it and sees two-digit numbers there.
  - **A call the host was too slow for** gets one more call. A call that
    ends with the time-limit error on a state and type no timeout names
    runs once more (`AuditLedger.retry`). If the second call finishes, its
    findings are judged as usual and `<state>.audit.txt` gets a `retried`
    line (state, screen, type and the first call's seconds), which fails no
    test; if it times out again, it fails as above. A type a timeout names
    is not retried in place on its state (run 49195459523's three second
    calls there timed out too; the floor covers them), nor is a call that
    judged a finding before it ended, since the ledger already holds those
    verdicts.
    Evidence: screenshots run 49149211578, attempt 1, small-ax3 shard 2 of
    2: gallery-index-01's elementDetection call gave up after 18.9 s, where
    it took 2.3 s and 2.2 s in that configuration in runs 49098849350 and
    49104220515, and 1.4 to 3.0 s in every configuration of the three runs.
    It is not the first audit after launch being slow: every state launches
    the app, and over the three runs' 3,787 calls a first screen's calls
    have the same median time as later screens' (elementDetection 0.7 s
    against 0.6 s). The contact sheet lists the retried lines and fails a
    run that retried more than `AUDIT_RETRY_CEILING` (1, in
    `scripts/screenshots/tour_plan.py`) calls in one configuration, so a
    slow host cannot hide a screen that now needs a timeout. Owner: design module.
    Remove the retry in place, the ceiling and this rule when 10 screenshots
    runs in a row retry nothing in place (the next rule's move has its own
    condition): one sighting in the three runs with call logs puts
    the rate near one run in three, and at that rate 10 clean runs in a row
    come by chance under 2% of the time ((2/3)^10 = 0.017).
  - **A second call with a text under the status bar** comes after the tour
    moves the page. When a text rests wholly between the top of the screen
    and the clear part (`AuditScreen.hidesText`), a call that ran out of
    time runs again once the screen's other calls end, with the page
    `TourStep.retryMove` lower than it was shown, on a state a timeout names
    too. In runs 5 and 6 of PR 70 (seven tours), 4 of the 30 last screens
    with a text wholly under the status bar ran out of time on contrast, and
    none of the 244 others did; second calls in place ran out too. The moved
    screen gets its own `<state>-<NN>-moved.png`, its findings carry that
    name, and the scroll log says how the move ended; `<state>.calls.tsv`
    keeps both calls under the screen's own name, so the floor counts the
    second. The `retried` line names the PNG; the contact sheet does not
    show it. An element that only the first call's screen showed whole fails
    the state, unless the second call ran out of time too, which fails or is
    allowed as above; only the tour's own last line is let off, as the move
    can push it off the screen. Elements are told apart by type, identifier
    and words, as in every ledger rule, so one lost by the move passes if
    another screen shows its double. If the page cannot move that far, the
    second call runs where it rests. The summary lists every retry; all
    count toward the ceiling but one on a known non-run of that
    configuration. No Mac run has shown yet that the move works. Owner: tour
    maintainer. Remove the move when a probe on a newer Xcode shows no
    timeout with a text wholly under the bar.
  - **A simulator that stops answering** stops the tour well before the
    step limit. XCTest prints a step line for every step;
    `scripts/screenshots/watch_tour.py` runs the tour's xcodebuild and,
    when no step line comes for `SILENCE_LIMIT` seconds before the test
    case ends (passed, failed or skipped, the last as run 49080437058
    printed it), stops that xcodebuild (nothing else) and fails with "the
    simulator did not answer", the tour state it was in and the last step
    inside it; outside a state it names the last step and the state before
    it, if any. Before the first step the silence includes xcodebuild's
    own setup, so that message
    names no simulator: it gives xcodebuild's longest wait between lines,
    the phase it fell in (a line of words alone, such as "Resolve Package
    Graph") and when the test runner started. Screenshots job 151245140691
    (run 49165853518) waited 222 s there while xcodebuild resolved the
    package graph again, and its runner started 20 s before the stop; the
    other jobs of that run resolved it in 11 to 22 s. So `run_tour.sh` runs
    the tour from the `.xctestrun` file the `build` job wrote, not the
    project and scheme, and xcodebuild no longer opens the project there. What
    xcodebuild prints while it stops, such as the result bundle's path,
    reaches the job log and the log file before that message
    (`DRAIN_WAIT`). The uploads still run. After the test case ends,
    xcodebuild writes the result bundle with no step lines. If its output
    is still open `END_LIMIT` seconds later and xcodebuild has exited (a
    child holds the pipe), its status stands, as a warning when 0. If
    xcodebuild is still running, the bundle did not close: the watch stops
    it and fails with 1, and the message gives the test case's verdict
    (a passed tour still fails, since the bundle is the artifact) and the
    status xcodebuild gave when stopped. `END_LIMIT` keeps the silence
    limit's rule: four times the longest normal bundle write, 100 s after
    a failed tour (run 49073425243); raise it only with a run whose bundle
    took longer and then closed. `STOP_GRACE` (150 s) acts only on a run
    already failing, so it keeps no such margin. The silence limit
    is set only there, at more than four times the longest normal silence:
    65 s from xcodebuild's start to the first step line, and 29.5 s between
    steps (run 49104220515, small default, while the first app launch
    set up its automation session). Run 49073425243 waited
    2461 s on one app launch. XCTest's own time allowance cannot do this:
    it covers the whole tour, one test, and its message cannot name the
    state. `scripts/tests/test_screenshots.py` replays both runs' logs
    through the rule. Owner: design module. Raise the limit only with a
    passing run whose step log shows a longer normal silence, never to let
    a hang pass. A hung run is not retried; the next run tells a hang from
    a fault. Both hangs inside a state so far (runs 49073425243 and
    49181633977) stopped at the same step, "Launch": the result bundle's
    session log shows xcodebuild asking CoreSimulator to launch the app
    and no answer coming, no app process starting, and the test runner
    and xcodebuild still trading launch-status calls every 0.2 s. Why the
    simulator did not launch the app is in its own log, which the bundle
    does not keep. So before it stops a hung xcodebuild, the watch runs
    `scripts/screenshots/stall_capture.py`, one file per record in
    `build/logs/stall-<config>`, which the diagnostics artifact uploads.
    It runs in three phases, each with its own time limit, so the process
    list shows the machine as the hang left it: first the host's
    processes, memory, load and disk, the simulator list and the
    simulator's launchd jobs (`LISTS_LIMIT`); then a sample of
    CoreSimulatorService (`SAMPLE_LIMIT`); then the simulator's log from a
    minute before the silence, counted back past the first two phases
    (`LOG_LIMIT`). The log keeps only the
    processes that launch an app (`LAUNCH_PROCESSES`): unfiltered, 10 s of
    it came to 4.9 MB, 99% from other daemons (run 49195618368), so six
    minutes would be too big to read or upload. A command that runs out
    of time says so in its file; it gets SIGTERM, then SIGKILL after
    `STOP_GRACE`, because SIGKILL on simctl cannot reach the `log show` it
    started inside the simulator. `run_tour.sh` runs the same capture,
    on the same window, before every tour: a command that
    fails gives a warning and a job-summary line, so a capture that no
    longer works on the runner shows before a stall needs it, and the job
    log gives each record's time and size, which sets `LOG_LIMIT`. A
    broken diagnostic does not fail the job; only the script failing to
    run does. That check also found the host loaded far past its 3 CPUs
    (load 454, 470 and 269 over 1, 5 and 15 minutes, 75 MB free), so the
    watch adds a line with the host's load, free memory and five busiest
    processes (each marked as the simulator's or the runner's) at the
    start of every tour state, to set a stalled run beside a clean one.
    No rule acts on those numbers yet.
  - **Load.** In run 49211540598 the host's load stayed at 365 to 624 through
    whole tours on 3 CPUs, with 73 to 75 MB free, and the simulator's own
    processes held most of the memory. Two fixes, each behind its own
    switch in the tour job's `env` (`QUIET_SIM`, `SIM_LOG_ONLY_ON_STALL`;
    "on" turns one on), so one can be turned off when a result is unclear.
    First, `scripts/screenshots/quiet_sim.py` runs between the boot and
    the tour: it waits for the simulator's launchd to answer
    (`READY_CAP`, with a summary line when the wait runs out), then
    disables and boots out each service in
    `scripts/screenshots/quiet_services.txt`. Disable alone stops only the
    next start and bootout alone lets launchd start it again, so it does
    both, then reads the job list and the disabled list back. A service
    that is not stopped and disabled gets one more pass, if the step has the
    time; `docs/app-spec.md`, 7.1, has the figures and says when to
    change this. The file
    keeps each service with the reason the app never uses it, and a keep
    list of what the tour needs (SpringBoard, backboardd, runningboardd,
    testmanagerd, the accessibility services, locationd and the map
    services); the script refuses a stop entry that matches a keep entry.
    A service that will not stop or comes back is a warning and a
    job-summary line, never a failure; the step may fail on an error it
    did not expect, and the tour runs after it all the same. A simulator
    that is not Booted is left alone for the tour's booted check. Second,
    the check before the tour
    no longer reads the simulator's log; a stall still does. Every
    capture also reads the host's log of CoreSimulatorService and
    simdiskimaged over its own window. A stall's capture also reads it
    back to the boot step (`SIM_BOOTED_AT`) in a record
    of its own: `log show` prints the oldest line first, so a long read
    that runs out of time would lose the stall's minutes. `run_tour.sh`
    first checks that the simulator is Booted: in run 49211831478 the
    simulator had shut down before the tour, and the tour's first simctl
    call failed with no record of why. Now a simulator in any other state
    gets a capture, quoting the host log lines that say why a simulator
    stopped, then a second boot (`simctl bootstatus -b`, as in the boot
    step). If that leaves it Booted, the tour runs and the contact sheet
    lists the job under "Simulator booted again before the tour", noting
    that the quiet step did not run again, so that job's timings are not a
    quiet simulator's. Its seconds stay out of `TourWeights.proposed.json`,
    and the run does not count as a full run toward removing a timeout
    or a known non-run, for the same reason (`rebooted_jobs`), though a
    call that times out in it still breaks a row; if not, the job fails
    with the state and the reason. Run 49420479748 lost two
    shards this way with only a build between the boot and the tour
    (the quiet step was not in that run, and it never shuts the simulator
    down); the workflow calls `simctl shutdown` only after the tour. Another project on the same
    runner image saw its simulator shut down "because a path is on an
    unmounting volume". Each load fix stays while the per-state host
    lines show more free memory or less load than run 49211540598 and no
    stopped service among the busiest five; it is turned off when the app
    fails to launch, a screen loses an element, or the numbers do not
    move.
- Text pairs meet 4.5:1 and UI parts 3:1; `design/contrast.md` lists every
  checked pair, and `gen_tokens.py --check` fails if one drops below. Each
  edge in `contrastEdges` is checked against the fill it outlines and the
  colors around it, not only the page. Skeleton rows (`shape`) need
  1.25:1: they carry no information, but must be seen. The design lint
  makes this math a gate: it fails on any color pair a view draws that
  `tokens.json` does not declare (section 10). Do not change a token to
  please the audit's contrast report; change it only when our math fails.
  Placemats are decorative (1.7-3.2:1 against the page); never put text on
  a placemat.
- Glyphs are hidden from VoiceOver; the dish or cuisine name is always
  printed beside them.
- State is never shown by color alone: selected chips get a checkmark,
  closed places say "Closed now", diet notes have an icon and words.
- Reduce Motion, Reduce Transparency (use opaque `surface` for the bottom
  bar) and Bold Text: no tour configuration turns them on, so no screenshot
  or audit checks them. Unit tests check the logic: `DesignLogicTests`
  shows that Reduce Motion plays only the reveal and turns every motion
  into a fade, and that Bold Text moves each face one step heavier
  (Regular to Medium, Medium to Bold; Bold and Display Bold stay, when
  `legibilityWeight == .bold`). Whether the screens look right with them
  on is not checked. This also rests on an unverified belief that
  `Font.custom` ignores Bold Text; see `docs/compile-risk.md`, "Bold Text".
- **Announcements.** Every VoiceOver announcement goes through
  `WSIEAnnounce.post(_:)` (`Announce.swift`), which posts
  `AccessibilityNotification.Announcement`; the lint fails an announcement
  posted anywhere else (section 10), so there is one place to read them
  all. Announce only a change the user's focus did not move to, such as
  the revealed dish; never what they just tapped.

## 10. Checks, gallery and screenshot tour

These rules are enforced by checks, not by review.

- **Tokens.** `python scripts/gen_tokens.py --check` fails if the generated
  Swift, the launch color or `design/contrast.md` is stale, or a text pair
  is under 4.5:1 (UI parts and edges 3:1, skeleton shapes 1.25:1). An edge whose colors are
  already a text pair is held to the text pair's 4.5:1 and gets no second
  row. `node design/glyphs/build.mjs --check` and
  `python scripts/gen_glyph_assets.py --check` do the same for the glyph
  SVGs and the glyph catalog.
- **Dish art.** The design lint runs the seven checks of
  `scripts/gen_dish_art.py` on every catalogue dish: Bare (some food
  shows, more than a sauce),
  Base (the vessel shows only the dish's food), Trace (each topping draws an
  ingredient), Class (nothing a claim excludes, no likeness across a diet
  class), Coverage (each ingredient has a row or is listed as not drawn),
  Dead data (no unused glyph, row or unknown name) and Placeholder (no dish
  is the empty plate). It fails too if `DishArt.json` is stale. The rule and
  the checks are in `design/glyphs/README.md`, Dish art.
- **Design lint.** `python scripts/lint_design.py` scans WSIEDesign (not
  generated files), `App/` and every target in `Package.swift` that depends
  on WSIEDesign, read from the manifest; it fails if a Swift file outside
  those imports SwiftUI, and if a WSIEKit file that imports no Apple
  graphics module calls `CGRect(x:y:width:height:)` or reads `minX`,
  `maxY` and the like, which Foundation lacks on Apple platforms
  (docs/compile-risk.md). It fails on:
  - a style argument (`foregroundStyle`, `background`, `fill`, `stroke`,
    `tint`, `shadow(color:)` and the like) that is an implicit member other
    than a `.wsie` name or `.clear`, so `.tertiary`, `.tint` and
    `.ultraThinMaterial` fail; any color, material or gradient built in a
    view (`Color(…)`, `Color.init(…)`, `Color.red`, `LinearGradient(…)`);
    color literals; and a color constant set from a system style;
  - any `.font` or built font outside `Typography.swift`, and any
    `.lineLimit` or `.truncationMode` there too (section 6);
  - a Dynamic Type clamp (section 6);
  - a `LazyVStack` or `LazyHStack` (section 6);
  - a fixed `height:` or finite `maxHeight:` on a view that may hold text
    (section 6);
  - `.wsieShadow` on anything but a filled shape, and `.shadow` outside
    `Elevation.swift` (section 1);
  - `.presentationDetents` on a sheet (section 2, Sheet);
  - a number other than 0 and 1 anywhere but a count: a call argument
    (`padding`, `safeAreaPadding`, `contentMargins`, `aspectRatio`,
    `asyncAfter`, `Task.sleep`, a default argument), a bare literal in an
    expression, and a named constant whose value reaches such a call, in
    any scanned file, directly or through other constants. Counts pass: the
    `count:` and `number:` labels, `ForEach`, `prefix`, `suffix`,
    `dropFirst`, `dropLast`, `isMultiple`, `fractionLength` and
    `wsieLineLimit`;
  - large text, soft hyphens and selectable text outside the rules of
    section 6; a line limit on a place name, and a spaced dot in copy
    outside `WSIEMetaLine` (section 2, Place row);
  - motion API outside the three motion files unless its argument is a
    `.wsie` name; `withAnimation`, curves, `Animation`, `Transaction` and
    any Reduce Motion read outside `Motion.swift` (section 4);
  - an audit exemption probed on an Xcode other than the one
    `.github/macos.env` names, or a tour copy of the line-limited ids that
    differs from `WSIELineLimitID` (section 9), or its copy of the primary
    button's prefix from `WSIEPrimaryID`;
  - a malformed entry in `UITests/AuditWaivers.json`: a waiver that lacks a
    field or has an unknown one, names a state the tour lacks, a type the
    policy does not ratchet unless capped, an id outside `WSIELineLimitID`,
    an id no view passes to `.wsieLineLimit(…, id:)` or an AX
    configuration, or repeats a state, type and id in a configuration; and
    the list past its cap (section 9);
  - a malformed entry in `UITests/AuditBaseline.json`: one that lacks a
    field or has an unknown one, gives no reason, names a state the tour
    lacks, a type the policy does not ratchet, no element type, a label not
    in its lower-case form or an unknown configuration, or repeats a state,
    type and element (section 9);
  - a rule of `UITests/AuditComponents.json` that lacks a field or has an
    unknown one, names a token, bar, element type, audit type or
    configuration the lint does not know, states a ratio that misses its
    bar or is not the computed one, or whose identifier or tokens are not
    where it says; or one for clipped text that names an accessibility text
    size, or whose finding a baseline entry or an `AuditTimeout` excuses
    there, or that was probed on another Xcode (section 9);
  - an `AuditTimeout` that names a state, type or configuration the tour
    lacks, lists no configurations, or is written in a shape the lint
    cannot read; and a `longestPlaceList` in the gallery that differs from
    `PlaceFilters.maximumLimit` (section 9);
  - a color pair `tokens.json` does not declare: text in a color on the
    page grounds (`contrastGrounds.page`) or on a fill around it, a
    `.background` or `.fill` a pair does not name the view in (`views`), or
    a stroke that is not an edge in `contrastEdges` or a decorative ground;
    and a `views` claim the view no longer draws. A fill other than the
    page grounds is drawn only in WSIEDesign. Text and symbols that sit on
    such a fill count as the filled view's: those of each custom view it
    shows (and theirs, down to a view with a fill of its own), and, when it
    takes views from its caller (a generic `View` parameter, a view builder
    or `AnyView`), those inside every call of it. The filled view names
    each of those pairs in `views`, so a child's color on a parent's fill
    is checked like the parent's own;
  - a figure and its unit joined by a plain space in copy (section 6);
  - two or more text buttons in one `HStack` (section 2, Top bar);
  - diet claim words in copy, and "Ask without" words outside `Diet.swift`
    (section 2, Diet note);
  - an announcement posted outside `Announce.swift` (section 9,
    Announcements), and an `.accessibilityIdentifier` chained onto a Yelp
    part (section 2, Rating line);
  - a chip whose label is not in `WSIEChipLabelLayout` (section 2, Chip);
  - a tour copy of a gallery id or value that differs from WSIEDesign's:
    the chip ids, their "On" and "Off" and `chipHeight`, the one-line text button's id,
    the top bar ids, each checked by `TourChecks.topBarLabelsStayOnOneLine`,
    the segmented control ids and the joins of a segment's id and value,
    the icon menu's id and label, the `WSIEYelpID` ids, and the field id
    prefix, with every `WSIEGalleryFieldState` checked by
    `TourChecks.fieldsReadTheirMessage`;
  - a line of gallery code outside a `#if DEBUG` block (one block or several per file),
    or a gallery name outside a `#if DEBUG` block.

  Most rules are allowlists: a style argument, a motion argument and a
  number pass only in the forms above. These stay denylists, because the
  lint reads text and has no type checker:
  - Color types. `Color.x` and `Color(…)` fail for the types the lint
    names (`Color`, `UIColor`, `CGColor`, the materials, gradients and
    system shape styles). A new style type SwiftUI adds passes until it is
    listed.
  - Style values in variables. `.foregroundStyle(color)` passes; the lint
    cannot see where `color` came from. The color-pair check and a color
    constant set from a system style (`let c: Color = .red`) cover the
    common paths; a function that returns `.red` from a `switch` does not
    fail.
  - Motion and clamp modifier names. A new SwiftUI motion or text-scaling
    modifier passes until it is listed.
  - Text-free views. The fixed-height rule trusts the names it lists as
    holding no text (shapes, `Image`, `Color`, `Divider`, `Spacer`); any
    other name counts as text.
  - Number flow. The lint follows a constant by name across scanned files,
    not through function returns, initialisers or targets outside the scan
    list; the allowed count calls are matched by name, not by type.
  - Rows of buttons. The rule counts `WSIETextButton(` written inside an
    `HStack`; it cannot see one drawn by a `ForEach`, by a view the row
    names, by an `HStackLayout`, by a `GridRow`, or by a `WSIEAdaptiveStack`
    (a plain row below AX1), nor one written `.init(`, two compact buttons
    side by side, or a row whose `{` starts its own line. It counts a
    button in an `.overlay` or `.sheet` closure inside the row, in a
    container it does not know, and in both branches of an `if`/`else`;
    where only one shows, use the allow marker.
  The owner of each list is the design module; a rule moves to an
  allowlist when the lint can read types (for example through
  SwiftSyntax), which removes these gaps.

  A real exception takes `// design-lint: allow <reason>` on its line; a
  missing reason fails. The generator checks, the lint and the script tests
  run in `ci.yml` (`design` job) on every pull request.
- **Gallery.** `ComponentGallery` shows every component in every state
  above. Debug builds open it with the launch arguments
  `-uitest-fixture gallery` (and `-uitest-gallery-page <id>` for one page).
  It never ships: besides the lint, CI's macOS job builds Release and fails
  if a gallery name is in the app.
- **Tour.** `UITests/TourRegistry.swift` lists one line per state. The tour
  launches each state, saves a PNG and the accessibility tree, and runs
  `performAccessibilityAudit` once per audit type under the audit policy
  (section 9), saving `<state>.audit.txt` (failing findings),
  `<state>.reported.txt` (baseline and waived findings), `<state>.calls.tsv`
  (each call's time and result) and, per configuration, `baseline.json`
  (every ratcheted finding seen). One call per type, because a single call
  for every type timed out on the longest page (screenshots run
  48714540114) while each type alone takes under 6 s (run 48719310864). It
  scrolls each page until a drag leaves the `tour.end` line in place,
  measuring each step from where the screen was shown (the audit can
  scroll the page and leave it moved), then checks that line is on screen
  and clear of the pinned action bar (`pinned.action.bar`). A step ends
  at the first rest past where the screen was shown, so it takes no drag
  when the audit already left the page there, and it must end with the
  next screen overlapping the one shown: less than the height of the
  part that shows the page (clear top to the pinned bar, or to the
  window's bottom, inside the scroll view that holds the end line;
  `AuditScreen.visible`) down, or the
  tour fails with the reads, since a strip between the two screens would
  be neither shot nor judged. The audit has never left a page further
  down: in 541 screens of runs 49098849350, 49104220515 and 49149211578
  it moved the page up 281 times and down none, and every step was at most
  one drag (410.67 pt on the large phone, 361.33 pt on the small one). After the
  audit and after each drag it waits until two reads of the end line in a
  row agree to `AuditScreen.frameNoise` (`restInterval` apart;
  `TourStep`, tested without a simulator), so no step starts from a
  moving page and no screen after a drag is shot while the page still moves (gallery-chips
  at AX3 was shot 6 pt short of where it came to rest, run 49092293282); a
  page still moving after `maxRestReads` reads fails the tour, and the
  scroll log gives each step's wait and how it ended. The check that each
  place has its pin (`nearbyPins`) uses the same pause between its reads,
  and no run has yet shown that it outlasts a pause in the motion of
  Apple's map. Owner: tour maintainer (a role). The scroll log starts with
  each read's time and pin frames. The check stops at its first two equal
  reads with no fault, so set the last read beside the pin frames in the
  state's `tree.txt`, saved after the last screen. A `nearby-apple-map`
  run confirms the pause when the pins kept their places on the map there
  (a scroll moves them all alike); if they did not, the map gets a pause of
  its own. Either way this note goes. Screenshots run
  49098849350 waited
  534 s over 205 steps (mean 2.6 s, median 1.4 s, longest 17.5 s): 1.2
  min in large light, 1.4 in large dark, 0.9 in small default and 5.4
  across the two AX3 shards. gallery-longPlaces took 277 s of it, up to
  17.5 s a step at AX3. The tour accepts that wait so no screen is shot
  while the page moves. A row that scrolls sideways (`WSIEChipRow`) cuts
  its last items off at the screen's edge, where the audit cannot judge
  them. So on the first screen that shows a cut row whole, inside
  the scroll views around it too, the tour also
  drags the row sideways, half its width a step, and shoots and audits a
  screen per step until the last item shows whole (`TourRow`). These
  screens take the next numbers of the state. In a row the tour drags, an
  item that shows whole on none of them fails the tour, so a cut item there
  never needs a baseline entry. The tour drags a row only where it shows
  whole; it fails a state with a cut row it never dragged, and names the row.
  The `coveredEnd` gallery page
  lays the bar over its end line on purpose, and the tour fails unless the
  check reports it.
  The lint fails if a gallery page has no tour line. New screen states add
  one line there.
- **Workflow.** `.github/workflows/screenshots.yml` runs the tour on the
  largest iPhone (light, dark) and the smallest (default, AX3), and uploads
  the PNGs and one contact sheet per state. No configuration fits in one job
  under the 30-minute rule (below), so each runs as shards, and a full
  tour is thirteen tour jobs. The `shard: k-of-n` rows of
  `UITests/TourMatrix.json` (the full tour's jobs, which the lint holds to
  one shape) are the one place each configuration's count lives; AX3, the
  longest tour, has the most.
  - *The build.* One `build` job builds the app and the UI tests for
    every tour job of the run (`docs/app-spec.md`, 7.1). Its build step
    took 136 s in run 52017769074 (2026-12-27), against a median of 11.4
    minutes inside each tour job before, beside a booted simulator.
  - *Uploads.* After the tour step the simulator shuts down, and each
    upload has its own 4-minute limit and `continue-on-error`, so a slow
    upload fails its own step and the job keeps the tour's verdict instead
    of running into the job limit and ending cancelled. Run 49298902590
    spent 1231 s uploading a 256 MB screen recording that the test run
    attached by itself; the scheme now sets
    `captureScreenshotsAutomatically: false`, and `run_tour.sh` prints the
    xctestrun's capture settings so a run shows whether that reached the
    test. `TourUploads` (`scripts/tests/test_screenshots.py`) holds each
    later step to a limit, `continue-on-error` and `always()`, and the
    set-up, simulator quieting, tour step and later steps to the job
    limit, with the job's comment giving the same figures.
  - *Scope.* A `scope` job (`scripts/screenshots/tour_scope.py`) picks the
    run's states and jobs. A draft pull request tours the areas it changes,
    and gallery-index, one job per configuration, or the full tour in the
    cases `docs/app-spec.md`, 7.1, lists; a manual run with states tours
    those, one job per configuration; anything else, marking a pull request
    ready included, runs every row on every state.
    The `tour-complete` job, skipped on drafts, passes only when every
    registered state has screens and an audit log in every configuration,
    no weight is an estimate and `UITests/TourPending.json` (planned states
    that wait on a gap) is empty, or when an earlier run's full tour
    passed on the same inputs (`scripts/screenshots/check_full_tour.py`;
    `docs/app-spec.md`, 7.1). A pull request merges only after it passed on
    its final head commit (CLAUDE.md, Definition of done).
  - *The queue.* Tour jobs run one at a time, in turn with every other
    macOS job (`MACOS_PARALLEL` in `.github/macos.env`; `docs/app-spec.md`,
    7.1). A `build` or tour job GitHub cancels in the runner queue is rerun by
    `macos-retry.yml` (`MACOS_ATTEMPTS`, same file); a watcher logs how long
    each waits for a runner (`MACOS_RUNNER_WAIT`, same file). A new shard row
    splits the same states further, so it adds one more set-up and
    simulator quieting to a full tour's time.
  - *The rule.* No tour step should pass 30 minutes
    (`TOUR_STEP_BUDGET` in `scripts/screenshots/tour_plan.py`, which the
    lint and the contact sheet both read). The fix is another shard row; never
    raise the 55-minute step limit instead.
  - *The split.* `UITests/TourWeights.json` gives each tour state its
    seconds in each configuration, each stamped with the run that measured
    that state there (`runs`), and each configuration splits by its own
    seconds. A scoped run measures only some states, so it restamps only
    those. One
    configuration's numbers scaled by a ratio would be a guess: in run
    49160420573 gallery-longPlaces took 129 s in large-light against
    1151 s at small-ax3, while gallery-index took 35 s against 54 s. The
    heaviest state goes first, ties in registry order, each to the shard
    with the least weight so far, ties to the lower shard
    (`TourAudit/TourShard.swift`). A fixed rule such as position mod n
    lets one slow state drag others over the line: with mod 3,
    gallery-longPlaces (1151 s) and its share of the others come to
    1400 s, against 1195 s for the heaviest of two weighted shards (the
    weights of run 49080437047). A state with no weight fails the tour
    rather than getting a guess. `split_tour` in `tour_plan.py` predicts
    the same split, and both test against `Packages/WSIEKit/Tests/TourAuditTests/tour-shard-cases.json`.
  - *Estimates.* A new state has no measure until a tour runs it, so it
    enters with an estimate, stamped `"estimate"` in `runs`; while any
    state is, `estimates` names an owner (a role) and the condition that
    removes them. A run that measures the state replaces the stamp with its
    id (`TourWeights.proposed.json`), and `check_full_tour.py` fails a
    ready pull request while any stamp is `"estimate"`, so no merge splits
    by a guess.
  - *When a run may stamp.* Before copying seconds from a run, add up, for
    each configuration, the states whose weights another run measured (the
    controls) and compare the sum with those weights. More than 15% off,
    over or under, means a host too slow or too fast to measure by: stamp
    nothing from that configuration. Owner: tour maintainer, who makes the
    comparison by hand. The two runs that gave the latest stamps, with the
    number of controls:

    | Configuration | Run 52958507875 | Run 53002199983 |
    |---|---|---|
    | large-light | +12.4% (4) | +32.9% (11) |
    | large-dark | +13.9% (4) | -15.9% (11) |
    | small-default | 0.0% (4) | -1.2% (10) |
    | small-ax3 | +5.8% (3) | +0.2% (4) |

    Two exceptions, by name, both `gallery-type` from run 53002199983. In
    large-light it holds 55 s, an over-estimate, so the split errs towards
    a lighter shard. In large-dark it holds 34 s, probably about 6 s low,
    which is harmless while the heaviest large-dark shard is 77 s under its
    limit. Never use either as a control: the state will look fast against
    the first and slow against the second. Owner: tour maintainer. Remove
    each when a full tour whose controls in that configuration are within
    15% gives a value, and restamp in a later pull request, since a new
    stamp changes the tour's inputs.
  - *The lint (every pull request).* In every configuration the matrix
    runs, every registry state has a whole number of seconds; each
    sharded configuration's rows are shards 1 to n of one n; every weight
    carries a run id or `"estimate"`, and estimates have an owner and a
    removal condition; and in each configuration the heaviest shard its own
    seconds predict, plus `TOUR_OVERHEAD`, stays under the rule with the
    margin (below) to spare. When it does not, the lint names the shard, or
    the one state that breaks the rule alone, since no shard count fixes
    that; split the state. The check is deterministic, so a slow runner
    cannot fail it.
  - *The run.* `watch_tour.py` writes each job's seconds, in all and per
    state (`timing.json`, shard-tagged). The contact sheet lists them,
    writes `TourWeights.proposed.json` (the committed file with this
    run's seconds and id for each state it measured) to the `contact-sheets`
    artifact, and warns, never
    fails, since runner speed varies run to run (small-default's states
    took 759 s in run 49068666906 and 874 s in run 49080437047). It warns
    when a job passes the rule, when a job spends more than
    `TOUR_OVERHEAD` outside its states, and when a state's seconds and its
    weight differ more than `STALE_WEIGHT_FACTOR` either way. To refresh
    the weights, copy the seconds and run ids of the configurations that
    may stamp (above) from the proposed file; the lint
    then says whether a shard is needed. It fails when a shard visited a
    state the lint's split gives another shard, since the lint would then
    check a split the tour does not take.
  - *`TOUR_OVERHEAD` = 420 s.* The time a step spends outside its
    states: starting xcodebuild and the app, the second clear-top read
    and writing the result bundle. The five jobs of run 49080437047
    measured 74 to 373 s; the allowance is the largest, rounded up to the
    minute. Owner: design module. Raise it when the contact sheet warns
    about it on two runs.
  - *`TOUR_MARGIN_PERCENT` = 5.* The share of a step's room for states (the
    rule less `TOUR_OVERHEAD`) that the heaviest predicted shard of every
    configuration must leave free; `TOUR_SHARD_LIMIT` in `tour_plan.py`
    derives the limit from it. A weight is one run's time, and hosts vary:
    in run 52958507875 four states measured before took 12.4% longer than
    their weights in large-light and 13.9% longer in large-dark, on hosts
    judged good. The 5% does not cover drift of that size. The overhead a
    job does not use covers it: the step may run 1,800 s against 1,380 s of
    room, and run 52423597773's jobs spent 54 to 112 s of the 420 s outside
    their states. The margin is there so that no split is planned at the
    edge of its room. `docs/app-spec.md`, 4.3, lists each configuration's
    heaviest shard. The margin holds a full tour's splits; a draft's one
    job keeps the plain rule (same section). Owner: tour maintainer. Raise
    it if a job passes the rule while the lint passes its split.
  - *`STALE_WEIGHT_FACTOR` = 2.* Between two small-default runs
    (49068666906 and 49080437047) no state's seconds differed more than
    1.44 times, so a factor of 2 is past runner noise. Owner: design
    module. Raise it if the warning fires on runs where the states did
    not change; lower it if a real change hides under it.
  A shard tags its whole-configuration files (`baseline.1-of-2.json`), and
  the contact sheet fails when a configuration of the rows the `scope`
  job chose sent no folder or lacks one of its n baselines (a part
  tour's one job per configuration is whole, not sharded), so a lost job is
  an error, not a short proposed baseline. The sheet judges what reached
  the files: audit findings, retried calls, shards and timing. The tour
  jobs are the gate for every failure the tour reports only to XCTest; the
  `contact_sheet.py` docstring lists them all, each XCTest assertion site
  carries a `// tour-failure:` tag naming its item (or `logged`, when the
  audit log has its line too), and `test_screenshots.py` fails a site
  without one. So does each `try` there: `setup` or `file` when its error
  ends `testTour`, `caught` when a `catch` reports it.
  Waivers and timeouts are judged per state, so a shard judges those of
  the states it ran; the timeout floor needs every configuration, so the
  contact sheet judges it.
  The `contact-sheets` artifact also holds `AuditBaseline.json`, every
  configuration's findings merged in the shape of the committed file, with
  the reasons the committed file gives and an empty reason on each new
  entry: to remove fixed findings or accept new ones after review, copy it
  over `UITests/AuditBaseline.json` and write each new reason. It runs on every pull request that touches
  UI paths or the tour's build (the Xcode and XcodeGen scripts, `Config/`),
  and by hand.
