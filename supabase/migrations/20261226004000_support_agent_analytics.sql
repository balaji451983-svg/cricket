begin;

-- allow support_agent role rank (between read_only and support_manager)
create or replace function public.admin_role_rank(p_role text)
returns integer language sql immutable as $$
  select case p_role
    when 'read_only' then 1
    when 'support_agent' then 2
    when 'support_manager' then 2
    when 'moderator' then 3
    when 'admin' then 4
    when 'super_admin' then 5
    else 0
  end;
$$;

-- internal notes (staff only)
create table if not exists public.support_internal_notes (
  id uuid primary key default gen_random_uuid(),
  request_id uuid references public.support_requests(id) on delete cascade,
  ticket_id uuid references public.support_tickets(id) on delete cascade,
  agent_id uuid not null references public.profiles(id) on delete cascade,
  note text not null,
  created_at timestamptz not null default now()
);
alter table public.support_internal_notes enable row level security;
revoke all on table public.support_internal_notes from public, anon, authenticated;
grant select, insert on table public.support_internal_notes to authenticated;
drop policy if exists support_internal_notes_admin on public.support_internal_notes;
create policy support_internal_notes_admin on public.support_internal_notes for all to authenticated
using ((public.admin_role(auth.uid()) is not null))
with check ((public.admin_role(auth.uid()) is not null));

create or replace function public.admin_add_support_internal_note(p_request_id uuid, p_note text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_row public.support_internal_notes%rowtype; v_req public.support_requests%rowtype;
begin
  if public.admin_role(v_uid) is null then raise exception using errcode='42501', message='ADMIN_REQUIRED'; end if;
  if coalesce(trim(p_note),'')='' then raise exception using errcode='22023', message='NOTE_REQUIRED'; end if;
  select * into v_req from public.support_requests where id=p_request_id;
  insert into public.support_internal_notes(request_id, ticket_id, agent_id, note)
  values (p_request_id, v_req.support_ticket_id, v_uid, trim(p_note)) returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

create or replace function public.admin_list_support_internal_notes(p_request_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_rows jsonb;
begin
  if public.admin_role(auth.uid()) is null then raise exception using errcode='42501', message='ADMIN_REQUIRED'; end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc),'[]'::jsonb) into v_rows
  from (
    select n.*, p.display_name, p.email
    from public.support_internal_notes n left join public.profiles p on p.id=n.agent_id
    where n.request_id=p_request_id order by n.created_at desc limit 100
  ) x;
  return jsonb_build_object('items', v_rows);
end;
$$;

-- analytics
create or replace function public.admin_support_analytics()
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_result jsonb;
begin
  if public.admin_role(auth.uid()) is null then raise exception using errcode='42501', message='ADMIN_REQUIRED'; end if;
  select jsonb_build_object(
    'total_requests', (select count(*) from public.support_requests),
    'waiting_requests', (select count(*) from public.support_requests where status in ('submitted','waiting')),
    'active_conversations', (select count(*) from public.support_requests where status in ('connected','in_conversation','waiting_for_user')),
    'resolved_requests', (select count(*) from public.support_requests where status='resolved'),
    'rejected_requests', (select count(*) from public.support_requests where status='rejected'),
    'avg_rating', (select coalesce(round(avg(rating)::numeric,2),0) from public.support_ratings),
    'ratings_count', (select count(*) from public.support_ratings),
    'resolved_with_rating', (select count(*) from public.support_ratings),
    'recent_ratings', (
      select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc),'[]'::jsonb) from (
        select r.*, p.display_name as user_name from public.support_ratings r left join public.profiles p on p.id=r.user_id
        order by r.created_at desc limit 10
      ) x
    )
  ) into v_result;
  return v_result;
end;
$$;

-- make support RPCs allow support_agent (any admin role)
create or replace function public.admin_list_support_requests(p_status text default 'all')
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_rows jsonb;
begin
  if public.admin_role(auth.uid()) is null then raise exception using errcode='42501', message='ADMIN_REQUIRED'; end if;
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
  if public.admin_role(v_uid) is null then raise exception using errcode='42501', message='ADMIN_REQUIRED'; end if;
  select * into v_req from public.support_requests where id = p_request_id for update;
  if not found then raise exception using errcode='P0002', message='REQUEST_NOT_FOUND'; end if;
  if v_req.status not in ('submitted','waiting') then raise exception using errcode='22023', message='REQUEST_NOT_AVAILABLE'; end if;
  update public.support_requests
  set status='connected', assigned_agent_id=v_uid, accepted_at=now(), updated_at=now(), last_message_at=now()
  where id = p_request_id returning * into v_req;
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
  if public.admin_role(v_uid) is null then raise exception using errcode='42501', message='ADMIN_REQUIRED'; end if;
  if coalesce(trim(p_reason),'')='' then raise exception using errcode='22023', message='REASON_REQUIRED'; end if;
  update public.support_requests set status='rejected', rejected_at=now(), rejection_reason=trim(p_reason), updated_at=now(), assigned_agent_id=coalesce(assigned_agent_id,v_uid)
  where id=p_request_id and status in ('submitted','waiting') returning * into v_req;
  if not found then raise exception using errcode='22023', message='REQUEST_NOT_AVAILABLE'; end if;
  insert into public.notifications (user_id, title, body, payload)
  values (v_req.user_id, 'Support request update', 'Your support request was rejected. Reason: '||trim(p_reason),
    jsonb_build_object('kind','support_rejected','request_id',v_req.id));
  return to_jsonb(v_req);
end;
$$;

grant execute on function public.admin_add_support_internal_note(uuid,text) to authenticated;
grant execute on function public.admin_list_support_internal_notes(uuid) to authenticated;
grant execute on function public.admin_support_analytics() to authenticated;

commit;
