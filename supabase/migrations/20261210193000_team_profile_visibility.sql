create or replace function public.can_view_team_profile(p_team_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid() is not null and (
    exists (
      select 1
      from public.teams as team
      where team.id = p_team_id
        and team.owner_id = auth.uid()
    )
    or exists (
      select 1
      from public.team_members as member
      where member.team_id = p_team_id
        and member.user_id = auth.uid()
    )
    or exists (
      select 1
      from public.teams as team
      where team.id = p_team_id
        and team.available
        and team.archived_at is null
    )
    or exists (
      select 1
      from public.match_requests as request
      join public.teams as source_team on source_team.id = request.source_team_id
      join public.teams as target_team on target_team.id = request.target_team_id
      where p_team_id in (request.source_team_id, request.target_team_id)
        and (
          request.created_by = auth.uid()
          or source_team.owner_id = auth.uid()
          or target_team.owner_id = auth.uid()
          or exists (
            select 1
            from public.team_members as member
            where member.user_id = auth.uid()
              and member.team_id in (request.source_team_id, request.target_team_id)
          )
        )
    )
    or exists (
      select 1
      from public.matches as scheduled_match
      join public.teams as home_team on home_team.id = scheduled_match.home_team_id
      join public.teams as away_team on away_team.id = scheduled_match.away_team_id
      where p_team_id in (scheduled_match.home_team_id, scheduled_match.away_team_id)
        and (
          scheduled_match.created_by = auth.uid()
          or home_team.owner_id = auth.uid()
          or away_team.owner_id = auth.uid()
          or exists (
            select 1
            from public.team_members as member
            where member.user_id = auth.uid()
              and member.team_id in (scheduled_match.home_team_id, scheduled_match.away_team_id)
          )
        )
    )
    or exists (
      select 1
      from public.chat_conversations as conversation
      where p_team_id in (conversation.team_id, conversation.partner_team_id)
        and (
          conversation.owner_id = auth.uid()
          or exists (
            select 1
            from public.teams as linked_team
            where linked_team.id in (conversation.team_id, conversation.partner_team_id)
              and linked_team.owner_id = auth.uid()
          )
          or exists (
            select 1
            from public.team_members as member
            where member.user_id = auth.uid()
              and member.team_id in (conversation.team_id, conversation.partner_team_id)
          )
        )
    )
  );
$$;

revoke all on function public.can_view_team_profile(uuid) from public, anon, authenticated;
grant execute on function public.can_view_team_profile(uuid) to authenticated;

drop policy if exists teams_read_authenticated on public.teams;
drop policy if exists teams_read_visible_profiles on public.teams;
create policy teams_read_visible_profiles
  on public.teams
  for select
  to authenticated
  using (public.can_view_team_profile(id));
