-- Match Request scheduling fields are optional to SEND. Confirmation still
-- applies the existing scheduling, availability and no-double-booking checks
-- only when an actual match is being created.
begin;

create or replace function public.validate_match_request_schedule()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_owner uuid;
  target_owner uuid;
begin
  if new.status <> 'pending' then
    return new;
  end if;

  select owner_id into source_owner
  from public.teams
  where id = new.source_team_id and archived_at is null;
  select owner_id into target_owner
  from public.teams
  where id = new.target_team_id and archived_at is null;

  if source_owner is null or target_owner is null
     or source_owner <> new.created_by
     or source_owner = target_owner then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_TEAM_ACCESS_DENIED';
  end if;
  if auth.uid() is not null and auth.uid() <> new.created_by then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_CREATOR_MISMATCH';
  end if;
  if new.source_team_id = new.target_team_id then
    raise exception using errcode = '22023', message = 'SAME_TEAM_NOT_ALLOWED';
  end if;

  -- No requirement for proposed_at, duration choice, ground, availability,
  -- conflict, overs or XI details merely to send a match request.
  return new;
end;
$$;

revoke all on function public.validate_match_request_schedule()
  from public, anon, authenticated;

notify pgrst, 'reload schema';
commit;
