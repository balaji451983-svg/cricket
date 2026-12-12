-- Records explicit acceptance of the platform policies (version + timestamp).
create table if not exists public.user_policy_consents (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  policy_version text not null,
  accepted_at timestamptz not null default now(),
  constraint user_policy_consents_unique_version unique (user_id, policy_version)
);

create index if not exists user_policy_consents_user_idx
  on public.user_policy_consents (user_id, accepted_at desc);

alter table public.user_policy_consents enable row level security;

drop policy if exists "user_policy_consents_select_own" on public.user_policy_consents;
create policy "user_policy_consents_select_own"
  on public.user_policy_consents for select
  using (auth.uid() = user_id);

drop policy if exists "user_policy_consents_insert_own" on public.user_policy_consents;
create policy "user_policy_consents_insert_own"
  on public.user_policy_consents for insert
  with check (auth.uid() = user_id);

notify pgrst, 'reload schema';
