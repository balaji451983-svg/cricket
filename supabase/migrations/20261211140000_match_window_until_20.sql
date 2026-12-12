-- Extend the daily match window from 04:00-19:00 to 04:00-20:00 IST
-- (4 AM to 8 PM) for availability windows, published slots, bookings, and
-- match validation. This is additive: every previously valid slot remains
-- valid, and only the upper bound moves from 7 PM to 8 PM.

alter table public.team_availability_windows
  drop constraint if exists team_availability_windows_end_check;
alter table public.team_availability_windows
  add constraint team_availability_windows_end_check check (
    end_time <= time '20:00'
    and extract(minute from end_time)::integer % 30 = 0
    and extract(second from end_time) = 0
  );

alter table public.team_match_slots
  drop constraint if exists team_match_slots_end_check;
alter table public.team_match_slots
  add constraint team_match_slots_end_check check (
    end_time > start_time
    and end_time <= time '20:00'
    and extract(minute from end_time)::integer = 0
    and extract(second from end_time) = 0
  );

alter table public.team_match_slots
  drop constraint if exists team_match_slots_start_check;
alter table public.team_match_slots
  add constraint team_match_slots_start_check check (
    start_time >= time '04:00'
    and start_time < time '20:00'
    and extract(minute from start_time)::integer = 0
    and extract(second from start_time) = 0
  );

-- Recreate the scheduling functions with the 8 PM upper bound. The loop
-- bounds and the 15-slot generators become 16 slots (04:00 through 19:00
-- starts) so a one-hour match can start at 7 PM and finish at 8 PM.
do $$
declare
  target record;
  def text;
begin
  for target in
    select p.oid, p.proname
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prokind = 'f'
      and p.proname in (
        'sync_team_match_slot_fields',
        'save_team_match_slot',
        'get_team_booking_calendar',
        'assert_match_slot',
        'save_team_availability_windows',
        'get_match_request_time_slots'
      )
  loop
    def := pg_get_functiondef(target.oid);
    def := replace(def, '0..14', '0..15');
    def := replace(def, '0, 14', '0, 15');
    def := replace(def, 'time ''19:00''', 'time ''20:00''');
    def := replace(def, '04_00_TO_19_00', '04_00_TO_20_00');
    def := replace(def, '04:00-19:00', '04:00-20:00');
    execute def;
  end loop;
end $$;

comment on function public.save_team_match_slot(uuid, date, time without time zone, integer) is
  'Saves a published match slot that must fit inside the 04:00-20:00 IST window.';
