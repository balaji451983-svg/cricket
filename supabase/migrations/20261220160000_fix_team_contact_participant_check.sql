-- Fix NOT_A_CONVERSATION_PARTICIPANT for legitimate participants.
-- The old check only accepted the conversation owner_id and the partner
-- team's owner, so the owner of chat_conversations.team_id was rejected.
-- Now any owner of either team in the conversation is a participant.

begin;

create or replace function public.get_authorized_team_contact(p_conversation_id uuid, p_team_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  c public.chat_conversations%rowtype;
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
  select owner_id into v_target_owner from public.teams where id = p_team_id;
  if v_target_owner is null then
    raise exception 'TEAM_NOT_FOUND' using errcode = 'P0002';
  end if;
  if p_team_id not in (c.team_id, c.partner_team_id) or not (
    c.owner_id = auth.uid()
    or exists (
      select 1 from public.teams as team
      where team.id in (c.team_id, c.partner_team_id) and team.owner_id = auth.uid()
    )
  ) then
    raise exception 'NOT_A_CONVERSATION_PARTICIPANT' using errcode = '42501';
  end if;
  if v_target_owner = auth.uid() then
    v_allowed := true;
  else
    select exists (
      select 1 from public.chat_call_requests as request
      where request.conversation_id = p_conversation_id
        and request.status = 'accepted'
        and request.requested_by = auth.uid()
        and request.recipient_id = v_target_owner
    ) into v_allowed;
  end if;
  if not v_allowed then
    raise exception 'CONTACT_NOT_AUTHORIZED' using errcode = '42501';
  end if;
  select captain_contact into v_contact from public.team_private_details where team_id = p_team_id;
  return coalesce(v_contact, '');
end;
$$;

revoke all on function public.get_authorized_team_contact(uuid, uuid) from public, anon;
grant execute on function public.get_authorized_team_contact(uuid, uuid) to authenticated;

commit;
