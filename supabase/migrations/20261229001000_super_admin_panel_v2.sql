-- =====================================================================
-- BATZILO Super Admin Panel v2 - additive, idempotent migration
-- Adds the 7-role section permission engine, widens constraints for
-- live support, and adds real detail/notification/support RPCs.
-- No table/row is deleted; only additive columns, tables and functions.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Schema additions (additive only)
-- ---------------------------------------------------------------------
alter table public.admin_users add column if not exists note text;

alter table public.support_tickets add column if not exists message text;
alter table public.support_tickets add column if not exists assigned_admin_id uuid references auth.users(id) on delete set null;
alter table public.support_tickets add column if not exists resolution_note text;
alter table public.support_tickets add column if not exists resolved_at timestamptz;
alter table public.support_tickets add column if not exists resolved_by uuid references auth.users(id) on delete set null;

alter table public.notifications add column if not exists payload jsonb not null default '{}'::jsonb;

create index if not exists support_tickets_assigned_idx on public.support_tickets(assigned_to, status);
create index if not exists support_tickets_assigned_admin_idx on public.support_tickets(assigned_admin_id);
create index if not exists notifications_user_unread_idx on public.notifications(user_id, read_at) where read_at is null;

-- Widen admin_users.role check to the seven roles (plus legacy aliases).
do $$
declare
  r record;
begin
  for r in
    select conname from pg_constraint
    where conrelid = 'public.admin_users'::regclass and contype = 'c'
      and pg_get_constraintdef(oid) ilike '%role%'
  loop
    execute format('alter table public.admin_users drop constraint %I', r.conname);
  end loop;
end $$;

alter table public.admin_users
  add constraint admin_users_role_check_v2 check (
    role in (
      'super_admin', 'operations_manager', 'admin', 'moderator',
      'support_manager', 'support_agent', 'finance_monitor',
      'audit_monitor', 'read_only'
    )
  );

-- Widen support_tickets.status / priority checks for live support states.
do $$
declare
  r record;
begin
  for r in
    select conname, pg_get_constraintdef(oid) as def from pg_constraint
    where conrelid = 'public.support_tickets'::regclass and contype = 'c'
  loop
    if r.def ilike '%status%' and r.def ilike '%open%' then
      execute format('alter table public.support_tickets drop constraint %I', r.conname);
    elsif r.def ilike '%priority%' then
      execute format('alter table public.support_tickets drop constraint %I', r.conname);
    end if;
  end loop;
end $$;

alter table public.support_tickets
  add constraint support_tickets_status_check_v2 check (
    status in ('open', 'in_review', 'waiting_for_user', 'resolved', 'closed')
  );
alter table public.support_tickets
  add constraint support_tickets_priority_check_v2 check (
    priority in ('low', 'medium', 'normal', 'high', 'urgent')
  );

-- ---------------------------------------------------------------------
-- 2. New tables: section permissions, support agent presence
-- ---------------------------------------------------------------------
create table if not exists public.admin_role_permissions (
  role_key text not null check (role_key in (
    'super_admin', 'operations_manager', 'moderator', 'support_manager',
    'support_agent', 'finance_monitor', 'audit_monitor'
  )),
  section text not null check (section in (
    'dashboard', 'submissions', 'reports', 'teams', 'users', 'appeals',
    'suspensions', 'warnings', 'restrictions', 'support', 'notifications',
    'audit', 'admins', 'settings', 'security'
  )),
  level smallint not null default 0 check (level between 0 and 2),
  updated_at timestamptz not null default now(),
  primary key (role_key, section)
);

create table if not exists public.support_agent_presence (
  user_id uuid primary key references auth.users(id) on delete cascade,
  status text not null default 'offline' check (status in ('available', 'busy', 'away', 'offline')),
  updated_at timestamptz not null default now()
);

alter table public.admin_role_permissions enable row level security;
alter table public.support_agent_presence enable row level security;

revoke all on table public.admin_role_permissions from public, anon, authenticated;
grant select on table public.admin_role_permissions to authenticated;
drop policy if exists admin_role_permissions_read on public.admin_role_permissions;
create policy admin_role_permissions_read on public.admin_role_permissions
  for select to authenticated using (public.admin_role(auth.uid()) is not null);

revoke all on table public.support_agent_presence from public, anon, authenticated;
grant select on table public.support_agent_presence to authenticated;
drop policy if exists support_agent_presence_read on public.support_agent_presence;
create policy support_agent_presence_read on public.support_agent_presence
  for select to authenticated using (public.admin_role(auth.uid()) is not null);

-- Internal notes must only be reachable through section-gated RPCs.
revoke all on table public.support_internal_notes from public, anon, authenticated;
drop policy if exists support_internal_notes_admin on public.support_internal_notes;

-- Support agent limit setting (idempotent; 05000 already inserts it).
insert into public.system_settings (key, label, description, value, is_secret)
values ('max_support_agents', 'Max Support Agents', 'Maximum active support agents/managers', '3'::jsonb, false)
on conflict (key) do nothing;

-- ---------------------------------------------------------------------
-- Canonical role/section matrix (105 rows: 7 roles x 15 sections)
-- ---------------------------------------------------------------------
insert into public.admin_role_permissions (role_key, section, level) values
  ('super_admin', 'dashboard', 2),
  ('super_admin', 'submissions', 2),
  ('super_admin', 'reports', 2),
  ('super_admin', 'teams', 2),
  ('super_admin', 'users', 2),
  ('super_admin', 'appeals', 2),
  ('super_admin', 'suspensions', 2),
  ('super_admin', 'warnings', 2),
  ('super_admin', 'restrictions', 2),
  ('super_admin', 'support', 2),
  ('super_admin', 'notifications', 2),
  ('super_admin', 'audit', 2),
  ('super_admin', 'admins', 2),
  ('super_admin', 'settings', 2),
  ('super_admin', 'security', 2),
  ('operations_manager', 'dashboard', 2),
  ('operations_manager', 'submissions', 2),
  ('operations_manager', 'reports', 1),
  ('operations_manager', 'teams', 2),
  ('operations_manager', 'users', 2),
  ('operations_manager', 'appeals', 0),
  ('operations_manager', 'suspensions', 0),
  ('operations_manager', 'warnings', 0),
  ('operations_manager', 'restrictions', 0),
  ('operations_manager', 'support', 1),
  ('operations_manager', 'notifications', 1),
  ('operations_manager', 'audit', 1),
  ('operations_manager', 'admins', 0),
  ('operations_manager', 'settings', 0),
  ('operations_manager', 'security', 0),
  ('moderator', 'dashboard', 1),
  ('moderator', 'submissions', 0),
  ('moderator', 'reports', 2),
  ('moderator', 'teams', 1),
  ('moderator', 'users', 1),
  ('moderator', 'appeals', 2),
  ('moderator', 'suspensions', 2),
  ('moderator', 'warnings', 2),
  ('moderator', 'restrictions', 2),
  ('moderator', 'support', 0),
  ('moderator', 'notifications', 1),
  ('moderator', 'audit', 0),
  ('moderator', 'admins', 0),
  ('moderator', 'settings', 0),
  ('moderator', 'security', 0),
  ('support_manager', 'dashboard', 1),
  ('support_manager', 'submissions', 1),
  ('support_manager', 'reports', 0),
  ('support_manager', 'teams', 1),
  ('support_manager', 'users', 1),
  ('support_manager', 'appeals', 0),
  ('support_manager', 'suspensions', 0),
  ('support_manager', 'warnings', 0),
  ('support_manager', 'restrictions', 0),
  ('support_manager', 'support', 2),
  ('support_manager', 'notifications', 1),
  ('support_manager', 'audit', 0),
  ('support_manager', 'admins', 0),
  ('support_manager', 'settings', 0),
  ('support_manager', 'security', 0),
  ('support_agent', 'dashboard', 1),
  ('support_agent', 'submissions', 0),
  ('support_agent', 'reports', 0),
  ('support_agent', 'teams', 0),
  ('support_agent', 'users', 0),
  ('support_agent', 'appeals', 0),
  ('support_agent', 'suspensions', 0),
  ('support_agent', 'warnings', 0),
  ('support_agent', 'restrictions', 0),
  ('support_agent', 'support', 2),
  ('support_agent', 'notifications', 1),
  ('support_agent', 'audit', 0),
  ('support_agent', 'admins', 0),
  ('support_agent', 'settings', 0),
  ('support_agent', 'security', 0),
  ('finance_monitor', 'dashboard', 1),
  ('finance_monitor', 'submissions', 0),
  ('finance_monitor', 'reports', 1),
  ('finance_monitor', 'teams', 1),
  ('finance_monitor', 'users', 1),
  ('finance_monitor', 'appeals', 0),
  ('finance_monitor', 'suspensions', 0),
  ('finance_monitor', 'warnings', 0),
  ('finance_monitor', 'restrictions', 0),
  ('finance_monitor', 'support', 0),
  ('finance_monitor', 'notifications', 0),
  ('finance_monitor', 'audit', 1),
  ('finance_monitor', 'admins', 0),
  ('finance_monitor', 'settings', 0),
  ('finance_monitor', 'security', 0),
  ('audit_monitor', 'dashboard', 1),
  ('audit_monitor', 'submissions', 1),
  ('audit_monitor', 'reports', 1),
  ('audit_monitor', 'teams', 1),
  ('audit_monitor', 'users', 1),
  ('audit_monitor', 'appeals', 1),
  ('audit_monitor', 'suspensions', 1),
  ('audit_monitor', 'warnings', 1),
  ('audit_monitor', 'restrictions', 1),
  ('audit_monitor', 'support', 1),
  ('audit_monitor', 'notifications', 0),
  ('audit_monitor', 'audit', 1),
  ('audit_monitor', 'admins', 0),
  ('audit_monitor', 'settings', 0),
  ('audit_monitor', 'security', 0)
on conflict (role_key, section) do update set level = excluded.level, updated_at = now();

-- ---------------------------------------------------------------------
-- 3. Role + section permission engine (seven roles, one Super Admin)
-- ---------------------------------------------------------------------
create or replace function public.admin_canonical_role(p_role text)
returns text
language sql
immutable
as $$
  select case p_role
    when 'admin' then 'operations_manager'
    when 'read_only' then 'audit_monitor'
    when 'operations_manager' then 'operations_manager'
    when 'audit_monitor' then 'audit_monitor'
    when 'finance_monitor' then 'finance_monitor'
    when 'support_agent' then 'support_agent'
    when 'support_manager' then 'support_manager'
    when 'moderator' then 'moderator'
    when 'super_admin' then 'super_admin'
    else p_role
  end;
$$;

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
  if v_role is not null then
    return public.admin_canonical_role(v_role);
  end if;
  -- Legacy fallback: the supervisor allowlist is email-based and applies to
  -- the signed-in caller only.
  if v_uid = auth.uid() and public.is_supervisor() then
    return 'super_admin';
  end if;
  return null;
end;
$$;

create or replace function public.admin_role_rank(p_role text)
returns integer
language sql
immutable
as $$
  select case public.admin_canonical_role(p_role)
    when 'read_only' then 1
    when 'audit_monitor' then 1
    when 'finance_monitor' then 1
    when 'support_agent' then 2
    when 'support_manager' then 2
    when 'moderator' then 3
    when 'admin' then 4
    when 'operations_manager' then 4
    when 'super_admin' then 5
    else 0
  end;
$$;

create or replace function public.admin_role_label(p_role text)
returns text
language sql
immutable
as $$
  select case public.admin_canonical_role(p_role)
    when 'super_admin' then 'Super Admin'
    when 'operations_manager' then 'Operations Manager'
    when 'moderator' then 'Moderator'
    when 'support_manager' then 'Support Manager'
    when 'support_agent' then 'Customer Support Agent'
    when 'finance_monitor' then 'Finance / Monitoring Admin'
    when 'audit_monitor' then 'Monitoring / Audit Admin'
    else coalesce(p_role, 'Unknown')
  end;
$$;

create or replace function public.admin_section_level(p_role text, p_section text)
returns integer
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.admin_canonical_role(p_role);
  v_level integer;
begin
  if v_role is null or v_role not in (
    'super_admin', 'operations_manager', 'moderator', 'support_manager',
    'support_agent', 'finance_monitor', 'audit_monitor'
  ) then
    return 0;
  end if;
  if v_role = 'super_admin' then return 2; end if;
  select level into v_level
  from public.admin_role_permissions
  where role_key = v_role and section = p_section;
  return coalesce(v_level, 0);
