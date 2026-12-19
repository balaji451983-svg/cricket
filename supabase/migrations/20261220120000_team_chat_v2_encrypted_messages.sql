-- Team chat v2: server-stored end-to-end encrypted messages, delivery/read
-- receipts, device key backup, and participant RLS.
--
-- The server only ever stores ciphertext envelopes in chat_messages.encryption.
-- Plaintext and private keys stay on the users' devices.

begin;

-- ---------------------------------------------------------------------------
-- 0. Participant helper (security definer avoids RLS recursion)
-- ---------------------------------------------------------------------------
create or replace function public.is_chat_conversation_participant(p_conversation_id uuid, p_user_id uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.chat_conversations as conversation
    where conversation.id = p_conversation_id
      and p_user_id is not null
      and (
        conversation.owner_id = p_user_id
        or exists (
          select 1 from public.teams as team
          where team.id in (conversation.team_id, conversation.partner_team_id)
            and team.owner_id = p_user_id
        )
      )
  );
$$;

revoke all on function public.is_chat_conversation_participant(uuid, uuid) from public, anon;
grant execute on function public.is_chat_conversation_participant(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 1. chat_messages: encrypted payload columns
-- ---------------------------------------------------------------------------
alter table public.chat_messages
  add column if not exists client_id uuid,
  add column if not exists message_type jsonb not null default '{"v":2,"kind":"text"}'::jsonb,
  add column if not exists encryption jsonb,
  add column if not exists reply_to uuid references public.chat_messages(id) on delete set null,
  add column if not exists edited_at timestamp with time zone,
  add column if not exists deleted_at timestamp with time zone;

alter table public.chat_messages alter column content drop not null;

-- v2 rows carry only ciphertext; a row can never be both plaintext and
-- encrypted, and it must carry at least one payload.
alter table public.chat_messages drop constraint if exists chat_messages_content_check;
alter table public.chat_messages drop constraint if exists chat_messages_payload_check;
alter table public.chat_messages
  add constraint chat_messages_payload_check check (
    (content is not null and length(content) between 1 and 10000)
    or (encryption is not null and jsonb_typeof(encryption) = 'object')
  );
alter table public.chat_messages drop constraint if exists chat_messages_no_dual_payload;
alter table public.chat_messages
  add constraint chat_messages_no_dual_payload check (content is null or encryption is null);

create unique index if not exists chat_messages_client_id_key
  on public.chat_messages (conversation_id, user_id, client_id)
  where client_id is not null;
create index if not exists chat_messages_conversation_created_idx
  on public.chat_messages (conversation_id, created_at desc);
create index if not exists chat_messages_user_created_idx
  on public.chat_messages (user_id, created_at desc);

-- Participants can see the conversation's messages. Insert is restricted to
-- the signed-in user's own rows in a conversation they participate in.
drop policy if exists chat_messages_select_participant on public.chat_messages;
create policy chat_messages_select_participant on public.chat_messages
  for select to authenticated
  using (public.is_chat_conversation_participant(conversation_id));

drop policy if exists chat_messages_insert_participant on public.chat_messages;
create policy chat_messages_insert_participant on public.chat_messages
  for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and public.is_chat_conversation_participant(conversation_id)
  );

-- Only the sender can edit or soft-delete their own message; a trigger keeps
-- identity columns immutable.
drop policy if exists chat_messages_update_sender on public.chat_messages;
create policy chat_messages_update_sender on public.chat_messages
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (
    user_id = (select auth.uid())
    and public.is_chat_conversation_participant(conversation_id)
  );

revoke all on table public.chat_messages from public, anon;
revoke delete, truncate, references, trigger on table public.chat_messages from authenticated;
grant select, insert, update on table public.chat_messages to authenticated;

-- ---------------------------------------------------------------------------
-- 2. Immutable identity columns + edit/delete semantics for chat_messages
-- ---------------------------------------------------------------------------
-- (immutability trigger below)
create or replace function public.enforce_chat_message_immutability()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.id <> old.id
     or new.conversation_id <> old.conversation_id
     or new.user_id <> old.user_id
     or new.created_at <> old.created_at
     or coalesce(new.client_id, '00000000-0000-0000-0000-000000000000'::uuid)
        <> coalesce(old.client_id, '00000000-0000-0000-0000-000000000000'::uuid) then
    raise exception using errcode = 'P0001', message = 'CHAT_MESSAGE_IMMUTABLE';
  end if;
  if old.deleted_at is not null then
    -- A deleted message is a tombstone: only the edited timestamp may settle.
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
drop trigger if exists chat_messages_immutable on public.chat_messages;
create trigger chat_messages_immutable
  before update on public.chat_messages
  for each row execute function public.enforce_chat_message_immutability();

