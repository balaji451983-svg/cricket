-- Undo support for the live scoreboard. Every recorded delivery stores a full
-- snapshot first, so "Undo" can restore the exact previous state (scores,
-- striker/non-striker, bowler, extras, innings and match status) without
-- deleting earlier deliveries.

create table if not exists public.match_score_snapshots (
  id bigserial primary key,
  match_id uuid not null references public.match_scoreboards(match_id) on delete cascade,
  event_no integer not null,
  snapshot jsonb not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (match_id, event_no)
);

alter table public.match_score_snapshots enable row level security;
revoke all on table public.match_score_snapshots from public, anon, authenticated;

-- Recreate the scoring function with snapshot capture. The body is otherwise
-- unchanged from the deployed version.
create or replace function public.record_match_score_event(
  p_match_id uuid,
  p_event_kind text,
  p_batter_runs integer default 0,
  p_new_batter text default null,
  p_next_bowler text default null,
  p_wicket_type text default 'bowled'
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  scoreboard public.match_scoreboards%rowtype;
  inning public.match_score_innings%rowtype;
  home_owner uuid;
  away_owner uuid;
  event_total integer := 0;
  batter_runs integer := 0;
  new_balls integer;
  new_runs integer;
  new_wickets integer;
  v_extras jsonb;
  v_batting_stats jsonb;
  v_bowling_stats jsonb;
  striker_name text;
  non_striker_name text;
  legal_ball boolean := true;
  batter_faced boolean := true;
  innings_over boolean;
  chase_won boolean;
  result_text text;
  new_bowler text;
  event_number integer;
  bowler_runs integer := 0;
  wicket_credit integer := 0;
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED'; end if;
  select * into scoreboard from public.match_scoreboards where match_id = p_match_id for update;
  if not found or scoreboard.status <> 'live' then raise exception using errcode = 'P0002', message = 'LIVE_SCOREBOARD_REQUIRED'; end if;
  select owner_id into home_owner from public.teams where id = (select home_team_id from public.matches where id = p_match_id);
  select owner_id into away_owner from public.teams where id = (select away_team_id from public.matches where id = p_match_id);
  if auth.uid() not in (home_owner, away_owner) then raise exception using errcode = '42501', message = 'MATCH_TEAM_ACCESS_DENIED'; end if;
  select * into inning from public.match_score_innings
    where match_id = p_match_id and innings_no = scoreboard.current_innings for update;
  if p_event_kind is null or p_event_kind not in ('run','wide','no_ball','bye','leg_bye','wicket')
    or p_batter_runs is null
    or (p_event_kind = 'run' and p_batter_runs not in (0,1,2,3,4,6))
    or (p_event_kind <> 'run' and p_batter_runs <> 0) then
    raise exception using errcode = '22023', message = 'INVALID_SCORE_EVENT';
  end if;
  if p_event_kind = 'wicket' and (p_wicket_type is null or p_wicket_type not in ('bowled','caught','lbw','run_out','stumped','hit_wicket','other')) then
    raise exception using errcode = '22023', message = 'INVALID_WICKET_TYPE';
  end if;

  if p_event_kind = 'run' then
    batter_runs := p_batter_runs; event_total := p_batter_runs;
  elsif p_event_kind = 'wide' then
    event_total := 1; legal_ball := false; batter_faced := false; v_extras := jsonb_set(inning.extras, '{wide}', to_jsonb(coalesce((inning.extras->>'wide')::integer,0)+1));
  elsif p_event_kind = 'no_ball' then
    event_total := 1; legal_ball := false; v_extras := jsonb_set(inning.extras, '{no_ball}', to_jsonb(coalesce((inning.extras->>'no_ball')::integer,0)+1));
  elsif p_event_kind = 'bye' then
    event_total := 1; v_extras := jsonb_set(inning.extras, '{bye}', to_jsonb(coalesce((inning.extras->>'bye')::integer,0)+1));
  elsif p_event_kind = 'leg_bye' then
    event_total := 1; v_extras := jsonb_set(inning.extras, '{leg_bye}', to_jsonb(coalesce((inning.extras->>'leg_bye')::integer,0)+1));
  else
    v_extras := inning.extras;
  end if;
  if p_event_kind in ('run','wicket') then v_extras := inning.extras; end if;

  new_runs := inning.runs + event_total;
  new_balls := inning.legal_balls + case when legal_ball then 1 else 0 end;
  new_wickets := inning.wickets + case when p_event_kind = 'wicket' then 1 else 0 end;
  v_batting_stats := inning.batting_stats;
  v_bowling_stats := inning.bowling_stats;
  striker_name := inning.striker;
  non_striker_name := inning.non_striker;

  v_batting_stats := jsonb_set(v_batting_stats, array[striker_name],
    coalesce(v_batting_stats->striker_name, '{}'::jsonb) ||
      jsonb_build_object(
        'runs', coalesce((v_batting_stats->striker_name->>'runs')::integer,0)+batter_runs,
        'balls', coalesce((v_batting_stats->striker_name->>'balls')::integer,0)+case when batter_faced then 1 else 0 end,
        'fours', coalesce((v_batting_stats->striker_name->>'fours')::integer,0)+case when batter_runs=4 then 1 else 0 end,
        'sixes', coalesce((v_batting_stats->striker_name->>'sixes')::integer,0)+case when batter_runs=6 then 1 else 0 end,
        'out', (p_event_kind='wicket') or coalesce((v_batting_stats->striker_name->>'out')::boolean,false)
      ), true);
  bowler_runs := case when p_event_kind='wide' then 1 when p_event_kind='no_ball' then 1+batter_runs when p_event_kind in ('bye','leg_bye','wicket') then 0 else batter_runs end;
  wicket_credit := case when p_event_kind='wicket' and p_wicket_type<>'run_out' then 1 else 0 end;
  v_bowling_stats := jsonb_set(v_bowling_stats, array[inning.current_bowler],
    coalesce(v_bowling_stats->inning.current_bowler, '{}'::jsonb) ||
      jsonb_build_object(
        'legal_balls', coalesce((v_bowling_stats->inning.current_bowler->>'legal_balls')::integer,0)+case when legal_ball then 1 else 0 end,
        'runs_conceded', coalesce((v_bowling_stats->inning.current_bowler->>'runs_conceded')::integer,0)+bowler_runs,
        'wickets', coalesce((v_bowling_stats->inning.current_bowler->>'wickets')::integer,0)+wicket_credit
      ), true);

  innings_over := new_balls >= scoreboard.overs_limit*6 or new_wickets >= scoreboard.xi_size-1
    or (scoreboard.current_innings=2 and scoreboard.target is not null and new_runs>=scoreboard.target);
  if p_event_kind='wicket' and new_wickets < scoreboard.xi_size-1 then
    if nullif(btrim(p_new_batter),'') is null or not (btrim(p_new_batter)=any(inning.batting_xi))
      or btrim(p_new_batter) in (striker_name,non_striker_name)
      or coalesce((v_batting_stats->btrim(p_new_batter)->>'out')::boolean,false) then
      raise exception using errcode='22023',message='A valid unused batter is required after a wicket';
    end if;
    striker_name := btrim(p_new_batter);
  elsif p_event_kind='wicket' then
    striker_name := null;
  end if;
  if mod(event_total,2)=1 then
    if p_event_kind='wicket' and striker_name is null then
      non_striker_name := null;
    else
      declare swap_name text; begin swap_name:=striker_name; striker_name:=non_striker_name; non_striker_name:=swap_name; end;
    end if;
  end if;
  if legal_ball and mod(new_balls,6)=0 and not innings_over then
    if nullif(btrim(p_next_bowler),'') is null or not (btrim(p_next_bowler)=any(inning.bowling_xi))
      or btrim(p_next_bowler)=inning.current_bowler then
      raise exception using errcode='22023',message='Choose a different next bowler to complete the over';
    end if;
    new_bowler:=btrim(p_next_bowler);
    declare swap_name text; begin swap_name:=striker_name; striker_name:=non_striker_name; non_striker_name:=swap_name; end;
  else
    new_bowler:=inning.current_bowler;
  end if;

  -- Capture a full scoring snapshot before mutating anything so the last ball
  -- can be undone exactly, including striker/bowler and innings boundaries.
  select coalesce(max(event_no),0)+1 into event_number from public.match_score_events where match_id=p_match_id;
  insert into public.match_score_snapshots(match_id, event_no, snapshot, created_by)
  values (p_match_id, event_number, jsonb_build_object(
    'scoreboard', (select to_jsonb(board) from public.match_scoreboards board where board.match_id=p_match_id),
    'innings', coalesce((select jsonb_agg(to_jsonb(inn) order by inn.innings_no) from public.match_score_innings inn where inn.match_id=p_match_id), '[]'::jsonb),
    'match', (select jsonb_build_object('status', match.status, 'result', match.result) from public.matches match where match.id=p_match_id)
  ), auth.uid())
  on conflict (match_id, event_no) do update
    set snapshot=excluded.snapshot, created_by=excluded.created_by, created_at=now();
  update public.match_score_innings set runs=new_runs,wickets=new_wickets,legal_balls=new_balls,
    extras=v_extras, striker=striker_name,non_striker=non_striker_name,current_bowler=new_bowler,
    batting_stats=v_batting_stats,bowling_stats=v_bowling_stats,
    ended_at=case when innings_over then now() else null end
  where id=inning.id;
  insert into public.match_score_events(match_id,innings_id,event_no,event_kind,batter_runs,total_runs,wicket_type,created_by)
  values(p_match_id,inning.id,event_number,p_event_kind,batter_runs,event_total,
    case when p_event_kind='wicket' then p_wicket_type else null end,auth.uid());

  if innings_over and scoreboard.current_innings=1 then
    update public.match_scoreboards set current_innings=2,first_innings_runs=new_runs,target=new_runs+1,updated_at=now() where match_id=p_match_id;
    insert into public.match_score_innings(match_id,innings_no,batting_team_id,bowling_team_id,batting_xi,bowling_xi,striker,non_striker,current_bowler,batting_stats,bowling_stats)
    values(p_match_id,2,inning.bowling_team_id,inning.batting_team_id,inning.bowling_xi,inning.batting_xi,
      inning.bowling_xi[1],inning.bowling_xi[2],inning.batting_xi[1],
      public.scoreboard_player_stats(inning.bowling_xi),public.scoreboard_player_stats(inning.batting_xi,true));
  elsif innings_over then
    if new_runs=scoreboard.target-1 then result_text:='Match tied';
    elsif new_runs>=scoreboard.target then result_text:=concat('Chasing team won by ',greatest(scoreboard.xi_size-1-new_wickets,0),' wickets');
    else result_text:=concat('Defending team won by ',scoreboard.first_innings_runs-new_runs,' runs');
    end if;
    update public.match_scoreboards set status='completed',result=result_text,updated_at=now() where match_id=p_match_id;
    update public.matches set status='completed',result=result_text,updated_at=now() where id=p_match_id;
    select home.owner_id,away.owner_id into home_owner,away_owner from public.matches match
      join public.teams home on home.id=match.home_team_id join public.teams away on away.id=match.away_team_id
      where match.id=p_match_id;
    insert into public.notifications(user_id,title,body) values
      (home_owner,'Match completed',result_text),(away_owner,'Match completed',result_text);
  end if;

  if p_event_kind in ('wicket') or batter_runs in (4,6) or (legal_ball and mod(new_balls,6)=0) then
    select home.owner_id,away.owner_id into home_owner,away_owner from public.matches match
      join public.teams home on home.id=match.home_team_id join public.teams away on away.id=match.away_team_id
      where match.id=p_match_id;
    insert into public.notifications(user_id,title,body) values
      (home_owner,'Live score update',concat('A key scoring event was recorded: ',new_runs,'/',new_wickets,'.')),
      (away_owner,'Live score update',concat('A key scoring event was recorded: ',new_runs,'/',new_wickets,'.'));
  end if;
  return jsonb_build_object('runs',new_runs,'wickets',new_wickets,'legal_balls',new_balls,'innings_over',innings_over,'status',case when innings_over and scoreboard.current_innings=2 then 'completed' when innings_over then 'innings_break' else 'live' end);
end;
$$;

revoke all on function public.record_match_score_event(uuid,text,integer,text,text,text) from public,anon;
grant execute on function public.record_match_score_event(uuid,text,integer,text,text,text) to authenticated;

create or replace function public.undo_match_score_event(p_match_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  snap public.match_score_snapshots%rowtype;
  home_owner uuid;
  away_owner uuid;
  restored_ids uuid[];
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;
  select owner_id into home_owner from public.teams
    where id = (select home_team_id from public.matches where id = p_match_id);
  select owner_id into away_owner from public.teams
    where id = (select away_team_id from public.matches where id = p_match_id);
  if auth.uid() not in (home_owner, away_owner) then
    raise exception using errcode = '42501', message = 'MATCH_TEAM_ACCESS_DENIED';
  end if;

  select * into snap from public.match_score_snapshots
    where match_id = p_match_id
    order by event_no desc
    limit 1
    for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'NO_SCORE_EVENT_TO_UNDO';
  end if;

  restored_ids := array(
    select (value->>'id')::uuid
    from jsonb_array_elements(snap.snapshot->'innings')
  );

  delete from public.match_score_events
    where match_id = p_match_id and event_no >= snap.event_no;

  -- Remove an innings that the undone delivery had created (safe: any events
  -- that referenced it were deleted above).
  delete from public.match_score_innings
    where match_id = p_match_id and id <> all(restored_ids);

  update public.match_score_innings innings
    set batting_xi = restored.batting_xi,
        bowling_xi = restored.bowling_xi,
        runs = restored.runs,
        wickets = restored.wickets,
        legal_balls = restored.legal_balls,
        extras = restored.extras,
        striker = restored.striker,
        non_striker = restored.non_striker,
        current_bowler = restored.current_bowler,
        batting_stats = restored.batting_stats,
        bowling_stats = restored.bowling_stats,
        ended_at = restored.ended_at
    from jsonb_array_elements(snap.snapshot->'innings') item
    cross join lateral jsonb_populate_record(null::public.match_score_innings, item) restored
    where innings.id = restored.id;

  update public.match_scoreboards board
    set current_innings = restored.current_innings,
        first_innings_runs = restored.first_innings_runs,
        target = restored.target,
        status = restored.status,
        result = restored.result,
        updated_at = restored.updated_at
    from jsonb_populate_record(null::public.match_scoreboards, snap.snapshot->'scoreboard') restored
    where board.match_id = p_match_id;

  update public.matches
    set status = snap.snapshot->'match'->>'status',
        result = nullif(snap.snapshot->'match'->>'result', ''),
        updated_at = now()
    where id = p_match_id;

  delete from public.match_score_snapshots
    where match_id = p_match_id and event_no = snap.event_no;

  return jsonb_build_object('match_id', p_match_id, 'restored_event_no', snap.event_no, 'status', 'live');
end;
$$;

revoke all on function public.undo_match_score_event(uuid) from public, anon;
grant execute on function public.undo_match_score_event(uuid) to authenticated;