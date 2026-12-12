-- Supervisor-configurable approved-cancellation cooldown.
begin;

create or replace function public.respond_to_match_cancellation(
  p_cancellation_request_id uuid,
  p_approve boolean,
  p_response_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cancellation_seconds bigint;
  cancellation_row public.match_cancellation_requests%rowtype;
  match_row public.matches%rowtype;
  opponent_team_id uuid;
  opponent_owner uuid;
  requester_owner uuid;
  approved_status text;
begin
  if auth.uid() is null then
    raise exception using errcode = '42501', message = 'AUTHENTICATION_REQUIRED';
  end if;

  select * into cancellation_row
  from public.match_cancellation_requests
  where id = p_cancellation_request_id and status = 'pending'
  for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'CANCELLATION_REQUEST_NOT_PENDING';
  end if;

  select * into match_row
  from public.matches
  where id = cancellation_row.match_id and status = 'scheduled'
  for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'MATCH_NOT_CANCELLABLE';
  end if;

  opponent_team_id := case
    when cancellation_row.requester_team_id = match_row.home_team_id then match_row.away_team_id
    else match_row.home_team_id
  end;
  select owner_id into opponent_owner from public.teams
  where id = opponent_team_id and archived_at is null;
  if opponent_owner is distinct from auth.uid() then
    raise exception using errcode = '42501', message = 'ONLY_OPPOSING_TEAM_CAN_RESPOND';
  end if;

  if now() >= match_row.scheduled_at - interval '30 minutes' then
    update public.match_cancellation_requests
    set status = 'expired', responded_by = auth.uid(),
        responded_at = now(), updated_at = now()
    where id = cancellation_row.id;
    select owner_id into requester_owner from public.teams
    where id = cancellation_row.requester_team_id;
    if requester_owner is not null then
      insert into public.notifications(user_id, title, body)
      values (
        requester_owner,
        'Cancellation request expired',
        'The request was not approved before the 30-minute deadline. The match remains scheduled.'
      );
    end if;
    if opponent_owner is not null and opponent_owner <> requester_owner then
      insert into public.notifications(user_id, title, body)
      values (
        opponent_owner,
        'Cancellation request expired',
        'The request expired at the 30-minute deadline. The match remains scheduled.'
      );
    end if;
    return jsonb_build_object('status', 'expired', 'cooldown_minutes', 0);
  end if;

  select owner_id into requester_owner from public.teams
  where id = cancellation_row.requester_team_id;

  approved_status := case when p_approve then 'approved' else 'rejected' end;
  update public.match_cancellation_requests
  set status = approved_status,
      responded_by = auth.uid(),
      response_note = nullif(btrim(p_response_note), ''),
      responded_at = now(),
      updated_at = now()
  where id = cancellation_row.id;
  if p_approve then
    select coalesce((select duration_seconds from public.cooldown_settings where key = 'match_cancellation'), 1800) into v_cancellation_seconds;

    update public.matches
    set status = 'cancelled',
        result = concat('Cancellation approved: ', cancellation_row.reason),
        cancelled_by_team_id = cancellation_row.requester_team_id,
        cancelled_at = now(),
        updated_at = now()
    where id = match_row.id;

    insert into public.team_cooldowns (
      team_id, owner_id, match_id, reason, started_at, expires_at, updated_at
    )
    values (
      cancellation_row.requester_team_id,
      requester_owner,
      match_row.id,
      cancellation_row.reason,
      now(),
      now() + make_interval(secs => v_cancellation_seconds),
      now()
    )
    on conflict (team_id) do update
    set owner_id = excluded.owner_id,
        match_id = excluded.match_id,
        reason = excluded.reason,
        started_at = excluded.started_at,
        expires_at = greatest(public.team_cooldowns.expires_at, excluded.expires_at),
        updated_at = now();
  end if;

  if requester_owner is not null then
    insert into public.notifications(user_id, title, body)
    values (
      requester_owner,
      case when p_approve then 'Match cancellation approved' else 'Match cancellation rejected' end,
      case when p_approve
        then 'The opposing team approved the cancellation. A team cooldown has started.'
        else 'The opposing team rejected the cancellation request.'
      end
    );
  end if;
  if p_approve and opponent_owner is not null and opponent_owner <> requester_owner then
    insert into public.notifications(user_id, title, body)
    values (
      opponent_owner,
      'Match cancelled',
      'The match cancellation was approved and the fixture is now cancelled.'
    );
  end if;

  return jsonb_build_object('status', approved_status, 'cooldown_minutes', case when p_approve then (v_cancellation_seconds / 60)::integer else 0 end);
end;
$$;

revoke all on function public.respond_to_match_cancellation(uuid, boolean, text) from public, anon;
grant execute on function public.respond_to_match_cancellation(uuid, boolean, text) to authenticated;

commit;
