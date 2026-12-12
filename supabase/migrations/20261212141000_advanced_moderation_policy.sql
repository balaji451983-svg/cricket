-- Advanced context-aware moderation policy upgrade.
-- Reuses account_moderation, account_suspensions, suspension_appeals,
-- moderation_warnings, chat_violations and moderation_audit_logs.
-- New automatic ladder: warning 1 -> warning 2 -> 3m30s -> 1 day -> 3 days.
begin;

-- 3 minutes 30 seconds cannot be represented by integer minutes.
alter table public.account_suspensions
  alter column duration_minutes type numeric(10,2)
  using duration_minutes::numeric(10,2);

-- Warning acknowledgement is stored on the violation row itself.
alter table public.chat_violations
  add column if not exists acknowledged_at timestamptz;

-- Durable admin-email queue for suspension appeals. The Edge Function
-- appeal-email sends queued rows through server-side SMTP secrets and
-- updates this log; no email credentials are ever exposed to clients.
create table if not exists public.moderation_email_logs (
  id uuid primary key default gen_random_uuid(),
  appeal_id uuid references public.suspension_appeals(id) on delete cascade,
  suspension_id uuid references public.account_suspensions(id) on delete cascade,
  recipient_email text not null default '',
  subject text not null default 'Cricket FindTeam — New Account Suspension Appeal',
  payload jsonb not null default '{}'::jsonb,
  status text not null default 'queued'
    check (status in ('queued', 'sent', 'failed', 'skipped')),
  provider_message_id text,
  error_message text,
  attempt_count integer not null default 0 check (attempt_count >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (appeal_id, recipient_email)
);
create index if not exists moderation_email_logs_status_idx
  on public.moderation_email_logs (status, created_at desc);
create index if not exists moderation_email_logs_appeal_idx
  on public.moderation_email_logs (appeal_id, created_at desc);

alter table public.moderation_email_logs enable row level security;
revoke all on public.moderation_email_logs from anon, authenticated;
grant select on public.moderation_email_logs to authenticated;
drop policy if exists "moderation_email_logs_supervisor_read" on public.moderation_email_logs;
create policy "moderation_email_logs_supervisor_read"
  on public.moderation_email_logs for select to authenticated
  using (public.is_supervisor());

-- ---------------------------------------------------------------------------
-- Warning acknowledgement (I Understand). Scoped to the signed-in user and
-- idempotent by chat_violations.client_id.
-- ---------------------------------------------------------------------------
create or replace function public.acknowledge_moderation_warning(p_client_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_row public.chat_violations%rowtype;
begin
  if uid is null then
    raise exception using errcode = '42501', message = 'SIGN_IN_REQUIRED';
  end if;
  if p_client_id is null then
    return jsonb_build_object('acknowledged', false);
  end if;

  update public.chat_violations
  set acknowledged_at = coalesce(acknowledged_at, now())
  where user_id = uid and client_id = p_client_id
  returning * into v_row;

  return jsonb_build_object(
    'acknowledged', v_row.id is not null,
    'violation_id', v_row.id,
    'client_id', v_row.client_id,
    'action', v_row.action_taken,
    'acknowledged_at', v_row.acknowledged_at
  );
end;
$$;
revoke all on function public.acknowledge_moderation_warning(uuid) from public, anon;
grant execute on function public.acknowledge_moderation_warning(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- Queue admin appeal email(s). Recipients come from the existing
-- supervisor_emails allow-list; the function itself is server-only.
-- ---------------------------------------------------------------------------
create or replace function public.queue_suspension_appeal_email(p_appeal_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_appeal public.suspension_appeals%rowtype;
  v_suspension public.account_suspensions%rowtype;
  v_profile public.profiles%rowtype;
  v_moderation public.account_moderation%rowtype;
  v_payload jsonb;
  v_recipient text;
  v_count integer := 0;
  v_subject constant text := 'Cricket FindTeam — New Account Suspension Appeal';
begin
  select * into v_appeal from public.suspension_appeals where id = p_appeal_id;
  if not found then return 0; end if;
  select * into v_suspension from public.account_suspensions where id = v_appeal.suspension_id;
  select * into v_profile from public.profiles where id = v_appeal.user_id;
  select * into v_moderation from public.account_moderation where user_id = v_appeal.user_id;

  v_payload := jsonb_build_object(
    'appeal_id', v_appeal.id,
    'appeal_reference', v_appeal.reference_code,
    'user_id', v_appeal.user_id,
    'username', coalesce(nullif(v_profile.display_name, ''), ''),
    'registered_email', coalesce(v_profile.email, ''),
    'suspension_id', v_suspension.id,
    'suspension_reference', v_suspension.reference_code,
    'suspension_reason', v_suspension.reason,
    'violation_category', v_suspension.policy_slug,
    'suspension_duration_minutes', v_suspension.duration_minutes,
    'suspension_starts_at', v_suspension.starts_at,
    'suspension_expires_at', v_suspension.expires_at,
    'appeal_explanation', v_appeal.message,
    'appeal_submitted_at', v_appeal.submitted_at,
    'warning_count', coalesce(v_moderation.warning_count, 0),
    'violation_count', coalesce(v_moderation.violation_count, 0)
  );

  for v_recipient in
    select email from public.supervisor_emails order by email
  loop
    insert into public.moderation_email_logs (
      appeal_id, suspension_id, recipient_email, subject, payload, status
    ) values (
      v_appeal.id, v_suspension.id, v_recipient, v_subject, v_payload, 'queued'
    )
    on conflict (appeal_id, recipient_email) do nothing;
    if found then v_count := v_count + 1; end if;
  end loop;

  if v_count = 0 then
    insert into public.moderation_email_logs (
      appeal_id, suspension_id, recipient_email, subject, payload, status, error_message
    ) values (
      v_appeal.id, v_suspension.id, 'not-configured', v_subject, v_payload,
      'skipped', 'No supervisor email is configured in supervisor_emails.'
    )
    on conflict (appeal_id, recipient_email) do nothing;
  end if;

  return v_count;
end;
$$;
revoke all on function public.queue_suspension_appeal_email(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Context-aware content flags.
-- Normalizes common leetspeak/repeated-letter misspellings, recognizes Tamil
-- script and Tanglish abuse, and suppresses flags for clearly educational,
-- quoted or friendly non-targeted usage. Direct threats are never suppressed.
-- ---------------------------------------------------------------------------
create or replace function public.chat_content_flags(p_text text)
returns text[]
language plpgsql
immutable
set search_path = ''
as $$
declare
  raw_text text := lower(coalesce(p_text, ''));
  text_value text := regexp_replace(
    translate(lower(coalesce(p_text, '')), '01345$@7', 'oieassat'),
    '(.)\1{2,}', '\1\1', 'g'
  );
  flags text[] := '{}';
  has_abusive boolean := false;
  has_threat boolean := false;
  has_direct_threat boolean := false;
  has_hate boolean := false;
  has_sexual boolean := false;
  has_spam boolean := false;
  has_harassment boolean := false;
  educational_context boolean := false;
  friendly_exclamation boolean := false;
begin
  has_direct_threat := text_value ~ '(kill[[:space:]]*(you|u|him|her|them|yourself)|murder[[:space:]]*(you|u|him|her|them)|stab[[:space:]]*(you|u|him|her|them)|shoot[[:space:]]*(you|u|him|her|them)|beat[[:space:]]+(you|u|him|her|them)[[:space:]]+up|kys|go[[:space:]]+die|i[[:space:]]+will[[:space:]]+find[[:space:]]+you|threaten[[:space:]]+to[[:space:]]+(kill|hurt|attack)|((unna|unai|nee|ne|you|u)[[:space:]]+(konnu|kolruven|kolren|adippen|veturen)))'
    or raw_text ~ '((உன்னை|உனை)[[:space:]]*(கொல்வேன்|அடிப்பேன்))';

  has_abusive := text_value ~ '(fuck|fucking|motherfuck|bitch|bastard|cunt|asshole|dickhead|shithead|whore|slut|thaayoli|tayoli|thayoli|othaa|otha|kootha|kotha|naaye|naayey|pottai|pottaiyan|loosu)'
    or raw_text ~ '(தாயோளி|ஓத்தா|கூதா|நாயே|பொட்டை|லூசு)';
  has_threat := has_direct_threat;
  has_hate := text_value ~ '(nigg|faggot|retard|chink|kike|tranny|paki[[:space:]]+scum)';
  has_sexual := text_value ~ '(send|show|want|need)[[:space:]]+(me[[:space:]]+)?(your[[:space:]]+)?(nude|nudes|porn|naked)|(sexting|sexual[[:space:]]+favou?rs|blowjob|handjob|sex[[:space:]]+chat)|(nude[[:space:]]+(photo|pic|pics)?[[:space:]]*anuppu)|(unnoda[[:space:]]+nude)';
  has_spam := text_value ~ '(bit\.ly|tinyurl\.com|t\.me/|wa\.me/|free[[:space:]]+money|earn[[:space:]]+money|loan[[:space:]]+offer|investment[[:space:]]+plan|click[[:space:]]+here[[:space:]]+to[[:space:]]+win|double[[:space:]]+your[[:space:]]+money)';
  has_harassment := text_value ~ '(no[[:space:]]+one[[:space:]]+wants[[:space:]]+you|you[[:space:]]+are[[:space:]]+(worthless|useless|trash|a[[:space:]]+loser)|shut[[:space:]]+up[[:space:]]+(idiot|moron)|nobody[[:space:]]+likes[[:space:]]+you|loosu[[:space:]]+payale|loosu[[:space:]]+paiyan|nee[[:space:]]+oru[[:space:]]+loosu|unaku[[:space:]]+brain[[:space:]]+illai|brain[[:space:]]+illa[[:space:]]+nee)';

  educational_context := text_value ~ '(what does|what is the meaning|meaning of|means what|enna artham|artham enna|definition|explain|for example|example:|quoted|quote:|i love you|love you|kill a process|process in programming|how do i kill a process)';
  friendly_exclamation := text_value ~ '^[[:space:]]*(fuck yeah|hell yeah|damn[[:space:]]+good|shit[,\s]+(good|great|nice))';

  if educational_context and not has_direct_threat then
    return '{}'::text[];
  end if;

  if has_abusive and not (friendly_exclamation and not has_threat and not has_hate and not has_sexual and not has_harassment) then
    flags := array_append(flags, 'abusive');
  end if;
  if has_threat then flags := array_append(flags, 'threat'); end if;
  if has_hate then flags := array_append(flags, 'hate'); end if;
  if has_sexual then flags := array_append(flags, 'sexual'); end if;
  if has_spam then flags := array_append(flags, 'spam'); end if;
  if has_harassment then flags := array_append(flags, 'harassment'); end if;
  return flags;
end;
$$;

-- ---------------------------------------------------------------------------
-- Progressive moderation with confidence, review-only handling and the new
-- suspension ladder. Enforcement is entirely server-side.
-- ---------------------------------------------------------------------------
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
  v_confidence numeric := 0;
  v_review_only boolean := false;
  v_context text := lower(left(coalesce(p_context, 'chat'), 30));
  v_client_id uuid := coalesce(p_client_id, gen_random_uuid());
  v_violation public.chat_violations%rowtype;
  v_existing public.chat_violations%rowtype;
  v_window_seconds bigint := 604800;
  v_count integer := 0;
  v_prior_auto integer := 0;
  v_action text := 'warning';
  v_message text;
  v_suspension public.account_suspensions%rowtype;
  v_minutes numeric;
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
    return jsonb_build_object('allowed', true, 'flags', '{}'::text[], 'confidence', 0, 'requires_review', false);
  end if;

  perform pg_advisory_xact_lock(hashtextextended('chat-violation:' || uid::text, 0));

  if v_flags && array['threat', 'hate', 'sexual']::text[] then
    v_severity := 'high';
    v_confidence := 0.92;
  elsif v_flags && array['harassment']::text[] then
    v_severity := 'medium';
    v_confidence := 0.85;
  elsif v_flags && array['abusive']::text[] then
    v_severity := 'medium';
    v_confidence := 0.78;
  else
    v_severity := 'low';
    v_confidence := 0.70;
  end if;

  -- Uncertain voice transcription and other low-confidence cases are logged
  -- for review but are not counted as confirmed violations.
  v_review_only := v_confidence < 0.65 or (v_context = 'voice' and v_severity = 'low');

  insert into public.chat_violations (
    user_id, client_id, context, conversation_id, excerpt, categories, severity, action_taken, requires_review
  ) values (
    uid, v_client_id, v_context, p_conversation_id,
    left(coalesce(p_text, ''), 500), v_flags, v_severity,
    case when v_review_only then 'review' else 'warning' end,
    v_review_only or v_severity = 'high'
  )
  on conflict (user_id, client_id) do nothing
  returning * into v_violation;

  if v_violation.id is null then
    select * into v_existing
    from public.chat_violations
    where user_id = uid and client_id = v_client_id
    limit 1;
    if v_existing.action_taken = 'review' then
      return jsonb_build_object(
        'allowed', true, 'code', 'MODERATION_REVIEW', 'flags', v_existing.categories,
        'severity', v_existing.severity, 'confidence', v_confidence,
        'requires_review', true, 'client_id', v_client_id, 'violation_id', v_existing.id
      );
    end if;
    return jsonb_build_object(
      'allowed', false,
      'message', 'This message was already reviewed and was not sent.',
      'code', 'MODERATION_DUPLICATE',
      'warning_number', v_existing.warning_number,
      'action', v_existing.action_taken,
      'client_id', v_client_id,
      'violation_id', v_existing.id
    );
  end if;

  if v_review_only then
    return jsonb_build_object(
      'allowed', true, 'code', 'MODERATION_REVIEW', 'flags', v_flags,
      'severity', v_severity, 'confidence', v_confidence,
      'requires_review', true, 'client_id', v_client_id, 'violation_id', v_violation.id
    );
  end if;

  select duration_seconds into v_window_seconds
  from public.cooldown_settings where key = 'chat_violation_window';
  v_window_seconds := coalesce(v_window_seconds, 604800);

  select count(*) into v_count
  from public.chat_violations
  where user_id = uid
    and action_taken <> 'review'
    and created_at > now() - make_interval(secs => v_window_seconds);

  select count(*) into v_prior_auto
  from public.account_suspensions
  where user_id = uid and source = 'automatic' and status in ('active', 'expired');

  update public.account_moderation
  set violation_count = v_count,
      last_violation_at = now(),
      status = case when status = 'Permanently Suspended' then status else 'Under Review' end,
      updated_at = now()
  where user_id = uid;

  if v_prior_auto >= 1 then
    v_minutes := case when v_prior_auto = 1 then 1440 else 4320 end;
  elsif v_count >= 3 then
    v_minutes := 3.5;
  end if;

  if v_minutes is not null then
    insert into public.account_suspensions (
      user_id, reason, policy_slug, starts_at, expires_at, duration_minutes, source
    ) values (
      uid,
      'Repeated community guideline violations (chat)',
      'community-guidelines',
      now(),
      now() + make_interval(secs => (v_minutes * 60)::double precision),
      v_minutes,
      'automatic'
    )
    returning * into v_suspension;

    update public.account_moderation
    set status = 'Temporarily Suspended', updated_at = now()
    where user_id = uid;

    v_action := case
      when v_minutes = 3.5 then 'suspension_3m30s'
      when v_minutes = 1440 then 'suspension_1d'
      else 'suspension_3d'
    end;
    v_message := case
      when v_minutes = 3.5 then 'Your account has been temporarily suspended for 3 minutes 30 seconds due to repeated community guideline violations.'
      when v_minutes = 1440 then 'Your account has been temporarily suspended for 1 day due to repeated community guideline violations. You may submit an appeal.'
      else 'Your account has been temporarily suspended for 3 days due to repeated community guideline violations. You may submit an appeal.'
    end;

    perform public.notify_moderation_user(uid, 'Account temporarily suspended', v_message || ' Reference: ' || v_suspension.reference_code);
    perform public.notify_supervisors(
      'Automatic suspension issued',
      'A suspension of ' || v_minutes::text || ' minutes was applied for repeated chat violations. Reference: ' || v_suspension.reference_code
    );
    insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
    values (null, 'automatic_chat_suspension', uid, jsonb_build_object(
      'reference', v_suspension.reference_code, 'minutes', v_minutes, 'violations', v_count,
      'prior_automatic_suspensions', v_prior_auto, 'flags', v_flags, 'confidence', v_confidence
    ));
  elsif v_count = 1 then
    v_action := 'warning_1';
    v_message := 'Please maintain respectful communication. Abusive or inappropriate messages are not allowed. Do not repeat this behavior. Repeated violations may result in temporary account suspension.';
  else
    v_action := 'warning_2';
    v_message := 'This is a repeated violation. Please stop abusive or inappropriate messages immediately. Further confirmed violations may result in temporary account suspension.';
  end if;

  update public.chat_violations
  set action_taken = v_action, warning_number = v_count
  where id = v_violation.id
  returning * into v_violation;

  return jsonb_build_object(
    'allowed', false,
    'code', 'CONTENT_BLOCKED',
    'flags', v_flags,
    'severity', v_severity,
    'confidence', v_confidence,
    'warning_number', v_count,
    'action', v_action,
    'message', v_message,
    'suspension', case when v_suspension.id is null then null else to_jsonb(v_suspension) end,
    'requires_review', v_severity = 'high',
    'client_id', v_client_id,
    'violation_id', v_violation.id
  );
end;
$$;
revoke all on function public.moderate_chat_content(text, uuid, text, uuid) from public, anon;
grant execute on function public.moderate_chat_content(text, uuid, text, uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- Appeals: available for 1-day and longer suspensions; queue admin email.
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
  if v_suspension.duration_minutes < 1440 then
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
  perform public.queue_suspension_appeal_email(v_appeal.id);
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
-- Supervisor manual suspension with fractional minutes (e.g. 3.5).
-- ---------------------------------------------------------------------------
drop function if exists public.supervisor_set_suspension(uuid, integer, text, text);
create function public.supervisor_set_suspension(
  p_user_id uuid,
  p_minutes numeric,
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
  v_duration_label text;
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
    now(), now() + make_interval(secs => (p_minutes * 60)::double precision), p_minutes, 'manual', uid
  )
  returning * into v_suspension;

  insert into public.account_moderation (user_id, status)
  values (p_user_id, 'Temporarily Suspended')
  on conflict (user_id) do update
    set status = 'Temporarily Suspended', updated_at = now();

  v_duration_label := case
    when p_minutes = 3.5 then '3 minutes 30 seconds'
    when p_minutes = 30 then '30 minutes'
    when p_minutes = 1440 then '1 day'
    when p_minutes = 2880 then '48 hours'
    when p_minutes = 4320 then '3 days'
    else p_minutes::text || ' minutes'
  end;

  perform public.notify_moderation_user(
    p_user_id,
    'Account temporarily suspended',
    'Your account has been temporarily suspended for ' || v_duration_label ||
      ' due to violations of our platform rules. Reference: ' || v_suspension.reference_code
  );
  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (uid, 'manual_suspension', p_user_id, jsonb_build_object(
    'reference', v_suspension.reference_code, 'minutes', p_minutes, 'reason', p_reason
  ));

  return to_jsonb(v_suspension);
end;
$$;
revoke all on function public.supervisor_set_suspension(uuid, numeric, text, text) from public, anon;
grant execute on function public.supervisor_set_suspension(uuid, numeric, text, text) to authenticated;

notify pgrst, 'reload schema';
commit;
