-- Keep detailed moderation matching server-only; expose only a safe verdict.
begin;

create or replace function public.validate_chat_output(p_text text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(cardinality(public.chat_content_flags(p_text)), 0) = 0;
$$;
revoke all on function public.validate_chat_output(text) from public, anon;
grant execute on function public.validate_chat_output(text) to authenticated;

revoke all on function public.chat_content_flags(text) from public, anon, authenticated;

commit;
