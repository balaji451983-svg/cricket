-- Keep the legacy teams.available_dates array consistent with the authoritative
-- team_availability_windows records.
--
-- The slot/calendar RPCs still consult teams.available_dates before evaluating
-- windows. That let a team with a real saved window incorrectly appear as
-- "Date unavailable" when the denormalised array had drifted. This migration
-- backfills missing dates and adds an insert trigger so future windows stay in
-- sync. It is additive: no dates, windows, teams, or requests are removed.

update public.teams as team
set available_dates = (
  select array_agg(distinct date_value order by date_value)
  from (
    select unnest(coalesce(team.available_dates, array[]::date[])) as date_value
    union
    select window_row.match_date
    from public.team_availability_windows as window_row
    where window_row.team_id = team.id
  ) as merged
)
where exists (
  select 1
  from public.team_availability_windows as window_row
  where window_row.team_id = team.id
    and not (window_row.match_date = any(coalesce(team.available_dates, array[]::date[])))
);

create or replace function public.sync_team_available_dates_from_window()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.teams
  set available_dates = (
        select array_agg(distinct date_value order by date_value)
        from (
          select unnest(coalesce(available_dates, array[]::date[])) as date_value
          union
          select new.match_date
        ) as merged
      ),
      updated_at = now()
  where id = new.team_id
    and not (new.match_date = any(coalesce(available_dates, array[]::date[])));
  return new;
end;
$$;

revoke all on function public.sync_team_available_dates_from_window() from public, anon, authenticated;

drop trigger if exists team_availability_windows_sync_dates on public.team_availability_windows;
create trigger team_availability_windows_sync_dates
after insert on public.team_availability_windows
for each row execute function public.sync_team_available_dates_from_window();
