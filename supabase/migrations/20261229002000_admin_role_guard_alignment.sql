-- Align manually bootstrapped admin guards with the v2 multi-role model.
-- Keeps exactly one active Super Admin while permitting other active admin roles.
-- Also synchronizes the legacy admin_profiles mirror for all supported roles and
-- corrects RPC volatility where the functions call expire_moderation_records().
-- This is additive/forward-only; it does not delete admin accounts or records.

begin;

create or replace function public.enforce_single_active_admin()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_count integer;
begin
  if new.is_active = true and public.admin_canonical_role(new.role) = 'super_admin' then
    select count(*) into v_count
    from public.admin_users
    where is_active = true
      and public.admin_canonical_role(role) = 'super_admin'
      and user_id <> new.user_id;
    if v_count > 0 then
      raise exception using errcode = '23514', message = 'SINGLE_SUPER_ADMIN_ONLY';
    end if;
  end if;
  return new;
end;
$function$;

alter table public.admin_profiles
  drop constraint if exists admin_profiles_role_check;
alter table public.admin_profiles
  add constraint admin_profiles_role_check check (
    role = any (array[
      'super_admin', 'admin', 'moderator', 'support_manager', 'support_agent',
      'read_only', 'operations_manager', 'finance_monitor', 'audit_monitor'
    ]::text[])
  );

-- These functions call expire_moderation_records(), which performs UPDATEs.
-- STABLE RPCs are executed in a read-only transaction by PostgREST and failed
-- with SQLSTATE 25006; VOLATILE is required for their existing side effect.
alter function public.admin_dashboard_stats(timestamptz, timestamptz) volatile;
alter function public.admin_list_users(text, text, integer, integer) volatile;
alter function public.admin_list_suspensions(text, text, integer, integer) volatile;

commit;
