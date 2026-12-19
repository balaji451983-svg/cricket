-- A team pair can have at most one pending match request at a time (either
-- direction). Prevents double-taps and two captains challenging each other
-- simultaneously from creating parallel pending requests.

begin;

create or replace function public.prevent_duplicate_pending_request()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status is distinct from 'pending' then
    return new;
  end if;
  if exists (
    select 1
    from public.match_requests as request
    where request.status = 'pending'
      and request.id <> new.id
      and (
        (request.source_team_id = new.source_team_id and request.target_team_id = new.target_team_id)
        or (request.source_team_id = new.target_team_id and request.target_team_id = new.source_team_id)
      )
  ) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE_PENDING_REQUEST';
  end if;
  return new;
end;
$$;

revoke all on function public.prevent_duplicate_pending_request() from public, anon, authenticated;

drop trigger if exists match_requests_no_duplicate_pending on public.match_requests;
create trigger match_requests_no_duplicate_pending
  before insert on public.match_requests
  for each row execute function public.prevent_duplicate_pending_request();

commit;
