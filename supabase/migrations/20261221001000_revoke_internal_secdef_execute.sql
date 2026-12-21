-- Security hardening: PostgreSQL grants EXECUTE on new functions to PUBLIC by
-- default, so internal SECURITY DEFINER helpers were callable by anon (and in
-- some cases authenticated) even though no client code calls them.
--
--   notify_moderation_user / notify_supervisors -> could spam any user
--   assert_account_active                       -> suspension-state oracle
--   expire_moderation_records                   -> maintenance-only
--   enforce_* trigger helpers                   -> internal only
--   assert_* guard helpers                     -> internal only
--
-- Owner (postgres) keeps EXECUTE, so SECURITY DEFINER callers and triggers are
-- unaffected. Intentional public functions (lookup_suspension_status,
-- verify_match_pass, verify_match_ticket, is_cricket_user_id_available) are
-- deliberately NOT touched.

do $$
declare
  r record;
begin
  for r in
    select p.oid::regprocedure as signature
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prosecdef
      and (p.proname like 'enforce\_%' escape '\')
  loop
    execute format('revoke execute on function %s from public, anon', r.signature);
  end loop;

  for r in
    select p.oid::regprocedure as signature
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prosecdef
      and (p.proname like 'assert\_%' escape '\'
        or p.proname like 'notify\_%' escape '\'
        or p.proname = 'expire_moderation_records')
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', r.signature);
  end loop;
end
$$;
