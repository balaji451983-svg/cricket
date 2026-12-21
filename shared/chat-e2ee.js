/*
 * Device-local end-to-end encryption for team chat.
 *
 * - Each browser/device owns an ECDH P-256 identity key. The private key stays
 *   in IndexedDB on that device and is never sent anywhere in plaintext.
 * - A message is encrypted separately for every authorized device using an
 *   ephemeral ECDH key, HKDF-SHA-256 and AES-GCM. Supabase stores only the
 *   ciphertext envelopes; plaintext lives on the participants' devices.
 * - An optional passphrase-wrapped copy of the private key can be stored in
 *   Supabase (PBKDF2-SHA-256 + AES-GCM) so a user can restore an older device
 *   identity on a new device. The passphrase never leaves the device.
 *
 * This file is intentionally dependency-free and exposes window.ChatE2EE.
 */
(function () {
  'use strict';

  const DB_NAME = 'batzilo-e2ee';
  const DB_VERSION = 1;
  const KEY_STORE = 'keys';
  const HISTORY_STORE = 'history';
  const DEVICE_ID_KEY = 'batzilo.e2ee.deviceId';
  const VERIFIED_KEY = 'batzilo.e2ee.verifiedSafetyNumbers';
  const MAX_HISTORY = 1000;
  const BACKUP_ITERATIONS = 210000;
  const encoder = new TextEncoder();
  const decoder = new TextDecoder();

  let dbPromise = null;

  function openDatabase() {
    if (dbPromise) return dbPromise;
    dbPromise = new Promise((resolve, reject) => {
      const request = indexedDB.open(DB_NAME, DB_VERSION);
      request.onupgradeneeded = () => {
        const db = request.result;
        if (!db.objectStoreNames.contains(KEY_STORE)) db.createObjectStore(KEY_STORE);
        if (!db.objectStoreNames.contains(HISTORY_STORE)) {
          db.createObjectStore(HISTORY_STORE, { keyPath: 'conversationId' });
        }
      };
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error || new Error('Could not open encrypted storage.'));
    });
    return dbPromise;
  }

  function idbGet(storeName, key) {
    return openDatabase().then(db => new Promise((resolve, reject) => {
      const tx = db.transaction(storeName, 'readonly');
      const request = tx.objectStore(storeName).get(key);
      request.onsuccess = () => resolve(request.result || null);
      request.onerror = () => reject(request.error || new Error('Could not read encrypted storage.'));
    }));
  }

  function idbPut(storeName, value, key) {
    return openDatabase().then(db => new Promise((resolve, reject) => {
      const tx = db.transaction(storeName, 'readwrite');
      const store = tx.objectStore(storeName);
      const request = key === undefined ? store.put(value) : store.put(value, key);
      request.onsuccess = () => resolve(true);
      request.onerror = () => reject(request.error || new Error('Could not write encrypted storage.'));
    }));
  }

  function idbDelete(storeName, key) {
    return openDatabase().then(db => new Promise((resolve, reject) => {
      const tx = db.transaction(storeName, 'readwrite');
      const request = tx.objectStore(storeName).delete(key);
      request.onsuccess = () => resolve(true);
      request.onerror = () => reject(request.error || new Error('Could not clear encrypted storage.'));
    }));
  }

  function bytesToBase64(buffer) {
    const bytes = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
    let binary = '';
    for (let index = 0; index < bytes.length; index += 1) binary += String.fromCharCode(bytes[index]);
    return btoa(binary);
  }

  function base64ToBytes(value) {
    const binary = atob(String(value || ''));
    const bytes = new Uint8Array(binary.length);
    for (let index = 0; index < binary.length; index += 1) bytes[index] = binary.charCodeAt(index);
    return bytes;
  }

  function randomBytes(length) {
    return crypto.getRandomValues(new Uint8Array(length));
  }

  function getDeviceId() {
    let deviceId = localStorage.getItem(DEVICE_ID_KEY);
    if (!deviceId || !/^[A-Za-z0-9._-]{8,128}$/.test(deviceId)) {
      deviceId = crypto.randomUUID();
      localStorage.setItem(DEVICE_ID_KEY, deviceId);
    }
    return deviceId;
  }

  async function createIdentity() {
    // Extractable so the private key can be wrapped for an encrypted backup.
    // It still never leaves this device unwrapped.
    const pair = await crypto.subtle.generateKey(
      { name: 'ECDH', namedCurve: 'P-256' },
      true,
      ['deriveBits']
    );
    const publicKeyJwk = await crypto.subtle.exportKey('jwk', pair.publicKey);
    return { privateKey: pair.privateKey, publicKeyJwk };
  }

  async function ensureDeviceIdentity() {
    const deviceId = getDeviceId();
    const stored = await idbGet(KEY_STORE, 'identity');
    if (stored && stored.deviceId === deviceId && stored.privateKey && stored.publicKeyJwk) {
      return { deviceId, publicKeyJwk: stored.publicKeyJwk };
    }
    const identity = await createIdentity();
    await idbPut(KEY_STORE, {
      deviceId,
      privateKey: identity.privateKey,
      publicKeyJwk: identity.publicKeyJwk,
      createdAt: new Date().toISOString()
    }, 'identity');
    return { deviceId, publicKeyJwk: identity.publicKeyJwk };
  }

  async function loadIdentityRecord() {
    const stored = await idbGet(KEY_STORE, 'identity');
    if (!stored || !stored.privateKey) throw new Error('Encryption key is missing on this device.');
    return stored;
  }

  async function loadPrivateKey() {
    const stored = await loadIdentityRecord();
    return stored.privateKey;
  }

  async function canBackupIdentity() {
    try {
      const stored = await loadIdentityRecord();
      await crypto.subtle.exportKey('jwk', stored.privateKey);
      return true;
    } catch (error) {
      return false;
    }
  }

  async function deriveAesKey(privateKey, publicKeyJwk, salt, infoText) {
    const publicKey = await crypto.subtle.importKey(
      'jwk',
      publicKeyJwk,
      { name: 'ECDH', namedCurve: 'P-256' },
      false,
      []
    );
    const sharedBits = await crypto.subtle.deriveBits(
      { name: 'ECDH', public: publicKey },
      privateKey,
      256
    );
    const hkdfKey = await crypto.subtle.importKey('raw', sharedBits, 'HKDF', false, ['deriveKey']);
    return crypto.subtle.deriveKey(
      {
        name: 'HKDF',
        hash: 'SHA-256',
        salt,
        info: encoder.encode(infoText)
      },
      hkdfKey,
      { name: 'AES-GCM', length: 256 },
      false,
      ['encrypt', 'decrypt']
    );
  }

  function envelopeInfo(senderDeviceId, recipientDeviceId) {
    return 'batzilo-team-chat-v1|' + senderDeviceId + '|' + recipientDeviceId;
  }

  // AAD binds a ciphertext to one conversation, one message and one device pair,
  // so an envelope can never be replayed into another message or chat.
  function messageAad(conversationId, messageId, senderDeviceId, recipientDeviceId) {
    return 'batzilo-team-chat-v2|chat|' + String(conversationId || '') + '|' + String(messageId || '') +
      '|' + String(senderDeviceId || '') + '|' + String(recipientDeviceId || '');
  }

  async function encryptForDevice(plaintext, recipientJwk, senderDeviceId, recipientDeviceId, aad) {
    const ephemeral = await crypto.subtle.generateKey(
      { name: 'ECDH', namedCurve: 'P-256' },
      true,
      ['deriveBits']
    );
    const ephemeralJwk = await crypto.subtle.exportKey('jwk', ephemeral.publicKey);
    const salt = randomBytes(16);
    const iv = randomBytes(12);
    const key = await deriveAesKey(
      ephemeral.privateKey,
      recipientJwk,
      salt,
      envelopeInfo(senderDeviceId, recipientDeviceId)
    );
    const additionalData = encoder.encode(String(aad || ''));
    const ciphertext = await crypto.subtle.encrypt(
      { name: 'AES-GCM', iv, additionalData },
      key,
      encoder.encode(String(plaintext))
    );
    return {
      v: 2,
      to: recipientDeviceId,
      eph: ephemeralJwk,
      salt: bytesToBase64(salt),
      iv: bytesToBase64(iv),
      ct: bytesToBase64(ciphertext)
    };
  }

  async function encryptForDevices(plaintext, devices, aad) {
    const identity = await ensureDeviceIdentity();
    const seen = new Set();
    const envelopes = [];
    for (const device of Array.isArray(devices) ? devices : []) {
      const deviceId = device && device.deviceId ? String(device.deviceId) : '';
      const jwk = device && device.publicKeyJwk;
      if (!deviceId || !jwk || seen.has(deviceId)) continue;
      seen.add(deviceId);
      envelopes.push(await encryptForDevice(plaintext, jwk, identity.deviceId, deviceId, aad));
    }
    return { senderDeviceId: identity.deviceId, envelopes };
  }

  async function decryptForOwnDevice(envelope, senderDeviceId, aad) {
    if (!envelope || (envelope.v !== 1 && envelope.v !== 2) || !envelope.eph || !envelope.salt || !envelope.iv || !envelope.ct) return null;
    const deviceId = getDeviceId();
    if (envelope.to !== deviceId) return null;
    const privateKey = await loadPrivateKey();
    const key = await deriveAesKey(
      privateKey,
      envelope.eph,
      base64ToBytes(envelope.salt),
      envelopeInfo(senderDeviceId, deviceId)
    );
    const additionalData = encoder.encode(String(aad || ''));
    const plaintext = await crypto.subtle.decrypt(
      { name: 'AES-GCM', iv: base64ToBytes(envelope.iv), additionalData },
      key,
      base64ToBytes(envelope.ct)
    );
    return decoder.decode(plaintext);
  }

  // Encrypt a structured message payload (text or rich card) to every device.
  async function encryptMessagePayload(payload, devices, ids) {
    const conversationId = ids && ids.conversationId;
    const messageId = ids && ids.messageId;
    const identity = await ensureDeviceIdentity();
    const seen = new Set();
    const envelopes = [];
    for (const device of Array.isArray(devices) ? devices : []) {
      const deviceId = device && device.deviceId ? String(device.deviceId) : '';
      const jwk = device && device.publicKeyJwk;
      if (!deviceId || !jwk || seen.has(deviceId)) continue;
      seen.add(deviceId);
      const aad = messageAad(conversationId, messageId, identity.deviceId, deviceId);
      envelopes.push(await encryptForDevice(JSON.stringify(payload), jwk, identity.deviceId, deviceId, aad));
    }
    // Both spellings are stored so older rows (camelCase) stay decryptable.
    return { v: 2, sender_device_id: identity.deviceId, senderDeviceId: identity.deviceId, envelopes };
  }

  // Returns the parsed payload, or null when no envelope targets this device.
  async function decryptMessagePayload(envelope, senderDeviceId, ids) {
    const conversationId = ids && ids.conversationId;
    const messageId = ids && ids.messageId;
    const ownDeviceId = getDeviceId();
    const aad = messageAad(conversationId, messageId, senderDeviceId, ownDeviceId);
    const plaintext = await decryptForOwnDevice(envelope, senderDeviceId, aad);
    if (!plaintext) return null;
    try {
      return JSON.parse(plaintext);
    } catch (error) {
      return { v: 1, kind: 'text', text: plaintext };
    }
  }

  async function computeSafetyNumber(devices) {
    const entries = (Array.isArray(devices) ? devices : [])
      .map(device => [
        String(device.userId || ''),
        String(device.deviceId || ''),
        JSON.stringify(device.publicKeyJwk || {})
      ].join(':'))
      .filter(entry => entry.replace(/:/g, ''))
      .sort();
    const digest = await crypto.subtle.digest('SHA-256', encoder.encode(entries.join('|')));
    const bytes = new Uint8Array(digest);
    let digits = '';
    for (let index = 0; index < bytes.length; index += 1) digits += String(bytes[index]).padStart(3, '0');
    return (digits.slice(0, 60).match(/.{5}/g) || []).join(' ');
  }

  function loadVerifiedMap() {
    try {
      const value = JSON.parse(localStorage.getItem(VERIFIED_KEY) || '{}');
      return value && typeof value === 'object' ? value : {};
    } catch (error) {
      return {};
    }
  }

  function isSafetyNumberVerified(conversationId, safetyNumber) {
    if (!conversationId || !safetyNumber) return false;
    return loadVerifiedMap()[conversationId] === safetyNumber;
  }

  function markSafetyNumberVerified(conversationId, safetyNumber) {
    if (!conversationId || !safetyNumber) return false;
    const map = loadVerifiedMap();
    map[conversationId] = safetyNumber;
    try { localStorage.setItem(VERIFIED_KEY, JSON.stringify(map)); } catch (error) { return false; }
    return true;
  }

  async function loadHistory(conversationId) {
    if (!conversationId) return [];
    const row = await idbGet(HISTORY_STORE, conversationId);
    return row && Array.isArray(row.messages) ? row.messages : [];
  }

  async function replaceHistory(conversationId, messages) {
    if (!conversationId) return [];
    const trimmed = (Array.isArray(messages) ? messages : []).slice(-MAX_HISTORY);
    await idbPut(HISTORY_STORE, { conversationId, messages: trimmed, updatedAt: new Date().toISOString() });
    return trimmed;
  }

  async function appendHistory(conversationId, message) {
    const messages = await loadHistory(conversationId);
    if (message && message.id && messages.some(item => item.id === message.id)) return messages;
    messages.push(message);
    return replaceHistory(conversationId, messages);
  }

  // Insert or replace one message (used when the server row supersedes an
  // optimistic local message with the same client id).
  async function mergeHistoryMessage(conversationId, message) {
    if (!conversationId || !message) return [];
    const messages = await loadHistory(conversationId);
    const index = messages.findIndex(item => item && (
      (message.id && item.id === message.id) ||
      (message.clientId && (item.id === message.clientId || item.clientId === message.clientId))
    ));
    if (index >= 0) messages[index] = Object.assign({}, messages[index], message);
    else messages.push(message);
    messages.sort((a, b) => Date.parse(a.createdAt || '') - Date.parse(b.createdAt || ''));
    return replaceHistory(conversationId, messages);
  }

  async function markHistoryMessage(conversationId, messageId, patch) {
    if (!conversationId || !messageId || !patch) return [];
    const messages = await loadHistory(conversationId);
    const target = messages.find(item => item && (item.id === messageId || item.clientId === messageId));
    if (!target) return messages;
    Object.assign(target, patch);
    return replaceHistory(conversationId, messages);
  }

  async function clearHistory(conversationId) {
    if (!conversationId) return true;
    return idbDelete(HISTORY_STORE, conversationId);
  }

  function backupAad(deviceId) {
    return 'batzilo-key-backup-v1|' + String(deviceId || '');
  }

  async function derivePassphraseKey(passphrase, salt, iterations, usage) {
    if (String(passphrase || '').length < 8) throw new Error('Use a backup passphrase of at least 8 characters.');
    const bits = await crypto.subtle.importKey('raw', encoder.encode(String(passphrase)), 'PBKDF2', false, ['deriveKey']);
    return crypto.subtle.deriveKey(
      { name: 'PBKDF2', salt, iterations: iterations || BACKUP_ITERATIONS, hash: 'SHA-256' },
      bits,
      { name: 'AES-GCM', length: 256 },
      false,
      [usage]
    );
  }

  // Wrap this device's private key with a user passphrase. Only the wrapped
  // ciphertext is meant to be stored remotely.
  async function createKeyBackup(passphrase) {
    const stored = await loadIdentityRecord();
    let privateJwk;
    try {
      privateJwk = await crypto.subtle.exportKey('jwk', stored.privateKey);
    } catch (error) {
      throw new Error('This device key was created without backup support. Rotate the device key to enable encrypted backup.');
    }
    const salt = randomBytes(16);
    const iv = randomBytes(12);
    const kek = await derivePassphraseKey(passphrase, salt, BACKUP_ITERATIONS, 'encrypt');
    const ciphertext = await crypto.subtle.encrypt(
      { name: 'AES-GCM', iv, additionalData: encoder.encode(backupAad(stored.deviceId)) },
      kek,
      encoder.encode(JSON.stringify(privateJwk))
    );
    return {
      v: 1,
      kdf: 'PBKDF2-SHA256',
      iterations: BACKUP_ITERATIONS,
      deviceId: stored.deviceId,
      publicKeyJwk: stored.publicKeyJwk,
      salt: bytesToBase64(salt),
      iv: bytesToBase64(iv),
      ct: bytesToBase64(ciphertext),
      createdAt: new Date().toISOString()
    };
  }

  // Restore a wrapped key: this device adopts the backed-up device identity so
  // messages addressed to that device can be decrypted again.
  async function restoreKeyBackup(passphrase, wrapped) {
    if (!wrapped || !wrapped.ct || !wrapped.salt || !wrapped.iv || !wrapped.deviceId) {
      throw new Error('This backup is incomplete or was not created by BATZILO chat.');
    }
    const kek = await derivePassphraseKey(passphrase, base64ToBytes(wrapped.salt), Number(wrapped.iterations) || BACKUP_ITERATIONS, 'decrypt');
    let plaintext;
    try {
      plaintext = await crypto.subtle.decrypt(
        { name: 'AES-GCM', iv: base64ToBytes(wrapped.iv), additionalData: encoder.encode(backupAad(wrapped.deviceId)) },
        kek,
        base64ToBytes(wrapped.ct)
      );
    } catch (error) {
      throw new Error('That passphrase could not unlock this backup.');
    }
    const privateJwk = JSON.parse(decoder.decode(plaintext));
    const privateKey = await crypto.subtle.importKey(
      'jwk', privateJwk, { name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']
    );
    // EC private JWKs also carry the public coordinates; prefer the stored JWK.
    const publicKeyJwk = wrapped.publicKeyJwk || {
      kty: privateJwk.kty, crv: privateJwk.crv, x: privateJwk.x, y: privateJwk.y, ext: true, key_ops: []
    };
    localStorage.setItem(DEVICE_ID_KEY, String(wrapped.deviceId));
    await idbPut(KEY_STORE, {
      deviceId: wrapped.deviceId,
      privateKey,
      publicKeyJwk,
      createdAt: new Date().toISOString(),
      restoredAt: new Date().toISOString()
    }, 'identity');
    return { deviceId: wrapped.deviceId, publicKeyJwk };
  }

  // Discard this device identity and create a new one. Older messages that were
  // only encrypted for the old device become unreadable unless a backup exists.
  async function rotateIdentity() {
    await idbDelete(KEY_STORE, 'identity');
    localStorage.removeItem(DEVICE_ID_KEY);
    return ensureDeviceIdentity();
  }

  async function identitySummary() {
    const stored = await loadIdentityRecord();
    return {
      deviceId: stored.deviceId,
      publicKeyJwk: stored.publicKeyJwk,
      createdAt: stored.createdAt || '',
      canBackup: await canBackupIdentity()
    };
  }

  // Client-side pre-send check only. Team chat is end-to-end encrypted, so the
  // server never sees plaintext; the same categories the server RPC uses are
  // mirrored here so a blocked message is never encrypted or uploaded.
  function moderationFlags(text) {
    const raw = String(text || '').toLowerCase();
    const value = raw
      .replace(/[01345$@7]/g, ch => ({ '0': 'o', '1': 'i', '3': 'e', '4': 'a', '5': 's', '$': 's', '@': 'a', '7': 't' }[ch] || ch))
      .replace(/(.)\1{2,}/g, '$1$1');
    const flags = [];
    const directThreat = /(?:kill|murder|stab|shoot)\s*(?:you|u|him|her|them|yourself)\b/.test(value) ||
      /\bbeat\s+(?:you|u|him|her|them)\s+up\b/.test(value) ||
      /\bkys\b/.test(value) || /go\s+die/.test(value) || /i\s+will\s+find\s+you/.test(value) ||
      /threaten\s+to\s+(?:kill|hurt|attack)/.test(value) ||
      /(?:unna|unai|nee|ne|you|u)\s+(?:konnu|kolruven|kolren|adippen|veturen)/.test(value) ||
      /(உன்னை|உனை)\s*(கொல்வேன்|அடிப்பேன்)/.test(raw) ||
      /(?:we|i)\s+will\s+(?:beat|hurt|attack)\s+(?:you|u)\b/.test(value);
    // Common asterisk-masked profanity ("f**k", "sh*t", "b**ch") after the
    // repeated-character normalization above.
    const maskedAbuse = /(?:f\*+k?(?:ing|er|ed|s)?|sh\*+t|b\*+t?ch|a\*+hole|c\*+nt)/.test(value);
    const abuse = maskedAbuse || /(?:fuck|fucking|motherfuck|bitch|bastard|cunt|asshole|dickhead|shithead|whore|slut|thaayoli|tayoli|thayoli|othaa|otha|kootha|kotha|naaye|naayey|pottai|pottaiyan|loosu)/.test(value) ||
      /(தாயோளி|ஓத்தா|கூதா|நாயே|பொட்டை|லூசு)/.test(raw);
    const hate = /(?:nigg|faggot|retard|chink|kike|tranny|paki\s+scum)/.test(value);
    const sexual = /(?:send|show|want|need)\s+(?:me\s+)?(?:your\s+)?(?:nude|nudes|porn|naked)|(?:sexting|sexual\s+favou?rs|blowjob|handjob|sex\s+chat)|nude\s+(?:photo|pic|pics)?\s*anuppu|unnoda\s+nude/.test(value);
    const spam = /(bit\.ly|tinyurl\.com|t\.me\/|wa\.me\/|free\s+money|earn\s+money|loan\s+offer|investment\s+plan|click\s+here\s+to\s+win|double\s+your\s+money)/.test(value);
    const harassment = /(no\s+one\s+wants\s+you|you\s+are\s+(?:worthless|useless|trash|a\s+loser)|shut\s+up\s+(?:idiot|moron|loser|fool|cheat)|nobody\s+likes\s+you|loosu\s+payale|loosu\s+paiyan|nee\s+oru\s+loosu|unaku\s+brain\s+illai|brain\s+illa\s+nee|useless\s+(?:cheats?|players?|team|losers?|bat(?:sman)?|bowlers?)|(?:you|u|ye)\s+(?:guys|all|both)\s+are\s+(?:useless|cheats?|trash|frauds?|losers?|pathetic)|match\s*fixing\s+(?:idiots?|cheats?|frauds?|scum)|(?:you|u|they|these)\s+(?:are|r)\s+match\s*fixing|fixing\s+matches|cheating\s+frauds?|trash\s+(?:your|ur|their|his|her|our)\s+team|don'?t\s+show\s+your\s+face|regret\s+playing|(?:you|u)\s+will\s+regret|wipe\s+the\s+floor\s+with\s+(?:you|u|your\s+team)|(?:we|i)\s+will\s+trash\s+(?:you|your\s+team))/.test(value);
    // Educational / quoted questions about a word are allowed, matching the
    // server-side classifier, unless there is a direct threat.
    const educational = /(what does|what is the meaning|meaning of|means what|enna artham|artham enna|definition|explain|for example|example:|quoted|quote:|i love you|love you|kill a process|process in programming|how do i kill a process)/.test(value);
    if (educational && !directThreat) return flags;
    const friendlyExclamation = /^\s*(fuck yeah|hell yeah|damn\s+good|shit[,\s]+(good|great|nice))/.test(value);
    if (directThreat) flags.push('threat');
    if (abuse && !(friendlyExclamation && !directThreat && !hate && !sexual && !harassment)) flags.push('abusive');
    if (hate) flags.push('hate');
    if (sexual) flags.push('sexual');
    if (spam) flags.push('spam');
    if (harassment) flags.push('harassment');
    return flags;
  }

  function moderationMessage(flags) {
    if (flags.includes('sexual')) return "Sorry! I can't help with sexual or inappropriate conversations. Let's keep this platform respectful and focus on cricket.";
    if (flags.includes('threat')) return 'Threatening or intimidating other users is not allowed. Your message was blocked on this device.';
    if (flags.includes('hate')) return 'Hateful content is not allowed. Your message was blocked on this device.';
    if (flags.includes('harassment') || flags.includes('abusive')) return 'Please maintain respectful communication. Abusive language is not allowed in BATZILO.';
    if (flags.includes('spam')) return 'Spam, scams and malicious links are not allowed in BATZILO.';
    return 'Sensitive or inappropriate content detected. Please follow our community guidelines.';
  }

  window.ChatE2EE = {
    ensureDeviceIdentity,
    getDeviceId,
    encryptForDevices,
    decryptForOwnDevice,
    encryptMessagePayload,
    decryptMessagePayload,
    messageAad,
    computeSafetyNumber,
    isSafetyNumberVerified,
    markSafetyNumberVerified,
    loadHistory,
    replaceHistory,
    appendHistory,
    mergeHistoryMessage,
    markHistoryMessage,
    clearHistory,
    createKeyBackup,
    restoreKeyBackup,
    rotateIdentity,
    identitySummary,
    canBackupIdentity,
    moderationFlags,
    moderationMessage
  };
})();
