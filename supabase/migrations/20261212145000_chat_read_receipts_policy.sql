-- Read receipts: conversation participants may read both partners'
-- last_read_at markers for their own conversations (needed to show
-- Sent -> Delivered -> Read on the sender side). Insert/update policies
-- remain own-row only, so nobody can forge another user's read marker.
begin;

drop policy if exists "chat_conversation_reads_select_participant" on public.chat_conversation_reads;
create policy "chat_conversation_reads_select_participant"
  on public.chat_conversation_reads for select to authenticated
  using (
    exists (
      select 1
      from public.chat_conversations as conversation
      where conversation.id = chat_conversation_reads.conversation_id
        and (
          conversation.owner_id = (select auth.uid())
          or exists (
            select 1 from public.teams as team
            where team.id in (conversation.team_id, conversation.partner_team_id)
              and team.owner_id = (select auth.uid())
          )
          or exists (
            select 1 from public.team_members as member
            where member.team_id in (conversation.team_id, conversation.partner_team_id)
              and member.user_id = (select auth.uid())
          )
        )
    )
  );

notify pgrst, 'reload schema';
commit;
