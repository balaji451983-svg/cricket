-- ============================================================================
-- BATZILO — Policy Center, moderation, suspension and customization schema.
-- Additive only. Apply with the Supabase SQL Editor (paste the whole file).
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- Supervisor allow-list. Add the owner's Supabase Auth email here.
-- ---------------------------------------------------------------------------
create table if not exists public.supervisor_emails (
  email text primary key check (email = lower(email)),
  created_at timestamptz not null default now()
);
insert into public.supervisor_emails (email)
values ('laxmananoffical@gmail.com')
on conflict (email) do nothing;

create or replace function public.is_supervisor()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.supervisor_emails as supervisor
    where supervisor.email = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;
revoke all on function public.is_supervisor() from public, anon;
grant execute on function public.is_supervisor() to authenticated;

-- ---------------------------------------------------------------------------
-- Policy registry and versioned acceptances.
-- ---------------------------------------------------------------------------
create table if not exists public.policy_documents (
  slug text primary key,
  title text not null,
  summary text not null default '',
  category text not null default 'policy',
  version text not null default '2026-12-12',
  sort_order integer not null default 0,
  is_published boolean not null default true,
  updated_at timestamptz not null default now()
);

create table if not exists public.policy_versions (
  id uuid primary key default gen_random_uuid(),
  policy_slug text not null references public.policy_documents(slug) on delete cascade,
  version text not null,
  changelog text not null default '',
  published_at timestamptz not null default now(),
  unique (policy_slug, version)
);

create table if not exists public.policy_acceptances (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  policy_slug text not null,
  policy_version text not null,
  accepted_at timestamptz not null default now(),
  unique (user_id, policy_slug, policy_version)
);
create index if not exists policy_acceptances_user_idx
  on public.policy_acceptances (user_id, accepted_at desc);

insert into public.policy_documents (slug, title, summary, category, version, sort_order) values
  ('terms', 'Terms & Conditions', 'The agreement that governs every BATZILO account, team and match.', 'policy', '2026-12-12', 1),
  ('community-guidelines', 'Community Guidelines', 'Respectful behaviour for players, captains and teams across BATZILO.', 'policy', '2026-12-12', 2),
  ('anti-abuse', 'Anti-Abuse Policy', 'How BATZILO detects and stops abuse, spam and malicious activity.', 'policy', '2026-12-12', 3),
  ('team-reporting', 'Team Reporting Policy', 'How verified team reports lead to warnings and suspensions.', 'policy', '2026-12-12', 4),
  ('player-reporting', 'Player Reporting Policy', 'How player reports are reviewed and enforced.', 'policy', '2026-12-12', 5),
  ('account-suspension', 'Account Suspension Policy', 'Suspension durations, the countdown, restoration and review.', 'policy', '2026-12-12', 6),
  ('chat-ai-usage', 'Chat & Gemini AI Usage Policy', 'Safe team chat and safe use of the Cricket AI assistant.', 'policy', '2026-12-12', 7),
  ('privacy', 'Privacy Policy', 'What BATZILO stores, who can see it and how it is protected.', 'policy', '2026-12-12', 8),
  ('match-cancellation', 'Match Cancellation & No-Show Policy', 'Deadlines, cancellation approval and no-show reporting.', 'policy', '2026-12-12', 9),
  ('cooldown', 'Cooldown & Rate Limit Policy', 'Every cooldown category, why it exists and when access returns.', 'policy', '2026-12-12', 10),
  ('appeal', 'Appeal & Account Recovery Policy', 'How to appeal a 48-hour or 72-hour suspension and recover access.', 'policy', '2026-12-12', 11)
on conflict (slug) do nothing;

insert into public.policy_versions (policy_slug, version, changelog)
select slug, version, 'Published policy version.'
from public.policy_documents
on conflict (policy_slug, version) do nothing;

-- ---------------------------------------------------------------------------
-- FAQ categories and questions.
-- ---------------------------------------------------------------------------
create table if not exists public.faq_categories (
  slug text primary key,
  title text not null,
  description text not null default '',
  sort_order integer not null default 0
);

create table if not exists public.faq_questions (
  id uuid primary key default gen_random_uuid(),
  category_slug text not null references public.faq_categories(slug) on delete cascade,
  question text not null,
  answer text not null,
  sort_order integer not null default 0,
  is_published boolean not null default true,
  updated_at timestamptz not null default now(),
  unique (category_slug, question)
);

