-- Additive integrity migration: prevent overlapping availability windows.
--
-- The application already validates windows in save_team_availability_windows()
-- and save_team_match_slot(), but the table itself allowed duplicate or
-- overlapping ranges. This constraint makes the invariant database-enforced so
-- a bad insert or future function cannot produce contradictory time slots.
--
-- All operations are idempotent and preserve existing rows. There are currently
-- no overlapping windows, so the constraint validates immediately.

create extension if not exists btree_gist;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'team_availability_windows_no_overlap'
      and conrelid = 'public.team_availability_windows'::regclass
  ) then
    alter table public.team_availability_windows
      add constraint team_availability_windows_no_overlap
      exclude using gist (
        team_id with =,
        match_date with =,
        tsrange(match_date + start_time, match_date + end_time, '[)') with &&
      );
  end if;
end
$$;

comment on constraint team_availability_windows_no_overlap on public.team_availability_windows is
  'A team cannot have two availability windows that overlap on the same date.';
