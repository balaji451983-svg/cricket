# Cricket Connect + Gemini setup

## What is connected

- Both pages use the project's public Supabase URL and publishable key from `shared/supabase-config.js`. This key is intended for browser use; no service-role key is present in the frontend.
- Both pages load the same Supabase client configuration and persist one Supabase Auth session. Users can sign in with email/password, create an account, or request an email sign-in link.
- The `cricket-ai` Edge Function verifies the signed-in user, calls Gemini server-side, and saves AI conversations/messages to Supabase. Procedural answers are prompted to use concise numbered steps and headings; the chat safely renders headings, lists, and code blocks.
- Cricket Team Connect loads and saves one profile per authenticated user, settings, up to three independent teams, match requests, matches, and notifications through Supabase.
- Profiles are keyed by the authenticated user ID, so profile edits update one existing row. The Profile page lists each owned team separately and links to team management.
- Team chat becomes available after a match request is accepted. Conversation metadata and read markers use `chat_conversations` and `chat_conversation_reads`; message plaintext is kept only in device-local storage, and encrypted envelopes are relayed over Supabase Realtime without permanent server storage.
- Additive account, profile, team-management, and logo migrations are applied to the connected Supabase project; existing tables and user records were retained.
- Active teams have database-assigned slots A–C. A transaction-safe owner lock and trigger enforce the three-active-team limit. Each team saves its own logo, captain, private contact, roster, availability, location, format, ball type, ground preference, and description. Removing a team archives it rather than deleting related match/chat records, and makes its slot available again.
- Team row-level security allows owners and team members to access their teams, authenticated users to discover available non-archived teams, and match/chat participants to retain access to related team profiles. Private captain contacts remain owner-only.
- Available teams expose their discovery profile (including captain name and roster). Captain contact numbers are stored separately in `team_private_details`, whose RLS permits access only to the owning account.
- Match requests are scheduled in `Asia/Kolkata` between 4:00 AM and 7:00 PM. Send Match Request offers 1-, 2-, and 3-hour durations; the Team Details calendar supports 60–180 minute durations in 30-minute increments. PostgreSQL validates both teams' availability, duration, cooldowns, and overlapping pending or confirmed fixtures under per-team transaction locks.
- My Team Details includes an independent calendar for each saved team. It displays four daily start slots (04:00, 08:00, 12:00, 16:00), allows 1–3 hour durations, and gets available/booked states from an authenticated Supabase function. A selected opponent receives a pending match request; the existing acceptance flow creates the confirmed match. No new booking table was added.
- Accepting a request atomically creates the scheduled match and dedicated team conversation. Only confirmed upcoming matches receive a Stadium Match Pass with a server-generated ticket ID and QR token; `verify_match_ticket` validates the token and live booking status on the public verification page. The pass and the match details view can generate a branded PDF ticket in the browser. Match cancellations require the opposing team's approval and must be requested and approved before the 30-minute cutoff. An approved cancellation starts a database-enforced 30-minute cooldown for the requesting account across all its teams.
- The Live Scoreboard uses participant-only RLS and authenticated database functions. It stores both innings and immutable delivery events; scoring tracks legal balls, batter/bowler figures, extras, strike rotation, over changes, targets, results, and Realtime updates.
- The chat offers a user-confirmed phone-sharing action, persisted call requests with accept/reject statuses, and participant-scoped unread-message markers. Team messages are end-to-end encrypted with per-device ECDH keys, a safety number for verification, and client-side content checks; plaintext history stays on each device. Offline recipients cannot receive a message because the service keeps no message history.
- Profile settings include an optional account-owner age and opponent age range, enforced in both directions by backend match checks. Age preferences are not exposed in team discovery. Eight original cartoon avatars can be selected and saved in profile preferences.
- Existing captain names and private contact numbers stored in legacy account state were backfilled into the matching team records without overwriting existing non-empty values.
- Team logos use the public `team-logos` storage bucket (JPG, PNG, or WebP, up to 2 MB). Authenticated storage policies restrict upload, replacement, and deletion to the team owner.
- Existing unscoped browser demo state is not imported into a user's account. Team, notification, match, and conversation changes are subscribed to through Supabase Realtime.

