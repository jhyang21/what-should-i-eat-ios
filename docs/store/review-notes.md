# App Review notes

The text to paste into **App Review Information > Notes** is
`fastlane/metadata/review_information/notes.txt` (the field holds 4,000
bytes); paste it by hand (`app-store-connect.md`). This page explains it and
lists what must be true before it is sent.

Sources: Guidelines 2.1, 2.3.1, 5.1.1 and 5.1.5,
https://developer.apple.com/app-store/review/guidelines/ ; Review Notes
limit, https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information

## What the notes tell the reviewer

- **No sign-in** (Guideline 5.1.1(v)): every feature works without an
  account, purchase or demo mode, so the Sign-in fields stay empty.
- **A path through every feature:** guided and instant picks, a refine
  chip, an alternative, "I'm having this", directions, a restriction,
  Meals.
- **Why location, and when** (5.1.5): asked only after "I'm having this",
  While Using only, read once per search.
- **Location denied** (5.1.1(iv) gives this fallback as its example): the app
  asks for a city, ZIP code or address, and never picks a place itself.
- **Offline:** picking, saved meals and history work; Nearby says it is
  offline.
- **Third party:** in the first release (Yelp off; `docs/app-spec.md`,
  2.1) places come from Apple Maps, marked as such, with no ratings. With
  Yelp on they come from Yelp, through our server, and from Apple Maps,
  marked as such, when Yelp cannot answer or finds nothing.
- **Diet claims** (1.4.1): typical recipe only, never "safe", no halal or
  kosher certification.
- **Data:** no ads, no tracking; usage data sharing is off until the person
  turns it on (5.1.1(ii)), and where the switch is; the install ID goes
  only with that data, and with Yelp on also with App Attest setup, place
  searches and lookups; Delete everything.

## Check before each submission

1. The notes match the build: button names ("Help me choose", "I'm having
   this", "Share usage data", "Delete everything") and the number of
   questions. Both were read against the code on branch
   `features/combined` (2026-12-27), not against a running build.
2. `wsie_event` is deployed, its secrets set, and usage data arrives from a
   TestFlight build with sharing on. With Yelp on, `wsie_nearby` too, with
   App Attest registration. A search from that build returns places.
   (Guideline 2.1(a): back-end services must be on during review.)
3. `YELP_PROVIDER_ENABLED` is `NO` in `Config/App.xcconfig`, or Yelp is on a
   paid plan. Yelp's API Terms section 7.3: "During the free
   trial period, you may not publicly launch or release your product that
   uses the API." (https://terms.yelp.com/developers/api_terms/20250113_en_us/)
4. With Yelp on: App Attest grace mode (`WSIE_ATTEST_MODE=grace`) or
   enforcement is chosen on purpose; a reviewer's device must not be refused.
5. The privacy policy and support URLs open, from the listing and from
   Settings (audit, H2).
6. Review contact fields (name, phone, email) are filled by the owner in
   App Store Connect. They are personal and stay out of this public repo;
   do not add `first_name.txt` and the like under `review_information/`.
7. Before Yelp is turned on: the rating line's order (stars and count side
   by side, logo below; `design/DesignDoc.md`, section 2, Rating line) is
   checked against Yelp's Display Requirements
   (https://terms.yelp.com/developers/display_requirements), the example
   pictures on that page and Yelp's brand guidelines. Neither the pictures
   nor the guidelines have been read yet. Settle there, too, the known
   limit: where the stars and the count are together wider than the row, the
   count drops whole to the line below the stars, so the two are no longer
   side by side. By estimate, on a 375 pt phone it starts with five digits at
   AX3, four at AX4 and three at AX5; on a 390 pt phone, with five at AX4 and
   four at AX5; with Bold Text, one digit sooner. Accepted only while Yelp is
   off. Owner: whoever turns Yelp on.

## If the reviewer asks

- **"Where is the privacy policy in the app?"** Settings > Privacy policy.
- **"Why does it need location?"** To find places near the user after they
  choose a dish; it works without it by typing a place.
- **"Is this a medical app?"** No. It filters dishes by typical
  ingredients and tells the user to confirm with the restaurant.
