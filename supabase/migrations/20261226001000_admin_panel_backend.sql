-- ============================================================================
-- BATZILO — Admin Panel backend: RBAC admin users, support tickets, generic
-- form submissions (NO email field / no mailto dependency), unified penalty
-- ledger, granular restrictions, account status history, system/API settings
-- metadata, and the admin RPC surface used by the separate /admin frontend.
--
-- Additive only. Equivalent existing systems are reused, not duplicated:
--   profiles (users) · teams · account_moderation / account_suspensions /
--   suspension_appeals / moderation_warnings / chat_violations /
--   team_reports / player_reports / moderation_audit_logs / notifications ·
--   cooldown_settings (existing supervisor_set_* RPCs keep working).
-- Legacy allowlists keep working: anyone in supervisor_emails is treated as
-- super_admin by admin_role() even before an admin_users row exists.
-- Secrets are NEVER stored by this migration or its RPCs; API providers are
-- configured in Supabase Edge Function server secrets. system_settings only
-- holds non-secret metadata (enabled flag + operator-entered masked hint).
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. Generic updated_at trigger helper (internal).
-- ---------------------------------------------------------------------------
create or replace function public.set_row_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;
revoke all on function public.set_row_updated_at() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Admin users + RBAC helpers.
-- ---------------------------------------------------------------------------
create table if not exists public.admin_users (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null default 'moderator'
    check (role in ('super_admin', 'admin', 'moderator', 'support_manager', 'read_only')),
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
drop trigger if exists admin_users_set_updated_at on public.admin_users;
create trigger admin_users_set_updated_at
  before update on public.admin_users
  for each row execute function public.set_row_updated_at();

-- Backfill: every legacy supervisor becomes super_admin.
insert into public.admin_users (user_id, role)
select u.id, 'super_admin'
from auth.users as u
join public.supervisor_emails as s on lower(u.email) = s.email
on conflict (user_id) do nothing;

insert into public.admin_users (user_id, role)
select p.id, 'super_admin'
from public.profiles as p
join public.supervisor_emails as s on lower(p.email) = s.email
on conflict (user_id) do nothing;

create or replace function public.admin_role_rank(p_role text)
returns integer
language sql
immutable
as $$
  select case p_role
    when 'read_only' then 1
    when 'support_manager' then 2
    when 'moderator' then 3
    when 'admin' then 4
    when 'super_admin' then 5
    else 0
  end;
$$;
revoke all on function public.admin_role_rank(text) from public, anon, authenticated;

create or replace function public.admin_role(p_user_id uuid default null)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := coalesce(p_user_id, auth.uid());
  v_role text;
begin
  if v_uid is null then return null; end if;
  select role into v_role
  from public.admin_users
  where user_id = v_uid and is_active;
  if v_role is not null then return v_role; end if;
  -- Legacy fallback: the supervisor allowlist is email-based and applies to
  -- the signed-in caller only.
  if v_uid = auth.uid() and public.is_supervisor() then
    return 'super_admin';
  end if;
  return null;
end;
$$;
revoke all on function public.admin_role(uuid) from public, anon, authenticated;

create or replace function public.assert_admin(p_min_role text default 'read_only')
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.admin_role(auth.uid());
begin
  if v_role is null then
    raise exception using errcode = '42501', message = 'ADMIN_REQUIRED';
  end if;
  if public.admin_role_rank(v_role) < public.admin_role_rank(coalesce(p_min_role, 'read_only')) then
    raise exception using errcode = '42501', message = 'ADMIN_ROLE_REQUIRED:' || coalesce(p_min_role, 'read_only');
  end if;
  return v_role;
end;
$$;
revoke all on function public.assert_admin(text) from public, anon, authenticated;

create or replace function public.get_my_admin_profile()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text;
begin
  if v_uid is null then
    return jsonb_build_object('authenticated', false, 'is_admin', false);
  end if;
  v_role := public.admin_role(v_uid);
  return jsonb_build_object(
    'authenticated', true,
    'is_admin', v_role is not null,
    'role', v_role,
    'legacy_supervisor', public.is_supervisor(),
    'email', auth.jwt() ->> 'email'
  );
end;
$$;
revoke all on function public.get_my_admin_profile() from public, anon;
grant execute on function public.get_my_admin_profile() to authenticated;

-- ---------------------------------------------------------------------------
-- 3. Admin activity log (mirrored into moderation_audit_logs by the helper).
-- ---------------------------------------------------------------------------
create table if not exists public.admin_activity_logs (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid references auth.users(id) on delete set null,
  target_user_id uuid references auth.users(id) on delete set null,
  action text not null,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists admin_activity_created_idx
  on public.admin_activity_logs (created_at desc);
create index if not exists admin_activity_actor_idx
  on public.admin_activity_logs (actor_id, created_at desc);
create index if not exists admin_activity_target_idx
  on public.admin_activity_logs (target_user_id, created_at desc);

create or replace function public.log_admin_activity(
  p_action text,
  p_target_user_id uuid default null,
  p_detail jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_detail jsonb := coalesce(p_detail, '{}'::jsonb);
begin
  if coalesce(trim(p_action), '') = '' then return; end if;
  insert into public.admin_activity_logs (actor_id, target_user_id, action, detail)
  values (v_uid, p_target_user_id, left(p_action, 120), v_detail);
  insert into public.moderation_audit_logs (actor_id, action, target_user_id, detail)
  values (v_uid, left(p_action, 120), p_target_user_id, v_detail);
end;
$$;
revoke all on function public.log_admin_activity(text, uuid, jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Account deactivation columns + expanded status + status history.
-- ---------------------------------------------------------------------------
alter table public.account_moderation
  add column if not exists deactivated_at timestamptz,
  add column if not exists deactivated_by uuid references auth.users(id) on delete set null,
  add column if not exists deactivation_reason text;

alter table public.account_moderation
  drop constraint if exists account_moderation_status_check;
alter table public.account_moderation
  add constraint account_moderation_status_check
  check (status in ('Active', 'Under Review', 'Temporarily Suspended', 'Permanently Suspended', 'Deactivated'));

create table if not exists public.account_status_history (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  actor_id uuid references auth.users(id) on delete set null,
  from_status text,
  to_status text not null,
  action text not null default 'status_change',
  reason text,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists account_status_history_user_idx
  on public.account_status_history (user_id, created_at desc);
create index if not exists account_status_history_created_idx
  on public.account_status_history (created_at desc);

create or replace function public.log_account_status_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.status is distinct from new.status then
    insert into public.account_status_history (user_id, actor_id, from_status, to_status, action, reason, detail)
    values (
      new.user_id,
      auth.uid(),
      old.status,
      new.status,
      case when new.status = 'Deactivated' then 'deactivate'
           when old.status = 'Deactivated' then 'reactivate'
           else 'status_change' end,
      left(coalesce(new.deactivation_reason, new.supervisor_note, ''), 1000),
      jsonb_build_object(
        'permanent_reference', new.permanent_reference,
        'deactivated_at', new.deactivated_at
      )
    );
  end if;
  return new;
end;
$$;
revoke all on function public.log_account_status_change() from public, anon, authenticated;
drop trigger if exists account_moderation_status_history on public.account_moderation;
create trigger account_moderation_status_history
  after update of status on public.account_moderation
  for each row execute function public.log_account_status_change();

-- ---------------------------------------------------------------------------
-- 5. Unified penalty ledger + granular account restrictions.
-- ---------------------------------------------------------------------------
create table if not exists public.penalty_records (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  actor_id uuid references auth.users(id) on delete set null,
  penalty_type text not null
    check (penalty_type in ('warning', 'suspension', 'permanent_suspension', 'deactivation', 'reactivation', 'appeal_decision', 'restriction')),
  status text not null default 'active'
    check (status in ('active', 'expired', 'revoked', 'completed')),
  reason text not null,
  notes text,
  suspension_id uuid references public.account_suspensions(id) on delete set null,
  appeal_id uuid references public.suspension_appeals(id) on delete set null,
  starts_at timestamptz not null default now(),
  expires_at timestamptz,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (expires_at is null or expires_at > starts_at)
);
create index if not exists penalty_records_user_idx
  on public.penalty_records (user_id, created_at desc);
create index if not exists penalty_records_type_idx
  on public.penalty_records (penalty_type, created_at desc);
drop trigger if exists penalty_records_set_updated_at on public.penalty_records;
create trigger penalty_records_set_updated_at
  before update on public.penalty_records
  for each row execute function public.set_row_updated_at();

create table if not exists public.account_restrictions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  actor_id uuid references auth.users(id) on delete set null,
  restriction_type text not null
    check (restriction_type in ('login', 'chat', 'ai', 'match_requests', 'team_creation', 'scoring', 'profile_edit')),
  is_active boolean not null default true,
  reason text not null,
  starts_at timestamptz not null default now(),
  expires_at timestamptz,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (expires_at is null or expires_at > starts_at)
);
create index if not exists account_restrictions_user_idx
  on public.account_restrictions (user_id, is_active, created_at desc);
drop trigger if exists account_restrictions_set_updated_at on public.account_restrictions;
create trigger account_restrictions_set_updated_at
  before update on public.account_restrictions
  for each row execute function public.set_row_updated_at();

-- ---------------------------------------------------------------------------
-- 6. Support tickets + messages (database-backed; no email involved).
-- ---------------------------------------------------------------------------
create table if not exists public.support_tickets (
  id uuid primary key default gen_random_uuid(),
  reference_code text not null unique
    default ('SUP-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))),
  user_id uuid references auth.users(id) on delete set null,
  subject text not null check (length(subject) between 3 and 160),
  category text not null default 'general',
  status text not null default 'open'
    check (status in ('open', 'in_review', 'resolved', 'closed')),
  priority text not null default 'normal'
    check (priority in ('low', 'normal', 'high', 'urgent')),
  assigned_to uuid references auth.users(id) on delete set null,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists support_tickets_status_idx
  on public.support_tickets (status, updated_at desc);
create index if not exists support_tickets_user_idx
  on public.support_tickets (user_id, created_at desc);
drop trigger if exists support_tickets_set_updated_at on public.support_tickets;
create trigger support_tickets_set_updated_at
  before update on public.support_tickets
  for each row execute function public.set_row_updated_at();

create table if not exists public.support_messages (
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.support_tickets(id) on delete cascade,
  author_id uuid references auth.users(id) on delete set null,
  author_role text not null default 'user'
    check (author_role in ('user', 'admin', 'system')),
  body text not null check (length(body) between 1 and 4000),
  is_internal boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists support_messages_ticket_idx
  on public.support_messages (ticket_id, created_at asc);

-- ---------------------------------------------------------------------------
-- 7. Generic form submissions (support / contact / appeal-question / etc.).
--    There is deliberately NO email column: identity comes from the signed-in
--    session (or stays anonymous), and email-shaped payload keys are stripped.
-- ---------------------------------------------------------------------------
create table if not exists public.form_submissions (
  id uuid primary key default gen_random_uuid(),
  reference_code text not null unique
    default ('FRM-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))),
  client_submission_id uuid,
  user_id uuid references auth.users(id) on delete set null,
  form_type text not null default 'general'
    check (form_type in ('support', 'appeal_question', 'contact', 'account_recovery', 'bug_report', 'general')),
  subject text not null check (length(subject) between 3 and 160),
  message text not null check (length(message) between 10 and 4000),
  payload jsonb not null default '{}'::jsonb check (jsonb_typeof(payload) = 'object'),
  status text not null default 'submitted'
    check (status in ('submitted', 'reviewed', 'resolved')),
  internal_notes text,
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  support_ticket_id uuid references public.support_tickets(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists form_submissions_client_uidx
  on public.form_submissions (client_submission_id)
  where client_submission_id is not null;
create index if not exists form_submissions_status_idx
  on public.form_submissions (status, created_at desc);
create index if not exists form_submissions_user_idx
  on public.form_submissions (user_id, created_at desc);
drop trigger if exists form_submissions_set_updated_at on public.form_submissions;
create trigger form_submissions_set_updated_at
  before update on public.form_submissions
  for each row execute function public.set_row_updated_at();

create or replace function public.sanitize_form_payload(p_payload jsonb)
returns jsonb
language plpgsql
immutable
as $$
declare
  v_result jsonb := coalesce(p_payload, '{}'::jsonb);
  v_key text;
begin
  if jsonb_typeof(v_result) <> 'object' then
    raise exception using errcode = '22023', message = 'INVALID_FORM_PAYLOAD';
  end if;
  for v_key in select j.key_value from jsonb_object_keys(v_result) as j(key_value) loop
    if v_key ilike '%email%' then
      v_result := v_result - v_key;
    end if;
  end loop;
  if octet_length(v_result::text) > 20000 then
    raise exception using errcode = '22023', message = 'FORM_PAYLOAD_TOO_LARGE';
  end if;
  return v_result;
end;
$$;
revoke all on function public.sanitize_form_payload(jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 8. System settings (non-secret metadata only; secrets live in server env).
-- ---------------------------------------------------------------------------
create table if not exists public.system_settings (
  key text primary key,
  label text not null,
  description text not null default '',
  value jsonb not null default 'null'::jsonb,
  is_secret boolean not null default false,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
drop trigger if exists system_settings_set_updated_at on public.system_settings;
create trigger system_settings_set_updated_at
  before update on public.system_settings
  for each row execute function public.set_row_updated_at();

insert into public.system_settings (key, label, description, value, is_secret) values
  ('gemini_api', 'Gemini API (AI Assistant)', 'Configured in Supabase Edge Function server secrets. The key itself is never stored in this table or the browser.', '{"managed_via":"server_env"}'::jsonb, true),
  ('smtp', 'SMTP Email Delivery', 'Configured in Supabase Edge Function server secrets (SMTP_HOST/USER/PASS). Form submissions do not depend on email delivery.', '{"managed_via":"server_env"}'::jsonb, true),
  ('supabase', 'Supabase Backend', 'Configured via the Supabase dashboard and Edge Function server secrets.', '{"managed_via":"server_env"}'::jsonb, true)
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------
-- 9. RLS for the new tables. Admin/sensitive tables are RPC-only (no direct
--    client grants); owner-scoped reads stay available for history-style data.
-- ---------------------------------------------------------------------------
alter table public.admin_users enable row level security;
alter table public.admin_activity_logs enable row level security;
alter table public.account_status_history enable row level security;
alter table public.penalty_records enable row level security;
alter table public.account_restrictions enable row level security;
alter table public.support_tickets enable row level security;
alter table public.support_messages enable row level security;
alter table public.form_submissions enable row level security;
alter table public.system_settings enable row level security;

revoke all on public.admin_users from anon, authenticated;
revoke all on public.admin_activity_logs from anon, authenticated;
revoke all on public.form_submissions from anon, authenticated;
revoke all on public.system_settings from anon, authenticated;

grant select on public.account_status_history, public.penalty_records,
  public.account_restrictions, public.support_tickets, public.support_messages
  to authenticated;

drop policy if exists "account_status_history_read_own" on public.account_status_history;
create policy "account_status_history_read_own" on public.account_status_history
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists "penalty_records_read_own" on public.penalty_records;
create policy "penalty_records_read_own" on public.penalty_records
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists "account_restrictions_read_own" on public.account_restrictions;
create policy "account_restrictions_read_own" on public.account_restrictions
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists "support_tickets_read_own" on public.support_tickets;
create policy "support_tickets_read_own" on public.support_tickets
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists "support_messages_read_own" on public.support_messages;
create policy "support_messages_read_own" on public.support_messages
  for select to authenticated using (
    not is_internal
    and exists (
      select 1 from public.support_tickets as ticket
      where ticket.id = support_messages.ticket_id
        and ticket.user_id = (select auth.uid())
    )
  );

-- ---------------------------------------------------------------------------
-- 10. Deactivation enforcement: extend the latest assert_account_active.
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
  v_restriction text;
begin
  if p_user_id is null then return; end if;
  perform public.expire_moderation_records();

  select * into moderation from public.account_moderation where user_id = p_user_id;
  if found and moderation.status = 'Permanently Suspended' then
    raise exception using errcode = '42501',
      message = 'ACCOUNT_PERMANENTLY_SUSPENDED:' || coalesce(moderation.permanent_reference, 'BZ-PERM');
  end if;
  if found and (moderation.status = 'Deactivated' or moderation.deactivated_at is not null) then
    raise exception using errcode = '42501', message = 'ACCOUNT_DEACTIVATED';
  end if;

  select restriction_type into v_restriction
  from public.account_restrictions
  where user_id = p_user_id and is_active
    and (expires_at is null or expires_at > now())
  order by created_at desc
  limit 1;
  if found then
    raise exception using errcode = '42501', message = 'ACCOUNT_RESTRICTED:' || v_restriction;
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
revoke all on function public.assert_account_active(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 11. Form submission + support ticket APIs (used by the public website).
-- ---------------------------------------------------------------------------
create or replace function public.submit_form_submission(
  p_form_type text,
  p_subject text,
  p_message text,
  p_payload jsonb default '{}'::jsonb,
  p_client_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_type text := coalesce(nullif(trim(p_form_type), ''), 'general');
  v_subject text := left(coalesce(trim(p_subject), ''), 160);
  v_message text := coalesce(trim(p_message), '');
  v_payload jsonb;
  v_row public.form_submissions%rowtype;
  v_ticket public.support_tickets%rowtype;
begin
  if v_type not in ('support', 'appeal_question', 'contact', 'account_recovery', 'bug_report', 'general') then
    raise exception using errcode = '22023', message = 'INVALID_FORM_TYPE';
  end if;
  if length(v_subject) < 3 then
    raise exception using errcode = '22023', message = 'FORM_SUBJECT_REQUIRED';
  end if;
  if length(v_message) < 10 or length(v_message) > 4000 then
    raise exception using errcode = '22023', message = 'FORM_MESSAGE_INVALID';
  end if;
  v_payload := public.sanitize_form_payload(coalesce(p_payload, '{}'::jsonb));

  if p_client_id is not null then
    select * into v_row from public.form_submissions where client_submission_id = p_client_id;
    if found then
      return jsonb_build_object(
        'id', v_row.id, 'reference_code', v_row.reference_code,
        'submitted_at', v_row.created_at, 'duplicate', true,
        'support_ticket_id', v_row.support_ticket_id
      );
    end if;
  end if;

  insert into public.support_tickets (user_id, subject, category, detail)
  values (
    v_uid,
    v_subject,
    case v_type when 'support' then 'general' else v_type end,
    v_payload
  )
  returning * into v_ticket;

  insert into public.support_messages (ticket_id, author_id, author_role, body)
  values (v_ticket.id, v_uid, case when v_uid is null then 'system' else 'user' end, left(v_message, 4000));

  insert into public.form_submissions (
    client_submission_id, user_id, form_type, subject, message, payload, support_ticket_id
  ) values (
    p_client_id, v_uid, v_type, v_subject, left(v_message, 4000), v_payload, v_ticket.id
  )
  on conflict (client_submission_id) where client_submission_id is not null do nothing
  returning * into v_row;

  if not found then
    -- Lost a duplicate race: return the winning submission, drop our ticket.
    delete from public.support_tickets where id = v_ticket.id;
    select * into v_row from public.form_submissions where client_submission_id = p_client_id;
    return jsonb_build_object(
      'id', v_row.id, 'reference_code', v_row.reference_code,
      'submitted_at', v_row.created_at, 'duplicate', true,
      'support_ticket_id', v_row.support_ticket_id
    );
  end if;

  return jsonb_build_object(
    'id', v_row.id,
    'reference_code', v_row.reference_code,
    'submitted_at', v_row.created_at,
    'duplicate', false,
    'support_ticket_id', v_ticket.id,
    'support_reference', v_ticket.reference_code
  );
end;
$$;
revoke all on function public.submit_form_submission(text, text, text, jsonb, uuid) from public;
grant execute on function public.submit_form_submission(text, text, text, jsonb, uuid) to anon, authenticated;

create or replace function public.submit_support_ticket(
  p_subject text,
  p_category text default 'general',
  p_message text default '',
  p_client_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_result jsonb;
begin
  if v_uid is null then
    raise exception using errcode = '42501', message = 'SIGN_IN_REQUIRED';
  end if;
  v_result := public.submit_form_submission(
    'support',
    p_subject,
    p_message,
    jsonb_build_object('category', left(coalesce(nullif(trim(p_category), ''), 'general'), 40)),
    p_client_id
  );
  return v_result;
end;
$$;
revoke all on function public.submit_support_ticket(text, text, text, uuid) from public, anon;
grant execute on function public.submit_support_ticket(text, text, text, uuid) to authenticated;

create or replace function public.add_support_message(
  p_ticket_id uuid,
  p_body text,
  p_is_internal boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text;
  v_ticket public.support_tickets%rowtype;
  v_message public.support_messages%rowtype;
  v_body text := coalesce(trim(p_body), '');
begin
  if v_uid is null then
    raise exception using errcode = '42501', message = 'SIGN_IN_REQUIRED';
  end if;
  if length(v_body) < 1 or length(v_body) > 4000 then
    raise exception using errcode = '22023', message = 'SUPPORT_MESSAGE_INVALID';
  end if;
  select * into v_ticket from public.support_tickets where id = p_ticket_id for update;
  if not found then
    raise exception using errcode = '42501', message = 'TICKET_NOT_FOUND';
  end if;
  v_role := public.admin_role(v_uid);
  if public.admin_role_rank(v_role) >= public.admin_role_rank('support_manager') then
    insert into public.support_messages (ticket_id, author_id, author_role, body, is_internal)
    values (v_ticket.id, v_uid, 'admin', left(v_body, 4000), coalesce(p_is_internal, false))
    returning * into v_message;
    if coalesce(p_is_internal, false) then
      perform public.log_admin_activity('support_internal_note', v_ticket.user_id,
        jsonb_build_object('ticket_id', v_ticket.id, 'reference', v_ticket.reference_code));
    else
      perform public.log_admin_activity('support_admin_reply', v_ticket.user_id,
        jsonb_build_object('ticket_id', v_ticket.id, 'reference', v_ticket.reference_code));
    end if;
  elsif v_ticket.user_id = v_uid and not coalesce(p_is_internal, false) then
    insert into public.support_messages (ticket_id, author_id, author_role, body, is_internal)
    values (v_ticket.id, v_uid, 'user', left(v_body, 4000), false)
    returning * into v_message;
    if v_ticket.status in ('resolved', 'closed') then
      update public.support_tickets set status = 'open' where id = v_ticket.id;
    end if;
  else
    raise exception using errcode = '42501', message = 'TICKET_NOT_FOUND';
  end if;
  update public.support_tickets set updated_at = now() where id = v_ticket.id;
  return to_jsonb(v_message);
end;
$$;
revoke all on function public.add_support_message(uuid, text, boolean) from public, anon;
grant execute on function public.add_support_message(uuid, text, boolean) to authenticated;

create or replace function public.get_my_support_tickets()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_items jsonb;
begin
  if v_uid is null then
    return jsonb_build_object('items', '[]'::jsonb);
  end if;
  select coalesce(jsonb_agg(to_jsonb(item) order by item.updated_at desc), '[]'::jsonb)
  into v_items
  from (
    select
      t.id, t.reference_code, t.subject, t.category, t.status, t.priority,
      t.created_at, t.updated_at,
      (select count(*) from public.support_messages as m
        where m.ticket_id = t.id and not m.is_internal) as message_count,
      (select m.body from public.support_messages as m
        where m.ticket_id = t.id and not m.is_internal
        order by m.created_at desc limit 1) as last_message
    from public.support_tickets as t
    where t.user_id = v_uid
    order by t.updated_at desc
    limit 50
  ) as item;
  return jsonb_build_object('items', v_items);
end;
$$;
revoke all on function public.get_my_support_tickets() from public, anon;
grant execute on function public.get_my_support_tickets() to authenticated;

-- ---------------------------------------------------------------------------
-- 12. Admin read APIs (dashboard, users, teams, reports, appeals, etc.).
-- ---------------------------------------------------------------------------
create or replace function public.admin_dashboard_stats(
  p_from timestamptz default null,
  p_to timestamptz default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_from timestamptz := coalesce(p_from, now() - interval '30 days');
  v_to timestamptz := coalesce(p_to, now());
  v_result jsonb;
begin
  perform public.assert_admin('read_only');
  if v_from > v_to then
    raise exception using errcode = '22023', message = 'INVALID_DATE_RANGE';
  end if;
  perform public.expire_moderation_records();

  select jsonb_build_object(
    'range_from', v_from,
    'range_to', v_to,
    'total_users', (select count(*) from public.profiles),
    'active_users', (select count(*) from public.profiles as p
      left join public.account_moderation as m on m.user_id = p.id
      where coalesce(m.status, 'Active') = 'Active' and m.deactivated_at is null),
    'under_review_users', (select count(*) from public.account_moderation where status = 'Under Review'),
    'suspended_users', (select count(*) from public.account_suspensions
      where status = 'active' and expires_at > now()),
    'permanently_banned_users', (select count(*) from public.account_moderation where status = 'Permanently Suspended'),
    'deactivated_users', (select count(*) from public.account_moderation
      where status = 'Deactivated' or deactivated_at is not null),
    'pending_appeals', (select count(*) from public.suspension_appeals where status in ('Submitted', 'Under Review')),
    'approved_appeals', (select count(*) from public.suspension_appeals where status = 'Approved'),
    'rejected_appeals', (select count(*) from public.suspension_appeals where status = 'Rejected'),
    'open_support_tickets', (select count(*) from public.support_tickets where status in ('open', 'in_review')),
    'closed_support_tickets', (select count(*) from public.support_tickets where status in ('resolved', 'closed')),
    'pending_reports',
      (select count(*) from public.team_reports where status = 'pending')
      + (select count(*) from public.player_reports where status = 'pending'),
    'total_teams', (select count(*) from public.teams where archived_at is null),
    'archived_teams', (select count(*) from public.teams where archived_at is not null),
    'total_matches', (select count(*) from public.matches),
    'pending_form_submissions', (select count(*) from public.form_submissions where status = 'submitted'),
    'recent_registrations', coalesce((
      select jsonb_agg(to_jsonb(item) order by item.created_at desc)
      from (
        select id, display_name, cricket_user_id, created_at
        from public.profiles order by created_at desc limit 10
      ) as item), '[]'::jsonb),
    'recent_moderation', coalesce((
      select jsonb_agg(to_jsonb(item) order by item.created_at desc)
      from (
        select id, actor_id, target_user_id, action, created_at
        from public.moderation_audit_logs order by created_at desc limit 10
      ) as item), '[]'::jsonb),
    'recent_submissions', coalesce((
      select jsonb_agg(to_jsonb(item) order by item.created_at desc)
      from (
        select id, reference_code, form_type, subject, status, created_at
        from public.form_submissions order by created_at desc limit 10
      ) as item), '[]'::jsonb),
    'series', coalesce((
      select jsonb_agg(to_jsonb(day) order by day.day)
      from (
        select
          d::date as day,
          (select count(*) from public.profiles as p where p.created_at >= d and p.created_at < d + interval '1 day') as registrations,
          (select count(*) from public.suspension_appeals as a where a.submitted_at >= d and a.submitted_at < d + interval '1 day') as appeals,
          (select count(*) from public.team_reports as r where r.created_at >= d and r.created_at < d + interval '1 day')
            + (select count(*) from public.player_reports as r where r.created_at >= d and r.created_at < d + interval '1 day') as reports,
          (select count(*) from public.form_submissions as f where f.created_at >= d and f.created_at < d + interval '1 day') as submissions,
          (select count(*) from public.support_tickets as t where t.created_at >= d and t.created_at < d + interval '1 day') as tickets
        from generate_series(date_trunc('day', v_from), date_trunc('day', v_to), interval '1 day') as d
      ) as day), '[]'::jsonb),
    'top_categories', coalesce((
      select jsonb_agg(to_jsonb(item) order by item.count desc)
      from (
        select cat as category, count(*)::integer as count
        from public.chat_violations as v
        cross join lateral unnest(v.categories) as cat
        where v.created_at between v_from and v_to and cat <> ''
        group by cat order by count desc limit 5
      ) as item), '[]'::jsonb),
    'top_reported', coalesce((
      select jsonb_agg(to_jsonb(item) order by item.count desc)
      from (
        select r.reported_user_id as user_id, count(*)::integer as count,
               p.display_name, p.cricket_user_id
        from (
          select reported_user_id from public.player_reports
          union all
          select reported_user_id from public.team_reports where reported_user_id is not null
        ) as r
        left join public.profiles as p on p.id = r.reported_user_id
        group by r.reported_user_id, p.display_name, p.cricket_user_id
        order by count desc limit 5
      ) as item), '[]'::jsonb)
  ) into v_result;
  return v_result;
end;
$$;
revoke all on function public.admin_dashboard_stats(timestamptz, timestamptz) from public, anon;
grant execute on function public.admin_dashboard_stats(timestamptz, timestamptz) to authenticated;

create or replace function public.admin_list_users(
  p_search text default '',
  p_status text default 'all',
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := coalesce(trim(p_search), '');
  v_status text := coalesce(nullif(trim(p_status), ''), 'all');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  perform public.expire_moderation_records();

  with derived as (
    select
      p.id as user_id, p.email, p.display_name, p.cricket_user_id, p.phone,
      p.created_at, p.updated_at,
      coalesce(m.warning_count, 0) as warning_count,
      coalesce(m.violation_count, 0) as violation_count,
      m.last_violation_at,
      case
        when m.status = 'Permanently Suspended' then 'permanent'
        when m.status = 'Deactivated' or m.deactivated_at is not null then 'deactivated'
        when exists (select 1 from public.account_suspensions as s
          where s.user_id = p.id and s.status = 'active' and s.expires_at > now()) then 'suspended'
        when m.status = 'Under Review' then 'under_review'
        else 'active'
      end as derived_status,
      (select to_jsonb(s) from (
        select id, reference_code, reason, starts_at, expires_at, duration_minutes, status, source
        from public.account_suspensions as s2
        where s2.user_id = p.id and s2.status = 'active' and s2.expires_at > now()
        order by s2.starts_at desc limit 1
      ) as s) as active_suspension,
      (select count(*) from public.suspension_appeals as a
        where a.user_id = p.id and a.status in ('Submitted', 'Under Review')) as pending_appeals
    from public.profiles as p
    left join public.account_moderation as m on m.user_id = p.id
    where (v_search = '' or p.display_name ilike '%' || v_search || '%'
      or p.cricket_user_id ilike '%' || v_search || '%'
      or p.email ilike '%' || v_search || '%'
      or p.id::text ilike '%' || v_search || '%')
  ), filtered as (
    select * from derived where v_status = 'all' or derived_status = v_status
  )
  select count(*) into v_total from filtered;

  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select * from (
      select p2.id as user_id, p2.email, p2.display_name, p2.cricket_user_id, p2.phone,
             p2.created_at, p2.updated_at, p2.warning_count, p2.violation_count,
             p2.last_violation_at, p2.derived_status as status, p2.active_suspension, p2.pending_appeals
      from (
        select
          p.id, p.email, p.display_name, p.cricket_user_id, p.phone, p.created_at, p.updated_at,
          coalesce(m.warning_count, 0) as warning_count,
          coalesce(m.violation_count, 0) as violation_count,
          m.last_violation_at,
          case
            when m.status = 'Permanently Suspended' then 'permanent'
            when m.status = 'Deactivated' or m.deactivated_at is not null then 'deactivated'
            when exists (select 1 from public.account_suspensions as s
              where s.user_id = p.id and s.status = 'active' and s.expires_at > now()) then 'suspended'
            when m.status = 'Under Review' then 'under_review'
            else 'active'
          end as derived_status,
          (select to_jsonb(s) from (
            select id, reference_code, reason, starts_at, expires_at, duration_minutes, status, source
            from public.account_suspensions as s2
            where s2.user_id = p.id and s2.status = 'active' and s2.expires_at > now()
            order by s2.starts_at desc limit 1
          ) as s) as active_suspension,
          (select count(*) from public.suspension_appeals as a
            where a.user_id = p.id and a.status in ('Submitted', 'Under Review')) as pending_appeals
        from public.profiles as p
        left join public.account_moderation as m on m.user_id = p.id
        where (v_search = '' or p.display_name ilike '%' || v_search || '%'
          or p.cricket_user_id ilike '%' || v_search || '%'
          or p.email ilike '%' || v_search || '%'
          or p.id::text ilike '%' || v_search || '%')
      ) as p2
      where v_status = 'all' or p2.derived_status = v_status
      order by p2.created_at desc
      limit v_size offset (v_page - 1) * v_size
    ) as page_rows
  ) as item;

  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_users(text, text, integer, integer) from public, anon;
grant execute on function public.admin_list_users(text, text, integer, integer) to authenticated;

create or replace function public.admin_get_user_detail(p_user_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  perform public.assert_admin('read_only');
  if p_user_id is null or not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception using errcode = '22023', message = 'USER_NOT_FOUND';
  end if;
  select jsonb_build_object(
    'profile', (select to_jsonb(p) from (
      select id, email, display_name, cricket_user_id, phone, role, experience, bio, gender, age, created_at, updated_at
      from public.profiles where id = p_user_id) as p),
    'moderation', (select to_jsonb(m) from (select * from public.account_moderation where user_id = p_user_id) as m),
    'suspensions', coalesce((select jsonb_agg(to_jsonb(s) order by s.starts_at desc) from (
      select id, reference_code, reason, policy_slug, starts_at, expires_at, duration_minutes, status, source, created_by, revoked_at, supervisor_note, created_at
      from public.account_suspensions where user_id = p_user_id order by starts_at desc limit 20) as s), '[]'::jsonb),
    'appeals', coalesce((select jsonb_agg(to_jsonb(a) order by a.submitted_at desc) from (
      select id, reference_code, suspension_id, status, message, reason_category, additional_context, evidence, truth_confirmed,
             submitted_at, reviewed_at, reviewed_by, decision_note
      from public.suspension_appeals where user_id = p_user_id order by submitted_at desc limit 20) as a), '[]'::jsonb),
    'warnings', coalesce((select jsonb_agg(to_jsonb(w) order by w.created_at desc) from (
      select id, reason, source, source_ref, created_at, acknowledged_at
      from public.moderation_warnings where user_id = p_user_id order by created_at desc limit 20) as w), '[]'::jsonb),
    'violations', coalesce((select jsonb_agg(to_jsonb(v) order by v.created_at desc) from (
      select id, context, categories, severity, action_taken, warning_number, excerpt, created_at, acknowledged_at
      from public.chat_violations where user_id = p_user_id order by created_at desc limit 20) as v), '[]'::jsonb),
    'reports_against', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at desc) from (
      select id, 'player' as kind, reason, description, status, incident_date, created_at from public.player_reports where reported_user_id = p_user_id
      union all
      select id, 'team' as kind, reason, description, status, incident_date, created_at from public.team_reports where reported_user_id = p_user_id
      order by created_at desc limit 20) as r), '[]'::jsonb),
    'teams', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from (
      select id, name, location, format, ball_type, available, archived_at, players_count,
             jsonb_array_length(coalesce(roster, '[]'::jsonb)) as roster_count, created_at, updated_at
      from public.teams where owner_id = p_user_id order by created_at desc) as t), '[]'::jsonb),
    'tickets', coalesce((select jsonb_agg(to_jsonb(t) order by t.updated_at desc) from (
      select id, reference_code, subject, category, status, priority, created_at, updated_at
      from public.support_tickets where user_id = p_user_id order by updated_at desc limit 20) as t), '[]'::jsonb),
    'status_history', coalesce((select jsonb_agg(to_jsonb(h) order by h.created_at desc) from (
      select id, actor_id, from_status, to_status, action, reason, detail, created_at
      from public.account_status_history where user_id = p_user_id order by created_at desc limit 30) as h), '[]'::jsonb),
    'penalties', coalesce((select jsonb_agg(to_jsonb(pr) order by pr.created_at desc) from (
      select id, penalty_type, status, reason, notes, starts_at, expires_at, created_at
      from public.penalty_records where user_id = p_user_id order by created_at desc limit 30) as pr), '[]'::jsonb),
    'restrictions', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at desc) from (
      select id, restriction_type, is_active, reason, starts_at, expires_at, created_at
      from public.account_restrictions where user_id = p_user_id order by created_at desc limit 20) as r), '[]'::jsonb),
    'audit', coalesce((select jsonb_agg(to_jsonb(a) order by a.created_at desc) from (
      select id, actor_id, action, detail, created_at
      from public.moderation_audit_logs where target_user_id = p_user_id order by created_at desc limit 30) as a), '[]'::jsonb),
    'notifications', coalesce((select jsonb_agg(to_jsonb(n) order by n.created_at desc) from (
      select id, title, body, read_at, created_at
      from public.notifications where user_id = p_user_id order by created_at desc limit 20) as n), '[]'::jsonb)
  ) into v_result;
  return v_result;
end;
$$;
revoke all on function public.admin_get_user_detail(uuid) from public, anon;
grant execute on function public.admin_get_user_detail(uuid) to authenticated;

create or replace function public.admin_list_teams(
  p_search text default '',
  p_archived boolean default false,
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := coalesce(trim(p_search), '');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  select count(*) into v_total
  from public.teams as t
  left join public.profiles as p on p.id = t.owner_id
  where coalesce(p_archived, false) = (t.archived_at is not null)
    and (v_search = '' or t.name ilike '%' || v_search || '%'
      or t.location ilike '%' || v_search || '%'
      or p.display_name ilike '%' || v_search || '%'
      or p.cricket_user_id ilike '%' || v_search || '%');

  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select t.id, t.name, t.location, t.format, t.ball_type, t.available, t.archived_at,
           t.players_count, jsonb_array_length(coalesce(t.roster, '[]'::jsonb)) as roster_count,
           t.captain_name, t.created_at, t.updated_at,
           t.owner_id, p.display_name as owner_name, p.cricket_user_id as owner_cricket_user_id,
           (select count(*) from public.team_reports as r where r.reported_team_id = t.id) as report_count,
           (select count(*) from public.team_reports as r where r.reported_team_id = t.id and r.status = 'pending') as pending_reports
    from public.teams as t
    left join public.profiles as p on p.id = t.owner_id
    where coalesce(p_archived, false) = (t.archived_at is not null)
      and (v_search = '' or t.name ilike '%' || v_search || '%'
        or t.location ilike '%' || v_search || '%'
        or p.display_name ilike '%' || v_search || '%'
        or p.cricket_user_id ilike '%' || v_search || '%')
    order by t.created_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;
  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_teams(text, boolean, integer, integer) from public, anon;
grant execute on function public.admin_list_teams(text, boolean, integer, integer) to authenticated;

create or replace function public.admin_archive_team(
  p_team_id uuid,
  p_archive boolean,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_team public.teams%rowtype;
begin
  perform public.assert_admin('moderator');
  if p_team_id is null then
    raise exception using errcode = '22023', message = 'INVALID_TEAM';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception using errcode = '22023', message = 'REASON_REQUIRED';
  end if;
  update public.teams
  set archived_at = case when coalesce(p_archive, true) then now() else null end,
      updated_at = now()
  where id = p_team_id
  returning * into v_team;
  if not found then
    raise exception using errcode = '22023', message = 'TEAM_NOT_FOUND';
  end if;
  perform public.log_admin_activity(
    case when p_archive then 'team_archived' else 'team_unarchived' end,
    v_team.owner_id,
    jsonb_build_object('team_id', v_team.id, 'team_name', v_team.name, 'reason', left(trim(p_reason), 500))
  );
  return jsonb_build_object('id', v_team.id, 'name', v_team.name, 'owner_id', v_team.owner_id, 'archived_at', v_team.archived_at);
end;
$$;
revoke all on function public.admin_archive_team(uuid, boolean, text) from public, anon;
grant execute on function public.admin_archive_team(uuid, boolean, text) to authenticated;

create or replace function public.admin_list_reports(
  p_kind text default 'all',
  p_status text default 'all',
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text := coalesce(nullif(trim(p_kind), ''), 'all');
  v_status text := coalesce(nullif(trim(p_status), ''), 'all');
  v_search text := coalesce(trim(p_search), '');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  with all_rows as (
    select 'team' as kind, r.id, r.reporter_user_id, r.reported_user_id, r.reported_team_id as reported_team_id,
           t.name as reported_label, r.reason, r.description, r.evidence_url,
           r.ai_category, r.ai_severity, r.status, r.created_at, r.incident_date
    from public.team_reports as r
    left join public.teams as t on t.id = r.reported_team_id
    union all
    select 'player' as kind, r.id, r.reporter_user_id, r.reported_user_id, null as reported_team_id,
           coalesce(p.display_name, p.cricket_user_id, 'Player') as reported_label, r.reason, r.description, r.evidence_url,
           r.ai_category, r.ai_severity, r.status, r.created_at, r.incident_date
    from public.player_reports as r
    left join public.profiles as p on p.id = r.reported_user_id
    union all
    select 'chat_violation' as kind, v.id, null as reporter_user_id, v.user_id as reported_user_id, null as reported_team_id,
           coalesce(p.display_name, p.cricket_user_id, 'Player') as reported_label,
           'AI Auto-Moderation' as reason, v.excerpt as description, null as evidence_url,
           array_to_string(v.categories, ', ') as ai_category, v.severity as ai_severity,
           v.action_taken as status, v.created_at, v.created_at::date as incident_date
    from public.chat_violations as v
    left join public.profiles as p on p.id = v.user_id
  ), filtered as (
    select * from all_rows
    where (v_kind = 'all' or kind = v_kind)
      and (v_status = 'all' or status = v_status)
      and (v_search = '' or reason ilike '%' || v_search || '%'
        or description ilike '%' || v_search || '%'
        or reported_label ilike '%' || v_search || '%'
        or id::text ilike '%' || v_search || '%')
  )
  select count(*) into v_total from filtered;

  with all_rows as (
    select 'team' as kind, r.id, r.reporter_user_id, r.reported_user_id, r.reported_team_id as reported_team_id,
           t.name as reported_label, r.reason, r.description, r.evidence_url,
           r.ai_category, r.ai_severity, r.status, r.created_at, r.incident_date
    from public.team_reports as r
    left join public.teams as t on t.id = r.reported_team_id
    union all
    select 'player' as kind, r.id, r.reporter_user_id, r.reported_user_id, null as reported_team_id,
           coalesce(p.display_name, p.cricket_user_id, 'Player') as reported_label, r.reason, r.description, r.evidence_url,
           r.ai_category, r.ai_severity, r.status, r.created_at, r.incident_date
    from public.player_reports as r
    left join public.profiles as p on p.id = r.reported_user_id
    union all
    select 'chat_violation' as kind, v.id, null as reporter_user_id, v.user_id as reported_user_id, null as reported_team_id,
           coalesce(p.display_name, p.cricket_user_id, 'Player') as reported_label,
           'AI Auto-Moderation' as reason, v.excerpt as description, null as evidence_url,
           array_to_string(v.categories, ', ') as ai_category, v.severity as ai_severity,
           v.action_taken as status, v.created_at, v.created_at::date as incident_date
    from public.chat_violations as v
    left join public.profiles as p on p.id = v.user_id
  )
  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select * from all_rows
    where (v_kind = 'all' or kind = v_kind)
      and (v_status = 'all' or status = v_status)
      and (v_search = '' or reason ilike '%' || v_search || '%'
        or description ilike '%' || v_search || '%'
        or reported_label ilike '%' || v_search || '%'
        or id::text ilike '%' || v_search || '%')
    order by created_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;

  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_reports(text, text, text, integer, integer) from public, anon;
grant execute on function public.admin_list_reports(text, text, text, integer, integer) to authenticated;

create or replace function public.admin_list_appeals(
  p_status text default 'all',
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_status text := coalesce(nullif(trim(p_status), ''), 'all');
  v_search text := coalesce(trim(p_search), '');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  select count(*) into v_total
  from public.suspension_appeals as a
  left join public.profiles as p on p.id = a.user_id
  left join public.account_suspensions as s on s.id = a.suspension_id
  where (v_status = 'all' or a.status = v_status)
    and (v_search = '' or a.reference_code ilike '%' || v_search || '%'
      or a.message ilike '%' || v_search || '%'
      or p.display_name ilike '%' || v_search || '%'
      or p.cricket_user_id ilike '%' || v_search || '%');

  select coalesce(jsonb_agg(to_jsonb(item) order by item.submitted_at desc), '[]'::jsonb)
  into v_items
  from (
    select a.id, a.reference_code, a.suspension_id, a.user_id, a.status, a.message,
           a.reason_category, a.additional_context, a.evidence, a.truth_confirmed,
           a.submitted_at, a.reviewed_at, a.reviewed_by, a.decision_note,
           p.display_name, p.cricket_user_id,
           s.reference_code as suspension_reference, s.reason as suspension_reason,
           s.duration_minutes, s.expires_at as suspension_expires_at, s.status as suspension_status
    from public.suspension_appeals as a
    left join public.profiles as p on p.id = a.user_id
    left join public.account_suspensions as s on s.id = a.suspension_id
    where (v_status = 'all' or a.status = v_status)
      and (v_search = '' or a.reference_code ilike '%' || v_search || '%'
        or a.message ilike '%' || v_search || '%'
        or p.display_name ilike '%' || v_search || '%'
        or p.cricket_user_id ilike '%' || v_search || '%')
    order by a.submitted_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;
  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_appeals(text, text, integer, integer) from public, anon;
grant execute on function public.admin_list_appeals(text, text, integer, integer) to authenticated;

create or replace function public.admin_list_suspensions(
  p_status text default 'all',
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_status text := coalesce(nullif(trim(p_status), ''), 'all');
  v_search text := coalesce(trim(p_search), '');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  perform public.expire_moderation_records();
  select count(*) into v_total
  from public.account_suspensions as s
  left join public.profiles as p on p.id = s.user_id
  where (v_status = 'all' or s.status = v_status)
    and (v_search = '' or s.reference_code ilike '%' || v_search || '%'
      or s.reason ilike '%' || v_search || '%'
      or p.display_name ilike '%' || v_search || '%'
      or p.cricket_user_id ilike '%' || v_search || '%');

  select coalesce(jsonb_agg(to_jsonb(item) order by item.starts_at desc), '[]'::jsonb)
  into v_items
  from (
    select s.id, s.reference_code, s.user_id, s.reason, s.policy_slug, s.starts_at, s.expires_at,
           s.duration_minutes, s.status, s.source, s.created_by, s.revoked_at, s.supervisor_note, s.created_at,
           p.display_name, p.cricket_user_id
    from public.account_suspensions as s
    left join public.profiles as p on p.id = s.user_id
    where (v_status = 'all' or s.status = v_status)
      and (v_search = '' or s.reference_code ilike '%' || v_search || '%'
        or s.reason ilike '%' || v_search || '%'
        or p.display_name ilike '%' || v_search || '%'
        or p.cricket_user_id ilike '%' || v_search || '%')
    order by s.starts_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;
  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_suspensions(text, text, integer, integer) from public, anon;
grant execute on function public.admin_list_suspensions(text, text, integer, integer) to authenticated;

create or replace function public.admin_list_warnings(
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := coalesce(trim(p_search), '');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  select count(*) into v_total
  from public.moderation_warnings as w
  left join public.profiles as p on p.id = w.user_id
  where (v_search = '' or w.reason ilike '%' || v_search || '%'
    or p.display_name ilike '%' || v_search || '%'
    or p.cricket_user_id ilike '%' || v_search || '%');

  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select w.id, w.user_id, w.reason, w.source, w.source_ref, w.created_at, w.acknowledged_at,
           p.display_name, p.cricket_user_id
    from public.moderation_warnings as w
    left join public.profiles as p on p.id = w.user_id
    where (v_search = '' or w.reason ilike '%' || v_search || '%'
      or p.display_name ilike '%' || v_search || '%'
      or p.cricket_user_id ilike '%' || v_search || '%')
    order by w.created_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;
  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_warnings(text, integer, integer) from public, anon;
grant execute on function public.admin_list_warnings(text, integer, integer) to authenticated;

create or replace function public.admin_list_penalties(
  p_type text default 'all',
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_type text := coalesce(nullif(trim(p_type), ''), 'all');
  v_search text := coalesce(trim(p_search), '');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  with all_rows as (
    select pr.id, pr.user_id, pr.penalty_type as penalty_type, pr.status, pr.reason, pr.notes,
           pr.suspension_id, pr.appeal_id, pr.starts_at, pr.expires_at, pr.created_at,
           'penalty_record' as source, p.display_name, p.cricket_user_id
    from public.penalty_records as pr
    left join public.profiles as p on p.id = pr.user_id
    union all
    select w.id, w.user_id, 'warning' as penalty_type,
           case when w.acknowledged_at is not null then 'completed' else 'active' end as status,
           w.reason, null as notes, null as suspension_id, null as appeal_id,
           w.created_at as starts_at, null as expires_at, w.created_at,
           'moderation_warning' as source, p.display_name, p.cricket_user_id
    from public.moderation_warnings as w
    left join public.profiles as p on p.id = w.user_id
    where not exists (
      select 1 from public.penalty_records as pr
      where pr.detail ->> 'warning_id' = w.id::text
    )
    union all
    select s.id, s.user_id, 'suspension' as penalty_type, s.status, s.reason, s.supervisor_note,
           s.id as suspension_id, null as appeal_id, s.starts_at, s.expires_at, s.created_at,
           'account_suspension' as source, p.display_name, p.cricket_user_id
    from public.account_suspensions as s
    left join public.profiles as p on p.id = s.user_id
    where not exists (
      select 1 from public.penalty_records as pr
      where pr.suspension_id = s.id
    )
  ), filtered as (
    select * from all_rows
    where (v_type = 'all' or penalty_type = v_type)
      and (v_search = '' or reason ilike '%' || v_search || '%'
        or display_name ilike '%' || v_search || '%'
        or cricket_user_id ilike '%' || v_search || '%')
  )
  select count(*) into v_total from filtered;

  with all_rows as (
    select pr.id, pr.user_id, pr.penalty_type as penalty_type, pr.status, pr.reason, pr.notes,
           pr.suspension_id, pr.appeal_id, pr.starts_at, pr.expires_at, pr.created_at,
           'penalty_record' as source, p.display_name, p.cricket_user_id
    from public.penalty_records as pr
    left join public.profiles as p on p.id = pr.user_id
    union all
    select w.id, w.user_id, 'warning' as penalty_type,
           case when w.acknowledged_at is not null then 'completed' else 'active' end as status,
           w.reason, null as notes, null as suspension_id, null as appeal_id,
           w.created_at as starts_at, null as expires_at, w.created_at,
           'moderation_warning' as source, p.display_name, p.cricket_user_id
    from public.moderation_warnings as w
    left join public.profiles as p on p.id = w.user_id
    where not exists (
      select 1 from public.penalty_records as pr
      where pr.detail ->> 'warning_id' = w.id::text
    )
    union all
    select s.id, s.user_id, 'suspension' as penalty_type, s.status, s.reason, s.supervisor_note,
           s.id as suspension_id, null as appeal_id, s.starts_at, s.expires_at, s.created_at,
           'account_suspension' as source, p.display_name, p.cricket_user_id
    from public.account_suspensions as s
    left join public.profiles as p on p.id = s.user_id
    where not exists (
      select 1 from public.penalty_records as pr
      where pr.suspension_id = s.id
    )
  )
  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select * from all_rows
    where (v_type = 'all' or penalty_type = v_type)
      and (v_search = '' or reason ilike '%' || v_search || '%'
        or display_name ilike '%' || v_search || '%'
        or cricket_user_id ilike '%' || v_search || '%')
    order by created_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;

  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_penalties(text, text, integer, integer) from public, anon;
grant execute on function public.admin_list_penalties(text, text, integer, integer) to authenticated;

create or replace function public.admin_list_restrictions(
  p_active boolean default null,
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := coalesce(trim(p_search), '');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  select count(*) into v_total
  from public.account_restrictions as r
  left join public.profiles as p on p.id = r.user_id
  where (p_active is null or r.is_active = p_active)
    and (v_search = '' or r.reason ilike '%' || v_search || '%'
      or r.restriction_type ilike '%' || v_search || '%'
      or p.display_name ilike '%' || v_search || '%'
      or p.cricket_user_id ilike '%' || v_search || '%');

  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select r.id, r.user_id, r.restriction_type, r.is_active, r.reason, r.detail,
           r.starts_at, r.expires_at, r.created_at, r.updated_at,
           p.display_name, p.cricket_user_id
    from public.account_restrictions as r
    left join public.profiles as p on p.id = r.user_id
    where (p_active is null or r.is_active = p_active)
      and (v_search = '' or r.reason ilike '%' || v_search || '%'
        or r.restriction_type ilike '%' || v_search || '%'
        or p.display_name ilike '%' || v_search || '%'
        or p.cricket_user_id ilike '%' || v_search || '%')
    order by r.created_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;
  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_restrictions(boolean, text, integer, integer) from public, anon;
grant execute on function public.admin_list_restrictions(boolean, text, integer, integer) to authenticated;

create or replace function public.admin_list_notifications(
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := coalesce(trim(p_search), '');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  select count(*) into v_total
  from public.notifications as n
  left join public.profiles as p on p.id = n.user_id
  where (v_search = '' or n.title ilike '%' || v_search || '%'
    or n.body ilike '%' || v_search || '%'
    or p.display_name ilike '%' || v_search || '%'
    or p.cricket_user_id ilike '%' || v_search || '%');

  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select n.id, n.user_id, n.title, n.body, n.read_at, n.created_at,
           p.display_name, p.cricket_user_id
    from public.notifications as n
    left join public.profiles as p on p.id = n.user_id
    where (v_search = '' or n.title ilike '%' || v_search || '%'
      or n.body ilike '%' || v_search || '%'
      or p.display_name ilike '%' || v_search || '%'
      or p.cricket_user_id ilike '%' || v_search || '%')
    order by n.created_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;
  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_notifications(text, integer, integer) from public, anon;
grant execute on function public.admin_list_notifications(text, integer, integer) to authenticated;

create or replace function public.admin_list_audit_logs(
  p_search text default '',
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := coalesce(trim(p_search), '');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  with all_rows as (
    select a.id, a.actor_id, a.target_user_id, a.action, a.detail, a.created_at,
           'moderation' as source, ap.display_name as actor_name, ap.cricket_user_id as actor_cricket_id
    from public.moderation_audit_logs as a
    left join public.profiles as ap on ap.id = a.actor_id
    union all
    select a.id, a.actor_id, a.target_user_id, a.action, a.detail, a.created_at,
           'admin' as source, ap.display_name as actor_name, ap.cricket_user_id as actor_cricket_id
    from public.admin_activity_logs as a
    left join public.profiles as ap on ap.id = a.actor_id
  ), filtered as (
    select * from all_rows
    where (v_search = '' or action ilike '%' || v_search || '%'
      or detail::text ilike '%' || v_search || '%'
      or actor_name ilike '%' || v_search || '%'
      or actor_cricket_id ilike '%' || v_search || '%'
      or target_user_id::text ilike '%' || v_search || '%')
  )
  select count(*) into v_total from filtered;

  with all_rows as (
    select a.id, a.actor_id, a.target_user_id, a.action, a.detail, a.created_at,
           'moderation' as source, ap.display_name as actor_name, ap.cricket_user_id as actor_cricket_id
    from public.moderation_audit_logs as a
    left join public.profiles as ap on ap.id = a.actor_id
    union all
    select a.id, a.actor_id, a.target_user_id, a.action, a.detail, a.created_at,
           'admin' as source, ap.display_name as actor_name, ap.cricket_user_id as actor_cricket_id
    from public.admin_activity_logs as a
    left join public.profiles as ap on ap.id = a.actor_id
  )
  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select * from all_rows
    where (v_search = '' or action ilike '%' || v_search || '%'
      or detail::text ilike '%' || v_search || '%'
      or actor_name ilike '%' || v_search || '%'
      or actor_cricket_id ilike '%' || v_search || '%'
      or target_user_id::text ilike '%' || v_search || '%')
    order by created_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;

  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_audit_logs(text, integer, integer) from public, anon;
grant execute on function public.admin_list_audit_logs(text, integer, integer) to authenticated;

-- ---------------------------------------------------------------------------
-- 13. Admin support + form-submission management APIs.
-- ---------------------------------------------------------------------------
create or replace function public.admin_list_support_tickets(
  p_search text default '',
  p_status text default 'all',
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := coalesce(trim(p_search), '');
  v_status text := coalesce(nullif(trim(p_status), ''), 'all');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  select count(*) into v_total
  from public.support_tickets as t
  left join public.profiles as p on p.id = t.user_id
  where (v_status = 'all' or t.status = v_status)
    and (v_search = '' or t.reference_code ilike '%' || v_search || '%'
      or t.subject ilike '%' || v_search || '%'
      or p.display_name ilike '%' || v_search || '%'
      or p.cricket_user_id ilike '%' || v_search || '%');

  select coalesce(jsonb_agg(to_jsonb(item) order by item.updated_at desc), '[]'::jsonb)
  into v_items
  from (
    select t.id, t.reference_code, t.user_id, t.subject, t.category, t.status, t.priority,
           t.assigned_to, t.created_at, t.updated_at,
           p.display_name, p.cricket_user_id,
           (select count(*) from public.support_messages as m where m.ticket_id = t.id) as message_count,
           (select m.body from public.support_messages as m where m.ticket_id = t.id order by m.created_at desc limit 1) as last_message
    from public.support_tickets as t
    left join public.profiles as p on p.id = t.user_id
    where (v_status = 'all' or t.status = v_status)
      and (v_search = '' or t.reference_code ilike '%' || v_search || '%'
        or t.subject ilike '%' || v_search || '%'
        or p.display_name ilike '%' || v_search || '%'
        or p.cricket_user_id ilike '%' || v_search || '%')
    order by t.updated_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;
  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_support_tickets(text, text, integer, integer) from public, anon;
grant execute on function public.admin_list_support_tickets(text, text, integer, integer) to authenticated;

create or replace function public.admin_get_support_ticket(p_ticket_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  perform public.assert_admin('read_only');
  if p_ticket_id is null then
    raise exception using errcode = '22023', message = 'TICKET_NOT_FOUND';
  end if;
  select jsonb_build_object(
    'ticket', (select to_jsonb(t) from (
      select t.*, p.display_name, p.cricket_user_id
      from public.support_tickets as t
      left join public.profiles as p on p.id = t.user_id
      where t.id = p_ticket_id) as t),
    'messages', coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at asc) from (
      select id, author_id, author_role, body, is_internal, created_at
      from public.support_messages where ticket_id = p_ticket_id order by created_at asc) as m), '[]'::jsonb)
  ) into v_result;
  if v_result -> 'ticket' = 'null'::jsonb or v_result -> 'ticket' is null then
    raise exception using errcode = '22023', message = 'TICKET_NOT_FOUND';
  end if;
  return v_result;
end;
$$;
revoke all on function public.admin_get_support_ticket(uuid) from public, anon;
grant execute on function public.admin_get_support_ticket(uuid) to authenticated;

create or replace function public.admin_update_support_ticket(
  p_ticket_id uuid,
  p_status text default null,
  p_priority text default null,
  p_assigned_to uuid default null,
  p_internal_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_ticket public.support_tickets%rowtype;
begin
  perform public.assert_admin('support_manager');
  if p_status is not null and p_status not in ('open', 'in_review', 'resolved', 'closed') then
    raise exception using errcode = '22023', message = 'INVALID_TICKET_STATUS';
  end if;
  if p_priority is not null and p_priority not in ('low', 'normal', 'high', 'urgent') then
    raise exception using errcode = '22023', message = 'INVALID_TICKET_PRIORITY';
  end if;
  select * into v_ticket from public.support_tickets where id = p_ticket_id for update;
  if not found then
    raise exception using errcode = '22023', message = 'TICKET_NOT_FOUND';
  end if;
  update public.support_tickets
  set status = coalesce(p_status, status),
      priority = coalesce(p_priority, priority),
      assigned_to = coalesce(p_assigned_to, assigned_to),
      updated_at = now()
  where id = p_ticket_id
  returning * into v_ticket;
  if coalesce(trim(p_internal_note), '') <> '' then
    insert into public.support_messages (ticket_id, author_id, author_role, body, is_internal)
    values (v_ticket.id, v_uid, 'admin', left(trim(p_internal_note), 4000), true);
  end if;
  perform public.log_admin_activity('support_ticket_updated', v_ticket.user_id,
    jsonb_build_object('ticket_id', v_ticket.id, 'reference', v_ticket.reference_code,
      'status', v_ticket.status, 'priority', v_ticket.priority, 'assigned_to', v_ticket.assigned_to));
  return jsonb_build_object('id', v_ticket.id, 'reference_code', v_ticket.reference_code,
    'status', v_ticket.status, 'priority', v_ticket.priority, 'assigned_to', v_ticket.assigned_to,
    'updated_at', v_ticket.updated_at);
end;
$$;
revoke all on function public.admin_update_support_ticket(uuid, text, text, uuid, text) from public, anon;
grant execute on function public.admin_update_support_ticket(uuid, text, text, uuid, text) to authenticated;

create or replace function public.admin_list_form_submissions(
  p_search text default '',
  p_status text default 'all',
  p_from timestamptz default null,
  p_to timestamptz default null,
  p_page integer default 1,
  p_page_size integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := coalesce(trim(p_search), '');
  v_status text := coalesce(nullif(trim(p_status), ''), 'all');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  select count(*) into v_total
  from public.form_submissions as f
  left join public.profiles as p on p.id = f.user_id
  where (v_status = 'all' or f.status = v_status)
    and (p_from is null or f.created_at >= p_from)
    and (p_to is null or f.created_at <= p_to)
    and (v_search = '' or f.reference_code ilike '%' || v_search || '%'
      or f.subject ilike '%' || v_search || '%'
      or f.message ilike '%' || v_search || '%'
      or f.form_type ilike '%' || v_search || '%'
      or p.display_name ilike '%' || v_search || '%'
      or p.cricket_user_id ilike '%' || v_search || '%');

  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select f.id, f.reference_code, f.user_id, f.form_type, f.subject, f.message, f.payload,
           f.status, f.internal_notes, f.reviewed_by, f.reviewed_at, f.support_ticket_id,
           f.created_at, f.updated_at,
           p.display_name, p.cricket_user_id
    from public.form_submissions as f
    left join public.profiles as p on p.id = f.user_id
    where (v_status = 'all' or f.status = v_status)
      and (p_from is null or f.created_at >= p_from)
      and (p_to is null or f.created_at <= p_to)
      and (v_search = '' or f.reference_code ilike '%' || v_search || '%'
        or f.subject ilike '%' || v_search || '%'
        or f.message ilike '%' || v_search || '%'
        or f.form_type ilike '%' || v_search || '%'
        or p.display_name ilike '%' || v_search || '%'
        or p.cricket_user_id ilike '%' || v_search || '%')
    order by f.created_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;
  return jsonb_build_object('total', v_total, 'page', v_page, 'page_size', v_size, 'items', v_items);
end;
$$;
revoke all on function public.admin_list_form_submissions(text, text, timestamptz, timestamptz, integer, integer) from public, anon;
grant execute on function public.admin_list_form_submissions(text, text, timestamptz, timestamptz, integer, integer) to authenticated;

create or replace function public.admin_get_form_submission(p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  perform public.assert_admin('read_only');
  if p_id is null then
    raise exception using errcode = '22023', message = 'SUBMISSION_NOT_FOUND';
  end if;
  select jsonb_build_object(
    'submission', (select to_jsonb(f) from (
      select f.*, p.display_name, p.cricket_user_id
      from public.form_submissions as f
      left join public.profiles as p on p.id = f.user_id
      where f.id = p_id) as f),
    'audit', coalesce((select jsonb_agg(to_jsonb(a) order by a.created_at desc) from (
      select id, actor_id, action, detail, created_at
      from public.admin_activity_logs
      where detail ->> 'form_submission_id' = p_id::text
      order by created_at desc limit 20) as a), '[]'::jsonb)
  ) into v_result;
  if v_result -> 'submission' = 'null'::jsonb or v_result -> 'submission' is null then
    raise exception using errcode = '22023', message = 'SUBMISSION_NOT_FOUND';
  end if;
  return v_result;
end;
$$;
revoke all on function public.admin_get_form_submission(uuid) from public, anon;
grant execute on function public.admin_get_form_submission(uuid) to authenticated;

create or replace function public.admin_update_form_submission(
  p_id uuid,
  p_status text default null,
  p_internal_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_row public.form_submissions%rowtype;
begin
  perform public.assert_admin('support_manager');
  if p_status is not null and p_status not in ('submitted', 'reviewed', 'resolved') then
    raise exception using errcode = '22023', message = 'INVALID_SUBMISSION_STATUS';
  end if;
  if p_status is null and p_internal_notes is null then
    raise exception using errcode = '22023', message = 'NOTHING_TO_UPDATE';
  end if;
  update public.form_submissions
  set status = coalesce(p_status, status),
      internal_notes = coalesce(left(trim(p_internal_notes), 4000), internal_notes),
      reviewed_by = case when p_status in ('reviewed', 'resolved') then v_uid else reviewed_by end,
      reviewed_at = case when p_status in ('reviewed', 'resolved') then now() else reviewed_at end,
      updated_at = now()
  where id = p_id
  returning * into v_row;
  if not found then
    raise exception using errcode = '22023', message = 'SUBMISSION_NOT_FOUND';
  end if;
  perform public.log_admin_activity('form_submission_updated', v_row.user_id,
    jsonb_build_object('form_submission_id', v_row.id, 'reference', v_row.reference_code, 'status', v_row.status));
  return jsonb_build_object('id', v_row.id, 'reference_code', v_row.reference_code,
    'status', v_row.status, 'reviewed_by', v_row.reviewed_by, 'reviewed_at', v_row.reviewed_at,
    'updated_at', v_row.updated_at);
end;
$$;
revoke all on function public.admin_update_form_submission(uuid, text, text) from public, anon;
grant execute on function public.admin_update_form_submission(uuid, text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 14. Admin moderation actions (reason required; audited; penalty ledger).
-- ---------------------------------------------------------------------------
create or replace function public.admin_warn_user(
  p_user_id uuid,
  p_reason text,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_warning public.moderation_warnings%rowtype;
begin
  perform public.assert_admin('moderator');
  if p_user_id is null or not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception using errcode = '22023', message = 'USER_NOT_FOUND';
  end if;
  if length(coalesce(trim(p_reason), '')) < 3 then
    raise exception using errcode = '22023', message = 'REASON_REQUIRED';
  end if;
  insert into public.moderation_warnings (user_id, reason, source, source_ref)
  values (p_user_id, left(trim(p_reason), 500), 'supervisor', 'admin:' || v_uid::text)
  returning * into v_warning;

  insert into public.account_moderation (user_id, warning_count)
  values (p_user_id, 1)
  on conflict (user_id) do update
    set warning_count = (select count(*)::integer from public.moderation_warnings where user_id = p_user_id),
        updated_at = now();

  insert into public.penalty_records (user_id, actor_id, penalty_type, status, reason, notes, detail)
  values (p_user_id, v_uid, 'warning', 'active', left(trim(p_reason), 500), left(coalesce(p_notes, ''), 2000),
    jsonb_build_object('warning_id', v_warning.id, 'source', 'admin_warn'));

  perform public.notify_moderation_user(p_user_id, 'BATZILO warning issued',
    'A warning was issued on your account: ' || left(trim(p_reason), 300));
  perform public.log_admin_activity('admin_warn_user', p_user_id,
    jsonb_build_object('warning_id', v_warning.id, 'reason', p_reason, 'notes', p_notes));
  return to_jsonb(v_warning);
end;
$$;
revoke all on function public.admin_warn_user(uuid, text, text) from public, anon;
grant execute on function public.admin_warn_user(uuid, text, text) to authenticated;

create or replace function public.admin_set_suspension(
  p_user_id uuid,
  p_minutes numeric,
  p_reason text,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_suspension public.account_suspensions%rowtype;
  v_mod public.account_moderation%rowtype;
begin
  perform public.assert_admin('moderator');
  if p_user_id is null or not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception using errcode = '22023', message = 'USER_NOT_FOUND';
  end if;
  if coalesce(p_minutes, 0) <= 0 or p_minutes > 525600 then
    raise exception using errcode = '22023', message = 'INVALID_SUSPENSION_DURATION';
  end if;
  if length(coalesce(trim(p_reason), '')) < 3 then
    raise exception using errcode = '22023', message = 'REASON_REQUIRED';
  end if;
  select * into v_mod from public.account_moderation where user_id = p_user_id;
  if found and v_mod.status = 'Permanently Suspended' then
    raise exception using errcode = '42501', message = 'USER_PERMANENTLY_SUSPENDED';
  end if;
  if found and (v_mod.status = 'Deactivated' or v_mod.deactivated_at is not null) then
    raise exception using errcode = '42501', message = 'USER_DEACTIVATED';
  end if;

  update public.account_suspensions
  set status = 'revoked', revoked_at = now(), revoked_by = v_uid
  where user_id = p_user_id and status = 'active';

  insert into public.account_suspensions (
    user_id, reason, policy_slug, starts_at, expires_at, duration_minutes, source, created_by, supervisor_note
  ) values (
    p_user_id, left(trim(p_reason), 500), 'account-suspension',
    now(), now() + make_interval(secs => (p_minutes * 60)::double precision), p_minutes, 'manual', v_uid,
    left(coalesce(p_notes, ''), 2000)
  )
  returning * into v_suspension;

  insert into public.account_moderation (user_id, status)
  values (p_user_id, 'Temporarily Suspended')
  on conflict (user_id) do update
    set status = 'Temporarily Suspended', updated_at = now();

  insert into public.penalty_records (user_id, actor_id, penalty_type, status, reason, notes, suspension_id, starts_at, expires_at, detail)
  values (p_user_id, v_uid, 'suspension', 'active', left(trim(p_reason), 500), left(coalesce(p_notes, ''), 2000),
    v_suspension.id, v_suspension.starts_at, v_suspension.expires_at,
    jsonb_build_object('action', 'set_suspension', 'minutes', p_minutes));

  perform public.notify_moderation_user(p_user_id, 'Account temporarily suspended',
    'Your account has been temporarily suspended. Reference: ' || v_suspension.reference_code);
  perform public.log_admin_activity('admin_set_suspension', p_user_id,
    jsonb_build_object('suspension_id', v_suspension.id, 'reference', v_suspension.reference_code,
      'minutes', p_minutes, 'reason', p_reason, 'notes', p_notes));
  return to_jsonb(v_suspension);
end;
$$;
revoke all on function public.admin_set_suspension(uuid, numeric, text, text) from public, anon;
grant execute on function public.admin_set_suspension(uuid, numeric, text, text) to authenticated;

create or replace function public.admin_adjust_suspension(
  p_suspension_id uuid,
  p_new_expires_at timestamptz,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_suspension public.account_suspensions%rowtype;
begin
  perform public.assert_admin('moderator');
  if length(coalesce(trim(p_reason), '')) < 3 then
    raise exception using errcode = '22023', message = 'REASON_REQUIRED';
  end if;
  select * into v_suspension from public.account_suspensions where id = p_suspension_id for update;
  if not found or v_suspension.status <> 'active' then
    raise exception using errcode = '22023', message = 'SUSPENSION_NOT_ACTIVE';
  end if;
  if p_new_expires_at is null or p_new_expires_at <= now() + interval '30 seconds'
     or p_new_expires_at > v_suspension.starts_at + interval '365 days' then
    raise exception using errcode = '22023', message = 'INVALID_NEW_EXPIRY';
  end if;
  update public.account_suspensions
  set expires_at = p_new_expires_at,
      duration_minutes = round((extract(epoch from (p_new_expires_at - starts_at)) / 60)::numeric, 2),
      supervisor_note = left(trim(p_reason), 2000)
  where id = p_suspension_id
  returning * into v_suspension;

  insert into public.penalty_records (user_id, actor_id, penalty_type, status, reason, suspension_id, starts_at, expires_at, detail)
  values (v_suspension.user_id, v_uid, 'suspension', 'active', left(trim(p_reason), 500), v_suspension.id,
    v_suspension.starts_at, v_suspension.expires_at,
    jsonb_build_object('action', 'adjust_suspension', 'reference', v_suspension.reference_code));

  perform public.notify_moderation_user(v_suspension.user_id, 'Suspension updated',
    'Your suspension end time was updated by a BATZILO Supervisor. Reference: ' || v_suspension.reference_code);
  perform public.log_admin_activity('admin_adjust_suspension', v_suspension.user_id,
    jsonb_build_object('suspension_id', v_suspension.id, 'reference', v_suspension.reference_code,
      'new_expires_at', p_new_expires_at, 'reason', p_reason));
  return to_jsonb(v_suspension);
end;
$$;
revoke all on function public.admin_adjust_suspension(uuid, timestamptz, text) from public, anon;
grant execute on function public.admin_adjust_suspension(uuid, timestamptz, text) to authenticated;

create or replace function public.admin_unsuspend_user(
  p_user_id uuid,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_mod public.account_moderation%rowtype;
begin
  perform public.assert_admin('moderator');
  if p_user_id is null then
    raise exception using errcode = '22023', message = 'INVALID_USER';
  end if;
  if length(coalesce(trim(p_reason), '')) < 3 then
    raise exception using errcode = '22023', message = 'REASON_REQUIRED';
  end if;
  select * into v_mod from public.account_moderation where user_id = p_user_id;
  if found and v_mod.status = 'Permanently Suspended' then
    raise exception using errcode = '42501', message = 'USER_PERMANENTLY_SUSPENDED';
  end if;
  if found and (v_mod.status = 'Deactivated' or v_mod.deactivated_at is not null) then
    raise exception using errcode = '42501', message = 'USER_DEACTIVATED';
  end if;
  update public.account_suspensions
  set status = 'revoked', revoked_at = now(), revoked_by = v_uid,
      supervisor_note = coalesce(supervisor_note, left(trim(p_reason), 500))
  where user_id = p_user_id and status = 'active';
  insert into public.account_moderation (user_id, status)
  values (p_user_id, 'Active')
  on conflict (user_id) do update
    set status = case when public.account_moderation.status = 'Permanently Suspended' then public.account_moderation.status
                      when public.account_moderation.status = 'Deactivated' then public.account_moderation.status
                      else 'Active' end,
        updated_at = now();
  insert into public.penalty_records (user_id, actor_id, penalty_type, status, reason, detail)
  values (p_user_id, v_uid, 'suspension', 'revoked', left(trim(p_reason), 500),
    jsonb_build_object('action', 'unsuspend'));
  perform public.notify_moderation_user(p_user_id, 'Account restriction lifted',
    'Your temporary suspension was lifted by a BATZILO Supervisor.');
  perform public.log_admin_activity('admin_unsuspend_user', p_user_id,
    jsonb_build_object('reason', p_reason));
  return jsonb_build_object('user_id', p_user_id, 'status', 'Active');
end;
$$;
revoke all on function public.admin_unsuspend_user(uuid, text) from public, anon;
grant execute on function public.admin_unsuspend_user(uuid, text) to authenticated;

create or replace function public.admin_set_permanent_ban(
  p_user_id uuid,
  p_reason text,
  p_category text default 'Severe or Repeated Violations',
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_row public.account_moderation%rowtype;
  v_ref text;
  v_label text;
begin
  perform public.assert_admin('admin');
  if p_user_id is null or not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception using errcode = '22023', message = 'USER_NOT_FOUND';
  end if;
  if length(coalesce(trim(p_reason), '')) < 3 then
    raise exception using errcode = '22023', message = 'REASON_REQUIRED';
  end if;
  v_label := coalesce(nullif(trim(p_category), ''), 'Severe or Repeated Violations');
  v_ref := 'BZ-PERM-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));

  update public.account_suspensions
  set status = 'revoked', revoked_at = now(), revoked_by = v_uid,
      supervisor_note = coalesce(supervisor_note, 'Superseded by permanent suspension')
  where user_id = p_user_id and status = 'active';

  insert into public.account_moderation (
    user_id, status, permanent_reference, permanent_reason, permanent_category,
    permanent_since, permanent_set_by, supervisor_note, deactivated_at, deactivated_by, deactivation_reason, updated_at
  ) values (
    p_user_id, 'Permanently Suspended', v_ref, left(trim(p_reason), 1000), left(v_label, 160),
    now(), v_uid, left(coalesce(p_notes, ''), 2000), null, null, null, now()
  )
  on conflict (user_id) do update
    set status = 'Permanently Suspended',
        permanent_reference = coalesce(nullif(public.account_moderation.permanent_reference, ''), excluded.permanent_reference),
        permanent_reason = excluded.permanent_reason,
        permanent_category = excluded.permanent_category,
        permanent_since = coalesce(public.account_moderation.permanent_since, excluded.permanent_since),
        permanent_set_by = v_uid,
        supervisor_note = excluded.supervisor_note,
        deactivated_at = null,
        deactivated_by = null,
        deactivation_reason = null,
        updated_at = now()
  returning * into v_row;

  insert into public.penalty_records (user_id, actor_id, penalty_type, status, reason, notes, detail)
  values (p_user_id, v_uid, 'permanent_suspension', 'active', left(trim(p_reason), 1000), left(coalesce(p_notes, ''), 2000),
    jsonb_build_object('reference', v_row.permanent_reference, 'category', v_label));

  perform public.notify_moderation_user(p_user_id, 'Account permanently suspended',
    'Your account has been permanently suspended. Reference: ' || coalesce(v_row.permanent_reference, v_ref));
  perform public.log_admin_activity('admin_set_permanent_ban', p_user_id,
    jsonb_build_object('reference', v_row.permanent_reference, 'reason', p_reason, 'category', v_label, 'notes', p_notes));
  return jsonb_build_object(
    'user_id', p_user_id, 'status', 'Permanently Suspended',
    'permanent_reference', v_row.permanent_reference,
    'permanent_reason', v_row.permanent_reason,
    'permanent_category', v_row.permanent_category,
    'permanent_since', v_row.permanent_since
  );
end;
$$;
revoke all on function public.admin_set_permanent_ban(uuid, text, text, text) from public, anon;
grant execute on function public.admin_set_permanent_ban(uuid, text, text, text) to authenticated;

create or replace function public.admin_set_deactivation(
  p_user_id uuid,
  p_deactivate boolean,
  p_reason text,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_mod public.account_moderation%rowtype;
  v_status text;
begin
  perform public.assert_admin('admin');
  if p_user_id is null or not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception using errcode = '22023', message = 'USER_NOT_FOUND';
  end if;
  if length(coalesce(trim(p_reason), '')) < 3 then
    raise exception using errcode = '22023', message = 'REASON_REQUIRED';
  end if;
  select * into v_mod from public.account_moderation where user_id = p_user_id;
  if found and v_mod.status = 'Permanently Suspended' then
    raise exception using errcode = '42501', message = 'USER_PERMANENTLY_SUSPENDED';
  end if;

  if coalesce(p_deactivate, true) then
    insert into public.account_moderation (user_id, status, deactivated_at, deactivated_by, deactivation_reason, supervisor_note)
    values (p_user_id, 'Deactivated', now(), v_uid, left(trim(p_reason), 1000), left(coalesce(p_notes, ''), 2000))
    on conflict (user_id) do update
      set status = 'Deactivated',
          deactivated_at = now(),
          deactivated_by = v_uid,
          deactivation_reason = excluded.deactivation_reason,
          supervisor_note = excluded.supervisor_note,
          updated_at = now();
    v_status := 'Deactivated';
    insert into public.penalty_records (user_id, actor_id, penalty_type, status, reason, notes, detail)
    values (p_user_id, v_uid, 'deactivation', 'active', left(trim(p_reason), 1000), left(coalesce(p_notes, ''), 2000),
      jsonb_build_object('action', 'deactivate'));
  else
    insert into public.account_moderation (user_id, status)
    values (p_user_id, 'Active')
    on conflict (user_id) do update
      set status = case
            when public.account_moderation.status = 'Permanently Suspended' then 'Permanently Suspended'
            when exists (select 1 from public.account_suspensions as s
              where s.user_id = p_user_id and s.status = 'active' and s.expires_at > now()) then 'Temporarily Suspended'
            else 'Active' end,
          deactivated_at = null,
          deactivated_by = null,
          deactivation_reason = null,
          supervisor_note = excluded.supervisor_note,
          updated_at = now();
    select status into v_status from public.account_moderation where user_id = p_user_id;
    insert into public.penalty_records (user_id, actor_id, penalty_type, status, reason, notes, detail)
    values (p_user_id, v_uid, 'reactivation', 'completed', left(trim(p_reason), 1000), left(coalesce(p_notes, ''), 2000),
      jsonb_build_object('action', 'reactivate', 'resulting_status', v_status));
    update public.penalty_records
    set status = 'completed', updated_at = now()
    where user_id = p_user_id and penalty_type = 'deactivation' and status = 'active';
  end if;

  perform public.notify_moderation_user(p_user_id,
    case when coalesce(p_deactivate, true) then 'Account deactivated' else 'Account reactivated' end,
    case when coalesce(p_deactivate, true)
      then 'Your BATZILO account has been deactivated by a Supervisor. Contact support if you believe this is an error.'
      else 'Your BATZILO account has been reactivated.' end);
  perform public.log_admin_activity(
    case when coalesce(p_deactivate, true) then 'admin_deactivate_user' else 'admin_reactivate_user' end,
    p_user_id,
    jsonb_build_object('reason', p_reason, 'notes', p_notes, 'resulting_status', v_status));
  return jsonb_build_object('user_id', p_user_id, 'status', v_status);
end;
$$;
revoke all on function public.admin_set_deactivation(uuid, boolean, text, text) from public, anon;
grant execute on function public.admin_set_deactivation(uuid, boolean, text, text) to authenticated;

create or replace function public.admin_set_account_restriction(
  p_user_id uuid,
  p_restriction_type text,
  p_is_active boolean,
  p_reason text,
  p_expires_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_row public.account_restrictions%rowtype;
begin
  perform public.assert_admin('moderator');
  if p_user_id is null or not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception using errcode = '22023', message = 'USER_NOT_FOUND';
  end if;
  if p_restriction_type not in ('login', 'chat', 'ai', 'match_requests', 'team_creation', 'scoring', 'profile_edit') then
    raise exception using errcode = '22023', message = 'INVALID_RESTRICTION_TYPE';
  end if;
  if length(coalesce(trim(p_reason), '')) < 3 then
    raise exception using errcode = '22023', message = 'REASON_REQUIRED';
  end if;
  if p_expires_at is not null and p_expires_at <= now() then
    raise exception using errcode = '22023', message = 'INVALID_EXPIRY';
  end if;

  update public.account_restrictions
  set is_active = false, updated_at = now()
  where user_id = p_user_id and restriction_type = p_restriction_type and is_active;

  if coalesce(p_is_active, true) then
    insert into public.account_restrictions (user_id, actor_id, restriction_type, is_active, reason, expires_at)
    values (p_user_id, v_uid, p_restriction_type, true, left(trim(p_reason), 500), p_expires_at)
    returning * into v_row;
  else
    select * into v_row from public.account_restrictions
    where user_id = p_user_id and restriction_type = p_restriction_type
    order by created_at desc limit 1;
  end if;

  insert into public.penalty_records (user_id, actor_id, penalty_type, status, reason, detail)
  values (p_user_id, v_uid, 'restriction', case when coalesce(p_is_active, true) then 'active' else 'revoked' end,
    left(trim(p_reason), 500),
    jsonb_build_object('restriction_type', p_restriction_type, 'is_active', coalesce(p_is_active, true), 'expires_at', p_expires_at));

  perform public.log_admin_activity(
    case when coalesce(p_is_active, true) then 'admin_restrict_account' else 'admin_unrestrict_account' end,
    p_user_id,
    jsonb_build_object('restriction_type', p_restriction_type, 'reason', p_reason, 'expires_at', p_expires_at));
  return to_jsonb(v_row);
end;
$$;
revoke all on function public.admin_set_account_restriction(uuid, text, boolean, text, timestamptz) from public, anon;
grant execute on function public.admin_set_account_restriction(uuid, text, boolean, text, timestamptz) to authenticated;

create or replace function public.admin_decide_appeal(
  p_appeal_id uuid,
  p_decision text,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_appeal public.suspension_appeals%rowtype;
  v_suspension public.account_suspensions%rowtype;
  v_decision text := coalesce(nullif(trim(p_decision), ''), '');
begin
  perform public.assert_admin('moderator');
  if v_decision not in ('approve', 'reject', 'under_review') then
    raise exception using errcode = '22023', message = 'INVALID_APPEAL_DECISION';
  end if;
  select * into v_appeal from public.suspension_appeals where id = p_appeal_id for update;
  if not found then
    raise exception using errcode = '22023', message = 'APPEAL_NOT_FOUND';
  end if;
  if v_appeal.status in ('Approved', 'Rejected') then
    raise exception using errcode = '22023', message = 'APPEAL_ALREADY_DECIDED';
  end if;
  select * into v_suspension from public.account_suspensions where id = v_appeal.suspension_id;

  if v_decision = 'under_review' then
    update public.suspension_appeals
    set status = 'Under Review', reviewed_by = v_uid,
        decision_note = coalesce(nullif(left(trim(coalesce(p_note, '')), 2000), ''), decision_note)
    where id = p_appeal_id
    returning * into v_appeal;
  elsif v_decision = 'approve' then
    update public.suspension_appeals
    set status = 'Approved', reviewed_at = now(), reviewed_by = v_uid,
        decision_note = left(coalesce(p_note, ''), 2000)
    where id = p_appeal_id
    returning * into v_appeal;
    update public.account_suspensions
    set status = 'revoked', revoked_at = now(), revoked_by = v_uid,
        supervisor_note = coalesce(supervisor_note, 'Revoked by approved appeal ' || v_appeal.reference_code)
    where id = v_appeal.suspension_id and status = 'active';
    update public.account_moderation
    set status = case
          when status = 'Permanently Suspended' then 'Permanently Suspended'
          when status = 'Deactivated' or deactivated_at is not null then 'Deactivated'
          else 'Active' end,
        updated_at = now()
    where user_id = v_appeal.user_id;
  else
    update public.suspension_appeals
    set status = 'Rejected', reviewed_at = now(), reviewed_by = v_uid,
        decision_note = left(coalesce(p_note, ''), 2000)
    where id = p_appeal_id
    returning * into v_appeal;
  end if;

  insert into public.penalty_records (user_id, actor_id, penalty_type, status, reason, notes, suspension_id, appeal_id, detail)
  values (v_appeal.user_id, v_uid, 'appeal_decision',
    case when v_decision = 'approve' then 'completed' when v_decision = 'reject' then 'active' else 'active' end,
    'Appeal ' || v_decision || ' for ' || v_appeal.reference_code,
    left(coalesce(p_note, ''), 2000), v_appeal.suspension_id, v_appeal.id,
    jsonb_build_object('decision', v_decision, 'appeal_status', v_appeal.status));

  perform public.notify_moderation_user(v_appeal.user_id, 'Appeal ' || v_appeal.status,
    'Your appeal ' || v_appeal.reference_code || ' is now: ' || v_appeal.status || '.');
  perform public.log_admin_activity('admin_decide_appeal', v_appeal.user_id,
    jsonb_build_object('appeal_id', v_appeal.id, 'reference', v_appeal.reference_code,
      'decision', v_decision, 'status', v_appeal.status, 'note', p_note));
  return to_jsonb(v_appeal);
end;
$$;
revoke all on function public.admin_decide_appeal(uuid, text, text) from public, anon;
grant execute on function public.admin_decide_appeal(uuid, text, text) to authenticated;

create or replace function public.admin_send_notification(
  p_user_id uuid,
  p_title text,
  p_body text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_row public.notifications%rowtype;
begin
  perform public.assert_admin('moderator');
  if p_user_id is null or not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception using errcode = '22023', message = 'USER_NOT_FOUND';
  end if;
  if length(coalesce(trim(p_title), '')) < 1 or length(coalesce(trim(p_body), '')) < 1 then
    raise exception using errcode = '22023', message = 'NOTIFICATION_CONTENT_REQUIRED';
  end if;
  insert into public.notifications (user_id, title, body)
  values (p_user_id, left(trim(p_title), 160), left(trim(p_body), 2000))
  returning * into v_row;
  perform public.log_admin_activity('admin_send_notification', p_user_id,
    jsonb_build_object('notification_id', v_row.id, 'title', v_row.title));
  return to_jsonb(v_row);
end;
$$;
revoke all on function public.admin_send_notification(uuid, text, text) from public, anon;
grant execute on function public.admin_send_notification(uuid, text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 15. Roles, settings, cooldowns and API-configuration metadata APIs.
-- ---------------------------------------------------------------------------
create or replace function public.admin_list_admins()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_items jsonb;
  v_legacy jsonb;
begin
  perform public.assert_admin('super_admin');
  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select a.user_id, a.role, a.is_active, a.created_at, a.updated_at,
           p.display_name, p.cricket_user_id, p.email
    from public.admin_users as a
    left join public.profiles as p on p.id = a.user_id
  ) as item;
  select coalesce(jsonb_agg(to_jsonb(item) order by item.email), '[]'::jsonb)
  into v_legacy
  from (select email from public.supervisor_emails) as item;
  return jsonb_build_object('admins', v_items, 'legacy_supervisor_emails', v_legacy);
end;
$$;
revoke all on function public.admin_list_admins() from public, anon;
grant execute on function public.admin_list_admins() to authenticated;

create or replace function public.admin_assign_admin_role(
  p_user_id uuid,
  p_role text,
  p_is_active boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_current text;
  v_super_count integer;
  v_row public.admin_users%rowtype;
begin
  perform public.assert_admin('super_admin');
  if p_user_id is null or p_role not in ('super_admin', 'admin', 'moderator', 'support_manager', 'read_only') then
    raise exception using errcode = '22023', message = 'INVALID_ADMIN_ROLE';
  end if;
  if not exists (select 1 from auth.users where id = p_user_id) then
    raise exception using errcode = '22023', message = 'USER_NOT_FOUND';
  end if;
  select role into v_current from public.admin_users where user_id = p_user_id;
  v_super_count := (select count(*)::integer from public.admin_users
    where role = 'super_admin' and is_active);
  if coalesce(v_current, '') = 'super_admin' and v_super_count <= 1
     and (p_role <> 'super_admin' or not coalesce(p_is_active, true)) then
    raise exception using errcode = '22023', message = 'LAST_SUPER_ADMIN_REQUIRED';
  end if;
  insert into public.admin_users (user_id, role, is_active, created_by)
  values (p_user_id, p_role, coalesce(p_is_active, true), v_uid)
  on conflict (user_id) do update
    set role = excluded.role, is_active = excluded.is_active, updated_at = now()
  returning * into v_row;
  perform public.log_admin_activity('admin_assign_role', p_user_id,
    jsonb_build_object('role', p_role, 'is_active', coalesce(p_is_active, true), 'previous_role', v_current));
  return to_jsonb(v_row);
end;
$$;
revoke all on function public.admin_assign_admin_role(uuid, text, boolean) from public, anon;
grant execute on function public.admin_assign_admin_role(uuid, text, boolean) to authenticated;

create or replace function public.admin_list_cooldown_settings()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  select coalesce(jsonb_agg(to_jsonb(item) order by item.key), '[]'::jsonb)
  into v_items
  from (select key, label, description, duration_seconds, limit_count, enabled, updated_by, updated_at
    from public.cooldown_settings) as item;
  return jsonb_build_object('settings', v_items);
end;
$$;
revoke all on function public.admin_list_cooldown_settings() from public, anon;
grant execute on function public.admin_list_cooldown_settings() to authenticated;

create or replace function public.admin_update_cooldown_setting(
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
  v_uid uuid := auth.uid();
  v_row public.cooldown_settings%rowtype;
begin
  perform public.assert_admin('super_admin');
  update public.cooldown_settings
  set duration_seconds = coalesce(p_duration_seconds, duration_seconds),
      limit_count = p_limit_count,
      enabled = coalesce(p_enabled, true),
      updated_by = v_uid,
      updated_at = now()
  where key = p_key
  returning * into v_row;
  if not found then
    raise exception using errcode = '22023', message = 'COOLDOWN_NOT_FOUND';
  end if;
  perform public.log_admin_activity('admin_update_cooldown_setting', null,
    jsonb_build_object('key', p_key, 'duration_seconds', v_row.duration_seconds,
      'limit_count', v_row.limit_count, 'enabled', v_row.enabled));
  return to_jsonb(v_row);
end;
$$;
revoke all on function public.admin_update_cooldown_setting(text, bigint, integer, boolean) from public, anon;
grant execute on function public.admin_update_cooldown_setting(text, bigint, integer, boolean) to authenticated;

create or replace function public.admin_list_system_settings()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_items jsonb;
begin
  perform public.assert_admin('read_only');
  select coalesce(jsonb_agg(to_jsonb(item) order by item.key), '[]'::jsonb)
  into v_items
  from (
    select key, label, description, is_secret, updated_by, updated_at,
           case when is_secret
             then jsonb_build_object(
               'managed_via', coalesce(s.value ->> 'managed_via', 'server_env'),
               'enabled', (s.value ->> 'enabled')::boolean,
               'masked_hint', s.value ->> 'masked_hint',
               'configured', (s.value ->> 'configured')::boolean)
             else s.value end as value
    from public.system_settings as s
  ) as item;
  return jsonb_build_object('settings', v_items);
end;
$$;
revoke all on function public.admin_list_system_settings() from public, anon;
grant execute on function public.admin_list_system_settings() to authenticated;

create or replace function public.admin_get_api_config()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_items jsonb;
begin
  perform public.assert_admin('super_admin');
  select coalesce(jsonb_agg(to_jsonb(item) order by item.key), '[]'::jsonb)
  into v_items
  from (
    select key as provider, label, description,
           coalesce((value ->> 'enabled')::boolean, false) as enabled,
           value ->> 'masked_hint' as masked_hint,
           (value ->> 'configured')::boolean as configured,
           coalesce(value ->> 'managed_via', 'server_env') as managed_via,
           updated_at
    from public.system_settings
    where key in ('gemini_api', 'smtp', 'supabase')
  ) as item;
  return jsonb_build_object(
    'providers', v_items,
    'note', 'Credentials are stored only in Supabase Edge Function server secrets. This panel stores an enabled flag and an optional masked hint (last characters) — never a full API key.'
  );
end;
$$;
revoke all on function public.admin_get_api_config() from public, anon;
grant execute on function public.admin_get_api_config() to authenticated;

create or replace function public.admin_set_api_integration(
  p_provider text,
  p_enabled boolean,
  p_masked_hint text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_row public.system_settings%rowtype;
begin
  perform public.assert_admin('super_admin');
  if p_provider not in ('gemini_api', 'smtp', 'supabase') then
    raise exception using errcode = '22023', message = 'INVALID_API_PROVIDER';
  end if;
  if coalesce(trim(p_masked_hint), '') <> '' and length(trim(p_masked_hint)) > 16 then
    raise exception using errcode = '22023', message = 'MASKED_HINT_TOO_LONG';
  end if;
  update public.system_settings
  set value = jsonb_build_object(
        'managed_via', 'server_env',
        'enabled', coalesce(p_enabled, false),
        'masked_hint', nullif(left(trim(coalesce(p_masked_hint, '')), 16), ''),
        'configured', value -> 'configured'),
      updated_by = v_uid,
      updated_at = now()
  where key = p_provider
  returning * into v_row;
  if not found then
    raise exception using errcode = '22023', message = 'PROVIDER_NOT_FOUND';
  end if;
  perform public.log_admin_activity('admin_set_api_integration', null,
    jsonb_build_object('provider', p_provider, 'enabled', coalesce(p_enabled, false)));
  return jsonb_build_object('provider', v_row.key, 'enabled', v_row.value ->> 'enabled',
    'masked_hint', v_row.value ->> 'masked_hint', 'managed_via', 'server_env');
end;
$$;
revoke all on function public.admin_set_api_integration(text, boolean, text) from public, anon;
grant execute on function public.admin_set_api_integration(text, boolean, text) to authenticated;

create or replace function public.admin_set_system_setting(
  p_key text,
  p_value jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_row public.system_settings%rowtype;
begin
  perform public.assert_admin('super_admin');
  if p_value is not null and p_value::text ilike '%api_key%'
     or p_value::text ilike '%secret%'
     or p_value::text ilike '%password%' then
    raise exception using errcode = '22023', message = 'SECRET_STORAGE_FORBIDDEN';
  end if;
  update public.system_settings
  set value = coalesce(p_value, 'null'::jsonb), updated_by = v_uid, updated_at = now()
  where key = p_key
  returning * into v_row;
  if not found then
    raise exception using errcode = '22023', message = 'SETTING_NOT_FOUND';
  end if;
  perform public.log_admin_activity('admin_set_system_setting', null,
    jsonb_build_object('key', p_key));
  return jsonb_build_object('key', v_row.key, 'label', v_row.label, 'value',
    case when v_row.is_secret then null else v_row.value end, 'is_secret', v_row.is_secret);
end;
$$;
revoke all on function public.admin_set_system_setting(text, jsonb) from public, anon;
grant execute on function public.admin_set_system_setting(text, jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
