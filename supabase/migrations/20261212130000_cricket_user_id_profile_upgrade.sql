-- Cricket User ID + profile alignment, additive.
begin;

alter table public.profiles
  add column if not exists cricket_user_id text;

-- Canonical, case-insensitive uniqueness. NULL allows gradual migration of
-- existing accounts; every newly registered account can choose a unique ID.
create unique index if not exists profiles_cricket_user_id_lower_uidx
  on public.profiles (lower(cricket_user_id))
  where cricket_user_id is not null and btrim(cricket_user_id) <> '';

alter table public.profiles
  drop constraint if exists profiles_cricket_user_id_format_check;
alter table public.profiles
  add constraint profiles_cricket_user_id_format_check
  check (
    cricket_user_id is null
    or (
      cricket_user_id = btrim(cricket_user_id)
      and cricket_user_id ~ '^[A-Za-z0-9][A-Za-z0-9_.-]{2,29}$'
    )
  );

-- Replace only the profile-creation hook; all other triggers on auth.users
-- are independent. Existing profiles are not modified or deleted.
create or replace function public.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cricket_user_id text;
begin
  v_cricket_user_id := nullif(btrim(coalesce(new.raw_user_meta_data ->> 'cricket_user_id', '')), '');
  insert into public.profiles (id, email, display_name, phone, cricket_user_id)
  values (
    new.id,
    new.email,
    coalesce(nullif(btrim(new.raw_user_meta_data ->> 'display_name'), ''), ''),
    nullif(btrim(coalesce(new.raw_user_meta_data ->> 'phone', '')), ''),
    v_cricket_user_id
  )
  on conflict (id) do nothing;
  return new;
end;
$$;
revoke all on function public.handle_new_auth_user() from public, anon, authenticated;

-- Secure lookup availability. This returns ONLY a boolean; it never returns
-- email, phone, profile data or suspension data. Frontend can check availability
-- but final uniqueness remains enforced atomically by the database.
create or replace function public.is_cricket_user_id_available(p_cricket_user_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select
    btrim(coalesce(p_cricket_user_id, '')) ~ '^[A-Za-z0-9][A-Za-z0-9_.-]{2,29}$'
    and not exists (
      select 1 from public.profiles
      where lower(cricket_user_id) = lower(btrim(p_cricket_user_id))
    );
$$;
revoke all on function public.is_cricket_user_id_available(text) from public;
grant execute on function public.is_cricket_user_id_available(text) to anon, authenticated;

notify pgrst, 'reload schema';
commit;
