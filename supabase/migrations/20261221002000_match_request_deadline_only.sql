-- Match request deadline support only.
--
-- This is intentionally separated from 20261219230000_lifecycle_completion.sql:
-- it does not create or schedule any match-pruning job, delete match data, or
-- backfill/update matches. Existing requests are backfilled to created_at + 24h.

begin;

alter table public.match_requests
  add column if not exists respond_by timestamptz;

update public.match_requests
set respond_by = created_at + interval '24 hours'
where respond_by is null;

alter table public.match_requests
  alter column respond_by set default (now() + interval '24 hours'),
  alter column respond_by set not null;

comment on column public.match_requests.respond_by is
  'Immutable 24-hour response deadline, calculated from created_at.';

alter table public.match_requests
  drop constraint if exists match_requests_status_check;

alter table public.match_requests
  add constraint match_requests_status_check
  check (status in ('pending', 'accepted', 'rejected', 'cancelled', 'expired')) not valid;

alter table public.match_requests
  validate constraint match_requests_status_check;

create or replace function public.match_requests_set_respond_by()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.respond_by := coalesce(new.created_at, now()) + interval '24 hours';
  else
    -- Do not let clients extend or shorten a request's deadline by updating it.
    new.created_at := old.created_at;
    new.respond_by := coalesce(old.respond_by, old.created_at + interval '24 hours');
  end if;
  return new;
end;
$$;

revoke all on function public.match_requests_set_respond_by() from public, anon, authenticated;

drop trigger if exists match_requests_00_set_respond_by on public.match_requests;
create trigger match_requests_00_set_respond_by
  before insert or update on public.match_requests
  for each row execute function public.match_requests_set_respond_by();

create or replace function public.match_requests_enforce_respond_by()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.status = 'pending' and new.status = 'accepted'
     and now() > coalesce(old.respond_by, old.created_at + interval '24 hours') then
    raise exception using errcode = '22023', message = 'MATCH_REQUEST_EXPIRED';
  end if;

  if old.status = 'pending' and new.status = 'expired'
     and now() <= coalesce(old.respond_by, old.created_at + interval '24 hours') then
    raise exception using errcode = '22023', message = 'MATCH_REQUEST_NOT_EXPIRED';
  end if;

  return new;
end;
$$;

revoke all on function public.match_requests_enforce_respond_by() from public, anon, authenticated;

drop trigger if exists match_requests_10_enforce_respond_by on public.match_requests;
create trigger match_requests_10_enforce_respond_by
  before update on public.match_requests
  for each row execute function public.match_requests_enforce_respond_by();

-- Permit the system to persist an actually expired status even when the
-- request creator is now restricted. All other updates retain the existing
-- account-active enforcement and insert cooldown behavior.
create or replace function public.enforce_match_request_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_enabled boolean := true;
  v_seconds bigint := 60;
  v_last timestamptz;
begin
  if tg_op = 'UPDATE'
     and old.status = 'pending'
     and new.status = 'expired'
     and now() > coalesce(old.respond_by, old.created_at + interval '24 hours') then
    return new;
  end if;

  perform public.assert_account_active(new.created_by);
  if tg_op = 'INSERT' then
    select enabled, duration_seconds into v_enabled, v_seconds
    from public.cooldown_settings where key = 'match_request';
    if coalesce(v_enabled, true) then
      select max(created_at) into v_last
      from public.match_requests where created_by = new.created_by;
      if v_last is not null and now() < v_last + make_interval(secs => coalesce(v_seconds, 60)) then
        raise exception using errcode = 'P0001',
          message = 'MATCH_REQUEST_COOLDOWN:' || greatest(1, ceil(extract(epoch from (v_last + make_interval(secs => coalesce(v_seconds, 60)) - now()))))::integer;
      end if;
    end if;
  end if;
  return new;
end;
$$;

-- A participant may edit permitted request details under RLS, but every status
-- transition must go through the locked, authorized response RPC below.
create or replace function public.match_requests_require_response_rpc()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.status is distinct from new.status
     and coalesce(current_setting('app.match_request_status_rpc', true), '') <> 'on' then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_STATUS_REQUIRES_RPC';
  end if;
  return new;
end;
$$;

revoke all on function public.match_requests_require_response_rpc() from public, anon, authenticated;

drop trigger if exists match_requests_20_require_response_rpc on public.match_requests;
create trigger match_requests_20_require_response_rpc
  before update of status on public.match_requests
  for each row execute function public.match_requests_require_response_rpc();

-- Idempotently persist expired statuses only for match requests involving the
-- authenticated user's own teams. This is invoked during account-state loading;
-- it is intentionally not scheduled and never deletes request or match rows.
create or replace function public.expire_my_stale_match_requests()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  expired_count integer := 0;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  perform set_config('app.match_request_status_rpc', 'on', true);
  update public.match_requests request
  set status = 'expired', updated_at = now()
  where request.status = 'pending'
    and coalesce(request.respond_by, request.created_at + interval '24 hours') < now()
    and exists (
      select 1
      from public.teams team
      where team.owner_id = auth.uid()
        and team.id in (request.source_team_id, request.target_team_id)
    );
  get diagnostics expired_count = row_count;
  return expired_count;
end;
$$;

revoke all on function public.expire_my_stale_match_requests() from public, anon;
grant execute on function public.expire_my_stale_match_requests() to authenticated;

-- Keep the existing date-only acceptance/availability behavior. Expiration is
-- checked after target-team authorization and is returned (rather than raised)
-- so the status update commits instead of being rolled back with an exception.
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
  new_match_id uuid;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  select * into request_row
  from public.match_requests
  where id = p_request_id
  for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'MATCH_REQUEST_NOT_FOUND';
  end if;

  select * into home_team
  from public.teams
  where id = request_row.target_team_id
    and owner_id = auth.uid()
    and archived_at is null;
  if not found then
    raise exception using errcode = '42501', message = 'ONLY_TARGET_TEAM_OWNER_CAN_RESPOND';
  end if;

  if request_row.status = 'expired' then
    return jsonb_build_object('status', 'expired');
  end if;
  if request_row.status <> 'pending' then
    raise exception using errcode = 'P0002', message = 'MATCH_REQUEST_NOT_PENDING';
  end if;

  select * into away_team
  from public.teams
  where id = request_row.source_team_id
    and archived_at is null;
  if not found then
    raise exception using errcode = 'P0002', message = 'REQUEST_SOURCE_TEAM_UNAVAILABLE';
  end if;

  if now() > coalesce(request_row.respond_by, request_row.created_at + interval '24 hours') then
    perform set_config('app.match_request_status_rpc', 'on', true);
    update public.match_requests
    set status = 'expired', updated_at = now()
    where id = request_row.id;
    return jsonb_build_object('status', 'expired');
  end if;

  if not p_accept then
    perform set_config('app.match_request_status_rpc', 'on', true);
    update public.match_requests
    set status = 'rejected', updated_at = now()
    where id = request_row.id;
    return jsonb_build_object('status', 'rejected');
  end if;

  request_date := coalesce(
    request_row.proposed_date,
    (request_row.proposed_at at time zone 'Asia/Kolkata')::date
  );
  perform public.assert_match_date(home_team.id, away_team.id, request_date);

  perform set_config('app.match_request_status_rpc', 'on', true);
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

notify pgrst, 'reload schema';

commit;