insert into public.faq_categories (slug, title, description, sort_order) values
  ('cricket-basics', 'Cricket Basics', 'Get started, discover games and understand match requests.', 1),
  ('community-guidelines', 'Community Guidelines', 'Warnings, reports and keeping your account in good standing.', 2),
  ('create-a-team', 'Create a Team', 'Team setup, players, edits and creation cooldowns.', 3),
  ('find-a-team', 'Find a Team', 'Search, inspect and request matches with other teams.', 4),
  ('contact-teams', 'Contact & Reach Out', 'Messages, confirmations, cancellations and no-shows.', 5)
on conflict (slug) do nothing;

insert into public.faq_questions (category_slug, question, answer, sort_order) values
  ('cricket-basics', 'How can I get started with Cricket Team Finder?', 'Create a free BATZILO account with your email and verified mobile number, accept the Terms & Conditions on first sign-in, then open My Team to publish your team profile. After that, use Find Cricket Teams to discover opponents and Send Match Request to propose a fixture.', 1),
  ('cricket-basics', 'How can I find cricket matches near me?', 'Open Find Cricket Teams and use the location, ground, format and availability filters, or type your area in the search bar. Teams that have published availability appear first. Check the opponent card for ground, format and available dates before sending a request.', 2),
  ('cricket-basics', 'How do I join a cricket team?', 'BATZILO currently manages teams through the team owner account. Ask the captain to add you to the roster from My Team Details, or create your own team if you are organising a side. Every account can manage up to three teams.', 3),
  ('cricket-basics', 'How can I participate in a match?', 'Once a match request is accepted, the fixture appears in Upcoming Matches. The owner or captain confirms the playing eleven, ground and start time with the opponent, then uses Live Scoreboard on match day to score ball by ball.', 4),
  ('cricket-basics', 'How do match requests and confirmations work?', 'Send a request from a team card with a date, start time, duration and ground inside the 4:00 AM–8:00 PM IST window. The request stays pending until the other captain accepts or rejects it. Only an accepted request becomes a confirmed match, and overlapping slots are blocked for both teams.', 5),
  ('community-guidelines', 'What are the Community Guidelines?', 'They are the respect rules for everyone on BATZILO: no abuse, harassment, threats, hate speech, sexual content, spam, fake information or cheating. Cricket conversations, disagreements about a decision and normal competitive talk are always allowed when they stay respectful.', 1),
  ('community-guidelines', 'What happens if I use abusive language?', 'The offending message is blocked before it is stored. Your first incident shows a warning, your second shows a stronger warning, and a third verified incident triggers a 30-minute account suspension. Further incidents can trigger a 72-hour suspension.', 2),
  ('community-guidelines', 'What happens if another team reports my team?', 'A report is stored privately and reviewed by a Supervisor. Unverified reports do not count. Three verified reports from different teams generate an official warning, and five verified reports can trigger a 48-hour account suspension.', 3),
  ('community-guidelines', 'How does the warning system work?', 'Warnings are recorded against the account, not just one team. You can see the count on your suspension or moderation screen. Warnings stay in the moderation history and are considered when a Supervisor reviews future reports.', 4),
  ('community-guidelines', 'How can I avoid account suspension?', 'Keep chat respectful, attend confirmed matches or cancel before the 30-minute deadline, avoid duplicate or fake teams, do not share another person’s private information and never threaten another player. If you receive a warning, read the linked policy before continuing.', 5),
  ('create-a-team', 'How do I create a new cricket team?', 'Open My Team and choose Create Team. Pick a team slot (A, B or C), add the team name, captain, location, format and optional logo, then save. A maximum of three active teams is allowed per account.', 1),
  ('create-a-team', 'What details are required to create a team?', 'A team name is required. Captain name, contact number, location, preferred ground, format, ball type, roster and availability are optional but help opponents find and trust your team. A valid contact number with 7–15 digits is required when provided.', 2),
  ('create-a-team', 'How can I add players to my team?', 'Open My Team Details and edit the roster section. Add each player’s name and role, then save the team profile. The roster is shown on your public team card so opponents know your squad size.', 3),
  ('create-a-team', 'How can I edit my team details?', 'Select the team in My Team, choose Edit, change the fields you need and save. A published match slot does not have to be removed to edit unrelated details. Only the team owner can edit or archive a team.', 4),
  ('create-a-team', 'Why am I seeing a team creation cooldown?', 'BATZILO limits rapid team creation to stop spam. A short cooldown applies after each new team, and creating several teams in one day triggers a longer review window. The exact remaining time is read from the server and shown in the cooldown dialog.', 5),
  ('find-a-team', 'How do I find a cricket team?', 'Open Find Cricket Teams from the sidebar or bottom navigation. Browse the available team cards, use the search box for a team, ground or area, and open a card to see the full public profile.', 1),
  ('find-a-team', 'How can I search for teams near my location?', 'Type your locality, city or ground name into the search bar. You can combine it with the format, ball type and availability filters. BATZILO only shows public team details, never private phone numbers or emails.', 2),
  ('find-a-team', 'How do I view another team’s profile?', 'Select any team card in Find Cricket Teams. The profile shows the team name, captain name, ground, format, roster, availability and published match slot. Private contact details stay hidden until a contact request is approved.', 3),
  ('find-a-team', 'How do I send a match request?', 'Open the opponent team and choose Send Match Request. Select a date, start time and 1–3 hour duration inside 4:00 AM–8:00 PM IST, add the ground and overs, then submit. Both teams must be available for that slot.', 4),
  ('find-a-team', 'How can I check whether a team accepted my request?', 'Open Match Requests to see pending, accepted and rejected requests, and check Upcoming Matches for confirmed fixtures. You also receive a notification and badge when the opponent responds.', 5),
  ('contact-teams', 'How do I contact another team?', 'Open the team profile and use the message or contact-request action. Contact numbers are stored privately and are only revealed after the other team accepts your contact request. Never post a phone number publicly.', 1),
  ('contact-teams', 'How can I send a message to a team?', 'Open Chat Messages, choose the opponent conversation and type your message. Messages are moderated before sending and stored for both participants. Normal cricket, ground, timing and availability conversations are always allowed.', 2),
  ('contact-teams', 'How do I confirm a match?', 'The receiving captain opens Match Requests and accepts the request. BATZILO then creates the confirmed match, reserves the slot for both teams and opens a conversation so you can share ground and kit details.', 3),
  ('contact-teams', 'How can I cancel a match request?', 'Open the request or upcoming match and choose Request Cancellation. Select a reason and submit before the 30-minute pre-match deadline. The opponent must approve it, and an approved cancellation starts a 30-minute booking cooldown for the requesting account.', 4),
  ('contact-teams', 'What should I do if a team does not attend a confirmed match?', 'Wait a reasonable time, record the scheduled time and ground, then use Report Team on the opponent profile and choose No-show. Attach any evidence link you have. A Supervisor reviews the report and verified no-shows count toward warnings and suspension.', 5)
