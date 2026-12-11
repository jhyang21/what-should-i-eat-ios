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
# deadlock. A third session holds counter z, so call A (input y, z, x) waits
# partway through. Call B (input x, y) starts while A waits. Locking in sorted
# key order, A holds x and y and B waits on x, so both finish once z is
# freed. Locking in input order instead, A would hold y, B would hold x and
# wait on y, and A would then wait on x: Postgres would end one call with
# "deadlock detected". Both calls must answer 0, and the counters must read
# x 2, y 2, z 1.
#
# Every row it writes uses keys `wsie-check:*` in window 2000-01-01; they are
# deleted at the end (and the prune job would clear them anyway).
set -euo pipefail
: "${WSIE_DB_URL:?set WSIE_DB_URL to a connection string for the postgres role}"
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d)

run() { psql "$WSIE_DB_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
cleanup() {
  run -c "delete from public.wsie_rate where key like 'wsie-check:%';" >/dev/null || true
  rm -rf "$out"
}
trap cleanup EXIT

run -c "delete from public.wsie_rate where key like 'wsie-check:%';"

echo 'Part 1: one session'
run -f "$here/wsie_consume_rates_check.sql" 2>&1 | tee "$out/part1"
grep -q 'wsie_consume_rates check passed' "$out/part1" || { echo 'FAILED: part 1' >&2; exit 1; }

echo 'Part 2: two sessions, shared counters in opposite orders'
day="'2000-01-01'"
run -c "begin;
  select public.wsie_consume_rates(array['wsie-check:z'], array[$day], array[100], array[1]);
  select pg_sleep(4);
  rollback;" >"$out/c" 2>&1 &
c=$!
sleep 1
run -c "select public.wsie_consume_rates(
  array['wsie-check:y', 'wsie-check:z', 'wsie-check:x'], array[$day, $day, $day],
  array[100, 100, 100], array[1, 1, 1]);" >"$out/a" 2>&1 &
a=$!
sleep 1
run -c "select public.wsie_consume_rates(
  array['wsie-check:x', 'wsie-check:y'], array[$day, $day], array[100, 100], array[1, 1]);" >"$out/b" 2>&1 &
b=$!

failed=0
for name in c a b; do
  pid=${!name}
  if ! wait "$pid"; then
    echo "FAILED: session $name: $(cat "$out/$name")" >&2
    failed=1
  fi
done
[ "$failed" = 0 ] || exit 1
[ "$(cat "$out/a")" = 0 ] && [ "$(cat "$out/b")" = 0 ] || {
  echo "FAILED: calls answered A=$(cat "$out/a") B=$(cat "$out/b"), expected 0 and 0" >&2
  exit 1
}
counts=$(run -c "select string_agg(key || '=' || count, ' ' order by key)
  from public.wsie_rate where key like 'wsie-check:%';")
[ "$counts" = 'wsie-check:x=2 wsie-check:y=2 wsie-check:z=1' ] || {
  echo "FAILED: counters $counts, expected x=2 y=2 z=1" >&2
  exit 1
}
echo 'wsie_rate_check passed: both parts'
