-- Confirmed-match ticket identity + public QR verification.
-- Only confirmed (status = 'scheduled') matches receive a ticket.
-- The plaintext token is readable only by match participants through matches RLS;
-- the verification RPC receives the token and compares its SHA-256 hash.

begin;

alter table public.matches
  add column if not exists ticket_id text,
  add column if not exists ticket_token text,
  add column if not exists ticket_token_hash text,
  add column if not exists confirmed_at timestamp with time zone;

create or replace function public.assign_match_ticket()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status = 'scheduled' then
    if new.ticket_token is null then
      new.ticket_token := encode(extensions.gen_random_bytes(24), 'hex');
    end if;
    if new.ticket_token_hash is null then
      new.ticket_token_hash := encode(extensions.digest(new.ticket_token, 'sha256'), 'hex');
    end if;
    if new.ticket_id is null then
      new.ticket_id := 'BZL-' || upper(substr(encode(extensions.digest(new.ticket_token, 'sha256'), 'hex'), 1, 12));
    end if;
    new.confirmed_at := coalesce(new.confirmed_at, now());
  end if;
  return new;
end;
$$;

revoke all on function public.assign_match_ticket() from public, anon, authenticated;

drop trigger if exists matches_assign_ticket on public.matches;
create trigger matches_assign_ticket
  before insert on public.matches
  for each row execute function public.assign_match_ticket();

-- Backfill the existing confirmed match without touching cancelled/completed rows.
update public.matches
set ticket_token = coalesce(ticket_token, encode(extensions.gen_random_bytes(24), 'hex'))
where status = 'scheduled' and ticket_token is null;

update public.matches
set ticket_token_hash = encode(extensions.digest(ticket_token, 'sha256'), 'hex'),
    ticket_id = coalesce(ticket_id, 'BZL-' || upper(substr(encode(extensions.digest(ticket_token, 'sha256'), 'hex'), 1, 12))),
    confirmed_at = coalesce(confirmed_at, created_at)
where status = 'scheduled' and ticket_token is not null;

create unique index if not exists matches_ticket_id_uidx
  on public.matches (ticket_id) where ticket_id is not null;
create unique index if not exists matches_ticket_token_uidx
  on public.matches (ticket_token) where ticket_token is not null;
create unique index if not exists matches_ticket_token_hash_uidx
  on public.matches (ticket_token_hash) where ticket_token_hash is not null;

-- Ticket fields and reactivation are server-managed. Authenticated clients
-- cannot mint or alter a confirmation; security-definer match functions can.
create or replace function public.protect_match_ticket()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if auth.uid() is not null then
    if new.ticket_id is distinct from old.ticket_id
       or new.ticket_token is distinct from old.ticket_token
       or new.ticket_token_hash is distinct from old.ticket_token_hash
       or new.confirmed_at is distinct from old.confirmed_at then
      raise exception using errcode = '42501', message = 'MATCH_TICKET_FIELDS_ARE_SERVER_MANAGED';
    end if;
    if new.status = 'scheduled' and old.status <> 'scheduled' then
      raise exception using errcode = '42501', message = 'MATCH_STATUS_CANNOT_BE_REACTIVATED';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function public.protect_match_ticket() from public, anon, authenticated;

drop trigger if exists matches_protect_ticket on public.matches;
create trigger matches_protect_ticket
  before update on public.matches
  for each row execute function public.protect_match_ticket();

-- Confirmed matches are created only by the acceptance RPC. Remove direct
-- client write access so nobody can mint an arbitrary confirmed ticket.
revoke insert, update, delete on table public.matches from anon, authenticated;

create or replace function public.verify_match_ticket(p_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_token text := btrim(coalesce(p_token, ''));
  m record;
begin
  if v_token = '' or length(v_token) > 200 then
    return jsonb_build_object('valid', false, 'status', 'INVALID');
  end if;

  select match.id, match.ticket_id, match.status, match.scheduled_at, match.venue,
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
  where match.ticket_token_hash = encode(extensions.digest(v_token, 'sha256'), 'hex')
  limit 1;

  if not found then
    return jsonb_build_object('valid', false, 'status', 'INVALID');
  end if;

  if m.status <> 'scheduled' then
    return jsonb_build_object('valid', false, 'status', upper(m.status), 'ticket_id', m.ticket_id);
  end if;

  return jsonb_build_object(
    'valid', true,
    'status', 'CONFIRMED',
    'ticket_id', m.ticket_id,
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

revoke all on function public.verify_match_ticket(text) from public;
grant execute on function public.verify_match_ticket(text) to anon, authenticated;

commit;
