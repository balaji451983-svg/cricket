-- Block scoring, scoreboard changes and undo while an account is suspended.
begin;

create or replace function public.enforce_score_event_account_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    perform public.assert_account_active(auth.uid());
    return old;
  end if;
  perform public.assert_account_active(new.created_by);
  return new;
end;
$$;

drop trigger if exists match_score_events_account_rules on public.match_score_events;
create trigger match_score_events_account_rules
  before insert or delete on public.match_score_events
  for each row execute function public.enforce_score_event_account_rules();

create or replace function public.enforce_scoreboard_account_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    perform public.assert_account_active(auth.uid());
    return old;
  end if;
  perform public.assert_account_active(coalesce(new.created_by, auth.uid()));
  return new;
end;
$$;

drop trigger if exists match_scoreboards_account_rules on public.match_scoreboards;
create trigger match_scoreboards_account_rules
  before insert or update on public.match_scoreboards
  for each row execute function public.enforce_scoreboard_account_rules();

commit;
