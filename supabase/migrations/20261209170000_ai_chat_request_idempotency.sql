alter table public.ai_messages
  add column if not exists request_id uuid;

create unique index if not exists ai_messages_request_idempotency_idx
  on public.ai_messages (conversation_id, user_id, request_id, role);
