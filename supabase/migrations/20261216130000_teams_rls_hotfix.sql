-- Phase 1 security hotfix: teams RLS was permissive for the public role.
-- `teams_update` allowed any API caller to update any team row (USING true, no WITH CHECK).
-- `teams_select` exposed every team row, including archived/private profile metadata.

begin;

drop policy if exists teams_update on public.teams;
drop policy if exists teams_select on public.teams;

-- Anonymous and authenticated discovery is limited to teams that are actually
-- discoverable. Signed-in owners/members/match participants keep broader access
-- through teams_read_visible_profiles -> can_view_team_profile.
create policy teams_select_public_available
  on public.teams
  for select
  to anon, authenticated
  using (available and archived_at is null);

-- No anonymous writes are part of the product. Keep only public discovery reads.
revoke all on table public.teams from anon;
grant select on table public.teams to anon;

commit;
