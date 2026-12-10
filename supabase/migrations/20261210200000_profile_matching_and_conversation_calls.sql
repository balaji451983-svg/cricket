alter table public.profiles
  add column if not exists age smallint,
  add column if not exists preferred_opponent_min_age smallint,
  add column if not exists preferred_opponent_max_age smallint;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'profiles_age_range_check'
      and conrelid = 'public.profiles'::regclass
  ) then
    alter table public.profiles
      add constraint profiles_age_range_check
      check (age is null or age between 1 and 120);
  end if;
  if not exists (
    select 1 from pg_constraint
    where conname = 'profiles_preferred_opponent_min_age_check'
      and conrelid = 'public.profiles'::regclass
  ) then
    alter table public.profiles
      add constraint profiles_preferred_opponent_min_age_check
      check (preferred_opponent_min_age is null or preferred_opponent_min_age between 1 and 120);
  end if;
  if not exists (
    select 1 from pg_constraint
    where conname = 'profiles_preferred_opponent_max_age_check'
      and conrelid = 'public.profiles'::regclass
  ) then
    alter table public.profiles
      add constraint profiles_preferred_opponent_max_age_check
      check (preferred_opponent_max_age is null or preferred_opponent_max_age between 1 and 120);
  end if;
  if not exists (
    select 1 from pg_constraint
    where conname = 'profiles_preferred_opponent_age_order_check'
      and conrelid = 'public.profiles'::regclass
  ) then
    alter table public.profiles
      add constraint profiles_preferred_opponent_age_order_check
      check (
        preferred_opponent_min_age is null
        or preferred_opponent_max_age is null
        or preferred_opponent_min_age <= preferred_opponent_max_age
      );
  end if;
end;
$$;

create table if not exists public.chat_call_requests (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.chat_conversations(id) on delete cascade,
  requested_by uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending', 'accepted', 'rejected')),
  created_at timestamptz not null default now(),
  responded_at timestamptz,
  check (requested_by <> recipient_id)
);

create index if not exists chat_call_requests_conversation_created_idx
  on public.chat_call_requests(conversation_id, created_at desc);
create unique index if not exists chat_call_requests_one_pending_per_conversation_idx
  on public.chat_call_requests(conversation_id)
  where status = 'pending';

alter table public.chat_call_requests enable row level security;
grant select on public.chat_call_requests to authenticated;
revoke insert, update, delete on public.chat_call_requests from authenticated;

drop policy if exists chat_call_requests_read_participant on public.chat_call_requests;
create policy chat_call_requests_read_participant
  on public.chat_call_requests for select to authenticated
  using (requested_by = (select auth.uid()) or recipient_id = (select auth.uid()));

create table if not exists public.chat_conversation_reads (
  conversation_id uuid not null references public.chat_conversations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  last_read_at timestamptz not null default now(),
  primary key (conversation_id, user_id)
);

alter table public.chat_conversation_reads enable row level security;
grant select, insert, update on public.chat_conversation_reads to authenticated;
revoke delete on public.chat_conversation_reads from authenticated;

drop policy if exists chat_conversation_reads_select_participant on public.chat_conversation_reads;
create policy chat_conversation_reads_select_participant
  on public.chat_conversation_reads for select to authenticated
  using (
    user_id = (select auth.uid())
    and exists (
      select 1
      from public.chat_conversations as conversation
      where conversation.id = chat_conversation_reads.conversation_id
        and (
          conversation.owner_id = (select auth.uid())
          or exists (
            select 1 from public.teams as team
            where team.id in (conversation.team_id, conversation.partner_team_id)
              and team.owner_id = (select auth.uid())
          )
          or exists (
            select 1 from public.team_members as member
            where member.team_id in (conversation.team_id, conversation.partner_team_id)
              and member.user_id = (select auth.uid())
          )
        )
    )
  );

