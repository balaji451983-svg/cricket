-- Additive backfill: make legacy date-only availability bookable.
--
-- Teams created before the hourly availability-window model only have
-- public.teams.available_dates and no rows in public.team_availability_windows.
-- The hourly request RPC and assert_match_slot both require an explicit window,
-- so those teams can never be matched even though their owners marked the dates
-- available.
--
-- For each non-archived team that has declared future dates but has no windows
-- at all, create one full-day window (04:00-19:00 Asia/Kolkata) per future date.
-- This preserves the previous date-level meaning without inventing extra dates.
-- Existing teams that already use windows are left completely untouched.

do $$
declare
  team_row record;
  available_date date;
  india_today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  for team_row in
    select team.id, team.available_dates
    from public.teams as team
    where team.archived_at is null
      and cardinality(coalesce(team.available_dates, array[]::date[])) > 0
      and not exists (
        select 1
        from public.team_availability_windows as existing_window
        where existing_window.team_id = team.id
      )
  loop
    foreach available_date in array team_row.available_dates
    loop
      if available_date is not null and available_date >= india_today then
        insert into public.team_availability_windows(team_id, match_date, start_time, end_time)
        values (team_row.id, available_date, time '04:00', time '19:00');
      end if;
    end loop;
  end loop;
end
$$;

comment on table public.team_availability_windows is
  'Per-team hourly availability windows. Legacy date-only teams were backfilled once with a 04:00-19:00 window for each declared future date.';
