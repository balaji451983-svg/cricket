-- AI moderation metadata may be retained, but the message content may not.
-- This trigger blanks excerpts for AI contexts without changing the verdict,
-- category, severity, action or timestamps used for safety review.

begin;

create or replace function public.redact_ai_violation_excerpt()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.context in ('ai', 'ai_semantic') then
    new.excerpt := '';
  end if;
  return new;
end;
$$;

revoke all on function public.redact_ai_violation_excerpt() from public, anon, authenticated;

drop trigger if exists chat_violations_redact_ai on public.chat_violations;
create trigger chat_violations_redact_ai
  before insert or update of excerpt, context on public.chat_violations
  for each row execute function public.redact_ai_violation_excerpt();

commit;
