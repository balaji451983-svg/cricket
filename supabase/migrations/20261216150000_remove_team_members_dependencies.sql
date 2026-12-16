-- Phase 1: team_members is unused (0 rows) and has no frontend references.
-- Rewrite every dependent function/policy to use team ownership, then remove it.

begin;

create or replace function public.can_view_team_profile(p_team_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid() is not null and (
    exists (
      select 1
      from public.teams as team
      where team.id = p_team_id
        and team.owner_id = auth.uid()
    )
    or exists (
      select 1
      from public.teams as team
      where team.id = p_team_id
        and team.available
        and team.archived_at is null
    )
    or exists (
      select 1
      from public.match_requests as request
      join public.teams as source_team on source_team.id = request.source_team_id
      join public.teams as target_team on target_team.id = request.target_team_id
      where p_team_id in (request.source_team_id, request.target_team_id)
        and (
          request.created_by = auth.uid()
          or source_team.owner_id = auth.uid()
          or target_team.owner_id = auth.uid()
        )
    )
    or exists (
      select 1
      from public.matches as scheduled_match
      join public.teams as home_team on home_team.id = scheduled_match.home_team_id
      join public.teams as away_team on away_team.id = scheduled_match.away_team_id
      where p_team_id in (scheduled_match.home_team_id, scheduled_match.away_team_id)
        and (
          scheduled_match.created_by = auth.uid()
          or home_team.owner_id = auth.uid()
          or away_team.owner_id = auth.uid()
        )
    )
    or exists (
      select 1
      from public.chat_conversations as conversation
      where p_team_id in (conversation.team_id, conversation.partner_team_id)
        and (
          conversation.owner_id = auth.uid()
          or exists (
            select 1
            from public.teams as linked_team
            where linked_team.id in (conversation.team_id, conversation.partner_team_id)
              and linked_team.owner_id = auth.uid()
          )
        )
    )
  );
$$;

revoke all on function public.can_view_team_profile(uuid) from public, anon;
grant execute on function public.can_view_team_profile(uuid) to authenticated;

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

-- chat_conversation_reads: owner of either team in the conversation.
drop policy if exists chat_conversation_reads_insert_participant on public.chat_conversation_reads;
create policy chat_conversation_reads_insert_participant
  on public.chat_conversation_reads for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and exists (
      select 1 from public.chat_conversations as conversation
      where conversation.id = chat_conversation_reads.conversation_id
        and (
          conversation.owner_id = (select auth.uid())
          or exists (
            select 1 from public.teams as team
            where team.id in (conversation.team_id, conversation.partner_team_id)
              and team.owner_id = (select auth.uid())
          )
        )
    )
  );

drop policy if exists chat_conversation_reads_select_participant on public.chat_conversation_reads;
create policy chat_conversation_reads_select_participant
  on public.chat_conversation_reads for select to authenticated
  using (
    exists (
      select 1 from public.chat_conversations as conversation
      where conversation.id = chat_conversation_reads.conversation_id
        and (
          conversation.owner_id = (select auth.uid())
          or exists (
            select 1 from public.teams as team
            where team.id in (conversation.team_id, conversation.partner_team_id)
              and team.owner_id = (select auth.uid())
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
      select 1 from public.chat_conversations as conversation
      where conversation.id = chat_conversation_reads.conversation_id
        and (
          conversation.owner_id = (select auth.uid())
          or exists (
            select 1 from public.teams as team
            where team.id in (conversation.team_id, conversation.partner_team_id)
              and team.owner_id = (select auth.uid())
          )
        )
    )
  )
  with check (
    user_id = (select auth.uid())
    and exists (
      select 1 from public.chat_conversations as conversation
      where conversation.id = chat_conversation_reads.conversation_id
        and (
          conversation.owner_id = (select auth.uid())
          or exists (
            select 1 from public.teams as team
            where team.id in (conversation.team_id, conversation.partner_team_id)
              and team.owner_id = (select auth.uid())
          )
        )
    )
  );

-- chat_conversations.
drop policy if exists team_chat_conversations_create_owner on public.chat_conversations;
create policy team_chat_conversations_create_owner
  on public.chat_conversations for insert to authenticated
  with check (
    owner_id = (select auth.uid())
    and (
      (
        partner_team_id is null
        and (
          team_id is null
          or exists (
            select 1 from public.teams as t
            where t.id = chat_conversations.team_id
              and t.owner_id = (select auth.uid())
          )
        )
      )
      or exists (
        select 1
        from public.match_requests as r
        join public.teams as source_team on source_team.id = r.source_team_id
        join public.teams as target_team on target_team.id = r.target_team_id
        where r.status = 'accepted'
          and chat_conversations.team_id = r.source_team_id
          and chat_conversations.partner_team_id = r.target_team_id
          and (
            source_team.owner_id = (select auth.uid())
            or target_team.owner_id = (select auth.uid())
          )
      )
    )
  );

drop policy if exists team_chat_conversations_read_owner on public.chat_conversations;
create policy team_chat_conversations_read_owner
  on public.chat_conversations for select to authenticated
  using (
    owner_id = (select auth.uid())
    or exists (
      select 1
      from public.match_requests as r
      join public.teams as source_team on source_team.id = r.source_team_id
      join public.teams as target_team on target_team.id = r.target_team_id
      where r.status = 'accepted'
        and chat_conversations.team_id = r.source_team_id
        and chat_conversations.partner_team_id = r.target_team_id
        and (
          source_team.owner_id = (select auth.uid())
          or target_team.owner_id = (select auth.uid())
        )
    )
  );

-- chat_messages.
drop policy if exists team_chat_messages_create_owner on public.chat_messages;
create policy team_chat_messages_create_owner
  on public.chat_messages for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and (
      exists (
        select 1 from public.chat_conversations as c
        where c.id = chat_messages.conversation_id
          and (
            c.owner_id = (select auth.uid())
            or exists (
              select 1 from public.teams as t
              where t.id in (c.team_id, c.partner_team_id)
                and t.owner_id = (select auth.uid())
            )
          )
      )
      or exists (
        select 1
        from public.chat_conversations as c
        join public.match_requests as r
          on r.source_team_id = c.team_id
         and r.target_team_id = c.partner_team_id
         and r.status = 'accepted'
        join public.teams as source_team on source_team.id = r.source_team_id
        join public.teams as target_team on target_team.id = r.target_team_id
        where c.id = chat_messages.conversation_id
          and (
            source_team.owner_id = (select auth.uid())
            or target_team.owner_id = (select auth.uid())
          )
      )
    )
  );

drop policy if exists team_chat_messages_read_owner on public.chat_messages;
create policy team_chat_messages_read_owner
  on public.chat_messages for select to authenticated
  using (
    user_id = (select auth.uid())
    or exists (
      select 1 from public.chat_conversations as c
      where c.id = chat_messages.conversation_id
        and (
          c.owner_id = (select auth.uid())
          or exists (
            select 1 from public.teams as t
            where t.id in (c.team_id, c.partner_team_id)
              and t.owner_id = (select auth.uid())
          )
        )
    )
    or exists (
      select 1
      from public.chat_conversations as c
      join public.match_requests as r
        on r.source_team_id = c.team_id
       and r.target_team_id = c.partner_team_id
       and r.status = 'accepted'
      join public.teams as source_team on source_team.id = r.source_team_id
      join public.teams as target_team on target_team.id = r.target_team_id
      where c.id = chat_messages.conversation_id
        and (
          source_team.owner_id = (select auth.uid())
          or target_team.owner_id = (select auth.uid())
        )
    )
  );

drop table if exists public.team_members;

commit;
