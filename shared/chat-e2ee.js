/*
 * Device-local end-to-end encryption for team chat.
 *
 * - Each browser/device owns an ECDH P-256 identity key. The private key stays
 *   in IndexedDB on that device and is never sent anywhere.
 * - A message is encrypted separately for every authorized device using an
 *   ephemeral ECDH key, HKDF-SHA-256 and AES-GCM.
 * - Plaintext chat history is stored only in this device's IndexedDB.
 * - Supabase Realtime broadcasts the ciphertext envelopes; nothing is stored.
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
  const MAX_HISTORY = 500;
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
    let pair;
    let publicKeyJwk;
    try {
      pair = await crypto.subtle.generateKey(
        { name: 'ECDH', namedCurve: 'P-256' },
        false,
        ['deriveBits']
      );
      publicKeyJwk = await crypto.subtle.exportKey('jwk', pair.publicKey);
    } catch (error) {
      // Some older WebViews refuse to export a public key from a
      // non-extractable pair. Regenerate extractable and keep the private key
      // on this device only.
      pair = await crypto.subtle.generateKey(
        { name: 'ECDH', namedCurve: 'P-256' },
        true,
        ['deriveBits']
      );
      publicKeyJwk = await crypto.subtle.exportKey('jwk', pair.publicKey);
    }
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

  async function loadPrivateKey() {
    const stored = await idbGet(KEY_STORE, 'identity');
    if (!stored || !stored.privateKey) throw new Error('Encryption key is missing on this device.');
    return stored.privateKey;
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
    const additionalData = encoder.encode(String(aad || '') + '|' + senderDeviceId + '|' + recipientDeviceId);
    const ciphertext = await crypto.subtle.encrypt(
      { name: 'AES-GCM', iv, additionalData },
      key,
      encoder.encode(String(plaintext))
    );
    return {
      v: 1,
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
    if (!envelope || envelope.v !== 1 || !envelope.eph || !envelope.salt || !envelope.iv || !envelope.ct) return null;
    const deviceId = getDeviceId();
    if (envelope.to !== deviceId) return null;
    const privateKey = await loadPrivateKey();
    const key = await deriveAesKey(
      privateKey,
      envelope.eph,
      base64ToBytes(envelope.salt),
      envelopeInfo(senderDeviceId, deviceId)
    );
    const additionalData = encoder.encode(String(aad || '') + '|' + senderDeviceId + '|' + deviceId);
    const plaintext = await crypto.subtle.decrypt(
      { name: 'AES-GCM', iv: base64ToBytes(envelope.iv), additionalData },
      key,
      base64ToBytes(envelope.ct)
    );
    return decoder.decode(plaintext);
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

  async function clearHistory(conversationId) {
    if (!conversationId) return true;
    return idbDelete(HISTORY_STORE, conversationId);
  }

  function moderationFlags(text) {
    const raw = String(text || '').toLowerCase();
    const value = raw.replace(/(.)\1{2,}/g, '$1$1');
    const flags = [];
    if (/(kill|murder|stab|shoot|beat)\s+(you|u|him|her|them)\b/.test(value) ||
        /\bkys\b/.test(value) || /go\s+die/.test(value) ||
        /(unna|unai|nee|ne)\s+(konnu|kolruven|adippen)/.test(value) ||
        /(உன்னை|உனை)\s*(கொல்வேன்|அடிப்பேன்)/.test(raw)) {
      flags.push('threat');
    }
    if (/\b(fuck|fucking|motherfuck|bitch|bastard|cunt|asshole|dickhead|shithead|whore|slut|thayoli|tayoli|otha|kootha|naaye|pottai|loosu)\b/.test(value) ||
        /(தாயோளி|ஓத்தா|கூதா|நாயே|பொட்டை|லூசு)/.test(raw)) {
      flags.push('abusive');
    }
    if (/\b(nigg|faggot|retard|chink|kike|tranny)\b/.test(value)) flags.push('hate');
    if (/(send|show|want|need)\s+(me\s+)?(your\s+)?(nude|nudes|porn|naked)|sexting|blowjob|handjob|sex\s+chat/.test(value)) flags.push('sexual');
    if (/(bit\.ly|tinyurl\.com|t\.me\/|wa\.me\/|free\s+money|earn\s+money|loan\s+offer|click\s+here\s+to\s+win|double\s+your\s+money)/.test(value)) flags.push('spam');
    if (/(no\s+one\s+wants\s+you|you\s+are\s+(worthless|useless|trash|a\s+loser)|nobody\s+likes\s+you|shut\s+up\s+(idiot|moron))/.test(value)) flags.push('harassment');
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
    computeSafetyNumber,
    isSafetyNumberVerified,
    markSafetyNumberVerified,
    loadHistory,
    replaceHistory,
    appendHistory,
    clearHistory,
    moderationFlags,
    moderationMessage
  };
})();
