-- Phase 1: match_score_innings_match_idx duplicates the unique constraint index
-- match_score_innings_match_id_innings_no_key on (match_id, innings_no).

begin;

drop index if exists public.match_score_innings_match_idx;

commit;
