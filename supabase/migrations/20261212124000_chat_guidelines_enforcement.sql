-- Require a current Community Guidelines acceptance before any chat message.
begin;

create or replace function public.enforce_chat_guidelines_accepted()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_version text;
begin
  -- Service-role/system inserts (no authenticated user) are not affected;
  -- the application pre-check applies to signed-in chat.
  if auth.uid() is null or new.user_id is null then
    return new;
  end if;
  if new.user_id = auth.uid() or exists (
    select 1 from auth.users where id = new.user_id
  ) then
    select version into v_version
    from public.policy_documents
    where slug = 'chat-ai-usage';
  end if;

  if not exists (
    select 1
    from public.policy_acceptances
    where user_id = new.user_id
      and policy_slug = 'chat-ai-usage'
      and policy_version = coalesce(v_version, '2026-12-12')
  ) then
    raise exception using errcode = 'P0001', message = 'CHAT_GUIDELINES_REQUIRED';
  end if;
  return new;
end;
$$;

drop trigger if exists chat_messages_require_guidelines on public.chat_messages;
create trigger chat_messages_require_guidelines
  before insert on public.chat_messages
  for each row execute function public.enforce_chat_guidelines_accepted();

-- AI messages are moderated by shared sendMessage + the database moderation
-- trigger. The Gemini edge function receives only messages that passed checks.

commit;
