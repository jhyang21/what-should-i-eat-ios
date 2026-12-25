# Store screenshot plan

Seven screenshots, in this order, each a state from the screenshot tour
(`UITests/TourRegistry.swift`; fixtures in `docs/app-spec.md`, 4.2).
Captions are four words or fewer, in the product's voice (no app "I", no
claims), and go above the screen when the frames are made.

| # | Tour state | Caption | What it shows |
|---|---|---|---|
| 1 | `reveal-guided` | One dish. Decided. | The answer card: dish, reason, three alternatives |
| 2 | `decide-questions-1` | A few quick questions | One question, answer cards (and, today, the line "I stop asking as soon as I know.", an app "I" line the owner may remove) |
| 3 | `reveal-instant` | Or skip them | A pick from "Just tell me" |
| 4 | `reveal-restricted` | Set what you avoid | Diet note with "typical recipe; confirm with the restaurant" |
| 5 | `nearby-yelp-down` | Places close by | Map with pins and place rows, "Apple Maps" tag |
| 6 | `meals-saved` | Keep the good ones | Saved meals |
| 7 | `meals-history` | Remember what you ate | History with "Did you eat it?" |

`decide-home` is left out: Guideline 2.3.3 asks for the app in use, not a
title screen, and the first frame should show a result.

## Why shot 5 uses the Apple Maps state

With Yelp off (`Config/App.xcconfig`), as in the first release, Apple Maps is
the only source the app has, so no other Nearby state may be shown. The tour state's
result is marked a fallback, which the shipped app's never is; Nearby shows
no sign of it. With Yelp on:

`nearby-yelp` shows the Yelp logo and stars. Yelp's API Terms, section 4:
"You may not use the API, Yelp Content, or Yelp Brand Features for any
other purpose without Yelp's prior written consent", and section 7.4
needs consent for publicity
(https://terms.yelp.com/developers/api_terms/20250113_en_us/). The Display
Requirements say nothing about store listings
(https://terms.yelp.com/developers/display_requirements/). Tour fixtures
also hold made-up ratings, which must not appear under Yelp's name. Use
`nearby-yelp-down` unless Yelp agrees in writing (api@yelp.com); then
`nearby-yelp` may replace it, shot from live Yelp data, not fixtures.

## Sizes

Apple requires at least one screenshot for "iPhone with Dynamic Island
(medium display)": 1206 x 2622 or 1179 x 2556 portrait. The large size
(1320 x 2868, 1290 x 2796 or 1260 x 2736) is optional; a set at that
size too is worth uploading for the Pro Max and Plus phones. PNG or JPEG,
1 to 10 per size. https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications

The tour today runs on "the largest and the smallest iPhone"
(`.github/workflows/screenshots.yml`, `scripts/screenshots/pick_simulator.py`).
The largest gives a large-display size; the smallest on iOS 26 is likely
not a Dynamic Island medium size. A store run on an iPhone 17 or 17 Pro
simulator (1206 x 2622) is needed (audit, M3).

## Before upload

- Light mode, default text size, US English, status bar 9:41 (the tour
  already overrides it: `scripts/screenshots/run_tour.sh`).
- Flatten any alpha channel; Apple's specification lists PNG without
  transparency.
- Fixture place and dish names must not be real businesses shown with
  invented ratings or prices.
- Captions: frames are made outside the app; keep the four-word limit and
  the voice rules (`design/DesignDoc.md`, section 8).
