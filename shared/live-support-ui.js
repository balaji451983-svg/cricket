/* User-side live human support integrated with the existing Lux AI Assistant. */
(function () {
  'use strict';

  const $ = (id) => document.getElementById(id);
  const state = {
    userId: null,
    requests: [],
    selectedId: null,
    conversation: null,
    removeRequestsChannel: null,
    removeMessagesChannel: null,
    poll: null,
    loading: false,
    sending: false,
    pendingClientMessageId: null,
    rating: 0,
  };

  function escapeHtml(value) {
    return String(value == null ? '' : value).replace(/[&<>"']/g, (c) => ({
      '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    }[c]));
  }
  function displayDate(value) {
    if (!value) return '—';
    const date = new Date(value);
    return Number.isNaN(date.getTime()) ? '—' : date.toLocaleString([], { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
  }
  function integration() { return window.CricSupabaseIntegration || null; }
  function message(el, text, kind) {
    if (!el) return;
    el.textContent = text || '';
    if (kind) el.dataset.kind = kind;
    else delete el.dataset.kind;
  }
  function selectedRequest() {
    return state.requests.find((item) => item.id === state.selectedId) || null;
  }
  function statusText(status) {
    const map = {
      submitted: 'Waiting for a human agent', waiting: 'Waiting for a human agent',
      assigned: 'Agent assigned', connected: 'Agent connected', in_conversation: 'Live chat',
      waiting_for_user: 'Waiting for your reply', resolved: 'Resolved', closed: 'Closed',
      rejected: 'Rejected', cancelled: 'Cancelled'
    };
    return map[String(status || '').toLowerCase()] || 'Support request';
  }
  function canSend(req) {
    return !!req && !['resolved', 'closed', 'rejected', 'cancelled'].includes(String(req.status || '').toLowerCase());
  }
  function cleanupRealtime() {
    if (state.removeRequestsChannel) { try { state.removeRequestsChannel(); } catch (_) {} }
    if (state.removeMessagesChannel) { try { state.removeMessagesChannel(); } catch (_) {} }
    state.removeRequestsChannel = null;
    state.removeMessagesChannel = null;
    if (state.poll) { clearInterval(state.poll); state.poll = null; }
  }
  async function signedInProfile() {
    const api = integration();
    if (!api) throw new Error('BATZILO Supabase integration is unavailable. Reload the page and try again.');
    const session = await api.getSession();
    if (!session || !session.user) {
      api.openAuth('Sign in before starting or viewing human support.');
      return null;
    }
    const loaded = await api.loadCricketProfile();
    if (!loaded || !loaded.user) return null;
    state.userId = loaded.user.id;
    $('wg-human-name').value = loaded.profile.display_name || loaded.user.email || '';
    return loaded;
  }
  function openOverlay() {
    const overlay = $('wg-human-support-overlay');
    if (!overlay) return;
    overlay.classList.remove('hidden');
    overlay.setAttribute('aria-hidden', 'false');
    document.body.classList.add('wg-human-support-open');
    $('wg-human-choice-human')?.classList.add('is-selected');
    $('wg-human-choice-human')?.setAttribute('aria-pressed', 'true');
    $('wg-human-choice-ai')?.classList.remove('is-selected');
    $('wg-human-choice-ai')?.setAttribute('aria-pressed', 'false');
    signedInProfile().then((profile) => {
      if (!profile) return;
      return startSupportUpdates().then(() => refreshRequests());
    }).catch((error) => message($('wg-human-form-message'), error.message || 'Could not load your account.', 'error'));
    $('wg-human-topic')?.focus({ preventScroll: true });
  }
  function closeOverlay() {
    const overlay = $('wg-human-support-overlay');
    if (overlay) {
      overlay.classList.add('hidden');
      overlay.setAttribute('aria-hidden', 'true');
    }
    document.body.classList.remove('wg-human-support-open');
    cleanupRealtime();
  }
  function renderRequests() {
    const host = $('wg-human-requests');
    if (!host) return;
    if (!state.requests.length) {
      host.innerHTML = '<p class="wg-human-muted">No support requests yet. Choose a topic above and send a request to join the human support queue.</p>';
      return;
    }
    host.innerHTML = state.requests.map((req) => {
      const status = String(req.status || 'waiting').toLowerCase();
      const priority = String(req.priority || 'normal').toLowerCase();
      const unread = Number(req.unread_count) || 0;
      const agent = req.assigned_agent_name ? ` · Agent ${escapeHtml(req.assigned_agent_name)}` : '';
      return `<article class="wg-human-request${req.id === state.selectedId ? ' is-active' : ''}">
        <div class="wg-human-request-top"><b>${escapeHtml(req.reference_code || 'Support request')}</b><span class="wg-human-badge ${escapeHtml(status)}">${escapeHtml(statusText(status))}</span><span class="wg-human-badge ${escapeHtml(priority)}">${escapeHtml(priority)}</span>${unread ? `<span class="wg-human-badge">${unread} new</span>` : ''}</div>
        <p class="wg-human-request-detail"><b>${escapeHtml(req.subject || req.category || 'Human support')}</b>${agent}<br>${escapeHtml(req.description || '')}</p>
        <div class="wg-human-section-head"><span class="wg-human-muted">Created ${escapeHtml(displayDate(req.requested_at || req.created_at))}</span><button type="button" class="wg-human-secondary" data-support-open-request="${escapeHtml(req.id)}">Open chat →</button></div>
      </article>`;
    }).join('');
  }
  async function refreshRequests() {
    if (state.loading) return;
    const api = integration();
    if (!api || !state.userId) return;
    state.loading = true;
    try {
      state.requests = await api.getMySupportRequests();
      if (state.selectedId && !state.requests.some((r) => r.id === state.selectedId)) state.selectedId = null;
      renderRequests();
      if (state.selectedId) await refreshConversation(false);
    } catch (error) {
      message($('wg-human-form-message'), error.message || 'Could not load your support requests. Retry in a moment.', 'error');
    } finally { state.loading = false; }
  }
  function renderConversation() {
    const panel = $('wg-human-chat-card');
    const req = selectedRequest();
    if (!panel || !req) { panel?.classList.add('hidden'); return; }
    panel.classList.remove('hidden');
    const topic = req.subject || req.category || 'Support request';
    $('wg-human-chat-title').textContent = `${req.reference_code || 'Support request'} · ${topic}`;
    const agent = req.assigned_agent_name ? ` Agent: ${req.assigned_agent_name}.` : '';
    $('wg-human-chat-status').textContent = statusText(req.status) + '.' + agent + (String(req.status).toLowerCase() === 'waiting' || String(req.status).toLowerCase() === 'submitted' ? ' Your request is in the queue; an agent has not accepted it yet.' : '');
    const canReply = canSend(req);
    $('wg-human-chat-input').disabled = !canReply;
    $('wg-human-chat-send').disabled = !canReply || state.sending;
    $('wg-human-close-request').disabled = !canReply;
    const closeBtn = $('wg-human-close-request');
    closeBtn.classList.toggle('hidden', !canReply);

    const host = $('wg-human-chat-messages');
    const raw = state.conversation && Array.isArray(state.conversation.messages) ? state.conversation.messages : [];
    const messages = raw.length ? raw : [{ sender_role: 'system', message: req.description || 'Your request was submitted. Waiting for a human agent.', created_at: req.requested_at || req.created_at }];
    host.innerHTML = messages.map((m) => {
      const role = String(m.sender_role || 'system');
      const cls = role === 'user' ? 'user' : (role === 'system' ? 'system' : 'agent');
      const who = role === 'user' ? 'You' : (role === 'system' ? 'BATZILO Support' : (m.sender_name || req.assigned_agent_name || 'Support agent'));
      return `<div class="wg-human-chat-msg ${cls}"><b>${escapeHtml(who)}</b><br>${escapeHtml(m.message || '')}<small>${escapeHtml(displayDate(m.created_at))}</small></div>`;
    }).join('');
    host.scrollTop = host.scrollHeight;

    const rating = $('wg-human-rating');
    const showRating = String(req.status).toLowerCase() === 'resolved' && !req.rating;
    rating.classList.toggle('hidden', !showRating);
  }
  async function refreshConversation(markRead) {
    const api = integration();
    const req = selectedRequest();
    if (!api || !req || !state.selectedId) return;
    try {
      state.conversation = await api.getSupportConversation(state.selectedId);
      renderConversation();
      if (markRead !== false) await api.markSupportMessagesRead(state.selectedId);
    } catch (error) {
      message($('wg-human-chat-message'), error.message || 'Could not refresh this conversation. Your messages remain saved.', 'error');
    }
  }
  async function selectRequest(id) {
    state.selectedId = id;
    state.conversation = null;
    state.pendingClientMessageId = null;
    renderRequests();
    const api = integration();
    if (state.removeMessagesChannel) { try { state.removeMessagesChannel(); } catch (_) {} }
    if (api && api.subscribeSupportConversation) {
      state.removeMessagesChannel = api.subscribeSupportConversation(id, () => refreshConversation());
    }
    await refreshConversation();
    $('wg-human-chat-card')?.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  }
  async function startSupportUpdates() {
    cleanupRealtime();
    const api = integration();
    if (!api || !state.userId) return;
    if (api.subscribeMySupportRequests) state.removeRequestsChannel = api.subscribeMySupportRequests(state.userId, () => refreshRequests());
    if (state.selectedId && api.subscribeSupportConversation) state.removeMessagesChannel = api.subscribeSupportConversation(state.selectedId, () => refreshConversation());
    // Realtime is primary; this modest poll reconciles missed events after network reconnects.
    state.poll = setInterval(() => {
      if (!document.hidden && !$('wg-human-support-overlay').classList.contains('hidden')) refreshRequests();
    }, 12000);
  }
  async function submitRequest(event) {
    event.preventDefault();
    const form = $('wg-human-support-form');
    const desc = $('wg-human-description').value.trim();
    if (desc.length < 10 || desc.length > 4000) {
      message($('wg-human-form-message'), 'Describe the issue in 10–4000 characters.', 'error');
      $('wg-human-description').focus();
      return;
    }
    const api = integration();
    const btn = $('wg-human-submit');
    btn.disabled = true;
    message($('wg-human-form-message'), 'Sending your request…', 'info');
    try {
      const topic = $('wg-human-topic').value;
      const priority = $('wg-human-priority').value;
      const response = await api.createSupportRequest({
        topic, priority, description: desc,
        aiContext: { source: 'lux_ai_assistant', language: document.getElementById('wg-language-select')?.value || 'en' }
      });
      const req = response && response.request;
      if (!req || !req.id) throw new Error('Support request was not confirmed by the server. Please retry.');
      form.reset();
      $('wg-human-name').value = (await api.loadCricketProfile())?.profile?.display_name || '';
      message($('wg-human-form-message'), `Request ${req.reference_code || ''} created. Waiting for a human agent.`, 'success');
      await refreshRequests();
      await selectRequest(req.id);
    } catch (error) {
      message($('wg-human-form-message'), error.message || 'Could not send your request. Your description is still here; please retry.', 'error');
    } finally { btn.disabled = false; }
  }
  async function sendMessage(event) {
    event.preventDefault();
    const req = selectedRequest();
    const input = $('wg-human-chat-input');
    const text = input.value.trim();
    if (!req) { message($('wg-human-chat-message'), 'Open one of your support requests first.', 'error'); return; }
    if (!canSend(req)) { message($('wg-human-chat-message'), 'This support request is closed for replies.', 'error'); return; }
    if (!text || state.sending) return;
    const api = integration();
    state.sending = true;
    $('wg-human-chat-send').disabled = true;
    if (!state.pendingClientMessageId) state.pendingClientMessageId = window.crypto?.randomUUID ? window.crypto.randomUUID() : null;
    message($('wg-human-chat-message'), 'Sending…', 'info');
    try {
      await api.postSupportMessage(req.id, text, state.pendingClientMessageId);
      state.pendingClientMessageId = null;
      input.value = '';
      message($('wg-human-chat-message'), '', '');
      await refreshConversation();
      await refreshRequests();
    } catch (error) {
      message($('wg-human-chat-message'), error.message || 'Message was not confirmed. Your draft is kept; retry when connected.', 'error');
    } finally { state.sending = false; $('wg-human-chat-send').disabled = !canSend(req); }
  }
  async function closeRequest() {
    const req = selectedRequest();
    if (!req || !canSend(req)) return;
    if (!window.confirm('Close this support request? You can still read its conversation history.')) return;
    const api = integration();
    $('wg-human-close-request').disabled = true;
    try {
      await api.closeMySupportRequest(req.id);
      message($('wg-human-chat-message'), 'Support request closed.', 'success');
      await refreshRequests();
      await refreshConversation();
    } catch (error) { message($('wg-human-chat-message'), error.message || 'Could not close the request.', 'error'); }
    finally { $('wg-human-close-request').disabled = false; }
  }
  function drawStars() {
    const host = $('wg-human-stars');
    host.innerHTML = [1,2,3,4,5].map((n) => `<button type="button" class="${n <= state.rating ? 'is-on' : ''}" data-human-rating="${n}" aria-label="${n} stars" aria-pressed="${n === state.rating}">★</button>`).join('');
  }
  async function submitRating() {
    const req = selectedRequest();
    if (!req || !state.rating) { message($('wg-human-chat-message'), 'Choose a star rating before submitting.', 'error'); return; }
    const btn = $('wg-human-rating-submit');
    btn.disabled = true;
    try {
      await integration().submitSupportRating(req.id, state.rating, $('wg-human-feedback').value.trim());
      $('wg-human-rating').classList.add('hidden');
      message($('wg-human-chat-message'), 'Thanks — your rating was saved.', 'success');
      await refreshRequests();
    } catch (error) { message($('wg-human-chat-message'), error.message || 'Could not save your rating. Please retry.', 'error'); }
    finally { btn.disabled = false; }
  }
  function init() {
    if (!$('wg-human-support-overlay') || !integration()) return;
    $('wg-human-support-open')?.addEventListener('click', openOverlay);
    $('wg-human-choice-human')?.addEventListener('click', openOverlay);
    $('wg-human-support-close')?.addEventListener('click', closeOverlay);
    $('wg-human-choice-ai')?.addEventListener('click', () => { closeOverlay(); $('wg-input')?.focus(); });
    $('wg-human-support-overlay').addEventListener('click', (event) => { if (event.target === $('wg-human-support-overlay')) closeOverlay(); });
    document.addEventListener('keydown', (event) => { if (event.key === 'Escape' && !$('wg-human-support-overlay').classList.contains('hidden')) closeOverlay(); });
    $('wg-human-support-form')?.addEventListener('submit', submitRequest);
    $('wg-human-refresh')?.addEventListener('click', refreshRequests);
    $('wg-human-requests')?.addEventListener('click', (event) => {
      const button = event.target.closest('[data-support-open-request]');
      if (button) selectRequest(button.dataset.supportOpenRequest);
    });
    $('wg-human-chat-form')?.addEventListener('submit', sendMessage);
    $('wg-human-close-request')?.addEventListener('click', closeRequest);
    $('wg-human-stars')?.addEventListener('click', (event) => {
      const button = event.target.closest('[data-human-rating]');
      if (!button) return;
      state.rating = Number(button.dataset.humanRating) || 0;
      drawStars();
    });
    $('wg-human-rating-submit')?.addEventListener('click', submitRating);
    drawStars();
    if (new URLSearchParams(location.search).get('support') === 'human') openOverlay();
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init, { once: true });
  else init();
})();
