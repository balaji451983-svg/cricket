begin;

-- ---------------------------------------------------------------------------
-- Message-level reporting (additive).
--  * Reports a specific chat message with a server-side excerpt snapshot as
--    voluntarily submitted moderation evidence.
--  * One non-rejected report per reporter per message (same user, same message
--    is blocked even on a later day or via a different owned team).
--  * Shares the existing reporting-abuse rate limit and the existing
--    supervisor_verify_report thresholds (3 verified -> official warning,
--    5 verified -> 48-hour suspension) defined in the Community Guidelines.
--  * Evidence access: reporters can read their own reports; Supervisors read
--    via the existing supervisor policies. The reported user no longer gets a
--    select policy on report rows, so reporter identity stays private.
-- ---------------------------------------------------------------------------

alter table public.chat_conversations
  add column if not exists partner_team_id uuid references public.teams(id) on delete cascade;

alter table public.team_reports
  add column if not exists reported_message_id uuid references public.chat_messages(id) on delete set null;
alter table public.team_reports
  add column if not exists reported_conversation_id uuid references public.chat_conversations(id) on delete set null;
alter table public.team_reports
  add column if not exists reported_message_excerpt text
    check (reported_message_excerpt is null or length(reported_message_excerpt) <= 1200);

create unique index if not exists team_reports_message_reporter_uidx
  on public.team_reports (reporter_user_id, reported_message_id)
  where reported_message_id is not null and status <> 'rejected';

create index if not exists team_reports_message_idx
  on public.team_reports (reported_message_id)
  where reported_message_id is not null;