end;
$$;

create or replace function public.admin_is_support_lead(p_role text)
returns boolean
language sql
immutable
as $$
  select public.admin_canonical_role(p_role) in ('support_manager', 'operations_manager', 'super_admin');
$$;

create or replace function public.admin_support_agent_limit()
returns integer
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_value jsonb;
  v_limit integer := 3;
begin
  select value into v_value from public.system_settings where key = 'max_support_agents';
  if v_value is not null then
    begin
      v_limit := (v_value #>> '{}')::integer;
    exception when others then
      v_limit := 3;
    end;
  end if;
  if v_limit is null or v_limit < 1 then v_limit := 3; end if;
  return v_limit;
end;
$$;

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

create or replace function public.assert_admin_section(p_section text, p_level integer default 1)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.admin_role(auth.uid());
  v_level integer;
begin
  if v_role is null then
    raise exception using errcode = '42501', message = 'ADMIN_REQUIRED';
  end if;
  v_level := public.admin_section_level(v_role, p_section);
  if v_level <= 0 then
    raise exception using errcode = '42501', message = 'ADMIN_SECTION_FORBIDDEN:' || coalesce(p_section, '');
  end if;
  if v_level < coalesce(p_level, 1) then
    raise exception using errcode = '42501', message = 'ADMIN_WRITE_FORBIDDEN:' || coalesce(p_section, '');
  end if;
  return v_role;
end;
$$;

create or replace function public.assert_admin_any_section(p_sections text[], p_level integer default 1)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.admin_role(auth.uid());
  v_section text;
  v_level integer;
  v_any_read boolean := false;
begin
  if v_role is null then
    raise exception using errcode = '42501', message = 'ADMIN_REQUIRED';
  end if;
  if p_sections is null or array_length(p_sections, 1) is null then
    raise exception using errcode = '42501', message = 'ADMIN_SECTION_FORBIDDEN';
  end if;
  foreach v_section in array p_sections loop
    v_level := public.admin_section_level(v_role, v_section);
    if v_level >= coalesce(p_level, 1) then
      return v_role;
    end if;
    if v_level > 0 then v_any_read := true; end if;
  end loop;
  if v_any_read then
    raise exception using errcode = '42501', message = 'ADMIN_WRITE_FORBIDDEN';
  end if;
  raise exception using errcode = '42501', message = 'ADMIN_SECTION_FORBIDDEN';
end;
$$;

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
  v_raw text;
  v_email text;
  v_profile_email text;
  v_name text;
  v_perms jsonb := '{}'::jsonb;
  v_unread integer := 0;
begin
  if v_uid is null then
    return jsonb_build_object('authenticated', false, 'is_admin', false);
  end if;
  v_email := coalesce(auth.jwt() ->> 'email', '');
  select p.display_name, p.email into v_name, v_profile_email from public.profiles as p where p.id = v_uid;
  v_email := coalesce(nullif(v_email, ''), v_profile_email, 'admin@batzilo.local');
  v_name := coalesce(nullif(v_name, ''), split_part(v_email, '@', 1));
  v_role := public.admin_role(v_uid);
  if v_role is null then
    return jsonb_build_object(
      'authenticated', true, 'is_admin', false, 'role', null, 'role_key', null,
      'role_label', null, 'email', v_email, 'display_name', v_name,
      'permissions', '{}'::jsonb, 'unread_count', 0
    );
  end if;
  select role into v_raw from public.admin_users where user_id = v_uid and is_active;
  select coalesce(jsonb_object_agg(section, level), '{}'::jsonb) into v_perms
  from public.admin_role_permissions where role_key = v_role;
  if v_role = 'super_admin' then
    v_perms := v_perms || jsonb_build_object(
      'dashboard', 2, 'submissions', 2, 'reports', 2, 'teams', 2, 'users', 2,
      'appeals', 2, 'suspensions', 2, 'warnings', 2, 'restrictions', 2, 'support', 2,
      'notifications', 2, 'audit', 2, 'admins', 2, 'settings', 2, 'security', 2
    );
  end if;
  select count(*)::integer into v_unread
  from public.notifications where user_id = v_uid and read_at is null;
  return jsonb_build_object(
    'authenticated', true,
    'is_admin', true,
    'role', v_role,
    'role_key', v_role,
    'role_label', public.admin_role_label(v_role),
    'legacy_role', v_raw,
    'legacy_supervisor', public.is_supervisor(),
    'email', v_email,
    'display_name', v_name,
    'permissions', v_perms,
    'unread_count', v_unread
  );
end;
$$;

-- ---------------------------------------------------------------------
-- 4a. Legacy read/list RPCs re-issued with section-level gating
--     (bodies preserved from 20261226001000_admin_panel_backend.sql)
-- ---------------------------------------------------------------------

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

  perform public.assert_admin_section('dashboard', 1);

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

  perform public.assert_admin_section('submissions', 1);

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

  perform public.assert_admin_section('submissions', 1);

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

  perform public.assert_admin_section('reports', 1);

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

  perform public.assert_admin_section('teams', 1);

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

  perform public.assert_admin_section('users', 1);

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

  perform public.assert_admin_section('users', 1);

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

  perform public.assert_admin_section('appeals', 1);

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

  perform public.assert_admin_section('suspensions', 1);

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

  perform public.assert_admin_section('warnings', 1);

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

  perform public.assert_admin_section('warnings', 1);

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

  perform public.assert_admin_section('restrictions', 1);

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

  perform public.assert_admin_section('audit', 1);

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

  perform public.assert_admin_section('settings', 1);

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

  perform public.assert_admin_section('settings', 1);

  select coalesce(jsonb_agg(to_jsonb(item) order by item.key), '[]'::jsonb)

  into v_items

  from (select key, label, description, duration_seconds, limit_count, enabled, updated_by, updated_at

    from public.cooldown_settings) as item;

  return jsonb_build_object('settings', v_items);

end;

$$;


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

  perform public.assert_admin_section('settings', 2);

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

    'note', 'Credentials are stored only in Supabase Edge Function server secrets. This panel stores an enabled flag and an optional masked hint (last characters) ΓÇö never a full API key.'

  );

end;

$$;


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

  perform public.assert_admin_section('notifications', 1);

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


-- ---------------------------------------------------------------------
-- 4b. Legacy mutation RPCs re-issued with section-level gating
-- ---------------------------------------------------------------------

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

  perform public.assert_admin_section('submissions', 2);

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

  perform public.assert_admin_section('teams', 2);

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

  perform public.assert_admin_any_section(array['users', 'warnings', 'reports'], 2);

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

  perform public.assert_admin_any_section(array['users', 'suspensions'], 2);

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

  perform public.assert_admin_any_section(array['suspensions', 'users'], 2);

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

  perform public.assert_admin_any_section(array['users', 'suspensions', 'appeals'], 2);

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

  perform public.assert_admin_section('users', 2);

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

  perform public.assert_admin_section('users', 2);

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

  perform public.assert_admin_any_section(array['restrictions', 'users'], 2);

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

  perform public.assert_admin_section('appeals', 2);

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

  perform public.assert_admin_any_section(array['notifications', 'users', 'support'], 2);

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

  perform public.assert_admin_section('settings', 2);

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

  perform public.assert_admin_section('settings', 2);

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

  perform public.assert_admin_section('settings', 2);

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


-- ---------------------------------------------------------------------
-- 4. Admins & roles RPCs
-- ---------------------------------------------------------------------
create or replace function public.admin_list_admins()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.assert_admin_section('admins', 1);
  v_items jsonb;
  v_legacy jsonb;
  v_super_count integer;
begin
  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select a.user_id,
           public.admin_canonical_role(a.role) as role,
           a.role as legacy_role,
           public.admin_role_label(a.role) as role_label,
           a.is_active, a.note, a.created_by, a.created_at, a.updated_at,
           p.display_name, p.cricket_user_id, p.email,
           coalesce((select jsonb_object_agg(per.section, per.level)
                     from public.admin_role_permissions as per
                     where per.role_key = public.admin_canonical_role(a.role)), '{}'::jsonb) as permissions
    from public.admin_users as a
    left join public.profiles as p on p.id = a.user_id
  ) as item;

  select coalesce(jsonb_agg(to_jsonb(item) order by item.email), '[]'::jsonb)
  into v_legacy
  from (select email from public.supervisor_emails) as item;

  select count(*)::integer into v_super_count
  from public.admin_users
  where is_active and public.admin_canonical_role(role) = 'super_admin';

  return jsonb_build_object(
    'admins', v_items,
    'legacy_supervisor_emails', v_legacy,
    'meta', jsonb_build_object(
      'active_super_admins', v_super_count,
      'single_super_admin_ok', v_super_count = 1,
      'support_agent_limit', public.admin_support_agent_limit(),
      'active_support_agents', (
        select count(*)::integer from public.admin_users
        where is_active and public.admin_canonical_role(role) in ('support_agent', 'support_manager')
      ),
      'caller_role', v_role
    )
  );
end;
$$;

create or replace function public.admin_get_role_permissions()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.assert_admin_section('admins', 1);
  v_sections jsonb;
  v_roles jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'label', s.label, 'group', s.grp) order by s.ord), '[]'::jsonb)
  into v_sections
  from (values
    ('dashboard', 'Dashboard', 'Overview', 1),
    ('submissions', 'Form Submissions', 'Review', 2),
    ('reports', 'Reports', 'Moderation', 3),
    ('teams', 'Teams', 'Moderation', 4),
    ('users', 'Users', 'Moderation', 5),
    ('appeals', 'Appeals', 'Moderation', 6),
    ('suspensions', 'Suspensions', 'Moderation', 7),
    ('warnings', 'Warnings & Penalties', 'Moderation', 8),
    ('restrictions', 'Restrictions', 'Moderation', 9),
    ('support', 'Support Tickets', 'Support', 10),
    ('notifications', 'Notifications', 'Support', 11),
    ('audit', 'Audit Logs', 'System', 12),
    ('admins', 'Admins & Roles', 'System', 13),
    ('settings', 'System Settings', 'System', 14),
    ('security', 'Security & Backend', 'System', 15)
  ) as s(id, label, grp, ord);

  select coalesce(jsonb_agg(jsonb_build_object(
      'role_key', r.role_key,
      'label', public.admin_role_label(r.role_key),
      'rank', public.admin_role_rank(r.role_key),
      'description', r.description,
      'permissions', coalesce((
        select jsonb_object_agg(per.section, per.level)
        from public.admin_role_permissions as per where per.role_key = r.role_key
      ), '{}'::jsonb)
    ) order by r.ord), '[]'::jsonb)
  into v_roles
  from (values
    ('super_admin', 'Full access to every section. Exactly one account holds this role.', 1),
    ('operations_manager', 'Dashboard, submissions, teams and users. Read-only on reports, support, notifications and audit.', 2),
    ('moderator', 'Reports, appeals, suspensions, warnings and restrictions. Read-only on teams, users and notifications.', 3),
    ('support_manager', 'All support tickets, live queue, assignment and escalation. Read-only elsewhere.', 4),
    ('support_agent', 'Assigned support tickets only. No moderation or settings access.', 5),
    ('finance_monitor', 'Read-only analytics, reports, teams, users and audit. No write actions anywhere.', 6),
    ('audit_monitor', 'Read-only audit logs and moderation history. Cannot edit or delete.', 7)
  ) as r(role_key, description, ord);

  return jsonb_build_object('sections', v_sections, 'roles', v_roles);
end;
$$;

