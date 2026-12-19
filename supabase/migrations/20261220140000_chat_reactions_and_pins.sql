-- WhatsApp-style chat features on the existing schema:
--   * message reactions (one row per user/message/emoji)
--   * message pinning by either conversation participant
-- Reuses chat_messages + chat_conversations. RLS stays enabled everywhere.

begin;

-- ---------------------------------------------------------------------------
-- 1. Reactions
-- ---------------------------------------------------------------------------
create table if not exists public.chat_message_reactions (
  message_id uuid not null references public.chat_messages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  emoji text not null check (char_length(emoji) between 1 and 16),
  created_at timestamp with time zone not null default now(),
  primary key (message_id, user_id, emoji)
);

create index if not exists chat_message_reactions_message_idx
  on public.chat_message_reactions (message_id);

alter table public.chat_message_reactions enable row level security;
revoke all on table public.chat_message_reactions from public, anon;
revoke update, truncate, references, trigger on table public.chat_message_reactions from authenticated;
grant select, insert, delete on table public.chat_message_reactions to authenticated;

drop policy if exists chat_message_reactions_select_participant on public.chat_message_reactions;
create policy chat_message_reactions_select_participant on public.chat_message_reactions
  for select to authenticated
  using (
    user_id = (select auth.uid())
    or exists (
      select 1 from public.chat_messages as message
      where message.id = chat_message_reactions.message_id
        and public.is_chat_conversation_participant(message.conversation_id)
    )
  );

drop policy if exists chat_message_reactions_insert_own on public.chat_message_reactions;
create policy chat_message_reactions_insert_own on public.chat_message_reactions
  for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and exists (
      select 1 from public.chat_messages as message
      where message.id = chat_message_reactions.message_id
        and public.is_chat_conversation_participant(message.conversation_id)
    )
  );

drop policy if exists chat_message_reactions_delete_own on public.chat_message_reactions;
create policy chat_message_reactions_delete_own on public.chat_message_reactions
  for delete to authenticated
  using (user_id = (select auth.uid()));

-- ---------------------------------------------------------------------------
-- 2. Pinning (either participant may pin one of the conversation's messages)
-- ---------------------------------------------------------------------------
alter table public.chat_messages
  add column if not exists pinned_at timestamp with time zone,
  add column if not exists pinned_by uuid references auth.users(id) on delete set null;

drop policy if exists chat_messages_update_pin_participant on public.chat_messages;
create policy chat_messages_update_pin_participant on public.chat_messages
  for update to authenticated
  using (public.is_chat_conversation_participant(conversation_id))
  with check (public.is_chat_conversation_participant(conversation_id));

-- Non-senders may only change the pin columns; senders keep their edit/delete
-- rights. Identity columns stay immutable for everyone.
create or replace function public.enforce_chat_message_immutability()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if new.id <> old.id
     or new.conversation_id <> old.conversation_id
     or new.user_id <> old.user_id
     or new.created_at <> old.created_at
     or coalesce(new.client_id, '00000000-0000-0000-0000-000000000000'::uuid)
        <> coalesce(old.client_id, '00000000-0000-0000-0000-000000000000'::uuid) then
    raise exception using errcode = 'P0001', message = 'CHAT_MESSAGE_IMMUTABLE';
  end if;
  if v_uid is not null and old.user_id <> v_uid then
    -- A participant who is not the sender may only pin or unpin.
    if new.encryption is distinct from old.encryption
       or new.message_type is distinct from old.message_type
       or new.content is distinct from old.content
       or new.deleted_at is distinct from old.deleted_at
       or new.edited_at is distinct from old.edited_at
       or new.reply_to is distinct from old.reply_to
       or new.attachment_path is distinct from old.attachment_path
       or new.pinned_at is not distinct from old.pinned_at then
      raise exception using errcode = 'P0001', message = 'CHAT_MESSAGE_IMMUTABLE';
    end if;
    return new;
  end if;
  if old.deleted_at is not null then
    if new.encryption is distinct from old.encryption
       or new.message_type is distinct from old.message_type
       or new.deleted_at is distinct from old.deleted_at then
      raise exception using errcode = 'P0001', message = 'CHAT_MESSAGE_DELETED';
    end if;
  end if;
  if old.edited_at is not null and new.edited_at is distinct from old.edited_at then
    raise exception using errcode = 'P0001', message = 'CHAT_MESSAGE_IMMUTABLE';
  end if;
  return new;
end;
$$;

revoke all on function public.enforce_chat_message_immutability() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Realtime
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'chat_message_reactions'
  ) then
    alter publication supabase_realtime add table public.chat_message_reactions;
  end if;
end $$;

notify pgrst, 'reload schema';
commit;
