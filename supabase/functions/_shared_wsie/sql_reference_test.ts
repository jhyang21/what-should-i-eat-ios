// Checks on the reference SQL that no handler test can see: the prune jobs
// that bound how long rate counters and events are kept, and the shape of the
// all-or-nothing rate function.
//
// Run: deno test --frozen --allow-env --allow-read=supabase/migrations_reference supabase/functions/
// (from the repo root). Without that read permission these tests fail rather
// than skip: a retention rule nobody checks is a retention rule that goes.

import { assertMatch } from 'https://deno.land/std@0.224.0/assert/mod.ts';

const SQL_URL = new URL('../../migrations_reference/20261210120000_wsie_init.sql', import.meta.url);

/** The SQL with comments dropped and every run of whitespace made one space,
 * so the checks below do not depend on line breaks. */
async function sql(): Promise<string> {
  const text = await Deno.readTextFile(SQL_URL);
  return text.replace(/--[^\n]*/g, ' ').replace(/\s+/g, ' ');
}

Deno.test('events are deleted once their device time is 180 days old', async () => {
  const body = await sql();
  assertMatch(
    body,
    /create or replace function public\.wsie_prune_events\(\) .*?as \$\$ delete from public\.wsie_events where ts < now\(\) - interval '180 days'; \$\$;/,
  );
  assertMatch(body, /revoke all on function public\.wsie_prune_events\(\) from public, anon, authenticated;/);
});

Deno.test('both prune functions are scheduled, each under its own wsie- job name', async () => {
  const body = await sql();
  assertMatch(
    body,
    /select cron\.schedule\( 'wsie-prune-events', '17 3 \* \* \*', \$\$select public\.wsie_prune_events\(\)\$\$ \);/,
  );
  assertMatch(
    body,
    /select cron\.schedule\( 'wsie-prune-rate', '\*\/15 \* \* \* \*', \$\$select public\.wsie_prune_rate\(\)\$\$ \);/,
  );
});

// wsie_consume_rates cannot run here (no database), so these checks pin the
// parts its all-or-nothing contract rests on; the in-memory double in
// testing.ts carries the same contract for the handler tests, and setup
// step 1 in supabase/README.md runs the function itself once applied.

Deno.test('the rate function charges every counter in one upsert, taken in key order', async () => {
  assertMatch(
    await sql(),
    /create or replace function public\.wsie_consume_rates\( p_keys text\[\], p_windows text\[\], p_limits int\[\], p_costs int\[\] \) returns int language plpgsql set search_path = '' as \$\$/,
  );
  assertMatch(
    await sql(),
    /insert into public\.wsie_rate as r \(key, window_start, count\) select t\.k, t\.w, t\.c from unnest\(p_keys, p_windows, p_costs\) as t\(k, w, c\) order by t\.k, t\.w on conflict \(key, window_start\) do update set count = r\.count \+ excluded\.count;/,
  );
});

Deno.test('a counter past its limit undoes the whole call and reports the first such rule', async () => {
  const body = await sql();
  // The check runs inside the block that the savepoint covers, after the upsert.
  assertMatch(
    body,
    /begin insert into public\.wsie_rate .*? select min\(t\.i\) into v_full from unnest\(p_keys, p_windows, p_limits\) with ordinality as t\(k, w, l, i\) join public\.wsie_rate r on r\.key = t\.k and r\.window_start = t\.w where r\.count > t\.l; if v_full is not null then raise exception using errcode = 'WR001'; end if; exception when sqlstate 'WR001' then return v_full; end; return 0; end; \$\$;/,
  );
});

Deno.test('the rate function refuses bad charges: lengths, costs, missing limits, a key twice', async () => {
  assertMatch(
    await sql(),
    /if coalesce\(cardinality\(p_keys\), 0\) = 0 or cardinality\(p_windows\) is distinct from cardinality\(p_keys\) or cardinality\(p_limits\) is distinct from cardinality\(p_keys\) or cardinality\(p_costs\) is distinct from cardinality\(p_keys\) or exists \(select 1 from unnest\(p_costs\) as c\(cost\) where c\.cost is null or c\.cost < 1\) or exists \(select 1 from unnest\(p_limits\) as l\(lim\) where l\.lim is null or l\.lim < 0\) or \(select count\(distinct \(d\.k, d\.w\)\) from unnest\(p_keys, p_windows\) as d\(k, w\)\) <> cardinality\(p_keys\) then raise exception/,
  );
});

Deno.test('only the service role may call the rate function', async () => {
  const body = await sql();
  assertMatch(
    body,
    /revoke all on function public\.wsie_consume_rates\(text\[\], text\[\], int\[\], int\[\]\) from public, anon, authenticated;/,
  );
  assertMatch(
    body,
    /grant execute on function public\.wsie_consume_rates\(text\[\], text\[\], int\[\], int\[\]\) to service_role;/,
  );
});
