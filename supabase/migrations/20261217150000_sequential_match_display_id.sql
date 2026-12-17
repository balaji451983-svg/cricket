-- Public, sequential Match ID (MATCH001, MATCH002, ...).
-- The internal UUID remains the primary key and is not exposed by QR verification.

begin;

alter table public.matches
  add column if not exists match_display_id text;

create sequence if not exists public.match_display_id_seq;

with ordered as (
  select id, row_number() over (order by created_at, id) as rn
  from public.matches
  where match_display_id is null
)
update public.matches as match
set match_display_id = 'MATCH' || lpad(ordered.rn::text, 3, '0')
from ordered
where match.id = ordered.id;

select setval(
  'public.match_display_id_seq',
  coalesce(max(substring(match_display_id from 6)::bigint), 0) + 1,
  false
)
from public.matches
where match_display_id ~ '^MATCH[0-9]+$';

alter table public.matches
  alter column match_display_id set default ('MATCH' || lpad(nextval('public.match_display_id_seq')::text, 3, '0'));

alter table public.matches
  alter column match_display_id set not null;

create unique index if not exists matches_match_display_id_uidx
  on public.matches (match_display_id);

create or replace function public.protect_match_ticket()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if auth.uid() is not null then
    if new.ticket_id is distinct from old.ticket_id
       or new.ticket_token is distinct from old.ticket_token
       or new.ticket_token_hash is distinct from old.ticket_token_hash
       or new.confirmed_at is distinct from old.confirmed_at
       or new.match_display_id is distinct from old.match_display_id then
      raise exception using errcode = '42501', message = 'MATCH_TICKET_FIELDS_ARE_SERVER_MANAGED';
    end if;
    if new.status = 'scheduled' and old.status <> 'scheduled' then
      raise exception using errcode = '42501', message = 'MATCH_STATUS_CANNOT_BE_REACTIVATED';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function public.protect_match_ticket() from public, anon, authenticated;

commit;
