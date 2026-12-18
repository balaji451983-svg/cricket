-- Match rescheduling + date-aware scoreboard start.
-- Expiry is derived from matches.scheduled_at (never stored), so a rescheduled
-- match automatically leaves the expired state. Reschedule requests need their
-- own history table; no existing table models a two-team approval workflow.

create table if not exists public.match_reschedule_requests (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null references public.matches(id) on delete cascade,
  requested_by uuid not null references auth.users(id) on delete cascade,
  requester_team_id uuid not null references public.teams(id) on delete restrict,
  previous_scheduled_at timestamptz not null,
  proposed_scheduled_at timestamptz not null,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'declined', 'cancelled')),
  responded_by uuid references auth.users(id) on delete set null,
  responded_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint match_reschedule_requests_new_time check (proposed_scheduled_at <> previous_scheduled_at)
);

-- Only one active request per match.
create unique index if not exists match_reschedule_requests_one_pending
  on public.match_reschedule_requests(match_id) where status = 'pending';
create index if not exists match_reschedule_requests_match_idx
  on public.match_reschedule_requests(match_id, created_at desc);

alter table public.match_reschedule_requests enable row level security;
grant select on public.match_reschedule_requests to authenticated;
revoke insert, update, delete on public.match_reschedule_requests from authenticated;

drop policy if exists match_reschedule_requests_read_participant on public.match_reschedule_requests;
create policy match_reschedule_requests_read_participant on public.match_reschedule_requests
  for select to authenticated using (
    exists (
      select 1 from public.matches as match
      join public.teams as home on home.id = match.home_team_id
      join public.teams as away on away.id = match.away_team_id
      where match.id = match_reschedule_requests.match_id
        and (home.owner_id = (select auth.uid()) or away.owner_id = (select auth.uid()))
    )
  );

