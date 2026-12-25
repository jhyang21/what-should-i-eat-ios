# Age rating answers (App Store Connect)

Rows and the rating each answer gives come from Apple's table:
https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions
How to fill it in:
https://developer.apple.com/help/app-store-connect/manage-app-information/set-an-app-age-rating

Recommended result: **13+**, set by one row (alcohol references). See the
note at the end for the 4+ choice.

## In-App Controls

| Row | Answer | Why |
|---|---|---|
| Parental Controls | No | None. |
| Age Assurance | No | None. |

## Capabilities

| Row | Answer | Why |
|---|---|---|
| Unrestricted Web Access | No | No web view. Links open Apple Maps (and, with Yelp on in the build, Yelp pages) outside the app. |
| User-Generated Content | No | Typed restriction words and places stay on the phone; no one else sees them. |
| Social Media | No | None. |
| Messaging and Chat | No | None. |
| Shared Location | No | The app shares no one's location with other people. (Location sent to find places is an App Privacy matter, not this row.) |
| Advertising | No | No ads. |

## Mature Themes

| Row | Answer | Why |
|---|---|---|
| Profanity or Crude Humor | None | |
| Horror/Fear Themes | None | |
| Alcohol, Tobacco, or Drug Use or References | **Infrequent** | The catalogue holds 12 alcoholic drinks among 470 dishes (Aperol spritz, Bellini, Caipirinha, Cuba libre, Daiquiri, Hot sake, Margarita, Mimosa, Mojito, Paloma, Pisco sour, Sangria; `Packages/WSIEKit/Sources/DishCatalogue/Resources/catalogue.json`), and the vegetarian and vegan notices mention wine, beer and sake. Infrequent gives 13+. |
| Dating and Relationships | No | |

## Medical or Wellness

| Row | Answer | Why |
|---|---|---|
| Medical or Treatment Information | None | Diet filters describe the typical recipe and tell the user to confirm with the restaurant. They give no medical advice, diagnosis or treatment. |
| Health or Wellness Topics | No | No calorie counts, dieting advice or health tracking. |

Guideline 1.4.1 (https://developer.apple.com/app-store/review/guidelines/#1.4.1)
still matters: allergy filters invite scrutiny of any claim. The listing,
review notes and every diet line avoid "safe", "free from" and
"allergy-friendly", and always say "typical recipe; confirm with the
restaurant".

## Sexuality or Nudity, Violence

All rows: **None**.

## Chance-Based Activities

| Row | Answer |
|---|---|
| Gambling | No |
| Simulated Gambling | None |
| Contests | None |
| Loot Boxes | No |

"Just tell me" picks a dish by the engine's seeded scoring; nothing is won
or bought.

## Age categories

- **Made for Kids:** no.
- **Override to higher rating:** not needed.
- **Age Suitability URL:** leave empty.

## The 4+ choice (owner decision)

Removing the 12 alcoholic drinks from the catalogue (or from what the
engine may show) and rewording the two fining notices would make every row
"None" and the rating 4+. That is a catalogue change, outside this
branch. Until then, answer as above.
