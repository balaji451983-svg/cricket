-- User-side human support flow integrated into the existing Lux AI Assistant.
-- Reuses the existing support_requests/support_tickets/conversations/messages tables.
-- No parallel support system and no existing rows are deleted.

begin;

alter table public.support_requests
  add column if not exists priority text not null default 'normal';
alter table public.support_chat_messages
  add column if not exists client_message_id uuid,
  add column if not exists user_read_at timestamptz,
  add column if not exists agent_read_at timestamptz;
create unique index if not exists support_chat_messages_idempotency_idx
  on public.support_chat_messages (request_id, sender_id, client_message_id)
  where client_message_id is not null;

do $migration$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.support_requests'::regclass
      and conname = 'support_requests_priority_check_v2'
  ) then
    alter table public.support_requests
      add constraint support_requests_priority_check_v2
      check (priority in ('normal', 'high', 'urgent'));
  end if;
end;
$migration$;

create index if not exists support_requests_queue_priority_requested_idx
  on public.support_requests (status, priority, requested_at desc);

create or replace function public.create_support_request_v2(
  p_category text,
  p_subject text,
  p_description text,
  p_priority text default 'normal',
  p_ai_context jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_category text := trim(coalesce(p_category, ''));
  v_subject text := trim(coalesce(p_subject, ''));
  v_description text := trim(coalesce(p_description, ''));
  v_priority text := lower(trim(coalesce(p_priority, 'normal')));
  v_context jsonb := coalesce(p_ai_context, '{}'::jsonb);
  v_ref text;
  v_req public.support_requests%rowtype;
  v_ticket public.support_tickets%rowtype;
  v_conv public.support_conversations%rowtype;
begin
  if v_uid is null then
    raise exception using errcode = '42501', message = 'AUTH_REQUIRED';
  end if;
  if v_category not in ('Match request help', 'Report abusive chat', 'Tournament registration', 'Account / login', 'Other') then
    raise exception using errcode = '22023', message = 'INVALID_SUPPORT_TOPIC';
  end if;
  if v_priority not in ('normal', 'high', 'urgent') then
    raise exception using errcode = '22023', message = 'INVALID_SUPPORT_PRIORITY';
  end if;
  if length(v_subject) < 3 or length(v_subject) > 160 then
    raise exception using errcode = '22023', message = 'INVALID_SUPPORT_SUBJECT';
  end if;
  if length(v_description) < 10 or length(v_description) > 4000 then
    raise exception using errcode = '22023', message = 'DESCRIPTION_REQUIRED';
  end if;
  if jsonb_typeof(v_context) <> 'object' then
    raise exception using errcode = '22023', message = 'INVALID_SUPPORT_CONTEXT';
  end if;

  v_ref := public.next_support_request_ref();

  insert into public.support_tickets
    (user_id, subject, category, message, status, priority, reference_code)
  values
    (v_uid, v_subject, 'general', v_description, 'open', v_priority, replace(v_ref, 'SR-', 'SUP-'))
  returning * into v_ticket;

  insert into public.support_requests
    (reference_code, user_id, support_ticket_id, category, subject, description,
     priority, status, source, ai_context)
  values
    (v_ref, v_uid, v_ticket.id, v_category, v_subject, v_description,
     v_priority, 'waiting', 'ai_assistant', v_context)
  returning * into v_req;

  insert into public.support_conversations (request_id, ticket_id, user_id, agent_id, status)
  values (v_req.id, v_ticket.id, v_uid, null, 'active')
  on conflict (request_id) do update set updated_at = now()
  returning * into v_conv;

  insert into public.support_chat_messages
    (conversation_id, request_id, sender_id, sender_role, message)
  values
    (v_conv.id, v_req.id, v_uid, 'system', 'Request created. Waiting for a human agent.'),
    (v_conv.id, v_req.id, v_uid, 'user', v_description);

  update public.support_requests set last_message_at = now() where id = v_req.id returning * into v_req;

  insert into public.notifications (user_id, title, body, payload)
  select au.user_id,
         'New human support request',
         'A user requested human support: ' || v_req.reference_code,
         jsonb_build_object('kind', 'support_request', 'request_id', v_req.id,
                            'reference_code', v_req.reference_code,
                            'ticket_id', v_ticket.id)
  from public.admin_users as au
  where au.is_active = true;

  return jsonb_build_object('request', to_jsonb(v_req), 'ticket_id', v_ticket.id);
end;
$function$;

create or replace function public.get_my_support_requests_v2()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_rows jsonb;
begin
  if v_uid is null then
    raise exception using errcode = '42501', message = 'AUTH_REQUIRED';
  end if;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.requested_at desc), '[]'::jsonb)
    into v_rows
  from (
    select r.*,
           ap.display_name as assigned_agent_name,
           t.reference_code as ticket_reference,
           t.status as ticket_status,
           (select count(*)::integer from public.support_chat_messages as m
            where m.request_id = r.id) as message_count,
           (select count(*)::integer from public.support_chat_messages as m
            where m.request_id = r.id and m.sender_role = 'agent' and m.user_read_at is null) as unread_count
    from public.support_requests as r
    left join public.profiles as ap on ap.id = r.assigned_agent_id
    left join public.support_tickets as t on t.id = r.support_ticket_id
    where r.user_id = v_uid
    order by r.requested_at desc
    limit 50
  ) as x;

  return jsonb_build_object('items', v_rows);
