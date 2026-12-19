-- Complete match lifecycle: 24-hour request acceptance deadline, authoritative
-- 72-hour match expiry deadline, safe/idempotent cleanup with an execution log,
-- and pg_cron scheduling.
--
-- Why each piece is needed:
--   * match_requests had no acceptance deadline column, so the 24-hour rule
--     could only be enforced in the UI. respond_by makes it backend-authoritative.
--   * matches.expiry_deadline already exists (20261219220000) but was only
--     backfilled once; a trigger keeps it correct after every booking/renewal.
--   * the existing prune_expired_matches() deleted ALL renewal requests and ALL
--     chat conversations/notifications of the match teams. That violated the
--     "never delete unrelated conversations" rule. It is replaced here.

-- ---------------------------------------------------------------------------
-- 1. Match request 24-hour acceptance deadline.
-- ---------------------------------------------------------------------------
alter table public.match_requests
  add column if not exists respond_by timestamptz;

update public.match_requests
set respond_by = created_at + interval '24 hours'
where respond_by is null;

alter table public.match_requests
  alter column respond_by set default (now() + interval '24 hours');

-- The deadline is always exactly 24 hours from creation; it can never be
-- extended by a client update.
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
    new.respond_by := old.created_at + interval '24 hours';
  end if;
  return new;
end;
$$;

revoke all on function public.match_requests_set_respond_by() from public, anon, authenticated;

drop trigger if exists match_requests_set_respond_by on public.match_requests;
create trigger match_requests_set_respond_by
  before insert or update on public.match_requests
  for each row execute function public.match_requests_set_respond_by();

-- Allow the 'expired' terminal status.
alter table public.match_requests drop constraint if exists match_requests_status_check;
alter table public.match_requests
  add constraint match_requests_status_check
  check (status in ('pending', 'accepted', 'rejected', 'cancelled', 'expired'));

-- Backend guard: a pending request can never become accepted after its
-- deadline, even through a direct REST update that bypasses the RPC.
create or replace function public.match_requests_enforce_respond_by()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.status = 'pending' and new.status = 'accepted'
     and (now() > coalesce(old.respond_by, old.created_at + interval '24 hours')) then
    raise exception using errcode = '22023', message = 'MATCH_REQUEST_EXPIRED';
  end if;
  return new;
end;
$$;

revoke all on function public.match_requests_enforce_respond_by() from public, anon, authenticated;

drop trigger if exists match_requests_enforce_respond_by on public.match_requests;
create trigger match_requests_enforce_respond_by
  before update on public.match_requests
  for each row execute function public.match_requests_enforce_respond_by();

-- respond_to_match_request: date-only validated flow plus the 24-hour check
-- inside the locked transaction. Acceptance validates the match DATE only and
-- never the start time (proposed_at may be NULL, any time whatsoever); both
-- teams agree the timing later in chat. Kept compatible with the date-only
-- acceptance migration (20261219235000) so applying this file alone never
-- regresses to time validation.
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

  if now() > coalesce(request_row.respond_by, request_row.created_at + interval '24 hours') then
    update public.match_requests
    set status = 'expired', updated_at = now()
    where id = request_row.id;
    raise exception using errcode = '22023', message = 'MATCH_REQUEST_EXPIRED';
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

-- Mark every pending request past its deadline as expired. Idempotent.
create or replace function public.expire_stale_match_requests()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  expired_count integer := 0;
begin
  update public.match_requests
  set status = 'expired', updated_at = now()
  where status = 'pending'
    and coalesce(respond_by, created_at + interval '24 hours') < now();
  get diagnostics expired_count = row_count;
  return expired_count;
end;
$$;

revoke all on function public.expire_stale_match_requests() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Authoritative 72-hour expiry deadline on matches.
--    deadline = scheduled_at + duration + 72 hours.
-- ---------------------------------------------------------------------------
create or replace function public.matches_set_expiry_deadline()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- scheduled_at is optional (a date-only match has no agreed start time yet);
  -- such a match keeps a NULL expiry and is never auto-pruned until timed.
  new.expiry_deadline := new.scheduled_at
    + make_interval(mins => coalesce(new.duration_minutes, 90))
    + interval '72 hours';
  return new;
