-- Chat notifications carry the message they refer to, so tapping one can
-- open the conversation at that exact message instead of the chat list.

begin;

alter table public.notifications
  add column if not exists chat_message_id uuid references public.chat_messages(id) on delete set null;

create index if not exists notifications_chat_message_idx
  on public.notifications (chat_message_id)
  where chat_message_id is not null;

create or replace function public.notify_team_chat_recipient()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  recipient_id uuid;
  source_team_name text;
  target_team_name text;
begin
  select target_team.owner_id, source_team.name, target_team.name
    into recipient_id, source_team_name, target_team_name
  from public.chat_conversations as conversation
  join public.teams as source_team on source_team.id = conversation.team_id
  join public.teams as target_team on target_team.id = conversation.partner_team_id
  where conversation.id = new.conversation_id
    and exists (
      select 1 from public.match_requests as request
      where request.status = 'accepted'
        and request.source_team_id = conversation.team_id
        and request.target_team_id = conversation.partner_team_id
    );

  if new.user_id = recipient_id then
    select source_team.owner_id into recipient_id
    from public.chat_conversations as conversation
    join public.teams as source_team on source_team.id = conversation.team_id
    where conversation.id = new.conversation_id;
    source_team_name := target_team_name;
  end if;

  if recipient_id is not null and recipient_id <> new.user_id then
    insert into public.notifications(user_id, title, body, chat_message_id)
    values (
      recipient_id,
      'New team message',
      concat('You received a new message from ', coalesce(source_team_name, 'the opposing team'), '.'),
      new.id
    );
  end if;
  return new;
end;
$$;

revoke all on function public.notify_team_chat_recipient() from public, anon, authenticated;

commit;
