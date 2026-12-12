-- Team avatar selection (replaces team logo uploads), saved ground location map
-- links, and a per-user "clear chat" marker. All additions are additive and
-- safe to re-run.

-- 1. Team avatars -----------------------------------------------------------------
alter table public.teams add column if not exists avatar text;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.teams'::regclass
      and conname = 'teams_avatar_allowed'
  ) then
    alter table public.teams
      add constraint teams_avatar_allowed check (
        avatar is null or avatar = '' or avatar in (
          'female-fierce-fielder',
          'female-dashing-duck',
          'female-giggle-captain',
          'female-calm-coach',
          'female-spark-spinner'
        )
      );
  end if;
end $$;

-- 2. Ground location Google Maps link ---------------------------------------------
alter table public.teams add column if not exists ground_map_url text;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.teams'::regclass
      and conname = 'teams_ground_map_url_https'
  ) then
    alter table public.teams
      add constraint teams_ground_map_url_https check (
        ground_map_url is null
        or ground_map_url = ''
        or ground_map_url ~* '^https?://[^\s]+$'
      );
  end if;
end $$;

-- 3. Clear chat for a single user -------------------------------------------------
-- Clearing a conversation only hides earlier messages for the account that
-- cleared it. Other participants keep their own copy of the conversation.
alter table public.chat_conversation_reads add column if not exists cleared_at timestamptz;
