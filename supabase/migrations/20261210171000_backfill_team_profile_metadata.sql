with account_teams as (
  select profile.id as owner_id, owned.team_data, 1 as priority
  from public.profiles as profile
  cross join lateral jsonb_array_elements(
    case
      when jsonb_typeof(profile.app_state->'ownedTeams') = 'array'
        then profile.app_state->'ownedTeams'
      else '[]'::jsonb
    end
  ) as owned(team_data)

  union all

  select profile.id as owner_id, profile.app_state->'myTeam' as team_data, 2 as priority
  from public.profiles as profile
  where jsonb_typeof(profile.app_state->'myTeam') = 'object'
),
profile_teams as (
  select distinct on (owner_id, team_data->>'id')
    owner_id,
    team_data
  from account_teams
  where team_data->>'id' is not null
  order by owner_id, team_data->>'id', priority
)
update public.teams as team
set captain_name = coalesce(
      nullif(btrim(team.captain_name), ''),
      nullif(btrim(profile_team.team_data->>'captain'), '')
    ),
    roster = case
      when jsonb_array_length(team.roster) = 0
        and case
          when jsonb_typeof(profile_team.team_data->'roster') = 'array'
            then jsonb_array_length(profile_team.team_data->'roster') > 0
          else false
        end
        then profile_team.team_data->'roster'
      else team.roster
    end,
    updated_at = now()
from profile_teams as profile_team
where profile_team.owner_id = team.owner_id
  and profile_team.team_data->>'id' = team.id::text
  and (
    (nullif(btrim(team.captain_name), '') is null
      and nullif(btrim(profile_team.team_data->>'captain'), '') is not null)
    or (
      jsonb_array_length(team.roster) = 0
      and case
        when jsonb_typeof(profile_team.team_data->'roster') = 'array'
          then jsonb_array_length(profile_team.team_data->'roster') > 0
        else false
      end
    )
  );

with account_teams as (
  select profile.id as owner_id, owned.team_data, 1 as priority
  from public.profiles as profile
  cross join lateral jsonb_array_elements(
    case
      when jsonb_typeof(profile.app_state->'ownedTeams') = 'array'
        then profile.app_state->'ownedTeams'
      else '[]'::jsonb
    end
  ) as owned(team_data)

  union all

  select profile.id as owner_id, profile.app_state->'myTeam' as team_data, 2 as priority
  from public.profiles as profile
  where jsonb_typeof(profile.app_state->'myTeam') = 'object'
),
profile_teams as (
  select distinct on (owner_id, team_data->>'id')
    owner_id,
    team_data
  from account_teams
  where team_data->>'id' is not null
  order by owner_id, team_data->>'id', priority
)
insert into public.team_private_details (team_id, owner_id, captain_contact, updated_at)
select team.id, team.owner_id, nullif(btrim(profile_team.team_data->>'contact'), ''), now()
from public.teams as team
join profile_teams as profile_team
  on profile_team.owner_id = team.owner_id
  and profile_team.team_data->>'id' = team.id::text
where nullif(btrim(profile_team.team_data->>'contact'), '') is not null
on conflict (team_id) do update
set captain_contact = excluded.captain_contact,
    updated_at = now()
where nullif(btrim(public.team_private_details.captain_contact), '') is null;
