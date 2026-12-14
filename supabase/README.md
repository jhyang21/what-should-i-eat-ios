# Edge functions

Two Deno functions on the Supabase project that What Should I Eat? shares with other apps on the team. Every function,
table and secret here carries a `wsie_` / `WSIE_` prefix; nothing else in the project is ours to touch.

| Function      | What it does                                                                                                                                                                                 |
| ------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `wsie_nearby` | Guarded proxy to Yelp business search. Walks a ladder of search terms, returns an allow-listed slice of each business. Also looks up one saved business by id and registers App Attest keys. |
| `wsie_event`  | Takes batches of anonymous product events (closed enum, no location, no free text) into `wsie_events`.                                                                                       |

Shared code is in `functions/_shared_wsie/`: HTTP helpers, rate limits, the App Attest flow (copied from another app on
the team) and the production database wiring. Every module is import-safe; production wiring runs only under
`import.meta.main`.

## Contract

Both functions take `POST` with a JSON body and answer JSON with `Cache-Control: no-store`. Every field is checked; an
unknown field is a `bad_request`.

The app sends the project's anon (or publishable) key on the `apikey` header only. It sends no `Authorization` header:
there are no user accounts, so there is no user token to send, and the key must never go as a bearer token. Supabase's
pages disagree on what the gateway does with a publishable key sent as `Authorization: Bearer`:
[Authorization headers](https://supabase.com/docs/guides/functions/auth-headers) says `verify_jwt` accepts it on either
header, while
[Migrating to publishable and secret API keys](https://supabase.com/docs/guides/getting-started/migrating-to-new-api-keys)
says it is rejected as `Invalid JWT`. Both functions keep `verify_jwt = true`, which the first page says lets the key
through on `apikey`. That gate does not authenticate the caller (the same page: "The check alone doesn't authenticate a
caller that sends only an API key"); the key ships in the app. The install ID, the rate limits and App Attest inside
each function are the controls. The smoke run (setup step 5) proves the gateway takes the key on `apikey` alone. If it
refuses it, the fallback is `verify_jwt = false` for both functions plus a check of the `apikey` header in code, as
[Securing Edge Functions](https://supabase.com/docs/guides/functions/auth) describes.

The client IP comes from `clientIp` in `functions/_shared_wsie/http.ts`, the one place that picks the header and the
hop: today the first hop of `x-forwarded-for`. A request without one, or with one that is not an IP address, is a
`bad_request` (fail closed). Whether a caller can forge that hop is not proven (see "Not proven"); until setup step 4
passes, the per-IP limits are not relied on and the global caps are the control.

`installId` is a lowercase UUID with no prefix (`UUID().uuidString.lowercased()` in Swift), for example
`abcdef12-3456-4789-8abc-def012345678`. The functions never store it: rate keys, App Attest rows and event rows hold
HMAC-SHA256 of it under `WSIE_IP_HASH_KEY`.

Both functions fail closed: if the rate limiter cannot answer, the request is `upstream`, never served unlimited.

`supabase/contract.json` is the contract in data: the error codes and statuses, each request's fields, the diet words,
the sorts, the lookup's `op` and id pattern, the event types, modes and sources, and every numeric limit the app must
stay inside. `functions/_shared_wsie/contract_test.ts` fails if a function's constants differ from it, and the app's
`ContractTests.swift` fails if the client's do. Change it, both sides and this page in one PR.

### Errors

One shape for every failure: `{ "error": "<code>" }`, plus, on a lookup's `upstream` only, an allow-listed `reason`
("place lookup"). The server's log line for the request also names the check that failed (`detail`); the caller never
sees it. Only the native app calls these functions, so there is no CORS: `OPTIONS` is a `bad_request` like any other
method but POST.

| Code             | Status | When                                                                                                                                                                                                                                                                                                                                                                        |
| ---------------- | ------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `bad_request`    | 400    | Not POST, not a JSON object, over the size limit, unknown `op`, unknown or invalid field.                                                                                                                                                                                                                                                                                   |
| `attest_failed`  | 401    | App Attest refused (see below).                                                                                                                                                                                                                                                                                                                                             |
| `rate_limited`   | 429    | A rate window is full. `Retry-After` is the seconds until that window ends (the minute, hour or UTC day).                                                                                                                                                                                                                                                                   |
| `upstream`       | 502    | Yelp failed (a 4xx or 3xx other than a lookup's answer about one business, a 5xx, the 8 s timeout for the whole ladder or lookup, a body that is not the documented shape, unreachable); the day's Yelp budget is spent; the rate limiter or another database call failed. The app falls back to Apple Maps. A lookup's `upstream` may add a `reason` (see "place lookup"). |
| `not_configured` | 503    | `YELP_API_KEY` or `WSIE_ATTEST_MODE` (search and lookup only), or `WSIE_IP_HASH_KEY`, is not set.                                                                                                                                                                                                                                                                           |

### `wsie_nearby`: search

```jsonc
{
  "installId": "<lowercase UUID>",
  "lat": 37.788,
  "lng": -122.4075, // degrees
  "terms": ["pho", "vietnamese noodle soup", "vietnamese"], // 1–4, most specific first
  "qualifiers": ["halal", "gluten-free"], // optional, 1–5 distinct: halal | kosher | vegan | vegetarian | gluten-free
  "radiusM": 1600, // optional, 1–40000 metres
  "priceMax": 2, // optional, 1–4 ($ to $$$$)
  "openNow": true, // optional
  "sort": "best_match", // optional: best_match | distance | rating
  "limit": 10 // optional, 1–20, default 10
}
```

A term is 1–60 characters: letters, digits, spaces and `' & . , -`. The function tries each term in order (with the
qualifiers in front, in the order sent) and stops at the first that returns at least `min(3, limit)` places. If none
does, it returns the rung with the most places. Every rung empty is a normal 200 with `places: []`.

Each Yelp call (not each request) is paid for three times, all or nothing: from the caller's IP share of the UTC day,
from its install share, and from the global daily budget `WSIE_YELP_DAILY_CAP` (default 150; the Yelp trial allows 5,000
calls in total). A refused call spends nothing of any of them (see "Rate limits"). If a payment is refused partway down
the ladder, the walk stops and the best rung so far is returned if it has places. With nothing to return, a spent share
is `rate_limited` (until the UTC day ends) and a spent global budget is `upstream`, so the app falls back to Apple Maps
instead of showing a false empty list. See "Yelp shares" below for the numbers.

```jsonc
{
  "source": "yelp",
  "matchedTerm": "vietnamese noodle soup", // the term as sent (trimmed, inner spaces collapsed), without the qualifiers; null if no places
  "rung": 1, // 0-based index into terms; null if no places
  "places": [{
    "id": "…",
    "name": "…",
    "rating": 4.5,
    "reviewCount": 812,
    "price": "$$", // or null
    "distanceM": 413, // whole metres, or null
    "lat": 37.78,
    "lng": -122.41, // or null
    "address": "100 Example St, San Francisco, CA 94102", // or null
    "categories": ["Vietnamese", "Noodles"],
    "url": "https://www.yelp.com/biz/…", // an https yelp.com page
    "isClosedNow": false // null when Yelp sends no hours
  }],
  "attribution": { "text": "Results from Yelp", "url": "https://www.yelp.com" }
}
```

Permanently closed businesses are dropped, and so is any business without an https yelp.com link, a rating or a review
count: Yelp's display rules require the app to show all three, so a place without them cannot be shown. No photos, phone
numbers or review text leave the function.

### `wsie_nearby`: place lookup

Looks up one saved Yelp business again, so the app can show a saved place:

```jsonc
{
  "op": "place",
  "installId": "<lowercase UUID>",
  "id": "<Yelp business id>" // ^[A-Za-z0-9_-]{1,64}$
}
```

`id` is only ever an id a search returned. Yelp's ids are 22 characters of letters, digits, `-` and `_`; the pattern
leaves room up to 64. Owner: the edge-function owner. What changes it: a real id that search returned and the lookup
refuses (log line `detail: id` on `op: place`). Any other `op` value is a `bad_request`, so a typo never runs a search.

The guard is the same as search's, in the same order: secrets first, then the per-minute request limits, then the App
Attest assertion over the body bytes. The lookup is one call to `GET https://api.yelp.com/v3/businesses/{id}`, under the
same 8 s timeout, paid for like one search rung: one unit of the IP share, the install share and the global budget, all
or nothing. A spent share is `rate_limited` until the UTC day ends; a spent budget is `upstream`.

```jsonc
{
  "source": "yelp",
  "place": { "id": "…", "name": "…", "distanceM": null /* , … */ }, // the search place shape, or null
  "attribution": { "text": "Results from Yelp", "url": "https://www.yelp.com" }
}
```

The place goes through the same allow-list as search. `distanceM` is always null: a lookup has no origin. `isClosedNow`
comes from Yelp's `hours` (the details name) or `business_hours`, as an array or an object. `place` is null for an
answer about this one business, and the log line gives the reason without any id:

| Yelp answer                                                                                    | `lookup`       |
| ---------------------------------------------------------------------------------------------- | -------------- |
| 404, or a business closed for good                                                             | `gone`         |
| 400, 410, a 403 whose `error.code` is `BUSINESS_UNAVAILABLE`, or a business with no id or name | `unavailable`  |
| no yelp.com link, rating or review count                                                       | `not_showable` |
| a business under another id                                                                    | `id_changed`   |
| a 3xx (never followed)                                                                         | `moved`        |

A name is sent with Unicode White_Space trimmed from both ends; a blank name counts as no name. A null place with a Yelp
status (404, 400, 410, 403 or a 3xx) also logs `yelp_status`. The app keeps each null like "gone", so that id is asked
once per cache life and never pauses other lookups. Any other Yelp answer is `upstream`. On a lookup (never a search) an
`upstream` that is about the service, not the business, adds a `reason`, built from the status alone and never from
Yelp's body or code:

| Yelp answer                                                    | `reason`            |
| -------------------------------------------------------------- | ------------------- |
| 429, or the day's Yelp budget is spent                         | `yelp_rate_limited` |
| 401, or a 403 whose `error.code` is not `BUSINESS_UNAVAILABLE` | `yelp_key_refused`  |
| no answer within the timeout, or a network failure             | `yelp_unreachable`  |
| a 5xx, any other 4xx, or a body that is not a JSON object      | none                |

`contract.json` (`place.upstreamReasons`) pins the reasons. What the app does with each answer, and what it costs, is
written once, in app spec 6.3 (R2). A 403 never counts on its status alone, so a revoked key cannot make every saved
place "gone" for a day. Only the `lookup` value and the `upstream` category are logged, never the id or Yelp's message
text. Which 4xx Yelp sends for one business is not proven (see "Not proven").

Checked by hand: on 2026-12-13, `https://www.yelp.com/biz/{id}` (a real business id, not the docs' sample, which gives
404) redirected to the business's own page. The app builds a saved place's link that way when it has no fresh place
(`YelpLinks.businessPage(for:)`). This is Yelp website behaviour, not an API promise, so it can change; a row with a
broken link still shows its saved data. Checked again when Yelp changes its business page paths.

### `wsie_nearby`: App Attest

Register a key once per install (the same flow other apps on the team use):

```jsonc
{
  "op": "attest",
  "installId": "<lowercase UUID>",
  "keyId": "<base64 key id>",
  "attestation": "<base64 attestation object>",
  "timestamp": 1765375402
}
```

`keyId` is the base64 SHA-256 of the key, 44 characters; the URL-safe alphabet (`-`, `_`) is also accepted. Key IDs are
stored and looked up in standard base64, so one key has one row and one counter whichever spelling a request uses.

`clientDataHash` for `attestKey` is SHA-256 of the UTF-8 string `"<installId>|<timestamp>"`; the timestamp is Unix
seconds and must be within 300 s of server time. Success is `204` with no body. Limit: 5 an hour per IP and per install.
Registration is insert-only: sending a stored key again for the same install is `204` and changes nothing (the counter
stays); a key stored for another install is `attest_failed`. Only production App Attest keys are accepted, so the app
entitlement must be the production environment.

On each search and lookup, send `x-wsie-key-id: <keyId>` and `x-wsie-assertion: <base64 assertion>`, where the
assertion's `clientDataHash` is SHA-256 of the exact request body bytes. The assertion counter must rise on every call,
so the client sends attested requests one at a time. The stored counter moves only if it is still below the new one (one
atomic update), so the same assertion sent twice, even at once, is served once; the copy is `attest_failed`. If the
counter cannot be written, the search is `upstream`.

`WSIE_ATTEST_MODE` decides what happens:

- `off`: headers are ignored.
- unset or empty: every search is `not_configured`. A missing secret must not quietly mean a weaker control, so setup
  step 2 sets `grace` on purpose.
- `grace`: no headers is served and logged as `unattested`; headers that are present must verify.
- `enforce` (or any other value): no headers is `attest_failed`.

In every mode but `off`, one header without the other is `attest_failed`.

### `wsie_event`

```jsonc
{
  "installId": "<lowercase UUID>",
  "appVersion": "1.0.0 (12)", // digits and dots, optional " (build)"
  "batchId": "<lowercase UUID>", // optional; reuse it when retrying the same batch
  "events": [ // 1–50
    {
      "type": "dish_shown",
      "ts": "2026-12-10T14:01:05.250Z",
      "dishId": "pho-bo",
      "mode": "guided",
      "ms": 5250,
      "questions": 4,
      "first": true
    }
  ]
}
```

Event fields: `type` (required, one of `session_started`, `question_answered`, `dish_shown`, `dish_accepted`,
`dish_rejected`, `dish_refined`, `guided_completed`, `guided_abandoned`, `places_shown`, `place_opened`,
`directions_opened`, `meal_saved`, `meal_confirmed`), `ts` (required, UTC ISO-8601 ending in `Z` with 0–3 fraction
digits, a real calendar date and time, at most 30 days old and 5 minutes ahead), `dishId` (`^[a-z0-9-]{1,48}$`), `mode`
(`guided` | `instant`; required on `dish_shown` and `dish_accepted`), `ms` (0–86 400 000), `questions` (0–50), `rung`
(0–3), `source` (`yelp` | `apple`), `first` (boolean, `dish_shown` only). One bad event refuses the whole batch. Answer:
`{ "ok": true, "accepted": 3 }`.

`dishId` is also checked against `functions/wsie_event/dish_ids.json`. It ships as `[]`, which checks nothing; once it
has entries, any ID not in the list is refused, and so is the whole batch that holds it. Owner: the edge-function owner.
Removal condition for the empty list: fill it from the catalogue once the catalogue is approved. From then on the list
must hold every dish ID in every build in use, so add new IDs and redeploy `wsie_event` before an app build that ships
them, and never remove an ID while a build that has it is in use.

With a `batchId`, each row is stored once: a retry of a batch already stored answers `{ "ok": true, "accepted": 0 }` (or
the count of rows that were missing). Without one, a retry is stored twice.

For the metric views to work, the app sets `ms` on `dish_shown` to the time since that session's `session_started`, sets
`first: true` on the session's first `dish_shown` only, and sets `source` on `places_shown`.

### Rate limits

| Function             | Window                       | Limit                                                   |
| -------------------- | ---------------------------- | ------------------------------------------------------- |
| `wsie_nearby`        | per IP, minute               | 30 requests                                             |
| `wsie_nearby`        | per install, minute          | 10 requests                                             |
| `wsie_nearby`        | per IP, UTC day              | a fifth of the cap in Yelp calls (30 at the default)    |
| `wsie_nearby`        | per install, UTC day         | a tenth of the cap in Yelp calls (15 at the default)    |
| `wsie_nearby`        | everyone, UTC day            | `WSIE_YELP_DAILY_CAP` Yelp calls (the cap; default 150) |
| `wsie_nearby` attest | per IP and per install, hour | 5 registrations                                         |
| `wsie_event`         | per IP, minute               | 60 requests                                             |
| `wsie_event`         | per IP, UTC day              | 5,000 events                                            |
| `wsie_event`         | per install, minute          | 10 requests                                             |
| `wsie_event`         | per install, UTC day         | 2,000 events                                            |
| `wsie_event`         | everyone, UTC day            | 50,000 events                                           |

The limits one step checks are charged all or nothing, in one call to `wsie_consume_rates`: if any of them is full, none
is charged and no counter row is written. So an install refused by its own limit spends nothing of the address it shares
with other phones, a refused caller spends nothing of everyone's, and a caller who rotates install IDs against a full IP
limit adds no install rows at that step. When more than one is full, the one reported (and its `Retry-After`) is the
first in the order IP, install, everyone. The steps: `wsie_event` checks all five of its limits in one call.
`wsie_nearby` checks its two request limits in one call, before any App Attest key lookup, and then the three Yelp-call
limits in one call per Yelp call (a place lookup is one Yelp call); so a search refused by a Yelp share has already
spent its request units and written its install's minute row (at most 30 such searches a minute per IP, which bounds the
rows a rotating caller can add; the prune clears them after two days). Registration checks its two limits in one call. A
batch counts every event in it against the day caps.

**Privacy.** Our tables hold only HMACs under `WSIE_IP_HASH_KEY`: these functions store neither the address nor the
install ID, and their log lines hold neither. Supabase's own logs are separate. The function invocation log keeps only
the `accept`, `content-length`, `host` and `user-agent` request headers, so no IP
([Edge Functions logging](https://supabase.com/docs/guides/functions/logging)). The API gateway log (`edge_logs`) has
fields for `cf_connecting_ip`, `x_real_ip` and the caller's country and city
([Logs field reference](https://supabase.com/docs/guides/observability/log-field-reference)), so it may hold client IPs
for the plan's log retention (1 day on Free, 7 on Pro, 28 on Team, 90 on Enterprise; the pricing page lists this for
"API & Database" logs). This code cannot turn that off; the app's privacy details must allow for it.

An IPv4 caller is one address. An IPv6 caller is its /64 network: one home or phone is handed a whole /64 and can pick a
fresh address for every request, so counting addresses would hand out fresh limits for free. An IPv4-mapped IPv6 address
(`::ffff:a.b.c.d`) counts as the IPv4 address. A forwarded value that is not an IP address is a `bad_request`.

**Yelp shares.** `yelpShares` in `functions/wsie_nearby/index.ts` is the only place these numbers come from. An install
may spend a tenth of the day's cap and an IP a fifth (an address can hold several installs, such as a household or a
carrier's shared address), so at least ten installs, or five addresses, must take part to drain the budget. Neither
share drops below one full ladder of 4 calls, so a caller's first search can always finish; below a cap of 40 that floor
wins. Owner: the edge-function owner. What changes them: a paid Yelp plan, which raises `WSIE_YELP_DAILY_CAP` (the
shares follow it with no code change), or logs showing real users refused by a share: `yelp_stopped: caller_share`
(results came back short) or `detail: yelp_caller_share` (a 429).

**Event caps.** `EVENTS_PER_DAY` in `functions/wsie_event/index.ts` is the global cap, and the IP (a tenth) and install
(a twenty-fifth) caps derive from it. At about 200 bytes a row, 50,000 events is some 10 MB a day, the most a flood
spread over many addresses can write to the shared database. A session sends a few dozen events, so the cap is also room
for a thousand or more active installs a day. Owner: the edge-function owner. What changes it: daily active installs
near a thousand (logs show `detail: e:g` refusals), or the shared project's storage plan changing.

**Retention.** `wsie_events` rows are deleted once their device time is 180 days old (`wsie_prune_events`, daily at
03:17 UTC). The metric views are weekly, and 26 weeks show a trend across two quarters; no stated metric looks further
back, and the install HMAC still links one install's events, so rows are kept no longer than that. Rate counters are
deleted after two days. Owner: the edge-function owner; a metric that needs a longer look-back changes it, here and in
the SQL together.

## Owner setup (not done by any agent)

1. Apply `migrations_reference/20261210120000_wsie_init.sql` once in the SQL editor. It creates `wsie_rate`,
   `wsie_attest_keys`, `wsie_events`, the `wsie_consume_rates`, `wsie_prune_rate` and `wsie_prune_events` functions, the
   five `wsie_metric_*` views and the `wsie-prune-rate` and `wsie-prune-events` cron jobs. All of it is service-role
   only. The cron jobs (and `create extension if not exists pg_cron`, a no-op where another app already enabled it) are
   the one thing outside the `wsie_` prefix: they are rows in the project's `cron.job` table, named `wsie-prune-rate`
   and `wsie-prune-events`.

   The reference SQL has never been run on the project; check that before running it. Run
   `select proname, proacl from pg_proc where proname like 'wsie_%';` first. If it lists any `wsie_` function, an
   earlier draft was applied: drop the old function
   (`drop function if exists public.wsie_consume_rate(text, text, int, int);`) and the three `wsie_` tables first (no
   data has been written yet). After applying, run the same query again: `anon` and `authenticated` must hold no
   EXECUTE. Then run the check of the all-or-nothing rate function, from the repo root, with a connection string for the
   `postgres` role. It needs `psql`; on Windows run it from Git Bash, since WSL has no outbound network on the build PC.
   Use the session pooler string (port 5432 on the pooler host) unless the project has IPv4 on its direct connection;
   the transaction pooler also works.

   ```sh
   WSIE_DB_URL='<connection string>' supabase/checks/wsie_rate_check.sh
   ```

   It ends with `wsie_rate_check passed: both parts`; anything else is a failure, so do not deploy. Part 1
   (`checks/wsie_consume_rates_check.sql`, which can also be pasted into the SQL editor alone) shows that a refusal
   charges nothing and writes no row, and that a missing limit and a repeated key are refused. Part 2 runs two calls
   that share counters in opposite orders while a third session holds one of them, so that locking in any order but the
   sorted one would deadlock. It deletes every row it wrote.
2. Set the secrets:

   ```sh
   npx supabase secrets set YELP_API_KEY=… --project-ref <project-ref>
   npx supabase secrets set WSIE_IP_HASH_KEY=<random 32+ bytes> --project-ref <project-ref>
   npx supabase secrets set WSIE_YELP_DAILY_CAP=150 --project-ref <project-ref>
   npx supabase secrets set WSIE_ATTEST_MODE=grace --project-ref <project-ref>
   ```

   `WSIE_IP_HASH_KEY` is the hashing secret: it keys the HMAC of both client IPs and install IDs (the name stays for
   history). Both functions answer `not_configured` without it. Changing it later splits every install's history in
   `wsie_events` and orphans every App Attest key, so set it once.

   `WSIE_YELP_DAILY_CAP` is the number of Yelp calls allowed per UTC day across all users; each caller's share follows
   it (see "Yelp shares"). A value that is not a whole number means 150; `0` turns Yelp off and every search falls back
   to Apple Maps.

   `WSIE_ATTEST_MODE` must be set: unset, every search is `not_configured`. Start with `grace`.

   Move `WSIE_ATTEST_MODE` to `enforce` once every build in use attests. Before that release, set the app's attest
   back-off (`AppAttestClient.rejectionBackoff`) from one day to one hour. Under `enforce` a device in back-off gets no
   Yelp results, only Apple Maps, so a day is too long a penalty for a lost key or a refused assertion. One hour is one
   registration try an hour per device, well inside the server's five an hour.
3. Deploy only these two functions, from the repo root:

   ```sh
   npx supabase functions deploy wsie_nearby --project-ref <project-ref>
   npx supabase functions deploy wsie_event --project-ref <project-ref>
   ```

4. Find out which header carries the true client address. `clientIp` reads the first hop of `x-forwarded-for`, and no
   Supabase page says whether a caller can forge it. Set `WSIE_IP_PROBE=on`; each request's log line then carries
   `ip_probe`: for `client_ip` (the address `clientIp` reads), the last `x-forwarded-for` hop, `x-real-ip` and
   `cf-connecting-ip`, whether the value is `absent`, `not_ip`, or the first 8 characters of its bucket's HMAC (the hash
   the rate keys use, never the address), and the number of `x-forwarded-for` hops. Send the same junk key registration
   three times: plain, with a forged `x-forwarded-for` and with a forged `x-real-ip`. Each answers `attest_failed` after
   one unit of the hourly `attest:i` and `attest:ip` windows; nothing is stored and no Yelp call is made.

   ```sh
   URL=https://<project-ref>.supabase.co/functions/v1/wsie_nearby
   BODY='{"op":"attest","installId":"00000000-0000-4000-8000-000000000000","keyId":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","attestation":"AAAA","timestamp":'"$(date +%s)"'}'
   H=(-H "apikey: <anon key>" -H 'Content-Type: application/json')
   curl -s -X POST "$URL" "${H[@]}" -d "$BODY"
   curl -s -X POST "$URL" "${H[@]}" -H 'x-forwarded-for: 198.51.100.77' -d "$BODY"
   curl -s -X POST "$URL" "${H[@]}" -H 'x-real-ip: 198.51.100.78' -d "$BODY"
   ```

   Read the three `wsie_nearby` log lines with `op: attest`, then set `WSIE_IP_PROBE=off`. A candidate is trusted when
   it is present and the same in all three lines. Then:

   - `client_ip` the same in all three: the code is right. The per-IP limits are relied on from now; strike the item
     from "Not proven".
   - `client_ip` changed with the forged header, `cf_connecting_ip` the same in all three: in `clientIp`, read
     `req.headers.get('cf-connecting-ip')` and drop the hop split. Redeploy and run this step again.
   - Else `xff_last` the same in all three (the platform appends after a forged hop): in `clientIp`, read the last hop,
     `header.split(',').at(-1)?.trim()`. Redeploy and run this step again.
   - Else `x_real_ip` the same in all three: in `clientIp`, read `req.headers.get('x-real-ip')`. Redeploy and run this
     step again.
   - None the same: no header can be trusted. The per-IP limits stay unrelied on, the global caps stay the control, and
     the owner decides whether to ship.
5. The live smoke run in `functions/wsie_nearby/smoke/`. Its first step calls each function with the key on `apikey`
   only and stops with an error if the gateway refuses it; see "Contract" for the fallback.

   No build with search goes to testers before this gateway check passes. If the gateway refuses the key on `apikey`,
   every search falls back to Apple Maps and no telemetry is sent, and the app cannot fix that: it reads the gateway's
   401 as "no key in this build" (`ProviderFailure.notConfigured`; telemetry keeps its queue). It leaves the App Attest
   key alone and starts no back-off, because only a 401 with the body `{"error":"attest_failed"}` is about the key.

## Not proven

- **Client IP header.** Which header carries the true client address, and whether a caller can forge it. Until setup
  step 4 passes, the per-IP limits are not relied on and the global caps (`WSIE_YELP_DAILY_CAP`, `EVENTS_PER_DAY`) are
  the control. Removed when step 4 passes, with `clientIp` changed if it says so.
- **Gateway key.** That `verify_jwt = true` lets the key through on `apikey` alone (Supabase's pages disagree; see
  "Contract"). Removed when the smoke run's gateway check passes.
- **All-or-nothing rate SQL.** `wsie_consume_rates` has never run on a real Postgres. The handler tests hold the
  functions to its contract through an in-memory double (`memoryRates` in `functions/_shared_wsie/testing.ts`), and
  `sql_reference_test.ts` pins its text; neither runs SQL. The lock order (a loop over the charges sorted by key, so two
  calls that share counters cannot deadlock) rests on reading the Postgres docs. A deadlock would show as a
  `rate_limit_unavailable` log line and an `upstream` answer (fail closed), never as a limit switched off. Removed when
  `supabase/checks/wsie_rate_check.sh` passes in setup step 1: one refusal leaves the counts unchanged, and two sessions
  with shared counters in opposite orders do not deadlock. The script itself has never run either: it was written where
  no `psql` or database was at hand and checked only by reading, so its first run on the project is also its own test.
  If it fails for a reason in the script rather than the function, fix the script and run it again before relying on
  either.
- **Business details shape.** The place lookup reads `GET /v3/businesses/{id}` as one business object with the search
  fields. `fixtures/yelp_business_details.json` was written from Yelp's API reference, not recorded. Removed when the
  owner records a live details answer and the tests pass on it (see `functions/wsie_nearby/fixtures/README.md`).
- **The `hours` field.** Yelp's details reference names `hours`, an array in its schema and an object in its example;
  the function reads both shapes, and `business_hours` too. Removed when a recorded details answer shows which name and
  shape Yelp sends.
- **The id-only path.** That `/v3/businesses/{id}` answers 200 for an id search returned, and 404 for one Yelp no longer
  has. Removed when the owner looks up a live id and a made-up one with a real key and records both answers.
- **A different id in the answer.** Yelp does not document whether details for a merged or moved business answer with
  another id. If one does, the lookup returns `place: null` and logs `lookup: id_changed` (no id in the log), and the
  app refuses such an answer too. Removed, or the rule changed, when the owner sees `id_changed` in the logs and finds
  out what Yelp meant by it.
- **What a 3xx from the details call means.** Yelp does not document one. A third-party Yelp client reads a 301 as a
  business id that moved. The function asks with `redirect: 'manual'` (checked on Deno 2.9.5: `fetch` hands back the 3xx
  with its status), never follows it, reads no new id from it, and answers `place: null` with `lookup: moved` and
  `yelp_status`. A search that meets a 3xx is `upstream` (`yelp_redirect`). Removed, or the rule changed, when the owner
  sees `lookup: moved` in the logs and finds out what Yelp meant by it.
- **Which 4xx Yelp sends for one business.** Yelp documents 404 for an unknown id, not what details answers for a
  business it will not show. The lookup assumes, from memory and not checked, that Yelp sends a 403 with `error.code`
  `BUSINESS_UNAVAILABLE`, and treats it, a 400 and a 410 as `lookup: unavailable`. Any other 403 is `upstream` with
  `reason: yelp_key_refused`. If the code is wrong, a dead business's 403 reads as a refused key: each visit, its lookup
  pauses Yelp lookups until the next `resume()`, one request a visit, and the other rows show saved data (app spec 6.3,
  R2); if a 400 or 410 can mean a key fault, a bad key hides saved places for a cache life. Removed, or
  `UNAVAILABLE_STATUSES` and `BUSINESS_UNAVAILABLE_CODE` changed, when the owner sees `lookup: unavailable` or
  `yelp_status` 4xx on `op: place` in the logs and checks that business on yelp.com.

## Tests

```sh
deno fmt --check
deno lint
deno check --frozen supabase/functions/wsie_nearby/index.ts supabase/functions/wsie_event/index.ts supabase/functions/wsie_nearby/smoke/smoke.ts
deno test --frozen --allow-env --allow-read=supabase/migrations_reference supabase/functions/
```

Every dependency is injected: no test opens a socket or needs a database, and the tests run without `--allow-net`.
`--allow-env` is there for one library that reads an env var at import. `--allow-read` covers only the reference SQL,
which `sql_reference_test.ts` checks for the prune jobs. `deno.json` turns off the `no-import-prefix` lint rule, because
the functions import by URL the way Supabase bundles them. The two App Attest tests that need a real device attestation
run only when `functions/_shared_wsie/fixtures/attestation.json` exists and the run may read it, so CI always skips them
(see the README there).

The `deno` job in `.github/workflows/ci.yml` runs the same four commands. It needs no secrets. It also fails on any
`esm.sh` import: esm.sh rebuilds modules, so their bytes drift from the hash in `deno.lock`. Use `npm:` or `jsr:`.
