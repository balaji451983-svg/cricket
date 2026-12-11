-- Product update (idempotent, additive except for the removed opponent-age fields)
-- ============================================================================
-- 1. Removes the opponent age preferences completely:
--      - drops profiles.preferred_opponent_min_age / preferred_opponent_max_age
--      - drops match_age_preferences_allow()
--      - regenerates every function that referenced it without any age check
--    The account owner's own optional profiles.age is kept; it is no longer
--    used for match eligibility and is not exposed in discovery.
--
-- 2. Match slots:
--      - keeps the fixed 15 hourly starts 04:00-18:00 and durations 60/120/180
--      - a date with no saved team_availability_windows rows is treated as
--        unrestricted within 04:00-19:00 IST (so slots always render); a date
--        that has windows still requires the slot to fit one of them
--
-- 3. Max 2 confirmed matches per team per IST calendar date:
--      - enforced atomically in the match-insert trigger, after the existing
--        per-team advisory locks are taken by assert_match_slot()
--      - surfaced as slot_status = 'daily_limit' by the two read RPCs
--      - cancelled/completed matches and pending/rejected/expired requests do
--        not count
--
-- 4. Post-cancellation cooldown is 30 minutes (the separate 30-minute
--    cancellation deadline before the match start is unchanged).
--
-- Apply with the Supabase SQL Editor (paste this whole file) or your normal
-- migration runner. The transaction makes the change all-or-nothing.
--
-- Rollback (only if required): the age columns can be re-added from
-- 20261210200000_profile_matching_and_conversation_calls.sql, and the previous
-- function bodies are preserved in 20261210180000 / 20261210201000 /
-- 20261210202000. No match, request, team, or profile rows are modified here.

begin;

-- ---------------------------------------------------------------------------
-- 1. assert_match_slot: no age check, optional windows, unchanged scheduling
--    rules. The 2-per-day limit is applied only when a confirmed match is
--    inserted (see validate_match_from_request below), not when a pending
--    request is created.
-- ---------------------------------------------------------------------------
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

  -- A team with no saved window for this date is treated as available for the
  -- whole 04:00-19:00 window. A team that has windows must fit inside one.
  if exists (
    select 1
    from public.team_availability_windows as home_window
    where home_window.team_id = p_home_team_id
      and home_window.match_date = local_start::date
  ) and not exists (
    select 1
    from public.team_availability_windows as home_window
    where home_window.team_id = p_home_team_id
      and home_window.match_date = local_start::date
      and local_start::time >= home_window.start_time
      and local_end::time <= home_window.end_time
  ) then
    raise exception using errcode = '22023', message = 'MATCH_SLOT_NOT_WITHIN_TEAM_AVAILABILITY';
  end if;

  if exists (
    select 1
    from public.team_availability_windows as away_window
    where away_window.team_id = p_away_team_id
      and away_window.match_date = local_start::date
  ) and not exists (
    select 1
    from public.team_availability_windows as away_window
    where away_window.team_id = p_away_team_id
      and away_window.match_date = local_start::date
      and local_start::time >= away_window.start_time
      and local_end::time <= away_window.end_time
  ) then
    raise exception using errcode = '22023', message = 'MATCH_SLOT_NOT_WITHIN_TEAM_AVAILABILITY';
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

-- ---------------------------------------------------------------------------
-- 2. validate_match_from_request: same checks as before plus the per-team,
--    per-IST-date 2-confirmed-match cap. It runs before the confirmed match is
--    inserted, in the same transaction that took the per-team advisory locks.
-- ---------------------------------------------------------------------------
create or replace function public.validate_match_from_request()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_row public.match_requests%rowtype;
  home_owner uuid;
  match_date date;
  home_count integer;
  away_count integer;
