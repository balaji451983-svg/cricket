-- Contact-request workflow: request, accept/reject, and authorised phone dialing.
-- Numbers stay in team_private_details and are only returned by an RPC to the
-- team owner or to a participant with an accepted contact request.

create table if not exists public.contact_requests (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.chat_conversations(id) on delete cascade,
  requester_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'rejected')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint contact_requests_no_self check (requester_id <> recipient_id)
);

create index if not exists contact_requests_recipient_idx
  on public.contact_requests (recipient_id, status, created_at desc);
create index if not exists contact_requests_conversation_idx
  on public.contact_requests (conversation_id, created_at desc);
create unique index if not exists contact_requests_one_pending_idx
  on public.contact_requests (conversation_id, requester_id)
  where status = 'pending';

alter table public.contact_requests enable row level security;

drop policy if exists "contact_requests_select_participants" on public.contact_requests;
create policy "contact_requests_select_participants"
  on public.contact_requests for select
  using (auth.uid() = requester_id or auth.uid() = recipient_id);

drop policy if exists "contact_requests_insert_requester" on public.contact_requests;
create policy "contact_requests_insert_requester"
  on public.contact_requests for insert
  with check (auth.uid() = requester_id);

drop policy if exists "contact_requests_update_recipient" on public.contact_requests;
create policy "contact_requests_update_recipient"
  on public.contact_requests for update
  using (auth.uid() = recipient_id)
  with check (auth.uid() = recipient_id);

-- Resolve the two account owners behind a conversation.
create or replace function public.contact_request_recipient(p_conversation_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  c public.chat_conversations%rowtype;
  v_partner_owner uuid;
begin
  select * into c from public.chat_conversations where id = p_conversation_id;
  if c.id is null then
    raise exception 'CONVERSATION_NOT_FOUND' using errcode = 'P0002';
  end if;
  select owner_id into v_partner_owner from public.teams where id = c.partner_team_id;
  if auth.uid() = c.owner_id then
    return v_partner_owner;
  elsif auth.uid() = v_partner_owner then
    return c.owner_id;
  end if;
  raise exception 'NOT_A_CONVERSATION_PARTICIPANT' using errcode = '42501';
end;
$$;

revoke all on function public.contact_request_recipient(uuid) from public;
grant execute on function public.contact_request_recipient(uuid) to authenticated;

create or replace function public.send_contact_request(p_conversation_id uuid)
returns public.contact_requests
language plpgsql
security definer
set search_path = public
as $$
declare
  v_recipient uuid;
  v_request public.contact_requests;
begin
  if auth.uid() is null then
    raise exception 'AUTH_REQUIRED' using errcode = '42501';
  end if;
  v_recipient := public.contact_request_recipient(p_conversation_id);
  if v_recipient is null or v_recipient = auth.uid() then
    raise exception 'CONTACT_REQUEST_RECIPIENT_UNAVAILABLE' using errcode = '22023';
  end if;
  if exists (
    select 1 from public.contact_requests
    where conversation_id = p_conversation_id
      and requester_id = auth.uid()
      and status = 'pending'
  ) then
    raise exception 'CONTACT_REQUEST_ALREADY_PENDING' using errcode = 'P0001';
  end if;
  insert into public.contact_requests (conversation_id, requester_id, recipient_id)
  values (p_conversation_id, auth.uid(), v_recipient)
  returning * into v_request;

  insert into public.notifications (user_id, title, body)
  values (v_recipient, 'New contact request', 'A team captain wants to exchange contact details for your match conversation.');

  return v_request;
end;
$$;

revoke all on function public.send_contact_request(uuid) from public;
grant execute on function public.send_contact_request(uuid) to authenticated;

create or replace function public.respond_to_contact_request(p_request_id uuid, p_accept boolean)
returns public.contact_requests
language plpgsql
security definer
set search_path = public
as $$
declare
  v_request public.contact_requests;
  v_status text;
begin
  if auth.uid() is null then
    raise exception 'AUTH_REQUIRED' using errcode = '42501';
  end if;
  update public.contact_requests
  set status = case when p_accept then 'accepted' else 'rejected' end,
      updated_at = now()
  where id = p_request_id
    and recipient_id = auth.uid()
    and status = 'pending'
  returning * into v_request;
  if v_request.id is null then
    raise exception 'CONTACT_REQUEST_NOT_PENDING' using errcode = 'P0001';
  end if;
  v_status := v_request.status;

  insert into public.notifications (user_id, title, body)
  values (
    v_request.requester_id,
    case when v_status = 'accepted' then 'Contact request accepted' else 'Contact request declined' end,
    case when v_status = 'accepted'
      then 'The other captain accepted your contact request. You can now call the saved team number.'
      else 'The other captain declined your contact request.' end
  );

  return v_request;
end;
$$;

revoke all on function public.respond_to_contact_request(uuid, boolean) from public;
grant execute on function public.respond_to_contact_request(uuid, boolean) to authenticated;

-- Only the owner or an accepted contact-request participant receives the number.
create or replace function public.get_authorized_team_contact(p_team_id uuid)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_owner uuid;
  v_contact text;
  v_allowed boolean := false;
begin
  if auth.uid() is null then
    raise exception 'AUTH_REQUIRED' using errcode = '42501';
  end if;
  select owner_id into v_owner from public.teams where id = p_team_id;
  if v_owner is null then
    raise exception 'TEAM_NOT_FOUND' using errcode = 'P0002';
  end if;
  if v_owner = auth.uid() then
    v_allowed := true;
  else
    select exists (
      select 1
      from public.contact_requests cr
      join public.chat_conversations cc on cc.id = cr.conversation_id
      where cr.status = 'accepted'
        and ((cr.requester_id = auth.uid() and cr.recipient_id = v_owner)
          or (cr.recipient_id = auth.uid() and cr.requester_id = v_owner))
        and (cc.team_id = p_team_id or cc.partner_team_id = p_team_id)
    ) into v_allowed;
  end if;
  if not v_allowed then
    raise exception 'CONTACT_NOT_AUTHORIZED' using errcode = '42501';
  end if;
  select captain_contact into v_contact
  from public.team_private_details where team_id = p_team_id;
  return coalesce(v_contact, '');
end;
$$;

revoke all on function public.get_authorized_team_contact(uuid) from public;
grant execute on function public.get_authorized_team_contact(uuid) to authenticated;

notify pgrst, 'reload schema';
