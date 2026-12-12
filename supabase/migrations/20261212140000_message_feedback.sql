-- Per-user AI message feedback. No message content or private reporting data is
-- added here; feedback is keyed by an opaque rendered message key.
begin;

create table if not exists public.message_feedback (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  message_key text not null check (length(message_key) between 1 and 200),
  message_context text not null default 'ai' check (length(message_context) between 1 and 50),
  feedback text not null check (feedback in ('like', 'dislike')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, message_key, message_context)
);

create index if not exists message_feedback_user_created_idx
  on public.message_feedback (user_id, created_at desc);
create index if not exists message_feedback_message_key_idx
  on public.message_feedback (message_key);

alter table public.message_feedback enable row level security;

drop policy if exists "message_feedback_read_own" on public.message_feedback;
create policy "message_feedback_read_own" on public.message_feedback
  for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists "message_feedback_insert_own" on public.message_feedback;
create policy "message_feedback_insert_own" on public.message_feedback
  for insert to authenticated with check (user_id = (select auth.uid()));
drop policy if exists "message_feedback_update_own" on public.message_feedback;
create policy "message_feedback_update_own" on public.message_feedback
  for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
drop policy if exists "message_feedback_delete_own" on public.message_feedback;
create policy "message_feedback_delete_own" on public.message_feedback
  for delete to authenticated using (user_id = (select auth.uid()));
drop policy if exists "message_feedback_supervisor_read" on public.message_feedback;
create policy "message_feedback_supervisor_read" on public.message_feedback
  for select to authenticated using (public.is_supervisor());

grant select, insert, update, delete on public.message_feedback to authenticated;
revoke all on public.message_feedback from anon;

notify pgrst, 'reload schema';
commit;
