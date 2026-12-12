-- ============================================================================
-- BATZILO — trusted moderation, suspension, cooldown and settings functions.
-- Apply after 20261212120000_trust_safety_schema.sql.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- Shared helpers
-- ---------------------------------------------------------------------------
create or replace function public.notify_moderation_user(p_user_id uuid, p_title text, p_body text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_user_id is null then return; end if;
  insert into public.notifications (user_id, title, body)
  values (p_user_id, left(coalesce(p_title, 'BATZILO update'), 160), left(coalesce(p_body, ''), 1000));
end;
$$;

create or replace function public.notify_supervisors(p_title text, p_body text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.notifications (user_id, title, body)
  select distinct profile.id, left(coalesce(p_title, 'Moderation update'), 160), left(coalesce(p_body, ''), 1000)
  from public.profiles as profile
  join public.supervisor_emails as supervisor
    on supervisor.email = lower(coalesce(profile.email, ''));
end;
$$;

create or replace function public.expire_moderation_records()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.account_suspensions
  set status = 'expired'
  where status = 'active'
    and expires_at <= now();

  update public.account_moderation as moderation
  set status = 'Active', updated_at = now()
  where moderation.status = 'Temporarily Suspended'
    and not exists (
      select 1 from public.account_suspensions as suspension
      where suspension.user_id = moderation.user_id
        and suspension.status = 'active'
        and suspension.expires_at > now()
    );
end;
$$;

create or replace function public.assert_account_active(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  suspension public.account_suspensions%rowtype;
begin
  if p_user_id is null then return; end if;
  perform public.expire_moderation_records();
  select * into suspension
  from public.account_suspensions
  where user_id = p_user_id
    and status = 'active'
    and expires_at > now()
  order by expires_at desc
  limit 1;
  if found then
    raise exception using errcode = '42501',
      message = 'ACCOUNT_SUSPENDED:' || suspension.reference_code;
  end if;
end;
$$;

create or replace function public.assert_supervisor()
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_supervisor() then
    raise exception using errcode = '42501', message = 'SUPERVISOR_REQUIRED';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Account status read by the app after every sign-in/refresh.
-- ---------------------------------------------------------------------------
create or replace function public.get_my_account_status()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_status text;
  v_warnings integer := 0;
  v_suspension jsonb;
  v_appeal jsonb;
  v_terms text;
  v_chat text;
  v_supervisor boolean := false;
begin
  if uid is null then
    return jsonb_build_object('authenticated', false, 'server_now', now());
  end if;

  perform public.expire_moderation_records();
  insert into public.account_moderation (user_id) values (uid) on conflict (user_id) do nothing;

  select status, warning_count into v_status, v_warnings
  from public.account_moderation where user_id = uid;

  select to_jsonb(item) into v_suspension
  from (
    select id, reference_code, reason, policy_slug, starts_at, expires_at,
           duration_minutes, status, source
    from public.account_suspensions
    where user_id = uid and status = 'active' and expires_at > now()
    order by starts_at desc
    limit 1
  ) as item;

  select to_jsonb(item) into v_appeal
  from (
    select id, reference_code, suspension_id, status, message, submitted_at,
           reviewed_at, decision_note
    from public.suspension_appeals
    where user_id = uid
    order by submitted_at desc
    limit 1
  ) as item;

  select policy_version into v_terms
  from public.user_policy_consents
  where user_id = uid and policy_version = '2026-12-12'
  limit 1;

  select policy_version into v_chat
  from public.policy_acceptances
  where user_id = uid and policy_slug = 'chat-ai-usage'
  order by accepted_at desc
  limit 1;

  select public.is_supervisor() into v_supervisor;

  if v_suspension is not null then
    v_status := 'Temporarily Suspended';
  end if;

  return jsonb_build_object(
    'authenticated', true,
    'server_now', now(),
    'status', coalesce(v_status, 'Active'),
    'warning_count', coalesce(v_warnings, 0),
    'suspension', v_suspension,
    'appeal', v_appeal,
    'terms_accepted', v_terms is not null,
    'terms_version', v_terms,
    'chat_guidelines_version', v_chat,
    'supervisor', v_supervisor,
    'support_email', 'laxmananoffical@gmail.com'
  );
end;
$$;
revoke all on function public.get_my_account_status() from public, anon;
grant execute on function public.get_my_account_status() to authenticated;

create or replace function public.accept_policy_document(p_slug text, p_version text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_row public.policy_acceptances%rowtype;
begin
  if uid is null then
    raise exception using errcode = '42501', message = 'SIGN_IN_REQUIRED';
  end if;
  if coalesce(p_slug, '') = '' or coalesce(p_version, '') = '' then
    raise exception using errcode = '22023', message = 'POLICY_VERSION_REQUIRED';
  end if;

  insert into public.policy_acceptances (user_id, policy_slug, policy_version)
  values (uid, p_slug, p_version)
  on conflict (user_id, policy_slug, policy_version) do nothing;

  select * into v_row
  from public.policy_acceptances
  where user_id = uid and policy_slug = p_slug and policy_version = p_version
  limit 1;

  return jsonb_build_object(
    'policy_slug', v_row.policy_slug,
    'policy_version', v_row.policy_version,
    'accepted_at', v_row.accepted_at
  );
end;
$$;
revoke all on function public.accept_policy_document(text, text) from public, anon;
grant execute on function public.accept_policy_document(text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- Theme + accessibility preferences (explicit save only).
-- ---------------------------------------------------------------------------
create or replace function public.get_app_user_settings()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  result jsonb;
begin
  if uid is null then return null; end if;
  select to_jsonb(item) into result
  from (
    select theme, text_scale, high_contrast, reduce_motion, line_spacing,
           easy_read, larger_targets, strong_focus, notify_requests,
           notify_messages, notify_team_updates, preferred_format,
           preferred_ball_type, updated_at
    from public.app_user_settings
    where user_id = uid
  ) as item;
  return result;
end;
$$;
revoke all on function public.get_app_user_settings() from public, anon;
grant execute on function public.get_app_user_settings() to authenticated;

create or replace function public.save_app_user_settings(p_settings jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  current_row public.app_user_settings%rowtype;
  v_theme text;
  v_text_scale text;
  v_result jsonb;
begin
  if uid is null then
    raise exception using errcode = '42501', message = 'SIGN_IN_REQUIRED';
  end if;
  if p_settings is null or jsonb_typeof(p_settings) <> 'object' then
    raise exception using errcode = '22023', message = 'INVALID_SETTINGS_PAYLOAD';
  end if;

  insert into public.app_user_settings (user_id) values (uid) on conflict (user_id) do nothing;
  select * into current_row from public.app_user_settings where user_id = uid;

  v_theme := coalesce(nullif(p_settings ->> 'theme', ''), current_row.theme);
  v_text_scale := coalesce(nullif(p_settings ->> 'text_scale', ''), current_row.text_scale);
  if v_theme not in ('royal-blue', 'sunset-orange') then
    raise exception using errcode = '22023', message = 'INVALID_THEME';
  end if;
  if v_text_scale not in ('small', 'default', 'large', 'xlarge') then
    raise exception using errcode = '22023', message = 'INVALID_TEXT_SCALE';
  end if;

  update public.app_user_settings
  set theme = v_theme,
      text_scale = v_text_scale,
      high_contrast = coalesce((p_settings ->> 'high_contrast')::boolean, current_row.high_contrast),
      reduce_motion = coalesce((p_settings ->> 'reduce_motion')::boolean, current_row.reduce_motion),
      line_spacing = coalesce((p_settings ->> 'line_spacing')::boolean, current_row.line_spacing),
      easy_read = coalesce((p_settings ->> 'easy_read')::boolean, current_row.easy_read),
      larger_targets = coalesce((p_settings ->> 'larger_targets')::boolean, current_row.larger_targets),
      strong_focus = coalesce((p_settings ->> 'strong_focus')::boolean, current_row.strong_focus),
      notify_requests = coalesce((p_settings ->> 'notify_requests')::boolean, current_row.notify_requests),
      notify_messages = coalesce((p_settings ->> 'notify_messages')::boolean, current_row.notify_messages),
      notify_team_updates = coalesce((p_settings ->> 'notify_team_updates')::boolean, current_row.notify_team_updates),
      preferred_format = coalesce(nullif(p_settings ->> 'preferred_format', ''), current_row.preferred_format),
      preferred_ball_type = coalesce(nullif(p_settings ->> 'preferred_ball_type', ''), current_row.preferred_ball_type),
      updated_at = now()
  where user_id = uid;

  select to_jsonb(item) into v_result
  from (
    select theme, text_scale, high_contrast, reduce_motion, line_spacing,
           easy_read, larger_targets, strong_focus, notify_requests,
           notify_messages, notify_team_updates, preferred_format,
           preferred_ball_type, updated_at
    from public.app_user_settings where user_id = uid
  ) as item;
  return v_result;
end;
$$;
revoke all on function public.save_app_user_settings(jsonb) from public, anon;
grant execute on function public.save_app_user_settings(jsonb) to authenticated;

-- ---------------------------------------------------------------------------
-- Server-side chat moderation.
-- ---------------------------------------------------------------------------
create or replace function public.chat_content_flags(p_text text)
returns text[]
language plpgsql
immutable
set search_path = ''
as $$
declare
  text_value text := lower(coalesce(p_text, ''));
  flags text[] := '{}';
begin
  if text_value ~ '(fuck|fucking|motherfuck|bitch|bastard|cunt|asshole|dickhead|shithead|whore|slut)' then
    flags := array_append(flags, 'abusive');
  end if;
  if text_value ~ '(kill[[:space:]]*(you|u|him|her|them|yourself)|murder[[:space:]]*(you|u|him|her|them)|stab[[:space:]]*(you|u|him|her|them)|shoot[[:space:]]*(you|u|him|her|them)|beat[[:space:]]+(you|u|him|her|them)[[:space:]]+up|kys|go[[:space:]]+die|i[[:space:]]+will[[:space:]]+find[[:space:]]+you|threaten[[:space:]]+to[[:space:]]+(kill|hurt|attack))' then
    flags := array_append(flags, 'threat');
  end if;
  if text_value ~ '(nigg|faggot|retard|chink|kike|tranny|paki[[:space:]]+scum)' then
    flags := array_append(flags, 'hate');
  end if;
  if text_value ~ '(send|show|want|need)[[:space:]]+(me[[:space:]]+)?(your[[:space:]]+)?(nude|nudes|porn|naked)|(sexting|sexual[[:space:]]+favou?rs|blowjob|handjob|sex[[:space:]]+chat)' then
    flags := array_append(flags, 'sexual');
  end if;
  if text_value ~ '(bit\.ly|tinyurl\.com|t\.me/|wa\.me/|free[[:space:]]+money|earn[[:space:]]+money|loan[[:space:]]+offer|investment[[:space:]]+plan|click[[:space:]]+here[[:space:]]+to[[:space:]]+win|double[[:space:]]+your[[:space:]]+money)' then
    flags := array_append(flags, 'spam');
  end if;
  if text_value ~ '(no[[:space:]]+one[[:space:]]+wants[[:space:]]+you|you[[:space:]]+are[[:space:]]+(worthless|useless|trash|a[[:space:]]+loser)|shut[[:space:]]+up[[:space:]]+(idiot|moron)|nobody[[:space:]]+likes[[:space:]]+you)' then
    flags := array_append(flags, 'harassment');
  end if;
  return flags;
end;
$$;

create or replace function public.moderate_chat_content(
  p_text text,
  p_client_id uuid default gen_random_uuid(),
  p_context text default 'chat',
  p_conversation_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_flags text[];
  v_severity text := 'medium';
  v_client_id uuid := coalesce(p_client_id, gen_random_uuid());
  v_violation public.chat_violations%rowtype;
  v_window_seconds bigint := 604800;
  v_count integer := 0;
  v_action text := 'warning';
  v_message text;
  v_suspension public.account_suspensions%rowtype;
  v_minutes integer;
  v_active public.account_suspensions%rowtype;
begin
  if uid is null then
    return jsonb_build_object('allowed', false, 'message', 'Sign in before sending messages.', 'code', 'SIGN_IN_REQUIRED');
  end if;
  perform public.expire_moderation_records();

  v_flags := public.chat_content_flags(p_text);

  select * into v_active
  from public.account_suspensions
  where user_id = uid and status = 'active' and expires_at > now()
  order by expires_at desc limit 1;
  if found then
    return jsonb_build_object(
      'allowed', false,
      'message', 'Your account is temporarily suspended.',
      'code', 'ACCOUNT_SUSPENDED',
      'suspension', to_jsonb(v_active)
    );
  end if;

  if coalesce(cardinality(v_flags), 0) = 0 then
    return jsonb_build_object('allowed', true, 'flags', '{}'::text[]);
  end if;

  -- Serialize per-user violation counting; no race between concurrent sends.
  perform pg_advisory_xact_lock(hashtextextended('chat-violation:' || uid::text, 0));

  if v_flags && array['threat', 'hate', 'sexual']::text[] then
    v_severity := 'high';
  elsif v_flags && array['abusive', 'harassment']::text[] then
    v_severity := 'medium';
  else
    v_severity := 'low';
  end if;

  insert into public.chat_violations (
    user_id, client_id, context, conversation_id, excerpt, categories, severity, action_taken, requires_review
  ) values (
    uid, v_client_id, left(coalesce(p_context, 'chat'), 30), p_conversation_id,
    left(coalesce(p_text, ''), 500), v_flags, v_severity, 'warning', v_severity = 'high'
  )
  on conflict (user_id, client_id) do nothing
  returning * into v_violation;

  if v_violation.id is null then
    return jsonb_build_object(
      'allowed', false,
      'message', 'This message was already reviewed and was not sent.',
      'code', 'MODERATION_DUPLICATE'
    );
  end if;

  select duration_seconds into v_window_seconds
  from public.cooldown_settings where key = 'chat_violation_window';
  v_window_seconds := coalesce(v_window_seconds, 604800);

  select count(*) into v_count
  from public.chat_violations
  where user_id = uid
    and created_at > now() - make_interval(secs => v_window_seconds);

  update public.account_moderation
  set violation_count = v_count,
      last_violation_at = now(),
      status = case when status = 'Permanently Suspended' then status else 'Under Review' end,
      updated_at = now()
  where user_id = uid;

  if v_count = 1 then
    v_action := 'warning_1';
    v_message := 'Sensitive or inappropriate content detected. Please follow our community guidelines. Repeated violations may result in temporary account suspension.';
  elsif v_count = 2 then
    v_action := 'warning_2';
    v_message := 'This is your second warning. Please avoid abusive or inappropriate messages. A further violation may temporarily suspend your account.';
  else
    v_minutes := case when v_count = 3 then 30 else 4320 end;
    insert into public.account_suspensions (
      user_id, reason, policy_slug, starts_at, expires_at, duration_minutes, source
    ) values (
      uid,
      'Repeated community guideline violations (chat)',
      'community-guidelines',
      now(),
      now() + make_interval(mins => v_minutes),
      v_minutes,
      'automatic'
    )
    returning * into v_suspension;

    update public.account_moderation
    set status = 'Temporarily Suspended', updated_at = now()
    where user_id = uid;

    v_action := case when v_minutes = 30 then 'suspension_30m' else 'suspension_72h' end;
    v_message := case
      when v_minutes = 30 then 'Your account has been temporarily suspended for 30 minutes due to repeated community guideline violations. Please review our rules before continuing.'
      else 'Your account has been temporarily suspended for 72 hours due to repeated community guideline violations. Please review our rules and submit an appeal if you believe this is a mistake.'
    end;

    perform public.notify_moderation_user(
      uid,
      'Account temporarily suspended',
      case when v_minutes = 30
        then 'Your account has been temporarily suspended for 30 minutes due to repeated community guideline violations.'
        else 'Your account has been temporarily suspended for 72 hours due to repeated community guideline violations.'
      end || ' Reference: ' || v_suspension.reference_code
    );
    perform public.notify_supervisors(
      'Automatic suspension issued',
      'A ' || v_minutes || '-minute suspension was applied for repeated chat violations. Reference: ' || v_suspension.reference_code
    );
    insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
    values (null, 'automatic_chat_suspension', uid, jsonb_build_object(
      'reference', v_suspension.reference_code, 'minutes', v_minutes, 'violations', v_count, 'flags', v_flags
    ));
  end if;

  update public.chat_violations
  set action_taken = v_action, warning_number = v_count
  where id = v_violation.id;

  return jsonb_build_object(
    'allowed', false,
    'code', 'CONTENT_BLOCKED',
    'flags', v_flags,
    'severity', v_severity,
    'warning_number', v_count,
    'action', v_action,
    'message', v_message,
    'suspension', case when v_suspension.id is null then null else to_jsonb(v_suspension) end,
    'requires_review', v_severity = 'high'
  );
end;
$$;
revoke all on function public.moderate_chat_content(text, uuid, text, uuid) from public, anon;
grant execute on function public.moderate_chat_content(text, uuid, text, uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- Cooldown / suspension enforcement triggers.
-- ---------------------------------------------------------------------------
create or replace function public.get_team_creation_status()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_enabled boolean := true;
  v_seconds bigint := 900;
  v_repeat_enabled boolean := true;
  v_repeat_seconds bigint := 86400;
  v_repeat_limit integer := 2;
  v_last timestamptz;
  v_recent integer := 0;
  v_next timestamptz;
  v_reason text := '';
begin
  if uid is null then return jsonb_build_object('allowed', false); end if;
  perform public.expire_moderation_records();

  select enabled, duration_seconds into v_enabled, v_seconds
  from public.cooldown_settings where key = 'team_creation';
  select enabled, duration_seconds, limit_count into v_repeat_enabled, v_repeat_seconds, v_repeat_limit
  from public.cooldown_settings where key = 'team_repeat_creation';

  select max(created_at) into v_last from public.teams where owner_id = uid;
  select count(*) into v_recent
  from public.teams
  where owner_id = uid and created_at > now() - interval '24 hours';

  if coalesce(v_enabled, true) and v_last is not null then
    v_next := v_last + make_interval(secs => coalesce(v_seconds, 900));
    if now() < v_next then
      v_reason := 'A short cooldown applies after creating a team.';
    end if;
  end if;

  if coalesce(v_repeat_enabled, true)
     and v_recent >= coalesce(v_repeat_limit, 2)
     and v_last is not null then
    if v_next is null or v_next < v_last + make_interval(secs => coalesce(v_repeat_seconds, 86400)) then
      v_next := v_last + make_interval(secs => coalesce(v_repeat_seconds, 86400));
    end if;
    if now() < v_next then
      v_reason := 'Several teams were created in the last 24 hours. A longer cooldown is active.';
    end if;
  end if;

  return jsonb_build_object(
    'allowed', v_next is null or now() >= v_next,
    'reason', v_reason,
    'remaining_seconds', case when v_next is null then 0 else greatest(0, ceil(extract(epoch from (v_next - now()))))::integer end,
    'next_allowed_at', v_next,
    'server_now', now(),
    'teams_created_24h', v_recent
  );
end;
$$;
revoke all on function public.get_team_creation_status() from public, anon;
grant execute on function public.get_team_creation_status() to authenticated;

create or replace function public.assert_team_creation_allowed(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  status jsonb;
begin
  status := public.get_team_creation_status();
  -- The RPC reads auth.uid(); when the trigger runs for that same user the
  -- guard below is meaningful. Service-role maintenance is not blocked.
  if p_user_id is distinct from auth.uid() then return; end if;
  if coalesce((status ->> 'allowed')::boolean, true) = false then
    raise exception using errcode = 'P0001',
      message = 'TEAM_CREATION_COOLDOWN:' || coalesce(status ->> 'remaining_seconds', '60');
  end if;
end;
$$;

create or replace function public.enforce_team_account_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.assert_account_active(new.owner_id);
  if tg_op = 'INSERT' then
    perform public.assert_team_creation_allowed(new.owner_id);
  end if;
  return new;
end;
$$;

drop trigger if exists teams_enforce_account_rules on public.teams;
create trigger teams_enforce_account_rules
  before insert or update on public.teams
  for each row execute function public.enforce_team_account_rules();

create or replace function public.enforce_match_request_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_enabled boolean := true;
  v_seconds bigint := 60;
  v_last timestamptz;
begin
  perform public.assert_account_active(new.created_by);
  if tg_op = 'INSERT' then
    select enabled, duration_seconds into v_enabled, v_seconds
    from public.cooldown_settings where key = 'match_request';
    if coalesce(v_enabled, true) then
      select max(created_at) into v_last
      from public.match_requests where created_by = new.created_by;
      if v_last is not null and now() < v_last + make_interval(secs => coalesce(v_seconds, 60)) then
        raise exception using errcode = 'P0001',
          message = 'MATCH_REQUEST_COOLDOWN:' || greatest(1, ceil(extract(epoch from (v_last + make_interval(secs => coalesce(v_seconds, 60)) - now()))))::integer;
      end if;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists match_requests_enforce_account_rules on public.match_requests;
create trigger match_requests_enforce_account_rules
  before insert or update on public.match_requests
  for each row execute function public.enforce_match_request_rules();

create or replace function public.enforce_chat_message_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_enabled boolean := true;
  v_seconds bigint := 60;
  v_limit integer := 20;
  v_count integer := 0;
begin
  perform public.assert_account_active(new.user_id);
  select enabled, duration_seconds, limit_count into v_enabled, v_seconds, v_limit
  from public.cooldown_settings where key = 'chat_rate';
  if coalesce(v_enabled, true) then
    select count(*) into v_count
    from public.chat_messages
    where user_id = new.user_id
      and created_at > now() - make_interval(secs => coalesce(v_seconds, 60));
    if v_count >= coalesce(v_limit, 20) then
      raise exception using errcode = 'P0001', message = 'CHAT_RATE_LIMIT';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists chat_messages_enforce_account_rules on public.chat_messages;
create trigger chat_messages_enforce_account_rules
  before insert on public.chat_messages
  for each row execute function public.enforce_chat_message_rules();

create or replace function public.enforce_profile_account_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is not null and auth.uid() = new.id then
    perform public.assert_account_active(new.id);
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_enforce_account_rules on public.profiles;
create trigger profiles_enforce_account_rules
  before update on public.profiles
  for each row execute function public.enforce_profile_account_rules();

create or replace function public.enforce_team_child_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_team_id uuid;
  v_owner uuid;
begin
  v_team_id := case when tg_op = 'DELETE' then old.team_id else new.team_id end;
  select owner_id into v_owner from public.teams where id = v_team_id;
  if v_owner is not null then
    perform public.assert_account_active(v_owner);
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end;
$$;

drop trigger if exists team_availability_enforce_account_rules on public.team_availability_windows;
create trigger team_availability_enforce_account_rules
  before insert or update or delete on public.team_availability_windows
  for each row execute function public.enforce_team_child_rules();

drop trigger if exists team_slots_enforce_account_rules on public.team_match_slots;
create trigger team_slots_enforce_account_rules
  before insert or update or delete on public.team_match_slots
  for each row execute function public.enforce_team_child_rules();

create or replace function public.enforce_ai_message_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.assert_account_active(new.user_id);
  if new.role = 'user' and coalesce(cardinality(public.chat_content_flags(new.content)), 0) > 0 then
    raise exception using errcode = 'P0001', message = 'AI_MESSAGE_BLOCKED';
  end if;
  return new;
end;
$$;

drop trigger if exists ai_messages_enforce_account_rules on public.ai_messages;
create trigger ai_messages_enforce_account_rules
  before insert on public.ai_messages
  for each row execute function public.enforce_ai_message_rules();

-- ---------------------------------------------------------------------------
-- Reporting
-- ---------------------------------------------------------------------------
create or replace function public.submit_team_report(
  p_reporter_team_id uuid,
  p_reported_team_id uuid,
  p_reason text,
  p_description text,
  p_incident_date date default null,
  p_evidence_url text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_owner uuid;
  v_reported_owner uuid;
  v_reported_name text;
  v_window bigint := 86400;
  v_limit integer := 3;
  v_enabled boolean := true;
  v_count integer := 0;
  v_report public.team_reports%rowtype;
begin
  if uid is null then
    raise exception using errcode = '42501', message = 'SIGN_IN_REQUIRED';
  end if;
  perform public.assert_account_active(uid);

  select owner_id into v_owner from public.teams where id = p_reporter_team_id and archived_at is null;
  if v_owner is distinct from uid then
    raise exception using errcode = '42501', message = 'REPORT_REPORTER_TEAM_DENIED';
  end if;
  select owner_id, name into v_reported_owner, v_reported_name
  from public.teams where id = p_reported_team_id and archived_at is null;
  if v_reported_owner is null then
    raise exception using errcode = 'P0002', message = 'REPORTED_TEAM_NOT_FOUND';
  end if;
  if p_reporter_team_id = p_reported_team_id then
    raise exception using errcode = '22023', message = 'REPORT_SAME_TEAM';
  end if;
  if length(coalesce(trim(p_description), '')) < 10 then
    raise exception using errcode = '22023', message = 'REPORT_DESCRIPTION_REQUIRED';
  end if;

  select enabled, duration_seconds, limit_count into v_enabled, v_window, v_limit
  from public.cooldown_settings where key = 'reporting_abuse';
  if coalesce(v_enabled, true) then
    select count(*) into v_count
    from public.team_reports
    where reporter_user_id = uid
      and created_at > now() - make_interval(secs => coalesce(v_window, 86400));
    if v_count >= coalesce(v_limit, 3) then
      raise exception using errcode = 'P0001', message = 'REPORT_RATE_LIMIT';
    end if;
  end if;

  insert into public.team_reports (
    reporter_user_id, reporter_team_id, reported_team_id, reported_user_id,
    reason, description, evidence_url, incident_date
  ) values (
    uid, p_reporter_team_id, p_reported_team_id, v_reported_owner,
    left(coalesce(p_reason, 'other'), 80), left(coalesce(p_description, ''), 2000),
    nullif(trim(coalesce(p_evidence_url, '')), ''),
    coalesce(p_incident_date, (now() at time zone 'Asia/Kolkata')::date)
  )
  on conflict do nothing
  returning * into v_report;

  if v_report.id is null then
    raise exception using errcode = '23505', message = 'REPORT_ALREADY_SUBMITTED';
  end if;

  perform public.notify_supervisors(
    'New team report submitted',
    'A report against "' || coalesce(v_reported_name, 'a team') || '" is waiting for review. Report ID: ' || v_report.id
  );
  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (uid, 'team_report_submitted', v_reported_owner, jsonb_build_object(
    'report_id', v_report.id, 'reported_team_id', p_reported_team_id, 'reason', p_reason
  ));

  return jsonb_build_object(
    'id', v_report.id,
    'status', v_report.status,
    'reported_team_id', v_report.reported_team_id,
    'incident_date', v_report.incident_date,
    'created_at', v_report.created_at
  );
end;
$$;
revoke all on function public.submit_team_report(uuid, uuid, text, text, date, text) from public, anon;
grant execute on function public.submit_team_report(uuid, uuid, text, text, date, text) to authenticated;

create or replace function public.submit_player_report(
  p_reported_user_id uuid,
  p_reason text,
  p_description text,
  p_incident_date date default null,
  p_evidence_url text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_report public.player_reports%rowtype;
begin
  if uid is null then
    raise exception using errcode = '42501', message = 'SIGN_IN_REQUIRED';
  end if;
  perform public.assert_account_active(uid);
  if p_reported_user_id = uid then
    raise exception using errcode = '22023', message = 'REPORT_SAME_USER';
  end if;
  if length(coalesce(trim(p_description), '')) < 10 then
    raise exception using errcode = '22023', message = 'REPORT_DESCRIPTION_REQUIRED';
  end if;

  insert into public.player_reports (
    reporter_user_id, reported_user_id, reason, description, evidence_url, incident_date
  ) values (
    uid, p_reported_user_id, left(coalesce(p_reason, 'other'), 80),
    left(coalesce(p_description, ''), 2000),
    nullif(trim(coalesce(p_evidence_url, '')), ''),
    coalesce(p_incident_date, (now() at time zone 'Asia/Kolkata')::date)
  )
  on conflict do nothing
  returning * into v_report;

  if v_report.id is null then
    raise exception using errcode = '23505', message = 'REPORT_ALREADY_SUBMITTED';
  end if;

  perform public.notify_supervisors(
    'New player report submitted',
    'A player report is waiting for review. Report ID: ' || v_report.id
  );
  return jsonb_build_object('id', v_report.id, 'status', v_report.status, 'created_at', v_report.created_at);
end;
$$;
revoke all on function public.submit_player_report(uuid, text, text, date, text) from public, anon;
grant execute on function public.submit_player_report(uuid, text, text, date, text) to authenticated;

-- ---------------------------------------------------------------------------
-- Appeals
-- ---------------------------------------------------------------------------
create or replace function public.submit_suspension_appeal(p_suspension_id uuid, p_message text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_suspension public.account_suspensions%rowtype;
  v_appeal public.suspension_appeals%rowtype;
begin
  if uid is null then
    raise exception using errcode = '42501', message = 'SIGN_IN_REQUIRED';
  end if;
  perform public.expire_moderation_records();

  select * into v_suspension
  from public.account_suspensions
  where id = p_suspension_id and user_id = uid and status = 'active' and expires_at > now();
  if not found then
    raise exception using errcode = 'P0002', message = 'SUSPENSION_NOT_ACTIVE';
  end if;
  if v_suspension.duration_minutes < 2880 then
    raise exception using errcode = '42501', message = 'APPEAL_NOT_AVAILABLE';
  end if;
  if length(coalesce(trim(p_message), '')) < 10 then
    raise exception using errcode = '22023', message = 'APPEAL_MESSAGE_REQUIRED';
  end if;

  select * into v_appeal
  from public.suspension_appeals
  where suspension_id = v_suspension.id
    and status in ('Submitted', 'Under Review')
  order by submitted_at desc limit 1;
  if found then
    return jsonb_build_object(
      'id', v_appeal.id, 'reference_code', v_appeal.reference_code,
      'status', v_appeal.status, 'existing', true
    );
  end if;

  insert into public.suspension_appeals (suspension_id, user_id, message, status)
  values (v_suspension.id, uid, left(trim(p_message), 4000), 'Submitted')
  returning * into v_appeal;

  perform public.notify_supervisors(
    'Suspension appeal submitted',
    'Appeal ' || v_appeal.reference_code || ' is waiting for review. Suspension: ' || v_suspension.reference_code
  );
  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (uid, 'suspension_appeal_submitted', uid, jsonb_build_object(
    'appeal_id', v_appeal.id, 'appeal_reference', v_appeal.reference_code,
    'suspension_reference', v_suspension.reference_code
  ));

  return jsonb_build_object(
    'id', v_appeal.id, 'reference_code', v_appeal.reference_code,
    'status', v_appeal.status, 'existing', false
  );
end;
$$;
revoke all on function public.submit_suspension_appeal(uuid, text) from public, anon;
grant execute on function public.submit_suspension_appeal(uuid, text) to authenticated;

-- ---------------------------------------------------------------------------
-- Supervisor actions
-- ---------------------------------------------------------------------------
create or replace function public.supervisor_verify_report(
  p_report_id uuid,
  p_kind text default 'team',
  p_approve boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_owner uuid;
  v_team uuid;
  v_team_name text;
  v_verified integer := 0;
  v_warning_ref text;
  v_suspension public.account_suspensions%rowtype;
begin
  perform public.assert_supervisor();

  if p_kind = 'player' then
    select reported_user_id, null, null into v_owner, v_team, v_team_name
    from public.player_reports where id = p_report_id and status = 'pending';
    if v_owner is null then
      raise exception using errcode = 'P0002', message = 'REPORT_NOT_PENDING';
    end if;
    update public.player_reports
    set status = case when p_approve then 'verified' else 'rejected' end,
        verified_by = uid, verified_at = now()
    where id = p_report_id;
    if p_approve then
      perform pg_advisory_xact_lock(hashtextextended('player-report-verification:' || v_owner::text, 0));
      select count(*) into v_verified from public.player_reports
      where reported_user_id = v_owner and status = 'verified';
      v_warning_ref := 'player-report-threshold-3:' || v_owner::text;
    end if;  else
    select reported_user_id, reported_team_id, coalesce(team.name, 'the reported team')
      into v_owner, v_team, v_team_name
    from public.team_reports
    left join public.teams as team on team.id = public.team_reports.reported_team_id
    where public.team_reports.id = p_report_id and public.team_reports.status = 'pending';
    if v_owner is null and v_team is null then
      raise exception using errcode = 'P0002', message = 'REPORT_NOT_PENDING';
    end if;
    update public.team_reports
    set status = case when p_approve then 'verified' else 'rejected' end,
        verified_by = uid, verified_at = now()
    where id = p_report_id;
    if p_approve then
      perform pg_advisory_xact_lock(hashtextextended('team-report-verification:' || v_team::text, 0));
      select count(distinct reporter_team_id) into v_verified
      from public.team_reports
      where reported_team_id = v_team and status = 'verified';
      v_warning_ref := 'team-report-threshold-3:' || v_team::text;
    end if;
  end if;

  if p_approve and v_owner is not null then
    perform public.notify_moderation_user(
      v_owner,
      'Verified report recorded',
      'A report against ' || coalesce(v_team_name, 'your account') || ' was verified. Verified reports can lead to a warning at 3 and a 48-hour suspension at 5.'
    );
    insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
    values (uid, 'report_verified', v_owner, jsonb_build_object(
      'report_id', p_report_id, 'kind', p_kind, 'verified_count', v_verified
    ));

    if v_verified >= 3 then
      insert into public.moderation_warnings (user_id, reason, source, source_ref)
      values (
        v_owner,
        'Three verified ' || case when p_kind = 'player' then 'player' else 'team' end || ' reports',
        case when p_kind = 'player' then 'player_report' else 'report' end,
        v_warning_ref
      )
      on conflict (user_id, source, source_ref) do nothing;
      update public.account_moderation
      set warning_count = (select count(*) from public.moderation_warnings where user_id = v_owner),
          updated_at = now()
      where user_id = v_owner;
    end if;

    if v_verified >= 5 and not exists (
      select 1 from public.account_suspensions
      where user_id = v_owner and status = 'active' and expires_at > now()
    ) then
      insert into public.account_suspensions (
        user_id, reason, policy_slug, starts_at, expires_at, duration_minutes, source, created_by
      ) values (
        v_owner,
        'Five verified ' || case when p_kind = 'player' then 'player' else 'team' end || ' reports',
        'team-reporting',
        now(), now() + interval '48 hours', 2880, 'report', uid
      )
      returning * into v_suspension;

      update public.account_moderation
      set status = 'Temporarily Suspended',
          warning_count = (select count(*) from public.moderation_warnings where user_id = v_owner),
          updated_at = now()
      where user_id = v_owner;

      perform public.notify_moderation_user(
        v_owner,
        'Account temporarily suspended',
        'Your account has been temporarily suspended for 48 hours because five verified reports were recorded. Reference: ' || v_suspension.reference_code
      );
      perform public.notify_supervisors(
        'Automatic 48-hour suspension issued',
        'Five verified reports were reached for ' || coalesce(v_team_name, 'a user') || '. Reference: ' || v_suspension.reference_code
      );
      insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
      values (uid, 'automatic_report_suspension', v_owner, jsonb_build_object(
        'reference', v_suspension.reference_code, 'verified_count', v_verified, 'minutes', 2880
      ));
    end if;
  else
    insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
    values (uid, 'report_rejected', v_owner, jsonb_build_object('report_id', p_report_id, 'kind', p_kind));
  end if;

  return jsonb_build_object(
    'report_id', p_report_id,
    'approved', p_approve,
    'verified_count', v_verified,
    'suspension', case when v_suspension.id is null then null else to_jsonb(v_suspension) end
  );
end;
$$;
revoke all on function public.supervisor_verify_report(uuid, text, boolean) from public, anon;
grant execute on function public.supervisor_verify_report(uuid, text, boolean) to authenticated;

create or replace function public.supervisor_set_suspension(
  p_user_id uuid,
  p_minutes integer,
  p_reason text,
  p_policy_slug text default 'account-suspension'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_suspension public.account_suspensions%rowtype;
begin
  perform public.assert_supervisor();
  if p_user_id is null or coalesce(p_minutes, 0) <= 0 then
    raise exception using errcode = '22023', message = 'INVALID_SUSPENSION_REQUEST';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception using errcode = '22023', message = 'SUSPENSION_REASON_REQUIRED';
  end if;

  update public.account_suspensions
  set status = 'revoked', revoked_at = now(), revoked_by = uid
  where user_id = p_user_id and status = 'active';

  insert into public.account_suspensions (
    user_id, reason, policy_slug, starts_at, expires_at, duration_minutes, source, created_by
  ) values (
    p_user_id, left(trim(p_reason), 500), coalesce(nullif(p_policy_slug, ''), 'account-suspension'),
    now(), now() + make_interval(mins => p_minutes), p_minutes, 'manual', uid
  )
  returning * into v_suspension;

  insert into public.account_moderation (user_id, status)
  values (p_user_id, 'Temporarily Suspended')
  on conflict (user_id) do update
    set status = 'Temporarily Suspended', updated_at = now();

  perform public.notify_moderation_user(
    p_user_id,
    'Account temporarily suspended',
    'Your account has been temporarily suspended for ' ||
      case when p_minutes = 30 then '30 minutes'
           when p_minutes = 2880 then '48 hours'
           when p_minutes = 4320 then '72 hours'
           else (p_minutes || ' minutes') end ||
      ' due to violations of our platform rules. Reference: ' || v_suspension.reference_code
  );
  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (uid, 'manual_suspension', p_user_id, jsonb_build_object(
    'reference', v_suspension.reference_code, 'minutes', p_minutes, 'reason', p_reason
  ));

  return to_jsonb(v_suspension);
end;
$$;
revoke all on function public.supervisor_set_suspension(uuid, integer, text, text) from public, anon;
grant execute on function public.supervisor_set_suspension(uuid, integer, text, text) to authenticated;

create or replace function public.supervisor_reinstate(p_user_id uuid, p_note text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
begin
  perform public.assert_supervisor();
  update public.account_suspensions
  set status = 'revoked', revoked_at = now(), revoked_by = uid,
      supervisor_note = coalesce(nullif(trim(p_note), ''), supervisor_note)
  where user_id = p_user_id and status = 'active';

  update public.account_moderation
  set status = 'Active', supervisor_note = nullif(trim(p_note), ''), updated_at = now()
  where user_id = p_user_id;

  perform public.notify_moderation_user(
    p_user_id, 'Account reinstated',
    'Your account access has been restored by a BATZILO Supervisor.' ||
      case when coalesce(trim(p_note), '') = '' then '' else ' Note: ' || p_note end
  );
  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (uid, 'account_reinstated', p_user_id, jsonb_build_object('note', p_note));
  return jsonb_build_object('user_id', p_user_id, 'status', 'Active');
end;
$$;
revoke all on function public.supervisor_reinstate(uuid, text) from public, anon;
grant execute on function public.supervisor_reinstate(uuid, text) to authenticated;

create or replace function public.supervisor_decide_appeal(
  p_appeal_id uuid,
  p_approve boolean,
  p_note text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_appeal public.suspension_appeals%rowtype;
begin
  perform public.assert_supervisor();
  select * into v_appeal
  from public.suspension_appeals
  where id = p_appeal_id;
  if not found then
    raise exception using errcode = 'P0002', message = 'APPEAL_NOT_FOUND';
  end if;
  if v_appeal.status in ('Approved', 'Rejected') then
    raise exception using errcode = '22023', message = 'APPEAL_ALREADY_DECIDED';
  end if;

  update public.suspension_appeals
  set status = case when p_approve then 'Approved' else 'Rejected' end,
      reviewed_by = uid, reviewed_at = now(), decision_note = left(coalesce(p_note, ''), 2000)
  where id = p_appeal_id;

  if p_approve then
    update public.account_suspensions
    set status = 'revoked', revoked_at = now(), revoked_by = uid,
        supervisor_note = left(coalesce(p_note, ''), 2000)
    where id = v_appeal.suspension_id and status = 'active';

    update public.account_moderation
    set status = 'Active', updated_at = now()
    where user_id = v_appeal.user_id;

    perform public.notify_moderation_user(
      v_appeal.user_id, 'Appeal approved',
      'Your appeal ' || v_appeal.reference_code || ' was approved. Your account access has been restored.'
    );
  else
    perform public.notify_moderation_user(
      v_appeal.user_id, 'Appeal rejected',
      'Your appeal ' || v_appeal.reference_code || ' was reviewed and rejected. The original suspension remains in place until its expiry.' ||
        case when coalesce(trim(p_note), '') = '' then '' else ' Supervisor note: ' || p_note end
    );
  end if;

  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (uid, case when p_approve then 'appeal_approved' else 'appeal_rejected' end,
    v_appeal.user_id, jsonb_build_object('appeal_id', p_appeal_id, 'reference', v_appeal.reference_code, 'note', p_note));

  return jsonb_build_object(
    'appeal_id', p_appeal_id,
    'reference_code', v_appeal.reference_code,
    'status', case when p_approve then 'Approved' else 'Rejected' end
  );
end;
$$;
revoke all on function public.supervisor_decide_appeal(uuid, boolean, text) from public, anon;
grant execute on function public.supervisor_decide_appeal(uuid, boolean, text) to authenticated;

create or replace function public.supervisor_set_cooldown(
  p_key text,
  p_duration_seconds bigint,
  p_limit_count integer default null,
  p_enabled boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_row public.cooldown_settings%rowtype;
begin
  perform public.assert_supervisor();
  update public.cooldown_settings
  set duration_seconds = greatest(0, coalesce(p_duration_seconds, duration_seconds)),
      limit_count = p_limit_count,
      enabled = coalesce(p_enabled, true),
      updated_by = uid,
      updated_at = now()
  where key = p_key
  returning * into v_row;
  if v_row.key is null then
    raise exception using errcode = 'P0002', message = 'COOLDOWN_NOT_FOUND';
  end if;
  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (uid, 'cooldown_updated', null, jsonb_build_object(
    'key', p_key, 'duration_seconds', p_duration_seconds, 'limit_count', p_limit_count, 'enabled', p_enabled
  ));
  return to_jsonb(v_row);
end;
$$;
revoke all on function public.supervisor_set_cooldown(text, bigint, integer, boolean) from public, anon;
grant execute on function public.supervisor_set_cooldown(text, bigint, integer, boolean) to authenticated;

create or replace function public.supervisor_add_warning(p_user_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_warning public.moderation_warnings%rowtype;
begin
  perform public.assert_supervisor();
  insert into public.moderation_warnings (user_id, reason, source, source_ref)
  values (p_user_id, left(coalesce(p_reason, 'Supervisor warning'), 300), 'supervisor', uid::text || ':' || extract(epoch from now())::text)
  returning * into v_warning;
  update public.account_moderation
  set warning_count = (select count(*) from public.moderation_warnings where user_id = p_user_id),
      updated_at = now()
  where user_id = p_user_id;
  perform public.notify_moderation_user(p_user_id, 'Official warning', 'A Supervisor issued an official warning: ' || p_reason);
  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (uid, 'warning_issued', p_user_id, jsonb_build_object('reason', p_reason));
  return to_jsonb(v_warning);
end;
$$;
revoke all on function public.supervisor_add_warning(uuid, text) from public, anon;
grant execute on function public.supervisor_add_warning(uuid, text) to authenticated;

notify pgrst, 'reload schema';
commit;
