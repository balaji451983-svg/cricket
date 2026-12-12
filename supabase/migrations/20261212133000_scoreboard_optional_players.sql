-- Scoreboard 4–20 optional players. Blank player names remain blank; no
-- fictitious player names are generated. Scoring can proceed anonymously.
begin;

alter table public.match_scoreboards
  drop constraint if exists match_scoreboards_xi_size_check;
alter table public.match_scoreboards
  add constraint match_scoreboards_xi_size_check check (xi_size between 4 and 20);

create or replace function public.start_match_scoreboard(
  p_match_id uuid,
  p_overs_limit integer,
  p_xi_size integer,
  p_first_batting_team_id uuid,
  p_home_xi text[],
  p_away_xi text[]
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  match_row public.matches%rowtype;
  home_owner uuid;
  away_owner uuid;
  batting_xi text[];
  bowling_xi text[];
  batting_team_id uuid;
  bowling_team_id uuid;
  home_xi_filled text[] := coalesce(p_home_xi, '{}'::text[]);
  away_xi_filled text[] := coalesce(p_away_xi, '{}'::text[]);
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED'; end if;
  select * into match_row from public.matches where id = p_match_id and status = 'scheduled' for update;
  if not found then raise exception using errcode = 'P0002', message = 'SCHEDULED_MATCH_REQUIRED'; end if;
  select owner_id into home_owner from public.teams where id = match_row.home_team_id and archived_at is null;
  select owner_id into away_owner from public.teams where id = match_row.away_team_id and archived_at is null;
  if auth.uid() not in (home_owner, away_owner) then raise exception using errcode = '42501', message = 'MATCH_TEAM_ACCESS_DENIED'; end if;
  if p_overs_limit not between 1 and 100 or p_xi_size not between 4 and 20
    or p_first_batting_team_id not in (match_row.home_team_id, match_row.away_team_id) then
    raise exception using errcode = '22023', message = 'INVALID_SCOREBOARD_CONFIGURATION';
  end if;

  -- Pad optional blank slots; never invent a person's name.
  home_xi_filled := array_cat(
    home_xi_filled,
    array_fill(''::text, array[greatest(0, p_xi_size - cardinality(home_xi_filled))])
  );
  away_xi_filled := array_cat(
    away_xi_filled,
    array_fill(''::text, array[greatest(0, p_xi_size - cardinality(away_xi_filled))])
  );
  home_xi_filled := home_xi_filled[1:p_xi_size];
  away_xi_filled := away_xi_filled[1:p_xi_size];
  home_xi_filled := array(select coalesce(btrim(player), '') from unnest(home_xi_filled) with ordinality as players(player, ord) order by ord);
  away_xi_filled := array(select coalesce(btrim(player), '') from unnest(away_xi_filled) with ordinality as players(player, ord) order by ord);

  if exists (
      select 1 from generate_series(1, p_xi_size) as slots(slot)
      where btrim(coalesce(home_xi_filled[slots.slot], '')) = ''
    ) then
    -- Blank entries are allowed. No exception here.
    null;
  end if;

  if (select count(distinct btrim(player)) from unnest(home_xi_filled) as players(player) where btrim(player) <> '')
     <> (select count(*) from unnest(home_xi_filled) as players(player) where btrim(player) <> '')
   or (select count(distinct btrim(player)) from unnest(away_xi_filled) as players(player) where btrim(player) <> '')
     <> (select count(*) from unnest(away_xi_filled) as players(player) where btrim(player) <> '') then
    raise exception using errcode = '22023', message = 'PLAYER_NAMES_MUST_BE_UNIQUE_OR_BLANK';
  end if;
  if exists (select 1 from public.match_scoreboards where match_id = p_match_id) then
    raise exception using errcode = '23505', message = 'SCOREBOARD_ALREADY_STARTED';
  end if;

  if p_first_batting_team_id = match_row.home_team_id then
    batting_team_id := match_row.home_team_id; bowling_team_id := match_row.away_team_id;
    batting_xi := home_xi_filled;
    bowling_xi := away_xi_filled;
  else
    batting_team_id := match_row.away_team_id; bowling_team_id := match_row.home_team_id;
    batting_xi := away_xi_filled;
    bowling_xi := home_xi_filled;
  end if;

  insert into public.match_scoreboards(match_id, created_by, overs_limit, xi_size)
  values (p_match_id, auth.uid(), p_overs_limit, p_xi_size);
  insert into public.match_score_innings(
    match_id, innings_no, batting_team_id, bowling_team_id, batting_xi, bowling_xi,
    striker, non_striker, current_bowler, batting_stats, bowling_stats
  ) values (
    p_match_id, 1, batting_team_id, bowling_team_id, batting_xi, bowling_xi,
    batting_xi[1], batting_xi[2], bowling_xi[1],
    public.scoreboard_player_stats(batting_xi), public.scoreboard_player_stats(bowling_xi, true)
  );
  return jsonb_build_object('match_id', p_match_id, 'status', 'live', 'innings_no', 1);
end;
$$;
revoke all on function public.start_match_scoreboard(uuid, integer, integer, uuid, text[], text[]) from public, anon;
grant execute on function public.start_match_scoreboard(uuid, integer, integer, uuid, text[], text[]) to authenticated;

notify pgrst, 'reload schema';
commit;
