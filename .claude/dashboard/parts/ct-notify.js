// SPDX-License-Identifier: Apache-2.0
// Board-wide opt-in browser notification driver, optional Web Audio chime, and Preferences controls (window.CT_NOTIFY).
// Loaded before parts/ct-shell.js, which calls CT_NOTIFY.start({ app, go, openNeeds, showTermAlerts }).
// Evaluates snapshot changes across all tabs and while document.hidden is true (app-feed.js calls onSnapshot).
(() => {
  'use strict';

  const PARTS = ['needs', 'belt', 'release', 'landed', 'board', 'belt3d'];
  const TOAST_MS = 8000;
  const CATEGORIES = [
    ['needs', 'Needs you'],
    ['suite', 'Suite finished'],
    ['idle', 'Belt idle'],
    ['terminal', 'Agent waiting or finished'],
  ];

  let env = null;
  let prevPanels = null;
  let previousSessions = null;
  let audioCtx = null;
  let pushSub = null;
  let pushStatus = '';
  let remoteEnabled = false;
  let remoteSeq = 0;
  const seen = new Set();

  const rules = () => window.CT_NOTIFY_RULES;
  const push = () => window.CT_PUSH;
  const fbApi = () => (typeof window !== 'undefined' ? window.ACT_FEEDBACK : null);
  const fbKeys = new Set();

  function fbStart(key, anchor, { running = 'Saving', done = 'Saved', inline = true, onRetry = null } = {}) {
    const af = fbApi();
    if (!af || !key) return null;
    const prev = af.stateOf?.(key);
    if (af.isRunning?.(key)) af.clear(key);
    const el = (anchor && anchor.isConnected ? anchor : null) || document.querySelector(`[data-focus="${key}"]`);
    const origLabel = (prev && prev.focus === key && prev.origLabel) || (el ? el.textContent : '');
    if (el) el.dataset.focus = key;
    const onShow = () => {
      const sheet = document.getElementById('customize'), open = document.getElementById('customize-open');
      if (sheet?.hidden && open) open.click();
    };
    const ctrl = af.start({
      key, focus: key, btn: el, inline, repo: '', page: 'Preferences', dest: '', sub: '',
      running, done, onRetry, onShow,
      onDraw: () => {
        const cur = document.querySelector(`[data-focus="${key}"]`);
        if (cur && !af.apply(cur, key) && !inline) { cur.textContent = origLabel; cur.disabled = false; }
        updateHint();
      },
    });
    if (ctrl) fbKeys.add(key);
    return ctrl;
  }

  function fbShows(msg) {
    const af = fbApi();
    if (!af || !msg) return false;
    for (const k of fbKeys) {
      const s = af.stateOf?.(k);
      if (!s) { fbKeys.delete(k); continue; }
      if (s.phase === 'bad' && s.reason === msg) return true;
      if (s.phase === 'ok' && s.okMsg === msg) return true;
    }
    return false;
  }

  function setPushStatus(msg) {
    pushStatus = msg || '';
    updateHint();
  }

  async function hydratePushSub() {
    if (!push().hasPushManager()) return null;
    try {
      pushSub = await window.pushManager.getSubscription();
    } catch {
      pushSub = null;
    }
    return pushSub;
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

  async function subscribePush(prefs, permPromise, commit, fb) {
    const finish = (msg, ok = !msg) => {
      pushStatus = msg || '';
      if (fb) {
        if (ok) fb.ok(msg ? { note: msg } : undefined);
        else fb.fail({ reason: msg });
      }
      commit?.();
      updateHint();
    };
    if (!push().hasPushManager()) { commit?.(); fb?.ok(); return; }
    try {
      const perm = permPromise ? await permPromise : permissionState();
      if (perm !== 'granted') {
        finish(perm === 'denied'
          ? 'Notification permission failed: notifications are blocked by your browser. In-Board alerts still show.'
          : 'Notification permission was not granted. In-Board alerts still show.', false);
        return;
      }
    } catch (err) {
      finish(`Notification permission failed: ${err?.message || 'request failed'}`, false);
      return;
    }
    const key = push().keyBytes() || await push().loadPushKey();
    if (!key) {
      finish(`Could not read push key from the Board: ${push().keyError() || 'unavailable'}`, false);
      return;
    }
    let sub;
    try {
      sub = await window.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key });
    } catch (err) {
      finish(`Could not subscribe to push notifications: ${err?.message || 'subscribe failed'}`, false);
      return;
    }
    const json = typeof sub?.toJSON === 'function' ? sub.toJSON() : null;
    if (!json?.endpoint || !json?.keys) {
      finish('Could not subscribe to push notifications: browser returned an invalid subscription.', false);
      return;
    }
    try {
      const reply = await push().post('/api/push/subscribe', { endpoint: json.endpoint, keys: json.keys, prefs });
      if (!reply.ok) {
        finish(`Could not save push subscription on the Board: ${push().replyReason(reply)}`, false);
        return;
      }
    } catch (err) {
      finish(`Could not save push subscription on the Board: ${err?.message || 'request failed'}`, false);
      return;
    }
    pushSub = sub;
    push().resetViewing();
    finish('', true);
  }

  async function syncPushPrefs(prefs, fb) {
    if (!push().hasPushManager()) { fb?.ok(); return; }
    const sub = pushSub || await hydratePushSub();
    if (!sub?.endpoint) { fb?.ok(); return; }
    try {
      const reply = await push().post('/api/push/prefs', { endpoint: sub.endpoint, prefs });
      if (reply.status === 404) {
        const json = typeof sub.toJSON === 'function' ? sub.toJSON() : null;
        if (json?.keys) {
          const again = await push().post('/api/push/subscribe', { endpoint: json.endpoint, keys: json.keys, prefs });
          if (again.ok) { setPushStatus(''); fb?.ok(); return; }
          const msg = `Could not update push settings: ${push().replyReason(again)}`;
          fb?.fail({ reason: msg });
          setPushStatus(msg);
          return;
        }
      }
      if (!reply.ok) {
        const msg = `Could not update push settings: ${push().replyReason(reply)}`;
        fb?.fail({ reason: msg });
        setPushStatus(msg);
      } else {
        setPushStatus('');
        fb?.ok();
      }
    } catch (err) {
      const msg = `Could not update push settings: ${err?.message || 'request failed'}`;
      fb?.fail({ reason: msg });
      setPushStatus(msg);
    }
  }

  async function unsubscribePush(commit, fb) {
    if (!push().hasPushManager()) { commit?.(); fb?.ok(); return; }
    const sub = pushSub || await hydratePushSub();
    if (!sub) { commit?.(); fb?.ok(); return; }
    const errors = [];
    const browserErr = await unsubscribeBrowser(sub);
    if (browserErr) errors.push(browserErr);
    if (sub.endpoint) {
      try {
        const reply = await push().post('/api/push/unsubscribe', { endpoint: sub.endpoint });
        if (!reply.ok) errors.push(`Could not remove push subscription on the Board: ${push().replyReason(reply)}`);
      } catch (err) {
        errors.push(`Could not remove push subscription on the Board: ${err?.message || 'request failed'}`);
      }
    }
    pushSub = null;
    push().resetViewing();
    pushStatus = errors.join(' ');
    if (fb) {
      if (pushStatus) fb.fail({ reason: pushStatus });
      else fb.ok();
    }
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

  // The project repo names, or null. A Scope on another project, which would hide what is opened, is cleared.
  function showRepo(repo) {
    const knownRepo = typeof repo === 'string' && repo && repo !== 'all' && repo !== 'default' ? repo : null;
    const only = knownRepo ? env.app?.projectOnly?.() : null;
    if (only && only !== knownRepo) env.app?.setProject?.(null);
    return knownRepo;
  }

  function navigate(target, repo) {
    if (!env || !target || typeof target !== 'object') return;
    const isDock = target.kind === 'dock';
    const isView = target.kind === 'view' && typeof target.dest === 'string';
    if (!isDock && !isView) return;
    const knownRepo = showRepo(repo);
    if (isDock) {
      env.openNeeds?.(target.filter);
    } else {
      if (knownRepo) env.app?.steer?.(knownRepo);
      env.go?.(target.dest, target.sub || null, true, false, target.openParams || null);
    }
  }

  // Open on the Terminal tab's alert line: what its one alert is about, or Needs you for several ([{target, repo}]).
  function openAlerts(alerts) {
    if (alerts.length === 1) { navigate(alerts[0]?.target, alerts[0]?.repo); return; }
    for (const a of alerts) showRepo(a?.repo);
    navigate({ kind: 'dock', filter: 'all' });
  }

  const lineAlert = ({ key, kind, tone, target, repo, ref, since, by, line, title, body }) => (
    { key, kind, tone, target, repo, ref, since, by, line: line || rules().alertText({ title, body }) });

  // Shows the alerts of one update. On the Terminal tab they take one line in the page's status line (one message, so a
  // screen reader hears them once); on any other tab, or when the frame holds no Terminal page, each has its toast. The
  // Terminal tab keeps the alerts that come while its page loads, and toasts them itself if no Terminal page comes.
  function deliver(events, prefs) {
    if (!events.length) return;
    const showToasts = () => { for (const ev of events) toast(ev); };
    const inLine = env?.showTermAlerts?.(events.flatMap((ev) => [ev, ...(ev.more || [])]).map(lineAlert), showToasts) === true;
    if (!inLine) showToasts();
    for (const ev of events) notifyBrowser(ev, prefs);
  }

  function toast(ev) {
    if (!window.CT_OVERLAYS || typeof window.CT_OVERLAYS.toast !== 'function' || !env?.app?.h) return;
    const text = rules().alertText(ev), span = env.app.h('span', null, text);
    if (window.DASH_APP?.text?.fill) {
      span.textContent = '';
      window.DASH_APP.text.fill(span, text, '', new Set(), 'title');
    }
    window.CT_OVERLAYS.toast(span, ev.tone, () => navigate(ev.target, ev.repo), TOAST_MS, 'Open');
  }

  // With a push subscription the server sends the alert, but not one for a turn that only this browser knows (onlyHere).
  function notifyBrowser(ev, prefs) {
    if (prefs.enabled && permissionState() === 'granted' && (!pushSub || ev.onlyHere)) {
      try {
        const n = new window.Notification(ev.title, { body: ev.body, tag: ev.key });
        n.onclick = () => {
          DASH_FOCUS.focusWindow();
          navigate(ev.target, ev.repo);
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
      push().reportViewing(pushSub, null);
      return;
    }
    push().reportViewing(pushSub, activeSessionId);
    const prefs = prefsNow();
    rules().rearmTerminalSeen(sessions, seen, prev);
    const rowOf = (event) => sessions.find(s => s.id === event.sessionId);
    const sinceOf = (event) => (event.done ? event.since : rules().waitSince(rowOf(event)));
    // By when each wait began or turn ended. Those of a build host whose clock is not known come first, by their own stamps.
    const began = (event) => `${sinceOf(event) || ''} ${rowOf(event).agentUpdatedAt || ''}`;
    const events = rules().terminalDiff(prev, sessions, prefs, seen, activeSessionId)
      .sort((a, b) => (began(a) < began(b) ? -1 : Number(began(a) > began(b))));
    deliver(events.map((event) => {
      seen.add(event.key);
      const session = event.sessionId;
      const alert = { ...event, ref: event.body, since: sinceOf(event),
        target: { kind: 'view', dest: 'terminal', openParams: { session } } };
      if (event.done) return { ...alert, title: 'Agent finished its turn', tone: 'ok', kind: 'finished' };
      const row = rowOf(event), detail = rules().cleanText(row.agentDetail);
      return { ...alert, title: 'Agent waiting for input', tone: 'warn', kind: 'terminal',
        by: rules().waitBy(row), body: [event.body, detail].filter(Boolean).join(' · ') };
    }), prefs);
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
    for (const ev of events) seen.add(ev.key);
    deliver(events, prefs);
    if (prefs.sound) playChime();
  }

  async function sendTest(btn) {
    if (!env) return;
    const prefs = prefsNow();
    const ctrl = fbStart('prefs:notify-test', btn || document.getElementById('notify-test'), { running: 'Sending', done: 'Sent', inline: false });
    const ev = {
      key: `test:alert:${Date.now()}:info`,
      category: 'needs',
      title: 'Conveyor test alert',
      body: 'Notifications are working.',
      tone: 'info',
      target: { kind: 'dock', filter: 'all' },
    };
    deliver([ev], prefs);
    if (prefs.sound) playChime();
    if (!push().hasPushManager()) { ctrl?.ok({ doneText: 'Sent' }); return; }
    const sub = pushSub || await hydratePushSub();
    if (!sub?.endpoint) { ctrl?.ok({ doneText: 'Sent' }); return; }
    try {
      const reply = await push().post('/api/push/test', { endpoint: sub.endpoint });
      const fromService = reply.data !== null && typeof reply.data?.status === 'number';
      if (!fromService) {
        const msg = `Could not send test push (${reply.status || 'error'}): ${push().replyReason(reply)}`;
        ctrl?.fail({ reason: msg });
        setPushStatus(msg);
        return;
      }
      const status = reply.data.status;
      const msg = reply.data.message || '';
      if (status === 404 || status === 410) {
        const browserErr = await unsubscribeBrowser(sub);
        pushSub = null;
        push().resetViewing();
        const text = `Push service answered ${status}${msg ? `: ${msg}` : ''}. ${browserErr || 'Subscription removed.'}`;
        ctrl?.fail({ reason: text });
        setPushStatus(text);
        return;
      }
      if (reply.ok && reply.data.ok) {
        const text = `Push service answered ${status}${msg ? `: ${msg}` : ''}.`;
        ctrl?.ok({ doneText: 'Sent', note: text });
        setPushStatus(text);
      } else {
        const text = `Push test failed (${status || 'error'})${msg ? `: ${msg}` : ''}.`;
        ctrl?.fail({ reason: text });
        setPushStatus(text);
      }
    } catch (err) {
      const text = `Could not send test push: ${err?.message || 'request failed'}`;
      ctrl?.fail({ reason: text });
      setPushStatus(text);
    }
  }

  function checkRow(h, id, labelText, checked, disabled, onChange) {
    const label = h('label', 'choice-item');
    label.dataset.focus = `prefs:${id}`;
    const input = h('input');
    input.type = 'checkbox';
    input.id = id;
    input.checked = checked;
    input.disabled = disabled;
    input.addEventListener('change', () => onChange(input.checked, label));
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

  function isTailscaleHost() {
    const host = String(window.location?.hostname || '').toLowerCase().replace(/\.$/, '');
    return host.endsWith('.ts.net');
  }

  function tailscaleActive() {
    return isTailscaleHost() || remoteEnabled;
  }

  function fillIphoneSetup(box, h) {
    box.replaceChildren();
    box.append(h('h3', 'notify-iphone-title', 'Set up on iPhone'));
    if (tailscaleActive()) {
      const note = h('p', 'sheet-note notify-iphone-note',
        'Pair your iPhone over Tailscale to open Conveyor as a Home Screen app and receive push alerts without installing a self-signed certificate profile.');
      const acts = h('div', 'notify-actions');
      const btn = h('button', 'btn btn-primary', 'Set up on iPhone');
      btn.type = 'button';
      btn.id = 'iphone-remote-setup';
      btn.addEventListener('click', () => {
        if (window.CT_ACCOUNT && typeof window.CT_ACCOUNT.open === 'function') {
          window.CT_ACCOUNT.open(btn, 'remote');
        }
      });
      acts.append(btn);
      box.append(note, acts);
      return;
    }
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
  }

  function iphoneSetup(h) {
    const box = h('div', 'notify-iphone');
    fillIphoneSetup(box, h);
    return box;
  }

  function probeRemote() {
    if (isTailscaleHost() || typeof window.fetch !== 'function') return;
    const seq = ++remoteSeq;
    Promise.resolve(window.fetch('/api/remote')).then(async (res) => {
      if (seq !== remoteSeq) return;
      let enabled = false;
      if (res && res.ok) {
        try {
          const data = await res.json();
          enabled = Boolean(data && data.enabled === true);
        } catch {
          enabled = false;
        }
      }
      if (seq !== remoteSeq || enabled === remoteEnabled) return;
      remoteEnabled = enabled;
      const box = document.querySelector('.notify-iphone');
      if (box && env?.app?.h) fillIphoneSetup(box, env.app.h);
    }, () => {
      if (seq !== remoteSeq || !remoteEnabled) return;
      remoteEnabled = false;
      const box = document.querySelector('.notify-iphone');
      if (box && env?.app?.h) fillIphoneSetup(box, env.app.h);
    });
  }

  function renderPrefs(app) {
    const h = app.h;
    const prefs = rules().normalizePrefs(app.prefs?.notify);
    const set = h('fieldset', 'choice notify-prefs');
    set.append(h('legend', null, 'Notifications'));
    set.append(checkRow(h, 'notify-enabled', 'Browser notifications', prefs.enabled, false, (on, row) => {
      const patch = { enabled: on };
      const next = mergeNotify(patch);
      if (on) {
        const permPromise = requestPermission();
        if (push().hasPushManager()) {
          const fb = fbStart('prefs:notify-enabled', row, { running: 'Turning on', done: 'On' });
          subscribePush(next, permPromise, () => setNotify(patch), fb);
          return;
        }
        setNotify(patch);
      } else if (push().hasPushManager()) {
        const fb = fbStart('prefs:notify-enabled', row, { running: 'Turning off', done: 'Off' });
        unsubscribePush(() => setNotify(patch), fb);
      } else {
        setNotify(patch);
      }
    }));
    set.append(checkRow(h, 'notify-sound', 'Sound chime', prefs.sound, false, (on) => {
      setNotify({ sound: on });
    }));
    for (const [key, label] of CATEGORIES) {
      set.append(checkRow(h, `notify-${key}`, label, prefs.events[key], !prefs.enabled, (on, row) => {
        const patch = { events: { [key]: on } };
        const next = mergeNotify(patch);
        if (key === 'terminal' && on) {
          const permPromise = requestPermission();
          if (push().hasPushManager() && !pushSub) {
            const fb = fbStart(`prefs:notify-${key}`, row, { running: 'Turning on', done: 'On' });
            subscribePush(next, permPromise, () => setNotify(patch), fb);
            return;
          }
        }
        setNotify(patch);
        if (push().hasPushManager()) {
          const fb = fbStart(`prefs:notify-${key}`, row, { running: 'Saving', done: 'Saved' });
          syncPushPrefs(next, fb);
        }
      }));
    }
    const acts = h('div', 'notify-actions');
    const testBtn = h('button', 'btn btn-quiet', 'Test alert');
    testBtn.type = 'button';
    testBtn.id = 'notify-test';
    testBtn.dataset.focus = 'prefs:notify-test';
    testBtn.addEventListener('click', () => sendTest(testBtn));
    acts.append(testBtn);
    set.append(acts);
    const hint = hintText(prefs);
    if (hint && !fbShows(hint)) {
      const p = h('p', 'sheet-note notify-hint', hint);
      p.id = 'notify-hint';
      p.setAttribute('role', 'status');
      set.append(p);
    }
    set.append(iphoneSetup(h));
    fbApi()?.sync?.(set);
    return set;
  }

  function updateHint() {
    const el = document.getElementById('notify-hint');
    const set = document.querySelector('.notify-prefs');
    if (!env || !set) return;
    const raw = hintText(prefsNow());
    const text = raw && !fbShows(raw) ? raw : '';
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
    push().resetViewing();
    seen.clear();
    if (push().hasPushManager()) {
      push().loadPushKey();
      hydratePushSub();
      window.addEventListener('storage', () => {
        hydratePushSub();
      });
      document.addEventListener('visibilitychange', () => {
        if (document.hidden && push().hasViewing()) push().reportViewing(pushSub, null, true);
      });
      window.addEventListener('pagehide', () => {
        if (push().hasViewing()) push().reportViewing(pushSub, null, true);
      });
    }
    const open = document.getElementById('customize-open');
    if (open) open.addEventListener('click', () => {
      if (push().hasPushManager()) {
        push().loadPushKey();
        hydratePushSub();
      }
      probeRemote();
      updateHint();
    });
  }

  window.CT_NOTIFY = {
    start,
    onSnapshot,
    onTerminalSessions,
    openAlerts,
    permissionState,
    requestPermission,
    playChime,
    sendTest,
    renderPrefs,
  };
})();
