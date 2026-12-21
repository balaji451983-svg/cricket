-- Home page notification state persistence.
-- Stores per-user notification display state to enforce the 3-hour/3-per-day frequency
-- using Asia/Kolkata date boundaries. Does not rely on localStorage/sessionStorage.

create table if not exists public.user_notification_state (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  notification_id text not null, -- e.g. "ready_for_next_match"
  last_shown_at timestamptz,
  dismissed_at timestamptz,
  daily_display_count integer not null default 0,
  last_daily_reset timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, notification_id)
);

create index if not exists user_notif_state_user_idx on public.user_notification_state(user_id, notification_id);
create index if not exists user_notif_state_reset_idx on public.user_notification_state(last_daily_reset);

-- Grant authenticated select/insert/update access (delete revoked to prevent unwanted removal)
grant select, insert, update on public.user_notification_state to authenticated;
revoke delete on public.user_notification_state from authenticated;

-- Policies: users can manage their own state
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

-- Add a comment (COMMENT ON accepts one string literal, not an expression).
comment on table public.user_notification_state is
'Persistent per-user notification state for home page "Ready for Next Match?" notification. Enforces 3-hour minimum interval and 3-per-calendar-day maximum using Asia/Kolkata date boundaries. State survives browser refresh, logout/login, and cross-browser sessions. dismissed_at preserves dismissal permanently per notification ID.';
