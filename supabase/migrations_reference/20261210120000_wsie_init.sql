-- What Should I Eat? (WSIE) shares a Supabase project with other apps on the
-- team. Isolation is by naming: every object here carries a `wsie_` prefix and
-- lives in `public`, the same choice the other apps made (a separate schema
-- would need a project-wide PostgREST change). Nothing in this file reads,
-- writes or references any other app's object. The one
-- exception to the prefix is the two pg_cron jobs at the end: the extension
-- and its `cron.job` table belong to the project, and the jobs are named
-- `wsie-prune-rate` and `wsie-prune-events`.
--
-- Every table is written only by the wsie_nearby and wsie_event edge functions
-- through the service role. RLS is enabled with no policies, which denies
-- anon and authenticated outright; table privileges are revoked from both as
-- well. EXECUTE on every function is revoked from PUBLIC and from anon and
-- authenticated by name, because Supabase's default privileges grant it to
-- those roles directly. The views run with the caller's rights
-- (security_invoker) and are revoked from anon and authenticated, so the
-- publishable key that ships in the app reads nothing.
--
-- Privacy: no table holds a coordinate, a search term, free text, an IP
-- address, a raw install ID or anything from Yelp. Install IDs and IPs appear
-- only as HMAC-SHA256 hex, keyed with the WSIE_IP_HASH_KEY function secret.
--
-- This is a reference copy. Apply it once by hand in the SQL editor; another
-- app's repository owns the project's real migration history.

-- ---------------------------------------------------------------------------
-- Rate limits
-- ---------------------------------------------------------------------------

create table if not exists public.wsie_rate (
  key text not null,
  window_start text not null,
  count int not null default 0,
  primary key (key, window_start)
);

alter table public.wsie_rate enable row level security;

comment on table public.wsie_rate is
  'WSIE rate-limit counters. key is "<prefix>:<hmac of install ID or IP>", or a bare prefix for a bucket shared by everyone ("n:g" the global daily Yelp-call budget, "e:g" the global daily event cap); window_start is a UTC minute, hour or day stamp. Disposable; pruned after two days. Service-role only.';

-- Charges every counter one request spends, all or nothing. The four arrays
-- run in parallel, one entry per rule. Returns 0 when every counter had room
-- and was charged. Otherwise returns the 1-based position of the first rule,
-- in the order given, that would pass its limit, and charges nothing and
-- leaves no row behind: a refused request costs no limit anything.
--
-- How: a loop walks the charges sorted by key and window (`order by t.k,
-- t.w`) and upserts one counter per pass, so each call locks its rows one at
-- a time in sorted key order. The order comes from the loop, not from how
-- the executor happens to run one multi-row statement, and it holds for rows
-- the call creates as well as rows that exist (a `select ... for update`
-- could not lock a row that is not there yet). Two calls that share counters
-- therefore take them in the same order and do not deadlock. A call that
-- races another for the same counter waits on its row lock, then adds to the
-- committed count. If any counter then passes its limit, the inner block
-- raises and its savepoint undoes every upsert of this call, rows it created
-- included; the variables keep their values, so the position survives.
--
-- Input is checked first, and a bad call raises rather than charging: the
-- arrays must be non-empty and of one length, every cost at least 1, every
-- limit present and not negative (a null limit would never count as full,
-- so it would switch that limit off), and no (key, window) twice (each rule
-- names its own counter; a repeat would charge one counter twice).
create or replace function public.wsie_consume_rates(
  p_keys text[],
  p_windows text[],
  p_limits int[],
  p_costs int[]
)
returns int
language plpgsql
set search_path = ''
as $$
declare
  v_charge record;
  v_count int;
  v_full int;
