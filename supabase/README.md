# Edge functions

Two Deno functions on the Supabase project that What Should I Eat? shares with Relora and TidyNote. Every function,
table and secret here carries a `wsie_` / `WSIE_` prefix; nothing else in the project is ours to touch.

| Function      | What it does                                                                                                                                           |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `wsie_nearby` | Guarded proxy to Yelp business search. Walks a ladder of search terms, returns an allow-listed slice of each business. Also registers App Attest keys. |
| `wsie_event`  | Takes batches of anonymous product events (closed enum, no location, no free text) into `wsie_events`.                                                 |

Shared code is in `functions/_shared_wsie/`: HTTP helpers, rate limits, the App Attest flow (copied from TidyNote) and
the production database wiring. Every module is import-safe; production wiring runs only under `import.meta.main`.

## Contract

Both functions take `POST` with a JSON body, the anon key in `Authorization: Bearer` and `apikey`, and answer JSON with
`Cache-Control: no-store`. Every field is checked; an unknown field is a `bad_request`.

### Errors

One shape for every failure: `{ "error": "<code>" }`.

| Code             | Status | When                                                                                                                        |
| ---------------- | ------ | --------------------------------------------------------------------------------------------------------------------------- |
| `bad_request`    | 400    | Not POST, not a JSON object, over the size limit, unknown or invalid field.                                                 |
| `attest_failed`  | 401    | App Attest refused (see below).                                                                                             |
| `rate_limited`   | 429    | A rate window is full. Sends `Retry-After: 60`.                                                                             |
| `upstream`       | 502    | Yelp answered 4xx/5xx, timed out (8 s for the whole ladder), sent bad JSON or could not be reached; or the database failed. |
| `not_configured` | 503    | `YELP_API_KEY` is not set.                                                                                                  |

### `wsie_nearby`: search

```jsonc
{
  "installId": "wsie:<UUID>", // 8–80 chars of [A-Za-z0-9:_.-]
  "lat": 37.788,
  "lng": -122.4075, // degrees
  "terms": ["pho", "vietnamese noodle soup", "vietnamese"], // 1–4, most specific first
  "qualifier": "halal", // optional: halal | kosher | vegan | vegetarian | gluten-free
  "radiusM": 1600, // optional, 1–40000 metres
  "priceMax": 2, // optional, 1–4 ($ to $$$$)
  "openNow": true, // optional
  "sort": "best_match", // optional: best_match | distance | rating
  "limit": 10 // optional, 1–20, default 10
}
```

A term is 1–60 characters: letters, digits, spaces and `' & . , -`. The function tries each term in order (with the
qualifier in front) and stops at the first that returns at least `min(3, limit)` places. If none does, it returns the
rung with the most places. Every rung empty is a normal 200 with `places: []`.

