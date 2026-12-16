-- Phase 1: AI chat is now stateless. Conversation history and feedback live only
-- in the browser session, so the legacy storage tables are removed.
-- Apply only after the updated frontend and cricket-ai Edge Function are live.

begin;

drop table if exists public.ai_messages;
drop table if exists public.ai_conversations;
drop table if exists public.message_feedback;
drop function if exists public.enforce_ai_message_rules();

commit;
