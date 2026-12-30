// SPDX-License-Identifier: Apache-2.0
// Shared Web Push HTTP helpers, VAPID key loader, and throttled viewing reporter (window.CT_PUSH).
// Loaded before parts/ct-notify.js (index.html) and terminal-status.js (terminal.html).
(() => {
  'use strict';

  const VIEWING_REPEAT_MS = 5000;

  let pushKeyBytes = null;
  let pushKeyError = '';
  let lastViewing = { endpoint: '', sessionId: null, at: 0 };

  function hasPushManager() {
    return Boolean(window.pushManager
      && typeof window.pushManager.subscribe === 'function'
      && typeof window.pushManager.getSubscription === 'function');
  }

  function urlBase64ToUint8Array(base64String) {
    const pad = '='.repeat((4 - (base64String.length % 4)) % 4);
    const raw = window.atob((base64String + pad).replace(/-/g, '+').replace(/_/g, '/'));
    const out = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i += 1) out[i] = raw.charCodeAt(i);
    return out;
  }

  async function readReply(res) {
    let text = '';
    let data = null;
    if (typeof res.text === 'function') {
      text = await res.text();
      if (text) {
        try { data = JSON.parse(text); } catch { data = null; }
      }
    } else if (typeof res.json === 'function') {
      try { data = await res.json(); } catch { data = null; }
    }
    return { ok: Boolean(res.ok), status: res.status || 0, data, text };
  }

  function replyReason(reply) {
    return reply?.data?.message || reply?.text || `HTTP ${reply?.status || 0}`;
  }

  async function post(path, body, opts) {
    const res = await window.fetch(path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
      ...(opts || {}),
    });
    return readReply(res);
  }

  async function loadPushKey() {
    if (!hasPushManager() || typeof window.fetch !== 'function') return null;
    if (pushKeyBytes) return pushKeyBytes;
    try {
      const res = await window.fetch('/api/push/key');
      const reply = await readReply(res);
      if (!reply.ok || !reply.data?.publicKey) {
        pushKeyError = reply.text || `HTTP ${reply.status}`;
        return null;
      }
      pushKeyBytes = urlBase64ToUint8Array(reply.data.publicKey);
      pushKeyError = '';
      return pushKeyBytes;
    } catch (err) {
      pushKeyError = err?.message || 'request failed';
      return null;
    }
  }

  function resetViewing() {
    lastViewing = { endpoint: '', sessionId: null, at: 0 };
  }

  function hasViewing() {
    return Boolean(lastViewing.sessionId);
  }

  function reportViewing(sub, sessionId, keepalive = false) {
    if (!sub?.endpoint || typeof window.fetch !== 'function') return;
    const sid = sessionId || null;
    const now = Date.now();
    if (!keepalive && sid === lastViewing.sessionId && sub.endpoint === lastViewing.endpoint
        && (!sid || now - lastViewing.at < VIEWING_REPEAT_MS)) return;
    lastViewing = { endpoint: sub.endpoint, sessionId: sid, at: now };
    Promise.resolve(post('/api/push/viewing', { endpoint: sub.endpoint, sessionId: sid },
      keepalive ? { keepalive: true } : undefined)).catch(() => {});
  }

  window.CT_PUSH = {
    VIEWING_REPEAT_MS,
    hasPushManager,
    urlBase64ToUint8Array,
    readReply,
    replyReason,
    post,
    loadPushKey,
    keyBytes: () => pushKeyBytes,
    keyError: () => pushKeyError,
    reportViewing,
    resetViewing,
    hasViewing,
  };
})();
