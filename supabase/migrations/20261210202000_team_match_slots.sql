-- Additive migration: per-team published match slot + hourly request availability.
--
-- This migration only creates one new table, one new trigger, and two new
-- functions. It also redefines the existing get_team_booking_calendar RPC to
-- return the same 15 fixed one-hour starts used by the new picker. It does not
-- drop, reset, or rewrite any existing table or record.
-- It reuses the existing teams, team_availability_windows, match_requests,
-- matches, team_cooldowns, and profiles tables for validation.
--
-- Times are stored as local Asia/Kolkata wall-clock times. Timestamps used by
-- match_requests/matches remain timestamptz and are converted with
-- "at time zone 'Asia/Kolkata'" so no unintended timezone shift occurs.

create table if not exists public.team_match_slots (
  team_id uuid primary key references public.teams(id) on delete cascade,
  owner_id uuid not null references auth.users(id) on delete cascade,
  match_date date not null,
  start_time time not null,
  end_time time not null,
  duration_minutes smallint not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'team_match_slots_duration_check'
      and conrelid = 'public.team_match_slots'::regclass
  ) then
    alter table public.team_match_slots
      add constraint team_match_slots_duration_check
      check (duration_minutes in (60, 120, 180));
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'team_match_slots_start_check'
      and conrelid = 'public.team_match_slots'::regclass
  ) then
    alter table public.team_match_slots
      add constraint team_match_slots_start_check
      check (
        start_time >= time '04:00'
        and start_time < time '19:00'
        and extract(minute from start_time)::integer = 0
        and extract(second from start_time) = 0
      );
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'team_match_slots_end_check'
      and conrelid = 'public.team_match_slots'::regclass
  ) then
    alter table public.team_match_slots
      add constraint team_match_slots_end_check
      check (
        end_time > start_time
        and end_time <= time '19:00'
        and extract(minute from end_time)::integer = 0
        and extract(second from end_time) = 0
      );
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'team_match_slots_date_check'
      and conrelid = 'public.team_match_slots'::regclass
  ) then
    alter table public.team_match_slots
      add constraint team_match_slots_date_check
      check (match_date >= date '2000-01-01');
  end if;
end;
$$;

create index if not exists team_match_slots_match_date_idx
  on public.team_match_slots(match_date, start_time);

create index if not exists team_match_slots_owner_idx
  on public.team_match_slots(owner_id);

alter table public.team_match_slots enable row level security;

revoke all on public.team_match_slots from public, anon;
revoke insert, update, delete on public.team_match_slots from authenticated;
grant select on public.team_match_slots to authenticated;

drop policy if exists team_match_slots_read_visible on public.team_match_slots;
create policy team_match_slots_read_visible
  on public.team_match_slots
  for select
  to authenticated
  using (
    exists (
      select 1
      from public.teams as team
      where team.id = team_match_slots.team_id
        and team.archived_at is null
        and (
          team.owner_id = (select auth.uid())
          or team.available is true
        )
    )
  );

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = 'team_match_slots'
    ) then
      execute 'alter publication supabase_realtime add table public.team_match_slots';
    end if;
  end if;
end;
$$;

-- Keep owner_id, end_time, and updated_at authoritative even if a future
-- migration grants a direct write path. The normal write path is the RPC below.
create or replace function public.sync_team_match_slot_fields()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  team_owner uuid;
begin
  select owner_id
  into team_owner
  from public.teams
  where id = new.team_id
    and archived_at is null;

  if team_owner is null then
    raise exception using errcode = '42501', message = 'TEAM_MATCH_SLOT_TEAM_NOT_FOUND';
  end if;

  new.owner_id := team_owner;
  new.end_time := (new.start_time + make_interval(mins => new.duration_minutes))::time;

  if new.end_time > time '19:00' then
    raise exception using errcode = '22023', message = 'MATCH_MUST_FIT_04_00_TO_19_00_ASIA_KOLKATA';
  end if;

  if tg_op = 'UPDATE' then
    new.updated_at := now();
  end if;

  return new;
end;
$$;

revoke all on function public.sync_team_match_slot_fields() from public, anon, authenticated;

drop trigger if exists team_match_slots_sync_fields on public.team_match_slots;
create trigger team_match_slots_sync_fields
  before insert or update on public.team_match_slots
  for each row execute function public.sync_team_match_slot_fields();