## Run the unified app

1. Install Python 3 if it is not already available. The project uses CDN-loaded Supabase JS and Tailwind; no npm install is required.
2. From the project folder (the folder containing `cricket_team_connect`, `cricket_ai_white_green`, and `shared`), run:

   ```powershell
   py -m http.server 8001
   ```

   If `py` is unavailable, use `python -m http.server 8000`.
3. Open `http://localhost:8001/cricket_team_connect/code.html`. Use the account control to sign in or create an account. Click the floating robot to open the embedded AI assistant; its conversation history loads from the same signed-in account.
4. In Supabase **Authentication → URL Configuration**, add `http://localhost:8001/**` to the allowed redirect URLs. Confirm the email provider is enabled if email confirmation or magic links are used.
5. Keep `GEMINI_API_KEY` in Supabase Edge Function Secrets. It is never put in this repository, browser storage, or network responses.
6. The active `cricket-ai` Edge Function is version 8 with `verify_jwt=true`; it uses the configured `gemini-3.5-flash-lite` model and accepts English, Tamil, and Tanglish response preferences. Gemini credentials remain in Supabase Edge Function Secrets.
7. An authenticated local request was tested against the previous function version. Version 8 has been deployed with the updated response-formatting prompt; an authenticated request against version 8 still needs verification.
8. The `ai_conversations` and `ai_messages` tables retain owner-scoped RLS. The dedicated **Settings → Test Gemini Connection** action remains administrator-only. Normal AI chat requires an authenticated Supabase session.

## Publish on Vercel

The project includes `vercel.json` so the site root opens Cricket Connect and `/ai` opens the assistant. From this project folder:

```powershell
npm install --global vercel
vercel login
vercel
vercel --prod
```

Vercel prints the public deployment URL after `vercel --prod` completes. Add that deployment origin to Supabase **Authentication → URL Configuration** as an allowed redirect URL (for example, `https://your-project.vercel.app/**`) before using email confirmation or magic links. No Gemini secret belongs in Vercel; keep `GEMINI_API_KEY` only in Supabase Edge Function Secrets.

Do not open the HTML pages with `file://`. File URLs do not provide the stable shared origin and redirect URL required for the two pages to use the same persistent browser session. The earlier “Sign in to sync chats” prompt was not a request for a separate Cricket Connect account: it appeared because the AI page had no authenticated Supabase session. A conversation-ID handoff bug could also cause later messages to start new conversations; the AI client now retains the server UUID and loads history from Supabase into memory only.

The admin email allowlist is stored in the database with RLS enabled and no client-access policy. To change it, update `public.gemini_admins` through the Supabase SQL Editor. Do not add a service-role key to the frontend.

## Current verification limits