begin
  if coalesce(cardinality(p_keys), 0) = 0
     or cardinality(p_windows) is distinct from cardinality(p_keys)
     or cardinality(p_limits) is distinct from cardinality(p_keys)
     or cardinality(p_costs) is distinct from cardinality(p_keys)
     or exists (select 1 from unnest(p_costs) as c(cost) where c.cost is null or c.cost < 1)
     or exists (select 1 from unnest(p_limits) as l(lim) where l.lim is null or l.lim < 0)
     or (select count(distinct (d.k, d.w)) from unnest(p_keys, p_windows) as d(k, w)) <> cardinality(p_keys) then
    raise exception 'wsie_consume_rates: bad charges (empty, lengths differ, cost under 1, limit missing or negative, or a key twice)';
  end if;

  begin
    for v_charge in
      select t.k, t.w, t.l, t.c, t.i
        from unnest(p_keys, p_windows, p_limits, p_costs) with ordinality as t(k, w, l, c, i)
       order by t.k, t.w
    loop
      insert into public.wsie_rate as r (key, window_start, count)
      values (v_charge.k, v_charge.w, v_charge.c)
      on conflict (key, window_start) do update
        set count = r.count + excluded.count
      returning r.count into v_count;

      if v_count > v_charge.l and (v_full is null or v_charge.i < v_full) then
        v_full := v_charge.i;
      end if;
    end loop;

    if v_full is not null then
      raise exception using errcode = 'WR001';
    end if;
  exception when sqlstate 'WR001' then
    return v_full;
  end;
  return 0;
end;
$$;

comment on function public.wsie_consume_rates(text[], text[], int[], int[]) is
  'Charges every WSIE rate-limit counter of one request, all or nothing. Returns 0 when all were charged, else the 1-based position of the first rule that would pass its limit; then nothing is charged and no row is written.';

-- Window stamps are `YYYY-MM-DD`, `YYYY-MM-DDTHH` or `YYYY-MM-DDTHH:MI`, all
-- UTC. They sort in time order as text, and a shorter stamp sorts before any
-- longer one with the same prefix, so one cutoff two days back clears minute,
-- hour and day windows alike. Runs with the caller's rights: cron runs it as
-- the job owner.
create or replace function public.wsie_prune_rate()
returns void
language sql
set search_path = ''
as $$
  delete from public.wsie_rate
   where window_start < to_char(now() at time zone 'utc' - interval '2 days', 'YYYY-MM-DD');
$$;

comment on function public.wsie_prune_rate() is
  'Deletes WSIE rate-limit windows older than two days. Scheduled by pg_cron every 15 minutes.';

-- ---------------------------------------------------------------------------
-- App Attest keys
-- ---------------------------------------------------------------------------

create table if not exists public.wsie_attest_keys (
  key_id text primary key,
  install_id text not null check (install_id ~ '^[0-9a-f]{64}$'),
  rp_id text not null,
  public_key text not null,
  counter bigint not null default 0,
  created_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now()
);

alter table public.wsie_attest_keys enable row level security;

create index if not exists wsie_attest_keys_install_id_idx
  on public.wsie_attest_keys (install_id);

comment on table public.wsie_attest_keys is
  'WSIE App Attest keys, one row per attested device key, inserted once and never overwritten. key_id is the base64 SHA-256 of the public key as Apple defines it, install_id the HMAC of the install ID, public_key the leaf key as a JWK, rp_id the App ID, counter the last assertion counter seen (only ever raised). Service-role only.';

-- ---------------------------------------------------------------------------
-- Product events
-- ---------------------------------------------------------------------------

create table if not exists public.wsie_events (
  id bigint generated always as identity primary key,
  install_id text not null check (install_id ~ '^[0-9a-f]{64}$'),
  app_version text not null check (char_length(app_version) <= 32),
  batch_id uuid,
  seq smallint not null check (seq between 0 and 49),
  type text not null check (type in (
    'session_started', 'question_answered', 'dish_shown', 'dish_accepted',
    'dish_rejected', 'dish_refined', 'guided_completed', 'guided_abandoned',
    'places_shown', 'place_opened', 'directions_opened', 'meal_saved',
    'meal_confirmed'
  )),
  ts timestamptz not null,
  received_at timestamptz not null default now(),
  dish_id text check (dish_id ~ '^[a-z0-9-]{1,48}$'),
  mode text check (mode in ('guided', 'instant')),
  ms int check (ms between 0 and 86400000),
  questions smallint check (questions between 0 and 50),
  rung smallint check (rung between 0 and 3),
  source text check (source in ('yelp', 'apple')),
  is_first boolean,
  check (mode is not null or type not in ('dish_shown', 'dish_accepted')),
  check (is_first is null or type = 'dish_shown')
);

