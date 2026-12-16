-- Phase 1 retention controls (approved defaults):
--   * undo snapshots for finished matches: 30 days
--   * read notifications: 180 days
-- Runs daily at 02:15 through pg_cron.

begin;

create extension if not exists pg_cron with schema extensions;

create or replace function public.prune_generated_data()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_snapshots integer := 0;
  v_notifications integer := 0;
begin
  delete from public.match_score_snapshots as snapshot
  using public.matches as match
  where snapshot.match_id = match.id
    and snapshot.created_at < now() - interval '30 days'
    and match.status in ('completed', 'cancelled');
  get diagnostics v_snapshots = row_count;

  delete from public.notifications
  where created_at < now() - interval '180 days'
    and read_at is not null;
  get diagnostics v_notifications = row_count;

  return jsonb_build_object(
    'snapshots_deleted', v_snapshots,
    'notifications_deleted', v_notifications,
    'ran_at', now()
  );
end;
$$;

revoke all on function public.prune_generated_data() from public, anon, authenticated;

select cron.unschedule(jobid) from cron.job where jobname = 'prune-generated-data';
select cron.schedule(
  'prune-generated-data',
  '15 2 * * *',
  $cron$select public.prune_generated_data();$cron$
);

commit;