```jsonc
{
  "source": "yelp",
  "matchedTerm": "vietnamese noodle soup", // the term as sent (trimmed, inner spaces collapsed), without the qualifier; null if no places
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

Register a key once per install (same flow as TidyNote):

```jsonc
{
  "op": "attest",
  "installId": "wsie:<UUID>",
  "keyId": "<base64 key id>",
  "attestation": "<base64 attestation object>",
  "timestamp": 1765375402
}
```

`clientDataHash` for `attestKey` is SHA-256 of the UTF-8 string `"<installId>|<timestamp>"`; the timestamp is Unix
seconds and must be within 300 s of server time. Success is `204` with no body. Limit: 5 an hour per install and per IP.
Only production App Attest keys are accepted, so the app entitlement must be the production environment.

On each search, send `x-wsie-key-id: <keyId>` and `x-wsie-assertion: <base64 assertion>`, where the assertion's
`clientDataHash` is SHA-256 of the exact request body bytes. The assertion counter must rise on every call, so the
client sends attested searches one at a time.

`WSIE_ATTEST_MODE` decides what happens:

- `off`: headers are ignored.
- `grace` (the default when unset): no headers is served and logged as `unattested`; headers that are present must
  verify.
- `enforce` (or any other value): no headers is `attest_failed`.

In every mode but `off`, one header without the other is `attest_failed`.

### `wsie_event`

```jsonc
{
  "installId": "wsie:<UUID>",
  "appVersion": "1.0.0 (12)", // digits and dots, optional " (build)"
  "events": [ // 1–50
    {
      "type": "dish_shown",
      "ts": "2026-12-10T14:01:05.250Z",
      "dishId": "pho-bo",
      "mode": "guided",
      "ms": 5250,
      "questions": 4
    }
  ]
}
```

Event fields: `type` (required, one of `session_started`, `question_answered`, `dish_shown`, `dish_accepted`,
`dish_rejected`, `dish_refined`, `guided_completed`, `guided_abandoned`, `places_shown`, `place_opened`,
`directions_opened`, `meal_saved`, `meal_confirmed`), `ts` (required, UTC ISO-8601 ending in `Z`, at most 30 days old
and 5 minutes ahead), `dishId` (`^[a-z0-9-]{1,64}$`), `mode` (`guided` | `instant`), `ms` (0–86 400 000), `questions`
(0–50), `rung` (0–3), `source` (`yelp` | `apple`). One bad event refuses the whole batch. Answer:
`{ "ok": true, "accepted": 3 }`.

For the metric views to work, the app sets `ms` on `dish_shown` to the time since that session's `session_started`, and
sets `source` on `places_shown`.

### Rate limits

| Function             | Window                       | Limit |
| -------------------- | ---------------------------- | ----- |
| `wsie_nearby`        | per install, minute          | 10    |
| `wsie_nearby`        | per install, UTC day         | 200   |
| `wsie_nearby`        | per IP, minute               | 30    |
| `wsie_nearby` attest | per install and per IP, hour | 5     |
| `wsie_event`         | per install, minute          | 10    |
| `wsie_event`         | per IP, minute               | 60    |

The IP key is an HMAC of the address under `WSIE_IP_HASH_KEY`; the address itself is never stored. If that secret is
unset, the IP limits are off and the log says so once per isolate.

## Owner setup (not done by any agent)

1. Apply `migrations_reference/20261210120000_wsie_init.sql` once in the SQL editor. It creates `wsie_rate`,
   `wsie_attest_keys`, `wsie_events`, the `wsie_consume_rate` and `wsie_prune_rate` functions, the five `wsie_metric_*`
   views and the `wsie-prune-rate` cron job. All of it is service-role only.
2. Set the secrets:

   ```sh
   npx supabase secrets set YELP_API_KEY=… --project-ref <project-ref>
   npx supabase secrets set WSIE_IP_HASH_KEY=<random 32+ bytes> --project-ref <project-ref>
   npx supabase secrets set WSIE_ATTEST_MODE=grace --project-ref <project-ref>
   ```

   Move `WSIE_ATTEST_MODE` to `enforce` once every build in use attests.
3. Deploy only these two functions, from the repo root:

   ```sh
   npx supabase functions deploy wsie_nearby --project-ref <project-ref>
   npx supabase functions deploy wsie_event --project-ref <project-ref>
   ```

4. Optional: the live smoke run in `functions/wsie_nearby/smoke/`.

## Tests

```sh
deno check supabase/functions/wsie_nearby/index.ts supabase/functions/wsie_event/index.ts
deno test --allow-net --allow-env supabase/functions/
```

Every dependency is injected: no test opens a socket or needs a database. The two App Attest tests that need a real
device attestation are skipped until `functions/_shared_wsie/fixtures/attestation.json` exists (see the README there).

### CI job

To add to `.github/workflows/ci.yml` (copied from TidyNote's job):

```yaml
edge-functions:
  name: Edge functions (Deno)
  runs-on: ubuntu-latest
  steps:
    - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
    - uses: denoland/setup-deno@22d081ff2d3a40755e97629de92e3bcbfa7cf2ed # v2.0.5
      with:
        deno-version: v2.x
    - name: Type-check
      run: deno check --frozen supabase/functions/wsie_nearby/index.ts supabase/functions/wsie_event/index.ts
    - name: Test
      run: deno test --frozen --allow-net --allow-env supabase/functions/
```
