-- Allow penalty-run events in match_score_events (paired with
-- 20261212142000_live_scorer_animation_events.sql, which teaches
-- record_match_score_event to handle event_kind='penalty').
begin;

alter table public.match_score_events
  drop constraint if exists match_score_events_event_kind_check;
alter table public.match_score_events
  add constraint match_score_events_event_kind_check
  check (event_kind in ('run', 'wide', 'no_ball', 'bye', 'leg_bye', 'wicket', 'penalty'));

notify pgrst, 'reload schema';
commit;
