# Team chat: device-local end-to-end encryption

## What is protected

- Each browser/device owns an ECDH P-256 identity key. The private key is a
  non-extractable `CryptoKey` stored in IndexedDB on that device and is never
  uploaded.
- Public keys are stored in `chat_devices`. `get_chat_device_keys()` returns the
  public keys of every device belonging to either team owner, and only to a
  participant in that conversation.
- A message is encrypted separately for every authorized device using an
  ephemeral ECDH key, HKDF-SHA-256 and AES-GCM. The message id and conversation
  id are authenticated as AES-GCM additional data.
- Ciphertext envelopes are sent over Supabase Realtime Broadcast. No message
  row, plaintext or model output is written to the service.
- Plaintext history is stored only in the sending/receiving device's IndexedDB,
  keyed by signed-in user and conversation.

## Key verification

- The app derives a safety number from the sorted device public keys.
- Both captains can compare the number in person or over a separate channel and
  mark it verified on each device.
- A changed device list changes the safety number, so a previous verification no
  longer counts.
- This detects key substitution by a compromised server, but only if the users
  actually compare the number.

## Deliberate tradeoffs

- **Live delivery only.** If the other team is offline, or is not inside this
  conversation, the broadcast is not stored and cannot be delivered later.
- **Client-side moderation.** Plaintext never reaches the server, so the
  server-side chat moderation ladder, automatic chat suspensions and supervisor
  plaintext review no longer apply to team chat. Blocked messages stay on the
  device. Abuse can still be reported voluntarily.
- **Per-device history.** There is no server history and no cross-device sync.
  Clearing browser data removes that device's history.
- **Attachments.** New image attachments are not sent through the encrypted
  path; the existing private bucket remains for legacy data.

## Verification performed

- In-browser ECDH/HKDF/AES-GCM encrypt-decrypt round trip.
- AES-GCM additional-data mismatch is rejected.
- IndexedDB append/load/clear of local history.
- Realtime Broadcast delivery between two browser tabs, followed by successful
  decryption.
- Production page load with a non-extractable private key and no JavaScript
  errors.
- A full two-account, two-device end-to-end test was not possible in this
  environment. The implementation should not be described as fully verified
  until that test is completed.
