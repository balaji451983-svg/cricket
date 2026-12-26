begin;

create table if not exists public.support_requests (
  id uuid primary key default gen_random_uuid(),
  reference_code text not null unique,
  user_id uuid not null references public.profiles(id) on delete cascade,
  assigned_agent_id uuid references public.profiles(id) on delete set null,
  support_ticket_id uuid references public.support_tickets(id) on delete set null,
  category text not null default 'general',
  subject text not null default 'Live support request',
  description text not null,
  status text not null default 'waiting'
    check (status in ('submitted','waiting','assigned','connected','in_conversation','waiting_for_user','resolved','closed','rejected','cancelled')),
  source text not null default 'ai_assistant',
  ai_context jsonb not null default '{}'::jsonb,
  requested_at timestamptz not null default now(),
  accepted_at timestamptz,
  resolved_at timestamptz,
  closed_at timestamptz,
  rejected_at timestamptz,
  rejection_reason text,
  resolution_summary text,
  last_message_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists support_requests_status_idx on public.support_requests(status, requested_at desc);
create index if not exists support_requests_user_idx on public.support_requests(user_id, requested_at desc);
create index if not exists support_requests_agent_idx on public.support_requests(assigned_agent_id, status, requested_at desc);
drop trigger if exists support_requests_set_updated_at on public.support_requests;
create trigger support_requests_set_updated_at before update on public.support_requests
for each row execute function public.set_row_updated_at();

create table if not exists public.support_conversations (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique references public.support_requests(id) on delete cascade,
  ticket_id uuid references public.support_tickets(id) on delete set null,
  user_id uuid not null references public.profiles(id) on delete cascade,
  agent_id uuid references public.profiles(id) on delete set null,
  status text not null default 'active' check (status in ('active','resolved','closed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists support_conversations_user_idx on public.support_conversations(user_id, updated_at desc);
create index if not exists support_conversations_agent_idx on public.support_conversations(agent_id, updated_at desc);
drop trigger if exists support_conversations_set_updated_at on public.support_conversations;
create trigger support_conversations_set_updated_at before update on public.support_conversations
for each row execute function public.set_row_updated_at();

create table if not exists public.support_chat_messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.support_conversations(id) on delete cascade,
  request_id uuid not null references public.support_requests(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  sender_role text not null check (sender_role in ('user','agent','system')),
  message text not null,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists support_chat_messages_conv_idx on public.support_chat_messages(conversation_id, created_at asc);

create table if not exists public.support_ratings (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique references public.support_requests(id) on delete cascade,
  conversation_id uuid references public.support_conversations(id) on delete set null,
  user_id uuid not null references public.profiles(id) on delete cascade,
  agent_id uuid references public.profiles(id) on delete set null,
  rating integer not null check (rating between 1 and 5),
  feedback text,
  issue_resolved boolean,
  created_at timestamptz not null default now()
);

alter table public.support_requests enable row level security;
alter table public.support_conversations enable row level security;
alter table public.support_chat_messages enable row level security;
alter table public.support_ratings enable row level security;

revoke all on table public.support_requests from public, anon, authenticated;
revoke all on table public.support_conversations from public, anon, authenticated;
revoke all on table public.support_chat_messages from public, anon, authenticated;
revoke all on table public.support_ratings from public, anon, authenticated;
grant select, insert, update on table public.support_requests to authenticated;
grant select, insert, update on table public.support_conversations to authenticated;
grant select, insert on table public.support_chat_messages to authenticated;
grant select, insert on table public.support_ratings to authenticated;

drop policy if exists support_requests_select on public.support_requests;
create policy support_requests_select on public.support_requests for select to authenticated
using (user_id = auth.uid() or assigned_agent_id = auth.uid() or (public.admin_role(auth.uid()) is not null));
drop policy if exists support_requests_insert on public.support_requests;
create policy support_requests_insert on public.support_requests for insert to authenticated
with check (user_id = auth.uid());
drop policy if exists support_requests_update on public.support_requests;
create policy support_requests_update on public.support_requests for update to authenticated
using (user_id = auth.uid() or assigned_agent_id = auth.uid() or (public.admin_role(auth.uid()) is not null))
with check (user_id = auth.uid() or assigned_agent_id = auth.uid() or (public.admin_role(auth.uid()) is not null));

drop policy if exists support_conversations_select on public.support_conversations;
create policy support_conversations_select on public.support_conversations for select to authenticated
using (user_id = auth.uid() or agent_id = auth.uid() or (public.admin_role(auth.uid()) is not null));
drop policy if exists support_conversations_insert on public.support_conversations;
create policy support_conversations_insert on public.support_conversations for insert to authenticated
with check (user_id = auth.uid() or (public.admin_role(auth.uid()) is not null));
drop policy if exists support_conversations_update on public.support_conversations;
create policy support_conversations_update on public.support_conversations for update to authenticated
using (user_id = auth.uid() or agent_id = auth.uid() or (public.admin_role(auth.uid()) is not null));

drop policy if exists support_chat_messages_select on public.support_chat_messages;
create policy support_chat_messages_select on public.support_chat_messages for select to authenticated
using (exists (
  select 1 from public.support_conversations c
  where c.id = conversation_id and (c.user_id = auth.uid() or c.agent_id = auth.uid() or (public.admin_role(auth.uid()) is not null))
));
drop policy if exists support_chat_messages_insert on public.support_chat_messages;
create policy support_chat_messages_insert on public.support_chat_messages for insert to authenticated
with check (sender_id = auth.uid() and exists (
  select 1 from public.support_conversations c
  where c.id = conversation_id and (c.user_id = auth.uid() or c.agent_id = auth.uid() or (public.admin_role(auth.uid()) is not null))
));

drop policy if exists support_ratings_select on public.support_ratings;
create policy support_ratings_select on public.support_ratings for select to authenticated
using (user_id = auth.uid() or agent_id = auth.uid() or (public.admin_role(auth.uid()) is not null));
drop policy if exists support_ratings_insert on public.support_ratings;
create policy support_ratings_insert on public.support_ratings for insert to authenticated
with check (user_id = auth.uid());

create or replace function public.next_support_request_ref()
returns text language sql volatile as $$
  select 'SR-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,10));
$$;

create or replace function public.create_support_request(
  p_category text default 'general',
  p_subject text default 'Live support request',
  p_description text default '',
  p_ai_context jsonb default '{}'::jsonb
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_req public.support_requests%rowtype;
  v_ticket public.support_tickets%rowtype;
  v_ref text;
begin
  if v_uid is null then raise exception using errcode='42501', message='AUTH_REQUIRED'; end if;
  if coalesce(trim(p_description),'') = '' then raise exception using errcode='22023', message='DESCRIPTION_REQUIRED'; end if;
  v_ref := public.next_support_request_ref();
  insert into public.support_tickets (user_id, subject, category, message, status, reference_code)
  values (v_uid, coalesce(nullif(trim(p_subject),''),'Live support request'), coalesce(nullif(trim(p_category),''),'general'), trim(p_description), 'open', replace(v_ref,'SR-','SUP-'))
  returning * into v_ticket;
  insert into public.support_requests (reference_code, user_id, support_ticket_id, category, subject, description, status, source, ai_context)
  values (v_ref, v_uid, v_ticket.id, coalesce(nullif(trim(p_category),''),'general'), coalesce(nullif(trim(p_subject),''),'Live support request'), trim(p_description), 'waiting', 'ai_assistant', coalesce(p_ai_context,'{}'::jsonb))
  returning * into v_req;
  insert into public.notifications (user_id, title, body, payload)
  select au.user_id, 'New human support request', 'A user requested human support: '||v_req.reference_code,
    jsonb_build_object('kind','support_request','request_id',v_req.id,'reference_code',v_req.reference_code)
  from public.admin_users au where au.is_active = true;
  return jsonb_build_object('request', to_jsonb(v_req), 'ticket_id', v_ticket.id);
end;
$$;

create or replace function public.admin_list_support_requests(p_status text default 'all')
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_rows jsonb;
begin
  perform public.assert_admin('read_only');
  select coalesce(jsonb_agg(to_jsonb(x) order by x.requested_at desc), '[]'::jsonb) into v_rows
  from (
    select r.*, p.display_name, p.email, p.cricket_user_id
    from public.support_requests r
    left join public.profiles p on p.id = r.user_id
    where (p_status='all' or r.status = p_status)
    order by r.requested_at desc limit 100
  ) x;
  return jsonb_build_object('items', v_rows);
end;
$$;

create or replace function public.admin_accept_support_request(p_request_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_req public.support_requests%rowtype;
  v_conv public.support_conversations%rowtype;
begin
  perform public.assert_admin('read_only');
  if v_uid is null then raise exception using errcode='42501', message='AUTH_REQUIRED'; end if;
  select * into v_req from public.support_requests where id = p_request_id for update;
  if not found then raise exception using errcode='P0002', message='REQUEST_NOT_FOUND'; end if;
  if v_req.status not in ('submitted','waiting') then raise exception using errcode='22023', message='REQUEST_NOT_AVAILABLE'; end if;
  update public.support_requests
  set status='connected', assigned_agent_id=v_uid, accepted_at=now(), updated_at=now(), last_message_at=now()
  where id = p_request_id
  returning * into v_req;
  insert into public.support_conversations (request_id, ticket_id, user_id, agent_id, status)
  values (v_req.id, v_req.support_ticket_id, v_req.user_id, v_uid, 'active')
  on conflict (request_id) do update set agent_id=excluded.agent_id, status='active', updated_at=now()
  returning * into v_conv;
  insert into public.support_chat_messages (conversation_id, request_id, sender_id, sender_role, message)
  values (v_conv.id, v_req.id, v_uid, 'system', 'A support agent joined the conversation.');
  insert into public.notifications (user_id, title, body, payload)
  values (v_req.user_id, 'Support agent connected', 'A support agent accepted your request '||v_req.reference_code||'.',
    jsonb_build_object('kind','support_connected','request_id',v_req.id,'conversation_id',v_conv.id));
  update public.support_tickets set status='in_review', assigned_admin_id=v_uid, updated_at=now() where id=v_req.support_ticket_id;
  return jsonb_build_object('request', to_jsonb(v_req), 'conversation', to_jsonb(v_conv));
end;
$$;

create or replace function public.admin_reject_support_request(p_request_id uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_req public.support_requests%rowtype;
begin
  perform public.assert_admin('read_only');
  if coalesce(trim(p_reason),'')='' then raise exception using errcode='22023', message='REASON_REQUIRED'; end if;
  update public.support_requests set status='rejected', rejected_at=now(), rejection_reason=trim(p_reason), updated_at=now(), assigned_agent_id=coalesce(assigned_agent_id,v_uid)
  where id=p_request_id and status in ('submitted','waiting')
  returning * into v_req;
  if not found then raise exception using errcode='22023', message='REQUEST_NOT_AVAILABLE'; end if;
  insert into public.notifications (user_id, title, body, payload)
  values (v_req.user_id, 'Support request update', 'Your support request was rejected. Reason: '||trim(p_reason),
    jsonb_build_object('kind','support_rejected','request_id',v_req.id));
  return to_jsonb(v_req);
end;
$$;

create or replace function public.get_my_support_requests()
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_rows jsonb;
begin
  if v_uid is null then raise exception using errcode='42501', message='AUTH_REQUIRED'; end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.requested_at desc),'[]'::jsonb) into v_rows
  from (select * from public.support_requests where user_id=v_uid order by requested_at desc limit 50) x;
  return jsonb_build_object('items', v_rows);
end;
$$;

create or replace function public.get_support_conversation(p_request_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_req public.support_requests%rowtype; v_conv public.support_conversations%rowtype; v_msgs jsonb;
begin
  if v_uid is null then raise exception using errcode='42501', message='AUTH_REQUIRED'; end if;
  select * into v_req from public.support_requests where id=p_request_id;
  if not found then raise exception using errcode='P0002', message='REQUEST_NOT_FOUND'; end if;
  if not (v_req.user_id = v_uid or v_req.assigned_agent_id = v_uid or (public.admin_role(v_uid) is not null)) then
    raise exception using errcode='42501', message='ACCESS_DENIED';
  end if;
  select * into v_conv from public.support_conversations where request_id=p_request_id;
  select coalesce(jsonb_agg(to_jsonb(m) order by m.created_at asc),'[]'::jsonb) into v_msgs
  from (select id, conversation_id, request_id, sender_id, sender_role, message, created_at from public.support_chat_messages where request_id=p_request_id order by created_at asc limit 500) m;
  return jsonb_build_object('request', to_jsonb(v_req), 'conversation', to_jsonb(v_conv), 'messages', v_msgs);
end;
$$;

create or replace function public.post_support_chat_message(p_request_id uuid, p_message text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_req public.support_requests%rowtype; v_conv public.support_conversations%rowtype; v_msg public.support_chat_messages%rowtype; v_role text;
begin
  if v_uid is null then raise exception using errcode='42501', message='AUTH_REQUIRED'; end if;
  if coalesce(trim(p_message),'')='' then raise exception using errcode='22023', message='MESSAGE_REQUIRED'; end if;
  select * into v_req from public.support_requests where id=p_request_id for update;
  if not found then raise exception using errcode='P0002', message='REQUEST_NOT_FOUND'; end if;
  if not (v_req.user_id = v_uid or v_req.assigned_agent_id = v_uid or (public.admin_role(v_uid) is not null)) then
    raise exception using errcode='42501', message='ACCESS_DENIED';
  end if;
  select * into v_conv from public.support_conversations where request_id=p_request_id;
  if not found then raise exception using errcode='22023', message='CONVERSATION_NOT_READY'; end if;
  v_role := case when v_req.user_id = v_uid then 'user' else 'agent' end;
  insert into public.support_chat_messages(conversation_id, request_id, sender_id, sender_role, message)
  values (v_conv.id, v_req.id, v_uid, v_role, trim(p_message))
  returning * into v_msg;
  update public.support_requests set last_message_at=now(), updated_at=now(), status=case when status in ('connected','waiting_for_user','waiting') then 'in_conversation' else status end where id=p_request_id;
  update public.support_conversations set updated_at=now() where id=v_conv.id;
  if v_role = 'user' and v_req.assigned_agent_id is not null then
    insert into public.notifications(user_id,title,body,payload) values (v_req.assigned_agent_id,'New support message','New message on '||v_req.reference_code, jsonb_build_object('kind','support_message','request_id',v_req.id));
  elsif v_role = 'agent' then
    insert into public.notifications(user_id,title,body,payload) values (v_req.user_id,'Support agent replied','You have a new support message.', jsonb_build_object('kind','support_message','request_id',v_req.id));
  end if;
  return to_jsonb(v_msg);
end;
$$;

create or replace function public.resolve_support_request(p_request_id uuid, p_summary text default '')
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_req public.support_requests%rowtype;
begin
  if v_uid is null then raise exception using errcode='42501', message='AUTH_REQUIRED'; end if;
  select * into v_req from public.support_requests where id=p_request_id;
  if not found then raise exception using errcode='P0002', message='REQUEST_NOT_FOUND'; end if;
  if not (v_req.assigned_agent_id = v_uid or (public.admin_role(v_uid) is not null)) then raise exception using errcode='42501', message='ACCESS_DENIED'; end if;
  update public.support_requests set status='resolved', resolved_at=now(), resolution_summary=nullif(trim(p_summary),''), updated_at=now() where id=p_request_id returning * into v_req;
  update public.support_conversations set status='resolved', updated_at=now() where request_id=p_request_id;
  update public.support_tickets set status='resolved', resolution_note=nullif(trim(p_summary),''), resolved_at=now(), resolved_by=v_uid, updated_at=now() where id=v_req.support_ticket_id;
  insert into public.notifications(user_id,title,body,payload) values (v_req.user_id,'Support request resolved','Your support request was resolved. Please rate your experience.', jsonb_build_object('kind','support_resolved','request_id',v_req.id));
  return to_jsonb(v_req);
end;
$$;

create or replace function public.submit_support_rating(p_request_id uuid, p_rating integer, p_feedback text default '', p_issue_resolved boolean default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_req public.support_requests%rowtype; v_row public.support_ratings%rowtype;
begin
  if v_uid is null then raise exception using errcode='42501', message='AUTH_REQUIRED'; end if;
  if p_rating < 1 or p_rating > 5 then raise exception using errcode='22023', message='INVALID_RATING'; end if;
  select * into v_req from public.support_requests where id=p_request_id;
  if not found then raise exception using errcode='P0002', message='REQUEST_NOT_FOUND'; end if;
  if v_req.user_id <> v_uid then raise exception using errcode='42501', message='ACCESS_DENIED'; end if;
  insert into public.support_ratings(request_id, conversation_id, user_id, agent_id, rating, feedback, issue_resolved)
  values (v_req.id, (select id from public.support_conversations where request_id=v_req.id), v_uid, v_req.assigned_agent_id, p_rating, nullif(trim(p_feedback),''), p_issue_resolved)
  on conflict (request_id) do update set rating=excluded.rating, feedback=excluded.feedback, issue_resolved=excluded.issue_resolved
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

grant execute on function public.create_support_request(text,text,text,jsonb) to authenticated;
grant execute on function public.admin_list_support_requests(text) to authenticated;
grant execute on function public.admin_accept_support_request(uuid) to authenticated;
grant execute on function public.admin_reject_support_request(uuid,text) to authenticated;
grant execute on function public.get_my_support_requests() to authenticated;
grant execute on function public.get_support_conversation(uuid) to authenticated;
grant execute on function public.post_support_chat_message(uuid,text) to authenticated;
grant execute on function public.resolve_support_request(uuid,text) to authenticated;
grant execute on function public.submit_support_rating(uuid,integer,text,boolean) to authenticated;

do $$ begin
  alter publication supabase_realtime add table public.support_chat_messages;
exception when duplicate_object then null; when others then null; end $$;

commit;
