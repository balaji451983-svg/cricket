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
  v_target public.admin_users%rowtype;
  v_role text := coalesce(nullif(trim(p_role),''), 'support_agent');
  v_super_count integer;
  v_support_count integer;
  v_limit integer := 3;
begin
  perform public.assert_admin('super_admin');
  if p_user_id is null then raise exception using errcode='22023', message='USER_NOT_FOUND'; end if;
  if v_role not in ('super_admin','admin','moderator','support_manager','support_agent','read_only') then
    raise exception using errcode='22023', message='INVALID_ADMIN_ROLE'; end if;
  if not exists(select 1 from public.profiles where id = p_user_id) then raise exception using errcode='22023', message='USER_NOT_FOUND'; end if;
  if coalesce(trim(p_reason),'') = '' then raise exception using errcode='22023', message='REASON_REQUIRED'; end if;

  select count(*)::int into v_super_count from public.admin_users where role='super_admin' and is_active = true and user_id <> p_user_id;
  if v_role = 'super_admin' and coalesce(p_active,true) = true and v_super_count >= 1 then
    raise exception using errcode='23514', message='SINGLE_SUPER_ADMIN_ONLY';
  end if;
  if exists (select 1 from public.admin_users where user_id=p_user_id and role='super_admin' and is_active=true)
     and (v_role <> 'super_admin' or coalesce(p_active,true)=false)
     and v_super_count < 1 then
    raise exception using errcode='23514', message='SINGLE_SUPER_ADMIN_ONLY';
  end if;

  if v_role in ('support_agent','support_manager') and coalesce(p_active,true)=true then
    select coalesce((value::text)::int, 3) into v_limit from public.system_settings where key='max_support_agents';
    if v_limit is null or v_limit < 1 then v_limit := 3; end if;
    select count(*)::int into v_support_count from public.admin_users
      where role in ('support_agent','support_manager') and is_active=true and user_id <> p_user_id;
    if v_support_count >= v_limit then
      raise exception using errcode='23514', message='SUPPORT_AGENT_LIMIT_REACHED';
    end if;
  end if;

  insert into public.admin_users (user_id, role, is_active, created_by, note)
  values (p_user_id, v_role, coalesce(p_active,true), v_uid, left(trim(p_reason), 500))
  on conflict (user_id) do update
    set role = excluded.role,
        is_active = excluded.is_active,
        note = excluded.note,
        updated_at = now()
  returning * into v_target;

  perform public.log_admin_activity(case when v_target.is_active then 'admin_role_assigned' else 'admin_role_deactivated' end, v_target.user_id,
    jsonb_build_object('role', v_target.role, 'active', v_target.is_active, 'reason', left(trim(p_reason),500)));

  return jsonb_build_object('user_id', v_target.user_id, 'role', v_target.role, 'is_active', v_target.is_active);
end;
$$;

insert into public.system_settings(key, label, description, value, is_secret)
values ('max_support_agents', 'Max Support Agents', 'Maximum active support agents/managers', '3'::jsonb, false)
on conflict (key) do nothing;
