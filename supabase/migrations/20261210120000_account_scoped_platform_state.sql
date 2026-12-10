alter table public.profiles
  add column if not exists phone text,
  add column if not exists role text,
  add column if not exists experience text,
  add column if not exists bio text,
  add column if not exists preferences jsonb not null default '{"language":"en","theme":"light"}'::jsonb,
  add column if not exists app_state jsonb not null default '{}'::jsonb;

alter table public.teams
  add column if not exists ball_type text,
  add column if not exists available boolean not null default false,
  add column if not exists available_dates date[] not null default '{}',
  add column if not exists preferred_ground text,
  add column if not exists players_count integer not null default 0 check (players_count between 0 and 100),
  add column if not exists experience text,
  add column if not exists description text;

alter table public.match_requests
  add column if not exists message text,
  add column if not exists format text,
  add column if not exists match_type text;

alter table public.matches
  add column if not exists format text,
  add column if not exists match_type text;

drop policy if exists "matches_delete_creator" on public.matches;
create policy "matches_delete_creator"
  on public.matches for delete to authenticated
  using (
    created_by = (select auth.uid())
    and exists (
      select 1
      from public.teams as t
      where t.id = matches.home_team_id
        and t.owner_id = (select auth.uid())
    )
  );

alter table public.chat_conversations
  add column if not exists partner_team_id uuid references public.teams(id) on delete set null;

alter table public.chat_messages
  add column if not exists attachment_path text;

create unique index if not exists chat_conversations_team_pair_idx
  on public.chat_conversations(team_id, partner_team_id)
  where team_id is not null and partner_team_id is not null;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'team-chat-attachments',
  'team-chat-attachments',
  false,
  5242880,
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
on conflict (id) do nothing;

alter table public.profiles enable row level security;

drop policy if exists "profiles_read_own" on public.profiles;
create policy "profiles_read_own"
  on public.profiles for select to authenticated
  using (id = (select auth.uid()));

drop policy if exists "profiles_update_own" on public.profiles;
create policy "profiles_update_own"
  on public.profiles for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

drop policy if exists "notifications_insert_own" on public.notifications;
create policy "notifications_insert_own"
  on public.notifications for insert to authenticated
  with check (user_id = (select auth.uid()));

create or replace function public.notify_match_request_participants()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  recipient_id uuid;
  source_team_name text;
begin
  if tg_op = 'INSERT' then
    select t.owner_id
      into recipient_id
      from public.teams as t
      where t.id = new.target_team_id;
    if recipient_id is not null and recipient_id <> auth.uid() then
      insert into public.notifications (user_id, title, body)
      values (
        recipient_id,
        'New match request',
        concat('A team has proposed a match for ', coalesce(new.proposed_at::text, 'a date to be confirmed'), '.')
      );
    end if;
    return new;
  end if;

  if new.status is distinct from old.status and new.status in ('accepted', 'rejected') then
    select t.owner_id, t.name
      into recipient_id, source_team_name
      from public.teams as t
      where t.id = new.source_team_id;
    if recipient_id is not null and recipient_id <> auth.uid() then
      insert into public.notifications (user_id, title, body)
      values (
        recipient_id,
        concat('Match request ', new.status),
        concat(coalesce(source_team_name, 'Your team'), ' received a ', new.status, ' response.')
      );
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists match_request_notification_created on public.match_requests;
create trigger match_request_notification_created
  after insert on public.match_requests
  for each row execute function public.notify_match_request_participants();

drop trigger if exists match_request_notification_status_changed on public.match_requests;
create trigger match_request_notification_status_changed
  after update of status on public.match_requests
  for each row execute function public.notify_match_request_participants();

drop policy if exists "team_chat_conversations_read_owner" on public.chat_conversations;
create policy "team_chat_conversations_read_owner"
  on public.chat_conversations for select to authenticated
  using (
    owner_id = (select auth.uid())
    or exists (
      select 1
      from public.team_members as tm
      where tm.team_id = chat_conversations.team_id
        and tm.user_id = (select auth.uid())
    )
    or exists (
      select 1
      from public.match_requests as r
      join public.teams as source_team on source_team.id = r.source_team_id
      join public.teams as target_team on target_team.id = r.target_team_id
      where r.status = 'accepted'
        and chat_conversations.team_id = r.source_team_id
        and chat_conversations.partner_team_id = r.target_team_id
        and (source_team.owner_id = (select auth.uid()) or target_team.owner_id = (select auth.uid()))
    )
  );

