-- Compatibility + named structures requested for the anti-abuse workflow.
begin;

create table if not exists public.community_guidelines (
  id uuid primary key default gen_random_uuid(),
  version text not null unique,
  rules jsonb not null check (jsonb_typeof(rules) = 'array'),
  policy_version text not null default '2026-12-12',
  published_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

insert into public.community_guidelines (version, rules, policy_version)
values (
  '2026-12-12',
  '[
    "Respect all players and teams.",
    "Do not use abusive language.",
    "Do not harass or threaten other users.",
    "Do not send sexual or inappropriate content.",
    "Do not spam or repeatedly disturb users.",
    "Do not share another person’s private information.",
    "Do not use the chat system for scams or malicious activities.",
    "Keep conversations respectful and appropriate.",
    "Follow cricket platform rules.",
    "Repeated violations may result in temporary account suspension."
  ]'::jsonb,
  '2026-12-12'
)
on conflict (version) do nothing;

alter table public.community_guidelines enable row level security;
drop policy if exists "community_guidelines_public_read" on public.community_guidelines;
create policy "community_guidelines_public_read" on public.community_guidelines for select using (true);
drop policy if exists "community_guidelines_supervisor_update" on public.community_guidelines;
create policy "community_guidelines_supervisor_update" on public.community_guidelines
  for update to authenticated using (public.is_supervisor()) with check (public.is_supervisor());
grant select on public.community_guidelines to anon, authenticated;
revoke insert, update, delete on public.community_guidelines from anon;
revoke insert, delete on public.community_guidelines from authenticated;

create or replace view public.supervisor_actions
with (security_invoker = true)
as
  select id, actor_id as supervisor_id, action, target_user_id, detail, created_at
  from public.moderation_audit_logs
  where actor_id is not null;
revoke all on public.supervisor_actions from anon;
grant select on public.supervisor_actions to authenticated;

create or replace view public.user_notifications
with (security_invoker = true)
as
  select id, user_id, title, body, read_at, created_at
  from public.notifications;
revoke all on public.user_notifications from anon;
grant select on public.user_notifications to authenticated;

commit;