-- Create a reschedule request for an expired match. The confirmed match is not
-- touched until the opponent accepts.
create or replace function public.request_match_reschedule(p_match_id uuid, p_proposed_at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  match_row public.matches%rowtype;
  home_owner uuid;
  away_owner uuid;
  requester_team_id uuid;
  requester_team_name text;
  opponent_owner uuid;
  request_id uuid;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;
  select * into match_row from public.matches where id = p_match_id for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'MATCH_NOT_FOUND';
  end if;
  select owner_id into home_owner from public.teams where id = match_row.home_team_id and archived_at is null;
  select owner_id into away_owner from public.teams where id = match_row.away_team_id and archived_at is null;
  if home_owner is null or away_owner is null then
    raise exception using errcode = 'P0002', message = 'MATCH_TEAM_NOT_FOUND';
  end if;
  if auth.uid() not in (home_owner, away_owner) then
    raise exception using errcode = '42501', message = 'MATCH_TEAM_ACCESS_DENIED';
  end if;
  if match_row.status <> 'scheduled' or match_row.started_at is not null then
    raise exception using errcode = '22023', message = 'MATCH_NOT_RESCHEDULABLE';
  end if;
  -- Only a genuinely expired match (scheduled start passed) can be moved.
  if now() <= match_row.scheduled_at then
    raise exception using errcode = '22023', message = 'MATCH_NOT_EXPIRED';
  end if;
  if p_proposed_at is null or p_proposed_at <= now() then
    raise exception using errcode = '22023', message = 'INVALID_RESCHEDULE_DATE';
  end if;
  if exists (select 1 from public.match_reschedule_requests where match_id = p_match_id and status = 'pending') then
    raise exception using errcode = '23505', message = 'RESCHEDULE_ALREADY_PENDING';
  end if;
  -- Same validation as new bookings: availability dates, windows, overlaps,
  -- cooldowns, 04:00-20:00 IST. The match itself is ignored.
  perform public.assert_match_slot(
    match_row.home_team_id, match_row.away_team_id, p_proposed_at,
    match_row.duration_minutes, match_row.overs, null, match_row.id
  );
  requester_team_id := case when auth.uid() = home_owner then match_row.home_team_id else match_row.away_team_id end;
  opponent_owner := case when auth.uid() = home_owner then away_owner else home_owner end;
  select name into requester_team_name from public.teams where id = requester_team_id;

  insert into public.match_reschedule_requests(
    match_id, requested_by, requester_team_id, previous_scheduled_at, proposed_scheduled_at
  ) values (
    p_match_id, auth.uid(), requester_team_id, match_row.scheduled_at, p_proposed_at
  ) returning id into request_id;

  insert into public.notifications(user_id, title, body)
  values (
    opponent_owner,
    'Reschedule request',
    requester_team_name || ' requested a new date for your match: '
      || to_char(match_row.scheduled_at at time zone 'Asia/Kolkata', 'DD Mon YYYY, HH12:MI AM')
      || ' -> ' || to_char(p_proposed_at at time zone 'Asia/Kolkata', 'DD Mon YYYY, HH12:MI AM')
      || ' IST. Open Live Scoreboard to accept or decline.'
  );

  return jsonb_build_object('request_id', request_id, 'status', 'pending', 'proposed_at', p_proposed_at);
end;
$$;

revoke all on function public.request_match_reschedule(uuid, timestamptz) from public, anon;
grant execute on function public.request_match_reschedule(uuid, timestamptz) to authenticated;

-- Opponent accepts or declines. Accepting atomically moves the existing match.
create or replace function public.respond_to_match_reschedule(p_request_id uuid, p_accept boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_row public.match_reschedule_requests%rowtype;
  match_row public.matches%rowtype;
  home_owner uuid;
  away_owner uuid;
  requester_team_name text;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;
  select * into request_row from public.match_reschedule_requests where id = p_request_id for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'RESCHEDULE_REQUEST_NOT_FOUND';
  end if;
  select * into match_row from public.matches where id = request_row.match_id for update;
  select owner_id into home_owner from public.teams where id = match_row.home_team_id and archived_at is null;
  select owner_id into away_owner from public.teams where id = match_row.away_team_id and archived_at is null;
  if home_owner is null or away_owner is null then
    raise exception using errcode = 'P0002', message = 'MATCH_TEAM_NOT_FOUND';
  end if;
  if auth.uid() not in (home_owner, away_owner) then
    raise exception using errcode = '42501', message = 'MATCH_TEAM_ACCESS_DENIED';
  end if;
  if auth.uid() = request_row.requested_by then
    raise exception using errcode = '42501', message = 'RESCHEDULE_SELF_APPROVAL';
  end if;
  if request_row.status <> 'pending' then
    raise exception using errcode = '22023', message = 'RESCHEDULE_NOT_PENDING';
  end if;

  if p_accept then
    if match_row.status <> 'scheduled' or match_row.started_at is not null then
      raise exception using errcode = '22023', message = 'MATCH_NOT_RESCHEDULABLE';
    end if;
    -- Re-validate at approval time: availability may have changed since the ask.
    perform public.assert_match_slot(
      match_row.home_team_id, match_row.away_team_id, request_row.proposed_scheduled_at,
      match_row.duration_minutes, match_row.overs, null, match_row.id
    );
    update public.matches
    set scheduled_at = request_row.proposed_scheduled_at,
        updated_at = now()
    where id = match_row.id;
  end if;

  update public.match_reschedule_requests
  set status = case when p_accept then 'accepted' else 'declined' end,
      responded_by = auth.uid(),
      responded_at = now(),
      updated_at = now()
  where id = request_row.id;

  select name into requester_team_name from public.teams where id = request_row.requester_team_id;
  insert into public.notifications(user_id, title, body)
  values (
    request_row.requested_by,
    case when p_accept then 'Reschedule accepted' else 'Reschedule declined' end,
    case when p_accept
      then 'Your match was rescheduled to ' || to_char(request_row.proposed_scheduled_at at time zone 'Asia/Kolkata', 'DD Mon YYYY, HH12:MI AM') || ' IST.'
      else 'The opponent declined the new date. The original match date is unchanged.'
    end
  );

  return jsonb_build_object(
    'status', case when p_accept then 'accepted' else 'declined' end,
    'match_id', match_row.id,
    'scheduled_at', case when p_accept then request_row.proposed_scheduled_at else match_row.scheduled_at end
  );
end;
$$;

revoke all on function public.respond_to_match_reschedule(uuid, boolean) from public, anon;
grant execute on function public.respond_to_match_reschedule(uuid, boolean) to authenticated;

-- Date-aware Start Match: only on the approved match date, inside the match
-- time window, with both teams available. Replaces the previous wrapper.
create or replace function public.start_match_scoreboard_with_start(
  p_match_id uuid,
  p_overs_limit integer,
  p_xi_size integer,
  p_first_batting_team_id uuid,
  p_home_xi text[],
  p_away_xi text[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  match_row public.matches%rowtype;
  start_result jsonb;
  started timestamptz;
  home_available boolean;
  away_available boolean;
begin
  select * into match_row from public.matches where id = p_match_id;
  if not found then
    raise exception using errcode = 'P0002', message = 'MATCH_NOT_FOUND';
  end if;
  if (match_row.scheduled_at at time zone 'Asia/Kolkata')::date
     <> (now() at time zone 'Asia/Kolkata')::date then
    raise exception using errcode = '22023', message = 'SCOREBOARD_OUTSIDE_MATCH_DATE';
  end if;
  if now() < match_row.scheduled_at - interval '2 hours'
     or now() > match_row.scheduled_at + make_interval(mins => match_row.duration_minutes) + interval '2 hours' then
    raise exception using errcode = '22023', message = 'SCOREBOARD_OUTSIDE_MATCH_WINDOW';
  end if;
  select available into home_available from public.teams where id = match_row.home_team_id;
  select available into away_available from public.teams where id = match_row.away_team_id;
  if home_available is distinct from true or away_available is distinct from true then
    raise exception using errcode = '42501', message = 'TEAM_UNAVAILABLE_FOR_SCOREBOARD';
  end if;
  start_result := public.start_match_scoreboard(
    p_match_id, p_overs_limit, p_xi_size, p_first_batting_team_id, p_home_xi, p_away_xi
  );
  update public.matches
  set started_at = coalesce(started_at, now()),
      updated_at = now()
  where id = p_match_id
  returning started_at into started;
  return start_result || jsonb_build_object('started_at', started);
end;
$$;

revoke all on function public.start_match_scoreboard_with_start(uuid,integer,integer,uuid,text[],text[]) from public, anon;
grant execute on function public.start_match_scoreboard_with_start(uuid,integer,integer,uuid,text[],text[]) to authenticated;
