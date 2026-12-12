-- Allows a team owner to unpublish an optional match start slot. The
-- availability windows saved for the team are intentionally kept because
-- they may also have been created or extended for other booking flows.
create or replace function public.clear_team_match_slot(p_team_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  removed_count integer;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  delete from public.team_match_slots as slot
  where slot.team_id = p_team_id
    and slot.owner_id = auth.uid();

  get diagnostics removed_count = row_count;

  if not exists (
    select 1 from public.teams
    where id = p_team_id and owner_id = auth.uid() and archived_at is null
  ) then
    raise exception using errcode = '42501', message = 'TEAM_MATCH_SLOT_ACCESS_DENIED';
  end if;

  return jsonb_build_object('team_id', p_team_id, 'cleared', true, 'removed', removed_count);
end;
$$;

revoke all on function public.clear_team_match_slot(uuid) from public, anon;
grant execute on function public.clear_team_match_slot(uuid) to authenticated;
