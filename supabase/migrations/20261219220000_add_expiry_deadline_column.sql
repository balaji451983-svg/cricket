-- Add expiry_deadline column to matches table for 72-hour retention tracking.
-- This stores the exact timestamp when expired matches will be automatically removed.
-- deadline = scheduled_at + duration_minutes * interval '1 minute' + interval '72 hours'

alter table public.matches
  add column if not exists expiry_deadline timestamptz;

-- Update existing matches: calculate expiry_deadline from scheduled_at + duration + 72 hours
update public.matches
set expiry_deadline = scheduled_at + (coalesce(duration_minutes, 90) || ' minutes')::interval + interval '72 hours'
where expiry_deadline is null;

-- Add comment for clarity
comment on column public.matches.expiry_deadline is
'72-hour retention deadline for expired incomplete matches. ' ||
'Matches become TIME PASSED when scheduled_at passes. ' ||
'They are automatically removed 72 hours after this deadline. ' ||
'Used by backend cleanup job and frontend countdown.';

-- Grant select on the new column
grant select (expiry_deadline) on public.matches to authenticated;