alter table public.wsie_events enable row level security;

create index if not exists wsie_events_ts_idx on public.wsie_events (ts);
create index if not exists wsie_events_install_ts_idx on public.wsie_events (install_id, ts);
-- Idempotency: a retried batch carries the same batch_id, so its rows
-- conflict here and are skipped. Rows without a batch_id never conflict
-- (nulls are distinct).
create unique index if not exists wsie_events_batch_seq_idx on public.wsie_events (batch_id, seq);

comment on table public.wsie_events is
  'WSIE anonymous product events from the wsie_event edge function. No location, no free text: every column is an enum, a bounded number, a timestamp, a UUID, a catalogue dish slug or the HMAC of the install ID. ts is device time; received_at is server time. Kept 180 days by device time (wsie_prune_events). Service-role only.';

-- Retention: 180 days of device time. The metric views are weekly, and 26
-- weeks show a trend across two quarters; no stated metric looks further
-- back. The install HMAC still links one install's events, so rows are kept
-- no longer than the metrics need. Owner: the edge-function owner. What
-- changes it: a metric that needs a longer look-back (lengthen it here and
-- in the README together).
create or replace function public.wsie_prune_events()
returns void
language sql
set search_path = ''
as $$
  delete from public.wsie_events where ts < now() - interval '180 days';
$$;

comment on function public.wsie_prune_events() is
  'Deletes WSIE events whose device time is over 180 days old. Scheduled by pg_cron daily.';

-- ---------------------------------------------------------------------------
-- PRD metric views, one row per ISO week (Monday 00:00 UTC) of device time.
-- `ts at time zone 'utc'` pins the week to UTC whatever the session zone.
-- ---------------------------------------------------------------------------

-- North Star: successful decisions per active install. A decision is an
-- explicit "I'm having this" (dish_accepted) or a confirmed meal
-- (meal_confirmed) that no dish_accepted for the same install and dish
-- preceded within seven days, so accept-then-confirm counts once. An active
-- install sent any event that week.
create or replace view public.wsie_metric_weekly_decisions
with (security_invoker = true) as
with weekly as (
  select
    date_trunc('week', e.ts at time zone 'utc') as week,
    count(distinct e.install_id) as active_installs,
    count(*) filter (where e.type = 'dish_accepted') as accepted,
    count(*) filter (
      where e.type = 'meal_confirmed'
        and not exists (
          select 1
          from public.wsie_events a
          where a.install_id = e.install_id
            and a.type = 'dish_accepted'
            and a.dish_id is not distinct from e.dish_id
            and a.ts between e.ts - interval '7 days' and e.ts
        )
    ) as confirmed_without_accept
  from public.wsie_events e
  group by 1
)
select
  week,
  active_installs,
  accepted,
  confirmed_without_accept,
  accepted + confirmed_without_accept as decisions,
  round((accepted + confirmed_without_accept)::numeric / nullif(active_installs, 0), 3) as decisions_per_active_install
from weekly;

-- Time to the first dish of a session. The app sets `ms` on dish_shown to
-- the milliseconds since that session's session_started, and `first` on the
-- session's first dish_shown only, so rerolls do not count.
create or replace view public.wsie_metric_time_to_dish
with (security_invoker = true) as
select
  date_trunc('week', ts at time zone 'utc') as week,
  mode,
  count(*) as samples,
  percentile_cont(0.5) within group (order by ms) as median_ms
from public.wsie_events
where type = 'dish_shown' and is_first and ms is not null
group by 1, 2;

-- Guided completion: completed over completed plus abandoned.
create or replace view public.wsie_metric_guided_completion
with (security_invoker = true) as
select
  date_trunc('week', ts at time zone 'utc') as week,
  count(*) filter (where type = 'guided_completed') as completed,
  count(*) filter (where type = 'guided_abandoned') as abandoned,
  round(
    (count(*) filter (where type = 'guided_completed'))::numeric
      / nullif(count(*), 0),
    3
  ) as completion_rate
