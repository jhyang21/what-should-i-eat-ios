# Edge functions

Two Deno functions on the Supabase project that What Should I Eat? shares with other apps on the team. Every function,
table and secret here carries a `wsie_` / `WSIE_` prefix; nothing else in the project is ours to touch.

| Function      | What it does                                                                                                                                           |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `wsie_nearby` | Guarded proxy to Yelp business search. Walks a ladder of search terms, returns an allow-listed slice of each business. Also registers App Attest keys. |
| `wsie_event`  | Takes batches of anonymous product events (closed enum, no location, no free text) into `wsie_events`.                                                 |

Shared code is in `functions/_shared_wsie/`: HTTP helpers, rate limits, the App Attest flow (copied from another app on
the team) and the production database wiring. Every module is import-safe; production wiring runs only under
`import.meta.main`.

## Contract

Both functions take `POST` with a JSON body, the anon key in `Authorization: Bearer` and `apikey`, and answer JSON with
`Cache-Control: no-store`. Every field is checked; an unknown field is a `bad_request`. A request with no client IP (no
`x-forwarded-for`) is a `bad_request`.

`installId` is a lowercase UUID with no prefix (`UUID().uuidString.lowercased()` in Swift), for example
`abcdef12-3456-4789-8abc-def012345678`. The functions never store it: rate keys, App Attest rows and event rows hold
HMAC-SHA256 of it under `WSIE_IP_HASH_KEY`.

Both functions fail closed: if the rate limiter cannot answer, the request is `upstream`, never served unlimited.

### Errors

One shape for every failure: `{ "error": "<code>" }`. The server's log line for the request also names the check that
failed (`detail`); the caller never sees it. Only the native app calls these functions, so there is no CORS: `OPTIONS`
is a `bad_request` like any other method but POST.

| Code             | Status | When                                                                                                                                                                                                |
| ---------------- | ------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `bad_request`    | 400    | Not POST, not a JSON object, over the size limit, unknown or invalid field.                                                                                                                         |
| `attest_failed`  | 401    | App Attest refused (see below).                                                                                                                                                                     |
| `rate_limited`   | 429    | A rate window is full. Sends `Retry-After: 60`.                                                                                                                                                     |
| `upstream`       | 502    | Yelp failed (4xx/5xx, 8 s timeout for the whole ladder, bad JSON, unreachable); the day's Yelp budget is spent; the rate limiter or another database call failed. The app falls back to Apple Maps. |
| `not_configured` | 503    | `YELP_API_KEY` (search only) or `WSIE_IP_HASH_KEY` is not set.                                                                                                                                      |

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

The older one-word form, `"qualifier": "halal"`, still works; sending both is a `bad_request`. Owner: the edge-function
owner. Removal condition: drop `qualifier` once every build in use sends `qualifiers` (the client switch is
`YelpEdgeProvider.qualifierEncoding`).

Each Yelp call (not each request) spends one unit of a global daily budget, `WSIE_YELP_DAILY_CAP` (default 150; the Yelp
trial allows 5,000 calls in total). If the budget runs out before the first call, the answer is `upstream`. If it runs
out partway down the ladder, the walk stops: the best rung so far is returned if it has places, else `upstream`, so the
app falls back to Apple Maps instead of showing a false empty list.

```jsonc
{
  "source": "yelp",
  "matchedTerm": "vietnamese noodle soup", // the term as sent (trimmed, inner spaces collapsed), without the qualifiers; null if no places
  "rung": 1, // 0-based index into terms; null if no places
  "places": [{
    "id": "…",
    "name": "…",
    "rating": 4.5, // or null
    "reviewCount": 812, // or null
    "price": "$$", // or null
    "distanceM": 413, // whole metres, or null
    "lat": 37.78,
    "lng": -122.41, // or null
    "address": "100 Example St, San Francisco, CA 94102", // or null
    "categories": ["Vietnamese", "Noodles"],
    "url": "https://www.yelp.com/biz/…", // https Yelp page only, else null
    "isClosedNow": false // null when Yelp sends no hours
  }],
  "attribution": { "text": "Results from Yelp", "url": "https://www.yelp.com" }
}
```

Permanently closed businesses are dropped. No photos, phone numbers or review text leave the function.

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

`clientDataHash` for `attestKey` is SHA-256 of the UTF-8 string `"<installId>|<timestamp>"`; the timestamp is Unix
seconds and must be within 300 s of server time. Success is `204` with no body. Limit: 5 an hour per IP and per install.
Registration is insert-only: sending a stored key again for the same install is `204` and changes nothing (the counter
stays); a key stored for another install is `attest_failed`. Only production App Attest keys are accepted, so the app
entitlement must be the production environment.

