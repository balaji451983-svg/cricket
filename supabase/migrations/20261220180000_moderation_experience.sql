-- Moderation experience upgrade: appeal evidence workflow, enriched account
-- status (violations/report data), permanent suspension enforcement/RPC and
-- privacy-preserving signed-out lockout lookup.
-- Reuses existing trust & safety tables; no duplicate tables are created.
-- Rollback notes:
--   * columns added to suspension_appeals / account_moderation are additive
--     and nullable/defaulted (safe to drop).
--   * storage bucket 'appeal-evidence' is private; drop policies + bucket to
--     roll back the upload feature.
--   * function signature change: submit_suspension_appeal(uuid, text) is
--     replaced by submit_suspension_appeal(uuid, text, text, text, jsonb, boolean)
--     with defaults, so 2-argument named calls keep working.
begin;

-- ---------------------------------------------------------------------------
-- 1. Appeal form fields.
-- ---------------------------------------------------------------------------
alter table public.suspension_appeals
  add column if not exists reason_category text,
  add column if not exists additional_context text,
  add column if not exists evidence jsonb not null default '[]'::jsonb,
  add column if not exists truth_confirmed boolean not null default false;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.suspension_appeals'::regclass
      and conname = 'suspension_appeals_evidence_array_check'
  ) then
    alter table public.suspension_appeals
      add constraint suspension_appeals_evidence_array_check
      check (jsonb_typeof(evidence) = 'array');
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. Permanent suspension columns on the existing account_moderation row.
-- ---------------------------------------------------------------------------
alter table public.account_moderation
  add column if not exists permanent_reference text,
  add column if not exists permanent_reason text,
  add column if not exists permanent_category text,
  add column if not exists permanent_since timestamptz,
  add column if not exists permanent_set_by uuid references auth.users(id) on delete set null;

-- ---------------------------------------------------------------------------
-- 3. Private evidence bucket (10 MB; PNG/JPG/PDF). Files live under
--    <auth.uid()>/... and are only readable by the uploader or a supervisor.
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'appeal-evidence', 'appeal-evidence', false, 10485760,
  array['image/png', 'image/jpeg', 'application/pdf']
)
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "appeal_evidence_owner_insert" on storage.objects;
create policy "appeal_evidence_owner_insert"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'appeal-evidence'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "appeal_evidence_owner_select" on storage.objects;
create policy "appeal_evidence_owner_select"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'appeal-evidence'
    and (owner = auth.uid() or (storage.foldername(name))[1] = auth.uid()::text)
  );

drop policy if exists "appeal_evidence_owner_delete" on storage.objects;
create policy "appeal_evidence_owner_delete"
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'appeal-evidence'
    and (owner = auth.uid() or (storage.foldername(name))[1] = auth.uid()::text)
  );

drop policy if exists "appeal_evidence_supervisor_select" on storage.objects;
create policy "appeal_evidence_supervisor_select"
  on storage.objects for select to authenticated
  using (bucket_id = 'appeal-evidence' and public.is_supervisor());