-- Save one published match slot for a team. The slot is also merged into the
-- existing team_availability_windows table so the current match-request
-- validation trigger continues to authorize requests without being replaced.
create or replace function public.save_team_match_slot(
  p_team_id uuid,
  p_match_date date,
  p_start_time time,
  p_duration_minutes integer
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  team_row public.teams%rowtype;
  end_time_value time;
  start_at timestamptz;
  end_at timestamptz;
  merged_start time;
  merged_end time;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  if p_team_id is null
     or p_match_date is null
     or p_start_time is null
     or p_duration_minutes is null then
    raise exception using errcode = '22023', message = 'INVALID_MATCH_SLOT';
  end if;

  if p_duration_minutes not in (60, 120, 180) then
    raise exception using errcode = '22023', message = 'INVALID_MATCH_DURATION';
  end if;

  if p_start_time < time '04:00'
     or p_start_time >= time '19:00'
     or extract(minute from p_start_time)::integer <> 0
     or extract(second from p_start_time) <> 0 then
    raise exception using errcode = '22023', message = 'INVALID_MATCH_SLOT';
  end if;

  end_time_value := (p_start_time + make_interval(mins => p_duration_minutes))::time;
  if end_time_value > time '19:00' then
    raise exception using errcode = '22023', message = 'MATCH_MUST_FIT_04_00_TO_19_00_ASIA_KOLKATA';
  end if;

  if p_match_date < (now() at time zone 'Asia/Kolkata')::date then
    raise exception using errcode = '22023', message = 'MATCH_DATE_IN_PAST';
  end if;

  select *
  into team_row
  from public.teams
  where id = p_team_id
    and owner_id = auth.uid()
    and archived_at is null
  for update;

  if not found then
    raise exception using errcode = '42501', message = 'TEAM_MATCH_SLOT_ACCESS_DENIED';
  end if;

  start_at := (p_match_date + p_start_time) at time zone 'Asia/Kolkata';
  end_at := start_at + make_interval(mins => p_duration_minutes);

  if start_at <= now() then
    raise exception using errcode = '22023', message = 'MATCH_SLOT_IN_PAST';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_team_id::text, 0));

  if exists (
    select 1
    from public.matches as match
    where match.status = 'scheduled'
      and (match.home_team_id = p_team_id or match.away_team_id = p_team_id)
      and tstzrange(
        match.scheduled_at,
        match.scheduled_at + make_interval(mins => match.duration_minutes),
        '[)'
      ) && tstzrange(start_at, end_at, '[)')
  ) then
    raise exception using errcode = '23P01', message = 'TEAM_MATCH_SLOT_OVERLAP';
  end if;

  if exists (
    select 1
    from public.match_requests as request
    where request.status = 'pending'
      and (request.source_team_id = p_team_id or request.target_team_id = p_team_id)
      and request.proposed_at is not null
      and tstzrange(
        request.proposed_at,
        request.proposed_at + make_interval(mins => request.duration_minutes),
        '[)'
      ) && tstzrange(start_at, end_at, '[)')
  ) then
    raise exception using errcode = '23P01', message = 'TEAM_MATCH_SLOT_OVERLAP';
  end if;

  -- Merge the published slot with any existing, overlapping or adjacent
  -- availability windows for the same date. This preserves all previously
  -- available time while guaranteeing the published slot is bookable by the
  -- existing assert_match_slot validation.
  select
    min(least(avail_window.start_time, p_start_time)),
    max(greatest(avail_window.end_time, end_time_value))
  into merged_start, merged_end
  from public.team_availability_windows as avail_window
  where avail_window.team_id = p_team_id
    and avail_window.match_date = p_match_date
    and avail_window.start_time <= end_time_value
    and avail_window.end_time >= p_start_time;

  merged_start := coalesce(merged_start, p_start_time);
  merged_end := coalesce(merged_end, end_time_value);

  delete from public.team_availability_windows as avail_window
  where avail_window.team_id = p_team_id
    and avail_window.match_date = p_match_date
    and avail_window.start_time <= end_time_value
    and avail_window.end_time >= p_start_time;

  insert into public.team_availability_windows(team_id, match_date, start_time, end_time)
  values (p_team_id, p_match_date, merged_start, merged_end);

  insert into public.team_match_slots(
    team_id, owner_id, match_date, start_time, end_time, duration_minutes
  )
  values (
    p_team_id, team_row.owner_id, p_match_date, p_start_time, end_time_value, p_duration_minutes
  )
  on conflict (team_id) do update
  set owner_id = excluded.owner_id,
      match_date = excluded.match_date,
      start_time = excluded.start_time,
      end_time = excluded.end_time,
      duration_minutes = excluded.duration_minutes,
      updated_at = now();

  update public.teams
  set available_dates = case
        when p_match_date = any(coalesce(available_dates, array[]::date[]))
          then available_dates
        else array_append(coalesce(available_dates, array[]::date[]), p_match_date)
      end,
      updated_at = now()
  where id = p_team_id;

  return jsonb_build_object(
    'team_id', p_team_id,
    'match_date', p_match_date,
    'start_time', p_start_time,
    'end_time', end_time_value,
    'duration_minutes', p_duration_minutes
  );
