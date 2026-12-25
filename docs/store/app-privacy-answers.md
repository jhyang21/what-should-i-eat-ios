# App Privacy answers (App Store Connect)

The answers to enter under **App Privacy** in App Store Connect, with the
code that proves each one. `App/PrivacyInfo.xcprivacy` declares the same
data types: change both together.

Source for every definition quoted here:
https://developer.apple.com/app-store/app-privacy-details/

## Rules applied

- **Collect** means "transmitting data off the device in a way that allows
  you and/or your third-party partners to access it for a period longer
  than what is necessary to service the transmitted request in real time".
- Data sent to the server and "immediately discarded after servicing the
  request" need not be disclosed. An IP address that is stored must be
  disclosed by what it is used for.
- **Linked:** "'Personal Information' and 'Personal Data', as defined under
  relevant privacy laws, are considered linked to the user." Records keyed
  by a stable pseudonymous ID are personal data under laws such as the GDPR,
  so data keyed by the install ID's HMAC is answered **linked**.
- **Tracking** means linking with other companies' data for advertising or
  sharing with data brokers. The app does neither.
- Data Apple collects (Maps, MapKit search and geocoding, crash reports) is
  Apple's to disclose, not ours.

**These answers are for a build with Yelp off**
(`YELP_PROVIDER_ENABLED = NO` in `Config/App.xcconfig`; `docs/app-spec.md`,
2.1), the first public release. Turning it on sends the search point and
search words to `wsie_nearby` and on to Yelp, and adds Precise Location and
Search History, both collected, not linked. It also turns on App Attest,
which sends the install ID from first launch, whatever the sharing setting.
`docs/store/yelp-on.patch` holds the switch and the Yelp-on text of this
page, the policy, the support page, the review notes, the description and
the manifest; its top lines say how to apply it and keep it current.
`scripts/tests/test_yelp_switch.py` fails while a text does not match the
switch, or the patch no longer turns it.

## Do you or your third-party partners collect data from this app?

**Yes.**

## Data types

| Apple data type | Collected | Linked | Tracking | Purposes |
|---|---|---|---|---|
| Identifiers > Device ID | Yes | Yes | No | Analytics; App Functionality |
| Usage Data > Product Interaction | Yes | Yes | No | Analytics |
| Every other type | No | | | |

### Identifiers > Device ID

- **What:** a random UUID made on first launch
  (`WSIEData/AppDatabase.swift`, `Columns.newUid`; held by
  `SettingsRepository.installId()`), sent as `installId` by
  `WSIEServices/Telemetry/TelemetryClient.swift` (`EventBatchBody`).
- **Stored:** only as HMAC-SHA256 under `WSIE_IP_HASH_KEY`
  (`supabase/functions/_shared_wsie/guard.ts`, `identify`): in
  `wsie_events.install_id` (180 days) and `wsie_rate` keys (2 days).
- **When sent:** with usage events, only while sharing is on.
- **Why Device ID, not User ID:** it identifies an install, not an account;
  the app has no accounts.
- **Purposes:** Analytics (events are grouped per install for the weekly
  metric views in `supabase/migrations_reference/...wsie_init.sql`); App
  Functionality (rate limits; Apple's App Functionality definition
  includes "prevent fraud, implement security measures").
- **Linked: Yes** (rule above). Answer **No** only if the owner decides the
  HMAC breaks the link; see the audit, M8.
- The hashed network address used for rate limits (`guard.ts`, `ipHash`;
  `wsie_rate`, 2 days) serves the same App Functionality purpose and is
  covered by this row. It is never used to find a location.

### Usage Data > Product Interaction

- **What:** the 13 event types in
  `WSIEServices/Telemetry/TelemetryEvent.swift` (`TelemetryEventType`):
  session_started, question_answered, dish_shown, dish_accepted,
  dish_rejected, dish_refined, guided_completed, guided_abandoned,
  places_shown, place_opened, directions_opened, meal_saved,
  meal_confirmed. Fields: type, ts, dishId (catalogue slug), mode, ms,
  questions, rung, source (yelp or apple), first. Batch: installId,
  appVersion, batchId.
- **No location, no free text:** the event type has no field for either
  (doc comment on `TelemetryEvent`), and the server refuses any unknown
  field (`supabase/functions/wsie_event/index.ts`, `BODY_FIELDS` and the
  closed per-event schema).
- **Stored:** `wsie_events`, deleted 180 days after device time
  (`wsie_prune_events`, daily).
- **Opt-in:** off at install (`WSIEData/Schema.swift`,
  `telemetry_enabled DEFAULT 0`); the person turns it on in Settings, "Share
  usage data". While off, `TelemetryClient` records and sends nothing;
  turning it off again drops the queue. Still answered **collected**: opt-in
  data counts as collected.
- **Linked: Yes** (keyed by the install ID's HMAC).
- **Purposes:** Analytics only. No personalization: taste is learned on the
  phone from the local database, never from these events.

## Types answered "not collected", with the reason

| Type | Why not |
|---|---|
| Contact Info, User ID, Financial Info, Contacts, User Content, Browsing History, Purchases | The app has none of these. Restrictions, saved meals, history and typed restriction words stay in the on-phone database (`WSIEData`); usage events, when shared, carry the ID of a dish saved, picked or passed (Product Interaction). |
| Precise Location, Coarse Location | No location reaches our server. The search point goes from the phone to Apple Maps (`AppleSearchProvider.swift`), and a typed place to Apple (`MapKitGeocoder.swift`). Usage events have no field for it. The stored IP hash is never used for location. |
| Search History | The dish's search words go from the phone to Apple Maps, never to our server. |
| Health & Fitness, Sensitive Info | Diet restrictions never reach our server. When set, the word "halal" or "kosher" (`enums.json`, `restrictions[].searchQualifier`) goes to Apple Maps with the search words. |
| Diagnostics (crash, performance, other) | No crash or performance SDK. Log lines in the edge functions hold an install tag (12 hex characters of the HMAC), status, error labels, timings and counts (`servePost` in `_shared_wsie/http.ts` and the `fields` each handler adds), never the raw install ID or the IP. The privacy policy says so in section 5. They live in the host's log store (see below). Apple's own crash reports are Apple's. |
| Other Usage Data, Advertising Data | None. |

## Hosting provider logs

The host's gateway logs record each request for the plan's log retention
(`supabase/README.md`). They may hold the client IP, its country and city,
and the User-Agent (which carries the app and iOS version). This is the
platform's service log, not data we read for any purpose. It is covered by
the Device ID row (App Functionality) and named in the privacy policy, in
the same section as our own log lines. If the owner wants a stricter
reading, add Other Diagnostic Data (App Functionality, not linked).

## Tracking

**No.** `NSPrivacyTracking` is false and `NSPrivacyTrackingDomains` is
empty. No ad SDK, no IDFA, no `AppTrackingTransparency` prompt needed.
