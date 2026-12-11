# wsie_nearby smoke run

A hand-run check of the deployed function against real Yelp results. It is not part of CI and the tests never import it.

It sends about 30 dish ladders (`smoke.ts`, `LADDERS`) and prints one line per dish: the rung that matched (`rung 0` is
the dish's own name, `none` means every rung came back empty), the place count and the time taken. It prints no names,
addresses or ratings.

## Before you run it

- The function is deployed and `YELP_API_KEY` and `WSIE_IP_HASH_KEY` are set.
- `WSIE_ATTEST_MODE` is `grace` or `off`. The script sends no App Attest assertion, so `enforce` refuses every call with
  `attest_failed`.
- The function makes one Yelp call per term and stops at the first term that finds places, so a run costs at most the
  number of terms across the ladders it sends; the script prints that figure before it starts (86 for the full set
  today). That is more than half of the default global budget of 150 Yelp calls a UTC day (`WSIE_YELP_DAILY_CAP`), which
  real users share. Use `--id` to run a few, or run the full set on a day with no users. Once the budget is spent, every
  call answers `upstream`.

## Run

```sh
SMOKE_LIVE=1 \
WSIE_FUNCTIONS_URL=https://<project-ref>.supabase.co/functions/v1 \
WSIE_ANON_KEY=<publishable anon key> \
deno run --allow-net --allow-env supabase/functions/wsie_nearby/smoke/smoke.ts
```

Options: `--lat <n> --lng <n>` (default: Union Square, San Francisco, a public landmark; do not use your own position),
`--id <dish>` (repeatable).

The calls are 2.1 s apart to stay under the per-IP limit of 30 a minute (the day limit is 300), and each uses a fresh
install ID. The script exits 1 if any call fails.

## Reading the result

Most dishes should match on rung 0 or 1 in a dense city. A dish that keeps landing on its last rung, or on `none`, needs
a better ladder in the catalogue, not a change to the function.