-- ---------------------------------------------------------------------------
-- 4. Context-aware content flags: cover match-fixing taunts, "useless cheats",
--    "trash your team" and "don't show your face at the ground" style abuse.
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
  has_harassment := text_value ~ '(no[[:space:]]+one[[:space:]]+wants[[:space:]]+you|you[[:space:]]+are[[:space:]]+(worthless|useless|trash|a[[:space:]]+loser)|shut[[:space:]]+up[[:space:]]+(idiot|moron|loser|fool|cheat)|nobody[[:space:]]+likes[[:space:]]+you|loosu[[:space:]]+payale|loosu[[:space:]]+paiyan|nee[[:space:]]+oru[[:space:]]+loosu|unaku[[:space:]]+brain[[:space:]]+illai|brain[[:space:]]+illa[[:space:]]+nee|useless[[:space:]]+(cheats?|players?|team|losers?|bat(sman)?|bowlers?)|(you|u|ye)[[:space:]]+(guys|all|both)[[:space:]]+are[[:space:]]+(useless|cheats?|trash|frauds?|losers?|pathetic)|match[[:space:]]*fixing[[:space:]]+(idiots?|cheats?|frauds?|scum)|(you|u|they|these)[[:space:]]+(are|r)[[:space:]]+match[[:space:]]*fixing|fixing[[:space:]]+matches|cheating[[:space:]]+frauds?|trash[[:space:]]+(your|ur|their|his|her|our)[[:space:]]+team|don''?t[[:space:]]+show[[:space:]]+your[[:space:]]+face|regret[[:space:]]+playing|(you|u)[[:space:]]+will[[:space:]]+regret|wipe[[:space:]]+the[[:space:]]+floor[[:space:]]+with[[:space:]]+(you|u|your[[:space:]]+team)|(we|i)[[:space:]]+will[[:space:]]+trash[[:space:]]+(you|your[[:space:]]+team))';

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
-- 5. assert_account_active: permanent suspension blocks every protected
--    action before any temporary-suspension check.
-- ---------------------------------------------------------------------------
create or replace function public.assert_account_active(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  suspension public.account_suspensions%rowtype;
  moderation public.account_moderation%rowtype;
begin
  if p_user_id is null then return; end if;
  perform public.expire_moderation_records();

  select * into moderation from public.account_moderation where user_id = p_user_id;
  if found and moderation.status = 'Permanently Suspended' then
    raise exception using errcode = '42501',
      message = 'ACCOUNT_PERMANENTLY_SUSPENDED:' || coalesce(moderation.permanent_reference, 'BZ-PERM');
  end if;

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

-- ---------------------------------------------------------------------------
-- 6. moderate_chat_content: reject permanently suspended accounts and keep
--    the existing ladder behaviour intact.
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
  v_moderation public.account_moderation%rowtype;
begin
  if uid is null then
    return jsonb_build_object('allowed', false, 'message', 'Sign in before sending messages.', 'code', 'SIGN_IN_REQUIRED');
  end if;
  perform public.expire_moderation_records();

  select * into v_moderation from public.account_moderation where user_id = uid;
  if found and v_moderation.status = 'Permanently Suspended' then
    return jsonb_build_object(
      'allowed', false,
      'message', 'Your account has been permanently suspended for serious or repeated violations of the Community Guidelines.',
      'code', 'ACCOUNT_PERMANENTLY_SUSPENDED',
      'permanent', jsonb_build_object(
        'reference_code', coalesce(v_moderation.permanent_reference, 'BZ-PERM'),
        'reason', v_moderation.permanent_reason,
        'category', v_moderation.permanent_category,
        'since', v_moderation.permanent_since
      )
    );
  end if;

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
-- 7. Appeal email queue payload: include the new structured appeal fields.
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
    'cricket_user_id', coalesce(v_profile.cricket_user_id, ''),
    'registered_email', coalesce(v_profile.email, ''),
    'suspension_id', v_suspension.id,
    'suspension_reference', v_suspension.reference_code,
    'suspension_reason', v_suspension.reason,
    'violation_category', v_suspension.policy_slug,
    'suspension_duration_minutes', v_suspension.duration_minutes,
    'suspension_starts_at', v_suspension.starts_at,
    'suspension_expires_at', v_suspension.expires_at,
    'appeal_reason_category', v_appeal.reason_category,
    'appeal_explanation', v_appeal.message,
    'appeal_additional_context', v_appeal.additional_context,
    'appeal_evidence', v_appeal.evidence,
    'appeal_truth_confirmed', v_appeal.truth_confirmed,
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
    on conflict (appeal_id, recipient_email) do update
      set payload = excluded.payload, subject = excluded.subject
      where public.moderation_email_logs.status in ('queued', 'failed');
    if found then v_count := v_count + 1; end if;
  end loop;

  if v_count = 0 and not exists (
    select 1 from public.moderation_email_logs
    where appeal_id = v_appeal.id and recipient_email = 'not-configured'
  ) then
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
-- 8. submit_suspension_appeal: structured reason, additional context, evidence
--    metadata validated against the caller's own uploads, and truth
--    confirmation. Old 2-argument named calls keep working through defaults.
-- ---------------------------------------------------------------------------
drop function if exists public.submit_suspension_appeal(uuid, text);
create function public.submit_suspension_appeal(
  p_suspension_id uuid,
  p_message text,
  p_reason_category text default null,
  p_additional_context text default null,
  p_evidence jsonb default '[]'::jsonb,
  p_truth_confirmed boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_suspension public.account_suspensions%rowtype;
  v_appeal public.suspension_appeals%rowtype;
  v_reasons text[] := array[
    'Misunderstood context / False accusation',
    'Incorrect AI detection',
    'Account was compromised',
    'Evidence of false report',
    'Other / Not sure'
  ];
  v_reason text;
  v_context text;
  v_evidence jsonb := '[]'::jsonb;
  v_item jsonb;
  v_clean jsonb := '[]'::jsonb;
  v_path text;
  v_name text;
  v_type text;
  v_size_text text;
  v_size bigint;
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
  if p_truth_confirmed is not true then
    raise exception using errcode = '22023', message = 'APPEAL_TRUTH_CONFIRMATION_REQUIRED';
  end if;

  v_reason := coalesce(nullif(trim(coalesce(p_reason_category, '')), ''), 'Other / Not sure');
  if not (v_reason = any(v_reasons)) then
    raise exception using errcode = '22023', message = 'INVALID_APPEAL_REASON';
  end if;
  v_context := nullif(left(trim(coalesce(p_additional_context, '')), 2000), '');

  if p_evidence is not null then
    if jsonb_typeof(p_evidence) <> 'array' then
      raise exception using errcode = '22023', message = 'INVALID_APPEAL_EVIDENCE';
    end if;
    v_evidence := p_evidence;
  end if;
  if jsonb_array_length(v_evidence) > 3 then
    raise exception using errcode = '22023', message = 'TOO_MANY_EVIDENCE_FILES';
  end if;

  for v_item in select value from jsonb_array_elements(v_evidence)
  loop
    if jsonb_typeof(v_item) <> 'object' then
      raise exception using errcode = '22023', message = 'INVALID_APPEAL_EVIDENCE';
    end if;
    v_path := coalesce(v_item->>'path', '');
    v_name := trim(coalesce(v_item->>'name', ''));
    v_type := coalesce(v_item->>'type', '');
    v_size_text := coalesce(v_item->>'size', '');
    if v_path not like uid::text || '/%' or position('..' in v_path) > 0 or length(v_path) > 300 then
      raise exception using errcode = '22023', message = 'INVALID_EVIDENCE_PATH';
    end if;
    if v_name = '' or length(v_name) > 200 then
      raise exception using errcode = '22023', message = 'INVALID_EVIDENCE_NAME';
    end if;
    if v_type not in ('image/png', 'image/jpeg', 'application/pdf') then
      raise exception using errcode = '22023', message = 'UNSUPPORTED_EVIDENCE_TYPE';
    end if;
    if v_size_text !~ '^[0-9]+$' then
      raise exception using errcode = '22023', message = 'INVALID_EVIDENCE_SIZE';
    end if;
    v_size := v_size_text::bigint;
    if v_size <= 0 or v_size > 10485760 then
      raise exception using errcode = '22023', message = 'EVIDENCE_TOO_LARGE';
    end if;
    if not exists (
      select 1 from storage.objects o
      where o.bucket_id = 'appeal-evidence'
        and o.name = v_path
        and o.owner = uid
    ) then
      raise exception using errcode = '22023', message = 'EVIDENCE_UPLOAD_NOT_FOUND';
    end if;
    v_clean := v_clean || jsonb_build_array(jsonb_build_object(
      'name', left(v_name, 200),
      'path', v_path,
      'size', v_size,
      'type', v_type
    ));
  end loop;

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

  insert into public.suspension_appeals (
    suspension_id, user_id, message, status,
    reason_category, additional_context, evidence, truth_confirmed
  ) values (
    v_suspension.id, uid, left(trim(p_message), 4000), 'Submitted',
    v_reason, v_context, v_clean, true
  )
  returning * into v_appeal;

  perform public.notify_supervisors(
    'Suspension appeal submitted',
    'Appeal ' || v_appeal.reference_code || ' is waiting for review. Suspension: ' || v_suspension.reference_code
  );
  perform public.queue_suspension_appeal_email(v_appeal.id);
  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (uid, 'suspension_appeal_submitted', uid, jsonb_build_object(
    'appeal_id', v_appeal.id, 'appeal_reference', v_appeal.reference_code,
    'suspension_reference', v_suspension.reference_code,
    'reason_category', v_appeal.reason_category,
    'evidence_count', jsonb_array_length(v_appeal.evidence)
  ));

  return jsonb_build_object(
    'id', v_appeal.id, 'reference_code', v_appeal.reference_code,
    'status', v_appeal.status, 'existing', false,
    'reason_category', v_appeal.reason_category,
    'evidence_count', jsonb_array_length(v_appeal.evidence)
  );
end;
$$;
revoke all on function public.submit_suspension_appeal(uuid, text, text, text, jsonb, boolean) from public, anon;
grant execute on function public.submit_suspension_appeal(uuid, text, text, text, jsonb, boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- 9. Supervisor: set / refresh a permanent suspension.
-- ---------------------------------------------------------------------------
create or replace function public.supervisor_set_permanent_suspension(
  p_user_id uuid,
  p_reason text,
  p_category text default 'Severe or Repeated Violations',
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_row public.account_moderation%rowtype;
  v_ref text;
  v_label text;
begin
  perform public.assert_supervisor();
  if p_user_id is null then
    raise exception using errcode = '22023', message = 'INVALID_USER';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception using errcode = '22023', message = 'PERMANENT_REASON_REQUIRED';
  end if;
  v_label := coalesce(nullif(trim(p_category), ''), 'Severe or Repeated Violations');
  v_ref := 'BZ-PERM-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));

  update public.account_suspensions
  set status = 'revoked', revoked_at = now(), revoked_by = uid,
      supervisor_note = coalesce(supervisor_note, 'Superseded by permanent suspension')
  where user_id = p_user_id and status = 'active';

  insert into public.account_moderation (
    user_id, status, permanent_reference, permanent_reason, permanent_category,
    permanent_since, permanent_set_by, supervisor_note, updated_at
  ) values (
    p_user_id, 'Permanently Suspended', v_ref, left(trim(p_reason), 1000), left(v_label, 160),
    now(), uid, left(coalesce(p_note, ''), 2000), now()
  )
  on conflict (user_id) do update
    set status = 'Permanently Suspended',
        permanent_reference = coalesce(nullif(public.account_moderation.permanent_reference, ''), excluded.permanent_reference),
        permanent_reason = excluded.permanent_reason,
        permanent_category = excluded.permanent_category,
        permanent_since = coalesce(public.account_moderation.permanent_since, excluded.permanent_since),
        permanent_set_by = uid,
        supervisor_note = excluded.supervisor_note,
        updated_at = now()
  returning * into v_row;

  perform public.notify_moderation_user(
    p_user_id,
    'Account permanently suspended',
    'Your account has been permanently suspended. Reference: ' || coalesce(v_row.permanent_reference, v_ref)
  );
  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (uid, 'permanent_suspension', p_user_id, jsonb_build_object(
    'reference', v_row.permanent_reference, 'reason', p_reason, 'category', v_label, 'note', p_note
  ));

  return jsonb_build_object(
    'user_id', p_user_id,
    'status', 'Permanently Suspended',
    'permanent_reference', v_row.permanent_reference,
    'permanent_reason', v_row.permanent_reason,
    'permanent_category', v_row.permanent_category,
    'permanent_since', v_row.permanent_since
  );
end;
$$;
revoke all on function public.supervisor_set_permanent_suspension(uuid, text, text, text) from public, anon;
grant execute on function public.supervisor_set_permanent_suspension(uuid, text, text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 10. Enriched get_my_account_status: violation history, permanent state,
--     extended appeal + profile identity for the new moderation screens.
-- ---------------------------------------------------------------------------
create or replace function public.get_my_account_status()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_row public.account_moderation%rowtype;
  v_status text;
  v_warnings integer := 0;
  v_violation_count integer := 0;
  v_last_violation_at timestamptz;
  v_mod_created_at timestamptz;
  v_suspension jsonb;
  v_permanent jsonb;
  v_appeal jsonb;
  v_violations jsonb := '[]'::jsonb;
  v_profile jsonb;
  v_cricket_user_id text;
  v_display_name text;
  v_terms text;
  v_chat text;
  v_supervisor boolean := false;
begin
  if uid is null then
    return jsonb_build_object('authenticated', false, 'server_now', now());
  end if;

  perform public.expire_moderation_records();
  insert into public.account_moderation (user_id) values (uid) on conflict (user_id) do nothing;

  select * into v_row from public.account_moderation where user_id = uid;
  v_status := v_row.status;
  v_warnings := coalesce(v_row.warning_count, 0);
  v_violation_count := coalesce(v_row.violation_count, 0);
  v_last_violation_at := v_row.last_violation_at;
  v_mod_created_at := v_row.created_at;

  if v_row.status = 'Permanently Suspended' then
    v_permanent := jsonb_build_object(
      'reference_code', coalesce(v_row.permanent_reference, 'BZ-PERM'),
      'reason', v_row.permanent_reason,
      'category', v_row.permanent_category,
      'since', v_row.permanent_since,
      'irrevocable', true
    );
  end if;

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
           reviewed_at, decision_note, reason_category, additional_context,
           evidence, truth_confirmed
    from public.suspension_appeals
    where user_id = uid
    order by submitted_at desc
    limit 1
  ) as item;

  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_violations
  from (
    select id, client_id, context, conversation_id, excerpt, categories, severity,
           action_taken, requires_review, warning_number, created_at, acknowledged_at
    from public.chat_violations
    where user_id = uid and action_taken <> 'review'
    order by created_at desc
    limit 12
  ) as item;

  select p.cricket_user_id, p.display_name into v_cricket_user_id, v_display_name
  from public.profiles p where p.id = uid;

  v_profile := jsonb_build_object(
    'cricket_user_id', coalesce(v_cricket_user_id, ''),
    'display_name', coalesce(v_display_name, '')
  );

  select policy_version into v_terms
  from public.policy_acceptances
  where user_id = uid and policy_slug = 'terms'
  order by accepted_at desc
  limit 1;

  select policy_version into v_chat
  from public.policy_acceptances
  where user_id = uid and policy_slug = 'chat-ai-usage'
  order by accepted_at desc
  limit 1;

  select public.is_supervisor() into v_supervisor;

  if v_permanent is not null then
    v_status := 'Permanently Suspended';
    v_suspension := null;
  elsif v_suspension is not null then
    v_status := 'Temporarily Suspended';
  end if;

  return jsonb_build_object(
    'authenticated', true,
    'server_now', now(),
    'status', coalesce(v_status, 'Active'),
    'warning_count', v_warnings,
    'violation_count', v_violation_count,
    'last_violation_at', v_last_violation_at,
    'moderation_created_at', v_mod_created_at,
    'suspension', v_suspension,
    'permanent', v_permanent,
    'appeal', v_appeal,
    'violations', v_violations,
    'profile', v_profile,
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

-- ---------------------------------------------------------------------------
-- 11. Privacy-preserving signed-out lockout lookup. Requires BOTH the Cricket
--     User ID and the registered email; returns a uniform "not found" response
--     otherwise. Exposes only the minimum own-account moderation summary.
-- ---------------------------------------------------------------------------
create or replace function public.lookup_suspension_status(p_cricket_user_id text, p_email text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_profile public.profiles%rowtype;
  v_row public.account_moderation%rowtype;
  v_status text := 'Active';
  v_suspension jsonb;
  v_permanent jsonb;
  v_appeal jsonb;
  v_violations jsonb := '[]'::jsonb;
begin
  perform public.expire_moderation_records();

  if coalesce(trim(p_cricket_user_id), '') = '' or coalesce(trim(p_email), '') = '' then
    return jsonb_build_object('found', false, 'server_now', now());
  end if;

  select p.* into v_profile
  from public.profiles p
  where lower(coalesce(p.cricket_user_id, '')) = lower(trim(p_cricket_user_id))
    and lower(coalesce(p.email, '')) = lower(trim(p_email))
  limit 1;
  if not found then
    return jsonb_build_object('found', false, 'server_now', now());
  end if;

  select * into v_row from public.account_moderation where user_id = v_profile.id;

  if v_row.status = 'Permanently Suspended' then
    v_permanent := jsonb_build_object(
      'reference_code', coalesce(v_row.permanent_reference, 'BZ-PERM'),
      'reason', v_row.permanent_reason,
      'category', v_row.permanent_category,
      'since', v_row.permanent_since,
      'irrevocable', true
    );
    v_status := 'Permanently Suspended';
  end if;

  select to_jsonb(item) into v_suspension
  from (
    select id, reference_code, reason, policy_slug, starts_at, expires_at,
           duration_minutes, status, source
    from public.account_suspensions
    where user_id = v_profile.id and status = 'active' and expires_at > now()
    order by starts_at desc
    limit 1
  ) as item;

  if v_permanent is not null then
    v_suspension := null;
  elsif v_suspension is not null then
    v_status := 'Temporarily Suspended';
  elsif v_row.status is not null then
    v_status := case when v_row.status = 'Temporarily Suspended' then 'Active' else v_row.status end;
  end if;

  select to_jsonb(item) into v_appeal
  from (
    select reference_code, status, submitted_at, reviewed_at, decision_note, reason_category
    from public.suspension_appeals
    where user_id = v_profile.id
    order by submitted_at desc
    limit 1
  ) as item;

  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_violations
  from (
    select id, context, conversation_id, excerpt, categories, severity, action_taken,
           warning_number, created_at, acknowledged_at
    from public.chat_violations
    where user_id = v_profile.id and action_taken <> 'review'
    order by created_at desc
    limit 12
  ) as item;

  return jsonb_build_object(
    'found', true,
    'server_now', now(),
    'status', v_status,
    'restricted', v_status in ('Temporarily Suspended', 'Permanently Suspended'),
    'warning_count', coalesce(v_row.warning_count, 0),
    'violation_count', coalesce(v_row.violation_count, 0),
    'suspension', v_suspension,
    'permanent', v_permanent,
    'appeal', v_appeal,
    'violations', v_violations,
    'profile', jsonb_build_object(
      'cricket_user_id', coalesce(v_profile.cricket_user_id, ''),
      'display_name', coalesce(v_profile.display_name, '')
    )
  );
end;
$$;
revoke all on function public.lookup_suspension_status(text, text) from public;
grant execute on function public.lookup_suspension_status(text, text) to anon, authenticated;

notify pgrst, 'reload schema';
commit;