create or replace function public.submit_message_report(
  p_reporter_team_id uuid,
  p_reported_team_id uuid,
  p_conversation_id uuid,
  p_message_id uuid,
  p_reason text,
  p_description text,
  p_incident_date date default null,
  p_evidence_url text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_owner uuid;
  v_conv public.chat_conversations%rowtype;
  v_sender uuid;
  v_content text;
  v_team_ids uuid[];
  v_reported_team uuid;
  v_reported_name text;
  v_window bigint := 86400;
  v_limit integer := 3;
  v_enabled boolean := true;
  v_count integer := 0;
  v_report public.team_reports%rowtype;
begin
  if uid is null then
    raise exception using errcode = '42501', message = 'SIGN_IN_REQUIRED';
  end if;
  perform public.assert_account_active(uid);

  if p_conversation_id is null or p_message_id is null then
    raise exception using errcode = '22023', message = 'MESSAGE_REPORT_CONTEXT_REQUIRED';
  end if;

  select owner_id into v_owner
  from public.teams
  where id = p_reporter_team_id and archived_at is null;
  if v_owner is distinct from uid then
    raise exception using errcode = '42501', message = 'REPORT_REPORTER_TEAM_DENIED';
  end if;

  select * into v_conv from public.chat_conversations where id = p_conversation_id;
  if v_conv.id is null then
    raise exception using errcode = 'P0002', message = 'MESSAGE_CONVERSATION_NOT_FOUND';
  end if;

  v_team_ids := array_remove(array[v_conv.team_id, v_conv.partner_team_id], null);

  if v_conv.owner_id is distinct from uid
     and not exists (
       select 1 from public.teams as t
       where t.id = any (v_team_ids) and t.owner_id = uid
     )
     and not exists (
       select 1 from public.team_members as tm
       where tm.team_id = any (v_team_ids) and tm.user_id = uid
     ) then
    raise exception using errcode = '42501', message = 'MESSAGE_NOT_PARTICIPANT';
  end if;

  select user_id, content into v_sender, v_content
  from public.chat_messages
  where id = p_message_id and conversation_id = p_conversation_id;
  if v_sender is null then
    raise exception using errcode = 'P0002', message = 'MESSAGE_NOT_FOUND';
  end if;
  if v_sender = uid then
    raise exception using errcode = '22023', message = 'REPORT_OWN_MESSAGE';
  end if;

  select id, name into v_reported_team, v_reported_name
  from public.teams
  where owner_id = v_sender
    and archived_at is null
    and (id = any (v_team_ids) or id = p_reported_team_id)
  order by case when id = p_reported_team_id then 0 else 1 end
  limit 1;
  if v_reported_team is null then
    raise exception using errcode = 'P0002', message = 'REPORTED_TEAM_NOT_FOUND';
  end if;
  if p_reporter_team_id = v_reported_team then
    raise exception using errcode = '22023', message = 'REPORT_SAME_TEAM';
  end if;

  if length(coalesce(trim(p_description), '')) < 10 then
    raise exception using errcode = '22023', message = 'REPORT_DESCRIPTION_REQUIRED';
  end if;

  if exists (
    select 1 from public.team_reports
    where reporter_user_id = uid
      and reported_message_id = p_message_id
      and status <> 'rejected'
  ) then
    raise exception using errcode = '23505', message = 'REPORT_ALREADY_SUBMITTED';
  end if;

  select enabled, duration_seconds, limit_count into v_enabled, v_window, v_limit
  from public.cooldown_settings where key = 'reporting_abuse';
  if coalesce(v_enabled, true) then
    select count(*) into v_count
    from public.team_reports
    where reporter_user_id = uid
      and created_at > now() - make_interval(secs => coalesce(v_window, 86400));
    if v_count >= coalesce(v_limit, 3) then
      raise exception using errcode = 'P0001', message = 'REPORT_RATE_LIMIT';
    end if;
  end if;

  insert into public.team_reports (
    reporter_user_id, reporter_team_id, reported_team_id, reported_user_id,
    reason, description, evidence_url, incident_date,
    reported_message_id, reported_conversation_id, reported_message_excerpt
  ) values (
    uid, p_reporter_team_id, v_reported_team, v_sender,
    left(coalesce(p_reason, 'other'), 80), left(coalesce(p_description, ''), 2000),
    nullif(trim(coalesce(p_evidence_url, '')), ''),
    coalesce(p_incident_date, (now() at time zone 'Asia/Kolkata')::date),
    p_message_id, p_conversation_id, left(v_content, 1200)
  )
  on conflict do nothing
  returning * into v_report;

  if v_report.id is null then
    raise exception using errcode = '23505', message = 'REPORT_ALREADY_SUBMITTED';
  end if;

  perform public.notify_supervisors(
    'New message report submitted',
    'A message report against "' || coalesce(v_reported_name, 'a team') || '" is waiting for review. Report ID: ' || v_report.id
  );
  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (uid, 'message_report_submitted', v_sender, jsonb_build_object(
    'report_id', v_report.id,
    'reported_team_id', v_reported_team,
    'reported_message_id', p_message_id,
    'reported_conversation_id', p_conversation_id,
    'reason', p_reason
  ));

  return jsonb_build_object(
    'id', v_report.id,
    'status', v_report.status,
    'reported_message_id', v_report.reported_message_id,
    'reported_team_id', v_report.reported_team_id,
    'incident_date', v_report.incident_date,
    'created_at', v_report.created_at
  );
end;
$$;
revoke all on function public.submit_message_report(uuid, uuid, uuid, uuid, text, text, date, text) from public, anon;
grant execute on function public.submit_message_report(uuid, uuid, uuid, uuid, text, text, date, text) to authenticated;

-- Evidence/identity privacy: only the reporter (and Supervisors via their own
-- policies) can select report rows. The reported user receives the moderation
-- notification, not the report row.
drop policy if exists "team_reports_read_involved" on public.team_reports;
drop policy if exists "team_reports_read_reporter" on public.team_reports;
create policy "team_reports_read_reporter" on public.team_reports
  for select to authenticated
  using (reporter_user_id = (select auth.uid()));

drop policy if exists "player_reports_read_involved" on public.player_reports;
drop policy if exists "player_reports_read_reporter" on public.player_reports;
create policy "player_reports_read_reporter" on public.player_reports
  for select to authenticated
  using (reporter_user_id = (select auth.uid()));

notify pgrst, 'reload schema';
commit;
