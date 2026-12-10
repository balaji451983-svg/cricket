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

  perform pg_advisory_xact_lock(hashtextextended(least(p_home_team_id::text, p_away_team_id::text), 0));
  perform pg_advisory_xact_lock(hashtextextended(greatest(p_home_team_id::text, p_away_team_id::text), 0));

  if exists (
    select 1
    from public.team_cooldowns as cooldown
    where cooldown.team_id in (p_home_team_id, p_away_team_id)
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
    foreach candidate_start in array array[
      time '04:00',
      time '08:00',
      time '12:00',
      time '16:00'
    ] loop
      candidate_start_at := (calendar_date + candidate_start) at time zone 'Asia/Kolkata';
      candidate_end_at := candidate_start_at + make_interval(mins => p_duration_minutes);

      if source_team.available is distinct from true or target_team.available is distinct from true then
        candidate_status := 'unavailable';
      elsif (
        cardinality(source_team.available_dates) > 0
        and not (calendar_date = any(source_team.available_dates))
      ) or (
        cardinality(target_team.available_dates) > 0
        and not (calendar_date = any(target_team.available_dates))
      ) then
        candidate_status := 'date_unavailable';
      elsif candidate_start_at <= now() then
        candidate_status := 'past';
      elsif exists (
        select 1
        from public.team_cooldowns as cooldown
        where cooldown.team_id in (p_source_team_id, p_target_team_id)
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
    end loop;
    calendar_date := calendar_date + 1;
  end loop;
end;
$$;

revoke all on function public.get_team_booking_calendar(uuid, uuid, date, integer)
  from public, anon, authenticated;
grant execute on function public.get_team_booking_calendar(uuid, uuid, date, integer)
  to authenticated;
