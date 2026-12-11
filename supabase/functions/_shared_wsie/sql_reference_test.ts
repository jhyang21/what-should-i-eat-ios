// Checks on the reference SQL that no handler test can see: the prune jobs
// that bound how long rate counters and events are kept.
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
