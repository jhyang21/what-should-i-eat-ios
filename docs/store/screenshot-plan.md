# Store screenshot plan

Seven screenshots, in this order, each a state from the screenshot tour
(`UITests/TourRegistry.swift`; fixtures in `docs/app-spec.md`, 4.2).
`UITests/StoreShots.json` holds the list and the sizes: the capture reads it,
and a test fails when the tables here differ from it
(`scripts/tests/test_store_shots.py`). Captions are four words or fewer, in the product's voice (no app "I", no
claims), and go above the screen when the frames are made.

| # | Tour state | Caption | What it shows |
|---|---|---|---|
| 1 | `reveal-guided` | One dish. Decided. | The answer card: dish, reason, three alternatives |
| 2 | `decide-questions-1` | A few quick questions | One question, answer cards |
| 3 | `reveal-instant` | Or skip them | A pick from "Just tell me" |
| 4 | `reveal-restricted` | Set what you avoid | Diet note with "typical recipe; confirm with the restaurant" |
| 5 | `nearby-apple-map` | Places close by | Map with pins and place rows, "Apple Maps" tag |
| 6 | `meals-apple` | Keep the good ones | Saved meals, two with a place and the "Apple Maps" tag |
| 7 | `meals-history` | Remember what you ate | History with "Did you eat it?" |

`decide-home` is left out: Guideline 2.3.3 asks for the app in use, not a
title screen, and the first frame should show a result.

## What a shot may not show

A test holds each rule on every shot, alternatives, saved meals and history
included (`StoreShotTests` in `WSIEFeaturesTests/Shell`).

- **No alcohol.** Guideline 2.3.8 holds screenshots to a 4+ audience whatever
  the app's rating, and ours is 13+. No dish in a shot, pick or alternative,
  may be `alcoholic` in the catalogue, or have a word for alcohol in its name
  or blurb, so a vodka sauce is out too; nor may the diet notes on a reveal
  name alcohol, as the vegetarian one can. `StoreShotTests` lists the words;
  mirin is not one, as it is a seasoning. A new dish or an engine change can
  move a pick, so the test reads the picks, not a list of dishes. It reads
  words only: alcohol in a picture, or under a word not listed, is for the
  person who looks at the shots.
- **Nothing from Yelp.** Yelp is off in 1.0. Shot 6 is `meals-apple` because
  `meals-saved` shows Yelp marks on made-up ratings. The capture also fails
  on a screen that names Yelp.
- **No test names.** The tour's places are named so that nobody takes them
  for real ("Fixture Pho Bar", "10 Example St"). Shots 5 and 6 launch
  `store-nearby-apple-map` and `store-meals-apple`, the same states at the
  places of `PlaceFixtures.storeApple`. The tour never visits them, so its
  baselines do not move. Shot 6 has a meal saved with its place on the top
  row, since that is what the shot is for; the fixture fails otherwise.

### Names

A place in a shot has a made-up name and street: no real business, no person's
name. Before you add one, search for it with "restaurant" and a US city, and
for the street with the city the map shows; drop any name a real place has.
No check can do this. Searched 2027-01-01, no match found: Lanternfield
Noodles, Ninth Kettle (Noodle Bar), Tin Magpie (Kitchen); in San Francisco,
Marrowbell St, Quillfern St and Osierway St. Search again before the first
upload.

## Why shot 5 uses the Apple Maps state

With Yelp off (`Config/App.xcconfig`), as in the first release, Apple Maps is
the only source the app has, and `nearby-apple-map` is that screen on
Apple's own map; `nearby-apple` draws a flat colour in its place. With
Yelp on:

`nearby-yelp` shows the Yelp logo and stars. Yelp's API Terms, section 4:
"You may not use the API, Yelp Content, or Yelp Brand Features for any
other purpose without Yelp's prior written consent", and section 7.4
needs consent for publicity
(https://terms.yelp.com/developers/api_terms/20250113_en_us/). The Display
Requirements say nothing about store listings
(https://terms.yelp.com/developers/display_requirements/). Tour fixtures
also hold made-up ratings, which must not appear under Yelp's name. Use
`nearby-apple-map` unless Yelp agrees in writing (api@yelp.com); then
`nearby-yelp` may replace it, shot from live Yelp data, not fixtures.

## Sizes

Read from Apple's page on 2027-01-01
(https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications).
PNG or JPEG, no alpha channel, 1 to 10 for each size. 1.0 needs two sets,
portrait:

| Set | Pixels | Apple also takes | Why it is required |
|---|---|---|---|
| medium | 1206 x 2622 | 1179 x 2556 | At least one shot for "iPhone with Dynamic Island (medium display)" |
| large | 1320 x 2868 | 1290 x 2796, 1260 x 2736 | Without it Apple asks for the older large size, 1284 x 2778 or 1242 x 2688 |

**1170 x 2532 is not the medium size.** It belongs to "iPhone with Face ID
(medium display)", another class. It is what the tour's small phone gives, so
the tour's pictures cannot fill the medium set.

### iPhone Duo

Left out of 1.0 (ruling, 2027-01-01). Apple: "Starting in April 2027,
screenshots will be required for any app using the iOS 27.1 SDK or later."
We build on a later SDK (`.github/macos.env`). The sizes are 1398 x 2034
(outer display) and 2007 x 2853 (inner display), or either turned on its
side. Apple gives no day in April, and does not say whether both displays are
needed. Owner: the repo owner. Condition: any submission from April 2027 needs
the Duo sets first. That takes three changes: the sets in `StoreShots.json`
and in `APPLE_SIZES` (`store_shots.py`), which refuses these sizes today; a
way for `pick_simulator.py --pixels` to pick a phone that folds, which it
never does today; and a step in `store-shots.yml` to take and upload each new
set.

## Taking the shots

```sh
gh workflow run store-shots.yml --ref <branch>
```

GitHub starts a manual workflow only once its file is on the default branch.

One macOS job builds the app, takes both sets (`StoreShotCapture` in
`UITests/`, through `scripts/screenshots/run_store_shots.sh`), drops the
alpha channel if it is opaque throughout, and checks the result: exact pixels,
no alpha, every planned shot in both sets and no other file
(`scripts/screenshots/store_shots.py`). `store-shots-medium` and
`store-shots-large` appear only when both sets pass. A failed or cancelled
run's pictures are in `diagnostics-store-shots-pictures`. The simulator is
chosen by its exact pixels (`pick_simulator.py --pixels`), so a new phone with
the same screen needs no change, and a missing one fails the run. The run sets
light mode, the default text size, US English and a 9:41 status bar. Before
each size it stops the simulator services the tour stops (`quiet_sim.py`); if
that fails, it warns and takes the shots.

## Before upload

- Look at every picture. No check sees a wrong one: on shot 5 above all, map
  tiles that did not load leave a blank map, and Apple's map may name real
  businesses near the pins.
- Captions: frames are made outside the app; keep the four-word limit and
  the voice rules (`design/DesignDoc.md`, section 8).