on conflict (category_slug, question) do nothing;

-- ---------------------------------------------------------------------------
-- Supervisor-configurable cooldown and moderation settings.
-- ---------------------------------------------------------------------------
create table if not exists public.cooldown_settings (
  key text primary key,
  label text not null,
  description text not null default '',
  duration_seconds bigint not null default 0,
  limit_count integer,
  enabled boolean not null default true,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

insert into public.cooldown_settings (key, label, description, duration_seconds, limit_count, enabled) values
  ('team_creation', 'Team Creation Cooldown', 'Minimum wait after creating a team before another team can be created.', 0, null, true),
  ('team_repeat_creation', 'Repeated Team Creation Cooldown', 'Extended lock after creating two or more teams inside 24 hours.', 86400, 2, false),
  ('match_request', 'Match Request Cooldown', 'Minimum gap between match requests sent by one account.', 60, null, true),
  ('match_cancellation', 'Match Cancellation Restriction', 'Cooldown applied after an approved cancellation.', 1800, null, true),
  ('chat_rate', 'Chat Rate Limit', 'Maximum messages allowed inside the rolling window.', 60, 20, true),
  ('account_suspension', 'Account Suspension Cooldown', 'Base duration for an automatic 30-minute suspension.', 1800, null, true),
  ('reporting_abuse', 'Reporting Abuse Restriction', 'Maximum reports per account inside the rolling window.', 86400, 3, true),
  ('chat_violation_window', 'Violation Counting Window', 'Window used to count distinct chat violations.', 604800, null, true)
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------
-- Account moderation, suspensions and appeals.
-- ---------------------------------------------------------------------------
create table if not exists public.account_moderation (
  user_id uuid primary key references auth.users(id) on delete cascade,
  status text not null default 'Active'
    check (status in ('Active', 'Under Review', 'Temporarily Suspended', 'Permanently Suspended')),
  warning_count integer not null default 0 check (warning_count >= 0),
  violation_count integer not null default 0 check (violation_count >= 0),
  last_violation_at timestamptz,
  supervisor_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.account_suspensions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  reference_code text not null unique
    default ('SUS-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))),
  reason text not null,
  policy_slug text not null default 'account-suspension',
  starts_at timestamptz not null default now(),
  expires_at timestamptz not null,
  duration_minutes integer not null check (duration_minutes > 0),
  status text not null default 'active' check (status in ('active', 'expired', 'revoked')),
  source text not null default 'automatic' check (source in ('automatic', 'manual', 'report', 'appeal')),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  supervisor_note text,
  check (expires_at > starts_at)
);
create index if not exists account_suspensions_user_status_idx
  on public.account_suspensions (user_id, status, expires_at desc);

create table if not exists public.suspension_appeals (
  id uuid primary key default gen_random_uuid(),
  reference_code text not null unique
    default ('APL-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))),
  suspension_id uuid not null references public.account_suspensions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  message text not null check (length(message) between 10 and 4000),
  status text not null default 'Submitted'
    check (status in ('Not Submitted', 'Submitted', 'Under Review', 'Approved', 'Rejected')),
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references auth.users(id) on delete set null,
  decision_note text
);
create index if not exists suspension_appeals_user_idx
  on public.suspension_appeals (user_id, submitted_at desc);

create table if not exists public.moderation_warnings (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  reason text not null,
  source text not null default 'report' check (source in ('report', 'player_report', 'chat', 'supervisor', 'system')),
  source_ref text,
  created_at timestamptz not null default now(),
  acknowledged_at timestamptz,
  unique (user_id, source, source_ref)
);
create index if not exists moderation_warnings_user_idx
  on public.moderation_warnings (user_id, created_at desc);

create table if not exists public.chat_violations (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  client_id uuid not null,
  context text not null default 'chat',
  conversation_id uuid,
  excerpt text not null default '',
  categories text[] not null default '{}',
  severity text not null default 'medium' check (severity in ('low', 'medium', 'high')),
  action_taken text not null default 'warning',
  warning_number integer,
  requires_review boolean not null default false,
  created_at timestamptz not null default now(),
  unique (user_id, client_id)
);
create index if not exists chat_violations_user_created_idx
  on public.chat_violations (user_id, created_at desc);

create table if not exists public.team_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_user_id uuid not null references auth.users(id) on delete cascade,
  reporter_team_id uuid not null references public.teams(id) on delete cascade,
  reported_team_id uuid not null references public.teams(id) on delete cascade,
  reported_user_id uuid references auth.users(id) on delete set null,
  reason text not null,
  description text not null,
  evidence_url text,
  incident_date date not null default (now() at time zone 'Asia/Kolkata')::date,
  status text not null default 'pending' check (status in ('pending', 'verified', 'rejected')),
  verified_by uuid references auth.users(id) on delete set null,
  verified_at timestamptz,
  supervisor_note text,
  created_at timestamptz not null default now(),
  check (reporter_team_id <> reported_team_id)
);
create unique index if not exists team_reports_incident_uidx
  on public.team_reports (reporter_team_id, reported_team_id, incident_date)
  where status <> 'rejected';
create index if not exists team_reports_reported_idx
  on public.team_reports (reported_team_id, status);

create table if not exists public.player_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_user_id uuid not null references auth.users(id) on delete cascade,
  reported_user_id uuid not null references auth.users(id) on delete cascade,
  reason text not null,
  description text not null,
  evidence_url text,
  incident_date date not null default (now() at time zone 'Asia/Kolkata')::date,
  status text not null default 'pending' check (status in ('pending', 'verified', 'rejected')),
  verified_by uuid references auth.users(id) on delete set null,
  verified_at timestamptz,
  supervisor_note text,
  created_at timestamptz not null default now(),
  check (reporter_user_id <> reported_user_id)
);
create unique index if not exists player_reports_incident_uidx
  on public.player_reports (reporter_user_id, reported_user_id, incident_date)
  where status <> 'rejected';

create table if not exists public.moderation_audit_logs (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid references auth.users(id) on delete set null,
  action text not null,
  target_user_id uuid references auth.users(id) on delete set null,
  detail jsonb not null default '{}',
  created_at timestamptz not null default now()
);
create index if not exists moderation_audit_created_idx
  on public.moderation_audit_logs (created_at desc);

-- ---------------------------------------------------------------------------
-- Per-user theme and accessibility preferences (saved only on explicit Save).
-- ---------------------------------------------------------------------------
create table if not exists public.app_user_settings (
  user_id uuid primary key references auth.users(id) on delete cascade,
  theme text not null default 'royal-blue' check (theme in ('royal-blue', 'sunset-orange')),
  text_scale text not null default 'default' check (text_scale in ('small', 'default', 'large', 'xlarge')),
  high_contrast boolean not null default false,
  reduce_motion boolean not null default false,
  line_spacing boolean not null default false,
  easy_read boolean not null default false,
  larger_targets boolean not null default false,
  strong_focus boolean not null default false,
  notify_requests boolean not null default true,
  notify_messages boolean not null default true,
  notify_team_updates boolean not null default true,
  preferred_format text not null default 'T20',
  preferred_ball_type text not null default 'Leather Ball',
  updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- RLS
-- ---------------------------------------------------------------------------
alter table public.supervisor_emails enable row level security;
alter table public.policy_documents enable row level security;
alter table public.policy_versions enable row level security;
alter table public.policy_acceptances enable row level security;
alter table public.faq_categories enable row level security;
alter table public.faq_questions enable row level security;
alter table public.cooldown_settings enable row level security;
alter table public.account_moderation enable row level security;
alter table public.account_suspensions enable row level security;
alter table public.suspension_appeals enable row level security;
alter table public.moderation_warnings enable row level security;
alter table public.chat_violations enable row level security;
alter table public.team_reports enable row level security;
alter table public.player_reports enable row level security;
alter table public.moderation_audit_logs enable row level security;
alter table public.app_user_settings enable row level security;

revoke all on public.supervisor_emails from anon, authenticated;
revoke insert on public.suspension_appeals from authenticated;
revoke insert, update, delete on public.moderation_audit_logs from anon, authenticated;
grant select on public.policy_documents, public.policy_versions, public.faq_categories, public.faq_questions to anon, authenticated;
grant select, insert on public.policy_acceptances to authenticated;
grant select on public.account_moderation, public.account_suspensions, public.suspension_appeals,
  public.moderation_warnings, public.chat_violations to authenticated;
grant insert on public.team_reports, public.player_reports to authenticated;
grant select on public.team_reports, public.player_reports to authenticated;
grant select on public.cooldown_settings to anon, authenticated;
grant select, insert, update on public.app_user_settings to authenticated;

drop policy if exists "policies_public_read" on public.policy_documents;
create policy "policies_public_read" on public.policy_documents for select using (is_published);
drop policy if exists "policy_versions_public_read" on public.policy_versions;
create policy "policy_versions_public_read" on public.policy_versions for select using (true);
drop policy if exists "faq_categories_public_read" on public.faq_categories;
create policy "faq_categories_public_read" on public.faq_categories for select using (true);
drop policy if exists "faq_questions_public_read" on public.faq_questions;
create policy "faq_questions_public_read" on public.faq_questions for select using (is_published);

drop policy if exists "policy_acceptances_read_own" on public.policy_acceptances;
create policy "policy_acceptances_read_own" on public.policy_acceptances for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "policy_acceptances_insert_own" on public.policy_acceptances;
create policy "policy_acceptances_insert_own" on public.policy_acceptances for insert to authenticated with check (user_id = (select auth.uid()));

drop policy if exists "account_moderation_read_own" on public.account_moderation;
create policy "account_moderation_read_own" on public.account_moderation for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "account_suspensions_read_own" on public.account_suspensions;
create policy "account_suspensions_read_own" on public.account_suspensions for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "suspension_appeals_read_own" on public.suspension_appeals;
create policy "suspension_appeals_read_own" on public.suspension_appeals for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "suspension_appeals_insert_own" on public.suspension_appeals; -- inserts go through submit_suspension_appeal()
drop policy if exists "moderation_warnings_read_own" on public.moderation_warnings;
create policy "moderation_warnings_read_own" on public.moderation_warnings for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "chat_violations_read_own" on public.chat_violations;
create policy "chat_violations_read_own" on public.chat_violations for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "team_reports_read_involved" on public.team_reports;
create policy "team_reports_read_involved" on public.team_reports for select to authenticated
  using (reporter_user_id = (select auth.uid()) or reported_user_id = (select auth.uid()));
drop policy if exists "team_reports_insert_reporter" on public.team_reports;
create policy "team_reports_insert_reporter" on public.team_reports for insert to authenticated
  with check (reporter_user_id = (select auth.uid()) and status = 'pending');
drop policy if exists "player_reports_read_involved" on public.player_reports;
create policy "player_reports_read_involved" on public.player_reports for select to authenticated
  using (reporter_user_id = (select auth.uid()) or reported_user_id = (select auth.uid()));
drop policy if exists "player_reports_insert_reporter" on public.player_reports;
create policy "player_reports_insert_reporter" on public.player_reports for insert to authenticated
  with check (reporter_user_id = (select auth.uid()) and status = 'pending');
drop policy if exists "cooldown_settings_read_authenticated" on public.cooldown_settings;
drop policy if exists "cooldown_settings_read" on public.cooldown_settings;
create policy "cooldown_settings_read" on public.cooldown_settings for select using (true);

drop policy if exists "app_user_settings_read_own" on public.app_user_settings;
create policy "app_user_settings_read_own" on public.app_user_settings for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "app_user_settings_insert_own" on public.app_user_settings;
create policy "app_user_settings_insert_own" on public.app_user_settings for insert to authenticated with check (user_id = (select auth.uid()));
drop policy if exists "app_user_settings_update_own" on public.app_user_settings;
create policy "app_user_settings_update_own" on public.app_user_settings for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- Supervisors can read moderation records (writes go through RPCs only).
drop policy if exists "account_moderation_supervisor_read" on public.account_moderation;
create policy "account_moderation_supervisor_read" on public.account_moderation for select to authenticated using (public.is_supervisor());
drop policy if exists "account_suspensions_supervisor_read" on public.account_suspensions;
create policy "account_suspensions_supervisor_read" on public.account_suspensions for select to authenticated using (public.is_supervisor());
drop policy if exists "suspension_appeals_supervisor_read" on public.suspension_appeals;
create policy "suspension_appeals_supervisor_read" on public.suspension_appeals for select to authenticated using (public.is_supervisor());
drop policy if exists "moderation_warnings_supervisor_read" on public.moderation_warnings;
create policy "moderation_warnings_supervisor_read" on public.moderation_warnings for select to authenticated using (public.is_supervisor());
drop policy if exists "chat_violations_supervisor_read" on public.chat_violations;
create policy "chat_violations_supervisor_read" on public.chat_violations for select to authenticated using (public.is_supervisor());
drop policy if exists "team_reports_supervisor_read" on public.team_reports;
create policy "team_reports_supervisor_read" on public.team_reports for select to authenticated using (public.is_supervisor());
drop policy if exists "player_reports_supervisor_read" on public.player_reports;
create policy "player_reports_supervisor_read" on public.player_reports for select to authenticated using (public.is_supervisor());
drop policy if exists "audit_supervisor_read" on public.moderation_audit_logs;
create policy "audit_supervisor_read" on public.moderation_audit_logs for select to authenticated using (public.is_supervisor());
drop policy if exists "cooldown_settings_supervisor_write" on public.cooldown_settings;
create policy "cooldown_settings_supervisor_write" on public.cooldown_settings for update to authenticated
  using (public.is_supervisor()) with check (public.is_supervisor());
drop policy if exists "profiles_supervisor_read" on public.profiles;
create policy "profiles_supervisor_read" on public.profiles for select to authenticated using (public.is_supervisor());

notify pgrst, 'reload schema';
commit;