-- ---------------------------------------------------------------------------
-- 3. Delivery / read receipts
-- ---------------------------------------------------------------------------
create table if not exists public.chat_message_receipts (
  message_id uuid not null references public.chat_messages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  delivered_at timestamp with time zone,
  read_at timestamp with time zone,
  primary key (message_id, user_id)
);

create index if not exists chat_message_receipts_user_idx
  on public.chat_message_receipts (user_id, message_id);

alter table public.chat_message_receipts enable row level security;
revoke all on table public.chat_message_receipts from public, anon;
revoke delete, truncate, references, trigger on table public.chat_message_receipts from authenticated;
grant select, insert, update on table public.chat_message_receipts to authenticated;

drop policy if exists chat_message_receipts_select_participant on public.chat_message_receipts;
create policy chat_message_receipts_select_participant on public.chat_message_receipts
  for select to authenticated
  using (
    user_id = (select auth.uid())
    or exists (
      select 1 from public.chat_messages as message
      where message.id = chat_message_receipts.message_id
        and public.is_chat_conversation_participant(message.conversation_id)
    )
  );

drop policy if exists chat_message_receipts_insert_own on public.chat_message_receipts;
create policy chat_message_receipts_insert_own on public.chat_message_receipts
  for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and exists (
      select 1 from public.chat_messages as message
      where message.id = chat_message_receipts.message_id
        and message.user_id <> (select auth.uid())
        and public.is_chat_conversation_participant(message.conversation_id)
    )
  );

drop policy if exists chat_message_receipts_update_own on public.chat_message_receipts;
create policy chat_message_receipts_update_own on public.chat_message_receipts
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

-- Never let a receipt say "read" without a delivery time.
create or replace function public.touch_chat_receipt_timestamps()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.delivered_at is null and (tg_op = 'INSERT' or new.read_at is not null) then
    new.delivered_at := now();
  end if;
  if new.read_at is not null and new.delivered_at is not null and new.read_at < new.delivered_at then
    new.read_at := new.delivered_at;
  end if;
  return new;
end;
$$;

revoke all on function public.touch_chat_receipt_timestamps() from public, anon, authenticated;
drop trigger if exists chat_message_receipts_timestamps on public.chat_message_receipts;
create trigger chat_message_receipts_timestamps
  before insert or update on public.chat_message_receipts
  for each row execute function public.touch_chat_receipt_timestamps();

-- ---------------------------------------------------------------------------
-- 4. Device key backup (passphrase-wrapped, ciphertext only)
-- ---------------------------------------------------------------------------
create table if not exists public.chat_key_backups (
  user_id uuid not null references auth.users(id) on delete cascade,
  device_id text not null check (length(device_id) between 8 and 128),
  wrapped_key jsonb not null,
  kdf text not null default 'PBKDF2-SHA256',
  created_at timestamp with time zone not null default now(),
  updated_at timestamp with time zone not null default now(),
  primary key (user_id, device_id)
);

alter table public.chat_key_backups enable row level security;
revoke all on table public.chat_key_backups from public, anon;
grant select, insert, update, delete on table public.chat_key_backups to authenticated;

drop policy if exists chat_key_backups_select_own on public.chat_key_backups;
create policy chat_key_backups_select_own on public.chat_key_backups
  for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists chat_key_backups_insert_own on public.chat_key_backups;
create policy chat_key_backups_insert_own on public.chat_key_backups
  for insert to authenticated with check (user_id = (select auth.uid()));
drop policy if exists chat_key_backups_update_own on public.chat_key_backups;
create policy chat_key_backups_update_own on public.chat_key_backups
  for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
drop policy if exists chat_key_backups_delete_own on public.chat_key_backups;
create policy chat_key_backups_delete_own on public.chat_key_backups
  for delete to authenticated using (user_id = (select auth.uid()));

-- ---------------------------------------------------------------------------
-- 5. Realtime publication for receipts + read markers
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'chat_message_receipts'
  ) then
    alter publication supabase_realtime add table public.chat_message_receipts;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'chat_conversation_reads'
  ) then
    alter publication supabase_realtime add table public.chat_conversation_reads;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 6. RPCs: peer team info + device registration status
