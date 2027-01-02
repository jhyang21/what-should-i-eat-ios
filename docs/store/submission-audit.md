# App Store submission audit

Written for `main` at 625cda7 (2026-12-23), plus the feature branches where
noted. Read again on 2027-01-01 against `main` at a60a78f and Apple's pages:
that changed M1 to M4, M8, M10, L1 and L4 to L7, and added H8 and M12. Each
finding has a rank, the file and symbol, the rule, and what fixes it. "Fixed
here" means this branch (`store-listing`) changed it.

Rules quoted from:
- Review Guidelines: https://developer.apple.com/app-store/review/guidelines/
- App Privacy details: https://developer.apple.com/app-store/app-privacy-details/
- Required-reason APIs: https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api
- Export compliance: https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations
  and https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption
- Field limits: https://developer.apple.com/help/app-store-connect/reference/app-information/app-information
  and https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information
- Screenshots: https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications
- Yelp: https://terms.yelp.com/developers/api_terms/20250113_en_us/ and
  https://terms.yelp.com/developers/display_requirements/

## HIGH: blocks submission or likely rejection

**H1. Usage data is on with no consent asked.** Resolved on branch
`data-fault-hook`: sharing is off by default (schema v1) until the person
turns it on in Settings. The finding as written:
`WSIEData/Schema.swift` (`settings.telemetry_enabled DEFAULT 1`),
`SettingsRepository.telemetryEnabled()` (falls back to `true`); the
first-launch card (`docs/app-spec.md`, D11) asks only about restrictions.
Guideline 5.1.1(ii): "Apps that collect user or usage data must secure user
consent for the collection, even if such data is considered to be
anonymous". An off switch in Settings is withdrawal, not consent. Fix
(feature work, owner's call): ask on first launch (for example on the
first-launch card) before the first event is queued, or ship with the
default off. `docs/PROGRESS.md` already lists "telemetry defaults on" as
the owner's to confirm.

**H2. No privacy policy link inside the app.** Resolved on branch
`feature-settings`: Settings shows "Privacy policy" and "Support". Both
read the listing's own files (`fastlane/metadata/en-US/privacy_url.txt`
and `support_url.txt`), and a TestFlight build fails while either file, or either page's text,
holds a placeholder (`scripts/ci/check_store_links.py`). Left for the
owner: fill in and host `docs/store/privacy-policy.md` and `support.md`,
and put the addresses in those two files. The finding as written:
Settings (`WSIEFeatures/Settings/SettingsArea.swift`, `SettingsHomeContent`
on `feature-settings`) has Restrictions, Reset taste, the data switch,
Delete everything and Acknowledgements, but no policy link. Guideline
5.1.1(i): the policy link is required in App Store Connect "and within the
app in an easily accessible manner". Fix (feature work): a "Privacy
policy" link in Settings that opens the hosted
`docs/store/privacy-policy.md`, and a matching row in `docs/app-spec.md`
1.3 and a tour state.

**H3. The privacy manifest declared no collected data.** Fixed here.
`App/PrivacyInfo.xcprivacy`, `NSPrivacyCollectedDataTypes` was empty while
the app sends usage events, an install ID, the search point and search
words. It now declares Device ID, Product Interaction, Precise Location and
Search History, matching `docs/store/app-privacy-answers.md` (since then,
a first release with Yelp off took out the last two; `docs/app-spec.md`, 2.1).
Checked by
parsing the file with Python's `plistlib`; the `macos` CI job checks the
file reaches the bundle.

**H4. The feature screens are placeholders on `main`.** Resolved on `main`
(PR #70, merged 2026-12-30): Decide, Nearby, Meals and Settings are built
and `PlaceholderScreen` is gone. The finding as written:
`WSIEFeatures/*Area.swift` render `PlaceholderScreen`; Decide, Nearby,
Meals and Settings live on feature branches (Phase 9 not merged).
Guidelines 2.1 (complete apps) and 4.2 (minimum functionality). No build
from `main` can be submitted until Phase 9 lands.

**H5. Yelp trial terms forbid a public release.** Resolved for the first
release, which ships with Yelp off (`Config/App.xcconfig`; `docs/app-spec.md`,
2.1). It stands again for a release that turns it on. The finding as
written:
Yelp API Terms 7.3: "During the free trial period, you may not publicly
launch or release your product that uses the API." `docs/PLAN.md` already
lists the paid plan before launch. Needs the owner.

**H6. The server is not deployed.**
`docs/PROGRESS.md` decisions: the edge functions are not deployed; the
owner's batch (App ID with App Attest, App Store Connect record, repo
secrets, Supabase setup) is open. Guideline 2.1(a) requires back-end
services to be live during review. With Yelp off, that is `wsie_event`
alone (`docs/store/review-notes.md`, check 2).

**H7. The TestFlight workflow fails until schema v1 is listed.** Resolved on
branch `data-fault-hook`: `shipped-migrations` lists v1. The finding as
written:
`docs/PROGRESS.md`, Phase 11: `shipped-migrations` must list v1. No
upload, so no submission, until then.

