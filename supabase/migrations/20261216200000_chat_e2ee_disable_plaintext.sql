-- Phase 2 E2EE: stop plaintext chat storage. The 9 existing messages were
-- backed up to phase2-chat-backup.json before this migration.
-- New messages are encrypted in the browser and relayed by Realtime only.

begin;

delete from public.chat_messages;

drop policy if exists team_chat_messages_create_owner on public.chat_messages;
drop policy if exists team_chat_messages_read_owner on public.chat_messages;
revoke all on table public.chat_messages from anon, authenticated;

commit;
