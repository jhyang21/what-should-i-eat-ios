-- What Should I Eat? (WSIE) shares the relora-prod Supabase project with
-- Relora and TidyNote. Isolation is by naming: everything here carries a
-- `wsie_` prefix and lives in `public`, the same choice TidyNote made (a
-- separate schema would need a project-wide PostgREST change). Nothing in this
-- file reads, writes or references any Relora or TidyNote object.
--
-- Every table is written only by the wsie_nearby and wsie_event edge functions
-- through the service role. RLS is enabled with no policies, which denies
-- anon and authenticated outright; privileges are revoked from both as well,
-- and EXECUTE on every function is revoked from PUBLIC. The views run with the
-- caller's rights (security_invoker) and are revoked from anon and
-- authenticated, so the publishable key that ships in the app reads nothing.
--
-- Privacy: no table holds a coordinate, a search term, free text, an IP
-- address or anything from Yelp. Rate counters are keyed by install ID or by
-- an HMAC of the IP (keyed with the WSIE_IP_HASH_KEY function secret).
--
-- This is a reference copy. Apply it once by hand in the SQL editor; Relora's
-- repository owns the project's real migration history.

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
  'WSIE rate-limit counters. key is "<prefix>:<installId>" or "<prefix>:<hmac-sha256 of IP>"; window_start is a UTC minute, hour or day stamp. Disposable; pruned after two days. Service-role only.';

-- One unit against a window, atomically. The ceiling sits in the
-- ON CONFLICT ... WHERE clause, so the check and the increment are one
-- statement and one row lock (copied from tidynote_consume_rate).
create or replace function public.wsie_consume_rate(
  p_key text,
  p_window text,
  p_limit int
)
returns boolean
language sql
set search_path = ''
as $$
  with consumed as (
    insert into public.wsie_rate as r (key, window_start, count)
    select p_key, p_window, 1
    where p_limit > 0
    on conflict (key, window_start) do update
      set count = r.count + 1
      where r.count < p_limit
    returning 1
  )
  select exists (select 1 from consumed);
$$;

comment on function public.wsie_consume_rate(text, text, int) is
  'Atomically consumes one request against a WSIE rate-limit window. Returns false once the window is full.';

-- Window stamps are `YYYY-MM-DD`, `YYYY-MM-DDTHH` or `YYYY-MM-DDTHH:MI`, all
-- UTC. They sort in time order as text, and a shorter stamp sorts before any
-- longer one with the same prefix, so one cutoff two days back clears minute,
-- hour and day windows alike.
create or replace function public.wsie_prune_rate()
returns void
language sql
security definer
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
  install_id text not null,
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
  'WSIE App Attest keys, one row per attested device key. key_id is the base64 SHA-256 of the public key as Apple defines it, public_key the leaf key as a JWK, rp_id the App ID, counter the last assertion counter seen. Service-role only.';

-- ---------------------------------------------------------------------------
-- Product events
-- ---------------------------------------------------------------------------

create table if not exists public.wsie_events (
  id bigint generated always as identity primary key,
  install_id text not null check (install_id ~ '^[A-Za-z0-9:_.-]{8,80}$'),
  app_version text not null check (char_length(app_version) <= 32),
  type text not null check (type in (
    'session_started', 'question_answered', 'dish_shown', 'dish_accepted',
    'dish_rejected', 'dish_refined', 'guided_completed', 'guided_abandoned',
    'places_shown', 'place_opened', 'directions_opened', 'meal_saved',
    'meal_confirmed'
  )),
  ts timestamptz not null,
  received_at timestamptz not null default now(),
  dish_id text check (dish_id ~ '^[a-z0-9-]{1,64}$'),
  mode text check (mode in ('guided', 'instant')),
  ms int check (ms between 0 and 86400000),
  questions smallint check (questions between 0 and 50),
  rung smallint check (rung between 0 and 3),
  source text check (source in ('yelp', 'apple'))
);

alter table public.wsie_events enable row level security;

create index if not exists wsie_events_ts_idx on public.wsie_events (ts);
create index if not exists wsie_events_install_ts_idx on public.wsie_events (install_id, ts);

comment on table public.wsie_events is
  'WSIE anonymous product events from the wsie_event edge function. No location, no free text: every column is an enum, a bounded number, a timestamp or a catalogue dish slug. ts is device time; received_at is server time. Service-role only.';

-- ---------------------------------------------------------------------------
-- PRD metric views, one row per ISO week (Monday, UTC) of device time.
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
    date_trunc('week', e.ts) as week,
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

-- Time to a dish: the app sets `ms` on dish_shown to the milliseconds since
-- that session's session_started.
create or replace view public.wsie_metric_time_to_dish
with (security_invoker = true) as
select
  date_trunc('week', ts) as week,
  mode,
  count(*) as samples,
  percentile_cont(0.5) within group (order by ms) as median_ms
from public.wsie_events
where type = 'dish_shown' and ms is not null
group by 1, 2;

-- Guided completion: completed over completed plus abandoned.
create or replace view public.wsie_metric_guided_completion
with (security_invoker = true) as
select
  date_trunc('week', ts) as week,
  count(*) filter (where type = 'guided_completed') as completed,
  count(*) filter (where type = 'guided_abandoned') as abandoned,
  round(
    (count(*) filter (where type = 'guided_completed'))::numeric
      / nullif(count(*) filter (where type in ('guided_completed', 'guided_abandoned')), 0),
    3
  ) as completion_rate
from public.wsie_events
where type in ('guided_completed', 'guided_abandoned')
group by 1;

-- Dish acceptance: dish_accepted over dish_shown, by mode.
create or replace view public.wsie_metric_dish_acceptance
with (security_invoker = true) as
select
  date_trunc('week', ts) as week,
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

-- Place engagement: the share of places_shown events followed, from the same
-- install within 30 minutes, by a place_opened or directions_opened. Split by
-- the source of the list (yelp or apple).
create or replace view public.wsie_metric_place_engagement
with (security_invoker = true) as
select
  date_trunc('week', s.ts) as week,
  s.source,
  count(*) as places_shown,
  count(*) filter (
    where exists (
      select 1
      from public.wsie_events o
      where o.install_id = s.install_id
        and o.type in ('place_opened', 'directions_opened')
        and o.ts between s.ts and s.ts + interval '30 minutes'
    )
  ) as engaged,
  round(
    (count(*) filter (
      where exists (
        select 1
        from public.wsie_events o
        where o.install_id = s.install_id
          and o.type in ('place_opened', 'directions_opened')
          and o.ts between s.ts and s.ts + interval '30 minutes'
      )
    ))::numeric / nullif(count(*), 0),
    3
  ) as engagement_rate
from public.wsie_events s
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

revoke all on function public.wsie_consume_rate(text, text, int) from public;
revoke all on function public.wsie_prune_rate() from public;
grant execute on function public.wsie_consume_rate(text, text, int) to service_role;

-- ---------------------------------------------------------------------------
-- Prune job. pg_cron is already enabled for TidyNote's prune job; the
-- statement is a no-op then. Re-scheduling under this name is idempotent.
-- ---------------------------------------------------------------------------

create extension if not exists pg_cron;

do $$
begin
  perform cron.unschedule('wsie-prune-rate');
exception
  when others then null; -- job did not exist yet
end;
$$;

select cron.schedule(
  'wsie-prune-rate',
  '*/15 * * * *',
  $$select public.wsie_prune_rate()$$
);