drop policy if exists chat_conversation_reads_insert_participant on public.chat_conversation_reads;
create policy chat_conversation_reads_insert_participant
  on public.chat_conversation_reads for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and exists (
      select 1
      from public.chat_conversations as conversation
      where conversation.id = chat_conversation_reads.conversation_id
        and (
          conversation.owner_id = (select auth.uid())
          or exists (
            select 1 from public.teams as team
            where team.id in (conversation.team_id, conversation.partner_team_id)
              and team.owner_id = (select auth.uid())
          )
          or exists (
            select 1 from public.team_members as member
            where member.team_id in (conversation.team_id, conversation.partner_team_id)
              and member.user_id = (select auth.uid())
          )
        )
    )
  );

drop policy if exists chat_conversation_reads_update_participant on public.chat_conversation_reads;
create policy chat_conversation_reads_update_participant
  on public.chat_conversation_reads for update to authenticated
  using (
    user_id = (select auth.uid())
    and exists (
      select 1
      from public.chat_conversations as conversation
      where conversation.id = chat_conversation_reads.conversation_id
        and (
          conversation.owner_id = (select auth.uid())
          or exists (
            select 1 from public.teams as team
            where team.id in (conversation.team_id, conversation.partner_team_id)
              and team.owner_id = (select auth.uid())
          )
          or exists (
            select 1 from public.team_members as member
            where member.team_id in (conversation.team_id, conversation.partner_team_id)
              and member.user_id = (select auth.uid())
          )
        )
    )
  )
  with check (
    user_id = (select auth.uid())
    and exists (
      select 1
      from public.chat_conversations as conversation
      where conversation.id = chat_conversation_reads.conversation_id
        and (
          conversation.owner_id = (select auth.uid())
          or exists (
            select 1 from public.teams as team
            where team.id in (conversation.team_id, conversation.partner_team_id)
              and team.owner_id = (select auth.uid())
          )
          or exists (
            select 1 from public.team_members as member
            where member.team_id in (conversation.team_id, conversation.partner_team_id)
              and member.user_id = (select auth.uid())
          )
        )
    )
  );

create or replace function public.lock_team_cooldown_owner()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform pg_advisory_xact_lock(
    hashtextextended('match-cooldown:' || new.owner_id::text, 0)
  );
  return new;
end;
$$;

revoke all on function public.lock_team_cooldown_owner() from public, anon, authenticated;

drop trigger if exists team_cooldowns_lock_owner on public.team_cooldowns;
create trigger team_cooldowns_lock_owner
  before insert or update on public.team_cooldowns
  for each row execute function public.lock_team_cooldown_owner();

create or replace function public.send_chat_call_request(p_conversation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  conversation_row public.chat_conversations%rowtype;
  source_owner uuid;
  target_owner uuid;
  source_name text;
  target_name text;
  recipient_id uuid;
  requester_name text;
  call_request_id uuid;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  select * into conversation_row
  from public.chat_conversations
  where id = p_conversation_id;
  if not found then
    raise exception using errcode = 'P0002', message = 'TEAM_CONVERSATION_NOT_FOUND';
  end if;

  select source.owner_id, target.owner_id, source.name, target.name
  into source_owner, target_owner, source_name, target_name
  from public.teams as source
  join public.teams as target on target.id = conversation_row.partner_team_id
  where source.id = conversation_row.team_id
    and source.archived_at is null
    and target.archived_at is null;

  if source_owner is null or target_owner is null
     or auth.uid() not in (source_owner, target_owner)
     or not exists (
       select 1 from public.match_requests as request
       where request.status = 'accepted'
         and request.source_team_id = conversation_row.team_id
         and request.target_team_id = conversation_row.partner_team_id
     ) then
    raise exception using errcode = '42501', message = 'ACCEPTED_MATCH_CONVERSATION_REQUIRED';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('call-request:' || conversation_row.id::text, 0)
  );
  recipient_id := case when auth.uid() = source_owner then target_owner else source_owner end;
  requester_name := case when auth.uid() = source_owner then source_name else target_name end;

  if exists (
    select 1 from public.chat_call_requests as request
    where request.conversation_id = conversation_row.id
      and request.status = 'pending'
  ) then
    raise exception using errcode = 'P0001', message = 'CALL_REQUEST_ALREADY_PENDING';
  end if;

  insert into public.chat_call_requests(conversation_id, requested_by, recipient_id)
  values (conversation_row.id, auth.uid(), recipient_id)
  returning id into call_request_id;

  insert into public.notifications(user_id, title, body)
  values (
    recipient_id,
    'Incoming call request',
    concat(coalesce(requester_name, 'A team'), ' requested a call in your team conversation.')
  );

  return jsonb_build_object('id', call_request_id, 'status', 'pending');