- The local app loaded over HTTP while signed out. Password visibility toggled correctly; all seven footer policy/about/contact dialogs opened with the expected titles and closed; mobile widths from 320 to 768 pixels and desktop widths from 1024 to 1440 pixels had no horizontal overflow. Existing CDN Tailwind/Three.js deprecation warnings remain.
- The authenticated Gemini request returned HTTP 200 from the `cricket-ai` Edge Function. Both the user prompt and Gemini response were verified in `ai_messages`, and the saved test conversation was removed afterward.
- AI conversation RLS policies were queried and confirmed to scope reads, writes, updates, and deletes to the authenticated owner. AI message reads require ownership of the parent conversation; inserts remain server-side.
- The existing account's team profile loaded from Supabase. Registration, account switching, browser-based team create/edit/archive, team-logo uploads, cross-account privacy, team-chat delivery, and notification delivery were not exercised end-to-end.
- Supabase schema inspection confirmed team-slot/archive/roster/logo columns, private-contact RLS, and owner-restricted logo write policies. A temporary database test confirmed the fourth active team is rejected, archived slots can be reused, and all test rows were removed; maximum active-team count remains one in the existing data.
- A rollback-only Supabase test created three fixture teams, verified a fourth was rejected, confirmed updating Team A left Teams B/C unchanged, and confirmed archiving Team B allowed a replacement in slot B. It also checked owner/public/participant team visibility, cross-owner profile/contact isolation, and one profile row per test Auth user; fixtures were rolled back.
- The floating robot opened and closed the embedded AI chat frame. AI conversation-history retrieval after refresh still needs authenticated verification.
- The newly deployed version 8 Edge Function is active with JWT verification enabled; its updated prompt has not yet been exercised with an authenticated Gemini request.
- The language selector synchronizes the selected AI response language, but not every static label on every Cricket Connect screen has a complete Tamil/Tanglish translation yet.
- Trigger-only database functions have execution revoked for `anon` and `authenticated` roles. The remaining Supabase security-advisor warning is that leaked-password protection is disabled; enable it in **Authentication → Security and Protection** before production use.
- The booking, cancellation/cooldown, and scoreboard database migrations are applied. Tests passed for the 4:00 AM/7:00 PM schedule boundaries, overlap rejection, the 30-minute cancellation cutoff, approval/cooldown enforcement, rollback-only request → acceptance → chat, and scorekeeping including extras, innings changes, wicket attribution, and target/result calculation. All test transactions rolled back without leaving request, match, conversation, score, or notification records.
- The team calendar RPC was tested with three separate fixture teams: each returned four slots, custom 1-hour and 3-hour requests were accepted, booked slots were disabled, the other teams' availability remained independent, and an overlapping request was rejected. A separate rollback-only test confirmed the backend rejects requests from an unavailable source team. All fixtures were rolled back.
- A browser smoke test on the current sign-in page verified the password toggle and footer dialogs. Authenticated profile, avatar, age-preference, call-request, unread-state, and match booking flows still need account-backed UI verification.
- The app loaded over local HTTP and displayed the Live Scoreboard navigation. The shared browser restored an existing session, so no account-specific browser mutations were performed; one transient resource returned HTTP 502 during reload. No application JavaScript exception was observed. Authenticated cross-device Realtime delivery remains unverified.
- Genuine end-to-end encryption and location sharing are not implemented. Do not treat stored chat as confidential from the service or share sensitive location data through chat. The contact-share action requires confirmation and explicitly warns users that messages are stored unencrypted.
- The score-event tests covered wides/no-balls, legal-ball counts, extras, innings transition, target chase, result calculation, and message notification delivery. Wicket selection, a full match with standard overs, and simultaneous real-user scoring still need an authenticated UI test.
- Not every static label is translated on every screen. Account switching, registration/login/logout, real team discovery/request UI, cancellation approvals and cooldown countdowns, Gemini language responses, and notification-read state still need end-to-end browser tests.

## Local files

- `supabase/migrations/20261209153000_cricket_platform.sql`
- `supabase/migrations/20261209160000_security_hardening.sql`
- `supabase/migrations/20261209170000_ai_chat_request_idempotency.sql`
- `supabase/migrations/20261210120000_account_scoped_platform_state.sql`
- `supabase/migrations/20261210130000_restrict_trigger_function_execution.sql`
- `supabase/migrations/20261210140000_user_team_management.sql`
- `supabase/migrations/20261210150000_registration_phone_profile.sql`
- `supabase/migrations/20261210160000_profile_details.sql`
- `supabase/migrations/20261210170000_team_logos.sql`
- `supabase/migrations/20261210171000_backfill_team_profile_metadata.sql`
- `supabase/migrations/20261210180000_match_booking_cancellation.sql`
- `supabase/migrations/20261210190000_live_scoreboard.sql`
- `supabase/migrations/20261210191000_scoreboard_batter_faced.sql`
- `supabase/migrations/20261210192000_team_message_notifications.sql`
- `supabase/migrations/20261210193000_team_profile_visibility.sql`
- `supabase/migrations/20261210194000_team_match_calendar.sql`
- `supabase/migrations/20261210195000_match_availability_backend.sql`
- `supabase/migrations/20261210200000_profile_matching_and_conversation_calls.sql`
- `supabase/functions/cricket-ai/index.ts`
- `shared/supabase-config.js`
- `shared/cricket-supabase.js`
