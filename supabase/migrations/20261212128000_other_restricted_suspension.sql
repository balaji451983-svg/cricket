-- Defence in depth for contact requests and authorised contact reveal.
begin;

create or replace function public.enforce_contact_request_account_rules()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.assert_account_active(auth.uid());
  return case when tg_op = 'DELETE' then old else new end;
end;
$$;

drop trigger if exists contact_requests_account_rules on public.contact_requests;
create trigger contact_requests_account_rules
  before insert or update on public.contact_requests
  for each row execute function public.enforce_contact_request_account_rules();

drop trigger if exists chat_call_requests_account_rules on public.chat_call_requests;
create trigger chat_call_requests_account_rules
  before insert or update on public.chat_call_requests
  for each row execute function public.enforce_contact_request_account_rules();

commit;
