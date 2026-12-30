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
  const seen = new Set();

  const rules = () => window.CT_NOTIFY_RULES;

  function permissionState() {
    if (typeof window.Notification !== 'function') return 'unavailable';
    const p = window.Notification.permission;
    return p === 'granted' || p === 'denied' || p === 'default' ? p : 'unavailable';
  }

  function hintText(prefs) {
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

  function setNotify(patch) {
    const app = env?.app;
    if (!app) return;
    const cur = prefsNow();
    const next = rules().normalizePrefs({
      ...cur,
      ...patch,
      events: { ...cur.events, ...(patch && patch.events ? patch.events : {}) },
    });
    app.change(() => { app.prefs.notify = next; });
  }

  function requestPermission() {
    if (permissionState() !== 'default' || typeof window.Notification.requestPermission !== 'function') return;
    try {
      Promise.resolve(window.Notification.requestPermission())
        .then(() => { env?.app?.drawCustomize?.(); })
        .catch(() => { env?.app?.drawCustomize?.(); });
    } catch {
      /* silent fallback to in-Board toasts */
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
    if (prefs.enabled && permissionState() === 'granted') {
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
    if (!sessions) return;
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

  function sendTest() {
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
      setNotify({ enabled: on });
      if (on) requestPermission();
    }));
    set.append(checkRow(h, 'notify-sound', 'Sound chime', prefs.sound, false, (on) => {
      setNotify({ sound: on });
    }));
    for (const [key, label] of CATEGORIES) {
      set.append(checkRow(h, `notify-${key}`, label, prefs.events[key], !prefs.enabled, (on) => {
        setNotify({ events: { [key]: on } });
        if (key === 'terminal' && on) requestPermission();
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
    seen.clear();
    const open = document.getElementById('customize-open');
    if (open) open.addEventListener('click', updateHint);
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