end;
$$;

revoke all on function public.send_chat_call_request(uuid) from public, anon;
grant execute on function public.send_chat_call_request(uuid) to authenticated;

create or replace function public.respond_to_chat_call_request(
  p_call_request_id uuid,
  p_accept boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_row public.chat_call_requests%rowtype;
  response_status text;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;
  if p_accept is null then
    raise exception using errcode = '22023', message = 'CALL_REQUEST_RESPONSE_REQUIRED';
  end if;

  select * into request_row
  from public.chat_call_requests
  where id = p_call_request_id
  for update;
  if not found or request_row.status <> 'pending' then
    raise exception using errcode = 'P0002', message = 'CALL_REQUEST_NOT_PENDING';
  end if;
  if request_row.recipient_id <> auth.uid() then
    raise exception using errcode = '42501', message = 'ONLY_CALL_REQUEST_RECIPIENT_CAN_RESPOND';
  end if;

  response_status := case when p_accept then 'accepted' else 'rejected' end;
  update public.chat_call_requests
  set status = response_status, responded_at = now()
  where id = request_row.id;

  insert into public.notifications(user_id, title, body)
  values (
    request_row.requested_by,
    case when p_accept then 'Call request accepted' else 'Call request declined' end,
    case when p_accept
      then 'Your call request was accepted. Coordinate the call with the other team.'
      else 'Your call request was declined.'
    end
  );

  return jsonb_build_object('id', request_row.id, 'status', response_status);
end;
$$;

revoke all on function public.respond_to_chat_call_request(uuid, boolean) from public, anon;
grant execute on function public.respond_to_chat_call_request(uuid, boolean) to authenticated;

create or replace function public.match_age_preferences_allow(
  p_home_owner_id uuid,
  p_away_owner_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  home_age smallint;
  home_min_age smallint;
  home_max_age smallint;
  away_age smallint;
  away_min_age smallint;
  away_max_age smallint;
begin
  if p_home_owner_id is null or p_away_owner_id is null
     or p_home_owner_id = p_away_owner_id then
    return false;
  end if;

  select age, preferred_opponent_min_age, preferred_opponent_max_age
  into home_age, home_min_age, home_max_age
  from public.profiles where id = p_home_owner_id;
  select age, preferred_opponent_min_age, preferred_opponent_max_age
  into away_age, away_min_age, away_max_age
  from public.profiles where id = p_away_owner_id;

  if (home_min_age is not null or home_max_age is not null)
     and (away_age is null
       or (home_min_age is not null and away_age < home_min_age)
       or (home_max_age is not null and away_age > home_max_age)) then
    return false;
  end if;
  if (away_min_age is not null or away_max_age is not null)
     and (home_age is null
       or (away_min_age is not null and home_age < away_min_age)
       or (away_max_age is not null and home_age > away_max_age)) then
    return false;
  end if;
  return true;
end;
$$;

revoke all on function public.match_age_preferences_allow(uuid, uuid) from public, anon, authenticated;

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

  select home.owner_id, away.owner_id
  into home_owner, away_owner
  from public.teams as home
  join public.teams as away on away.id = p_away_team_id
  where home.id = p_home_team_id;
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
    end loop;
    calendar_date := calendar_date + 1;
  end loop;
end;
$$;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = 'chat_call_requests'
    ) then
      alter publication supabase_realtime add table public.chat_call_requests;
    end if;
  end if;
end;
$$;
