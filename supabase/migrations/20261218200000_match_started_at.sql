-- Persisted live-match start marker.
-- The UI lifecycle is SCHEDULED -> CONFIRMED -> IN_PROGRESS -> COMPLETED.
-- matches.status stays 'scheduled' while the match is live because ticket
-- verification, cancellation and availability RPCs all key off that value;
-- started_at records the actual start (IN_PROGRESS) without breaking them.

alter table public.matches
  add column if not exists started_at timestamptz;

comment on column public.matches.started_at is
  'When live scoring was started for this match (IN_PROGRESS). Null until Start Match completes.';

-- Wrapper around the existing, validated start RPC. It reuses every check in
-- start_match_scoreboard (ownership, configuration, unique players, one board
-- per match) and additionally records the start timestamp atomically.
create or replace function public.start_match_scoreboard_with_start(
  p_match_id uuid,
  p_overs_limit integer,
  p_xi_size integer,
  p_first_batting_team_id uuid,
  p_home_xi text[],
  p_away_xi text[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  start_result jsonb;
  started timestamptz;
begin
  start_result := public.start_match_scoreboard(
    p_match_id, p_overs_limit, p_xi_size, p_first_batting_team_id, p_home_xi, p_away_xi
  );
  update public.matches
  set started_at = coalesce(started_at, now()),
      updated_at = now()
  where id = p_match_id
  returning started_at into started;
  return start_result || jsonb_build_object('started_at', started);
end;
$$;

revoke all on function public.start_match_scoreboard_with_start(uuid,integer,integer,uuid,text[],text[]) from public, anon;
grant execute on function public.start_match_scoreboard_with_start(uuid,integer,integer,uuid,text[],text[]) to authenticated;

-- Existing live boards were already being scored before this marker existed:
-- treat them as started so their live state is preserved.
update public.matches m
set started_at = coalesce(m.started_at, s.created_at),
    updated_at = now()
from public.match_scoreboards s
where s.match_id = m.id
  and s.status = 'live'
  and m.started_at is null;
