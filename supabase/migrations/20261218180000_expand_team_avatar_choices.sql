-- Expand the teams.avatar allow-list to cover all ten curated team avatars
-- offered by the Edit Team Details screen (five male + five female animated
-- characters). Additive only: every value previously allowed remains valid,
-- existing rows are untouched, and no other columns, policies, or grants change.

alter table public.teams drop constraint if exists teams_avatar_allowed;

alter table public.teams
  add constraint teams_avatar_allowed check (
    avatar is null or avatar = '' or avatar in (
      'male-chuckle-striker',
      'male-silly-spinner',
      'male-googly-keeper',
      'male-turbo-toss',
      'male-laughing-legend',
      'female-fierce-fielder',
      'female-dashing-duck',
      'female-giggle-captain',
      'female-calm-coach',
      'female-spark-spinner'
    )
  );
