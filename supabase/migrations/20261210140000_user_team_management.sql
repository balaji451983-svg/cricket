alter table public.teams
  add column if not exists team_slot smallint,
  add column if not exists archived_at timestamptz,
  add column if not exists captain_name text,
  add column if not exists roster jsonb not null default '[]'::jsonb;

with ranked_teams as (
  select id, row_number() over (partition by owner_id order by created_at, id) as team_slot
  from public.teams
)
update public.teams as team
set team_slot = ranked_teams.team_slot
from ranked_teams
where team.id = ranked_teams.id
  and team.team_slot is null;

alter table public.teams
  alter column team_slot set not null;

alter table public.teams
  add constraint teams_team_slot_check check (team_slot between 1 and 3),
  add constraint teams_roster_array_check check (jsonb_typeof(roster) = 'array');

create unique index if not exists teams_owner_slot_active_uidx
  on public.teams(owner_id, team_slot)
  where archived_at is null;

create table if not exists public.team_private_details (
  team_id uuid primary key references public.teams(id) on delete cascade,
  owner_id uuid not null references auth.users(id) on delete cascade,
  captain_contact text,
  updated_at timestamptz not null default now()
);

alter table public.team_private_details enable row level security;
grant select, insert, update, delete on public.team_private_details to authenticated;

drop policy if exists team_private_details_owner on public.team_private_details;
create policy team_private_details_owner
  on public.team_private_details for all to authenticated
  using (
    owner_id = (select auth.uid())
    and exists (
      select 1 from public.teams as team
      where team.id = team_id and team.owner_id = (select auth.uid())
    )
  )
  with check (
    owner_id = (select auth.uid())
    and exists (
      select 1 from public.teams as team
      where team.id = team_id and team.owner_id = (select auth.uid())
    )
  );

create or replace function public.enforce_team_owner_limit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  active_team_count integer;
begin
  if tg_op = 'UPDATE' and new.owner_id is distinct from old.owner_id then
    raise exception using errcode = '42501', message = 'TEAM_OWNER_CANNOT_CHANGE';
  end if;

  if new.archived_at is null and (
    tg_op = 'INSERT'
    or (tg_op = 'UPDATE' and old.archived_at is not null)
  ) then
    perform pg_advisory_xact_lock(hashtextextended(new.owner_id::text, 0));

    if tg_op = 'INSERT' then
      select count(*) into active_team_count
      from public.teams as team
      where team.owner_id = new.owner_id and team.archived_at is null;

      if active_team_count >= 3 then
        raise exception using errcode = '23514', message = 'TEAM_LIMIT_REACHED';
      end if;

      select candidate.slot into new.team_slot
      from generate_series(1, 3) as candidate(slot)
      where not exists (
        select 1 from public.teams as team
        where team.owner_id = new.owner_id
          and team.archived_at is null
          and team.team_slot = candidate.slot
      )
      order by candidate.slot
      limit 1;
    else
      select count(*) into active_team_count
      from public.teams as team
      where team.owner_id = new.owner_id
        and team.archived_at is null
        and team.id <> old.id;

      if active_team_count >= 3 then
        raise exception using errcode = '23514', message = 'TEAM_LIMIT_REACHED';
      end if;

      select candidate.slot into new.team_slot
      from generate_series(1, 3) as candidate(slot)
      where not exists (
        select 1 from public.teams as team
        where team.owner_id = new.owner_id
          and team.archived_at is null
          and team.team_slot = candidate.slot
          and team.id <> old.id
      )
      order by candidate.slot
      limit 1;
    end if;

    if new.team_slot is null then
      raise exception using errcode = '23514', message = 'TEAM_LIMIT_REACHED';
    end if;
  end if;

  return new;
end;
$$;

revoke all on function public.enforce_team_owner_limit() from public, anon, authenticated;

drop trigger if exists teams_enforce_owner_limit on public.teams;
create trigger teams_enforce_owner_limit
  before insert or update of archived_at on public.teams
  for each row execute function public.enforce_team_owner_limit();

do $$
declare
  table_name text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach table_name in array array['chat_messages', 'chat_conversations', 'notifications', 'match_requests', 'matches', 'teams']
    loop
      if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = table_name
      ) then
        execute format('alter publication supabase_realtime add table public.%I', table_name);
      end if;
    end loop;
  end if;
end;
$$;