end;
$$;

revoke all on function public.save_team_match_slot(uuid, date, time, integer)
  from public, anon, authenticated;
grant execute on function public.save_team_match_slot(uuid, date, time, integer)
  to authenticated;

-- Return all 15 one-hour start slots for a requested date and duration, with
-- an explicit status for every slot. The statuses mirror the checks in
-- assert_match_slot so the UI never offers a slot that the insert trigger
-- would reject. This function is read-only.
create or replace function public.get_match_request_time_slots(
  p_source_team_id uuid,
  p_target_team_id uuid,
  p_match_date date,
  p_duration_minutes integer
)
returns table (
  match_date date,
  slot_start time,
  slot_end time,
  slot_status text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_team public.teams%rowtype;
  target_team public.teams%rowtype;
  slot_offset integer;
  candidate_start time;
  candidate_end time;
  candidate_start_at timestamptz;
  candidate_end_at timestamptz;
  candidate_status text;
  source_window_ok boolean;
  target_window_ok boolean;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  if p_source_team_id is null
     or p_target_team_id is null
     or p_source_team_id = p_target_team_id then
    raise exception using errcode = '22023', message = 'INVALID_CALENDAR_TEAMS';
  end if;

  if p_match_date is null then
    raise exception using errcode = '22023', message = 'INVALID_MATCH_DATE';
  end if;

  if p_duration_minutes is null or p_duration_minutes not in (60, 120, 180) then
    raise exception using errcode = '22023', message = 'INVALID_MATCH_DURATION';
  end if;

  select *
  into source_team
  from public.teams
  where id = p_source_team_id
    and owner_id = auth.uid()
    and archived_at is null;

  if not found then
    raise exception using errcode = '42501', message = 'SOURCE_TEAM_ACCESS_DENIED';
  end if;

  select *
  into target_team
  from public.teams
  where id = p_target_team_id
    and owner_id <> auth.uid()
    and available is true
    and archived_at is null;

  if not found then
    raise exception using errcode = '42501', message = 'TARGET_TEAM_UNAVAILABLE';
  end if;

  for slot_offset in 0..14 loop
    candidate_start := (time '04:00' + make_interval(hours => slot_offset))::time;
    candidate_end := (candidate_start + make_interval(mins => p_duration_minutes))::time;
    candidate_start_at := (p_match_date + candidate_start) at time zone 'Asia/Kolkata';
    candidate_end_at := candidate_start_at + make_interval(mins => p_duration_minutes);

    source_window_ok := exists (
      select 1
      from public.team_availability_windows as avail_window
      where avail_window.team_id = p_source_team_id
        and avail_window.match_date = p_match_date
        and candidate_start >= avail_window.start_time
        and candidate_end <= avail_window.end_time
    );

    target_window_ok := exists (
      select 1
      from public.team_availability_windows as avail_window
      where avail_window.team_id = p_target_team_id
        and avail_window.match_date = p_match_date
        and candidate_start >= avail_window.start_time
        and candidate_end <= avail_window.end_time
    );

    if candidate_end > time '19:00' then
      candidate_status := 'invalid';
    elsif candidate_start_at <= now() then
      candidate_status := 'past';
    elsif source_team.available is distinct from true
       or target_team.available is distinct from true then
      candidate_status := 'team_unavailable';
    elsif (
      cardinality(coalesce(source_team.available_dates, array[]::date[])) > 0
      and not (p_match_date = any(coalesce(source_team.available_dates, array[]::date[])))
    ) or (
      cardinality(coalesce(target_team.available_dates, array[]::date[])) > 0
      and not (p_match_date = any(coalesce(target_team.available_dates, array[]::date[])))
    ) then
      candidate_status := 'date_unavailable';
    elsif not public.match_age_preferences_allow(source_team.owner_id, target_team.owner_id) then
      candidate_status := 'age_restricted';
    elsif exists (
      select 1
      from public.team_cooldowns as cooldown
      where cooldown.owner_id in (source_team.owner_id, target_team.owner_id)
        and cooldown.expires_at > now()
    ) then
      candidate_status := 'cooldown';
    elsif not source_window_ok then
      candidate_status := 'source_no_availability';
    elsif not target_window_ok then
      candidate_status := 'target_no_availability';
    elsif exists (
      select 1
      from public.matches as match
      where match.status = 'scheduled'
        and (match.home_team_id in (p_source_team_id, p_target_team_id)
          or match.away_team_id in (p_source_team_id, p_target_team_id))
        and tstzrange(
          match.scheduled_at,
          match.scheduled_at + make_interval(mins => match.duration_minutes),
          '[)'
        ) && tstzrange(candidate_start_at, candidate_end_at, '[)')
    ) or exists (
      select 1
      from public.match_requests as request
      where request.status = 'pending'
        and (request.source_team_id in (p_source_team_id, p_target_team_id)
          or request.target_team_id in (p_source_team_id, p_target_team_id))
        and request.proposed_at is not null
        and tstzrange(
          request.proposed_at,
          request.proposed_at + make_interval(mins => request.duration_minutes),
          '[)'
        ) && tstzrange(candidate_start_at, candidate_end_at, '[)')
    ) then
      candidate_status := 'booked';
    else
      candidate_status := 'available';
    end if;

    return query
    select p_match_date, candidate_start, candidate_end, candidate_status;
  end loop;
end;
$$;

revoke all on function public.get_match_request_time_slots(uuid, uuid, date, integer)
  from public, anon, authenticated;
grant execute on function public.get_match_request_time_slots(uuid, uuid, date, integer)
  to authenticated;

-- Keep the existing month calendar RPC compatible with the new hourly-only
-- picker. The signature is unchanged; only the generated candidate starts and
-- status labels are aligned with the 15 fixed 04:00-19:00 one-hour slots.
create or replace function public.get_team_booking_calendar(
  p_source_team_id uuid,
  p_target_team_id uuid,
  p_month_start date,
  p_duration_minutes integer
)
returns table (
  match_date date,
  slot_start time,
  slot_end time,
  slot_status text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_team public.teams%rowtype;
  target_team public.teams%rowtype;
  month_end date;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;
  if p_source_team_id is null or p_target_team_id is null
     or p_source_team_id = p_target_team_id then
    raise exception using errcode = '22023', message = 'INVALID_CALENDAR_TEAMS';
  end if;
  if p_month_start is null or extract(day from p_month_start) <> 1 then
    raise exception using errcode = '22023', message = 'CALENDAR_MONTH_MUST_START_ON_FIRST_DAY';
  end if;
  if p_duration_minutes is null or p_duration_minutes not in (60, 120, 180) then
    raise exception using errcode = '22023', message = 'INVALID_MATCH_DURATION';
  end if;

  select * into source_team
  from public.teams
  where id = p_source_team_id
    and owner_id = auth.uid()
    and archived_at is null;
  if not found then
    raise exception using errcode = '42501', message = 'SOURCE_TEAM_ACCESS_DENIED';
  end if;

  select * into target_team
  from public.teams
  where id = p_target_team_id
    and owner_id <> auth.uid()
    and available is true
    and archived_at is null;
  if not found then
    raise exception using errcode = '42501', message = 'TARGET_TEAM_UNAVAILABLE';
  end if;

  month_end := (p_month_start + interval '1 month')::date;

  return query
  with days as (
    select (p_month_start + day_offset)::date as match_date
    from generate_series(0, (month_end - p_month_start) - 1) as day_offsets(day_offset)
  ),
  hours as (
    select (time '04:00' + make_interval(hours => hour_offset))::time as slot_start
    from generate_series(0, 14) as hour_offsets(hour_offset)
  ),
  candidates as (
    select
      days.match_date,
      hours.slot_start,
      (hours.slot_start + make_interval(mins => p_duration_minutes))::time as slot_end,
      (days.match_date + hours.slot_start) at time zone 'Asia/Kolkata' as slot_start_at
    from days
    cross join hours
  )
  select
    candidate.match_date,
    candidate.slot_start,
    candidate.slot_end,
    case
      when candidate.slot_end > time '19:00' then 'invalid'
      when candidate.slot_start_at <= now() then 'past'
      when source_team.available is distinct from true
        or target_team.available is distinct from true then 'team_unavailable'
      when (
        cardinality(coalesce(source_team.available_dates, array[]::date[])) > 0
        and not (candidate.match_date = any(coalesce(source_team.available_dates, array[]::date[])))
      ) or (
        cardinality(coalesce(target_team.available_dates, array[]::date[])) > 0
        and not (candidate.match_date = any(coalesce(target_team.available_dates, array[]::date[])))
      ) then 'date_unavailable'
      when not public.match_age_preferences_allow(source_team.owner_id, target_team.owner_id)
        then 'age_restricted'
      when exists (
        select 1
        from public.team_cooldowns as cooldown
        where cooldown.owner_id in (source_team.owner_id, target_team.owner_id)
          and cooldown.expires_at > now()
      ) then 'cooldown'
      when not exists (
        select 1
        from public.team_availability_windows as avail_window
        where avail_window.team_id = p_source_team_id
          and avail_window.match_date = candidate.match_date
          and candidate.slot_start >= avail_window.start_time
          and candidate.slot_end <= avail_window.end_time
      ) then 'source_no_availability'
      when not exists (
        select 1
        from public.team_availability_windows as avail_window
        where avail_window.team_id = p_target_team_id
          and avail_window.match_date = candidate.match_date
          and candidate.slot_start >= avail_window.start_time
          and candidate.slot_end <= avail_window.end_time
      ) then 'target_no_availability'
      when exists (
        select 1
        from public.matches as match
        where match.status = 'scheduled'
          and (match.home_team_id in (p_source_team_id, p_target_team_id)
            or match.away_team_id in (p_source_team_id, p_target_team_id))
          and tstzrange(
            match.scheduled_at,
            match.scheduled_at + make_interval(mins => match.duration_minutes),
            '[)'
          ) && tstzrange(
            candidate.slot_start_at,
            candidate.slot_start_at + make_interval(mins => p_duration_minutes),
            '[)'
          )
      ) or exists (
        select 1
        from public.match_requests as request
        where request.status = 'pending'
          and (request.source_team_id in (p_source_team_id, p_target_team_id)
            or request.target_team_id in (p_source_team_id, p_target_team_id))
          and request.proposed_at is not null
          and tstzrange(
            request.proposed_at,
            request.proposed_at + make_interval(mins => request.duration_minutes),
            '[)'
          ) && tstzrange(
            candidate.slot_start_at,
            candidate.slot_start_at + make_interval(mins => p_duration_minutes),
            '[)'
          )
      ) then 'booked'
      else 'available'
    end
  from candidates as candidate;
end;
$$;

revoke all on function public.get_team_booking_calendar(uuid, uuid, date, integer)
  from public, anon, authenticated;
grant execute on function public.get_team_booking_calendar(uuid, uuid, date, integer)
  to authenticated;

comment on table public.team_match_slots is
  'One published match slot per team. Times are local Asia/Kolkata wall-clock times; match_requests/matches store the equivalent timestamptz.';
comment on function public.save_team_match_slot(uuid, date, time, integer) is
  'Owner-only, race-safe save of a team published match slot. Merges the slot into team_availability_windows for compatibility with existing match validation.';
comment on function public.get_match_request_time_slots(uuid, uuid, date, integer) is
  'Returns 15 one-hour start slots (04:00-19:00) with explicit availability status for a source/target pair.';
