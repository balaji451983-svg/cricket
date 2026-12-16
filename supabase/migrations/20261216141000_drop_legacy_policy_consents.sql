-- Phase 1: remove the legacy user_policy_consents table after the frontend and
-- get_my_account_status() have moved to policy_acceptances.
-- Apply only after the updated frontend is deployed.

begin;

drop table if exists public.user_policy_consents;

commit;
