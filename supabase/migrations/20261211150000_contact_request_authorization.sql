-- Authorised contact sharing for team conversations.
-- The contact-request workflow already exists as chat_call_requests
-- (send_chat_call_request / respond_to_chat_call_request). This migration adds
-- the missing read path: a captain can only receive the other team's saved
-- number after an accepted contact (call) request in that conversation.

drop function if exists public.get_authorized_team_contact(uuid);

create or replace function public.get_authorized_team_contact(
  p_conversation_id uuid,
  p_team_id uuid
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  c public.chat_conversations%rowtype;
  v_partner_owner uuid;
  v_target_owner uuid;
  v_allowed boolean := false;
  v_contact text;
begin
  if auth.uid() is null then
    raise exception 'AUTH_REQUIRED' using errcode = '42501';
  end if;

  select * into c from public.chat_conversations where id = p_conversation_id;
  if c.id is null then
    raise exception 'CONVERSATION_NOT_FOUND' using errcode = 'P0002';
  end if;

  select owner_id into v_partner_owner from public.teams where id = c.partner_team_id;
  select owner_id into v_target_owner from public.teams where id = p_team_id;

  if v_target_owner is null then
    raise exception 'TEAM_NOT_FOUND' using errcode = 'P0002';
  end if;
  if auth.uid() not in (c.owner_id, v_partner_owner)
     or p_team_id not in (c.team_id, c.partner_team_id) then
    raise exception 'NOT_A_CONVERSATION_PARTICIPANT' using errcode = '42501';
  end if;

  if v_target_owner = auth.uid() then
    v_allowed := true;
  else
    select exists (
      select 1
      from public.chat_call_requests cr
      where cr.conversation_id = p_conversation_id
        and cr.status = 'accepted'
        and cr.requested_by = auth.uid()
        and cr.recipient_id = v_target_owner
    ) into v_allowed;
  end if;

  if not v_allowed then
    raise exception 'CONTACT_NOT_AUTHORIZED' using errcode = '42501';
  end if;

  select captain_contact into v_contact
  from public.team_private_details
  where team_id = p_team_id;

  return coalesce(v_contact, '');
end;
$$;

revoke all on function public.get_authorized_team_contact(uuid, uuid) from public;
grant execute on function public.get_authorized_team_contact(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