On each search, send `x-wsie-key-id: <keyId>` and `x-wsie-assertion: <base64 assertion>`, where the assertion's
`clientDataHash` is SHA-256 of the exact request body bytes. The assertion counter must rise on every call, so the
client sends attested searches one at a time. The stored counter moves only if it is still below the new one (one atomic
update), so the same assertion sent twice, even at once, is served once; the copy is `attest_failed`. If the counter
cannot be written, the search is `upstream`.

`WSIE_ATTEST_MODE` decides what happens:

- `off`: headers are ignored.
- `grace` (the default when unset): no headers is served and logged as `unattested`; headers that are present must
  verify.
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

| Function             | Window                       | Limit                                          |
| -------------------- | ---------------------------- | ---------------------------------------------- |
| `wsie_nearby`        | per IP, minute               | 30 requests                                    |
| `wsie_nearby`        | per IP, UTC day              | 300 requests                                   |
| `wsie_nearby`        | per install, minute          | 10 requests                                    |
| `wsie_nearby`        | per install, UTC day         | 200 requests                                   |
| `wsie_nearby`        | everyone, UTC day            | `WSIE_YELP_DAILY_CAP` Yelp calls (default 150) |
| `wsie_nearby` attest | per IP and per install, hour | 5 registrations                                |
| `wsie_event`         | per IP, minute               | 60 requests                                    |
| `wsie_event`         | per IP, UTC day              | 20,000 events                                  |
| `wsie_event`         | per install, minute          | 10 requests                                    |
| `wsie_event`         | per install, UTC day         | 2,000 events                                   |

IP limits are checked before install limits, so a refused IP spends no install budget; all request limits are checked
before any App Attest key lookup. A batch counts every event in it against the day caps. IP and install keys are HMACs
under `WSIE_IP_HASH_KEY`; neither the address nor the install ID is stored.

## Owner setup (not done by any agent)

1. Apply `migrations_reference/20261210120000_wsie_init.sql` once in the SQL editor. It creates `wsie_rate`,
   `wsie_attest_keys`, `wsie_events`, the `wsie_consume_rate` and `wsie_prune_rate` functions, the five `wsie_metric_*`
   views and the `wsie-prune-rate` cron job. All of it is service-role only. The cron job (and
   `create extension if not
   exists pg_cron`, a no-op where another app already enabled it) is the one thing outside
   the `wsie_` prefix: it is a row in the project's `cron.job` table, named `wsie-prune-rate`. After applying, check
   that `anon` and `authenticated` hold no EXECUTE: `select proname, proacl from pg_proc where proname like 'wsie_%';`.
   If the table already exists from an earlier draft of this file, drop the three `wsie_` tables first; no data has been
   written yet.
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

   `WSIE_YELP_DAILY_CAP` is the number of Yelp calls allowed per UTC day across all users. A value that is not a whole
   number means 150; `0` turns Yelp off and every search falls back to Apple Maps.

   Move `WSIE_ATTEST_MODE` to `enforce` once every build in use attests. Before that release, set the app's attest
   back-off (`AppAttestClient.rejectionBackoff`) from one day to one hour. Under `enforce` a device in back-off gets no
   Yelp results, only Apple Maps, so a day is too long a penalty for a lost key or a refused assertion. One hour is one
   registration try an hour per device, well inside the server's five an hour.
3. Deploy only these two functions, from the repo root:

   ```sh
   npx supabase functions deploy wsie_nearby --project-ref <project-ref>
   npx supabase functions deploy wsie_event --project-ref <project-ref>
   ```

4. Optional: the live smoke run in `functions/wsie_nearby/smoke/`.

## Tests

```sh
deno fmt --check
deno lint
deno check --frozen supabase/functions/wsie_nearby/index.ts supabase/functions/wsie_event/index.ts supabase/functions/wsie_nearby/smoke/smoke.ts
deno test --frozen --allow-env supabase/functions/
```

Every dependency is injected: no test opens a socket or needs a database, and the tests run without `--allow-net`.
`--allow-env` is there for one library that reads an env var at import. `deno.json` turns off the `no-import-prefix`
lint rule, because the functions import by URL the way Supabase bundles them. The two App Attest tests that need a real
device attestation run only when `functions/_shared_wsie/fixtures/attestation.json` exists and the run has
`--allow-read`, so CI always skips them (see the README there).

The `deno` job in `.github/workflows/ci.yml` runs the same four commands. It needs no secrets. It also fails on any
`esm.sh` import: esm.sh rebuilds modules, so their bytes drift from the hash in `deno.lock`. Use `npm:` or `jsr:`.
