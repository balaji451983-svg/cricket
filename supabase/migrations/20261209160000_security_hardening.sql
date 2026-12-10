revoke execute on function public.handle_new_auth_user() from public, anon, authenticated;

drop policy if exists "gemini_admins_no_client_access" on public.gemini_admins;
create policy "gemini_admins_no_client_access"
  on public.gemini_admins
  for all
  to anon, authenticated
  using (false)
  with check (false);
