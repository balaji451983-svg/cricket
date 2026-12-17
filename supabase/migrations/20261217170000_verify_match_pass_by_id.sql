-- Barcode resolution: the barcode carries the unique Match Pass ID.
-- This public RPC returns the same limited verification payload as the QR token
-- lookup, and never exposes private user data.

begin;

create or replace function public.verify_match_pass(p_pass_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_pass text := upper(btrim(coalesce(p_pass_id, '')));
  m record;
begin
  if v_pass = '' or length(v_pass) > 80 then
    return jsonb_build_object('valid', false, 'status', 'INVALID');
  end if;

  select match.id, match.ticket_id, match.match_display_id, match.home_team_id,
         match.away_team_id, match.status, match.scheduled_at, match.venue,
         match.format, match.match_type,
         home.name as home_team, home.logo_path as home_logo,
         home.ball_type as home_ball, home.preferred_ground as home_ground,
         home.location as home_location,
         away.name as away_team, away.logo_path as away_logo,
         away.ball_type as away_ball
  into m
  from public.matches as match
  join public.teams as home on home.id = match.home_team_id
  join public.teams as away on away.id = match.away_team_id
  where match.ticket_id = v_pass
  limit 1;

  if not found then
    return jsonb_build_object('valid', false, 'status', 'INVALID');
  end if;

  if m.status <> 'scheduled' then
    return jsonb_build_object('valid', false, 'status', upper(m.status), 'ticket_id', m.ticket_id, 'match_id', m.match_display_id);
  end if;

  return jsonb_build_object(
    'valid', true,
    'status', 'CONFIRMED',
    'ticket_id', m.ticket_id,
    'match_id', m.match_display_id,
    'team_a_id', m.home_team_id,
    'team_b_id', m.away_team_id,
    'match_date', (m.scheduled_at at time zone 'Asia/Kolkata')::date,
    'match_time', to_char(m.scheduled_at at time zone 'Asia/Kolkata', 'HH24:MI'),
    'home_team', m.home_team,
    'away_team', m.away_team,
    'home_logo_path', m.home_logo,
    'away_logo_path', m.away_logo,
    'format', m.format,
    'match_type', m.match_type,
    'ground', coalesce(nullif(m.venue, ''), nullif(m.home_ground, ''), nullif(m.home_location, ''), 'To be agreed'),
    'ball_type', coalesce(nullif(m.home_ball, ''), nullif(m.away_ball, ''), ''),
    'verified_at', now()
  );
end;
$$;

revoke all on function public.verify_match_pass(text) from public;
grant execute on function public.verify_match_pass(text) to anon, authenticated;

commit;
