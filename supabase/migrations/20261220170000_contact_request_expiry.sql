-- Contact requests expire after two hours (server clock), are closed by
-- pg_cron even when nobody is online, and can then be sent again.

begin;

alter table public.chat_call_requests
  add column if not exists expires_at timestamp with time zone;

update public.chat_call_requests
set expires_at = created_at + interval '2 hours'
where expires_at is null;

alter table public.chat_call_requests
  alter column expires_at set default (now() + interval '2 hours');

alter table public.chat_call_requests drop constraint if exists chat_call_requests_status_check;
alter table public.chat_call_requests
  add constraint chat_call_requests_status_check
  check (status in ('pending', 'accepted', 'rejected', 'expired'));

create or replace function public.set_chat_call_request_expiry()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.expires_at is null then
    new.expires_at := coalesce(new.created_at, now()) + interval '2 hours';
  end if;
  return new;
end;
$$;
revoke all on function public.set_chat_call_request_expiry() from public, anon, authenticated;
drop trigger if exists chat_call_requests_set_expiry on public.chat_call_requests;
create trigger chat_call_requests_set_expiry
  before insert on public.chat_call_requests
  for each row execute function public.set_chat_call_request_expiry();

-- Close overdue pending requests and tell both captains (no popups).
create or replace function public.expire_contact_requests()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_count integer := 0;
begin
  for v_row in
    update public.chat_call_requests
    set status = 'expired', responded_at = now()
    where status = 'pending'
      and expires_at is not null
      and expires_at <= now()
    returning requested_by, recipient_id
  loop
    v_count := v_count + 1;
    insert into public.notifications(user_id, title, body)
    values
      (v_row.requested_by, 'Contact request expired', 'Your contact request expired after 2 hours. You can send a new one.'),
      (v_row.recipient_id, 'Contact request expired', 'A contact request expired after 2 hours.');
  end loop;
  return v_count;
end;
$$;
revoke all on function public.expire_contact_requests() from public, anon;
grant execute on function public.expire_contact_requests() to authenticated, service_role;

select cron.unschedule('expire-contact-requests')
where exists (select 1 from cron.job where jobname = 'expire-contact-requests');
select cron.schedule('expire-contact-requests', '*/5 * * * *', 'select public.expire_contact_requests();');

-- An expired request can never be accepted or declined.
create or replace function public.respond_to_chat_call_request(p_call_request_id uuid, p_accept boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  request_row public.chat_call_requests%rowtype;
  response_status text;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;
  if p_accept is null then
    raise exception using errcode = '22023', message = 'CALL_REQUEST_RESPONSE_REQUIRED';
  end if;
  select * into request_row from public.chat_call_requests where id = p_call_request_id for update;
  if not found or request_row.status <> 'pending' then
    raise exception using errcode = 'P0002', message = 'CALL_REQUEST_NOT_PENDING';
  end if;
  if request_row.expires_at is not null and request_row.expires_at <= now() then
    raise exception using errcode = 'P0001', message = 'CALL_REQUEST_EXPIRED';
  end if;
  if request_row.recipient_id <> auth.uid() then
    raise exception using errcode = '42501', message = 'ONLY_CALL_REQUEST_RECIPIENT_CAN_RESPOND';
  end if;
  response_status := case when p_accept then 'accepted' else 'rejected' end;
  update public.chat_call_requests
  set status = response_status, responded_at = now()
  where id = request_row.id;
  insert into public.notifications(user_id, title, body)
  values (
    request_row.requested_by,
    case when p_accept then 'Call request accepted' else 'Call request declined' end,
    case when p_accept then 'Your call request was accepted. Coordinate the call with the other team.' else 'Your call request was declined.' end
  );
  return jsonb_build_object('id', request_row.id, 'status', response_status);
end;
$$;
revoke all on function public.respond_to_chat_call_request(uuid, boolean) from public, anon;
grant execute on function public.respond_to_chat_call_request(uuid, boolean) to authenticated;

notify pgrst, 'reload schema';
commit;
