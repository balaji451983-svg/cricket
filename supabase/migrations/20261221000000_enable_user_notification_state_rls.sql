-- Security fix: user_notification_state had per-user policies but RLS was
-- never enabled, so any authenticated user could read or modify every user's
-- notification state. Enable RLS and re-assert the intended grants/policies.

alter table public.user_notification_state enable row level security;

-- Anonymous visitors have no business reading notification state.
revoke all on public.user_notification_state from anon;

-- Keep the original authenticated access model (select/insert/update only).
grant select, insert, update on public.user_notification_state to authenticated;
revoke delete on public.user_notification_state from authenticated;

-- Re-assert the row-owner policies idempotently.
drop policy if exists user_notification_state_read_own on public.user_notification_state;
create policy user_notification_state_read_own on public.user_notification_state
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists user_notification_state_insert_own on public.user_notification_state;
create policy user_notification_state_insert_own on public.user_notification_state
  for insert to authenticated with check (user_id = (select auth.uid()));

drop policy if exists user_notification_state_update_own on public.user_notification_state;
create policy user_notification_state_update_own on public.user_notification_state
  for update to authenticated using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));
