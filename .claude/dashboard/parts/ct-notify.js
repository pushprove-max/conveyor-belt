// SPDX-License-Identifier: Apache-2.0
// Board-wide opt-in browser notification driver, optional Web Audio chime, and Preferences controls (window.CT_NOTIFY).
// Loaded before parts/ct-shell.js, which calls CT_NOTIFY.start({ app, go, openNeeds }).
// Evaluates snapshot changes across all tabs and while document.hidden is true (app-feed.js calls onSnapshot).
(() => {
  'use strict';

  const PARTS = ['needs', 'belt', 'release', 'landed', 'board', 'belt3d'];
  const TOAST_MS = 8000;
  const CATEGORIES = [
    ['needs', 'Needs you'],
    ['suite', 'Suite finished'],
    ['idle', 'Belt idle'],
    ['terminal', 'Agent waiting for input'],
  ];

  let env = null;
  let prevPanels = null;
  let previousSessions = null;
  let audioCtx = null;
  let pushKeyBytes = null;
  let pushKeyError = '';
  let pushSub = null;
  let pushStatus = '';
  let lastViewing = { endpoint: '', sessionId: null, at: 0 };
  const seen = new Set();

  const rules = () => window.CT_NOTIFY_RULES;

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

  async function pushPost(path, body, opts) {
    const res = await window.fetch(path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
      ...(opts || {}),
    });
    return readReply(res);
  }

  function setPushStatus(msg) {
    pushStatus = msg || '';
    updateHint();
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

  async function hydratePushSub() {
    if (!hasPushManager()) return null;
    try {
      pushSub = await window.pushManager.getSubscription();
    } catch {
      pushSub = null;
    }
    return pushSub;
  }

  function replyReason(reply) {
    return reply?.data?.message || reply?.text || `HTTP ${reply?.status || 0}`;
  }

  function reportViewing(sessionId, keepalive = false) {
    if (!pushSub || !pushSub.endpoint || typeof window.fetch !== 'function') return;
    const sid = sessionId || null;
    const now = Date.now();
    if (!keepalive && sid === lastViewing.sessionId && pushSub.endpoint === lastViewing.endpoint
        && (!sid || now - lastViewing.at < 5000)) return;
    lastViewing = { endpoint: pushSub.endpoint, sessionId: sid, at: now };
    Promise.resolve(pushPost('/api/push/viewing', { endpoint: pushSub.endpoint, sessionId: sid },
      keepalive ? { keepalive: true } : undefined)).catch(() => {});
  }

  async function unsubscribeBrowser(sub) {
    if (typeof sub?.unsubscribe !== 'function') return '';
    try {
      const ok = await sub.unsubscribe();
      return ok === false ? 'Could not unsubscribe in this browser.' : '';
    } catch (err) {
      return `Could not unsubscribe in this browser: ${err?.message || 'unsubscribe failed'}`;
    }
  }

  async function subscribePush(prefs, permPromise, commit) {
    const finish = (msg) => {
      pushStatus = msg || '';
      commit?.();
      updateHint();
    };
    if (!hasPushManager()) { commit?.(); return; }
    try {
      const perm = permPromise ? await permPromise : permissionState();
      if (perm !== 'granted') {
        finish(perm === 'denied'
          ? 'Notification permission failed: notifications are blocked by your browser. In-Board alerts still show.'
          : 'Notification permission was not granted. In-Board alerts still show.');
        return;
      }
    } catch (err) {
      finish(`Notification permission failed: ${err?.message || 'request failed'}`);
      return;
    }
    const key = pushKeyBytes || await loadPushKey();
    if (!key) {
      finish(`Could not read push key from the Board: ${pushKeyError || 'unavailable'}`);
      return;
    }
    let sub;
    try {
      sub = await window.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key });
    } catch (err) {
      finish(`Could not subscribe to push notifications: ${err?.message || 'subscribe failed'}`);
      return;
    }
    const json = typeof sub?.toJSON === 'function' ? sub.toJSON() : null;
    if (!json?.endpoint || !json?.keys) {
      finish('Could not subscribe to push notifications: browser returned an invalid subscription.');
      return;
    }
    try {
      const reply = await pushPost('/api/push/subscribe', { endpoint: json.endpoint, keys: json.keys, prefs });
      if (!reply.ok) {
        finish(`Could not save push subscription on the Board: ${replyReason(reply)}`);
        return;
      }
    } catch (err) {
      finish(`Could not save push subscription on the Board: ${err?.message || 'request failed'}`);
      return;
    }
    pushSub = sub;
    lastViewing = { endpoint: '', sessionId: null, at: 0 };
    finish('');
  }

  async function syncPushPrefs(prefs) {
    if (!hasPushManager()) return;
    const sub = pushSub || await hydratePushSub();
    if (!sub?.endpoint) return;
    try {
      const reply = await pushPost('/api/push/prefs', { endpoint: sub.endpoint, prefs });
      if (reply.status === 404) {
        const json = typeof sub.toJSON === 'function' ? sub.toJSON() : null;
        if (json?.keys) {
          const again = await pushPost('/api/push/subscribe', { endpoint: json.endpoint, keys: json.keys, prefs });
          if (again.ok) { setPushStatus(''); return; }
          setPushStatus(`Could not update push settings: ${replyReason(again)}`);
          return;
        }
      }
      if (!reply.ok) setPushStatus(`Could not update push settings: ${replyReason(reply)}`);
      else setPushStatus('');
    } catch (err) {
      setPushStatus(`Could not update push settings: ${err?.message || 'request failed'}`);
    }
  }

  async function unsubscribePush(commit) {
    if (!hasPushManager()) { commit?.(); return; }
    const sub = pushSub || await hydratePushSub();
    if (!sub) { commit?.(); return; }
    const errors = [];
    const browserErr = await unsubscribeBrowser(sub);
    if (browserErr) errors.push(browserErr);
    if (sub.endpoint) {
      try {
        const reply = await pushPost('/api/push/unsubscribe', { endpoint: sub.endpoint });
        if (!reply.ok) errors.push(`Could not remove push subscription on the Board: ${replyReason(reply)}`);
      } catch (err) {
        errors.push(`Could not remove push subscription on the Board: ${err?.message || 'request failed'}`);
      }
    }
    pushSub = null;
    lastViewing = { endpoint: '', sessionId: null, at: 0 };
    pushStatus = errors.join(' ');
    commit?.();
    updateHint();
  }

  function permissionState() {
    if (typeof window.Notification !== 'function') return 'unavailable';
    const p = window.Notification.permission;
    return p === 'granted' || p === 'denied' || p === 'default' ? p : 'unavailable';
  }

  function hintText(prefs) {
    if (pushStatus) return pushStatus;
    if (!prefs.enabled) return '';
    const perm = permissionState();
    if (perm === 'unavailable') return 'Browser notifications are not available here. In-Board alerts still show.';
    if (perm === 'denied') return 'Browser notifications are blocked by your browser. In-Board alerts still show.';
    if (perm === 'default') return 'Allow notifications in your browser prompt. In-Board alerts still show.';
    return '';
  }

  function extractPanels(panels) {
    if (!panels || typeof panels !== 'object') return null;
    const snap = {};
    for (const key of PARTS) {
      if (Object.prototype.hasOwnProperty.call(panels, key)) snap[key] = panels[key];
    }
    return snap;
  }

  function prefsNow() {
    const app = env?.app;
    return rules().normalizePrefs(app?.prefs?.notify);
  }

  function mergeNotify(patch) {
    const cur = prefsNow();
    return rules().normalizePrefs({
      ...cur,
      ...patch,
      events: { ...cur.events, ...(patch && patch.events ? patch.events : {}) },
    });
  }

  function setNotify(patch) {
    const app = env?.app;
    if (!app) return;
    const next = mergeNotify(patch);
    app.change(() => { app.prefs.notify = next; });
  }

  function requestPermission() {
    if (permissionState() !== 'default' || typeof window.Notification.requestPermission !== 'function') return null;
    try {
      const p = Promise.resolve(window.Notification.requestPermission());
      p.then(() => { env?.app?.drawCustomize?.(); })
        .catch(() => { env?.app?.drawCustomize?.(); });
      return p;
    } catch {
      return null;
    }
  }

  function playChime() {
    const Ctx = window.AudioContext || window.webkitAudioContext;
    if (typeof Ctx !== 'function') return;
    try {
      if (!audioCtx) audioCtx = new Ctx();
      if (audioCtx.state === 'suspended' && typeof audioCtx.resume === 'function') {
        Promise.resolve(audioCtx.resume()).catch(() => {});
      }
      const t0 = typeof audioCtx.currentTime === 'number' ? audioCtx.currentTime : 0;
      const osc = audioCtx.createOscillator();
      const gain = audioCtx.createGain();
      osc.type = 'sine';
      osc.frequency.setValueAtTime(660, t0);
      osc.frequency.exponentialRampToValueAtTime?.(880, t0 + 0.09);
      gain.gain.setValueAtTime(0.001, t0);
      gain.gain.linearRampToValueAtTime?.(0.06, t0 + 0.015);
      gain.gain.exponentialRampToValueAtTime?.(0.001, t0 + 0.18);
      osc.connect(gain);
      gain.connect(audioCtx.destination);
      osc.start(t0);
      osc.stop(t0 + 0.2);
    } catch {
      /* autoplay policy or missing audio hardware: fail silently */
    }
  }

  function navigate(target) {
    if (!env || !target || typeof target !== 'object') return;
    if (target.kind === 'dock') env.openNeeds?.(target.filter);
    else if (target.kind === 'view' && typeof target.dest === 'string') env.go?.(target.dest, target.sub || null, true, false, target.openParams || null);
  }

  function deliver(ev, prefs) {
    const text = ev.body ? `${ev.title} · ${ev.body}` : ev.title;
    if (window.CT_OVERLAYS && typeof window.CT_OVERLAYS.toast === 'function' && env?.app?.h) {
      const span = env.app.h('span', null, text);
      if (window.DASH_APP?.text?.fill) {
        span.textContent = '';
        window.DASH_APP.text.fill(span, text, '', new Set(), 'title');
      }
      window.CT_OVERLAYS.toast(span, ev.tone, () => navigate(ev.target), TOAST_MS, 'Open');
    }
    if (prefs.enabled && permissionState() === 'granted' && !pushSub) {
      try {
        const n = new window.Notification(ev.title, { body: ev.body, tag: ev.key });
        n.onclick = () => {
          DASH_FOCUS.focusWindow();
          navigate(ev.target);
          n.close?.();
        };
      } catch {
        /* fall back silently to the in-Board toast */
      }
    }
  }

  function onTerminalSessions(sessions, activeSessionId) {
    const prev = previousSessions;
    previousSessions = sessions;
    if (!sessions) {
      reportViewing(null);
      return;
    }
    reportViewing(activeSessionId);
    const prefs = prefsNow();
    rules().rearmTerminalSeen(sessions, seen);
    const events = rules().terminalDiff(prev, sessions, prefs, seen, activeSessionId);
    for (const event of events) {
      seen.add(event.key);
      const session = event.sessionId;
      const detail = rules().cleanText(sessions.find(s => s.id === session)?.agentDetail);
      deliver({ ...event, title: 'Agent waiting for input', tone: 'warn',
        body: [event.body, detail].filter(Boolean).join(' · '),
        target: { kind: 'view', dest: 'terminal', openParams: { session } } }, prefs);
    }
    if (events.length && prefs.sound) playChime();
  }

  function onSnapshot(panels) {
    if (!env || !rules()) return;
    const next = extractPanels(panels);
    if (!next) return;
    const prev = prevPanels;
    next.needs = rules().needsBaseline(prev?.needs, next.needs);
    prevPanels = next;
    rules().rearmSeen(next, seen, prev);
    if (!prev) return;
    const prefs = prefsNow();
    if (!prefs.enabled) return;
    const events = rules().diff(prev, next, prefs, seen);
    if (!events.length) return;
    for (const ev of events) {
      seen.add(ev.key);
      deliver(ev, prefs);
    }
    if (prefs.sound) playChime();
  }

  async function sendTest() {
    if (!env) return;
    const prefs = prefsNow();
    const ev = {
      key: `test:alert:${Date.now()}:info`,
      category: 'needs',
      title: 'Conveyor test alert',
      body: 'Notifications are working.',
      tone: 'info',
      target: { kind: 'dock', filter: 'all' },
    };
    deliver(ev, prefs);
    if (prefs.sound) playChime();
    if (!hasPushManager()) return;
    const sub = pushSub || await hydratePushSub();
    if (!sub?.endpoint) return;
    try {
      const reply = await pushPost('/api/push/test', { endpoint: sub.endpoint });
      const fromService = reply.data !== null && typeof reply.data?.status === 'number';
      if (!fromService) {
        setPushStatus(`Could not send test push (${reply.status || 'error'}): ${replyReason(reply)}`);
        return;
      }
      const status = reply.data.status;
      const msg = reply.data.message || '';
      if (status === 404 || status === 410) {
        const browserErr = await unsubscribeBrowser(sub);
        pushSub = null;
        lastViewing = { endpoint: '', sessionId: null, at: 0 };
        setPushStatus(`Push service answered ${status}${msg ? `: ${msg}` : ''}. ${browserErr || 'Subscription removed.'}`);
        return;
      }
      if (reply.ok && reply.data.ok) {
        setPushStatus(`Push service answered ${status}${msg ? `: ${msg}` : ''}.`);
      } else {
        setPushStatus(`Push test failed (${status || 'error'})${msg ? `: ${msg}` : ''}.`);
      }
    } catch (err) {
      setPushStatus(`Could not send test push: ${err?.message || 'request failed'}`);
    }
  }

  function checkRow(h, id, labelText, checked, disabled, onChange) {
    const label = h('label', 'choice-item');
    const input = h('input');
    input.type = 'checkbox';
    input.id = id;
    input.checked = checked;
    input.disabled = disabled;
    input.addEventListener('change', () => onChange(input.checked));
    label.append(input, h('span', null, labelText));
    return label;
  }

  const IPHONE_STEPS = [
    'Open the Board by its `.local` name.',
    'Select Get certificate below.',
    'Install the downloaded profile in Settings.',
    'Turn on full trust in Settings > General > About > Certificate Trust Settings.',
    'Add the Board to your home screen.',
    'Open Conveyor from the home screen.',
  ];

  function iphoneSetup(h) {
    const box = h('div', 'notify-iphone');
    box.append(h('h3', 'notify-iphone-title', 'Set up on iPhone'));
    const list = h('ol', 'notify-iphone-steps');
    for (const step of IPHONE_STEPS) {
      const li = h('li', null, step);
      if (window.DASH_APP?.text?.fill) {
        li.textContent = '';
        window.DASH_APP.text.fill(li, step, '', new Set(), 'title');
      }
      list.append(li);
    }
    const acts = h('div', 'notify-actions');
    const certLink = h('a', 'btn btn-quiet', 'Get certificate');
    certLink.id = 'iphone-cert';
    certLink.href = '/conveyor.cer';
    acts.append(certLink);
    const note = h('p', 'sheet-note notify-iphone-note', "Trust covers this Mac's key. You can remove the profile in Settings at any time.");
    box.append(list, acts, note);
    return box;
  }

  function renderPrefs(app) {
    const h = app.h;
    const prefs = rules().normalizePrefs(app.prefs?.notify);
    const set = h('fieldset', 'choice notify-prefs');
    set.append(h('legend', null, 'Notifications'));
    set.append(checkRow(h, 'notify-enabled', 'Browser notifications', prefs.enabled, false, (on) => {
      const patch = { enabled: on };
      const next = mergeNotify(patch);
      if (on) {
        const permPromise = requestPermission();
        if (hasPushManager()) {
          subscribePush(next, permPromise, () => setNotify(patch));
          return;
        }
        setNotify(patch);
      } else if (hasPushManager()) {
        unsubscribePush(() => setNotify(patch));
      } else {
        setNotify(patch);
      }
    }));
    set.append(checkRow(h, 'notify-sound', 'Sound chime', prefs.sound, false, (on) => {
      setNotify({ sound: on });
    }));
    for (const [key, label] of CATEGORIES) {
      set.append(checkRow(h, `notify-${key}`, label, prefs.events[key], !prefs.enabled, (on) => {
        const patch = { events: { [key]: on } };
        const next = mergeNotify(patch);
        if (key === 'terminal' && on) {
          const permPromise = requestPermission();
          if (hasPushManager() && !pushSub) {
            subscribePush(next, permPromise, () => setNotify(patch));
            return;
          }
        }
        setNotify(patch);
        if (hasPushManager()) syncPushPrefs(next);
      }));
    }
    const acts = h('div', 'notify-actions');
    const testBtn = h('button', 'btn btn-quiet', 'Test alert');
    testBtn.type = 'button';
    testBtn.id = 'notify-test';
    testBtn.addEventListener('click', sendTest);
    acts.append(testBtn);
    set.append(acts);
    const hint = hintText(prefs);
    if (hint) {
      const p = h('p', 'sheet-note notify-hint', hint);
      p.id = 'notify-hint';
      p.setAttribute('role', 'status');
      set.append(p);
    }
    set.append(iphoneSetup(h));
    return set;
  }

  function updateHint() {
    const el = document.getElementById('notify-hint');
    const set = document.querySelector('.notify-prefs');
    if (!env || !set) return;
    const text = hintText(prefsNow());
    if (!text) { if (el) el.remove(); return; }
    if (el) { el.textContent = text; return; }
    const p = env.app.h('p', 'sheet-note notify-hint', text);
    p.id = 'notify-hint';
    p.setAttribute('role', 'status');
    set.insertBefore(p, set.querySelector('.notify-iphone'));
  }

  function start(given) {
    env = given;
    prevPanels = null;
    previousSessions = null;
    pushStatus = '';
    lastViewing = { endpoint: '', sessionId: null, at: 0 };
    seen.clear();
    if (hasPushManager()) {
      loadPushKey();
      hydratePushSub();
      window.addEventListener('storage', () => {
        hydratePushSub();
      });
      document.addEventListener('visibilitychange', () => {
        if (document.hidden && lastViewing.sessionId) reportViewing(null, true);
      });
      window.addEventListener('pagehide', () => {
        if (lastViewing.sessionId) reportViewing(null, true);
      });
    }
    const open = document.getElementById('customize-open');
    if (open) open.addEventListener('click', () => {
      if (hasPushManager()) {
        loadPushKey();
        hydratePushSub();
      }
      updateHint();
    });
  }

  window.CT_NOTIFY = {
    start,
    onSnapshot,
    onTerminalSessions,
    permissionState,
    requestPermission,
    playChime,
    sendTest,
    renderPrefs,
  };
})();
