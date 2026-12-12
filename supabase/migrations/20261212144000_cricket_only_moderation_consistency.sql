-- Cricket-only moderation consistency:
-- 1) Automated AI/heuristic classification stored on team/player reports.
-- 2) Match-request messages pass through the same server moderation RPC
--    as team chat and AI chat before they can be stored.
begin;

alter table public.team_reports
  add column if not exists ai_category text,
  add column if not exists ai_severity text,
  add column if not exists ai_assessment jsonb not null default '{}'::jsonb;

alter table public.player_reports
  add column if not exists ai_category text,
  add column if not exists ai_severity text,
  add column if not exists ai_assessment jsonb not null default '{}'::jsonb;

-- Automated assessment only. Status stays 'pending' until a Supervisor
-- verifies or rejects; this never auto-punishes the reported user.
create or replace function public.classify_report_content()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_text text;
  v_flags text[];
  v_category text := 'other';
  v_severity text := 'low';
  v_confidence numeric := 0.55;
begin
  v_text := left(
    coalesce(new.reason, '') || ' ' || coalesce(new.description, '') || ' ' || coalesce(new.evidence_url, ''),
    4000
  );
  v_flags := public.chat_content_flags(v_text);

  if 'threat' = any (v_flags) then
    v_category := 'threat'; v_severity := 'high'; v_confidence := 0.90;
  elsif 'sexual' = any (v_flags) then
    v_category := 'sexual'; v_severity := 'high'; v_confidence := 0.90;
  elsif 'hate' = any (v_flags) then
    v_category := 'hate'; v_severity := 'high'; v_confidence := 0.88;
  elsif 'harassment' = any (v_flags) then
    v_category := 'harassment'; v_severity := 'medium'; v_confidence := 0.82;
  elsif 'abusive' = any (v_flags) then
    v_category := 'abusive'; v_severity := 'medium'; v_confidence := 0.78;
  elsif 'spam' = any (v_flags) then
    v_category := 'spam'; v_severity := 'low'; v_confidence := 0.70;
  elsif lower(coalesce(new.reason, '')) like '%no-show%'
     or lower(coalesce(new.reason, '')) like '%no_show%'
     or lower(coalesce(new.reason, '')) like '%cancellation%' then
    v_category := 'match_no_show'; v_severity := 'low'; v_confidence := 0.60;
  elsif lower(coalesce(new.reason, '')) like '%cheat%' then
    v_category := 'cheating'; v_severity := 'medium'; v_confidence := 0.65;
  end if;

  new.ai_category := v_category;
  new.ai_severity := v_severity;
  new.ai_assessment := jsonb_build_object(
    'automated', true,
    'source', 'server_heuristic',
    'categories', to_jsonb(v_flags),
    'confidence', v_confidence,
    'requires_human_review', v_severity = 'high' or v_flags && array['threat', 'sexual', 'hate']::text[],
    'note', 'Automated assessment only; not a confirmed human finding. Status remains pending Supervisor review.'
  );
  return new;
end;
$$;
revoke all on function public.classify_report_content() from public, anon, authenticated;

drop trigger if exists team_reports_classify_content on public.team_reports;
create trigger team_reports_classify_content
  before insert on public.team_reports
  for each row execute function public.classify_report_content();

drop trigger if exists player_reports_classify_content on public.player_reports;
create trigger player_reports_classify_content
  before insert on public.player_reports
  for each row execute function public.classify_report_content();

-- Same moderation gate for match-request messages. Scheduling fields remain
-- optional to send; only the free-text message is moderated, and only an
-- actually-blocked message prevents the pending request from being stored.
create or replace function public.validate_match_request_schedule()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_owner uuid;
  target_owner uuid;
  v_check jsonb;
begin
  if new.status <> 'pending' then
    return new;
  end if;

  select owner_id into source_owner
  from public.teams
  where id = new.source_team_id and archived_at is null;
  select owner_id into target_owner
  from public.teams
  where id = new.target_team_id and archived_at is null;

  if source_owner is null or target_owner is null
     or source_owner <> new.created_by
     or source_owner = target_owner then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_TEAM_ACCESS_DENIED';
  end if;
  if auth.uid() is not null and auth.uid() <> new.created_by then
    raise exception using errcode = '42501', message = 'MATCH_REQUEST_CREATOR_MISMATCH';
  end if;
  if new.source_team_id = new.target_team_id then
    raise exception using errcode = '22023', message = 'SAME_TEAM_NOT_ALLOWED';
  end if;

  if nullif(btrim(new.message), '') is not null then
    v_check := public.moderate_chat_content(new.message, new.id, 'match_request', null);
    if coalesce((v_check->>'allowed')::boolean, false) is not true then
      raise exception using
        errcode = '42501',
        message = coalesce(nullif(v_check->>'code', ''), 'CONTENT_BLOCKED') || ':' ||
          coalesce(nullif(v_check->>'message', ''), 'Your match request message was blocked by moderation.');
    end if;
  end if;

  -- No requirement for proposed_at, duration choice, ground, availability,
  -- conflict, overs or XI details merely to send a match request.
  return new;
end;
$$;

revoke all on function public.validate_match_request_schedule()
  from public, anon, authenticated;

notify pgrst, 'reload schema';
commit;
