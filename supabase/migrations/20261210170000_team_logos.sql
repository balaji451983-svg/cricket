alter table public.teams
  add column if not exists logo_path text;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'team-logos',
  'team-logos',
  true,
  2097152,
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists team_logos_public_read on storage.objects;
create policy team_logos_public_read
  on storage.objects for select to public
  using (bucket_id = 'team-logos');

drop policy if exists team_logos_owner_upload on storage.objects;
create policy team_logos_owner_upload
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'team-logos'
    and exists (
      select 1 from public.teams as team
      where team.id::text = (storage.foldername(name))[1]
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
      where team.id::text = (storage.foldername(name))[1]
        and team.owner_id = (select auth.uid())
        and team.archived_at is null
    )
  )
  with check (
    bucket_id = 'team-logos'
    and exists (
      select 1 from public.teams as team
      where team.id::text = (storage.foldername(name))[1]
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
      where team.id::text = (storage.foldername(name))[1]
        and team.owner_id = (select auth.uid())
    )
  );