begin
  if new.match_request_id is null then
    raise exception using errcode = '22023', message = 'MATCH_MUST_REFERENCE_ACCEPTED_REQUEST';
  end if;

  select * into request_row
  from public.match_requests
  where id = new.match_request_id and status = 'accepted';
  if not found
     or request_row.target_team_id <> new.home_team_id
     or request_row.source_team_id <> new.away_team_id
     or request_row.proposed_at <> new.scheduled_at
     or request_row.duration_minutes <> new.duration_minutes
     or request_row.overs <> new.overs then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_DETAILS_MISMATCH';
  end if;

  select owner_id into home_owner from public.teams
  where id = new.home_team_id and archived_at is null;
  if home_owner is null or home_owner <> new.created_by
     or (auth.uid() is not null and auth.uid() <> new.created_by) then
    raise exception using errcode = '42501', message = 'MATCH_CREATOR_MUST_OWN_HOME_TEAM';
  end if;

  perform public.assert_match_slot(
    new.home_team_id, new.away_team_id, new.scheduled_at,
    new.duration_minutes, new.overs, new.match_request_id
  );

  -- Confirmed fixtures only: scheduled matches. Cancelled/completed matches and
  -- pending/rejected/expired requests are not counted.
  match_date := (new.scheduled_at at time zone 'Asia/Kolkata')::date;

  select count(*) into home_count
  from public.matches as existing
  where existing.status = 'scheduled'
    and (existing.home_team_id = new.home_team_id or existing.away_team_id = new.home_team_id)
    and (existing.scheduled_at at time zone 'Asia/Kolkata')::date = match_date;

  select count(*) into away_count
  from public.matches as existing
  where existing.status = 'scheduled'
    and (existing.home_team_id = new.away_team_id or existing.away_team_id = new.away_team_id)
    and (existing.scheduled_at at time zone 'Asia/Kolkata')::date = match_date;

  if home_count >= 2 or away_count >= 2 then
    raise exception using errcode = 'P0001', message = 'TEAM_DAILY_BOOKING_LIMIT_REACHED';
  end if;

  return new;
end;
$$;

