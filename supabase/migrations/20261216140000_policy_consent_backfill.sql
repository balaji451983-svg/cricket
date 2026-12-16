-- Phase 1: consolidate policy consent on policy_acceptances and remove the
-- unused duplicate policy_versions table. user_policy_consents is dropped in a
-- follow-up migration once the updated frontend is deployed.

begin;

insert into public.policy_acceptances (user_id, policy_slug, policy_version, accepted_at)
select consent.user_id, 'terms', consent.policy_version, consent.accepted_at
from public.user_policy_consents as consent
on conflict (user_id, policy_slug, policy_version) do nothing;

create or replace function public.get_my_account_status()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  v_status text;
  v_warnings integer := 0;
  v_suspension jsonb;
  v_appeal jsonb;
  v_terms text;
  v_chat text;
  v_supervisor boolean := false;
begin
  if uid is null then
    return jsonb_build_object('authenticated', false, 'server_now', now());
  end if;

  perform public.expire_moderation_records();
  insert into public.account_moderation (user_id) values (uid) on conflict (user_id) do nothing;

  select status, warning_count into v_status, v_warnings
  from public.account_moderation where user_id = uid;

  select to_jsonb(item) into v_suspension
  from (
    select id, reference_code, reason, policy_slug, starts_at, expires_at,
           duration_minutes, status, source
    from public.account_suspensions
    where user_id = uid and status = 'active' and expires_at > now()
    order by starts_at desc
    limit 1
  ) as item;

  select to_jsonb(item) into v_appeal
  from (
    select id, reference_code, suspension_id, status, message, submitted_at,
           reviewed_at, decision_note
    from public.suspension_appeals
    where user_id = uid
    order by submitted_at desc
    limit 1
  ) as item;

  select policy_version into v_terms
  from public.policy_acceptances
  where user_id = uid and policy_slug = 'terms'
  order by accepted_at desc
  limit 1;

  select policy_version into v_chat
  from public.policy_acceptances
  where user_id = uid and policy_slug = 'chat-ai-usage'
  order by accepted_at desc
  limit 1;

  select public.is_supervisor() into v_supervisor;

  if v_suspension is not null then
    v_status := 'Temporarily Suspended';
  end if;

  return jsonb_build_object(
    'authenticated', true,
    'server_now', now(),
    'status', coalesce(v_status, 'Active'),
    'warning_count', coalesce(v_warnings, 0),
    'suspension', v_suspension,
    'appeal', v_appeal,
    'terms_accepted', v_terms is not null,
    'terms_version', v_terms,
    'chat_guidelines_version', v_chat,
    'supervisor', v_supervisor,
    'support_email', 'laxmananoffical@gmail.com'
  );
end;
$$;

revoke all on function public.get_my_account_status() from public, anon;
grant execute on function public.get_my_account_status() to authenticated;

drop table if exists public.policy_versions;

commit;
