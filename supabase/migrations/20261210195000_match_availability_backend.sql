create or replace function public.validate_match_request_schedule()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_owner uuid;
  source_available boolean;
  target_owner uuid;
  target_available boolean;
  source_dates date[];
  target_dates date[];
  match_date date;
begin
  if new.status <> 'pending' or new.proposed_at is null then
    raise exception using errcode = '22023', message = 'MATCH_REQUEST_REQUIRES_A_PENDING_SCHEDULE';
  end if;

  select owner_id, available, available_dates
  into source_owner, source_available, source_dates
  from public.teams
  where id = new.source_team_id and archived_at is null;
  select owner_id, available, available_dates
  into target_owner, target_available, target_dates
  from public.teams
  where id = new.target_team_id and archived_at is null;

  if source_owner is null or target_owner is null
     or source_owner <> new.created_by
     or source_owner = target_owner
     or source_available is distinct from true
     or target_available is distinct from true then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_TEAM_ACCESS_DENIED';
  end if;
  if auth.uid() is not null and auth.uid() <> new.created_by then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_CREATOR_MISMATCH';
  end if;

  if new.overs < 1 or new.overs > 100
     or new.playing_xi_size < 2 or new.playing_xi_size > 15 then
    raise exception using errcode = '22023', message = 'INVALID_MATCH_CONFIGURATION';
  end if;

  match_date := (new.proposed_at at time zone 'Asia/Kolkata')::date;
  if (cardinality(source_dates) > 0 and not (match_date = any(source_dates)))
     or (cardinality(target_dates) > 0 and not (match_date = any(target_dates))) then
    raise exception using errcode = '22023', message = 'MATCH_DATE_NOT_AVAILABLE_FOR_BOTH_TEAMS';
  end if;

  perform public.assert_match_slot(
    new.source_team_id, new.target_team_id, new.proposed_at,
    new.duration_minutes, new.overs
  );
  return new;
end;
$$;

revoke all on function public.validate_match_request_schedule()
  from public, anon, authenticated;

create index if not exists match_requests_pending_source_schedule_idx
  on public.match_requests(source_team_id, proposed_at)
  where status = 'pending' and proposed_at is not null;

create index if not exists match_requests_pending_target_schedule_idx
  on public.match_requests(target_team_id, proposed_at)
  where status = 'pending' and proposed_at is not null;

create index if not exists matches_scheduled_home_schedule_idx
  on public.matches(home_team_id, scheduled_at)
  where status = 'scheduled';

create index if not exists matches_scheduled_away_schedule_idx
  on public.matches(away_team_id, scheduled_at)
  where status = 'scheduled';
