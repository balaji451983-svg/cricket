-- One-time match renewal (permanent, per match) + persistent reminder state.
-- The existing match_reschedule_requests table already models the two-team
-- approval workflow, so it is extended rather than duplicated.

-- A match can be renewed at most once, ever (accepted or rejected).
create unique index if not exists match_reschedule_requests_one_per_match
  on public.match_reschedule_requests(match_id);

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
  if now() <= match_row.scheduled_at then
    raise exception using errcode = '22023', message = 'MATCH_NOT_EXPIRED';
  end if;
  if p_proposed_at is null or p_proposed_at <= now() then
    raise exception using errcode = '22023', message = 'INVALID_RESCHEDULE_DATE';
  end if;
  if p_proposed_at > match_row.scheduled_at + interval '1 year' then
    raise exception using errcode = '22023', message = 'RENEWAL_BEYOND_ONE_YEAR';
  end if;
  if exists (select 1 from public.match_reschedule_requests where match_id = p_match_id) then
    raise exception using errcode = '23505', message = 'RENEWAL_ALREADY_USED';
  end if;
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
    'Match renewal request',
    requester_team_name || ' requested to renew your match: '
      || to_char(match_row.scheduled_at at time zone 'Asia/Kolkata', 'DD Mon YYYY, HH12:MI AM')
      || ' -> ' || to_char(p_proposed_at at time zone 'Asia/Kolkata', 'DD Mon YYYY, HH12:MI AM')
      || ' IST. Open Live Scoreboard to accept or reject.'
  );
  return jsonb_build_object('request_id', request_id, 'status', 'pending', 'proposed_at', p_proposed_at);
end;
$$;

revoke all on function public.request_match_reschedule(uuid, timestamptz) from public, anon;
grant execute on function public.request_match_reschedule(uuid, timestamptz) to authenticated;

-- Persistent, per-user reminder state so the 3-hour interval and dismissal
-- survive refreshes and reopening the app.
create table if not exists public.match_reminders (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null references public.matches(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  last_shown_at timestamptz,
  dismissed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (match_id, user_id)
);
create index if not exists match_reminders_user_idx on public.match_reminders(user_id, last_shown_at desc);

alter table public.match_reminders enable row level security;
grant select, insert, update on public.match_reminders to authenticated;
revoke delete on public.match_reminders from authenticated;

drop policy if exists match_reminders_read_own on public.match_reminders;
create policy match_reminders_read_own on public.match_reminders
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists match_reminders_insert_own on public.match_reminders;
create policy match_reminders_insert_own on public.match_reminders
  for insert to authenticated with check (
    user_id = (select auth.uid())
    and exists (
      select 1 from public.matches as match
      join public.teams as home on home.id = match.home_team_id
      join public.teams as away on away.id = match.away_team_id
      where match.id = match_reminders.match_id
        and (home.owner_id = (select auth.uid()) or away.owner_id = (select auth.uid()))
    )
  );

drop policy if exists match_reminders_update_own on public.match_reminders;
create policy match_reminders_update_own on public.match_reminders
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));
