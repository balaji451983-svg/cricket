create table if not exists public.team_availability_windows (
  id uuid primary key default gen_random_uuid(),
  team_id uuid not null references public.teams(id) on delete cascade,
  match_date date not null,
  start_time time not null,
  end_time time not null,
  created_at timestamptz not null default now(),
  constraint team_availability_windows_start_check check (
    start_time >= time '04:00'
    and start_time < end_time
    and extract(minute from start_time)::integer % 30 = 0
    and extract(second from start_time) = 0
  ),
  constraint team_availability_windows_end_check check (
    end_time <= time '19:00'
    and extract(minute from end_time)::integer % 30 = 0
    and extract(second from end_time) = 0
  )
);

create index if not exists team_availability_windows_team_date_idx
  on public.team_availability_windows(team_id, match_date, start_time);

alter table public.team_availability_windows enable row level security;
revoke all on public.team_availability_windows from public, anon;
revoke insert, update, delete on public.team_availability_windows from authenticated;
grant select on public.team_availability_windows to authenticated;

drop policy if exists team_availability_windows_read on public.team_availability_windows;
create policy team_availability_windows_read
  on public.team_availability_windows for select to authenticated
  using (
    exists (
      select 1
      from public.teams as team
      where team.id = team_availability_windows.team_id
        and team.archived_at is null
        and (team.owner_id = (select auth.uid()) or team.available is true)
    )
  );

