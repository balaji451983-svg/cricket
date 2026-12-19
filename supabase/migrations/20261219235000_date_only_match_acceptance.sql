-- Date-only match acceptance.
--
-- Match acceptance validates the match DATE only. The start time is optional:
-- a request or accepted match may carry a date with no agreed time, and the
-- two teams finalize the timing later in chat.
--
-- Root causes addressed:
--   * match_requests only stored proposed_at, so a request sent with a date
--     and no time lost its date entirely (proposed_at stayed NULL).
--   * respond_to_match_request called assert_match_slot(), which raised
--     INVALID_MATCH_SCHEDULE for a NULL time and enforced duration, time
--     window, availability window and overlap rules at acceptance.
--   * matches.scheduled_at was NOT NULL, so a date-only match could not exist.
--
-- This migration is additive and supersedes respond_to_match_request and
-- validate_match_from_request. Existing users, teams, bookings, chats, RLS and
-- grants are preserved.

begin;

-- ---------------------------------------------------------------------------
-- 1. Capture the match date independently of the start time.
-- ---------------------------------------------------------------------------
alter table public.match_requests
  add column if not exists proposed_date date;

alter table public.matches
  add column if not exists scheduled_date date;

comment on column public.match_requests.proposed_date is
  'Requested match date (Asia/Kolkata calendar date). Independent of the optional proposed_at start time.';
comment on column public.matches.scheduled_date is
  'Confirmed match date (Asia/Kolkata calendar date). Always set; scheduled_at is the optional agreed start time.';

-- Backfill the new date columns from the existing IST timestamps.
update public.match_requests
set proposed_date = (proposed_at at time zone 'Asia/Kolkata')::date
where proposed_date is null
  and proposed_at is not null;

update public.matches
set scheduled_date = (scheduled_at at time zone 'Asia/Kolkata')::date
where scheduled_date is null
  and scheduled_at is not null;

-- The start time is optional now that the date lives in its own column.
alter table public.matches
  alter column scheduled_at drop not null;

alter table public.matches
  alter column scheduled_date set not null;

create index if not exists matches_scheduled_date_idx
  on public.matches (scheduled_date)
  where status = 'scheduled';

create index if not exists match_requests_pending_source_date_idx
  on public.match_requests (source_team_id, proposed_date)
  where status = 'pending' and proposed_date is not null;

create index if not exists match_requests_pending_target_date_idx
  on public.match_requests (target_team_id, proposed_date)
  where status = 'pending' and proposed_date is not null;

-- Keep proposed_date consistent with proposed_at. A request sent with a date
-- and no time keeps proposed_date with proposed_at NULL.
create or replace function public.match_requests_set_proposed_date()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.proposed_at is not null then
    new.proposed_date := (new.proposed_at at time zone 'Asia/Kolkata')::date;
  end if;
  return new;
end;
$$;

revoke all on function public.match_requests_set_proposed_date() from public, anon, authenticated;

drop trigger if exists match_requests_00_set_proposed_date on public.match_requests;
create trigger match_requests_00_set_proposed_date
  before insert or update of proposed_at on public.match_requests
  for each row execute function public.match_requests_set_proposed_date();

-- Keep scheduled_date consistent with scheduled_at on every insert/update
-- (including reschedules that rewrite scheduled_at). When the time is cleared
-- the date is kept, so a match never loses its date.
create or replace function public.matches_set_scheduled_date()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.scheduled_at is not null then
    new.scheduled_date := (new.scheduled_at at time zone 'Asia/Kolkata')::date;
  elsif new.scheduled_date is null and tg_op = 'UPDATE' then
    new.scheduled_date := old.scheduled_date;
  end if;
  return new;
end;
$$;

revoke all on function public.matches_set_scheduled_date() from public, anon, authenticated;

drop trigger if exists matches_00_set_scheduled_date on public.matches;
create trigger matches_00_set_scheduled_date
  before insert or update of scheduled_at, scheduled_date on public.matches
  for each row execute function public.matches_set_scheduled_date();

