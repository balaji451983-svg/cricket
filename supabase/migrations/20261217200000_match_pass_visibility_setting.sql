-- Data-only: register the supervisor-controlled Team Match Pass visibility flag
-- in the existing key/value configuration table. No schema, column, RLS policy
-- or function changes. Existing supervisor_set_cooldown() RPC writes this row,
-- and its existing public-read RLS policy makes it visible to every device.
begin;

insert into public.cooldown_settings (
  key, label, description, duration_seconds, limit_count, enabled
)
values (
  'match_pass_visibility',
  'Team Match Pass Visibility',
  'Master ON/OFF switch for the Team Match Pass inside Upcoming Matches → View Details. OFF hides the pass without deleting any booking data.',
  0,
  null,
  true
)
on conflict (key) do nothing;

commit;