create or replace function public.admin_find_user_by_email(p_email text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.assert_admin_section('admins', 2);
  v_email text := lower(trim(coalesce(p_email, '')));
  v_profile jsonb;
begin
  if v_email = '' then
    raise exception using errcode = '22023', message = 'EMAIL_REQUIRED';
  end if;
  select to_jsonb(x) into v_profile
  from (
    select p.id, p.display_name, p.email, p.cricket_user_id
    from public.profiles as p
    where lower(p.email) = v_email or lower(p.cricket_user_id) = v_email
    order by p.created_at asc
    limit 1
  ) as x;
  if v_profile is null then
    raise exception using errcode = 'P0002', message = 'USER_NOT_FOUND';
  end if;
  return jsonb_build_object('profile', v_profile);
end;
$$;

create or replace function public.admin_assign_admin_role(
  p_user_id uuid,
  p_role text default 'support_agent',
  p_active boolean default true,
  p_reason text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_caller text := public.assert_admin_section('admins', 2);
  v_target public.admin_users%rowtype;
  v_canon text := public.admin_canonical_role(coalesce(nullif(trim(p_role), ''), 'support_agent'));
  v_active boolean := coalesce(p_active, true);
  v_super_count integer;
  v_support_count integer;
  v_limit integer := public.admin_support_agent_limit();
  v_was_active_super boolean := false;
  v_label text;
begin
  if p_user_id is null then
    raise exception using errcode = '22023', message = 'USER_NOT_FOUND';
  end if;
  if v_canon not in (
    'super_admin', 'operations_manager', 'moderator', 'support_manager',
    'support_agent', 'finance_monitor', 'audit_monitor'
  ) then
    raise exception using errcode = '22023', message = 'INVALID_ADMIN_ROLE';
  end if;
  if not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception using errcode = '22023', message = 'USER_NOT_FOUND';
  end if;
  if length(trim(coalesce(p_reason, ''))) < 3 then
    raise exception using errcode = '22023', message = 'REASON_REQUIRED';
  end if;
  v_label := public.admin_role_label(v_canon);

  select * into v_target from public.admin_users where user_id = p_user_id for update;
  v_was_active_super := found and v_target.is_active
    and public.admin_canonical_role(v_target.role) = 'super_admin';

  select count(*)::integer into v_super_count
  from public.admin_users
  where public.admin_canonical_role(role) = 'super_admin' and is_active and user_id <> p_user_id;

  if v_canon = 'super_admin' and v_active and v_super_count >= 1 then
    raise exception using errcode = '23514', message = 'SINGLE_SUPER_ADMIN_ONLY';
  end if;
  if v_was_active_super and (v_canon <> 'super_admin' or not v_active) and v_super_count < 1 then
    raise exception using errcode = '23514', message = 'SINGLE_SUPER_ADMIN_ONLY';
  end if;

  if v_canon in ('support_agent', 'support_manager') and v_active then
    select count(*)::integer into v_support_count
    from public.admin_users
    where is_active and user_id <> p_user_id
      and public.admin_canonical_role(role) in ('support_agent', 'support_manager');
    if v_support_count >= v_limit then
      raise exception using errcode = '23514', message = 'SUPPORT_AGENT_LIMIT_REACHED';
    end if;
  end if;

  insert into public.admin_users (user_id, role, is_active, created_by, note)
  values (p_user_id, v_canon, v_active, v_uid, left(trim(coalesce(p_reason, '')), 500))
  on conflict (user_id) do update
    set role = excluded.role,
        is_active = excluded.is_active,
        note = excluded.note,
        updated_at = now()
  returning * into v_target;

  insert into public.notifications (user_id, title, body, payload)
  values (
    p_user_id,
    'Admin access updated',
    case when v_target.is_active
      then 'Your BATZILO admin role is now ' || v_label || '.'
      else 'Your BATZILO admin access has been deactivated.' end,
    jsonb_build_object('kind', 'admin_role', 'role', v_target.role, 'is_active', v_target.is_active)
  );

  perform public.log_admin_activity(
    case when v_target.is_active then 'admin_role_assigned' else 'admin_role_deactivated' end,
    v_target.user_id,
    jsonb_build_object(
      'role', v_target.role,
      'role_label', v_label,
      'active', v_target.is_active,
      'reason', left(trim(coalesce(p_reason, '')), 500),
      'changed_by', v_caller
    )
  );

  return jsonb_build_object(
    'user_id', v_target.user_id,
    'role', public.admin_canonical_role(v_target.role),
    'role_label', v_label,
    'is_active', v_target.is_active
  );
end;
$$;

-- ---------------------------------------------------------------------
-- 5. Admin notification center RPCs
-- ---------------------------------------------------------------------
create or replace function public.admin_list_notification_center(
  p_scope text default 'mine',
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
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('notifications', 1);
  v_scope text := coalesce(nullif(trim(p_scope), ''), 'mine');
  v_search text := coalesce(trim(p_search), '');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
  v_unread integer;
begin
  if v_scope not in ('mine', 'all') then
    raise exception using errcode = '22023', message = 'INVALID_SCOPE';
  end if;
  if v_scope = 'all' and public.admin_section_level(v_role, 'notifications') < 2 then
    raise exception using errcode = '42501', message = 'ADMIN_SECTION_FORBIDDEN:notifications_all';
  end if;

  with scoped as (
    select n.id, n.user_id, n.title, n.body, n.read_at, n.created_at, n.payload,
           p.display_name, p.cricket_user_id, p.email
    from public.notifications as n
    left join public.profiles as p on p.id = n.user_id
    where (v_scope = 'all' or n.user_id = v_uid)
      and (v_search = '' or n.title ilike '%' || v_search || '%'
        or n.body ilike '%' || v_search || '%'
        or p.display_name ilike '%' || v_search || '%'
        or p.email ilike '%' || v_search || '%'
        or p.cricket_user_id ilike '%' || v_search || '%')
  )
  select count(*) into v_total from scoped;

  with scoped as (
    select n.id, n.user_id, n.title, n.body, n.read_at, n.created_at, n.payload,
           p.display_name, p.cricket_user_id, p.email
    from public.notifications as n
    left join public.profiles as p on p.id = n.user_id
    where (v_scope = 'all' or n.user_id = v_uid)
      and (v_search = '' or n.title ilike '%' || v_search || '%'
        or n.body ilike '%' || v_search || '%'
        or p.display_name ilike '%' || v_search || '%'
        or p.email ilike '%' || v_search || '%'
        or p.cricket_user_id ilike '%' || v_search || '%')
  )
  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc), '[]'::jsonb)
  into v_items
  from (
    select * from scoped
    order by created_at desc
    limit v_size offset (v_page - 1) * v_size
  ) as item;

  if v_scope = 'all' then
    select count(*)::integer into v_unread from public.notifications where read_at is null;
  else
    select count(*)::integer into v_unread from public.notifications where user_id = v_uid and read_at is null;
  end if;

  return jsonb_build_object(
    'total', v_total, 'page', v_page, 'page_size', v_size,
    'items', v_items, 'unread_count', v_unread, 'scope', v_scope,
    'can_view_all', public.admin_section_level(v_role, 'notifications') >= 2,
    'caller_role', v_role
  );
end;
$$;

create or replace function public.admin_mark_notification_read(
  p_notification_id uuid,
  p_read boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('notifications', 1);
  v_row public.notifications%rowtype;
begin
  select * into v_row from public.notifications where id = p_notification_id for update;
  if not found then
    raise exception using errcode = '22023', message = 'NOTIFICATION_NOT_FOUND';
  end if;
  if v_row.user_id <> v_uid and public.admin_section_level(v_role, 'notifications') < 2 then
    raise exception using errcode = '42501', message = 'NOTIFICATION_READ_FORBIDDEN';
  end if;
  update public.notifications
  set read_at = case when coalesce(p_read, true) then coalesce(read_at, now()) else null end
  where id = p_notification_id
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

create or replace function public.admin_get_notification_detail(p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('notifications', 1);
  v_row jsonb;
  v_user_id uuid;
begin
  select to_jsonb(x) into v_row
  from (
    select n.*, p.display_name, p.cricket_user_id, p.email
    from public.notifications as n
    left join public.profiles as p on p.id = n.user_id
    where n.id = p_id
  ) as x;
  if v_row is null then
    raise exception using errcode = '22023', message = 'NOTIFICATION_NOT_FOUND';
  end if;
  v_user_id := (v_row ->> 'user_id')::uuid;
  if v_user_id <> v_uid and public.admin_section_level(v_role, 'notifications') < 2 then
    raise exception using errcode = '42501', message = 'NOTIFICATION_READ_FORBIDDEN';
  end if;
  return jsonb_build_object(
    'notification', v_row,
    'can_manage_read', (v_user_id = v_uid or public.admin_section_level(v_role, 'notifications') >= 2)
  );
end;
$$;

create or replace function public.admin_notifications_unread_count()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if public.admin_role(v_uid) is null then
    raise exception using errcode = '42501', message = 'ADMIN_REQUIRED';
  end if;
  return jsonb_build_object(
    'unread',
    (select count(*)::integer from public.notifications where user_id = v_uid and read_at is null)
  );
end;
$$;

-- ---------------------------------------------------------------------
-- 6. Audit log detail
-- ---------------------------------------------------------------------
create or replace function public.admin_get_audit_log_detail(p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.assert_admin_section('audit', 1);
  v_row record;
  v_actor jsonb;
  v_target jsonb;
  v_related jsonb;
begin
  if p_id is null then
    raise exception using errcode = '22023', message = 'AUDIT_NOT_FOUND';
  end if;
  select a.id, a.actor_id, a.target_user_id, a.action, a.detail, a.created_at,
         'moderation'::text as source
  into v_row
  from public.moderation_audit_logs as a where a.id = p_id;
  if not found then
    select a.id, a.actor_id, a.target_user_id, a.action, a.detail, a.created_at,
           'admin'::text as source
    into v_row
    from public.admin_activity_logs as a where a.id = p_id;
    if not found then
      raise exception using errcode = '22023', message = 'AUDIT_NOT_FOUND';
    end if;
  end if;

  select to_jsonb(x) into v_actor from (
    select p.id, p.display_name, p.email, p.cricket_user_id
    from public.profiles as p where p.id = v_row.actor_id
  ) as x;
  select to_jsonb(x) into v_target from (
    select p.id, p.display_name, p.email, p.cricket_user_id
    from public.profiles as p where p.id = v_row.target_user_id
  ) as x;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
  into v_related
  from (
    select a.id, a.action, a.created_at, 'moderation'::text as source, a.target_user_id
    from public.moderation_audit_logs as a
    where a.id <> v_row.id
      and (
        (v_row.target_user_id is not null and a.target_user_id = v_row.target_user_id)
        or (v_row.actor_id is not null and a.actor_id = v_row.actor_id)
      )
    order by a.created_at desc
    limit 10
  ) as x;

  return jsonb_build_object(
    'log', jsonb_build_object(
      'id', v_row.id, 'actor_id', v_row.actor_id, 'target_user_id', v_row.target_user_id,
      'action', v_row.action, 'detail', v_row.detail, 'created_at', v_row.created_at,
      'source', v_row.source
    ),
    'actor', v_actor,
    'target', v_target,
    'related', v_related
  );
end;
$$;

-- ---------------------------------------------------------------------
-- 7. Moderation detail RPCs (reports, teams, appeals, suspensions)
-- ---------------------------------------------------------------------
create or replace function public.admin_get_report_detail(p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.assert_admin_section('reports', 1);
  v_report jsonb;
  v_reporter jsonb;
  v_reported jsonb;
  v_team jsonb;
  v_related jsonb := '[]'::jsonb;
  v_audit jsonb := '[]'::jsonb;
  v_reported_user_id uuid;
  v_reported_team_id uuid;
begin
  if p_id is null then
    raise exception using errcode = '22023', message = 'REPORT_NOT_FOUND';
  end if;

  select jsonb_build_object(
    'kind', 'player', 'id', r.id, 'reporter_user_id', r.reporter_user_id,
    'reported_user_id', r.reported_user_id, 'reported_team_id', null,
    'reason', r.reason, 'description', r.description, 'evidence_url', r.evidence_url,
    'incident_date', r.incident_date, 'status', r.status, 'created_at', r.created_at,
    'ai_category', r.ai_category, 'ai_severity', r.ai_severity,
    'supervisor_note', r.supervisor_note, 'verified_by', r.verified_by, 'verified_at', r.verified_at
  ) into v_report
  from public.player_reports as r where r.id = p_id;

  if v_report is null then
    select jsonb_build_object(
      'kind', 'team', 'id', r.id, 'reporter_user_id', r.reporter_user_id,
      'reported_user_id', r.reported_user_id, 'reported_team_id', r.reported_team_id,
      'reported_team_name', t.name,
      'reason', r.reason, 'description', r.description, 'evidence_url', r.evidence_url,
      'reported_message_excerpt', r.reported_message_excerpt,
      'incident_date', r.incident_date, 'status', r.status, 'created_at', r.created_at,
      'ai_category', r.ai_category, 'ai_severity', r.ai_severity,
      'supervisor_note', r.supervisor_note, 'verified_by', r.verified_by, 'verified_at', r.verified_at
    ) into v_report
    from public.team_reports as r
    left join public.teams as t on t.id = r.reported_team_id
    where r.id = p_id;
  end if;

  if v_report is null then
    select jsonb_build_object(
      'kind', 'chat_violation', 'id', v.id, 'reporter_user_id', null,
      'reported_user_id', v.user_id, 'reported_team_id', null,
      'reason', 'AI Auto-Moderation', 'description', v.excerpt, 'evidence_url', null,
      'incident_date', v.created_at::date, 'status', v.action_taken, 'created_at', v.created_at,
      'ai_category', array_to_string(v.categories, ', '), 'ai_severity', v.severity,
      'supervisor_note', null, 'verified_by', null, 'verified_at', null,
      'context', v.context, 'requires_review', v.requires_review, 'warning_number', v.warning_number
    ) into v_report
    from public.chat_violations as v where v.id = p_id;
  end if;

  if v_report is null then
    raise exception using errcode = '22023', message = 'REPORT_NOT_FOUND';
  end if;

  v_reported_user_id := (v_report ->> 'reported_user_id')::uuid;
  v_reported_team_id := (v_report ->> 'reported_team_id')::uuid;

  select to_jsonb(x) into v_reporter from (
    select p.id, p.display_name, p.email, p.cricket_user_id
    from public.profiles as p where p.id = (v_report ->> 'reporter_user_id')::uuid
  ) as x;
  select to_jsonb(x) into v_reported from (
    select p.id, p.display_name, p.email, p.cricket_user_id
    from public.profiles as p where p.id = v_reported_user_id
  ) as x;
  select to_jsonb(x) into v_team from (
    select t.id, t.name, t.location, t.archived_at
    from public.teams as t where t.id = v_reported_team_id
  ) as x;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
  into v_related
  from (
    select 'player'::text as kind, r.id, r.reason, r.status, r.created_at
    from public.player_reports as r
    where r.id <> p_id and v_reported_user_id is not null and r.reported_user_id = v_reported_user_id
    union all
    select 'team'::text as kind, r.id, r.reason, r.status, r.created_at
    from public.team_reports as r
    where r.id <> p_id and (
      (v_reported_user_id is not null and r.reported_user_id = v_reported_user_id)
      or (v_reported_team_id is not null and r.reported_team_id = v_reported_team_id)
    )
    order by created_at desc
    limit 10
  ) as x;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
  into v_audit
  from (
    select a.id, a.actor_id, a.action, a.detail, a.created_at
    from public.admin_activity_logs as a
    where a.detail ->> 'report_id' = p_id::text
    order by a.created_at desc
    limit 20
  ) as x;

  return jsonb_build_object(
    'report', v_report,
    'reporter', v_reporter,
    'reported_user', v_reported,
    'reported_team', v_team,
    'related', v_related,
    'audit', v_audit,
    'can_moderate', (v_report ->> 'kind') in ('player', 'team')
      and public.admin_section_level(v_role, 'reports') >= 2
  );
end;
$$;

create or replace function public.admin_update_report(
  p_id uuid,
  p_kind text,
  p_status text,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('reports', 2);
  v_kind text := lower(trim(coalesce(p_kind, '')));
  v_status text := lower(trim(coalesce(p_status, '')));
  v_note text := trim(coalesce(p_note, ''));
  v_reporter uuid;
  v_reported uuid;
begin
  if v_kind not in ('player', 'team') then
    raise exception using errcode = '22023', message = 'REPORT_KIND_NOT_MODERATABLE';
  end if;
  if v_status not in ('pending', 'verified', 'rejected') then
    raise exception using errcode = '22023', message = 'INVALID_REPORT_STATUS';
  end if;
  if length(v_note) < 3 then
    raise exception using errcode = '22023', message = 'REASON_REQUIRED';
  end if;

  if v_kind = 'player' then
    update public.player_reports
    set status = v_status,
        supervisor_note = left(v_note, 2000),
        verified_by = case when v_status = 'pending' then null else v_uid end,
        verified_at = case when v_status = 'pending' then null else now() end
    where id = p_id
    returning reporter_user_id, reported_user_id into v_reporter, v_reported;
  else
    update public.team_reports
    set status = v_status,
        supervisor_note = left(v_note, 2000),
        verified_by = case when v_status = 'pending' then null else v_uid end,
        verified_at = case when v_status = 'pending' then null else now() end
    where id = p_id
    returning reporter_user_id, reported_user_id into v_reporter, v_reported;
  end if;
  if not found then
    raise exception using errcode = '22023', message = 'REPORT_NOT_FOUND';
  end if;

  perform public.log_admin_activity(
    'report_' || v_status,
    v_reported,
    jsonb_build_object(
      'report_id', p_id, 'kind', v_kind, 'status', v_status,
      'note', left(v_note, 500), 'moderated_by_role', v_role,
      'reporter_user_id', v_reporter
    )
  );
  return jsonb_build_object('id', p_id, 'kind', v_kind, 'status', v_status);
end;
$$;

create or replace function public.admin_get_team_detail(p_team_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.assert_admin_section('teams', 1);
  v_team jsonb;
  v_owner jsonb;
  v_reports jsonb := '[]'::jsonb;
  v_audit jsonb := '[]'::jsonb;
  v_owner_id uuid;
begin
  if p_team_id is null then
    raise exception using errcode = '22023', message = 'TEAM_NOT_FOUND';
  end if;
  select to_jsonb(x) into v_team from (
    select t.*, p.display_name as owner_name, p.email as owner_email,
           p.cricket_user_id as owner_cricket_user_id
    from public.teams as t
    left join public.profiles as p on p.id = t.owner_id
    where t.id = p_team_id
  ) as x;
  if v_team is null then
    raise exception using errcode = '22023', message = 'TEAM_NOT_FOUND';
  end if;
  v_owner_id := (v_team ->> 'owner_id')::uuid;
  select to_jsonb(x) into v_owner from (
    select p.id, p.display_name, p.email, p.cricket_user_id
    from public.profiles as p where p.id = v_owner_id
  ) as x;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
  into v_reports
  from (
    select r.id, r.reason, r.description, r.status, r.ai_severity, r.created_at,
           r.reported_user_id, p.display_name as reporter_name
    from public.team_reports as r
    left join public.profiles as p on p.id = r.reporter_user_id
    where r.reported_team_id = p_team_id or (v_owner_id is not null and r.reported_user_id = v_owner_id)
    order by r.created_at desc
    limit 20
  ) as x;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
  into v_audit
  from (
    select a.id, a.actor_id, a.action, a.detail, a.created_at
    from public.admin_activity_logs as a
    where a.detail ->> 'team_id' = p_team_id::text
       or (v_owner_id is not null and a.target_user_id = v_owner_id and a.action like 'team_%')
    order by a.created_at desc
    limit 20
  ) as x;

  return jsonb_build_object(
    'team', v_team,
    'owner', v_owner,
    'reports', v_reports,
    'audit', v_audit,
    'can_manage', public.admin_section_level(v_role, 'teams') >= 2
  );
end;
$$;

create or replace function public.admin_get_appeal_detail(p_appeal_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.assert_admin_section('appeals', 1);
  v_appeal jsonb;
  v_audit jsonb := '[]'::jsonb;
begin
  if p_appeal_id is null then
    raise exception using errcode = '22023', message = 'APPEAL_NOT_FOUND';
  end if;
  select jsonb_build_object(
    'id', a.id, 'reference_code', a.reference_code, 'suspension_id', a.suspension_id,
    'user_id', a.user_id, 'status', a.status, 'message', a.message,
    'reason_category', a.reason_category, 'additional_context', a.additional_context,
    'evidence', a.evidence, 'truth_confirmed', a.truth_confirmed,
    'submitted_at', a.submitted_at, 'reviewed_at', a.reviewed_at, 'reviewed_by', a.reviewed_by,
    'decision_note', a.decision_note,
    'display_name', p.display_name, 'cricket_user_id', p.cricket_user_id, 'email', p.email,
    'reviewer_name', rv.display_name,
    'suspension_reference', s.reference_code, 'suspension_reason', s.reason,
    'suspension_status', s.status, 'suspension_expires_at', s.expires_at,
    'suspension_starts_at', s.starts_at, 'suspension_duration_minutes', s.duration_minutes
  ) into v_appeal
  from public.suspension_appeals as a
  left join public.profiles as p on p.id = a.user_id
  left join public.profiles as rv on rv.id = a.reviewed_by
  left join public.account_suspensions as s on s.id = a.suspension_id
  where a.id = p_appeal_id;
  if v_appeal is null then
    raise exception using errcode = '22023', message = 'APPEAL_NOT_FOUND';
  end if;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
  into v_audit
  from (
    select a.id, a.actor_id, a.action, a.detail, a.created_at
    from public.admin_activity_logs as a
    where a.detail ->> 'appeal_id' = p_appeal_id::text
       or a.detail ->> 'reference' = v_appeal ->> 'reference_code'
       or (a.target_user_id = (v_appeal ->> 'user_id')::uuid and a.action ilike '%appeal%')
    order by a.created_at desc
    limit 20
  ) as x;

  return jsonb_build_object(
    'appeal', v_appeal, 'audit', v_audit,
    'can_decide', public.admin_section_level(v_role, 'appeals') >= 2
  );
end;
$$;

create or replace function public.admin_get_suspension_detail(p_suspension_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.assert_admin_section('suspensions', 1);
  v_susp jsonb;
  v_appeals jsonb := '[]'::jsonb;
  v_audit jsonb := '[]'::jsonb;
begin
  if p_suspension_id is null then
    raise exception using errcode = '22023', message = 'SUSPENSION_NOT_FOUND';
  end if;
  select jsonb_build_object(
    'id', s.id, 'reference_code', s.reference_code, 'user_id', s.user_id,
    'reason', s.reason, 'policy_slug', s.policy_slug, 'starts_at', s.starts_at,
    'expires_at', s.expires_at, 'duration_minutes', s.duration_minutes,
    'status', s.status, 'source', s.source, 'created_by', s.created_by,
    'created_at', s.created_at, 'revoked_at', s.revoked_at, 'revoked_by', s.revoked_by,
    'supervisor_note', s.supervisor_note,
    'display_name', p.display_name, 'cricket_user_id', p.cricket_user_id, 'email', p.email
  ) into v_susp
  from public.account_suspensions as s
  left join public.profiles as p on p.id = s.user_id
  where s.id = p_suspension_id;
  if v_susp is null then
    raise exception using errcode = '22023', message = 'SUSPENSION_NOT_FOUND';
  end if;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.submitted_at desc), '[]'::jsonb)
  into v_appeals
  from (
    select a.id, a.reference_code, a.status, a.message, a.submitted_at, a.reviewed_at, a.decision_note
    from public.suspension_appeals as a where a.suspension_id = p_suspension_id
  ) as x;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
  into v_audit
  from (
    select a.id, a.actor_id, a.action, a.detail, a.created_at
    from public.admin_activity_logs as a
    where a.detail ->> 'suspension_id' = p_suspension_id::text
       or a.detail ->> 'reference' = v_susp ->> 'reference_code'
       or (a.target_user_id = (v_susp ->> 'user_id')::uuid
           and a.action in ('admin_set_suspension', 'admin_adjust_suspension', 'admin_unsuspend_user'))
    order by a.created_at desc
    limit 20
  ) as x;

  return jsonb_build_object(
    'suspension', v_susp, 'appeals', v_appeals, 'audit', v_audit,
    'can_manage', public.admin_section_level(v_role, 'suspensions') >= 2
  );
end;
$$;

-- ---------------------------------------------------------------------
-- 8. Support tickets, live queue, agents & presence
-- ---------------------------------------------------------------------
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
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('support', 1);
  v_search text := coalesce(trim(p_search), '');
  v_status text := coalesce(nullif(trim(p_status), ''), 'all');
  v_page integer := greatest(1, coalesce(p_page, 1));
  v_size integer := least(100, greatest(1, coalesce(p_page_size, 25)));
  v_total bigint;
  v_items jsonb;
begin
  select count(*) into v_total
  from public.support_tickets as t
  left join public.profiles as p on p.id = t.user_id
  where (v_status = 'all' or t.status = v_status)
    and (public.admin_canonical_role(v_role) <> 'support_agent'
         or t.assigned_to is null or t.assigned_to = v_uid)
    and (v_search = '' or t.reference_code ilike '%' || v_search || '%'
      or t.subject ilike '%' || v_search || '%'
      or p.display_name ilike '%' || v_search || '%'
      or p.cricket_user_id ilike '%' || v_search || '%');

  select coalesce(jsonb_agg(to_jsonb(item) order by item.updated_at desc), '[]'::jsonb)
  into v_items
  from (
    select t.id, t.reference_code, t.user_id, t.subject, t.category, t.status, t.priority,
           coalesce(t.assigned_to, t.assigned_admin_id) as assigned_to,
           t.assigned_admin_id, t.created_at, t.updated_at, t.resolved_at,
           ap.display_name as assignee_name,
           p.display_name, p.cricket_user_id,
           (select count(*) from public.support_messages as m where m.ticket_id = t.id) as message_count,
           (select m.body from public.support_messages as m
            where m.ticket_id = t.id order by m.created_at desc limit 1) as last_message
    from public.support_tickets as t
    left join public.profiles as p on p.id = t.user_id
    left join public.profiles as ap on ap.id = coalesce(t.assigned_to, t.assigned_admin_id)
    where (v_status = 'all' or t.status = v_status)
      and (public.admin_canonical_role(v_role) <> 'support_agent'
           or t.assigned_to is null or t.assigned_to = v_uid)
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

create or replace function public.admin_get_support_ticket(p_ticket_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('support', 1);
  v_ticket public.support_tickets%rowtype;
  v_result jsonb;
begin
  if p_ticket_id is null then
    raise exception using errcode = '22023', message = 'TICKET_NOT_FOUND';
  end if;
  select * into v_ticket from public.support_tickets where id = p_ticket_id;
  if not found then
    raise exception using errcode = '22023', message = 'TICKET_NOT_FOUND';
  end if;
  if public.admin_canonical_role(v_role) = 'support_agent'
     and v_ticket.assigned_to is not null and v_ticket.assigned_to <> v_uid then
    raise exception using errcode = '42501', message = 'TICKET_NOT_ASSIGNED';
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
  return v_result;
end;
$$;

create or replace function public.admin_get_support_ticket_detail(p_ticket_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('support', 1);
  v_ticket public.support_tickets%rowtype;
  v_assignee jsonb;
  v_user jsonb;
  v_messages jsonb;
  v_req public.support_requests%rowtype;
  v_has_req boolean := false;
  v_conversation jsonb;
  v_chat jsonb := '[]'::jsonb;
  v_rating jsonb;
  v_notes jsonb;
  v_audit jsonb;
begin
  if p_ticket_id is null then
    raise exception using errcode = '22023', message = 'TICKET_NOT_FOUND';
  end if;
  select * into v_ticket from public.support_tickets where id = p_ticket_id;
  if not found then
    raise exception using errcode = '22023', message = 'TICKET_NOT_FOUND';
  end if;
  if public.admin_canonical_role(v_role) = 'support_agent'
     and v_ticket.assigned_to is not null and v_ticket.assigned_to <> v_uid then
    raise exception using errcode = '42501', message = 'TICKET_NOT_ASSIGNED';
  end if;

  select to_jsonb(x) into v_user from (
    select p.id, p.display_name, p.email, p.cricket_user_id
    from public.profiles as p where p.id = v_ticket.user_id
  ) as x;
  select to_jsonb(x) into v_assignee from (
    select a.user_id, coalesce(nullif(p.display_name, ''), p.email) as display_name,
           p.email, public.admin_role_label(a.role) as role_label
    from public.admin_users as a
    left join public.profiles as p on p.id = a.user_id
    where a.user_id = coalesce(v_ticket.assigned_to, v_ticket.assigned_admin_id)
  ) as x;

  select coalesce(jsonb_agg(to_jsonb(m) order by m.created_at asc), '[]'::jsonb)
  into v_messages
  from (
    select sm.id, sm.author_id, sm.author_role, sm.body, sm.is_internal, sm.created_at,
           coalesce(p.display_name, p.email, 'System') as author_name
    from public.support_messages as sm
    left join public.profiles as p on p.id = sm.author_id
    where sm.ticket_id = p_ticket_id
    order by sm.created_at asc
  ) as m;

  select * into v_req
  from public.support_requests
  where support_ticket_id = p_ticket_id
  order by requested_at desc
  limit 1;
  v_has_req := found;
  if v_has_req then
    select to_jsonb(c) into v_conversation from public.support_conversations as c where c.request_id = v_req.id;
    select coalesce(jsonb_agg(to_jsonb(cm) order by cm.created_at asc), '[]'::jsonb)
    into v_chat
    from (
      select m.id, m.sender_id, m.sender_role, m.message, m.created_at,
             coalesce(p.display_name, p.email, 'System') as sender_name
      from public.support_chat_messages as m
      left join public.profiles as p on p.id = m.sender_id
      where m.request_id = v_req.id
      order by m.created_at asc
    ) as cm;
    select to_jsonb(r) into v_rating from public.support_ratings as r where r.request_id = v_req.id;
  end if;

  select coalesce(jsonb_agg(to_jsonb(n) order by n.created_at desc), '[]'::jsonb)
  into v_notes
  from (
    select n.id, n.request_id, n.ticket_id, n.agent_id, n.note, n.created_at,
           coalesce(p.display_name, p.email, 'Agent') as agent_name
    from public.support_internal_notes as n
    left join public.profiles as p on p.id = n.agent_id
    where n.ticket_id = p_ticket_id or (v_has_req and n.request_id = v_req.id)
    order by n.created_at desc
    limit 100
  ) as n;

  select coalesce(jsonb_agg(to_jsonb(a) order by a.created_at desc), '[]'::jsonb)
  into v_audit
  from (
    select id, actor_id, action, detail, created_at
    from public.admin_activity_logs
    where detail ->> 'ticket_id' = p_ticket_id::text
       or (v_has_req and detail ->> 'request_id' = v_req.id::text)
    order by created_at desc
    limit 25
  ) as a;

  return jsonb_build_object(
    'ticket', (select to_jsonb(t) from (
      select st.*, coalesce(p.display_name, p.email) as user_name, p.email as user_email,
             p.cricket_user_id as user_cricket_user_id
      from public.support_tickets as st
      left join public.profiles as p on p.id = st.user_id
      where st.id = p_ticket_id
    ) as t),
    'user', v_user,
    'assignee', v_assignee,
    'messages', v_messages,
    'has_request', v_has_req,
    'request', case when v_has_req then to_jsonb(v_req) else null end,
    'conversation', v_conversation,
    'chat_messages', v_chat,
    'rating', v_rating,
    'internal_notes', v_notes,
    'audit', v_audit,
    'caller_role', v_role,
    'can_manage', public.admin_section_level(v_role, 'support') >= 2
  );
end;
$$;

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
  v_role text := public.assert_admin_section('support', 2);
  v_role_key text := public.admin_canonical_role(v_role);
  v_ticket public.support_tickets%rowtype;
  v_status text := nullif(trim(coalesce(p_status, '')), '');
  v_priority text := nullif(trim(coalesce(p_priority, '')), '');
  v_scoped_role text;
begin
  if v_status is not null and v_status not in ('open', 'in_review', 'waiting_for_user', 'resolved', 'closed') then
    raise exception using errcode = '22023', message = 'INVALID_TICKET_STATUS';
  end if;
  if v_priority is not null and v_priority not in ('low', 'medium', 'normal', 'high', 'urgent') then
    raise exception using errcode = '22023', message = 'INVALID_TICKET_PRIORITY';
  end if;
  select * into v_ticket from public.support_tickets where id = p_ticket_id for update;
  if not found then
    raise exception using errcode = '22023', message = 'TICKET_NOT_FOUND';
  end if;
  if v_role_key = 'support_agent' and v_ticket.assigned_to is not null and v_ticket.assigned_to <> v_uid then
    raise exception using errcode = '42501', message = 'TICKET_NOT_ASSIGNED';
  end if;
  if p_assigned_to is not null then
    if v_role_key = 'support_agent' and p_assigned_to <> v_uid then
      raise exception using errcode = '42501', message = 'ASSIGNMENT_FORBIDDEN';
    end if;
    if not exists (select 1 from public.admin_users where user_id = p_assigned_to and is_active) then
      raise exception using errcode = '22023', message = 'ASSIGNEE_NOT_ACTIVE_ADMIN';
    end if;
  end if;

  update public.support_tickets
  set status = coalesce(v_status, status),
      priority = coalesce(v_priority, priority),
      assigned_to = coalesce(p_assigned_to, assigned_to, case when v_role_key = 'support_agent' then v_uid else null end),
      assigned_admin_id = coalesce(p_assigned_to, assigned_admin_id, case when v_role_key = 'support_agent' then v_uid else null end),
      resolved_at = case when coalesce(v_status, status) in ('resolved', 'closed') then coalesce(resolved_at, now()) else resolved_at end,
      resolved_by = case when coalesce(v_status, status) in ('resolved', 'closed') then coalesce(resolved_by, v_uid) else resolved_by end,
      updated_at = now()
  where id = p_ticket_id
  returning * into v_ticket;

  if length(trim(coalesce(p_internal_note, ''))) > 0 then
    insert into public.support_messages (ticket_id, author_id, author_role, body, is_internal)
    values (v_ticket.id, v_uid, 'admin', left(trim(p_internal_note), 4000), true);
  end if;

  perform public.log_admin_activity(
    'support_ticket_updated', v_ticket.user_id,
    jsonb_build_object(
      'ticket_id', v_ticket.id, 'reference', v_ticket.reference_code,
      'status', v_ticket.status, 'priority', v_ticket.priority,
      'assigned_to', coalesce(v_ticket.assigned_to, v_ticket.assigned_admin_id),
      'has_internal_note', length(trim(coalesce(p_internal_note, ''))) > 0
    )
  );

  return jsonb_build_object(
    'id', v_ticket.id, 'reference_code', v_ticket.reference_code,
    'status', v_ticket.status, 'priority', v_ticket.priority,
    'assigned_to', coalesce(v_ticket.assigned_to, v_ticket.assigned_admin_id),
    'resolved_at', v_ticket.resolved_at, 'updated_at', v_ticket.updated_at
  );
end;
$$;

create or replace function public.admin_reply_support_ticket(
  p_ticket_id uuid,
  p_message text,
  p_is_internal boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('support', 2);
  v_role_key text := public.admin_canonical_role(v_role);
  v_ticket public.support_tickets%rowtype;
  v_msg public.support_messages%rowtype;
  v_body text := trim(coalesce(p_message, ''));
  v_internal boolean := coalesce(p_is_internal, false);
begin
  if length(v_body) < 1 or length(v_body) > 4000 then
    raise exception using errcode = '22023', message = 'MESSAGE_REQUIRED_OR_TOO_LONG';
  end if;
  select * into v_ticket from public.support_tickets where id = p_ticket_id for update;
  if not found then
    raise exception using errcode = '22023', message = 'TICKET_NOT_FOUND';
  end if;
  if v_role_key = 'support_agent' and v_ticket.assigned_to is not null and v_ticket.assigned_to <> v_uid then
    raise exception using errcode = '42501', message = 'TICKET_NOT_ASSIGNED';
  end if;

  insert into public.support_messages (ticket_id, author_id, author_role, body, is_internal)
  values (p_ticket_id, v_uid, 'admin', v_body, v_internal)
  returning * into v_msg;

  update public.support_tickets
  set updated_at = now(),
      assigned_to = case when v_role_key = 'support_agent' and assigned_to is null then v_uid else assigned_to end,
      assigned_admin_id = case when v_role_key = 'support_agent' and assigned_admin_id is null then v_uid else assigned_admin_id end,
      status = case when not v_internal and status in ('open', 'resolved', 'closed') then 'in_review' else status end
  where id = p_ticket_id
  returning * into v_ticket;

  if not v_internal and v_ticket.user_id is not null then
    insert into public.notifications (user_id, title, body, payload)
    values (
      v_ticket.user_id,
      'Support team replied',
      'You have a new reply on ticket ' || v_ticket.reference_code || '.',
      jsonb_build_object('kind', 'support_reply', 'ticket_id', v_ticket.id, 'reference', v_ticket.reference_code)
    );
  end if;

  perform public.log_admin_activity(
    case when v_internal then 'support_internal_note' else 'support_admin_reply' end,
    v_ticket.user_id,
    jsonb_build_object(
      'ticket_id', v_ticket.id, 'reference', v_ticket.reference_code,
      'message_id', v_msg.id, 'is_internal', v_internal
    )
  );
  return to_jsonb(v_msg);
end;
$$;

create or replace function public.admin_list_support_requests(p_status text default 'all')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.assert_admin_section('support', 1);
  v_status text := coalesce(nullif(trim(p_status), ''), 'all');
  v_rows jsonb;
begin
  select coalesce(jsonb_agg(to_jsonb(x) order by x.requested_at desc), '[]'::jsonb)
  into v_rows
  from (
    select r.*, p.display_name, p.email, p.cricket_user_id,
           ap.display_name as assigned_agent_name,
           t.reference_code as ticket_reference, t.status as ticket_status
    from public.support_requests as r
    left join public.profiles as p on p.id = r.user_id
    left join public.profiles as ap on ap.id = r.assigned_agent_id
    left join public.support_tickets as t on t.id = r.support_ticket_id
    where (v_status = 'all' or r.status = v_status)
    order by r.requested_at desc
    limit 200
  ) as x;
  return jsonb_build_object('items', v_rows, 'caller_role', v_role);
end;
$$;

create or replace function public.admin_accept_support_request(p_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('support', 2);
  v_req public.support_requests%rowtype;
  v_conv public.support_conversations%rowtype;
  v_active integer;
  v_limit integer := public.admin_support_agent_limit();
begin
  if not exists (select 1 from public.profiles where id = v_uid) then
    raise exception using errcode = '22023', message = 'ADMIN_PROFILE_REQUIRED';
  end if;
  select count(*)::integer into v_active
  from public.support_requests
  where assigned_agent_id = v_uid and status in ('connected', 'in_conversation', 'waiting_for_user');
  if v_active >= 3 then
    raise exception using errcode = '23514', message = 'CONCURRENT_CHAT_LIMIT_REACHED';
  end if;
  select * into v_req from public.support_requests where id = p_request_id for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'REQUEST_NOT_FOUND';
  end if;
  if v_req.status not in ('submitted', 'waiting') then
    raise exception using errcode = '22023', message = 'REQUEST_NOT_AVAILABLE';
  end if;
  if v_req.assigned_agent_id is not null and v_req.assigned_agent_id <> v_uid then
    raise exception using errcode = '22023', message = 'REQUEST_ALREADY_CLAIMED';
  end if;

  update public.support_requests
  set status = 'connected', assigned_agent_id = v_uid,
      accepted_at = coalesce(accepted_at, now()), updated_at = now(), last_message_at = now()
  where id = p_request_id
  returning * into v_req;

  insert into public.support_conversations (request_id, ticket_id, user_id, agent_id, status)
  values (v_req.id, v_req.support_ticket_id, v_req.user_id, v_uid, 'active')
  on conflict (request_id) do update
    set agent_id = excluded.agent_id, status = 'active', updated_at = now()
  returning * into v_conv;

  insert into public.support_chat_messages (conversation_id, request_id, sender_id, sender_role, message)
  values (v_conv.id, v_req.id, v_uid, 'system', 'A support agent joined the conversation.');

  insert into public.notifications (user_id, title, body, payload)
  values (
    v_req.user_id,
    'Support agent connected',
    'A support agent accepted your request ' || v_req.reference_code || '.',
    jsonb_build_object('kind', 'support_connected', 'request_id', v_req.id, 'conversation_id', v_conv.id)
  );

  if v_req.support_ticket_id is not null then
    update public.support_tickets
    set status = 'in_review', assigned_to = v_uid, assigned_admin_id = v_uid, updated_at = now()
    where id = v_req.support_ticket_id;
  end if;

  insert into public.support_agent_presence (user_id, status, updated_at)
  values (v_uid, 'busy', now())
  on conflict (user_id) do update set status = 'busy', updated_at = now();

  perform public.log_admin_activity(
    'support_request_accepted', v_req.user_id,
    jsonb_build_object(
      'request_id', v_req.id, 'reference', v_req.reference_code,
      'ticket_id', v_req.support_ticket_id, 'conversation_id', v_conv.id,
      'agent_id', v_uid, 'active_chats', v_active + 1, 'agent_limit', v_limit
    )
  );

  return jsonb_build_object('request', to_jsonb(v_req), 'conversation', to_jsonb(v_conv));
end;
$$;

create or replace function public.admin_reject_support_request(p_request_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('support', 2);
  v_req public.support_requests%rowtype;
  v_reason text := trim(coalesce(p_reason, ''));
  v_has_profile boolean := exists (select 1 from public.profiles where id = v_uid);
begin
  if not public.admin_is_support_lead(v_role) then
    raise exception using errcode = '42501', message = 'SUPPORT_LEAD_REQUIRED';
  end if;
  if length(v_reason) < 3 then
    raise exception using errcode = '22023', message = 'REASON_REQUIRED';
  end if;
  select * into v_req from public.support_requests where id = p_request_id for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'REQUEST_NOT_FOUND';
  end if;
  if v_req.status not in ('submitted', 'waiting') then
    raise exception using errcode = '22023', message = 'REQUEST_NOT_AVAILABLE';
  end if;

  update public.support_requests
  set status = 'rejected', rejected_at = now(), rejection_reason = left(v_reason, 1000),
      assigned_agent_id = coalesce(assigned_agent_id, case when v_has_profile then v_uid else null end),
      updated_at = now()
  where id = p_request_id
  returning * into v_req;

  insert into public.notifications (user_id, title, body, payload)
  values (
    v_req.user_id,
    'Support request update',
    'Your support request was rejected. Reason: ' || left(v_reason, 500),
    jsonb_build_object('kind', 'support_rejected', 'request_id', v_req.id, 'reference', v_req.reference_code)
  );

  if v_req.support_ticket_id is not null then
    update public.support_tickets
    set status = 'closed', resolution_note = left('Request rejected: ' || v_reason, 4000),
        resolved_at = coalesce(resolved_at, now()), resolved_by = coalesce(resolved_by, v_uid), updated_at = now()
    where id = v_req.support_ticket_id;
  end if;

  perform public.log_admin_activity(
    'support_request_rejected', v_req.user_id,
    jsonb_build_object('request_id', v_req.id, 'reference', v_req.reference_code, 'reason', left(v_reason, 500))
  );
  return to_jsonb(v_req);
end;
$$;

create or replace function public.get_support_conversation(p_request_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_req public.support_requests%rowtype;
  v_conv public.support_conversations%rowtype;
  v_conv_json jsonb;
  v_msgs jsonb;
  v_role text;
begin
  if v_uid is null then
    raise exception using errcode = '42501', message = 'AUTH_REQUIRED';
  end if;
  select * into v_req from public.support_requests where id = p_request_id;
  if not found then
    raise exception using errcode = 'P0002', message = 'REQUEST_NOT_FOUND';
  end if;
  v_role := public.admin_role(v_uid);
  if not (
    v_req.user_id = v_uid
    or v_req.assigned_agent_id = v_uid
    or (
      v_role is not null
      and public.admin_section_level(v_role, 'support') >= 1
      and (public.admin_canonical_role(v_role) <> 'support_agent' or v_req.assigned_agent_id = v_uid)
    )
  ) then
    raise exception using errcode = '42501', message = 'ACCESS_DENIED';
  end if;
  select * into v_conv from public.support_conversations where request_id = p_request_id;
  if found then v_conv_json := to_jsonb(v_conv); else v_conv_json := null; end if;
  select coalesce(jsonb_agg(to_jsonb(m) order by m.created_at asc), '[]'::jsonb)
  into v_msgs
  from (
    select m.id, m.conversation_id, m.request_id, m.sender_id, m.sender_role, m.message, m.created_at,
           coalesce(p.display_name, p.email, 'System') as sender_name
    from public.support_chat_messages as m
    left join public.profiles as p on p.id = m.sender_id
    where m.request_id = p_request_id
    order by m.created_at asc
    limit 500
  ) as m;
  return jsonb_build_object('request', to_jsonb(v_req), 'conversation', v_conv_json, 'messages', v_msgs);
end;
$$;

create or replace function public.post_support_chat_message(p_request_id uuid, p_message text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_req public.support_requests%rowtype;
  v_conv public.support_conversations%rowtype;
  v_msg public.support_chat_messages%rowtype;
  v_sender_role text;
  v_admin_role text;
  v_body text := trim(coalesce(p_message, ''));
begin
  if v_uid is null then
    raise exception using errcode = '42501', message = 'AUTH_REQUIRED';
  end if;
  if length(v_body) < 1 or length(v_body) > 4000 then
    raise exception using errcode = '22023', message = 'MESSAGE_REQUIRED';
  end if;
  select * into v_req from public.support_requests where id = p_request_id for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'REQUEST_NOT_FOUND';
  end if;
  v_admin_role := public.admin_role(v_uid);
  if v_req.user_id = v_uid then
    v_sender_role := 'user';
  elsif v_req.assigned_agent_id = v_uid then
    if public.admin_section_level(v_admin_role, 'support') < 2 then
      raise exception using errcode = '42501', message = 'ACCESS_DENIED';
    end if;
    v_sender_role := 'agent';
  elsif v_admin_role is not null
        and public.admin_section_level(v_admin_role, 'support') >= 2
        and (public.admin_canonical_role(v_admin_role) <> 'support_agent' or v_req.assigned_agent_id = v_uid) then
    v_sender_role := 'agent';
  else
    raise exception using errcode = '42501', message = 'ACCESS_DENIED';
  end if;

  select * into v_conv from public.support_conversations where request_id = p_request_id;
  if not found then
    raise exception using errcode = '22023', message = 'CONVERSATION_NOT_READY';
  end if;

  insert into public.support_chat_messages (conversation_id, request_id, sender_id, sender_role, message)
  values (v_conv.id, v_req.id, v_uid, v_sender_role, v_body)
  returning * into v_msg;

  update public.support_requests
  set last_message_at = now(), updated_at = now(),
      status = case when status in ('connected', 'waiting', 'waiting_for_user') then 'in_conversation' else status end
  where id = p_request_id;
  update public.support_conversations set updated_at = now() where id = v_conv.id;

  if v_sender_role = 'user' and v_req.assigned_agent_id is not null then
    insert into public.notifications (user_id, title, body, payload)
    values (
      v_req.assigned_agent_id, 'New support message', 'New message on ' || v_req.reference_code,
      jsonb_build_object('kind', 'support_message', 'request_id', v_req.id, 'reference', v_req.reference_code)
    );
  elsif v_sender_role = 'agent' then
    insert into public.notifications (user_id, title, body, payload)
    values (
      v_req.user_id, 'Support agent replied', 'You have a new support message.',
      jsonb_build_object('kind', 'support_message', 'request_id', v_req.id, 'reference', v_req.reference_code)
    );
    perform public.log_admin_activity(
      'support_chat_agent_reply', v_req.user_id,
      jsonb_build_object('request_id', v_req.id, 'reference', v_req.reference_code, 'message_id', v_msg.id)
    );
  end if;

  return jsonb_build_object(
    'id', v_msg.id, 'conversation_id', v_msg.conversation_id, 'request_id', v_msg.request_id,
    'sender_id', v_msg.sender_id, 'sender_role', v_msg.sender_role, 'message', v_msg.message,
    'created_at', v_msg.created_at
  );
end;
$$;

create or replace function public.resolve_support_request(p_request_id uuid, p_summary text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text;
  v_req public.support_requests%rowtype;
  v_summary text := trim(coalesce(p_summary, ''));
begin
  if v_uid is null then
    raise exception using errcode = '42501', message = 'AUTH_REQUIRED';
  end if;
  v_role := public.admin_role(v_uid);
  if v_role is null or public.admin_section_level(v_role, 'support') < 2 then
    raise exception using errcode = '42501', message = 'ADMIN_WRITE_FORBIDDEN:support';
  end if;
  select * into v_req from public.support_requests where id = p_request_id for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'REQUEST_NOT_FOUND';
  end if;
  if not (v_req.assigned_agent_id = v_uid or public.admin_is_support_lead(v_role)) then
    raise exception using errcode = '42501', message = 'ACCESS_DENIED';
  end if;
  if v_req.status not in ('connected', 'in_conversation', 'waiting_for_user') then
    raise exception using errcode = '22023', message = 'REQUEST_NOT_RESOLVABLE';
  end if;

  update public.support_requests
  set status = 'resolved', resolved_at = now(), resolution_summary = nullif(left(v_summary, 2000), ''), updated_at = now()
  where id = p_request_id
  returning * into v_req;
  update public.support_conversations set status = 'resolved', updated_at = now() where request_id = p_request_id;
  if v_req.support_ticket_id is not null then
    update public.support_tickets
    set status = 'resolved', resolution_note = nullif(left(v_summary, 4000), ''),
        resolved_at = now(), resolved_by = v_uid, updated_at = now()
    where id = v_req.support_ticket_id;
  end if;
  insert into public.notifications (user_id, title, body, payload)
  values (
    v_req.user_id, 'Support request resolved',
    'Your support request was resolved. Please rate your experience.',
    jsonb_build_object('kind', 'support_resolved', 'request_id', v_req.id, 'reference', v_req.reference_code)
  );
  update public.support_agent_presence
  set status = 'available', updated_at = now()
  where user_id = v_uid and status = 'busy'
    and not exists (
      select 1 from public.support_requests
      where assigned_agent_id = v_uid and id <> p_request_id
        and status in ('connected', 'in_conversation', 'waiting_for_user')
    );
  perform public.log_admin_activity(
    'support_request_resolved', v_req.user_id,
    jsonb_build_object('request_id', v_req.id, 'reference', v_req.reference_code,
                       'summary', left(v_summary, 500), 'ticket_id', v_req.support_ticket_id)
  );
  return to_jsonb(v_req);
end;
$$;

create or replace function public.admin_add_support_internal_note(p_request_id uuid, p_note text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('support', 2);
  v_role_key text := public.admin_canonical_role(v_role);
  v_row public.support_internal_notes%rowtype;
  v_req public.support_requests%rowtype;
  v_note text := trim(coalesce(p_note, ''));
begin
  if length(v_note) < 1 then
    raise exception using errcode = '22023', message = 'NOTE_REQUIRED';
  end if;
  select * into v_req from public.support_requests where id = p_request_id;
  if not found then
    raise exception using errcode = 'P0002', message = 'REQUEST_NOT_FOUND';
  end if;
  if v_role_key = 'support_agent' and v_req.assigned_agent_id is distinct from v_uid then
    raise exception using errcode = '42501', message = 'NOT_ASSIGNED_TO_REQUEST';
  end if;
  insert into public.support_internal_notes (request_id, ticket_id, agent_id, note)
  values (p_request_id, v_req.support_ticket_id, v_uid, left(v_note, 4000))
  returning * into v_row;
  perform public.log_admin_activity(
    'support_internal_note', v_req.user_id,
    jsonb_build_object('request_id', v_req.id, 'reference', v_req.reference_code,
                       'note_id', v_row.id, 'has_note', true)
  );
  return to_jsonb(v_row);
end;
$$;

create or replace function public.admin_list_support_internal_notes(p_request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('support', 1);
  v_role_key text := public.admin_canonical_role(v_role);
  v_req public.support_requests%rowtype;
  v_rows jsonb;
begin
  select * into v_req from public.support_requests where id = p_request_id;
  if not found then
    raise exception using errcode = 'P0002', message = 'REQUEST_NOT_FOUND';
  end if;
  if v_role_key = 'support_agent' and v_req.assigned_agent_id is distinct from v_uid then
    raise exception using errcode = '42501', message = 'ACCESS_DENIED';
  end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
  into v_rows
  from (
    select n.*, p.display_name, p.email
    from public.support_internal_notes as n
    left join public.profiles as p on p.id = n.agent_id
    where n.request_id = p_request_id
    order by n.created_at desc
    limit 100
  ) as x;
  return jsonb_build_object('items', v_rows);
end;
$$;

create or replace function public.admin_support_analytics()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.assert_admin_section('support', 1);
  v_result jsonb;
begin
  select jsonb_build_object(
    'total_requests', (select count(*) from public.support_requests),
    'waiting_requests', (select count(*) from public.support_requests where status in ('submitted', 'waiting')),
    'active_conversations', (select count(*) from public.support_requests where status in ('connected', 'in_conversation', 'waiting_for_user')),
    'resolved_requests', (select count(*) from public.support_requests where status = 'resolved'),
    'rejected_requests', (select count(*) from public.support_requests where status = 'rejected'),
    'avg_rating', (select coalesce(round(avg(rating)::numeric, 2), 0) from public.support_ratings),
    'ratings_count', (select count(*) from public.support_ratings),
    'resolved_with_rating', (select count(*) from public.support_ratings),
    'avg_resolution_minutes', (
      select coalesce(round(avg(extract(epoch from (resolved_at - requested_at)) / 60)::numeric, 1), 0)
      from public.support_requests where resolved_at is not null
    ),
    'recent_ratings', (
      select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb) from (
        select r.id, r.request_id, r.rating, r.feedback, r.issue_resolved, r.created_at,
               r.agent_id, p.display_name as user_name, a.display_name as agent_name,
               sr.reference_code as request_reference
        from public.support_ratings as r
        left join public.profiles as p on p.id = r.user_id
        left join public.profiles as a on a.id = r.agent_id
        left join public.support_requests as sr on sr.id = r.request_id
        order by r.created_at desc
        limit 10
      ) as x
    ),
    'tickets', jsonb_build_object(
      'total', (select count(*) from public.support_tickets),
      'open', (select count(*) from public.support_tickets where status = 'open'),
      'in_review', (select count(*) from public.support_tickets where status = 'in_review'),
      'waiting_for_user', (select count(*) from public.support_tickets where status = 'waiting_for_user'),
      'resolved', (select count(*) from public.support_tickets where status = 'resolved'),
      'closed', (select count(*) from public.support_tickets where status = 'closed')
    ),
    'agents', jsonb_build_object(
      'active', (
        select count(*) from public.admin_users
        where is_active and public.admin_canonical_role(role) in ('support_agent', 'support_manager')
      ),
      'online', (select count(*) from public.support_agent_presence where status in ('available', 'busy')),
      'available', (select count(*) from public.support_agent_presence where status = 'available'),
      'busy', (select count(*) from public.support_agent_presence where status = 'busy'),
      'limit', public.admin_support_agent_limit()
    )
  ) into v_result;
  return v_result || jsonb_build_object('caller_role', v_role);
end;
$$;

create or replace function public.admin_list_support_agents()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.assert_admin_section('support', 1);
  v_items jsonb;
  v_limit integer := public.admin_support_agent_limit();
begin
  select coalesce(jsonb_agg(to_jsonb(x) order by x.display_name), '[]'::jsonb)
  into v_items
  from (
    select a.user_id,
           coalesce(nullif(p.display_name, ''), p.email, a.user_id::text) as display_name,
           p.email, p.cricket_user_id,
           public.admin_canonical_role(a.role) as role,
           public.admin_role_label(a.role) as role_label,
           a.is_active,
           coalesce(pr.status, 'offline') as presence,
           pr.updated_at as presence_updated_at,
           (select count(*)::integer from public.support_requests as r
            where r.assigned_agent_id = a.user_id
              and r.status in ('connected', 'in_conversation', 'waiting_for_user')) as active_chats,
           (select count(*)::integer from public.support_requests as r
            where r.assigned_agent_id = a.user_id and r.status = 'resolved') as resolved_chats
    from public.admin_users as a
    left join public.profiles as p on p.id = a.user_id
    left join public.support_agent_presence as pr on pr.user_id = a.user_id
    where a.is_active
      and public.admin_section_level(public.admin_canonical_role(a.role), 'support') >= 2
  ) as x;
  return jsonb_build_object(
    'agents', v_items,
    'limit', v_limit,
    'active_count', jsonb_array_length(v_items),
    'caller_role', v_role
  );
end;
$$;

create or replace function public.admin_set_my_presence(p_status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('support', 1);
  v_status text := lower(trim(coalesce(p_status, '')));
  v_row public.support_agent_presence%rowtype;
begin
  if v_status not in ('available', 'busy', 'away', 'offline') then
    raise exception using errcode = '22023', message = 'INVALID_PRESENCE';
  end if;
  insert into public.support_agent_presence (user_id, status, updated_at)
  values (v_uid, v_status, now())
  on conflict (user_id) do update set status = excluded.status, updated_at = now()
  returning * into v_row;
  perform public.log_admin_activity(
    'support_agent_presence', null,
    jsonb_build_object('status', v_status, 'role', v_role)
  );
  return to_jsonb(v_row);
end;
$$;

-- ---------------------------------------------------------------------
-- 9. Security & Backend live posture overview
-- ---------------------------------------------------------------------
create or replace function public.admin_security_overview()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text := public.assert_admin_section('security', 1);
  v_tables jsonb;
  v_functions jsonb;
  v_checks jsonb;
  v_counts jsonb;
begin
  select coalesce(jsonb_agg(to_jsonb(x) order by x.table_name), '[]'::jsonb)
  into v_tables
  from (
    select c.relname as table_name,
           c.relrowsecurity as rls_enabled,
           c.relforcerowsecurity as force_rls,
           (select count(*)::integer from pg_policies as pp
            where pp.schemaname = 'public' and pp.tablename = c.relname) as policy_count,
           has_table_privilege('anon', c.oid, 'SELECT') as anon_select,
           has_table_privilege('authenticated', c.oid, 'SELECT') as authenticated_select,
           has_table_privilege('authenticated', c.oid, 'INSERT') as authenticated_insert,
           has_table_privilege('authenticated', c.oid, 'UPDATE') as authenticated_update,
           has_table_privilege('authenticated', c.oid, 'DELETE') as authenticated_delete
    from pg_class as c
    join pg_namespace as n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relkind = 'r'
      and c.relname in (
        'admin_users', 'admin_role_permissions', 'support_agent_presence',
        'support_tickets', 'support_messages', 'support_requests',
        'support_conversations', 'support_chat_messages', 'support_ratings',
        'support_internal_notes', 'notifications', 'profiles',
        'account_suspensions', 'suspension_appeals', 'moderation_warnings',
        'moderation_audit_logs', 'admin_activity_logs', 'system_settings',
        'cooldown_settings', 'form_submissions', 'player_reports',
        'team_reports', 'chat_violations', 'account_restrictions', 'penalty_records'
      )
  ) as x;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.name, x.args), '[]'::jsonb)
  into v_functions
  from (
    select p.proname as name,
           pg_get_function_identity_arguments(p.oid) as args,
           p.prosecdef as security_definer,
           exists (
             select 1 from unnest(coalesce(p.proconfig, '{}'::text[])) as cfg
             where cfg ilike 'search_path=%'
           ) as search_path_set,
           has_function_privilege('anon', p.oid, 'EXECUTE') as anon_execute,
           has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated_execute
    from pg_proc as p
    join pg_namespace as n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prokind = 'f'
      and (p.proname like 'admin\_%' escape '\' or p.proname like 'support\_%' escape '\'
           or p.proname in ('create_support_request', 'get_my_support_requests',
                            'get_support_conversation', 'post_support_chat_message',
                            'resolve_support_request', 'submit_support_rating',
                            'add_support_message', 'assert_admin', 'get_my_admin_profile'))
  ) as x;

  select count(*)::integer into v_counts
  from public.admin_users where is_active;

  v_checks := jsonb_build_array(
    jsonb_build_object('label', 'admin_role_permissions table exists and is seeded',
      'ok', to_regclass('public.admin_role_permissions') is not null
        and (select count(*) from public.admin_role_permissions) = 105),
    jsonb_build_object('label', 'notifications.payload column exists',
      'ok', exists (select 1 from information_schema.columns
                    where table_schema = 'public' and table_name = 'notifications' and column_name = 'payload')),
    jsonb_build_object('label', 'support_tickets live-support columns exist',
      'ok', exists (select 1 from information_schema.columns
                    where table_schema = 'public' and table_name = 'support_tickets' and column_name = 'assigned_admin_id')),
    jsonb_build_object('label', 'admin_users.note column exists',
      'ok', exists (select 1 from information_schema.columns
                    where table_schema = 'public' and table_name = 'admin_users' and column_name = 'note')),
    jsonb_build_object('label', 'Exactly one active Super Admin',
      'ok', (select count(*) from public.admin_users
             where is_active and public.admin_canonical_role(role) = 'super_admin') = 1),
    jsonb_build_object('label', 'Support internal notes are RPC-only (no direct table DML)',
      'ok', not has_table_privilege('authenticated', 'public.support_internal_notes', 'INSERT')
        and not has_table_privilege('authenticated', 'public.support_internal_notes', 'SELECT')),
    jsonb_build_object('label', 'Support staff within configured limit',
      'ok', (select count(*) from public.admin_users
             where is_active and public.admin_canonical_role(role) in ('support_agent', 'support_manager'))
        <= public.admin_support_agent_limit())
  );

  return jsonb_build_object(
    'role', v_role,
    'role_label', public.admin_role_label(v_role),
    'permissions', coalesce((
      select jsonb_object_agg(section, level) from public.admin_role_permissions where role_key = v_role
    ), '{}'::jsonb),
    'counts', jsonb_build_object(
      'active_admins', v_counts,
      'active_super_admins', (select count(*)::integer from public.admin_users
        where is_active and public.admin_canonical_role(role) = 'super_admin'),
      'active_support_agents', (select count(*)::integer from public.admin_users
        where is_active and public.admin_canonical_role(role) in ('support_agent', 'support_manager')),
      'support_agent_limit', public.admin_support_agent_limit(),
      'admin_functions', jsonb_array_length(v_functions)
    ),
    'checks', v_checks,
    'tables', v_tables,
    'functions', v_functions
  );
end;
$$;

-- ---------------------------------------------------------------------
-- 10. Function grants: authenticated only, never anon/public
-- ---------------------------------------------------------------------
revoke all on function public.admin_canonical_role(text) from public, anon;
grant execute on function public.admin_canonical_role(text) to authenticated;
revoke all on function public.admin_role(uuid) from public, anon;
grant execute on function public.admin_role(uuid) to authenticated;
revoke all on function public.admin_role_rank(text) from public, anon;
grant execute on function public.admin_role_rank(text) to authenticated;
revoke all on function public.admin_role_label(text) from public, anon;
grant execute on function public.admin_role_label(text) to authenticated;
revoke all on function public.admin_section_level(text,text) from public, anon;
grant execute on function public.admin_section_level(text,text) to authenticated;
revoke all on function public.admin_is_support_lead(text) from public, anon;
grant execute on function public.admin_is_support_lead(text) to authenticated;
revoke all on function public.admin_support_agent_limit() from public, anon;
grant execute on function public.admin_support_agent_limit() to authenticated;
revoke all on function public.assert_admin(text) from public, anon;
grant execute on function public.assert_admin(text) to authenticated;
revoke all on function public.assert_admin_section(text,integer) from public, anon;
grant execute on function public.assert_admin_section(text,integer) to authenticated;
revoke all on function public.assert_admin_any_section(text[],integer) from public, anon;
grant execute on function public.assert_admin_any_section(text[],integer) to authenticated;
revoke all on function public.get_my_admin_profile() from public, anon;
grant execute on function public.get_my_admin_profile() to authenticated;
revoke all on function public.admin_list_admins() from public, anon;
grant execute on function public.admin_list_admins() to authenticated;
revoke all on function public.admin_get_role_permissions() from public, anon;
grant execute on function public.admin_get_role_permissions() to authenticated;
revoke all on function public.admin_find_user_by_email(text) from public, anon;
grant execute on function public.admin_find_user_by_email(text) to authenticated;
revoke all on function public.admin_assign_admin_role(uuid,text,boolean,text) from public, anon;
grant execute on function public.admin_assign_admin_role(uuid,text,boolean,text) to authenticated;
revoke all on function public.admin_list_notification_center(text,text,integer,integer) from public, anon;
grant execute on function public.admin_list_notification_center(text,text,integer,integer) to authenticated;
revoke all on function public.admin_mark_notification_read(uuid,boolean) from public, anon;
grant execute on function public.admin_mark_notification_read(uuid,boolean) to authenticated;
revoke all on function public.admin_get_notification_detail(uuid) from public, anon;
grant execute on function public.admin_get_notification_detail(uuid) to authenticated;
revoke all on function public.admin_notifications_unread_count() from public, anon;
grant execute on function public.admin_notifications_unread_count() to authenticated;
revoke all on function public.admin_get_audit_log_detail(uuid) from public, anon;
grant execute on function public.admin_get_audit_log_detail(uuid) to authenticated;
revoke all on function public.admin_get_report_detail(uuid) from public, anon;
grant execute on function public.admin_get_report_detail(uuid) to authenticated;
revoke all on function public.admin_update_report(uuid,text,text,text) from public, anon;
grant execute on function public.admin_update_report(uuid,text,text,text) to authenticated;
revoke all on function public.admin_get_team_detail(uuid) from public, anon;
grant execute on function public.admin_get_team_detail(uuid) to authenticated;
revoke all on function public.admin_get_appeal_detail(uuid) from public, anon;
grant execute on function public.admin_get_appeal_detail(uuid) to authenticated;
revoke all on function public.admin_get_suspension_detail(uuid) from public, anon;
grant execute on function public.admin_get_suspension_detail(uuid) to authenticated;
revoke all on function public.admin_list_support_tickets(text,text,integer,integer) from public, anon;
grant execute on function public.admin_list_support_tickets(text,text,integer,integer) to authenticated;
revoke all on function public.admin_get_support_ticket(uuid) from public, anon;
grant execute on function public.admin_get_support_ticket(uuid) to authenticated;
revoke all on function public.admin_get_support_ticket_detail(uuid) from public, anon;
grant execute on function public.admin_get_support_ticket_detail(uuid) to authenticated;
revoke all on function public.admin_update_support_ticket(uuid,text,text,uuid,text) from public, anon;
grant execute on function public.admin_update_support_ticket(uuid,text,text,uuid,text) to authenticated;
revoke all on function public.admin_reply_support_ticket(uuid,text,boolean) from public, anon;
grant execute on function public.admin_reply_support_ticket(uuid,text,boolean) to authenticated;
revoke all on function public.admin_list_support_requests(text) from public, anon;
grant execute on function public.admin_list_support_requests(text) to authenticated;
revoke all on function public.admin_accept_support_request(uuid) from public, anon;
grant execute on function public.admin_accept_support_request(uuid) to authenticated;
revoke all on function public.admin_reject_support_request(uuid,text) from public, anon;
grant execute on function public.admin_reject_support_request(uuid,text) to authenticated;
revoke all on function public.get_support_conversation(uuid) from public, anon;
grant execute on function public.get_support_conversation(uuid) to authenticated;
revoke all on function public.post_support_chat_message(uuid,text) from public, anon;
grant execute on function public.post_support_chat_message(uuid,text) to authenticated;
revoke all on function public.resolve_support_request(uuid,text) from public, anon;
grant execute on function public.resolve_support_request(uuid,text) to authenticated;
revoke all on function public.admin_add_support_internal_note(uuid,text) from public, anon;
grant execute on function public.admin_add_support_internal_note(uuid,text) to authenticated;
revoke all on function public.admin_list_support_internal_notes(uuid) from public, anon;
grant execute on function public.admin_list_support_internal_notes(uuid) to authenticated;
revoke all on function public.admin_support_analytics() from public, anon;
grant execute on function public.admin_support_analytics() to authenticated;
revoke all on function public.admin_list_support_agents() from public, anon;
grant execute on function public.admin_list_support_agents() to authenticated;
revoke all on function public.admin_set_my_presence(text) from public, anon;
grant execute on function public.admin_set_my_presence(text) to authenticated;
revoke all on function public.admin_security_overview() from public, anon;
grant execute on function public.admin_security_overview() to authenticated;
revoke all on function public.admin_dashboard_stats(timestamptz,timestamptz) from public, anon;
grant execute on function public.admin_dashboard_stats(timestamptz,timestamptz) to authenticated;
revoke all on function public.admin_list_form_submissions(text,text,timestamptz,timestamptz,integer,integer) from public, anon;
grant execute on function public.admin_list_form_submissions(text,text,timestamptz,timestamptz,integer,integer) to authenticated;
revoke all on function public.admin_get_form_submission(uuid) from public, anon;
grant execute on function public.admin_get_form_submission(uuid) to authenticated;
revoke all on function public.admin_list_reports(text,text,text,integer,integer) from public, anon;
grant execute on function public.admin_list_reports(text,text,text,integer,integer) to authenticated;
revoke all on function public.admin_list_teams(text,boolean,integer,integer) from public, anon;
grant execute on function public.admin_list_teams(text,boolean,integer,integer) to authenticated;
revoke all on function public.admin_list_users(text,text,integer,integer) from public, anon;
grant execute on function public.admin_list_users(text,text,integer,integer) to authenticated;
revoke all on function public.admin_get_user_detail(uuid) from public, anon;
grant execute on function public.admin_get_user_detail(uuid) to authenticated;
revoke all on function public.admin_list_appeals(text,text,integer,integer) from public, anon;
grant execute on function public.admin_list_appeals(text,text,integer,integer) to authenticated;
revoke all on function public.admin_list_suspensions(text,text,integer,integer) from public, anon;
grant execute on function public.admin_list_suspensions(text,text,integer,integer) to authenticated;
revoke all on function public.admin_list_warnings(text,integer,integer) from public, anon;
grant execute on function public.admin_list_warnings(text,integer,integer) to authenticated;
revoke all on function public.admin_list_penalties(text,text,integer,integer) from public, anon;
grant execute on function public.admin_list_penalties(text,text,integer,integer) to authenticated;
revoke all on function public.admin_list_restrictions(boolean,text,integer,integer) from public, anon;
grant execute on function public.admin_list_restrictions(boolean,text,integer,integer) to authenticated;
revoke all on function public.admin_list_notifications(text,integer,integer) from public, anon;
grant execute on function public.admin_list_notifications(text,integer,integer) to authenticated;
revoke all on function public.admin_list_audit_logs(text,integer,integer) from public, anon;
grant execute on function public.admin_list_audit_logs(text,integer,integer) to authenticated;
revoke all on function public.admin_list_system_settings() from public, anon;
grant execute on function public.admin_list_system_settings() to authenticated;
revoke all on function public.admin_list_cooldown_settings() from public, anon;
grant execute on function public.admin_list_cooldown_settings() to authenticated;
revoke all on function public.admin_get_api_config() from public, anon;
grant execute on function public.admin_get_api_config() to authenticated;
revoke all on function public.admin_list_notifications(text,integer,integer) from public, anon;
grant execute on function public.admin_list_notifications(text,integer,integer) to authenticated;
revoke all on function public.admin_update_form_submission(uuid,text,text) from public, anon;
grant execute on function public.admin_update_form_submission(uuid,text,text) to authenticated;
revoke all on function public.admin_archive_team(uuid,boolean,text) from public, anon;
grant execute on function public.admin_archive_team(uuid,boolean,text) to authenticated;
revoke all on function public.admin_warn_user(uuid,text,text) from public, anon;
grant execute on function public.admin_warn_user(uuid,text,text) to authenticated;
revoke all on function public.admin_set_suspension(uuid,numeric,text,text) from public, anon;
grant execute on function public.admin_set_suspension(uuid,numeric,text,text) to authenticated;
revoke all on function public.admin_adjust_suspension(uuid,timestamptz,text) from public, anon;
grant execute on function public.admin_adjust_suspension(uuid,timestamptz,text) to authenticated;
revoke all on function public.admin_unsuspend_user(uuid,text) from public, anon;
grant execute on function public.admin_unsuspend_user(uuid,text) to authenticated;
revoke all on function public.admin_set_permanent_ban(uuid,text,text,text) from public, anon;
grant execute on function public.admin_set_permanent_ban(uuid,text,text,text) to authenticated;
revoke all on function public.admin_set_deactivation(uuid,boolean,text,text) from public, anon;
grant execute on function public.admin_set_deactivation(uuid,boolean,text,text) to authenticated;
revoke all on function public.admin_set_account_restriction(uuid,text,boolean,text,timestamptz) from public, anon;
grant execute on function public.admin_set_account_restriction(uuid,text,boolean,text,timestamptz) to authenticated;
revoke all on function public.admin_decide_appeal(uuid,text,text) from public, anon;
grant execute on function public.admin_decide_appeal(uuid,text,text) to authenticated;
revoke all on function public.admin_send_notification(uuid,text,text) from public, anon;
grant execute on function public.admin_send_notification(uuid,text,text) to authenticated;
revoke all on function public.admin_set_system_setting(text,jsonb) from public, anon;
grant execute on function public.admin_set_system_setting(text,jsonb) to authenticated;
revoke all on function public.admin_update_cooldown_setting(text,bigint,integer,boolean) from public, anon;
grant execute on function public.admin_update_cooldown_setting(text,bigint,integer,boolean) to authenticated;
revoke all on function public.admin_set_api_integration(text,boolean,text) from public, anon;
grant execute on function public.admin_set_api_integration(text,boolean,text) to authenticated;

-- ---------------------------------------------------------------------
-- 11. Realtime publication for ticket/queue updates (best-effort)
-- ---------------------------------------------------------------------
do $$ begin
  alter publication supabase_realtime add table public.support_messages;
exception when duplicate_object then null; when others then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.support_requests;
exception when duplicate_object then null; when others then null; end $$;
