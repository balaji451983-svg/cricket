-- Fix owner upload/update/delete policies for the public `team-logos` bucket.
--
-- The original policies (20261210170000_team_logos.sql) checked:
--   where team.id::text = (storage.foldername(name))[1]
-- inside `from public.teams as team`. Because public.teams also has a `name`
-- column, the unqualified `name` resolved to `team.name` (the team's display
-- name) instead of the storage object's path. Every owner upload was therefore
-- rejected by row-level security.
--
-- Qualifying the storage column as `objects.name` makes the check compare the
-- owning team id with the first folder segment of the object being written.
-- No tables, columns, buckets, or data are changed by this migration.

drop policy if exists team_logos_owner_upload on storage.objects;
create policy team_logos_owner_upload
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'team-logos'
    and exists (
      select 1 from public.teams as team
      where team.id::text = (storage.foldername(objects.name))[1]
        and team.owner_id = (select auth.uid())
        and team.archived_at is null
    )
  );

drop policy if exists team_logos_owner_update on storage.objects;
create policy team_logos_owner_update
  on storage.objects for update to authenticated
  using (
    bucket_id = 'team-logos'
    and exists (
      select 1 from public.teams as team
      where team.id::text = (storage.foldername(objects.name))[1]
        and team.owner_id = (select auth.uid())
        and team.archived_at is null
    )
  )
  with check (
    bucket_id = 'team-logos'
    and exists (
      select 1 from public.teams as team
      where team.id::text = (storage.foldername(objects.name))[1]
        and team.owner_id = (select auth.uid())
        and team.archived_at is null
    )
  );

drop policy if exists team_logos_owner_delete on storage.objects;
create policy team_logos_owner_delete
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'team-logos'
    and exists (
      select 1 from public.teams as team
      where team.id::text = (storage.foldername(objects.name))[1]
        and team.owner_id = (select auth.uid())
    )
  );
