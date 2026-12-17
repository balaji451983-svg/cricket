-- Fix: teams INSERT ... RETURNING failed with
--   42501 new row violates row-level security policy for table "teams"
-- The INSERT policy passed, but the RETURNING row was not visible under the
-- existing SELECT policies (can_view_team_profile cannot see the new row
-- during RETURNING). A direct owner-only SELECT policy is the narrow fix.

begin;

drop policy if exists teams_select_owner on public.teams;
create policy teams_select_owner
  on public.teams
  for select
  to authenticated
  using (owner_id = (select auth.uid()));

commit;
