create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  display_name text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create or replace function public.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, email, display_name)
  values (new.id, new.email, coalesce(new.raw_user_meta_data ->> 'display_name', ''))
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure public.handle_new_auth_user();

create table if not exists public.teams (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete cascade,
  name text not null,
  location text,
  format text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.team_members (
  team_id uuid not null references public.teams(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  member_role text not null default 'player',
  joined_at timestamptz not null default now(),
  primary key (team_id, user_id)
);

create table if not exists public.match_requests (
  id uuid primary key default gen_random_uuid(),
  created_by uuid not null references auth.users(id) on delete cascade,
  source_team_id uuid not null references public.teams(id) on delete cascade,
  target_team_id uuid not null references public.teams(id) on delete cascade,
  proposed_at timestamptz,
  venue text,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'rejected', 'cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (source_team_id <> target_team_id)
);

create table if not exists public.matches (
  id uuid primary key default gen_random_uuid(),
  created_by uuid not null references auth.users(id) on delete cascade,
  home_team_id uuid not null references public.teams(id) on delete cascade,
  away_team_id uuid not null references public.teams(id) on delete cascade,
  scheduled_at timestamptz not null,
  venue text,
  status text not null default 'scheduled' check (status in ('scheduled', 'completed', 'cancelled')),
  result text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (home_team_id <> away_team_id)
);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  title text not null,
  body text not null,
  read_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.chat_conversations (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete cascade,
  team_id uuid references public.teams(id) on delete cascade,
  title text not null default 'Team chat',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.chat_messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.chat_conversations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  content text not null check (length(content) between 1 and 10000),
  created_at timestamptz not null default now()
);

create table if not exists public.ai_conversations (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  title text not null default 'New cricket chat',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.ai_messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.ai_conversations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('user', 'assistant')),
  content text not null check (length(content) between 1 and 20000),
  created_at timestamptz not null default now()
);

create table if not exists public.gemini_admins (
  email text primary key check (email = lower(email)),
  created_at timestamptz not null default now()
);

insert into public.gemini_admins (email)
values ('balaji451983@gmail.com')
on conflict (email) do nothing;

create index if not exists team_members_user_id_idx on public.team_members(user_id);
create index if not exists match_requests_created_by_idx on public.match_requests(created_by);
create index if not exists matches_scheduled_at_idx on public.matches(scheduled_at);
create index if not exists notifications_user_created_idx on public.notifications(user_id, created_at desc);
create index if not exists chat_messages_conversation_created_idx on public.chat_messages(conversation_id, created_at);
create index if not exists ai_conversations_user_updated_idx on public.ai_conversations(user_id, updated_at desc);
create index if not exists ai_messages_conversation_created_idx on public.ai_messages(conversation_id, created_at);

alter table public.profiles enable row level security;
alter table public.teams enable row level security;
alter table public.team_members enable row level security;
alter table public.match_requests enable row level security;
alter table public.matches enable row level security;
alter table public.notifications enable row level security;
alter table public.chat_conversations enable row level security;
alter table public.chat_messages enable row level security;
alter table public.ai_conversations enable row level security;
alter table public.ai_messages enable row level security;
alter table public.gemini_admins enable row level security;

grant select, insert, update on public.profiles to authenticated;
grant select, insert, update, delete on public.teams to authenticated;
grant select, insert, update, delete on public.team_members to authenticated;
grant select, insert, update, delete on public.match_requests to authenticated;
grant select, insert, update, delete on public.matches to authenticated;
grant select, insert, update on public.notifications to authenticated;
grant select, insert, update, delete on public.chat_conversations to authenticated;
grant select, insert on public.chat_messages to authenticated;
grant select, insert, update, delete on public.ai_conversations to authenticated;
grant select on public.ai_messages to authenticated;
revoke all on public.gemini_admins from anon, authenticated;
grant select on public.gemini_admins to service_role;

drop policy if exists "profiles_read_own" on public.profiles;
create policy "profiles_read_own" on public.profiles for select to authenticated using (id = (select auth.uid()));
drop policy if exists "profiles_update_own" on public.profiles;
create policy "profiles_update_own" on public.profiles for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

drop policy if exists "teams_read_authenticated" on public.teams;
create policy "teams_read_authenticated" on public.teams for select to authenticated using (true);
drop policy if exists "teams_insert_owner" on public.teams;
create policy "teams_insert_owner" on public.teams for insert to authenticated with check (owner_id = (select auth.uid()));
drop policy if exists "teams_update_owner" on public.teams;
create policy "teams_update_owner" on public.teams for update to authenticated using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
drop policy if exists "teams_delete_owner" on public.teams;
create policy "teams_delete_owner" on public.teams for delete to authenticated using (owner_id = (select auth.uid()));

drop policy if exists "team_members_read_team" on public.team_members;
create policy "team_members_read_team" on public.team_members for select to authenticated using (
  user_id = (select auth.uid()) or exists (select 1 from public.teams t where t.id = team_id and t.owner_id = (select auth.uid()))
);
drop policy if exists "team_members_manage_owner" on public.team_members;
create policy "team_members_manage_owner" on public.team_members for all to authenticated
  using (exists (select 1 from public.teams t where t.id = team_id and t.owner_id = (select auth.uid())))
  with check (exists (select 1 from public.teams t where t.id = team_id and t.owner_id = (select auth.uid())));

drop policy if exists "match_requests_read_participants" on public.match_requests;
create policy "match_requests_read_participants" on public.match_requests for select to authenticated using (
  created_by = (select auth.uid()) or exists (
    select 1 from public.teams t where t.id in (source_team_id, target_team_id) and t.owner_id = (select auth.uid())
  )
);
drop policy if exists "match_requests_create_owner" on public.match_requests;
create policy "match_requests_create_owner" on public.match_requests for insert to authenticated with check (
  created_by = (select auth.uid()) and exists (
    select 1 from public.teams t where t.id = source_team_id and t.owner_id = (select auth.uid())
  )
);
drop policy if exists "match_requests_update_participant" on public.match_requests;
create policy "match_requests_update_participant" on public.match_requests for update to authenticated using (
  created_by = (select auth.uid()) or exists (
    select 1 from public.teams t where t.id = target_team_id and t.owner_id = (select auth.uid())
  )
) with check (
  created_by = (select auth.uid()) or exists (
    select 1 from public.teams t where t.id = target_team_id and t.owner_id = (select auth.uid())
  )
);

drop policy if exists "matches_read_participant" on public.matches;
create policy "matches_read_participant" on public.matches for select to authenticated using (
  created_by = (select auth.uid()) or exists (
    select 1 from public.teams t where t.id in (home_team_id, away_team_id) and t.owner_id = (select auth.uid())
  )
);
drop policy if exists "matches_create_owner" on public.matches;
create policy "matches_create_owner" on public.matches for insert to authenticated with check (
  created_by = (select auth.uid()) and exists (
    select 1 from public.teams t where t.id = home_team_id and t.owner_id = (select auth.uid())
  )
);
drop policy if exists "matches_update_owner" on public.matches;
create policy "matches_update_owner" on public.matches for update to authenticated using (
  created_by = (select auth.uid()) or exists (
    select 1 from public.teams t where t.id = home_team_id and t.owner_id = (select auth.uid())
  )
) with check (
  created_by = (select auth.uid()) or exists (
    select 1 from public.teams t where t.id = home_team_id and t.owner_id = (select auth.uid())
  )
);

drop policy if exists "notifications_read_own" on public.notifications;
create policy "notifications_read_own" on public.notifications for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "notifications_update_own" on public.notifications;
create policy "notifications_update_own" on public.notifications for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "team_chat_conversations_read_owner" on public.chat_conversations;
create policy "team_chat_conversations_read_owner" on public.chat_conversations for select to authenticated using (
  owner_id = (select auth.uid()) or exists (select 1 from public.team_members tm where tm.team_id = chat_conversations.team_id and tm.user_id = (select auth.uid()))
);
drop policy if exists "team_chat_conversations_create_owner" on public.chat_conversations;
create policy "team_chat_conversations_create_owner" on public.chat_conversations for insert to authenticated with check (owner_id = (select auth.uid()));
drop policy if exists "team_chat_conversations_update_owner" on public.chat_conversations;
create policy "team_chat_conversations_update_owner" on public.chat_conversations for update to authenticated using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
drop policy if exists "team_chat_messages_read_owner" on public.chat_messages;
create policy "team_chat_messages_read_owner" on public.chat_messages for select to authenticated using (
  user_id = (select auth.uid()) or exists (
    select 1 from public.chat_conversations c
    left join public.team_members tm on tm.team_id = c.team_id
    where c.id = conversation_id and (c.owner_id = (select auth.uid()) or tm.user_id = (select auth.uid()))
  )
);
drop policy if exists "team_chat_messages_create_owner" on public.chat_messages;
create policy "team_chat_messages_create_owner" on public.chat_messages for insert to authenticated with check (
  user_id = (select auth.uid()) and exists (
    select 1 from public.chat_conversations c where c.id = conversation_id and (
      c.owner_id = (select auth.uid()) or exists (select 1 from public.team_members tm where tm.team_id = c.team_id and tm.user_id = (select auth.uid()))
    )
  )
);

drop policy if exists "ai_conversations_read_own" on public.ai_conversations;
create policy "ai_conversations_read_own" on public.ai_conversations for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "ai_conversations_insert_own" on public.ai_conversations;
create policy "ai_conversations_insert_own" on public.ai_conversations for insert to authenticated with check (user_id = (select auth.uid()));
drop policy if exists "ai_conversations_update_own" on public.ai_conversations;
create policy "ai_conversations_update_own" on public.ai_conversations for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
drop policy if exists "ai_conversations_delete_own" on public.ai_conversations;
create policy "ai_conversations_delete_own" on public.ai_conversations for delete to authenticated using (user_id = (select auth.uid()));

drop policy if exists "ai_messages_read_own" on public.ai_messages;
create policy "ai_messages_read_own" on public.ai_messages for select to authenticated using (
  user_id = (select auth.uid()) and exists (
    select 1 from public.ai_conversations c where c.id = conversation_id and c.user_id = (select auth.uid())
  )
);
revoke insert, update, delete on public.ai_messages from authenticated;

drop policy if exists "gemini_admins_no_client_access" on public.gemini_admins;

