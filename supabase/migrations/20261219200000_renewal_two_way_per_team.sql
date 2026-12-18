-- Two-way renewal system: each team gets one independent renewal opportunity per match.
-- Changes the unique index from match_id-only to (match_id, requester_team_id),
-- allowing both teams to have their own renewal request (accepted or declined),
-- while preventing a single team from sending duplicate requests.

-- Step 1: Drop the old unique index (match_id only)
drop index if exists public.match_reschedule_requests_one_per_match;

-- Step 2: Create new unique index per team per match
-- A team (identified by requester_team_id) can have only one renewal request per match.
-- Both teams can have their own independent requests (accepted or declined).
create unique index if not exists match_reschedule_requests_one_per_team
  on public.match_reschedule_requests(match_id, requester_team_id);

-- Step 3: Add a comment for clarity
comment on index public.match_reschedule_requests_one_per_team is
  'Each team can have one renewal request per match. Both teams independent. ' ||
  'A team cannot send a second request after their first (accepted or declined).';