end;
$$;

revoke all on function public.matches_set_expiry_deadline() from public, anon, authenticated;

drop trigger if exists matches_set_expiry_deadline on public.matches;
create trigger matches_set_expiry_deadline
  before insert or update of scheduled_at, duration_minutes on public.matches
  for each row execute function public.matches_set_expiry_deadline();

update public.matches m
set expiry_deadline = m.scheduled_at
  + make_interval(mins => coalesce(m.duration_minutes, 90))
  + interval '72 hours'
where m.expiry_deadline is distinct from (
  m.scheduled_at + make_interval(mins => coalesce(m.duration_minutes, 90)) + interval '72 hours'
);

-- ---------------------------------------------------------------------------
-- 3. Cleanup execution log.
-- ---------------------------------------------------------------------------
create table if not exists public.cleanup_runs (
  id uuid primary key default gen_random_uuid(),
  job_name text not null,
  result jsonb not null default '{}'::jsonb,
  ran_at timestamptz not null default now()
);
create index if not exists cleanup_runs_job_idx on public.cleanup_runs(job_name, ran_at desc);

alter table public.cleanup_runs enable row level security;
-- No client access: the log is written and read by SECURITY DEFINER functions.
revoke all on public.cleanup_runs from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Safe, idempotent cleanup. Replaces the previous destructive version.
--    - Only matches that are scheduled, never started, past expiry_deadline,
--      without a completed scoreboard and without a pending renewal.
--    - Deleting the match cascades only to match-scoped rows
--      (scoreboards, reschedule requests, reminders, cancellation requests).
--    - Conversations/notifications are NOT deleted: they are not match-scoped
--      and could belong to another active match, a completed match, or support.
-- ---------------------------------------------------------------------------
create or replace function public.prune_expired_matches()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_matches_deleted integer := 0;
  v_request_expired integer := 0;
  v_ids uuid[];
begin
  v_request_expired := public.expire_stale_match_requests();

  select array_agg(m.id) into v_ids
  from public.matches m
  where m.status = 'scheduled'
    and m.started_at is null
    and coalesce(
      m.expiry_deadline,
      m.scheduled_at + make_interval(mins => coalesce(m.duration_minutes, 90)) + interval '72 hours'
    ) < now()
    and not exists (
      select 1 from public.match_scoreboards s
      where s.match_id = m.id and s.status = 'completed'
    )
    and not exists (
      select 1 from public.match_reschedule_requests r
      where r.match_id = m.id and r.status = 'pending'
    );

  if v_ids is not null and array_length(v_ids, 1) > 0 then
    delete from public.matches where id = any(v_ids);
    get diagnostics v_matches_deleted = row_count;
  end if;

  insert into public.cleanup_runs(job_name, result)
  values (
    'prune_expired_matches',
    jsonb_build_object(
      'matches_deleted', v_matches_deleted,
      'requests_expired', v_request_expired
    )
  );

  return jsonb_build_object(
    'matches_deleted', v_matches_deleted,
    'requests_expired', v_request_expired,
    'ran_at', now()
  );
end;
$$;

revoke all on function public.prune_expired_matches() from public, anon, authenticated;
grant execute on function public.prune_expired_matches() to authenticated;

-- ---------------------------------------------------------------------------
-- 5. Scheduling. pg_cron is a Supabase-managed extension; when it is not
--    available the functions still work and can be called by a backend
--    scheduler / Edge Function. The scheduling block is guarded so the rest of
--    the migration never fails on projects without pg_cron.
-- ---------------------------------------------------------------------------
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    -- Remove previous jobs with the same names so this is repeatable.
    perform cron.unschedule(jobid) from cron.job
    where jobname in ('prune-expired-matches', 'expire-stale-match-requests');

    perform cron.schedule(
      'expire-stale-match-requests',
      '*/15 * * * *',
      $cron$select public.expire_stale_match_requests();$cron$
    );
    perform cron.schedule(
      'prune-expired-matches',
      '5 * * * *',
      $cron$select public.prune_expired_matches();$cron$
    );
  end if;
end;
$$;
