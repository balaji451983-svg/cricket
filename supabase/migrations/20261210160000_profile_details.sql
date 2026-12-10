alter table public.profiles
  add column if not exists gender text;

create or replace function public.sync_auth_user_profile_email()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.email is distinct from old.email then
    update public.profiles
    set email = new.email, updated_at = now()
    where id = new.id;
  end if;
  return new;
end;
$$;

revoke all on function public.sync_auth_user_profile_email() from public, anon, authenticated;

drop trigger if exists sync_auth_email_to_profile on auth.users;
create trigger sync_auth_email_to_profile
  after update of email on auth.users
  for each row execute function public.sync_auth_user_profile_email();
