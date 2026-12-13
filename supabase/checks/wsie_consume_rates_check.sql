-- One-session check of public.wsie_consume_rates, for owner setup step 1
-- (supabase/README.md). Run it after the reference SQL, in the SQL editor or
-- through wsie_rate_check.sh. It keeps nothing: its last step raises, which
-- undoes the block, and the output is the notice
-- `wsie_consume_rates check passed`. Any other message is a failure.
do $$
declare
  r int;
  n int;
  k text[] := array['wsie-check:a', 'wsie-check:b'];
  w text[] := array['2000-01-01', '2000-01-01'];
begin
  begin
    -- b is full: nothing is charged and no row is written.
    r := public.wsie_consume_rates(k, w, array[5, 1], array[1, 2]);
    select count(*) into n from public.wsie_rate where key like 'wsie-check:%';
    if r <> 2 or n <> 0 then raise exception 'refusal charged: result %, rows %', r, n; end if;
    -- Both have room: both are charged.
    r := public.wsie_consume_rates(k, w, array[5, 5], array[1, 2]);
    select count(*) into n from public.wsie_rate where key like 'wsie-check:%';
    if r <> 0 or n <> 2 then raise exception 'charge failed: result %, rows %', r, n; end if;
    -- b would pass its limit: a keeps its count of 1.
    r := public.wsie_consume_rates(k, w, array[5, 2], array[1, 1]);
    select count into n from public.wsie_rate where key = 'wsie-check:a' and window_start = '2000-01-01';
    if r <> 2 or n <> 1 then raise exception 'partial charge: result %, a at %', r, n; end if;
    -- A missing limit is refused, not read as no limit.
    begin
      r := public.wsie_consume_rates(k, w, array[5, null], array[1, 1]);
      raise exception 'null limit accepted';
    exception when raise_exception then
      if sqlerrm not like 'wsie_consume_rates: bad charges%' then raise; end if;
    end;
    -- One counter named twice is refused.
    begin
      r := public.wsie_consume_rates(array['wsie-check:a', 'wsie-check:a'], w, array[5, 5], array[1, 1]);
      raise exception 'repeated key accepted';
    exception when raise_exception then
      if sqlerrm not like 'wsie_consume_rates: bad charges%' then raise; end if;
    end;
    raise exception using errcode = 'WR002';
  exception when sqlstate 'WR002' then
    raise notice 'wsie_consume_rates check passed';
  end;
end $$;
