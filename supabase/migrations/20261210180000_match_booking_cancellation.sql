alter table public.match_requests
  add column if not exists duration_minutes smallint,
  add column if not exists overs smallint,
  add column if not exists playing_xi_size smallint;

update public.match_requests
set overs = case
      when lower(coalesce(format, '')) = 'odi' then 50
      when lower(coalesce(format, '')) = 'test cricket' then 90
      else 20
    end
where overs is null;

update public.match_requests
set duration_minutes = ((30 + (3 * overs) + 14) / 15) * 15
where duration_minutes is null;

update public.match_requests
set playing_xi_size = 11
where playing_xi_size is null;

alter table public.match_requests
  alter column overs set default 20,
  alter column overs set not null,
  alter column duration_minutes set not null,
  alter column playing_xi_size set default 11,
  alter column playing_xi_size set not null;

alter table public.matches
  add column if not exists match_request_id uuid references public.match_requests(id) on delete set null,
  add column if not exists duration_minutes smallint,
  add column if not exists overs smallint,
  add column if not exists playing_xi_size smallint,
  add column if not exists cancelled_by_team_id uuid references public.teams(id) on delete set null,
  add column if not exists cancelled_at timestamptz;

update public.matches
set overs = case
      when lower(coalesce(format, '')) = 'odi' then 50
      when lower(coalesce(format, '')) = 'test cricket' then 90
      else 20
    end
where overs is null;

update public.matches
set duration_minutes = ((30 + (3 * overs) + 14) / 15) * 15
where duration_minutes is null;

update public.matches
set playing_xi_size = 11
where playing_xi_size is null;

alter table public.matches
  alter column duration_minutes set default 90,
  alter column duration_minutes set not null,
  alter column overs set default 20,
  alter column overs set not null,
  alter column playing_xi_size set default 11,
  alter column playing_xi_size set not null;

create unique index if not exists matches_match_request_uidx
  on public.matches(match_request_id)
  where match_request_id is not null;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'match_requests_duration_positive') then
    alter table public.match_requests
      add constraint match_requests_duration_positive check (duration_minutes between 15 and 900);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'match_requests_overs_range') then
    alter table public.match_requests
      add constraint match_requests_overs_range check (overs between 1 and 100);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'match_requests_xi_range') then
    alter table public.match_requests
      add constraint match_requests_xi_range check (playing_xi_size between 2 and 15);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'matches_duration_positive') then
    alter table public.matches
      add constraint matches_duration_positive check (duration_minutes between 15 and 900);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'matches_overs_range') then
    alter table public.matches
      add constraint matches_overs_range check (overs between 1 and 100);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'matches_xi_range') then
    alter table public.matches
      add constraint matches_xi_range check (playing_xi_size between 2 and 15);
  end if;
end;
$$;

create table if not exists public.team_cooldowns (
  team_id uuid primary key references public.teams(id) on delete cascade,
  owner_id uuid not null references auth.users(id) on delete cascade,
  match_id uuid references public.matches(id) on delete set null,
  reason text not null,
  started_at timestamptz not null default now(),
  expires_at timestamptz not null,
  updated_at timestamptz not null default now(),
  check (expires_at > started_at)
);

create index if not exists team_cooldowns_owner_expiry_idx
  on public.team_cooldowns(owner_id, expires_at desc);

alter table public.team_cooldowns enable row level security;
grant select on public.team_cooldowns to authenticated;
revoke insert, update, delete on public.team_cooldowns from authenticated;

drop policy if exists team_cooldowns_read_owner on public.team_cooldowns;
create policy team_cooldowns_read_owner
  on public.team_cooldowns for select to authenticated
  using (owner_id = (select auth.uid()));

create table if not exists public.match_cancellation_requests (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null references public.matches(id) on delete cascade,
  requester_team_id uuid not null references public.teams(id) on delete cascade,
  requested_by uuid not null references auth.users(id) on delete cascade,
  reason text not null check (reason in (
    'transportation', 'insufficient_players', 'bat_unavailable',
    'ball_unavailable', 'ground_problems', 'other'
  )),
  other_reason text,
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected', 'expired')),
  responded_by uuid references auth.users(id) on delete set null,
  response_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  responded_at timestamptz,
  check (reason <> 'other' or nullif(btrim(other_reason), '') is not null)
);

create unique index if not exists match_cancellation_one_pending_per_match_uidx
  on public.match_cancellation_requests(match_id)
  where status = 'pending';

create index if not exists match_cancellation_requests_created_idx
  on public.match_cancellation_requests(created_at desc);

alter table public.match_cancellation_requests enable row level security;
grant select on public.match_cancellation_requests to authenticated;
revoke insert, update, delete on public.match_cancellation_requests from authenticated;

drop policy if exists match_cancellation_requests_read_participants on public.match_cancellation_requests;
create policy match_cancellation_requests_read_participants
  on public.match_cancellation_requests for select to authenticated
  using (
    exists (
      select 1
      from public.matches as match
      join public.teams as home on home.id = match.home_team_id
      join public.teams as away on away.id = match.away_team_id
      where match.id = match_id
        and (home.owner_id = (select auth.uid()) or away.owner_id = (select auth.uid()))
    )
  );