create or replace function public.save_team_availability_windows(
  p_team_id uuid,
  p_windows jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  team_row public.teams%rowtype;
  entry record;
  match_date_value date;
  start_time_value time;
  end_time_value time;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;
  if p_team_id is null or p_windows is null or jsonb_typeof(p_windows) is distinct from 'array' then
    raise exception using errcode = '22023', message = 'INVALID_TEAM_AVAILABILITY';
  end if;
  if jsonb_array_length(p_windows) > 60 then
    raise exception using errcode = '22023', message = 'TOO_MANY_TEAM_AVAILABILITY_WINDOWS';
  end if;

  select *
  into team_row
  from public.teams
  where id = p_team_id
    and owner_id = auth.uid()
    and archived_at is null
  for update;
  if not found then
    raise exception using errcode = '42501', message = 'TEAM_AVAILABILITY_ACCESS_DENIED';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_team_id::text, 0));

  for entry in
    select value, ordinality
    from jsonb_array_elements(p_windows) with ordinality
  loop
    if jsonb_typeof(entry.value) is distinct from 'object'
       or coalesce(entry.value ->> 'match_date', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
       or coalesce(entry.value ->> 'start_time', '') !~ '^[0-9]{2}:[0-9]{2}$'
       or coalesce(entry.value ->> 'end_time', '') !~ '^[0-9]{2}:[0-9]{2}$' then
      raise exception using errcode = '22023', message = 'INVALID_TEAM_AVAILABILITY_WINDOW';
    end if;

    match_date_value := (entry.value ->> 'match_date')::date;
    start_time_value := (entry.value ->> 'start_time')::time;
    end_time_value := (entry.value ->> 'end_time')::time;
    if match_date_value <> all(coalesce(team_row.available_dates, array[]::date[])) then
      raise exception using errcode = '22023', message = 'AVAILABILITY_DATE_NOT_IN_TEAM_DATES';
    end if;
    if start_time_value < time '04:00'
       or start_time_value >= end_time_value
       or end_time_value > time '19:00'
       or extract(minute from start_time_value)::integer % 30 <> 0
       or extract(minute from end_time_value)::integer % 30 <> 0
       or extract(second from start_time_value) <> 0
       or extract(second from end_time_value) <> 0 then
      raise exception using errcode = '22023', message = 'INVALID_TEAM_AVAILABILITY_WINDOW';
    end if;
  end loop;

  if exists (
    select 1
    from jsonb_array_elements(p_windows) with ordinality as left_window(value, ordinal)
    join jsonb_array_elements(p_windows) with ordinality as right_window(value, ordinal)
      on left_window.ordinal < right_window.ordinal
     and left_window.value ->> 'match_date' = right_window.value ->> 'match_date'
     and (left_window.value ->> 'start_time')::time < (right_window.value ->> 'end_time')::time
     and (right_window.value ->> 'start_time')::time < (left_window.value ->> 'end_time')::time
  ) then
    raise exception using errcode = '22023', message = 'TEAM_AVAILABILITY_WINDOWS_OVERLAP';
  end if;

  delete from public.team_availability_windows
  where team_id = p_team_id;

  insert into public.team_availability_windows(team_id, match_date, start_time, end_time)
  select
    p_team_id,
    (value ->> 'match_date')::date,
    (value ->> 'start_time')::time,
    (value ->> 'end_time')::time
  from jsonb_array_elements(p_windows);
end;
$$;

revoke all on function public.save_team_availability_windows(uuid, jsonb)
  from public, anon, authenticated;
grant execute on function public.save_team_availability_windows(uuid, jsonb)
  to authenticated;

create or replace function public.assert_match_slot(
  p_home_team_id uuid,
  p_away_team_id uuid,
  p_scheduled_at timestamptz,
  p_duration_minutes integer,
  p_overs integer,
  p_ignore_request_id uuid default null,
  p_ignore_match_id uuid default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  local_start timestamp;
  local_end timestamp;
  expected_duration integer;
  home_owner uuid;
  away_owner uuid;
  home_available boolean;
  away_available boolean;
  home_dates date[];
  away_dates date[];
begin
  if p_scheduled_at is null or p_duration_minutes is null or p_overs is null
     or p_overs < 1 or p_overs > 100 then
    raise exception using errcode = '22023', message = 'INVALID_MATCH_SCHEDULE';
  end if;

  expected_duration := ((30 + (3 * p_overs) + 14) / 15) * 15;
  if p_duration_minutes <> expected_duration
     and not (
       p_duration_minutes between 60 and 180
       and p_duration_minutes % 30 = 0
     ) then
    raise exception using errcode = '22023', message = 'INVALID_MATCH_DURATION';
  end if;

  local_start := p_scheduled_at at time zone 'Asia/Kolkata';
  local_end := (p_scheduled_at + make_interval(mins => p_duration_minutes)) at time zone 'Asia/Kolkata';
  if local_start::date <> local_end::date
     or local_start::time < time '04:00'
     or local_end::time > time '19:00' then
    raise exception using errcode = '22023', message = 'MATCH_MUST_FIT_04_00_TO_19_00_ASIA_KOLKATA';
  end if;

  select home.owner_id, away.owner_id, home.available, away.available,
         home.available_dates, away.available_dates
  into home_owner, away_owner, home_available, away_available, home_dates, away_dates
  from public.teams as home
  join public.teams as away on away.id = p_away_team_id
  where home.id = p_home_team_id
    and home.archived_at is null
    and away.archived_at is null;
  if home_owner is null or away_owner is null then
    raise exception using errcode = 'P0002', message = 'MATCH_TEAM_NOT_FOUND';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(least(p_home_team_id::text, p_away_team_id::text), 0));
  perform pg_advisory_xact_lock(hashtextextended(greatest(p_home_team_id::text, p_away_team_id::text), 0));
  perform pg_advisory_xact_lock(hashtextextended('match-cooldown:' || owner_id::text, 0))
  from (
    select distinct team.owner_id
    from public.teams as team
    where team.owner_id in (home_owner, away_owner)
    order by team.owner_id
  ) as owners;

  if home_available is distinct from true or away_available is distinct from true then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_TEAM_ACCESS_DENIED';
  end if;
  if (cardinality(home_dates) > 0 and not (local_start::date = any(home_dates)))
     or (cardinality(away_dates) > 0 and not (local_start::date = any(away_dates))) then
    raise exception using errcode = '22023', message = 'MATCH_DATE_NOT_AVAILABLE_FOR_BOTH_TEAMS';
  end if;
  if not exists (
    select 1
    from public.team_availability_windows as home_window
    join public.team_availability_windows as away_window
      on away_window.match_date = home_window.match_date
     and local_start::date = home_window.match_date
     and local_start::time >= home_window.start_time
     and local_end::time <= home_window.end_time
     and local_start::time >= away_window.start_time
     and local_end::time <= away_window.end_time
    where home_window.team_id = p_home_team_id
      and away_window.team_id = p_away_team_id
  ) then
    raise exception using errcode = '22023', message = 'MATCH_SLOT_NOT_WITHIN_TEAM_AVAILABILITY';
  end if;

  if not public.match_age_preferences_allow(home_owner, away_owner) then
    if exists (
      select 1 from public.profiles as profile
      where profile.id in (home_owner, away_owner)
        and (profile.preferred_opponent_min_age is not null
          or profile.preferred_opponent_max_age is not null)
    ) and exists (
      select 1 from public.profiles as profile
      where profile.id in (home_owner, away_owner)
        and profile.age is null
        and (profile.preferred_opponent_min_age is not null
          or profile.preferred_opponent_max_age is not null)
    ) then
      raise exception using errcode = 'P0001', message = 'AGE_REQUIRED_FOR_MATCH';
    end if;
    raise exception using errcode = 'P0001', message = 'OPPONENT_AGE_OUTSIDE_PREFERRED_RANGE';
  end if;

  if exists (
    select 1
    from public.team_cooldowns as cooldown
    where cooldown.owner_id in (home_owner, away_owner)
      and cooldown.expires_at > now()
  ) then
    raise exception using errcode = 'P0001', message = 'TEAM_COOLDOWN_ACTIVE';
  end if;

  if exists (
    select 1
    from public.matches as match
    where match.status = 'scheduled'
      and match.id is distinct from p_ignore_match_id
      and (match.home_team_id in (p_home_team_id, p_away_team_id)
        or match.away_team_id in (p_home_team_id, p_away_team_id))
      and tstzrange(
        match.scheduled_at,
        match.scheduled_at + make_interval(mins => match.duration_minutes),
        '[)'
      ) && tstzrange(
        p_scheduled_at,
        p_scheduled_at + make_interval(mins => p_duration_minutes),
        '[)'
      )
  ) then
    raise exception using errcode = '23P01', message = 'TEAM_MATCH_SLOT_OVERLAP';
  end if;

  if exists (
    select 1
    from public.match_requests as request
    where request.status = 'pending'
      and request.id is distinct from p_ignore_request_id
      and (request.source_team_id in (p_home_team_id, p_away_team_id)
        or request.target_team_id in (p_home_team_id, p_away_team_id))
      and request.proposed_at is not null
      and tstzrange(
        request.proposed_at,
        request.proposed_at + make_interval(mins => request.duration_minutes),
        '[)'
      ) && tstzrange(
        p_scheduled_at,
        p_scheduled_at + make_interval(mins => p_duration_minutes),
        '[)'
      )
  ) then
    raise exception using errcode = '23P01', message = 'TEAM_MATCH_SLOT_OVERLAP';
  end if;
end;
$$;

revoke all on function public.assert_match_slot(uuid, uuid, timestamptz, integer, integer, uuid, uuid)
  from public, anon, authenticated;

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
  calendar_date date;
  availability_window record;
  candidate_start time;
  candidate_start_at timestamptz;
  candidate_end_at timestamptz;
  candidate_status text;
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
  if p_duration_minutes is null or p_duration_minutes not in (60, 90, 120, 150, 180) then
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
  calendar_date := p_month_start;
  while calendar_date < month_end loop
    for availability_window in
      select
        greatest(source_window.start_time, target_window.start_time) as window_start,
        least(source_window.end_time, target_window.end_time) as window_end
      from public.team_availability_windows as source_window
      join public.team_availability_windows as target_window
        on target_window.match_date = source_window.match_date
       and target_window.team_id = p_target_team_id
       and source_window.match_date = calendar_date
       and source_window.start_time < target_window.end_time
       and target_window.start_time < source_window.end_time
      where source_window.team_id = p_source_team_id
        and (cardinality(source_team.available_dates) = 0
          or calendar_date = any(source_team.available_dates))
        and (cardinality(target_team.available_dates) = 0
          or calendar_date = any(target_team.available_dates))
    loop
      candidate_start := availability_window.window_start;
      while candidate_start + make_interval(mins => p_duration_minutes) <= availability_window.window_end loop
        candidate_start_at := (calendar_date + candidate_start) at time zone 'Asia/Kolkata';
        candidate_end_at := candidate_start_at + make_interval(mins => p_duration_minutes);

        if source_team.available is distinct from true or target_team.available is distinct from true then
          candidate_status := 'unavailable';
        elsif candidate_start_at <= now() then
          candidate_status := 'past';
        elsif not public.match_age_preferences_allow(source_team.owner_id, target_team.owner_id) then
          candidate_status := 'age_restricted';
        elsif exists (
          select 1
          from public.team_cooldowns as cooldown
          where cooldown.owner_id in (source_team.owner_id, target_team.owner_id)
            and cooldown.expires_at > now()
        ) then
          candidate_status := 'cooldown';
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
        select calendar_date,
               candidate_start,
               (candidate_start + make_interval(mins => p_duration_minutes))::time,
               candidate_status;
        candidate_start := candidate_start + interval '30 minutes';
      end loop;
    end loop;
    calendar_date := calendar_date + 1;
  end loop;
end;
$$;

revoke all on function public.get_team_booking_calendar(uuid, uuid, date, integer)
  from public, anon, authenticated;
grant execute on function public.get_team_booking_calendar(uuid, uuid, date, integer)
  to authenticated;