revoke all on function public.validate_match_from_request() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. get_match_request_time_slots: 15 hourly starts, no age status, optional
--    windows and the daily-limit status.
-- ---------------------------------------------------------------------------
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
  source_has_windows boolean;
  target_has_windows boolean;
  source_window_ok boolean;
  target_window_ok boolean;
  source_daily_count integer;
  target_daily_count integer;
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

  select count(*) into source_daily_count
  from public.matches as match
  where match.status = 'scheduled'
    and (match.home_team_id = p_source_team_id or match.away_team_id = p_source_team_id)
    and (match.scheduled_at at time zone 'Asia/Kolkata')::date = p_match_date;

  select count(*) into target_daily_count
  from public.matches as match
  where match.status = 'scheduled'
    and (match.home_team_id = p_target_team_id or match.away_team_id = p_target_team_id)
    and (match.scheduled_at at time zone 'Asia/Kolkata')::date = p_match_date;

  source_has_windows := exists (
    select 1
    from public.team_availability_windows as avail_window
    where avail_window.team_id = p_source_team_id
      and avail_window.match_date = p_match_date
  );
  target_has_windows := exists (
    select 1
    from public.team_availability_windows as avail_window
    where avail_window.team_id = p_target_team_id
      and avail_window.match_date = p_match_date
  );

  for slot_offset in 0..14 loop
    candidate_start := (time '04:00' + make_interval(hours => slot_offset))::time;
    candidate_end := (candidate_start + make_interval(mins => p_duration_minutes))::time;
    candidate_start_at := (p_match_date + candidate_start) at time zone 'Asia/Kolkata';
    candidate_end_at := candidate_start_at + make_interval(mins => p_duration_minutes);

    source_window_ok := not source_has_windows or exists (
      select 1
      from public.team_availability_windows as avail_window
      where avail_window.team_id = p_source_team_id
        and avail_window.match_date = p_match_date
        and candidate_start >= avail_window.start_time
        and candidate_end <= avail_window.end_time
    );

    target_window_ok := not target_has_windows or exists (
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
    elsif source_daily_count >= 2 or target_daily_count >= 2 then
      candidate_status := 'daily_limit';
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

-- ---------------------------------------------------------------------------
-- 4. get_team_booking_calendar: same 15 hourly starts, no age status, optional
--    windows and the daily-limit status.
-- ---------------------------------------------------------------------------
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
      when exists (
        select 1
        from public.team_cooldowns as cooldown
        where cooldown.owner_id in (source_team.owner_id, target_team.owner_id)
          and cooldown.expires_at > now()
      ) then 'cooldown'
      when exists (
        select 1
        from public.team_availability_windows as avail_window
        where avail_window.team_id = p_source_team_id
          and avail_window.match_date = candidate.match_date
      ) and not exists (
        select 1
        from public.team_availability_windows as avail_window
        where avail_window.team_id = p_source_team_id
          and avail_window.match_date = candidate.match_date
          and candidate.slot_start >= avail_window.start_time
          and candidate.slot_end <= avail_window.end_time
      ) then 'source_no_availability'
      when exists (
        select 1
        from public.team_availability_windows as avail_window
        where avail_window.team_id = p_target_team_id
          and avail_window.match_date = candidate.match_date
      ) and not exists (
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
      when (
        select count(*)
        from public.matches as match
        where match.status = 'scheduled'
          and (match.home_team_id = p_source_team_id or match.away_team_id = p_source_team_id)
          and (match.scheduled_at at time zone 'Asia/Kolkata')::date = candidate.match_date
      ) >= 2 or (
        select count(*)
        from public.matches as match
        where match.status = 'scheduled'
          and (match.home_team_id = p_target_team_id or match.away_team_id = p_target_team_id)
          and (match.scheduled_at at time zone 'Asia/Kolkata')::date = candidate.match_date
      ) >= 2 then 'daily_limit'
      else 'available'
    end
  from candidates as candidate;
end;
$$;

revoke all on function public.get_team_booking_calendar(uuid, uuid, date, integer)
  from public, anon, authenticated;
grant execute on function public.get_team_booking_calendar(uuid, uuid, date, integer)
  to authenticated;

-- ---------------------------------------------------------------------------
-- 5. respond_to_match_cancellation: 30-minute cooldown. The approval deadline
--    stays at 30 minutes before the scheduled start.
-- ---------------------------------------------------------------------------
create or replace function public.respond_to_match_cancellation(
  p_cancellation_request_id uuid,
  p_approve boolean,
  p_response_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  cancellation_row public.match_cancellation_requests%rowtype;
  match_row public.matches%rowtype;
  opponent_team_id uuid;
  opponent_owner uuid;
  requester_owner uuid;
  approved_status text;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  select * into cancellation_row
  from public.match_cancellation_requests
  where id = p_cancellation_request_id and status = 'pending'
  for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'CANCELLATION_REQUEST_NOT_PENDING';
  end if;

  select * into match_row
  from public.matches
  where id = cancellation_row.match_id and status = 'scheduled'
  for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'MATCH_NOT_CANCELLABLE';
  end if;

  opponent_team_id := case
    when cancellation_row.requester_team_id = match_row.home_team_id then match_row.away_team_id
    else match_row.home_team_id
  end;
  select owner_id into opponent_owner from public.teams
  where id = opponent_team_id and archived_at is null;
  if opponent_owner is distinct from auth.uid() then
    raise exception using errcode = '42501', message = 'ONLY_OPPOSING_TEAM_CAN_RESPOND';
  end if;

  if now() >= match_row.scheduled_at - interval '30 minutes' then
    update public.match_cancellation_requests
    set status = 'expired', responded_by = auth.uid(),
        responded_at = now(), updated_at = now()
    where id = cancellation_row.id;
    select owner_id into requester_owner from public.teams
    where id = cancellation_row.requester_team_id;
    if requester_owner is not null then
      insert into public.notifications(user_id, title, body)
      values (
        requester_owner,
        'Cancellation request expired',
        'The request was not approved before the 30-minute deadline. The match remains scheduled.'
      );
    end if;
    if opponent_owner is not null and opponent_owner <> requester_owner then
      insert into public.notifications(user_id, title, body)
      values (
        opponent_owner,
        'Cancellation request expired',
        'The request expired at the 30-minute deadline. The match remains scheduled.'
      );
    end if;
    return jsonb_build_object('status', 'expired', 'cooldown_minutes', 0);
  end if;

  select owner_id into requester_owner from public.teams
  where id = cancellation_row.requester_team_id;

  approved_status := case when p_approve then 'approved' else 'rejected' end;
  update public.match_cancellation_requests
  set status = approved_status,
      responded_by = auth.uid(),
      response_note = nullif(btrim(p_response_note), ''),
      responded_at = now(),
      updated_at = now()
  where id = cancellation_row.id;

  if p_approve then
    update public.matches
    set status = 'cancelled',
        result = concat('Cancellation approved: ', cancellation_row.reason),
        cancelled_by_team_id = cancellation_row.requester_team_id,
        cancelled_at = now(),
        updated_at = now()
    where id = match_row.id;

    insert into public.team_cooldowns (
      team_id, owner_id, match_id, reason, started_at, expires_at, updated_at
    )
    values (
      cancellation_row.requester_team_id,
      requester_owner,
      match_row.id,
      cancellation_row.reason,
      now(),
      now() + interval '30 minutes',
      now()
    )
    on conflict (team_id) do update
    set owner_id = excluded.owner_id,
        match_id = excluded.match_id,
        reason = excluded.reason,
        started_at = excluded.started_at,
        expires_at = greatest(public.team_cooldowns.expires_at, excluded.expires_at),
        updated_at = now();
  end if;

  if requester_owner is not null then
    insert into public.notifications(user_id, title, body)
    values (
      requester_owner,
      case when p_approve then 'Match cancellation approved' else 'Match cancellation rejected' end,
      case when p_approve
        then 'The opposing team approved the cancellation. A 30-minute team cooldown has started.'
        else 'The opposing team rejected the cancellation request.'
      end
    );
  end if;
  if p_approve and opponent_owner is not null and opponent_owner <> requester_owner then
    insert into public.notifications(user_id, title, body)
    values (
      opponent_owner,
      'Match cancelled',
      'The match cancellation was approved and the fixture is now cancelled.'
    );
  end if;

  return jsonb_build_object('status', approved_status, 'cooldown_minutes', case when p_approve then 30 else 0 end);
end;
$$;

revoke all on function public.respond_to_match_cancellation(uuid, boolean, text) from public, anon;
grant execute on function public.respond_to_match_cancellation(uuid, boolean, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 6. Remove opponent age preferences. All functions above no longer reference
--    the helper or the columns. The account owner's own age stays available.
-- ---------------------------------------------------------------------------
drop function if exists public.match_age_preferences_allow(uuid, uuid);

alter table public.profiles
  drop constraint if exists profiles_preferred_opponent_age_order_check;
alter table public.profiles
  drop constraint if exists profiles_preferred_opponent_min_age_check;
alter table public.profiles
  drop constraint if exists profiles_preferred_opponent_max_age_check;
alter table public.profiles
  drop column if exists preferred_opponent_min_age;
alter table public.profiles
  drop column if exists preferred_opponent_max_age;

comment on table public.team_match_slots is
  'One published match slot per team. Times are local Asia/Kolkata wall-clock times; match_requests/matches store the equivalent timestamptz.';
comment on function public.get_match_request_time_slots(uuid, uuid, date, integer) is
  'Returns 15 one-hour start slots (04:00-18:00, ending by 19:00) with explicit availability status, a 2-confirmed-match daily limit, and no opponent-age filtering.';
comment on function public.get_team_booking_calendar(uuid, uuid, date, integer) is
  'Returns the month of 15 one-hour starts with explicit availability status, a 2-confirmed-match daily limit, and no opponent-age filtering.';

commit;

-- ============================================================================
-- Verification (read-only; run after the transaction above commits)
-- ============================================================================
-- 1) Opponent age columns and helper are gone (expect 0 rows / false):
select count(*) as opponent_age_columns_remaining
from information_schema.columns
where table_schema = 'public'
  and table_name = 'profiles'
  and column_name in ('preferred_opponent_min_age', 'preferred_opponent_max_age');

select to_regprocedure('public.match_age_preferences_allow(uuid,uuid)') is null
  as age_helper_dropped;

-- 2) Daily limit and optional windows are present in the deployed functions:
select pg_get_functiondef('public.validate_match_from_request()'::regprocedure)
  like '%TEAM_DAILY_BOOKING_LIMIT_REACHED%' as daily_limit_trigger_present;

select pg_get_functiondef('public.get_match_request_time_slots(uuid,uuid,date,integer)'::regprocedure)
  like '%daily_limit%' as slots_report_daily_limit;

select pg_get_functiondef('public.get_match_request_time_slots(uuid,uuid,date,integer)'::regprocedure)
  like '%source_has_windows%' as slots_treat_missing_windows_as_unrestricted;

select pg_get_functiondef('public.assert_match_slot(uuid,uuid,timestamptz,integer,integer,uuid,uuid)'::regprocedure)
  not like '%preferred_opponent%' as assert_has_no_age_filter;

-- 3) Cooldown is 30 minutes (expect true):
select pg_get_functiondef('public.respond_to_match_cancellation(uuid,boolean,text)'::regprocedure)
  like '%interval ''30 minutes''%' as cooldown_is_30_minutes;

-- 4) No profiles/matches/requests/teams rows were deleted or rewritten:
select count(*) as profile_rows from public.profiles;
select count(*) as team_rows from public.teams;
select count(*) as request_rows from public.match_requests;
select count(*) as match_rows from public.matches;
