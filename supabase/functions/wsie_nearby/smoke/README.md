# wsie_nearby smoke run

A hand-run check of the deployed function against real Yelp results. It is not part of CI and no test imports
`smoke.ts`; only its gateway rule (`gateway.ts`) is tested.

First it checks the gateway. It posts an empty body to `wsie_nearby` and to `wsie_event` with the key on the `apikey`
header only, as the app sends it. Each function refuses that with its own 400 `bad_request`, and only that answer
passes. A 401 means the gateway refused the key: the script stops with an error naming the fallback
(`verify_jwt = false` plus a key check in code; see "Contract" in `supabase/README.md`). Any other answer (a 404 for a
wrong URL or a function not deployed, a 5xx) proves nothing, and the script stops on it too. `gateway.ts` holds the rule
and `gateway_test.ts` tests it. These two calls spend no Yelp call and store nothing.

Then it sends about 30 dish ladders (`smoke.ts`, `LADDERS`) and prints one line per dish: the rung that matched
(`rung 0` is the dish's own name, `none` means every rung came back empty), the place count and the time taken. It
prints no names, addresses or ratings.

## Before you run it

- The function is deployed and `YELP_API_KEY` and `WSIE_IP_HASH_KEY` are set.
- `WSIE_ATTEST_MODE` is `grace` or `off`. The script sends no App Attest assertion, so `enforce` refuses every call with
  `attest_failed`.
- The function makes one Yelp call per term and stops at the first term that finds places, so a run costs at most the
  number of terms across the ladders it sends; the script prints that figure before it starts (86 for the full set
  today). One address may spend only a fifth of the day's Yelp cap (`WSIE_YELP_DAILY_CAP`; 30 of the default 150, see
  "Yelp shares" in `supabase/README.md`), so past that every call answers `rate_limited` until the UTC day ends. Use
  `--id` to run a few. To run the full set, set the cap to at least five times the printed figure for that day (430 for
  86) and set it back afterwards; the full set still spends that many calls of the Yelp plan.

## Run

```sh
SMOKE_LIVE=1 \
WSIE_FUNCTIONS_URL=https://<project-ref>.supabase.co/functions/v1 \
WSIE_ANON_KEY=<anon or publishable key> \
deno run --allow-net --allow-env supabase/functions/wsie_nearby/smoke/smoke.ts
```

Options: `--lat <n> --lng <n>` (default: Union Square, San Francisco, a public landmark; do not use your own position),
`--id <dish>` (repeatable).

The calls are 2.1 s apart to stay under the per-IP limit of 30 requests a minute, and each uses a fresh install ID, so
only the per-IP share of Yelp calls limits a run. The script exits 1 if any call fails.

## Reading the result

Most dishes should match on rung 0 or 1 in a dense city. A dish that keeps landing on its last rung, or on `none`, needs
a better ladder in the catalogue, not a change to the function.