end;
$function$;

create or replace function public.close_support_request_v2(p_request_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_req public.support_requests%rowtype;
  v_conv public.support_conversations%rowtype;
begin
  if v_uid is null then
    raise exception using errcode = '42501', message = 'AUTH_REQUIRED';
  end if;

  select * into v_req
  from public.support_requests
  where id = p_request_id and user_id = v_uid
  for update;
  if not found then
    raise exception using errcode = '42501', message = 'ACCESS_DENIED';
  end if;
  if v_req.status not in ('submitted', 'waiting', 'connected', 'in_conversation', 'waiting_for_user') then
    raise exception using errcode = '22023', message = 'REQUEST_NOT_CLOSABLE';
  end if;

  update public.support_requests
     set status = 'closed', closed_at = now(), updated_at = now(), last_message_at = now()
   where id = v_req.id
   returning * into v_req;

  update public.support_conversations
     set status = 'closed', updated_at = now()
   where request_id = v_req.id
   returning * into v_conv;

  if found then
    insert into public.support_chat_messages
      (conversation_id, request_id, sender_id, sender_role, message)
    values
      (v_conv.id, v_req.id, v_uid, 'system', 'The user closed this support request.');
  end if;

  update public.support_tickets
     set status = 'closed', updated_at = now(),
         resolution_note = coalesce(resolution_note, 'Closed by the request owner')
   where id = v_req.support_ticket_id;

  if v_req.assigned_agent_id is not null then
    insert into public.notifications (user_id, title, body, payload)
    values (v_req.assigned_agent_id, 'Support request closed',
            'The user closed support request ' || v_req.reference_code || '.',
            jsonb_build_object('kind', 'support_closed', 'request_id', v_req.id,
                               'reference_code', v_req.reference_code));
  end if;

  return to_jsonb(v_req);
end;
$function$;

create or replace function public.submit_support_rating_v2(
  p_request_id uuid,
  p_rating integer,
  p_feedback text default ''
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_req public.support_requests%rowtype;
  v_existing public.support_ratings%rowtype;
  v_rating public.support_ratings%rowtype;
  v_feedback text := trim(coalesce(p_feedback, ''));
begin
  if v_uid is null then
    raise exception using errcode = '42501', message = 'AUTH_REQUIRED';
  end if;
  if p_rating is null or p_rating < 1 or p_rating > 5 then
    raise exception using errcode = '22023', message = 'INVALID_RATING';
  end if;
  if length(v_feedback) > 2000 then
    raise exception using errcode = '22023', message = 'FEEDBACK_TOO_LONG';
  end if;

  select * into v_req
  from public.support_requests
  where id = p_request_id and user_id = v_uid
  for update;
  if not found then
    raise exception using errcode = '42501', message = 'ACCESS_DENIED';
  end if;
  if v_req.status <> 'resolved' then
    raise exception using errcode = '22023', message = 'REQUEST_NOT_RESOLVED';
  end if;

  select * into v_existing from public.support_ratings where request_id = v_req.id;
  if found then
    return to_jsonb(v_existing); -- idempotent: a retry cannot create a duplicate rating
  end if;

  insert into public.support_ratings
    (request_id, conversation_id, user_id, agent_id, rating, feedback, issue_resolved)
  values
    (v_req.id,
     (select c.id from public.support_conversations as c where c.request_id = v_req.id),
     v_uid, v_req.assigned_agent_id, p_rating, nullif(v_feedback, ''), true)
  returning * into v_rating;

  if v_req.assigned_agent_id is not null then
    insert into public.notifications (user_id, title, body, payload)
    values (v_req.assigned_agent_id, 'New support rating',
            'A user rated support request ' || v_req.reference_code || '.',
            jsonb_build_object('kind', 'support_rating', 'request_id', v_req.id,
                               'reference_code', v_req.reference_code));
  end if;

  return to_jsonb(v_rating);
end;
$function$;

create or replace function public.post_support_chat_message_v2(
  p_request_id uuid,
  p_message text,
  p_client_message_id uuid
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_req public.support_requests%rowtype;
  v_conv public.support_conversations%rowtype;
  v_msg public.support_chat_messages%rowtype;
  v_sender_role text;
  v_admin_role text;
  v_body text := trim(coalesce(p_message, ''));
begin
  if v_uid is null then raise exception using errcode = '42501', message = 'AUTH_REQUIRED'; end if;
  if length(v_body) < 1 or length(v_body) > 4000 then raise exception using errcode = '22023', message = 'MESSAGE_REQUIRED'; end if;

  select * into v_req from public.support_requests where id = p_request_id for update;
  if not found then raise exception using errcode = 'P0002', message = 'REQUEST_NOT_FOUND'; end if;
  v_admin_role := public.admin_role(v_uid);

  if v_req.user_id = v_uid then
    v_sender_role := 'user';
  elsif v_req.assigned_agent_id = v_uid then
    if public.admin_section_level(v_admin_role, 'support') < 2 then
      raise exception using errcode = '42501', message = 'ACCESS_DENIED';
    end if;
    v_sender_role := 'agent';
  elsif v_admin_role is not null
        and public.admin_section_level(v_admin_role, 'support') >= 2
        and (public.admin_canonical_role(v_admin_role) <> 'support_agent' or v_req.assigned_agent_id = v_uid) then
    v_sender_role := 'agent';
  else
    raise exception using errcode = '42501', message = 'ACCESS_DENIED';
  end if;

  select * into v_conv from public.support_conversations where request_id = p_request_id;
  if not found then raise exception using errcode = '22023', message = 'CONVERSATION_NOT_READY'; end if;

  if p_client_message_id is not null then
    select * into v_msg from public.support_chat_messages
    where request_id = p_request_id and sender_id = v_uid and client_message_id = p_client_message_id;
    if found then return to_jsonb(v_msg); end if;
  end if;

  insert into public.support_chat_messages
    (conversation_id, request_id, sender_id, sender_role, message, client_message_id)
  values (v_conv.id, v_req.id, v_uid, v_sender_role, v_body, p_client_message_id)
  on conflict (request_id, sender_id, client_message_id) where client_message_id is not null do nothing
  returning * into v_msg;

  if v_msg.id is null and p_client_message_id is not null then
    select * into v_msg from public.support_chat_messages
    where request_id = p_request_id and sender_id = v_uid and client_message_id = p_client_message_id;
    if found then return to_jsonb(v_msg); end if;
  end if;

  update public.support_requests
     set last_message_at = now(), updated_at = now(),
         status = case when status in ('connected', 'waiting', 'waiting_for_user') then 'in_conversation' else status end
   where id = p_request_id;
  update public.support_conversations set updated_at = now() where id = v_conv.id;

  if v_sender_role = 'user' then
    if v_req.assigned_agent_id is not null then
      insert into public.notifications (user_id, title, body, payload)
      values (v_req.assigned_agent_id, 'New support message', 'New message on ' || v_req.reference_code,
              jsonb_build_object('kind', 'support_message', 'request_id', v_req.id, 'reference', v_req.reference_code));
    end if;
  else
    insert into public.notifications (user_id, title, body, payload)
    values (v_req.user_id, 'Support agent replied', 'You have a new support message.',
            jsonb_build_object('kind', 'support_message', 'request_id', v_req.id, 'reference', v_req.reference_code));
    perform public.log_admin_activity('support_chat_agent_reply', v_req.user_id,
      jsonb_build_object('request_id', v_req.id, 'reference', v_req.reference_code, 'message_id', v_msg.id));
  end if;

  return to_jsonb(v_msg);
end;
$function$;

create or replace function public.mark_support_messages_read_v2(p_request_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_req public.support_requests%rowtype;
  v_role text;
  v_count integer := 0;
begin
  if v_uid is null then raise exception using errcode = '42501', message = 'AUTH_REQUIRED'; end if;
  select * into v_req from public.support_requests where id = p_request_id;
  if not found then raise exception using errcode = 'P0002', message = 'REQUEST_NOT_FOUND'; end if;
  v_role := public.admin_role(v_uid);

  if v_req.user_id = v_uid then
    update public.support_chat_messages set user_read_at = now()
    where request_id = p_request_id and sender_role = 'agent' and user_read_at is null;
    get diagnostics v_count = row_count;
  elsif v_req.assigned_agent_id = v_uid or (v_role is not null and public.admin_section_level(v_role, 'support') >= 1
      and (public.admin_canonical_role(v_role) <> 'support_agent' or v_req.assigned_agent_id = v_uid)) then
    update public.support_chat_messages set agent_read_at = now()
    where request_id = p_request_id and sender_role = 'user' and agent_read_at is null;
    get diagnostics v_count = row_count;
  else
    raise exception using errcode = '42501', message = 'ACCESS_DENIED';
  end if;
  return jsonb_build_object('updated', v_count);
end;
$function$;

revoke all on function public.create_support_request_v2(text, text, text, text, jsonb) from public, anon;
revoke all on function public.get_my_support_requests_v2() from public, anon;
revoke all on function public.close_support_request_v2(uuid) from public, anon;
revoke all on function public.submit_support_rating_v2(uuid, integer, text) from public, anon;
revoke all on function public.post_support_chat_message_v2(uuid, text, uuid) from public, anon;
revoke all on function public.mark_support_messages_read_v2(uuid) from public, anon;
grant execute on function public.create_support_request_v2(text, text, text, text, jsonb) to authenticated;
grant execute on function public.get_my_support_requests_v2() to authenticated;
grant execute on function public.close_support_request_v2(uuid) to authenticated;
grant execute on function public.submit_support_rating_v2(uuid, integer, text) to authenticated;
grant execute on function public.post_support_chat_message_v2(uuid, text, uuid) to authenticated;
grant execute on function public.mark_support_messages_read_v2(uuid) to authenticated;

notify pgrst, 'reload schema';

commit;
