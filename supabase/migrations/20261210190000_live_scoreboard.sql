create table if not exists public.match_scoreboards (
  match_id uuid primary key references public.matches(id) on delete cascade,
  created_by uuid not null references auth.users(id) on delete restrict,
  overs_limit smallint not null check (overs_limit between 1 and 100),
  xi_size smallint not null check (xi_size between 2 and 15),
  current_innings smallint not null default 1 check (current_innings in (1, 2)),
  first_innings_runs integer,
  target integer,
  status text not null default 'live' check (status in ('live', 'completed')),
  result text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.match_score_innings (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null references public.match_scoreboards(match_id) on delete cascade,
  innings_no smallint not null check (innings_no in (1, 2)),
  batting_team_id uuid not null references public.teams(id) on delete restrict,
  bowling_team_id uuid not null references public.teams(id) on delete restrict,
  batting_xi text[] not null,
  bowling_xi text[] not null,
  runs integer not null default 0 check (runs >= 0),
  wickets smallint not null default 0 check (wickets >= 0),
  legal_balls integer not null default 0 check (legal_balls >= 0),
  extras jsonb not null default '{"wide":0,"no_ball":0,"bye":0,"leg_bye":0}'::jsonb,
  striker text,
  non_striker text,
  current_bowler text,
  batting_stats jsonb not null default '{}'::jsonb,
  bowling_stats jsonb not null default '{}'::jsonb,
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  unique (match_id, innings_no),
  check (batting_team_id <> bowling_team_id),
  check (jsonb_typeof(extras) = 'object')
);

create table if not exists public.match_score_events (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null references public.match_scoreboards(match_id) on delete cascade,
  innings_id uuid not null references public.match_score_innings(id) on delete cascade,
  event_no integer not null,
  event_kind text not null check (event_kind in ('run','wide','no_ball','bye','leg_bye','wicket')),
  batter_runs smallint not null default 0 check (batter_runs between 0 and 6),
  total_runs smallint not null default 0 check (total_runs between 0 and 7),
  wicket_type text,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique (match_id, event_no)
);

create index if not exists match_score_innings_match_idx on public.match_score_innings(match_id, innings_no);
create index if not exists match_score_events_innings_idx on public.match_score_events(innings_id, event_no desc);
alter table public.match_scoreboards enable row level security;
alter table public.match_score_innings enable row level security;
alter table public.match_score_events enable row level security;
grant select on public.match_scoreboards, public.match_score_innings, public.match_score_events to authenticated;
revoke insert, update, delete on public.match_scoreboards, public.match_score_innings, public.match_score_events from authenticated;

drop policy if exists match_scoreboards_read_participant on public.match_scoreboards;
create policy match_scoreboards_read_participant on public.match_scoreboards
  for select to authenticated using (
    exists (
      select 1 from public.matches as match
      join public.teams as home on home.id = match.home_team_id
      join public.teams as away on away.id = match.away_team_id
      where match.id = match_scoreboards.match_id
        and (home.owner_id = (select auth.uid()) or away.owner_id = (select auth.uid()))
    )
  );

drop policy if exists match_score_innings_read_participant on public.match_score_innings;
create policy match_score_innings_read_participant on public.match_score_innings
  for select to authenticated using (
    exists (select 1 from public.match_scoreboards as scoreboard
      where scoreboard.match_id = match_score_innings.match_id)
  );

drop policy if exists match_score_events_read_participant on public.match_score_events;
create policy match_score_events_read_participant on public.match_score_events
  for select to authenticated using (
    exists (select 1 from public.match_scoreboards as scoreboard
      where scoreboard.match_id = match_score_events.match_id)
  );

create or replace function public.scoreboard_player_stats(p_players text[], p_bowler boolean default false)
returns jsonb language sql immutable set search_path = '' as $$
  select coalesce(jsonb_object_agg(player, case when p_bowler
    then '{"legal_balls":0,"runs_conceded":0,"wickets":0}'::jsonb
    else '{"runs":0,"balls":0,"fours":0,"sixes":0,"out":false}'::jsonb end), '{}'::jsonb)
  from unnest(p_players) as players(player)
$$;
revoke all on function public.scoreboard_player_stats(text[], boolean) from public, anon, authenticated;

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
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED'; end if;
  select * into match_row from public.matches where id = p_match_id and status = 'scheduled' for update;
  if not found then raise exception using errcode = 'P0002', message = 'SCHEDULED_MATCH_REQUIRED'; end if;
  select owner_id into home_owner from public.teams where id = match_row.home_team_id and archived_at is null;
  select owner_id into away_owner from public.teams where id = match_row.away_team_id and archived_at is null;
  if auth.uid() not in (home_owner, away_owner) then raise exception using errcode = '42501', message = 'MATCH_TEAM_ACCESS_DENIED'; end if;
  if p_overs_limit not between 1 and 100 or p_xi_size not between 2 and 15
    or p_first_batting_team_id not in (match_row.home_team_id, match_row.away_team_id) then
    raise exception using errcode = '22023', message = 'INVALID_SCOREBOARD_CONFIGURATION';
  end if;
  if cardinality(p_home_xi) <> p_xi_size or cardinality(p_away_xi) <> p_xi_size
    or exists (select 1 from unnest(p_home_xi || p_away_xi) as players(player) where nullif(btrim(player), '') is null)
    or (select count(distinct btrim(player)) from unnest(p_home_xi) as players(player)) <> p_xi_size
    or (select count(distinct btrim(player)) from unnest(p_away_xi) as players(player)) <> p_xi_size then
    raise exception using errcode = '22023', message = 'PLAYING_XI_MUST_HAVE_UNIQUE_NAMES';
  end if;
  if exists (select 1 from public.match_scoreboards where match_id = p_match_id) then
    raise exception using errcode = '23505', message = 'SCOREBOARD_ALREADY_STARTED';
  end if;

  if p_first_batting_team_id = match_row.home_team_id then
    batting_team_id := match_row.home_team_id; bowling_team_id := match_row.away_team_id;
    batting_xi := array(select btrim(player) from unnest(p_home_xi) with ordinality as players(player, ord) order by ord);
    bowling_xi := array(select btrim(player) from unnest(p_away_xi) with ordinality as players(player, ord) order by ord);
  else
    batting_team_id := match_row.away_team_id; bowling_team_id := match_row.home_team_id;
    batting_xi := array(select btrim(player) from unnest(p_away_xi) with ordinality as players(player, ord) order by ord);
    bowling_xi := array(select btrim(player) from unnest(p_home_xi) with ordinality as players(player, ord) order by ord);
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

  update public.match_score_innings set runs=new_runs,wickets=new_wickets,legal_balls=new_balls,
    extras=v_extras, striker=striker_name,non_striker=non_striker_name,current_bowler=new_bowler,
    batting_stats=v_batting_stats,bowling_stats=v_bowling_stats,
    ended_at=case when innings_over then now() else null end
  where id=inning.id;
  select coalesce(max(event_no),0)+1 into event_number from public.match_score_events where match_id=p_match_id;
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

do $$ declare table_name text; begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime') then
    foreach table_name in array array['match_scoreboards','match_score_innings','match_score_events'] loop
      if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename=table_name) then
        execute format('alter publication supabase_realtime add table public.%I',table_name);
      end if;
    end loop;
  end if;
end $$;
