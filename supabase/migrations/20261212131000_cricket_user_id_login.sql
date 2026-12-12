-- Service-role-only lookup used inside a server-side Edge Function.
-- It intentionally cannot be called by anon or authenticated clients.
begin;

create or replace function public.get_cricket_user_id_login_email(p_cricket_user_id text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select profile.email
  from public.profiles as profile
  where lower(profile.cricket_user_id) = lower(btrim(coalesce(p_cricket_user_id, '')))
    and btrim(profile.cricket_user_id) <> ''
  limit 1;
$$;
revoke all on function public.get_cricket_user_id_login_email(text) from public, anon, authenticated;
grant execute on function public.get_cricket_user_id_login_email(text) to service_role;

notify pgrst, 'reload schema';
commit;