-- ---------------------------------------------------------------------------
create or replace function public.get_team_chat_peer_info(p_conversation_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_conversation public.chat_conversations%rowtype;
  v_own_team_id uuid;
  v_peer_team_id uuid;
  v_peer jsonb;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;
  select * into v_conversation from public.chat_conversations where id = p_conversation_id;
  if not found or not public.is_chat_conversation_participant(p_conversation_id) then
    raise exception using errcode = '42501', message = 'CHAT_PARTICIPANT_REQUIRED';
  end if;
  select team.id into v_own_team_id
  from public.teams as team
  where team.id in (v_conversation.team_id, v_conversation.partner_team_id)
    and team.owner_id = auth.uid()
  order by (team.id = v_conversation.team_id) desc
  limit 1;
  v_peer_team_id := case when v_own_team_id = v_conversation.team_id
    then v_conversation.partner_team_id else v_conversation.team_id end;
  select jsonb_build_object(
    'conversation_id', v_conversation.id,
    'own_team_id', v_own_team_id,
    'peer_team_id', v_peer_team_id,
    'peer_owner_id', team.owner_id,
    'name', team.name,
    'location', team.location,
    'format', team.format,
    'ball_type', team.ball_type,
    'players_count', team.players_count,
    'experience', team.experience,
    'preferred_ground', team.preferred_ground,
    'ground_map_url', team.ground_map_url,
    'available', team.available,
    'available_dates', to_jsonb(team.available_dates),
    'avatar', team.avatar,
    'logo_path', team.logo_path,
    'captain_name', team.captain_name,
    'roster_count', case when jsonb_typeof(team.roster) = 'array' then jsonb_array_length(team.roster) else 0 end,
    'description', team.description,
    'accepted_requests', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', request.id, 'status', request.status,
        'source_team_id', request.source_team_id, 'target_team_id', request.target_team_id,
        'proposed_date', request.proposed_date, 'proposed_at', request.proposed_at,
        'venue', request.venue, 'format', request.format, 'match_type', request.match_type,
        'overs', request.overs, 'duration_minutes', request.duration_minutes,
        'playing_xi_size', request.playing_xi_size, 'created_at', request.created_at))
      from public.match_requests as request
      where request.status = 'accepted'
        and ((request.source_team_id = v_conversation.team_id and request.target_team_id = v_conversation.partner_team_id)
          or (request.source_team_id = v_conversation.partner_team_id and request.target_team_id = v_conversation.team_id))
    ), '[]'::jsonb),
    'pending_requests', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', request.id, 'status', request.status,
        'source_team_id', request.source_team_id, 'target_team_id', request.target_team_id,
        'proposed_date', request.proposed_date, 'proposed_at', request.proposed_at,
        'venue', request.venue, 'format', request.format, 'overs', request.overs,
        'duration_minutes', request.duration_minutes, 'created_at', request.created_at))
      from public.match_requests as request
      where request.status = 'pending'
        and ((request.source_team_id = v_conversation.team_id and request.target_team_id = v_conversation.partner_team_id)
          or (request.source_team_id = v_conversation.partner_team_id and request.target_team_id = v_conversation.team_id))
    ), '[]'::jsonb)
  )
  into v_peer
  from public.teams as team
  where team.id = v_peer_team_id;
  return coalesce(v_peer, '{}'::jsonb);
end;
$$;

revoke all on function public.get_team_chat_peer_info(uuid) from public, anon;
grant execute on function public.get_team_chat_peer_info(uuid) to authenticated;

create or replace function public.get_chat_device_status(p_conversation_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_peer_count integer := 0;
  v_peer_last_seen timestamp with time zone;
  v_own_count integer := 0;
begin
  if auth.uid() is null or not public.is_chat_conversation_participant(p_conversation_id) then
    raise exception using errcode = '42501', message = 'CHAT_PARTICIPANT_REQUIRED';
  end if;
  select count(*), max(device.last_seen_at)
    into v_peer_count, v_peer_last_seen
  from public.chat_devices as device
  where device.user_id <> auth.uid()
    and device.user_id in (
      select distinct team.owner_id
      from public.chat_conversations as conversation
      join public.teams as team on team.id in (conversation.team_id, conversation.partner_team_id)
      where conversation.id = p_conversation_id
    );
  select count(*) into v_own_count
  from public.chat_devices as device
  where device.user_id = auth.uid();
  return jsonb_build_object(
    'peer_device_count', v_peer_count,
    'peer_last_seen_at', v_peer_last_seen,
    'own_device_count', v_own_count
  );
end;
$$;

revoke all on function public.get_chat_device_status(uuid) from public, anon;
grant execute on function public.get_chat_device_status(uuid) to authenticated;

create or replace function public.has_chat_key_backup(p_device_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.chat_key_backups
    where user_id = auth.uid() and device_id = p_device_id
  );
$$;

revoke all on function public.has_chat_key_backup(text) from public, anon;
grant execute on function public.has_chat_key_backup(text) to authenticated;

notify pgrst, 'reload schema';
commit;