create or replace function public.expire_overdue_match_cancellations()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  cancellation_row record;
  requester_owner uuid;
  opponent_owner uuid;
  expired_count integer := 0;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  for cancellation_row in
    select request.id, request.match_id, request.requester_team_id,
           match.home_team_id, match.away_team_id
    from public.match_cancellation_requests as request
    join public.matches as match on match.id = request.match_id
    join public.teams as home on home.id = match.home_team_id
    join public.teams as away on away.id = match.away_team_id
    where request.status = 'pending'
      and now() >= match.scheduled_at - interval '30 minutes'
      and (home.owner_id = auth.uid() or away.owner_id = auth.uid())
    for update of request skip locked
  loop
    update public.match_cancellation_requests
    set status = 'expired', responded_at = now(), updated_at = now()
    where id = cancellation_row.id;

    select owner_id into requester_owner
    from public.teams
    where id = cancellation_row.requester_team_id;
    select owner_id into opponent_owner
    from public.teams
    where id = case
      when cancellation_row.requester_team_id = cancellation_row.home_team_id
        then cancellation_row.away_team_id
      else cancellation_row.home_team_id
    end;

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
    expired_count := expired_count + 1;
  end loop;

  return expired_count;
end;
$$;

revoke all on function public.expire_overdue_match_cancellations() from public, anon;
grant execute on function public.expire_overdue_match_cancellations() to authenticated;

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
  if p_duration_minutes <> expected_duration then
    raise exception using errcode = '22023', message = 'MATCH_DURATION_DOES_NOT_MATCH_OVERS';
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
    select 1 from public.team_cooldowns as cooldown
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

revoke all on function public.assert_match_slot(uuid, uuid, timestamptz, integer, integer, uuid, uuid)
  from public, anon, authenticated;

create or replace function public.validate_match_request_schedule()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_owner uuid;
  target_owner uuid;
  target_available boolean;
  source_dates date[];
  target_dates date[];
  match_date date;
begin
  if new.status <> 'pending' or new.proposed_at is null then
    raise exception using errcode = '22023', message = 'MATCH_REQUEST_REQUIRES_A_PENDING_SCHEDULE';
  end if;

  select owner_id, available_dates into source_owner, source_dates from public.teams
  where id = new.source_team_id and archived_at is null;
  select owner_id, available, available_dates into target_owner, target_available, target_dates from public.teams
  where id = new.target_team_id and archived_at is null;

  if source_owner is null or target_owner is null
     or source_owner <> new.created_by
     or source_owner = target_owner
     or target_available is distinct from true then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_TEAM_ACCESS_DENIED';
  end if;
  if auth.uid() is not null and auth.uid() <> new.created_by then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_CREATOR_MISMATCH';
  end if;

  if new.overs < 1 or new.overs > 100
     or new.playing_xi_size < 2 or new.playing_xi_size > 15 then
    raise exception using errcode = '22023', message = 'INVALID_MATCH_CONFIGURATION';
  end if;

  match_date := (new.proposed_at at time zone 'Asia/Kolkata')::date;
  if (cardinality(source_dates) > 0 and not (match_date = any(source_dates)))
     or (cardinality(target_dates) > 0 and not (match_date = any(target_dates))) then
    raise exception using errcode = '22023', message = 'MATCH_DATE_NOT_AVAILABLE_FOR_BOTH_TEAMS';
  end if;

  perform public.assert_match_slot(
    new.source_team_id, new.target_team_id, new.proposed_at,
    new.duration_minutes, new.overs
  );
  return new;
end;
$$;

revoke all on function public.validate_match_request_schedule() from public, anon, authenticated;

drop trigger if exists match_requests_validate_schedule on public.match_requests;
create trigger match_requests_validate_schedule
  before insert on public.match_requests
  for each row execute function public.validate_match_request_schedule();

create or replace function public.validate_match_from_request()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_row public.match_requests%rowtype;
  home_owner uuid;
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
  return new;
end;
$$;

revoke all on function public.validate_match_from_request() from public, anon, authenticated;