-- ---------------------------------------------------------------------------
-- 2. DATE-only validation helper used at acceptance.
--    Validates: a date exists, it is not in the past (IST), both teams exist
--    and are available, the date is in both teams' published date lists (when
--    they publish one), no cooldown is active, and neither team already has 2
--    confirmed matches on that date.
--    It intentionally never validates the time of day, duration, availability
--    windows or time-range overlaps: timing is agreed later in chat.
-- ---------------------------------------------------------------------------
create or replace function public.assert_match_date(
  p_home_team_id uuid,
  p_away_team_id uuid,
  p_match_date date
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  home_owner uuid;
  away_owner uuid;
  home_available boolean;
  away_available boolean;
  home_dates date[];
  away_dates date[];
  home_count integer;
  away_count integer;
begin
  if p_match_date is null then
    raise exception using errcode = '22023', message = 'MATCH_DATE_REQUIRED';
  end if;

  if p_home_team_id = p_away_team_id then
    raise exception using errcode = '22023', message = 'SAME_TEAM_NOT_ALLOWED';
  end if;

  if p_match_date < (now() at time zone 'Asia/Kolkata')::date then
    raise exception using errcode = '22023', message = 'MATCH_DATE_IN_PAST';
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

  if (cardinality(home_dates) > 0 and not (p_match_date = any(home_dates)))
     or (cardinality(away_dates) > 0 and not (p_match_date = any(away_dates))) then
    raise exception using errcode = '22023', message = 'MATCH_DATE_NOT_AVAILABLE_FOR_BOTH_TEAMS';
  end if;

  if exists (
    select 1
    from public.team_cooldowns as cooldown
    where cooldown.owner_id in (home_owner, away_owner)
      and cooldown.expires_at > now()
  ) then
    raise exception using errcode = 'P0001', message = 'TEAM_COOLDOWN_ACTIVE';
  end if;

  -- Confirmed fixtures only: at most 2 scheduled matches per team per date.
  select count(*) into home_count
  from public.matches as existing
  where existing.status = 'scheduled'
    and (existing.home_team_id = p_home_team_id or existing.away_team_id = p_home_team_id)
    and coalesce(existing.scheduled_date, (existing.scheduled_at at time zone 'Asia/Kolkata')::date) = p_match_date;

  select count(*) into away_count
  from public.matches as existing
  where existing.status = 'scheduled'
    and (existing.home_team_id = p_away_team_id or existing.away_team_id = p_away_team_id)
    and coalesce(existing.scheduled_date, (existing.scheduled_at at time zone 'Asia/Kolkata')::date) = p_match_date;

  if home_count >= 2 or away_count >= 2 then
    raise exception using errcode = 'P0001', message = 'TEAM_DAILY_BOOKING_LIMIT_REACHED';
  end if;
end;
$$;

revoke all on function public.assert_match_date(uuid, uuid, date) from public, anon, authenticated;

comment on function public.assert_match_date(uuid, uuid, date) is
  'Validates the match date only (no time-of-day checks) before a match request is accepted.';

-- ---------------------------------------------------------------------------
-- 3. Match insert validation: accept a date-only match and validate only the
--    date. Time fields stay optional and are never compared against duration,
--    availability windows or overlaps here.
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
  request_date date;
  match_date date;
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
     or request_row.proposed_at is distinct from new.scheduled_at
     or request_row.duration_minutes <> new.duration_minutes
     or request_row.overs <> new.overs then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_DETAILS_MISMATCH';
  end if;

  request_date := coalesce(
    request_row.proposed_date,
    (request_row.proposed_at at time zone 'Asia/Kolkata')::date
  );
  match_date := coalesce(
    new.scheduled_date,
    (new.scheduled_at at time zone 'Asia/Kolkata')::date
  );
  if request_date is null
     or match_date is distinct from request_date
     or (new.scheduled_at is not null
         and (new.scheduled_at at time zone 'Asia/Kolkata')::date <> request_date) then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_DETAILS_MISMATCH';
  end if;

  select owner_id into home_owner
  from public.teams
  where id = new.home_team_id and archived_at is null;
  if home_owner is null
     or home_owner <> new.created_by
     or (auth.uid() is not null and auth.uid() <> new.created_by) then
    raise exception using errcode = '42501', message = 'MATCH_CREATOR_MUST_OWN_HOME_TEAM';
  end if;

  -- DATE-only validation. See assert_match_date().
  perform public.assert_match_date(new.home_team_id, new.away_team_id, match_date);

  return new;
end;
$$;

revoke all on function public.validate_match_from_request() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. respond_to_match_request: accept a pending request on its DATE alone.
--    * Validates the request date (must exist, not be in the past, be
--      available for both teams, respect cooldown and the daily 2-match cap).
--    * Never validates the time: proposed_at may be NULL or any time.
--    * Creates exactly one scheduled match with scheduled_date set and
--      scheduled_at = proposed_at (NULL when no time was proposed).
--    * Rejects repeated/concurrent accepts via the locked pending-status check.
--    * Keeps the 24-hour respond_by deadline when the lifecycle migration has
--      added that column, and works unchanged when it has not.
-- ---------------------------------------------------------------------------
create or replace function public.respond_to_match_request(
  p_request_id uuid,
  p_accept boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_row public.match_requests%rowtype;
  home_team public.teams%rowtype;
  away_team public.teams%rowtype;
  request_date date;
  respond_by_value timestamptz;
  new_match_id uuid;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  select * into request_row
  from public.match_requests
  where id = p_request_id and status = 'pending'
  for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'MATCH_REQUEST_NOT_PENDING';
  end if;

  -- Optional 24-hour deadline (only when the lifecycle migration's respond_by
  -- column exists). Read dynamically so this function never depends on it.
  if to_jsonb(request_row) ? 'respond_by' then
    respond_by_value := (to_jsonb(request_row)->>'respond_by')::timestamptz;
    if now() > coalesce(respond_by_value, request_row.created_at + interval '24 hours') then
      update public.match_requests
      set status = 'expired', updated_at = now()
      where id = request_row.id;
      raise exception using errcode = '22023', message = 'MATCH_REQUEST_EXPIRED';
    end if;
  end if;

  select * into home_team
  from public.teams
  where id = request_row.target_team_id and owner_id = auth.uid() and archived_at is null;
  if not found then
    raise exception using errcode = '42501', message = 'ONLY_TARGET_TEAM_OWNER_CAN_RESPOND';
  end if;

  select * into away_team
  from public.teams
  where id = request_row.source_team_id and archived_at is null;
  if not found then
    raise exception using errcode = 'P0002', message = 'REQUEST_SOURCE_TEAM_UNAVAILABLE';
  end if;

  if not p_accept then
    update public.match_requests
    set status = 'rejected', updated_at = now()
    where id = request_row.id;
    return jsonb_build_object('status', 'rejected');
  end if;

  -- Date-only acceptance: validate the DATE, never the time.
  request_date := coalesce(
    request_row.proposed_date,
    (request_row.proposed_at at time zone 'Asia/Kolkata')::date
  );
  perform public.assert_match_date(home_team.id, away_team.id, request_date);

  update public.match_requests
  set status = 'accepted', updated_at = now()
  where id = request_row.id;

  insert into public.matches (
    created_by, home_team_id, away_team_id, match_request_id,
    scheduled_at, scheduled_date, duration_minutes, overs, playing_xi_size,
    venue, status, format, match_type
  )
  values (
    auth.uid(), home_team.id, away_team.id, request_row.id,
    request_row.proposed_at, request_date, request_row.duration_minutes,
    request_row.overs, request_row.playing_xi_size, request_row.venue,
    'scheduled', request_row.format, request_row.match_type
  )
  returning id into new_match_id;

  insert into public.chat_conversations (owner_id, team_id, partner_team_id, title)
  values (
    auth.uid(), away_team.id, home_team.id,
    concat(away_team.name, ' / ', home_team.name, ' match chat')
  )
  on conflict (team_id, partner_team_id)
    where team_id is not null and partner_team_id is not null
    do nothing;

  return jsonb_build_object('status', 'accepted', 'match_id', new_match_id);
end;
$$;

revoke all on function public.respond_to_match_request(uuid, boolean) from public, anon;
grant execute on function public.respond_to_match_request(uuid, boolean) to authenticated;

-- Ask PostgREST to pick up the new columns and functions immediately.
notify pgrst, 'reload schema';

commit;