drop policy if exists "team_chat_conversations_create_owner" on public.chat_conversations;
create policy "team_chat_conversations_create_owner"
  on public.chat_conversations for insert to authenticated
  with check (
    owner_id = (select auth.uid())
    and (
      (chat_conversations.partner_team_id is null and (
        chat_conversations.team_id is null
        or exists (select 1 from public.teams as t where t.id = chat_conversations.team_id and t.owner_id = (select auth.uid()))
        or exists (select 1 from public.team_members as tm where tm.team_id = chat_conversations.team_id and tm.user_id = (select auth.uid()))
      ))
      or exists (
        select 1
        from public.match_requests as r
        join public.teams as source_team on source_team.id = r.source_team_id
        join public.teams as target_team on target_team.id = r.target_team_id
        where r.status = 'accepted'
          and chat_conversations.team_id = r.source_team_id
          and chat_conversations.partner_team_id = r.target_team_id
          and (source_team.owner_id = (select auth.uid()) or target_team.owner_id = (select auth.uid()))
      )
    )
  );

drop policy if exists "team_chat_messages_read_owner" on public.chat_messages;
create policy "team_chat_messages_read_owner"
  on public.chat_messages for select to authenticated
  using (
    user_id = (select auth.uid())
    or exists (
      select 1
      from public.chat_conversations as c
      left join public.team_members as tm on tm.team_id = c.team_id
      where c.id = chat_messages.conversation_id
        and (c.owner_id = (select auth.uid()) or tm.user_id = (select auth.uid()))
    )
    or exists (
      select 1
      from public.chat_conversations as c
      join public.match_requests as r
        on r.source_team_id = c.team_id
        and r.target_team_id = c.partner_team_id
        and r.status = 'accepted'
      join public.teams as source_team on source_team.id = r.source_team_id
      join public.teams as target_team on target_team.id = r.target_team_id
      where c.id = chat_messages.conversation_id
        and (source_team.owner_id = (select auth.uid()) or target_team.owner_id = (select auth.uid()))
    )
  );

drop policy if exists "team_chat_messages_create_owner" on public.chat_messages;
create policy "team_chat_messages_create_owner"
  on public.chat_messages for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and (
      exists (
        select 1
        from public.chat_conversations as c
        left join public.team_members as tm on tm.team_id = c.team_id
        where c.id = chat_messages.conversation_id
          and (c.owner_id = (select auth.uid()) or tm.user_id = (select auth.uid()))
      )
      or exists (
        select 1
        from public.chat_conversations as c
        join public.match_requests as r
          on r.source_team_id = c.team_id
          and r.target_team_id = c.partner_team_id
          and r.status = 'accepted'
        join public.teams as source_team on source_team.id = r.source_team_id
        join public.teams as target_team on target_team.id = r.target_team_id
        where c.id = chat_messages.conversation_id
          and (source_team.owner_id = (select auth.uid()) or target_team.owner_id = (select auth.uid()))
      )
    )
  );

create or replace function public.touch_team_chat_updated_at()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.chat_conversations
    set updated_at = now()
    where id = new.conversation_id;
  return new;
end;
$$;

drop trigger if exists team_chat_message_updates_conversation on public.chat_messages;
create trigger team_chat_message_updates_conversation
  after insert on public.chat_messages
  for each row execute function public.touch_team_chat_updated_at();

drop policy if exists "team_chat_attachments_read" on storage.objects;
create policy "team_chat_attachments_read"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'team-chat-attachments'
    and exists (
      select 1
      from public.chat_conversations as c
      where c.id::text = (storage.foldername(name))[1]
    )
  );

drop policy if exists "team_chat_attachments_upload" on storage.objects;
create policy "team_chat_attachments_upload"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'team-chat-attachments'
    and (storage.foldername(name))[2] = (select auth.uid())::text
    and exists (
      select 1
      from public.chat_conversations as c
      where c.id::text = (storage.foldername(name))[1]
    )
  );

drop policy if exists "team_chat_attachments_delete_own" on storage.objects;
create policy "team_chat_attachments_delete_own"
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'team-chat-attachments'
    and (storage.foldername(name))[2] = (select auth.uid())::text
    and exists (
      select 1
      from public.chat_conversations as c
      where c.id::text = (storage.foldername(name))[1]
    )
  );
