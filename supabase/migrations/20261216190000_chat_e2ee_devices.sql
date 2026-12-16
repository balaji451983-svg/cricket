-- Phase 2 E2EE: device public-key directory.
-- Private keys never leave the device. Only the public JWK is stored.

begin;

create table if not exists public.chat_devices (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  device_id text not null check (length(device_id) between 8 and 128),
  public_key_jwk jsonb not null,
  label text not null default '',
  created_at timestamp with time zone not null default now(),
  last_seen_at timestamp with time zone not null default now(),
  unique (user_id, device_id)
);

alter table public.chat_devices enable row level security;
revoke all on table public.chat_devices from public, anon;
grant select, insert, update, delete on table public.chat_devices to authenticated;

drop policy if exists chat_devices_select_own on public.chat_devices;
create policy chat_devices_select_own on public.chat_devices
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists chat_devices_insert_own on public.chat_devices;
create policy chat_devices_insert_own on public.chat_devices
  for insert to authenticated with check (user_id = (select auth.uid()));

drop policy if exists chat_devices_update_own on public.chat_devices;
create policy chat_devices_update_own on public.chat_devices
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

drop policy if exists chat_devices_delete_own on public.chat_devices;
create policy chat_devices_delete_own on public.chat_devices
  for delete to authenticated using (user_id = (select auth.uid()));

-- Return the public keys of every device belonging to either team owner in a
-- conversation. Caller must be a participant.
create or replace function public.get_chat_device_keys(p_conversation_id uuid)
returns table(user_id uuid, device_id text, public_key_jwk jsonb)
language sql
stable
security definer
set search_path = ''
as $$
  select device.user_id, device.device_id, device.public_key_jwk
  from public.chat_devices as device
  where device.user_id in (
    select distinct team.owner_id
    from public.chat_conversations as conversation
    join public.teams as team
      on team.id in (conversation.team_id, conversation.partner_team_id)
    where conversation.id = p_conversation_id
      and (
        conversation.owner_id = auth.uid()
        or exists (
          select 1 from public.teams as own_team
          where own_team.id in (conversation.team_id, conversation.partner_team_id)
            and own_team.owner_id = auth.uid()
        )
      )
  )
  order by device.user_id, device.created_at, device.device_id;
$$;

revoke all on function public.get_chat_device_keys(uuid) from public, anon;
grant execute on function public.get_chat_device_keys(uuid) to authenticated;

commit;