**H8. The app icon is a placeholder.** Open; owner: the repo owner
(`docs/PROGRESS.md`, Waiting on the owner). `AppIcon.png` is one flat color,
and Guideline 2.1(a) wants placeholder content gone before submission.
`scripts/check_store_submission.py` fails until real art is in. CI and the
TestFlight workflow only warn: a build for the internal group may carry a
placeholder. `scripts/ci/check_app_icon.py` says what counts as one.

## MEDIUM

**M1. Age rating is 13+ because of 12 cocktails.**
`DishCatalogue/Resources/catalogue.json`. Infrequent alcohol references
give 13+ (`docs/store/age-rating-answers.md`). Dropping the drinks and the
two fining notices would allow 4+. Decided 2027-01-01: keep the drinks and
13+.

**M2. No fastlane lane uploads metadata.** Decided 2027-01-01: 1.0 is
pasted by hand, as `docs/store/app-store-connect.md` says. `fastlane/Fastfile`
has only `beta` (build and `upload_to_testflight`). The files in
`fastlane/metadata/` follow `deliver`'s layout
(https://docs.fastlane.tools/actions/deliver/), so a lane can come later.

**M3. The screenshot tour does not produce the one required size.** Apple
requires at least one "iPhone with Dynamic Island (medium display)" screenshot
(1206 x 2622 or 1179 x 2556). `scripts/screenshots/pick_simulator.py` picks
the largest and smallest iPhone, and the tour's pictures are 1320 x 2868 and
1170 x 2532: neither is that size. Fix, planned for branch
`release/store-shots`: a store run on an iPhone 17 or 17 Pro simulator. See
`docs/store/screenshot-plan.md`.

iPhone Duo is next. Apple: "Starting in April 2027, screenshots will be
required for any app using the iOS 27.1 SDK or later." The sizes are 1398 x
2034 (outer display) and 2007 x 2853 (inner display), or either turned on its
side. We build on Xcode 27.2 (`.github/macos.env`), whose SDK is later than
27.1, so the rule covers us from April. Apple gives no day, and does not say
whether both displays are needed.

**M4. Mac and Apple Vision Pro availability is on by default.** Nobody has
run the app there. Turn both off for 1.0: reasons and steps are in
`docs/store/app-store-connect.md`.

**M5. App Attest key rows are never deleted.** None are made while Yelp is
off, as in the first release. The finding as written, for a release that turns it on:
`supabase/migrations_reference/20261210120000_wsie_init.sql`,
`wsie_attest_keys` ("inserted once and never overwritten"; no prune job).
Each row holds the HMAC of an install ID. Guideline 5.1.1(i) asks the
policy to state retention; the policy says "while the service runs". A
prune of keys unseen for, say, 180 days (`last_seen_at`) would let the
policy give a number. Server work, not done here.

**M6. Host logs keep client IPs.**
`supabase/README.md`: gateway `edge_logs` hold client IPs for the plan's
log retention. The App Privacy answers cover it under Device ID (App
Functionality); the policy names it. Confirm the plan's retention and
update the policy's "at most 90 days" if it differs.

**M7. Halal or kosher search words reach Yelp.** Not while Yelp is off in
the build: the words go to Apple Maps only. The finding as written, for a
release that turns it on:
`Catalogue/enums.json` `searchQualifier`. Declared, with Yelp on, as Search
History; the open question is Sensitive Info (religious beliefs). Owner's call. The
recommendation is no: many people use the word as a dish filter without that
belief, and we keep nothing.

**M8. Linked or not linked.** The App Privacy answers mark Device ID and
Product Interaction as linked, because Apple counts personal data under
privacy laws as linked and the events are keyed by a pseudonymous install
hash. Decided 2027-01-01: the answer stays "linked". To change it, change
`App/PrivacyInfo.xcprivacy` in step.

**M9. The app name is not checked for uniqueness.** Half resolved
2026-12-30: another app holds the first name, so the owner chose the one in
`Config/name.json`. Guideline 2.3.7 asks for a unique name of at most 30
characters, and only App Store Connect can say that this one is free, when
the record is created. If it refuses, edit `Config/name.json` and run
`python scripts/app_name.py`, which writes every place that carries the name.

**M10. MARKETING_VERSION was below 1.0.** Resolved on branch
`release/app-target`: `project.yml`, target `WhatShouldIEat`, has 1.0.0, the
owner's number for the first release. The store shows it. `CLAUDE.md`
requires a bump before a TestFlight run that ships new work.

**M11. Yelp's name and marks in the listing.**
Yelp API Terms 4 ("You may not use the API, Yelp Content, or Yelp Brand
Features for any other purpose without Yelp's prior written consent"),
5(h) (no implied endorsement) and 7.4 (publicity needs consent). The
listing text and keywords do not name Yelp, and the screenshot plan uses
the Apple Maps state. Ask api@yelp.com before naming Yelp or showing its
marks in the listing.

**M12. Typed restrictions are in the phone's backup.** Open question; owner:
the repo owner. Guideline 5.1.3(ii): apps "may not store personal health
information in iCloud". Kept as it is for 1.0. A typed restriction can name an
allergy, and the app's database, which holds it, is in the phone's iCloud or
computer backup (`docs/PROGRESS.md`, decision of 2026-12-10; the privacy
policy names both backups). The app itself writes nothing to iCloud. Whether a
food restriction is health information, and whether a backup of the phone
counts as storing it, Apple's text does not say. If the owner or Apple says it
counts, leave the database out of the backup and change the policy in step.

## LOW

**L1. Purpose strings match the APIs.** `App/Info.plist` has one:
`NSLocationWhenInUseUsageDescription`. The only permission the code asks
for is `CLLocationManager.requestWhenInUseAuthorization()`
(`WSIEServices/Location/CoreLocationService.swift`). MapKit search and
geocoding, App Attest, the Keychain, `NWPathMonitor` and `URLSession` need
no purpose string. No camera, photos, contacts, tracking or Always
location. The string says what the app does with the location and why: it
sends it to Apple Maps to find places (5.1.1(ii) asks the string to
"clearly and completely describe" the use). With Yelp on it must name Yelp
too; `docs/store/yelp-on.patch` changes it, and
`scripts/tests/test_yelp_switch.py` fails when it names the wrong service.

**L2. Required-reason APIs: one, declared.** A search of `App/` and
`Packages/WSIEKit/Sources` found no file-timestamp, boot-time, disk-space
or active-keyboard call (`ContinuousClock` and `ProcessInfo.arguments` are
not on Apple's list). `SharingOffMarker.swift` uses `UserDefaults`, and
`App/PrivacyInfo.xcprivacy` declares it with reason CA92.1; the hygiene
check allows defaults in that file only and fails if the manifest and the
code disagree. GRDB 7.11.1 ships its own
`PrivacyInfo.xcprivacy` (empty) as a package resource, and its sources
name these APIs only in comments; it uses the system SQLite.

**L3. Export compliance key is right.** `App/Info.plist`,
`ITSAppUsesNonExemptEncryption = false`. The app's only cryptography is
the OS's: HTTPS through `URLSession`, App Attest (`DCAppAttestService`),
the Keychain and CryptoKit `SHA256` hashes. Apple: "Typically, the use of
encryption that's built into the operating system—for example, when your
app makes HTTPS connections using URLSession—is exempt from export
documentation upload requirements". Apple also notes an app using exempt
encryption "might" owe a year-end self-classification report; the owner
should check that once.

**L4. The icon file has the right form.** The picture is a placeholder (H8).
`App/Assets.xcassets/AppIcon.appiconset/AppIcon.png` is 1024 x 1024, 8-bit
RGB, no alpha, one universal entry in `Contents.json`. The new picture must
keep that form; `scripts/ci/check_app_icon.py` holds it.

**L5. Launch screen, devices and orientation.** `UILaunchScreen` names one
color, `LaunchBackground`, the app's own background in light and dark, made
from the design tokens (no storyboard needed).
`TARGETED_DEVICE_FAMILY = 1` (iPhone only), portrait only,
`LSRequiresIPhoneOS = true`. No iPad screenshots are needed.

**L6. Metadata lengths.** `scripts/check_store_submission.py` (`LIMITS`) holds
the texts to Apple's limits, and CI's script tests run that part.
`scripts/app_name.py --check` holds the name and subtitle to their limits, and
the keywords to none of their words. By reading, not by a check: the keywords
have no repeats and name no other app or company.

**L7. Placeholders.** `fastlane/metadata/copyright.txt`,
`en-US/support_url.txt` and `privacy_url.txt`, the contact lines in
`docs/store/privacy-policy.md` and `support.md`, and the owner's facts in
`docs/store/app-store-connect.md` hold `PLACEHOLDER-OWNER` lines. Guideline
2.1(a) forbids placeholder text in a submission.
`scripts/check_store_submission.py` fails until all are filled.

**L8. "What's shared" says "App and iOS versions".** Checked on
`feature-settings`: kept, since the request does carry both. The finding
as written:
`UsageDataCopy.items(asksYelp:)` on `feature-settings`. The event batch carries
the app version only (`wsie_event`, `APP_VERSION_PATTERN`); the iOS version
travels only in the User-Agent header, which our code does not store.
Accurate enough if read as "what the request carries"; check the wording
when Settings merges.

**L9. `fastlane/metadata/` was an Apple build input.** Fixed here:
`.github/not-apple-inputs.txt` lists `fastlane/metadata/**`, since nothing
in the `macos` job reads it, so a listing edit no longer reruns that job.
Two files are inputs again: the app ships `privacy_url.txt` and
`support_url.txt` (H2).
