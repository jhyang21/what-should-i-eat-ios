#!/usr/bin/env bash
# Owner setup step 1 check of public.wsie_consume_rates (supabase/README.md).
# Run once after the reference SQL is applied, never by an agent:
#
#   WSIE_DB_URL='<connection string for the postgres role>' supabase/checks/wsie_rate_check.sh
#
# Part 1 runs wsie_consume_rates_check.sql: a refusal charges nothing and
# writes no row, a missing limit and a repeated key are refused.
#
# Part 2 checks that two calls sharing counters in opposite orders do not
# deadlock. Session C holds counter z in an open transaction. Call A (input
# y, z, x) starts once C holds z, and call B (input x, y) once A is waiting
# on C; the script checks each of those states in pg_stat_activity before
# going on, so the run cannot pass without the waits happening. Locking in
# sorted key order, A holds x and y and B waits on x, so both finish once C
# rolls back. Locking in input order instead, A would hold y, B would hold x
# and wait on y, and A would then wait on x: Postgres would end one call
# with "deadlock detected". Both calls must answer 0, and the counters must
# read x 2, y 2, z 1.
#
# Part 2 writes in window 9999-12-31, which the prune job never reaches, so a
# prune run during the check cannot change the counts. Every row the script
# writes has a `wsie-check:` key and is deleted at the end.
set -euo pipefail
: "${WSIE_DB_URL:?set WSIE_DB_URL to a connection string for the postgres role}"
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d)

psql_raw() { psql "$WSIE_DB_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
# Windows psql ends lines with CR LF; every read strips the CR.
run() { psql_raw "$@" | tr -d '\r'; }
answer() { tr -d '\r' <"$out/$1"; }
cleanup() {
  kill $(jobs -p) 2>/dev/null || true
  wait 2>/dev/null || true
  run -c "delete from public.wsie_rate where key like 'wsie-check:%';" >/dev/null || true
  rm -rf "$out"
}
trap cleanup EXIT

# Polls `sql` 40 times, 0.25 s apart, until it answers 1; fails with `what`
# otherwise. Background sessions use psql_raw, so `wait` sees psql's own exit
# status, not that of a pipe.
await_state() {
  local sql=$1 what=$2
  for _ in $(seq 1 40); do
    [ "$(run -c "$sql")" = 1 ] && return 0
    sleep 0.25
  done
  echo "FAILED: part 2 never reached: $what" >&2
  exit 1
}

run -c "delete from public.wsie_rate where key like 'wsie-check:%';"

echo 'Part 1: one session'
if ! run -f "$here/wsie_consume_rates_check.sql" 2>&1 | tee "$out/part1"; then
  echo 'FAILED: part 1' >&2
  exit 1
fi
grep -q 'wsie_consume_rates check passed' "$out/part1" || { echo 'FAILED: part 1' >&2; exit 1; }

echo 'Part 2: two sessions, shared counters in opposite orders'
day="'9999-12-31'"
psql_raw -c "begin;
  select public.wsie_consume_rates(array['wsie-check:z'], array[$day], array[100], array[1]);
  select pg_sleep(15);
  rollback;" >"$out/c" 2>&1 &
c=$!
await_state "select count(*) from pg_stat_activity
  where pid <> pg_backend_pid() and wait_event = 'PgSleep' and query like '%wsie-check:z%';" \
  'session C holding z'
psql_raw -c "select public.wsie_consume_rates(
  array['wsie-check:y', 'wsie-check:z', 'wsie-check:x'], array[$day, $day, $day],
  array[100, 100, 100], array[1, 1, 1]);" >"$out/a" 2>&1 &
a=$!
await_state "select count(*) from pg_stat_activity
  where pid <> pg_backend_pid() and wait_event_type = 'Lock'
    and query like '%wsie-check:y%wsie-check:z%wsie-check:x%';" \
  'call A waiting on session C'
psql_raw -c "select public.wsie_consume_rates(
  array['wsie-check:x', 'wsie-check:y'], array[$day, $day], array[100, 100], array[1, 1]);" >"$out/b" 2>&1 &
b=$!

failed=0
for name in c a b; do
  pid=${!name}
  if ! wait "$pid"; then
    echo "FAILED: session $name: $(answer "$name")" >&2
    failed=1
  fi
done
[ "$failed" = 0 ] || exit 1
[ "$(answer a)" = 0 ] && [ "$(answer b)" = 0 ] || {
  echo "FAILED: calls answered A=$(answer a) B=$(answer b), expected 0 and 0" >&2
  exit 1
}
counts=$(run -c "select string_agg(key || '=' || count, ' ' order by key)
  from public.wsie_rate where key like 'wsie-check:%';")
[ "$counts" = 'wsie-check:x=2 wsie-check:y=2 wsie-check:z=1' ] || {
  echo "FAILED: counters $counts, expected x=2 y=2 z=1" >&2
  exit 1
}
echo 'wsie_rate_check passed: both parts'