from public.wsie_events
where type in ('guided_completed', 'guided_abandoned')
group by 1;

-- Dish acceptance: dish_accepted over dish_shown, by mode. Both event types
-- must carry a mode (enforced by the function and the table check).
create or replace view public.wsie_metric_dish_acceptance
with (security_invoker = true) as
select
  date_trunc('week', ts at time zone 'utc') as week,
  mode,
  count(*) filter (where type = 'dish_shown') as shown,
  count(*) filter (where type = 'dish_accepted') as accepted,
  round(
    (count(*) filter (where type = 'dish_accepted'))::numeric
      / nullif(count(*) filter (where type = 'dish_shown'), 0),
    3
  ) as acceptance_rate
from public.wsie_events
where type in ('dish_shown', 'dish_accepted')
group by 1, 2;

-- Place engagement: the share of places_shown events that led, from the same
-- install within 30 minutes, to a place_opened or directions_opened. Each
-- open counts only for the latest places_shown before it (ties broken by
-- id), so one open never credits several lists. Split by the list's source.
create or replace view public.wsie_metric_place_engagement
with (security_invoker = true) as
select
  date_trunc('week', s.ts at time zone 'utc') as week,
  s.source,
  count(*) as places_shown,
  count(*) filter (where engaged.yes) as engaged,
  round((count(*) filter (where engaged.yes))::numeric / nullif(count(*), 0), 3) as engagement_rate
from public.wsie_events s
cross join lateral (
  select exists (
    select 1
    from public.wsie_events o
    where o.install_id = s.install_id
      and o.type in ('place_opened', 'directions_opened')
      and o.ts >= s.ts
      and o.ts <= s.ts + interval '30 minutes'
      and not exists (
        select 1
        from public.wsie_events later
        where later.install_id = s.install_id
          and later.type = 'places_shown'
          and later.ts <= o.ts
          and (later.ts > s.ts or (later.ts = s.ts and later.id > s.id))
      )
  ) as yes
) engaged
where s.type = 'places_shown'
group by 1, 2;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on table public.wsie_rate from anon, authenticated;
revoke all on table public.wsie_attest_keys from anon, authenticated;
revoke all on table public.wsie_events from anon, authenticated;

revoke all on public.wsie_metric_weekly_decisions from anon, authenticated;
revoke all on public.wsie_metric_time_to_dish from anon, authenticated;
revoke all on public.wsie_metric_guided_completion from anon, authenticated;
revoke all on public.wsie_metric_dish_acceptance from anon, authenticated;
revoke all on public.wsie_metric_place_engagement from anon, authenticated;

revoke all on function public.wsie_consume_rates(text[], text[], int[], int[]) from public, anon, authenticated;
revoke all on function public.wsie_prune_rate() from public, anon, authenticated;
revoke all on function public.wsie_prune_events() from public, anon, authenticated;
grant execute on function public.wsie_consume_rates(text[], text[], int[], int[]) to service_role;

-- Check after applying; anon and authenticated must not appear in any ACL:
--   select proname, proacl from pg_proc where proname like 'wsie_%';

-- ---------------------------------------------------------------------------
-- Prune jobs: the only objects outside the wsie_ prefix (see the top).
-- pg_cron is already enabled for another app's prune job, so the extension
-- statement is a no-op there. Unscheduling by a lookup in cron.job keeps a
-- re-run idempotent without hiding real errors.
-- ---------------------------------------------------------------------------

create extension if not exists pg_cron;

select cron.unschedule(jobid) from cron.job where jobname = 'wsie-prune-rate';

select cron.schedule(
  'wsie-prune-rate',
  '*/15 * * * *',
  $$select public.wsie_prune_rate()$$
);

select cron.unschedule(jobid) from cron.job where jobname = 'wsie-prune-events';

select cron.schedule(
  'wsie-prune-events',
  '17 3 * * *',
  $$select public.wsie_prune_events()$$
);