drop trigger if exists matches_validate_request_slot on public.matches;
create trigger matches_validate_request_slot
  before insert on public.matches
  for each row execute function public.validate_match_from_request();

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
  new_match_id uuid;
  conversation_owner uuid;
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

  select * into home_team from public.teams
  where id = request_row.target_team_id and owner_id = auth.uid() and archived_at is null;
  if not found then
    raise exception using errcode = '42501', message = 'ONLY_TARGET_TEAM_OWNER_CAN_RESPOND';
  end if;

  select * into away_team from public.teams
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

  perform public.assert_match_slot(
    home_team.id, away_team.id, request_row.proposed_at,
    request_row.duration_minutes, request_row.overs,
    request_row.id
  );

  update public.match_requests
  set status = 'accepted', updated_at = now()
  where id = request_row.id;

  insert into public.matches (
    created_by, home_team_id, away_team_id, match_request_id,
    scheduled_at, duration_minutes, overs, playing_xi_size,
    venue, status, format, match_type
  )
  values (
    auth.uid(), home_team.id, away_team.id, request_row.id,
    request_row.proposed_at, request_row.duration_minutes, request_row.overs,
    request_row.playing_xi_size, request_row.venue, 'scheduled',
    request_row.format, request_row.match_type
  )
  returning id into new_match_id;

  conversation_owner := auth.uid();
  insert into public.chat_conversations (
    owner_id, team_id, partner_team_id, title
  )
  values (
    conversation_owner, away_team.id, home_team.id,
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

create or replace function public.ensure_match_conversation(p_request_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_row public.match_requests%rowtype;
  source_team public.teams%rowtype;
  target_team public.teams%rowtype;
  conversation_id uuid;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  select * into request_row
  from public.match_requests
  where id = p_request_id and status = 'accepted';
  if not found then
    raise exception using errcode = '42501', message = 'ACCEPTED_MATCH_REQUEST_REQUIRED';
  end if;

  select * into source_team from public.teams
  where id = request_row.source_team_id and archived_at is null;
  select * into target_team from public.teams
  where id = request_row.target_team_id and archived_at is null;
  if source_team.id is null or target_team.id is null
     or auth.uid() not in (source_team.owner_id, target_team.owner_id) then
    raise exception using errcode = '42501', message = 'MATCH_TEAM_ACCESS_DENIED';
  end if;

  insert into public.chat_conversations(owner_id, team_id, partner_team_id, title)
  values (
    auth.uid(),
    source_team.id,
    target_team.id,
    concat(source_team.name, ' / ', target_team.name, ' match chat')
  )
  on conflict (team_id, partner_team_id)
    where team_id is not null and partner_team_id is not null
    do nothing;

  select id into conversation_id
  from public.chat_conversations
  where team_id = source_team.id and partner_team_id = target_team.id;
  return conversation_id;
end;
$$;

revoke all on function public.ensure_match_conversation(uuid) from public, anon;
grant execute on function public.ensure_match_conversation(uuid) to authenticated;

create or replace function public.request_match_cancellation(
  p_match_id uuid,
  p_requester_team_id uuid,
  p_reason text,
  p_other_reason text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  match_row public.matches%rowtype;
  opponent_owner uuid;
  requester_owner uuid;
  request_id uuid;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  select * into match_row
  from public.matches
  where id = p_match_id and status = 'scheduled'
  for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'MATCH_NOT_CANCELLABLE';
  end if;

  if now() >= match_row.scheduled_at - interval '30 minutes' then
    raise exception using errcode = 'P0001', message = 'CANCELLATION_DEADLINE_PASSED';
  end if;

  select owner_id into requester_owner
  from public.teams
  where id = p_requester_team_id and archived_at is null;
  if requester_owner is distinct from auth.uid()
     or p_requester_team_id not in (match_row.home_team_id, match_row.away_team_id) then
    raise exception using errcode = '42501', message = 'ONLY_MATCH_TEAM_OWNER_CAN_REQUEST_CANCELLATION';
  end if;

  if p_reason not in (
    'transportation', 'insufficient_players', 'bat_unavailable',
    'ball_unavailable', 'ground_problems', 'other'
  ) or (p_reason = 'other' and nullif(btrim(p_other_reason), '') is null) then
    raise exception using errcode = '22023', message = 'INVALID_CANCELLATION_REASON';
  end if;

  insert into public.match_cancellation_requests (
    match_id, requester_team_id, requested_by, reason, other_reason
  )
  values (
    match_row.id, p_requester_team_id, auth.uid(), p_reason,
    case when p_reason = 'other' then btrim(p_other_reason) else null end
  )
  returning id into request_id;

  select owner_id into opponent_owner from public.teams
  where id = case
    when p_requester_team_id = match_row.home_team_id then match_row.away_team_id
    else match_row.home_team_id
  end;
  if opponent_owner is not null and opponent_owner <> auth.uid() then
    insert into public.notifications(user_id, title, body)
    values (
      opponent_owner,
      'Match cancellation approval requested',
      'The other team requested cancellation. Review the match details before approving or rejecting.'
    );
  end if;

  return request_id;
end;
$$;

revoke all on function public.request_match_cancellation(uuid, uuid, text, text) from public, anon;
grant execute on function public.request_match_cancellation(uuid, uuid, text, text) to authenticated;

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

revoke insert, update, delete on public.matches from authenticated;
revoke update, delete on public.match_requests from authenticated;
grant select, insert on public.match_requests to authenticated;
revoke insert on public.chat_conversations from authenticated;

do $$
declare
  table_name text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach table_name in array array['match_cancellation_requests', 'team_cooldowns']
    loop
      if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = table_name
      ) then
        execute format('alter publication supabase_realtime add table public.%I', table_name);
      end if;
    end loop;
  end if;
end;
$$;
