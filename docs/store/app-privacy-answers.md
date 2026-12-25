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
- Data Apple collects (Maps, MapKit search and geocoding, App Attest, crash
  reports) is Apple's to disclose, not ours.

Where a type was borderline (location and search words that Yelp receives
from our server), the answer declares it. Over-declaring costs a line on the
product page; under-declaring breaks Guideline 5.1.1 and 2.3.

## Do you or your third-party partners collect data from this app?

**Yes.**

## Data types

| Apple data type | Collected | Linked | Tracking | Purposes |
|---|---|---|---|---|
| Identifiers > Device ID | Yes | Yes | No | Analytics; App Functionality |
| Usage Data > Product Interaction | Yes | Yes | No | Analytics |
| Location > Precise Location | Yes | No | No | App Functionality |
| Search History | Yes | No | No | App Functionality |
| Every other type | No | | | |

### Identifiers > Device ID

- **What:** a random UUID made on first launch
  (`WSIEData/AppDatabase.swift`, `Columns.newUid`; held by
  `SettingsRepository.installId()`), sent as `installId` by
  `WSIEServices/Telemetry/TelemetryClient.swift` (`EventBatchBody`),
  `WSIEServices/Places/YelpEdgeProvider.swift` and
  `WSIEServices/Attest/AppAttestClient.swift`.
- **Stored:** only as HMAC-SHA256 under `WSIE_IP_HASH_KEY`
  (`supabase/functions/_shared_wsie/guard.ts`, `identify`): in
  `wsie_events.install_id` (180 days), `wsie_rate` keys (2 days) and
  `wsie_attest_keys.install_id` (no prune; see the audit, M5).
- **When sent:** for App Attest (from first launch) and with each place
  search and saved-place lookup, whatever the sharing setting; with usage events only while
  sharing is on.
- **Why Device ID, not User ID:** it identifies an install, not an account;
  the app has no accounts.
- **Purposes:** Analytics (events are grouped per install for the weekly
  metric views in `supabase/migrations_reference/...wsie_init.sql`); App
  Functionality (rate limits and App Attest; Apple's App Functionality
  definition includes "prevent fraud, implement security measures").
- **Linked: Yes** (rule above). Answer **No** only if the owner decides the
  HMAC breaks the link; see "Could not decide" in the audit.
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

### Location > Precise Location

- **What:** the search point, rounded to 4 decimal places
  (`YelpEdgeProvider.swift`, `query.origin.rounded(toPlaces: 4)`). Apple:
  Precise Location is "Information that describes the location of a user
  or device with the same or greater resolution as a latitude and
  longitude with three or more decimal places".
- **Path:** phone -> `wsie_nearby` -> Yelp Places search. The function
  stores no coordinate and logs none (`wsie_nearby/index.ts` header and log
  line; migration header: "no table holds a coordinate").
- **Why declared although we keep nothing:** Yelp receives it from our
  server and may keep it under its own terms.
- **Linked: No.** The install ID goes to our server, which keeps no
  location; Yelp receives the point with no install ID and from our
  server's address, not the phone's.
- **Purpose:** App Functionality.
- A typed place goes to Apple (`MapKitGeocoder.swift`,
  `MKGeocodingRequest`); only the resulting point reaches us, as above.

### Search History

- **What:** the dish's search words (`DishSearch.swift`) and, when that
  restriction is set, "halal" or "kosher" (`enums.json`,
  `restrictions[].searchQualifier`), sent to `wsie_nearby` and on to Yelp.
  They are made by the app from the dish, not typed by the person.
- **Stored / logged by us:** no (same proofs as location).
- **Linked: No. Purpose:** App Functionality.
- **Open:** whether "halal" or "kosher" should also be declared as
  Sensitive Info (religious beliefs). Recommendation: no, because the word
  is a dish filter many people use without that belief, and we keep
  nothing; but this is the owner's call (audit, "Could not decide").

## Types answered "not collected", with the reason

| Type | Why not |
|---|---|
| Contact Info, User ID, Financial Info, Contacts, User Content, Browsing History, Purchases | The app has none of these. Restrictions, saved meals, history and typed restriction words stay in the on-phone database (`WSIEData`), but for one ID: to show a saved Yelp place, the app sends its Yelp business ID to `wsie_nearby` (`PlaceLookupBody`), which asks Yelp for it and neither stores nor logs it. Yelp gets no install ID with it. |
| Health & Fitness, Sensitive Info | Diet restrictions never leave the phone except the halal or kosher search word above. |
| Coarse Location | The only location sent is precise (declared). The stored IP hash is never used for location. The host's gateway log may add the country and city of the IP (see below); we do not read it for that. |
| Diagnostics (crash, performance, other) | No crash or performance SDK. Log lines in the edge functions hold an install tag (12 hex characters of the HMAC), the kind of request, status, error labels, timings and counts (`servePost` in `_shared_wsie/http.ts` and the `fields` each handler adds), never a coordinate, search word, business ID, raw install ID or IP (`wsie_nearby/index_test.ts`, the "log line" tests). The privacy policy says so in section 6. They live in the host's log store (see below). Apple's own crash reports are Apple's. |
| Other Usage Data, Advertising Data | None. |

## Hosting provider logs

The host's gateway logs record each request for the plan's log retention
(`supabase/README.md`). They may hold the client IP, its country and city,
and the User-Agent (which carries the app and iOS version). This is the
platform's service log, not data we read for any purpose. It is covered by the Device ID row (App
Functionality) and named in the privacy policy. If the owner wants a
stricter reading, add Other Diagnostic Data (App Functionality, not linked).

## Tracking

**No.** `NSPrivacyTracking` is false and `NSPrivacyTrackingDomains` is
empty. No ad SDK, no IDFA, no `AppTrackingTransparency` prompt needed.
