// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Board-wide opt-in notifications, Preferences UI, Web Audio chime, background evaluation, and click navigation.
import assert from 'node:assert/strict';
import { cases, full, clone, deliver, installNotifyStub, settle, tick, advance } from './dashboard-view.helpers.mjs';
import { v2, live, snap, $ } from './dashboard-view.ct2-helpers.mjs';
import { bootTerminalPage, jsonResp } from './dashboard-view.terminal-helpers.mjs';

const test = cases(import.meta.url);

const layoutKey = 'conveyor-board-layout-2';

async function terminalBoard(agentState, terminal, permission = 'granted') {
  const notify = { enabled: true, events: { terminal } };
  const w = v2({ width: 1380, tab: 'overview', store: { [layoutKey]: JSON.stringify({ notify }) },
    before: `window.sessionRow = { id: 'ct-1', label: 'Build', agentState: '${agentState}' };
      window.polls = 0;
      window.termsReply = { ok: true, json: async () => {
        window.polls++;
        return { mode: 'local', unlocked: true, sessions: [{ ...sessionRow }], ...window.pollOverrides };
      } };` });
  const alerts = installNotifyStub(w, permission);
  await settle();
  assert.equal(w.polls, 1);
  async function poll(state) {
    w.sessionRow.agentState = state;
    const before = w.polls;
    tick(w, 5000);
    await settle();
    assert.equal(w.polls, before + 1);
  }
  return { w, alerts, poll };
}

test('an initial wait appears in navigation and title without alerting or blocking Terminal', async () => {
  const { w, alerts, poll } = await terminalBoard('waiting', true);
  assert.equal(alerts.created.length, 0);
  assert.equal($(w, '#top-nav #nav-terminal .nav-badge.warn').textContent, '1 waiting');
  assert.equal($(w, '#nav-terminal').getAttribute('aria-label'), 'Terminal: 1 waiting for input');
  assert.equal(w.document.title, '(1 waiting) Conveyor Board');
  $(w, '#btn-mobile-menu').click();
  assert.equal($(w, '[data-act="menu-terminal"]').textContent, 'Terminal (1 waiting)');
  $(w, '#btn-mobile-menu').click();
  $(w, '#nav-terminal').click();
  assert.equal($(w, '#term-view').hidden, false);
  await poll('working');
  assert.equal($(w, '#nav-terminal .nav-badge.info').textContent, '1');
  assert.equal(w.document.title, 'Conveyor Board');
  w.pageHidden = true;
  w.sessionRow.agentState = 'waiting';
  const before = w.polls;
  tick(w, 5000);
  for (const timer of w.intervals.filter(t => t.ms === 5000)) timer.fn();
  await settle();
  assert.equal(w.polls, before, 'terminal alerts must not keep polling a hidden Board');
  w.pageHidden = false;
  w.dispatchEvent(new w.Event('focus'));
  await settle();
  assert.equal($(w, '#nav-terminal .warn').textContent, '1 waiting');
  assert.equal(w.document.title, '(1 waiting) Conveyor Board');
  assert.equal(alerts.created.length, 1);
});

test('a desktop wait keeps the Overview count and opens the exact session in an existing frame', async () => {
  const { w, alerts, poll } = await terminalBoard('working', true);
  deliver(w, full());
  const overview = w.document.title;
  assert.match(overview, /^\([1-9]\d*\) Conveyor Board$/);
  $(w, '#nav-terminal').click();
  const frame = $(w, '#term-frame');
  frame.dispatchEvent(new w.Event('load'));
  $(w, '#nav-live').click();
  let opened, focused = false;
  w.focus = () => { focused = true; };
  frame.contentWindow.postMessage = (msg, origin) => { opened = [msg.session, origin]; };
  await poll('waiting');
  assert.equal(w.document.title, overview.replace(')', ' · 1 waiting)'));
  alerts.created[0].onclick();
  assert.equal(focused, true);
  assert.equal($(w, '#term-view').hidden, false);
  assert.deepEqual(opened, ['ct-1', w.location.origin]);
  await poll('working');
  assert.equal(w.document.title, overview);
});

test('a host timeout keeps the remote wait without alerting again on recovery', async () => {
  const { w, alerts, poll } = await terminalBoard('working', true);
  w.sessionRow.id = 'host-a';
  await poll('working');
  await poll('waiting');
  assert.equal(alerts.created.length, 1);
  w.pollOverrides = { sessions: [], hostError: 'Host timed out' };
  await poll('waiting');
  assert.equal($(w, '#nav-terminal').title, 'Host timed out');
  assert.equal($(w, '#nav-terminal .warn').textContent, '1 waiting');
  assert.equal(w.document.title, '(1 waiting) Conveyor Board');
  // A failed poll before another host timeout must not forget the wait or re-arm its alert.
  w.termsReply.ok = false;
  tick(w, 5000);
  await settle();
  assert.equal($(w, '#nav-terminal').hidden, true);
  w.termsReply.ok = true;
  tick(w, 30000);
  await settle();
  assert.equal($(w, '#nav-terminal').title, 'Host timed out');
  assert.equal($(w, '#nav-terminal .warn').textContent, '1 waiting');
  assert.equal(w.document.title, '(1 waiting) Conveyor Board');
  w.pollOverrides = {};
  await poll('waiting');
  assert.equal($(w, '#nav-terminal').title, '');
  assert.equal(alerts.created.length, 1);
});

// Bug it catches (#4762): a turn that finished in the background gave no alert, or its change to idle gave a second one.
test('a finished turn gives one alert at its end and none when it becomes idle', async () => {
  const { w, alerts, poll } = await terminalBoard('working', true);
  Object.assign(w.sessionRow, { agentDoneAt: '2026-12-31T12:00:00Z', agentJustDone: true });
  await poll('done');
  const shown = () => alerts.created.map((a) => [a.title, a.opts.body]);
  assert.deepEqual(shown(), [['Agent finished its turn', 'Build']]);
  delete w.sessionRow.agentJustDone;
  await poll('idle');
  // A later turn that this page first sees when the session is idle already.
  await poll('working');
  w.sessionRow.agentDoneAt = '2026-12-31T12:30:00Z';
  await poll('idle');
  assert.deepEqual(shown(), [['Agent finished its turn', 'Build']]);
  assert.equal($(w, '#toast-stack').children.length, 1);
});

// Bug it catches: a turn that ended during a build-host outage gave an alert at the first good read, minutes later.
test('a turn that ended during a host outage gives no alert when the host is back', async () => {
  const { w, alerts, poll } = await terminalBoard('working', true);
  w.sessionRow.id = 'host-a';
  await poll('working');
  w.pollOverrides = { sessions: [], hostError: 'Host timed out' };
  await poll('working');
  w.pollOverrides = {};
  w.sessionRow.agentDoneAt = '2026-12-31T12:00:00Z';
  await poll('idle');
  assert.equal(alerts.created.length, 0);
  // The next turn ends while the host answers, so its alert comes.
  Object.assign(w.sessionRow, { agentDoneAt: '2026-12-31T12:30:00Z', agentJustDone: true });
  await poll('done');
  assert.deepEqual(alerts.created.map((a) => a.title), ['Agent finished its turn']);
});

// The page of #term-frame is loading, or loaded: jsdom loads no frame, so its page never gets there itself.
function frameState(w, state) {
  const frame = $(w, '#term-frame');
  Object.defineProperty(frame.contentDocument, 'readyState', { configurable: true, value: state });
  if (state === 'complete') frame.dispatchEvent(new w.Event('load'));
}

function openTerminalFrame(w) {
  $(w, '#nav-terminal').click();
  const frame = $(w, '#term-frame');
  w.document.hasFocus = () => true;
  const row = { ...w.sessionRow, agentState: 'waiting' };
  const send = (attached, activeSessionId = 'other', origin = w.location.origin) => {
    w.dispatchEvent(new w.MessageEvent('message', { source: frame.contentWindow, origin,
      data: { type: 'conveyor-term-agent-state', attached, activeSessionId } }));
  };
  return { frame, row, send };
}

test('unlocking in the frame before the next Board poll preserves the attached wait', async () => {
  const { w, alerts, poll } = await terminalBoard('working', true);
  w.pollOverrides = { mode: 'admin-mfa', unlocked: false, sessions: undefined };
  await poll('working');
  const { row, send } = openTerminalFrame(w);
  send([row], row.id);
  w.pollOverrides = { mode: 'admin-mfa' };
  w.dispatchEvent(new w.Event('focus'));
  await settle();
  assert.equal($(w, '#nav-terminal .warn').textContent, '1 waiting');
  assert.equal(alerts.created.length, 0);
});

test('five working polls cannot clear or repeat an attached wait before detach or reload', async () => {
  const { w, alerts, poll } = await terminalBoard('working', true);
  const { frame, row, send } = openTerminalFrame(w);
  send([row], 'other', 'https://example.com');
  assert.equal($(w, '#nav-terminal .info').textContent, '1');
  send([row]);
  for (let i = 0; i < 5; i++) {
    await poll('working');
    assert.equal($(w, '#nav-terminal .warn').textContent, '1 waiting');
    assert.equal(w.document.title, '(1 waiting) Conveyor Board');
  }
  assert.equal(alerts.created.length, 1);
  send([]);
  assert.equal($(w, '#nav-terminal .info').textContent, '1');
  send([row], row.id);
  assert.equal($(w, '#nav-terminal .warn').textContent, '1 waiting');
  assert.equal(alerts.created.length, 1, 'no alert for the active foreground session');
  frame.dispatchEvent(new w.Event('load'));
  assert.equal($(w, '#nav-terminal .info').textContent, '1');
});

test('existing browser opt-in stays quiet until Agent waiting or finished is enabled and Open targets the session', async () => {
  const { w, alerts, poll } = await terminalBoard('working', undefined, 'default');
  await poll('waiting');
  assert.equal($(w, '#toast-stack').children.length, 0);
  assert.equal(alerts.created.length, 0);
  $(w, '#customize-open').click();
  const toggle = $(w, '#notify-terminal');
  assert.equal(toggle.parentNode.textContent, 'Agent waiting or finished');
  toggle.click();
  await settle();
  assert.equal(alerts.requested(), 1);
  assert.deepEqual(JSON.parse(w.localStorage.getItem(layoutKey)).notify.events,
    { needs: true, suite: true, idle: false, terminal: true });
  await poll('working');
  w.sessionRow.agentDetail = 'Allow\n\u0001once';
  await poll('waiting');
  await poll('waiting');
  assert.equal(alerts.created.length, 1);
  assert.equal(alerts.created[0].title, 'Agent waiting for input');
  assert.equal(alerts.created[0].opts.body, 'Build · Allow once');
  const stack = $(w, '#toast-stack');
  assert.equal(stack.children.length, 1);
  const open = stack.querySelector('.warn button');
  assert.equal(open.textContent, 'Open');
  open.click();
  assert.equal($(w, '#term-view').hidden, false);
  assert.equal(new URL($(w, '#term-frame').src).searchParams.get('session'), 'ct-1');
  frameState(w, 'complete');  // with a page that shows no alerts, such as the login page: the Board shows them
  for (const api of [Object.assign(alerts.ctor, { permission: 'denied' }), undefined]) {
    w.Notification = api;
    await poll('working');
    await poll('waiting');
    assert.equal(alerts.created.length, 1);
    assert.equal(stack.children.length, 1);
    stack.querySelector('button').click();
  }
});

function installAudioStub(w, shouldThrow = false) {
  let started = 0;
  w.AudioContext = class {
    constructor() {
      if (shouldThrow) throw new Error('blocked by autoplay policy');
      this.state = 'suspended';
      this.currentTime = 0;
      this.destination = {};
    }
    resume() { this.state = 'running'; return Promise.resolve(); }
    createOscillator() {
      return {
        type: 'sine',
        frequency: { setValueAtTime() {}, exponentialRampToValueAtTime() {} },
        connect() {},
        start() { started += 1; },
        stop() {},
      };
    }
    createGain() {
      return {
        gain: { setValueAtTime() {}, linearRampToValueAtTime() {}, exponentialRampToValueAtTime() {} },
        connect() {},
      };
    }
  };
  return () => started;
}

// Bug it catches: Preferences fails to render/persist notify toggles, forgets to request permission on opt-in, or loses notify during cross-tab saves of another preference.
test('Preferences displays and persists Notifications toggles, requests permission, and survives other-tab saves', async () => {
  const w = v2();
  const stub = installNotifyStub(w, 'default');
  $(w, '#customize-open').click();
  await settle();

  const enabled = $(w, '#notify-enabled');
  const sound = $(w, '#notify-sound');
  const needs = $(w, '#notify-needs');
  const suite = $(w, '#notify-suite');
  const idle = $(w, '#notify-idle');
  assert.ok(enabled && sound && needs && suite && idle && $(w, '#notify-test'));
  assert.equal(enabled.checked, false, 'opt-in by default');
  assert.equal(sound.checked, false, 'sound muted by default');
  assert.equal(needs.disabled, true, 'category checkboxes disabled until enabled');

  enabled.checked = true;
  enabled.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.equal(stub.requested(), 1, 'requests Notification permission when enabling');

  $(w, '#notify-idle').checked = true;
  $(w, '#notify-idle').dispatchEvent(new w.Event('change', { bubbles: true }));
  $(w, '#notify-sound').checked = true;
  $(w, '#notify-sound').dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();

  const saved = JSON.parse(w.localStorage.getItem('conveyor-board-layout-2'));
  assert.deepEqual(saved.notify, { enabled: true, sound: true, events: { needs: true, suite: true, idle: true, terminal: false } });

  // Simulate another tab updating theme only; saving density here must keep notify intact.
  const other = { ...saved, theme: 'light' };
  w.localStorage.setItem('conveyor-board-layout-2', JSON.stringify(other));
  const compact = w.document.querySelector('input[name="choice-density"][value="compact"]');
  compact.checked = true;
  compact.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  const after = JSON.parse(w.localStorage.getItem('conveyor-board-layout-2'));
  assert.deepEqual(after.notify, saved.notify);
  assert.equal(after.theme, 'light');
  assert.equal(after.density, 'compact');
});

// Bug it catches: denied or missing Notification API hides the inline hint, throws, or suppresses in-Board toasts.
test('denied or unavailable Notification shows inline hint and falls back silently to in-Board toasts', async () => {
  const store = { 'conveyor-board-layout-2': JSON.stringify({ notify: { enabled: true, sound: false, events: { needs: true, suite: true, idle: false } } }) };
  const wDenied = v2({ store });
  installNotifyStub(wDenied, 'denied');
  $(wDenied, '#customize-open').click();
  await settle();
  assert.match($(wDenied, '#notify-hint').textContent, /blocked/i);
  $(wDenied, '#notify-test').click();
  await settle();
  assert.match($(wDenied, '#toast-stack').textContent, /Conveyor test alert/);

  const wNone = v2({ store });
  delete wNone.Notification;
  $(wNone, '#customize-open').click();
  await settle();
  assert.match($(wNone, '#notify-hint').textContent, /not available/i);
  $(wNone, '#notify-test').click();
  await settle();
  assert.match($(wNone, '#toast-stack').textContent, /Conveyor test alert/);
});

test('Open on a suite toast reveals Push & Checks instead of leaving it behind the phone dock', () => {
  const d = full();
  d.panels.belt.data.pushes = [{ repo: 'sample', suite: 'running', lastPushAt: d.updatedAt }];
  const store = { [layoutKey]: JSON.stringify({ notify: { enabled: true, events: { suite: true } } }) };
  const w = live({ width: 390, query: '?tab=tests', store }, d);
  installNotifyStub(w, 'granted');
  $(w, '#pill-needs').click();
  const dock = $(w, '#action-dock');
  assert.equal(dock.hidden, false);
  const done = clone(d);
  done.panels.belt.data.pushes[0].suite = 'passed';
  snap(w, done);
  assert.match($(w, '#toast-stack').textContent, /Full test suite passed/);
  const open = $(w, '#toast-stack button');
  assert.equal(open.textContent, 'Open');
  open.click();
  assert.equal(w.document.documentElement.dataset.ctSub, 'push');
  assert.equal(dock.hidden, true);
});

// Bug it catches: background tabs (document.hidden === true) skipping notification checks, sound failing loudly when AudioContext throws, or notification clicks failing to focus and navigate.
test('background snapshot/panel updates fire toast, browser notification, and chime, and clicks focus + navigate', async () => {
  const d0 = full();
  d0.panels.needs.data.cards.blocked = [];
  d0.panels.release.data = { records: [{ repo: 'sample', suites: [{ kind: 'release', version: '1.2.3', state: 'running', ended: null }] }] };
  const store = { 'conveyor-board-layout-2': JSON.stringify({ notify: { enabled: true, sound: true, events: { needs: true, suite: true, idle: false } } }) };
  const w = live({ store }, d0);
  const stub = installNotifyStub(w, 'granted');
  const chimes = installAudioStub(w, false);
  let focused = 0;
  w.focus = () => { focused += 1; };
  Object.defineProperty(w.document, 'hidden', { configurable: true, value: true });

  // First live snapshot is baseline -> zero alerts.
  assert.equal(stub.created.length, 0);

  // Panel event arriving while document.hidden is true fires blocked card notification targeting Needs you dock (blocked filter).
  const d1 = clone(d0);
  d1.panels.needs.data.cards.blocked = [{ repo: 'sample', card: 'c9', issue: 99, title: 'Fix blocked', reason: 'test failed', since: '2026-12-20T01:00:00Z' }];
  w.sources[0].emit('panel', { id: 'needs', part: d1.panels.needs, updatedAt: '2026-12-20T01:05:00Z' });
  await settle();
  assert.equal(stub.created.length, 1);
  assert.equal(chimes(), 1);
  assert.match(stub.created[0].title, /Card blocked/);
  assert.match($(w, '#toast-stack').textContent, /Card blocked/);

  // Hide dock first, then click the notification to prove click calls window.focus() and reopens the dock filtered to blocked.
  $(w, '#dock-close-btn').click();
  await settle();
  assert.equal($(w, '#action-dock').hidden, true);
  stub.created[0].onclick();
  await settle();
  assert.equal(focused, 1);
  assert.equal(stub.created[0].closed, true);
  assert.equal($(w, '#action-dock').hidden, false);
  const blkBtn = $(w, '.dock-fbtn[data-dock-filter="blocked"]');
  assert.equal(blkBtn?.getAttribute('aria-pressed'), 'true', 'dock opens filtered to blocked');

  // Release suite completing while hidden navigates to Live Floor › Release on click.
  const d2 = clone(d1);
  d2.panels.release.data = { records: [{ repo: 'sample', suites: [{ kind: 'release', version: '1.2.3', state: 'passed', ended: '2026-12-20T01:06:00Z' }] }] };
  snap(w, d2);
  await settle();
  assert.equal(stub.created.length, 2);
  stub.created[1].onclick();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'live');
  assert.equal(w.document.documentElement.dataset.ctSub, 'release');

  // Autoplay error in AudioContext must fail silently while still showing the toast.
  installAudioStub(w, true);
  $(w, '#customize-open').click();
  await settle();
  $(w, '#notify-test').click();
  await settle();
  assert.equal(stub.created.length, 3);
});

// Bug it catches (#4576): Preferences omits iPhone setup steps, Get certificate link, or trust/removal note,
// or updateHint() inserts the hint below Set up on iPhone.
test('Preferences shows Set up on iPhone steps and Get certificate link at 390px', async () => {
  const w = v2({ width: 390 });
  installNotifyStub(w, 'denied');
  $(w, '#customize-open').click();
  await settle();

  const box = $(w, '.notify-iphone');
  assert.ok(box, 'Set up on iPhone box renders inside Preferences');
  assert.equal($(w, '.notify-iphone-title')?.textContent, 'Set up on iPhone');
  const steps = [...box.querySelectorAll('.notify-iphone-steps li')].map((li) => li.textContent);
  assert.equal(steps.length, 6);
  assert.match(steps[0], /\.local/);
  assert.match(steps[1], /Get certificate/);
  assert.match(steps[2], /Settings/);
  assert.match(steps[3], /Settings > General > About > Certificate Trust Settings/);
  assert.match(steps[4], /home screen/i);
  assert.match(steps[5], /home screen/i);
  const code = box.querySelector('.notify-iphone-steps li code');
  assert.equal(code?.textContent, '.local', '.local renders as a code span without backticks');
  assert.ok(!steps.some((s) => s.includes('`')), 'no raw backticks in rendered steps');
  const certLink = $(w, '#iphone-cert');
  assert.equal(certLink?.tagName, 'A');
  assert.equal(certLink?.getAttribute('href'), '/conveyor.cer');
  assert.equal(certLink?.textContent, 'Get certificate');
  const note = $(w, '.notify-iphone-note')?.textContent || '';
  assert.match(note, /this Mac's key/);
  assert.match(note, /remove the profile/i);

  // When Notifications is enabled later and updateHint() creates #notify-hint, it must stay above .notify-iphone.
  const enabled = $(w, '#notify-enabled');
  enabled.checked = true;
  enabled.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  $(w, '#customize-open').click();
  $(w, '#customize-open').click();
  await settle();
  const kids = [...$(w, '.notify-prefs').children];
  const hintIdx = kids.findIndex((el) => el.id === 'notify-hint');
  const iphoneIdx = kids.findIndex((el) => el.classList.contains('notify-iphone'));
  assert.ok(hintIdx >= 0 && iphoneIdx > hintIdx, 'notify-hint stays above Set up on iPhone');
});

function installPushStub(w, overrides = {}) {
  const calls = [];
  let sub = overrides.initialSub || null;
  const endpoint = 'https://web.push.apple.com/test-sub-1';
  const pubKey = 'BEl62iUYgUivxIkv69yViEuiBIa-Ib9-SkvMeAtA3LFgDzkrxZJjSgSnfckjBJuBkr3qBUYIHBQFLXYp5Nksh8U';
  const makeSub = () => ({
    endpoint,
    toJSON: () => ({ endpoint, keys: { p256dh: pubKey, auth: 'AAAAAAAAAAAAAAAAAAAAAA' } }),
    unsubscribe: async () => {
      calls.push(['unsubscribe']);
      if (overrides.failUnsub) throw new Error(overrides.failUnsub);
      sub = null;
      return true;
    },
  });
  w.pushManager = {
    getSubscription: async () => sub,
    subscribe: async (opts) => {
      calls.push(['subscribe', opts]);
      if (overrides.failSubscribe) throw new Error(overrides.failSubscribe);
      sub = makeSub();
      return sub;
    },
  };
  const origFetch = w.fetch;
  w.fetch = async (url, init) => {
    const u = String(url);
    if (u.startsWith('/api/push/')) {
      const body = init?.body ? JSON.parse(init.body) : null;
      calls.push([u, body]);
      if (overrides.fetch) return overrides.fetch(u, body);
      if (u === '/api/push/key') return { ok: true, status: 200, text: async () => JSON.stringify({ publicKey: pubKey }) };
      if (u === '/api/push/test') return { ok: true, status: 200, text: async () => JSON.stringify({ ok: true, status: 201, message: 'Created' }) };
      return { ok: true, status: 200, text: async () => JSON.stringify({ ok: true }) };
    }
    return origFetch ? origFetch(url, init) : { ok: false, status: 404, text: async () => '' };
  };
  return { calls, getSub: () => sub };
}

// Bug it catches (#4577): pushManager subscribe/prefs/unsubscribe, duplicate local Notification suppression,
// Test alert showing push service answer, or step-named errors failing.
test('pushManager subscribes on enable, syncs prefs, suppresses local duplicates, shows Test alert reply, and unsubscribes on disable', async () => {
  const d0 = full();
  d0.panels.needs.data.cards.blocked = [];
  const w = live({}, d0);
  const stub = installNotifyStub(w, 'default');
  const push = installPushStub(w);
  $(w, '#customize-open').click();
  await settle();

  const enabled = $(w, '#notify-enabled');
  enabled.checked = true;
  enabled.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.equal(stub.requested(), 1);
  assert.ok(push.calls.some(([k]) => k === 'subscribe'));
  const subCall = push.calls.find(([k]) => k === '/api/push/subscribe');
  assert.ok(subCall, 'posts subscription to /api/push/subscribe');
  assert.equal(subCall[1].prefs.enabled, true);

  // Changing a category posts updated prefs to /api/push/prefs.
  $(w, '#notify-idle').checked = true;
  $(w, '#notify-idle').dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  const prefsCall = push.calls.find(([k]) => k === '/api/push/prefs');
  assert.equal(prefsCall[1].prefs.events.idle, true);

  // With an active push subscription, new events show the in-Board toast without a duplicate local Notification.
  const d1 = clone(d0);
  d1.panels.needs.data.cards.blocked = [{ repo: 'sample', card: 'c9', issue: 99, title: 'Fix blocked', reason: 'test failed', since: '2026-12-20T01:00:00Z' }];
  w.sources[0].emit('panel', { id: 'needs', part: d1.panels.needs, updatedAt: '2026-12-20T01:05:00Z' });
  await settle();
  assert.equal(stub.created.length, 0, 'skips local Notification when push subscription is active');
  assert.match($(w, '#toast-stack').textContent, /Card blocked/);

  // Test alert calls /api/push/test and shows the push service's reply in the shared feedback message.
  $(w, '#notify-test').click();
  await settle();
  assert.ok(push.calls.some(([k]) => k === '/api/push/test'));
  assert.match($(w, '#notify-test').textContent, /Sent/);
  assert.match($(w, '.af-sum[data-for-focus="prefs:notify-test"]').textContent, /201.*Created/);
  assert.equal($(w, '#notify-hint'), null, 'no duplicate push status in #notify-hint while shared feedback shows it');
  assert.equal([...$(w, '#toast-stack').querySelectorAll('.toast.ok')].some((el) => /201.*Created/.test(el.textContent)), false, 'no duplicate floating toast while Preferences is open');

  // Turning off unsubscribes in the browser and removes on the server.
  enabled.checked = false;
  enabled.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.ok(push.calls.some(([k]) => k === 'unsubscribe'));
  assert.ok(push.calls.some(([k]) => k === '/api/push/unsubscribe'));

  // Failure names the step that failed in the shared feedback message.
  installPushStub(w, { failSubscribe: 'push blocked' });
  enabled.checked = true;
  enabled.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.match($(w, '.af-why[data-for-focus="prefs:notify-enabled"]').textContent, /Could not subscribe to push notifications/i);
  assert.equal($(w, '#notify-hint'), null, 'no duplicate failure in #notify-hint');
});

// Bug it catches: with a push subscription, a turn that only the Terminal frame knows gave no browser notification, though
// the server cannot push it; or a turn that the server pushes gave a second one.
test('with a push subscription, only a turn that the server cannot push gives a browser notification', async () => {
  const { w, alerts } = await terminalBoard('working', true);
  const push = installPushStub(w);
  await w.pushManager.subscribe();
  $(w, '#customize-open').click(); // Preferences reads the subscription.
  await settle();
  assert.ok(push.calls.length);
  const { row, send } = openTerminalFrame(w);
  const turn = (at, more) => ({ agentDoneAt: at, agentJustDone: true, ...more });
  send([{ ...row, agentState: 'working' }]);
  send([{ ...row, agentState: 'done', ...turn('2026-12-31T12:00:00Z') }]);
  assert.equal(alerts.created.length, 0);
  send([{ ...row, agentState: 'done', agentMoreDone: [turn('2026-12-31T12:05:00.500Z', { onlyHere: true })] }]);
  assert.deepEqual(alerts.created.map((a) => a.opts.tag), ['conveyor-term-done:ct-1:2026-12-31T12:05:00.500Z']);
});

// Bug it catches (#4577, E2): ct-notify.js wrote localStorage before pushManager.subscribe() or sub.unsubscribe()
// finished, so a sibling /terminal tab listening on storage hydrated the stale subscription state.
test('ct-notify defers localStorage write until pushManager subscribe and unsubscribe finish', async () => {
  const w = v2();
  installNotifyStub(w, 'granted');
  let sub = null;
  let resolveSub;
  let resolveUnsub;
  const endpoint = 'https://web.push.apple.com/race-sub-1';
  const pubKey = 'BEl62iUYgUivxIkv69yViEuiBIa-Ib9-SkvMeAtA3LFgDzkrxZJjSgSnfckjBJuBkr3qBUYIHBQFLXYp5Nksh8U';
  w.pushManager = {
    getSubscription: async () => sub,
    subscribe: () => new Promise((resolve) => {
      resolveSub = () => {
        sub = {
          endpoint,
          toJSON: () => ({ endpoint, keys: { p256dh: pubKey, auth: 'AAAAAAAAAAAAAAAAAAAAAA' } }),
          unsubscribe: () => new Promise((res) => {
            resolveUnsub = () => { sub = null; res(true); };
          }),
        };
        resolve(sub);
      };
    }),
  };
  w.fetch = async (url) => {
    const u = String(url);
    if (u === '/api/push/key') return { ok: true, status: 200, text: async () => JSON.stringify({ publicKey: pubKey }) };
    return { ok: true, status: 200, text: async () => JSON.stringify({ ok: true }) };
  };
  $(w, '#customize-open').click();
  await settle();

  const enabled = $(w, '#notify-enabled');
  enabled.checked = true;
  enabled.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.equal(JSON.parse(w.localStorage.getItem(layoutKey) || '{}').notify?.enabled ?? false, false,
    'localStorage must not flip enabled before subscribe resolves');

  resolveSub();
  await settle();
  assert.equal(JSON.parse(w.localStorage.getItem(layoutKey)).notify.enabled, true);

  $(w, '#notify-enabled').checked = false;
  $(w, '#notify-enabled').dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.equal(JSON.parse(w.localStorage.getItem(layoutKey)).notify.enabled, true,
    'localStorage must not flip disabled before unsubscribe resolves');

  resolveUnsub();
  await settle();
  assert.equal(JSON.parse(w.localStorage.getItem(layoutKey)).notify.enabled, false);
});

// Bug it catches (#4577, E3): sendTest() kept a dead browser subscription after Apple 410 (re-hydrating on Preferences
// open and suppressing local alerts) and labeled a plain-text Board 404 as a push service reply.
test('sendTest unsubscribes browser on service 410 and labels Board 404 separately', async () => {
  const d0 = full();
  d0.panels.needs.data.cards.blocked = [];
  const store = { [layoutKey]: JSON.stringify({ notify: { enabled: true, events: { needs: true, suite: true, idle: false, terminal: false } } }) };
  const w = live({ store }, d0);
  const stub = installNotifyStub(w, 'granted');
  let mode = 'board-404';
  const push = installPushStub(w, {
    fetch: async (u) => {
      if (u === '/api/push/key') {
        return { ok: true, status: 200, text: async () => JSON.stringify({ publicKey: 'BEl62iUYgUivxIkv69yViEuiBIa-Ib9-SkvMeAtA3LFgDzkrxZJjSgSnfckjBJuBkr3qBUYIHBQFLXYp5Nksh8U' }) };
      }
      if (u === '/api/push/test' && mode === 'board-404') {
        return { ok: false, status: 404, text: async () => 'no push subscription for this device' };
      }
      if (u === '/api/push/test' && mode === 'apple-410') {
        return { ok: true, status: 200, text: async () => JSON.stringify({ ok: false, status: 410, message: 'Gone' }) };
      }
      return { ok: true, status: 200, text: async () => JSON.stringify({ ok: true }) };
    },
  });
  $(w, '#customize-open').click();
  await settle();

  // First subscribe so pushSub is active.
  $(w, '#notify-enabled').checked = false;
  $(w, '#notify-enabled').dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  $(w, '#notify-enabled').checked = true;
  $(w, '#notify-enabled').dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.ok(push.getSub());

  // Board plain-text 404 must not say "Push service answered 404".
  $(w, '#notify-test').click();
  await settle();
  const boardWhy = $(w, '.af-why[data-for-focus="prefs:notify-test"]').textContent;
  assert.equal($(w, '#notify-test').textContent, 'Try again');
  assert.doesNotMatch(boardWhy, /Push service answered/i);
  assert.match(boardWhy, /Could not send test push \(404\): no push subscription for this device/);
  assert.equal($(w, '#notify-hint'), null, 'no duplicate error in #notify-hint');

  // Service 410 must call sub.unsubscribe() so reopening Preferences stays unsubscribed and local alerts fire.
  mode = 'apple-410';
  $(w, '#notify-test').click();
  await settle();
  assert.match($(w, '.af-why[data-for-focus="prefs:notify-test"]').textContent, /Push service answered 410: Gone\. Subscription removed\./);
  assert.equal(push.getSub(), null, 'browser subscription must be unsubscribed after service 410');
  assert.ok(push.calls.some(([k]) => k === 'unsubscribe'));

  $(w, '#customize-open').click();
  $(w, '#customize-open').click();
  await settle();
  const d1 = clone(d0);
  d1.panels.needs.data.cards.blocked = [{ repo: 'sample', card: 'c42', issue: 42, title: 'After 410', reason: 'fail', since: '2026-12-20T01:00:00Z' }];
  w.sources[0].emit('panel', { id: 'needs', part: d1.panels.needs, updatedAt: '2026-12-20T01:05:00Z' });
  await settle();
  assert.equal(stub.created.length, 1, 'local Notification resumes once dead push subscription is unsubscribed');
});

// Bug it catches (F1, F2, F3, F4): ct-notify.js drifting onto a local push helper copy or changing Board key-read wording.
test('Board delegates push key, POST, reason, and viewing calls to CT_PUSH and keeps its own key-read wording', async () => {
  const w = v2();
  installNotifyStub(w, 'granted');
  let keyFail = true;
  let saveFail = true;
  const pubKey = 'BEl62iUYgUivxIkv69yViEuiBIa-Ib9-SkvMeAtA3LFgDzkrxZJjSgSnfckjBJuBkr3qBUYIHBQFLXYp5Nksh8U';
  const sub = {
    endpoint: 'https://push.example/board-shared',
    toJSON: () => ({ endpoint: 'https://push.example/board-shared', keys: { p256dh: pubKey, auth: 'AAAAAAAAAAAAAAAAAAAAAA' } }),
    unsubscribe: async () => true,
  };
  w.pushManager = {
    getSubscription: async () => null,
    subscribe: async () => sub,
  };
  w.fetch = async (url) => {
    const u = String(url);
    if (u === '/api/push/key') {
      return keyFail
        ? { ok: false, status: 503, text: async () => 'key unavailable' }
        : { ok: true, status: 200, text: async () => JSON.stringify({ publicKey: pubKey }) };
    }
    if (u === '/api/push/subscribe' && saveFail) {
      return { ok: false, status: 500, text: async () => 'save exploded' };
    }
    return { ok: true, status: 200, text: async () => JSON.stringify({ ok: true }) };
  };
  const seen = { loadPushKey: 0, post: [], replyReason: 0, reportViewing: [] };
  for (const name of ['loadPushKey', 'post', 'replyReason', 'reportViewing']) {
    const orig = w.CT_PUSH[name];
    w.CT_PUSH[name] = (...args) => {
      if (name === 'post') seen.post.push(args[0]);
      else if (name === 'reportViewing') seen.reportViewing.push([args[1], Boolean(args[2])]);
      else seen[name] += 1;
      return orig(...args);
    };
  }

  $(w, '#customize-open').click();
  await settle();
  const enabled = $(w, '#notify-enabled');
  enabled.checked = true;
  enabled.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.ok(seen.loadPushKey >= 1, 'Board must load push key via CT_PUSH.loadPushKey');
  assert.equal($(w, '.af-why[data-for-focus="prefs:notify-enabled"]').textContent, 'Could not read push key from the Board: key unavailable');

  keyFail = false;
  $(w, '#notify-enabled').checked = false;
  $(w, '#notify-enabled').dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  $(w, '#notify-enabled').checked = true;
  $(w, '#notify-enabled').dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.ok(seen.post.includes('/api/push/subscribe'), 'Board must POST subscribe via CT_PUSH.post');
  assert.ok(seen.replyReason >= 1, 'Board must format error reason via CT_PUSH.replyReason');
  assert.match($(w, '.af-why[data-for-focus="prefs:notify-enabled"]').textContent, /save exploded/);

  saveFail = false;
  $(w, '#notify-enabled').checked = false;
  $(w, '#notify-enabled').dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  $(w, '#notify-enabled').checked = true;
  $(w, '#notify-enabled').dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  w.CT_NOTIFY.onTerminalSessions([{ id: 'sess-1' }], 'sess-1');
  assert.deepEqual(seen.reportViewing.at(-1), ['sess-1', false], 'Board must report viewed session via CT_PUSH.reportViewing');
});

// Bug it catches: toggling a notification category with PushManager present and no active subscription spinning forever,
// and retrying a failed Test alert that then succeeds resetting its button label to "Try again" instead of "Test alert".
test('notification category toggle finishes without a push sub and retried Test alert restores its original label', async () => {
  const w = v2();
  installNotifyStub(w, 'denied');
  const pubKey = 'BEl62iUYgUivxIkv69yViEuiBIa-Ib9-SkvMeAtA3LFgDzkrxZJjSgSnfckjBJuBkr3qBUYIHBQFLXYp5Nksh8U';
  let activeSub = null;
  let testFail = true;
  const sub = {
    endpoint: 'https://push.example/retry-test',
    toJSON: () => ({ endpoint: 'https://push.example/retry-test', keys: { p256dh: pubKey, auth: 'AAAAAAAAAAAAAAAAAAAAAA' } }),
    unsubscribe: async () => { activeSub = null; return true; },
  };
  w.pushManager = { getSubscription: async () => activeSub, subscribe: async () => { activeSub = sub; return sub; } };
  w.fetch = async (u) => {
    if (String(u) === '/api/push/key') return { ok: true, status: 200, text: async () => JSON.stringify({ publicKey: pubKey }) };
    if (String(u) === '/api/push/test') {
      return testFail
        ? { ok: true, status: 200, text: async () => JSON.stringify({ ok: false, status: 502, message: 'Bad Gateway' }) }
        : { ok: true, status: 200, text: async () => JSON.stringify({ ok: true, status: 201, message: 'Created' }) };
    }
    return { ok: true, status: 200, text: async () => JSON.stringify({ ok: true }) };
  };

  // E1: enable with denied permission (prefs.enabled becomes true, pushSub stays null), then toggle #notify-idle.
  $(w, '#customize-open').click();
  await settle();
  const enabled = $(w, '#notify-enabled');
  enabled.checked = true;
  enabled.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  const idle = $(w, '#notify-idle');
  idle.checked = true;
  idle.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.equal(w.ACT_FEEDBACK.isRunning('prefs:notify-idle'), false, 'category toggle must not spin forever without a push subscription');
  assert.equal(w.ACT_FEEDBACK.stateOf('prefs:notify-idle')?.phase, 'ok', 'category toggle finishes ok without a push subscription');

  // E4: fail Test alert once, retry and succeed, run the 2500ms OK_MS timer directly (no real sleep), confirm origLabel.
  activeSub = sub;
  const origSetTimeout = w.setTimeout;
  const okTimers = [];
  w.setTimeout = (fn, ms, ...args) => {
    if (ms === 2500) { okTimers.push(fn); return 999999; }
    return origSetTimeout(fn, ms, ...args);
  };
  try {
    $(w, '#notify-test').click();
    await settle();
    assert.equal($(w, '#notify-test').textContent, 'Try again');
    testFail = false;
    $(w, '#notify-test').click();
    await settle();
    assert.match($(w, '#notify-test').textContent, /Sent/);
    assert.ok(okTimers.length > 0, 'OK_MS timer scheduled');
    okTimers.at(-1)();
    assert.equal($(w, '#notify-test').textContent, 'Test alert', 'Test alert restores its original label after retry succeeds');
  } finally {
    w.setTimeout = origSetTimeout;
  }
});

// Bug it catches (#4620): opening a Needs You Web Push URL with conveyor-board-tab=terminal and terminals on redirected
// to Terminal, dropped dockFilter before the first snapshot arrived, or left dock/dockFilter after closing the dock.
test('Needs You push URL stays on Live Floor, opens dock with blocked filter after snapshot, and clears params on close', async () => {
  for (const width of [1380, 390]) {
    const w = v2({
      width,
      query: '?tab=overview&view=active&dock=open&dockFilter=blocked',
      store: { 'conveyor-board-tab': 'terminal' },
      before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [{ id: "ct-1" }] }) };',
    });
    await settle();
    await settle();
    assert.equal(w.document.documentElement.dataset.ctDest, 'live', `width ${width}: stays on Live Floor`);
    assert.equal(w.document.documentElement.dataset.ctSub, 'active', `width ${width}: stays on On the Belt`);
    assert.equal($(w, '#term-view').hidden, true, `width ${width}: Terminal stays hidden`);
    assert.equal($(w, '#main-col').hidden, false, `width ${width}: Live Floor stays visible`);
    assert.equal($(w, '#action-dock').hidden, false, `width ${width}: dock opens`);
    assert.equal(new URL(w.location.href).searchParams.get('dockFilter'), null, `width ${width}: strips one-time dockFilter`);

    const d = full();
    d.panels.needs.data.cards.blocked = [{ repo: 'alpha', card: 'c4620', issue: 4620, title: 'Blocked push', reason: 'fail', since: '2026-12-30T19:00:00Z' }];
    d.panels.needs.data.cards.asks = [{ repo: 'alpha', card: 'c4621', issue: 4621, title: 'Asked card', since: '2026-12-30T19:01:00Z' }];
    deliver(w, d);
    await settle();
    assert.equal(w.document.documentElement.dataset.ctDest, 'live', `width ${width}: stays on Live Floor after snapshot`);
    assert.equal($(w, '.dock-fbtn[data-dock-filter="blocked"]')?.getAttribute('aria-pressed'), 'true', `width ${width}: keeps blocked filter`);

    $(w, '#dock-close-btn').click();
    await settle();
    assert.equal($(w, '#action-dock').hidden, true, `width ${width}: close hides dock`);
    const closedUrl = new URL(w.location.href);
    assert.equal(closedUrl.searchParams.get('dock'), null, `width ${width}: close clears dock param`);
    assert.equal(closedUrl.searchParams.get('dockFilter'), null, `width ${width}: close clears dockFilter param`);
  }
});

// Bug it catches (#4620): clicking a Needs You notification or toast from Terminal stayed on Terminal or kept a
// conflicting ?project= filter that hid the alerted item.
test('clicking a Needs You notification or toast from Terminal leaves Terminal, filters dock, and clears conflicting ?project=', async () => {
  const d0 = full();
  d0.panels.machine.data.repos = ['alpha', 'beta'];
  d0.panels.board.data.repo = 'alpha';
  d0.panels.board.data.repos = ['alpha', 'beta'];
  d0.panels.board.data.others = { beta: { repo: 'beta', queue: [], held: [], cards: [] } };
  d0.panels.needs.data.cards.blocked = [];
  d0.panels.needs.data.cards.asks = [];
  const store = { [layoutKey]: JSON.stringify({ notify: { enabled: true, events: { needs: true, suite: true, idle: false, terminal: false } } }) };
  const w = live({
    width: 1280,
    query: '?tab=terminal&project=beta',
    store,
    before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [{ id: "ct-1" }] }) };',
  }, d0);
  const stub = installNotifyStub(w, 'granted');
  await settle();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal');

  const d1 = clone(d0);
  d1.panels.needs.data.cards.blocked = [{ repo: 'alpha', card: 'c70', issue: 70, title: 'Alpha blocked', reason: 'fail', since: '2026-12-30T19:10:00Z' }];
  w.sources[0].emit('panel', { id: 'needs', part: d1.panels.needs, updatedAt: '2026-12-30T19:11:00Z' });
  await settle();
  assert.equal(stub.created.length, 1);

  // Notification click leaves Terminal, opens dock filtered to blocked, and clears ?project=beta.
  stub.created[0].onclick();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'live');
  assert.equal(w.document.documentElement.dataset.ctSub, 'active');
  assert.equal($(w, '#term-view').hidden, true);
  assert.equal($(w, '#action-dock').hidden, false);
  assert.equal($(w, '.dock-fbtn[data-dock-filter="blocked"]')?.getAttribute('aria-pressed'), 'true');
  assert.equal(new URL(w.location.href).searchParams.get('project'), null);

  // Repeat via toast Open from Terminal with a new conflicting ?project=beta for an asks item in alpha.
  w.history.replaceState(w.history.state, '', `${w.location.origin}/?tab=terminal&project=beta`);
  $(w, '#nav-terminal').click();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal');
  frameState(w, 'complete');  // with a page that shows no alerts, such as the login page: the Board shows them
  const d2 = clone(d1);
  d2.panels.needs.data.cards.asks = [{ repo: 'alpha', card: 'c71', issue: 71, title: 'Alpha ask', since: '2026-12-30T19:12:00Z' }];
  w.sources.at(-1).emit('panel', { id: 'needs', part: d2.panels.needs, updatedAt: '2026-12-30T19:13:00Z' });
  await settle();
  const askToast = [...$(w, '#toast-stack').querySelectorAll('.toast')].find((el) => /Alpha ask/.test(el.textContent));
  assert.ok(askToast, 'asks toast appears');
  const openBtn = askToast.querySelector('button');
  assert.equal(openBtn?.textContent, 'Open');
  openBtn.click();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'live');
  assert.equal(w.document.documentElement.dataset.ctSub, 'active');
  assert.equal($(w, '#action-dock').hidden, false);
  assert.equal($(w, '.dock-fbtn[data-dock-filter="asks"]')?.getAttribute('aria-pressed'), 'true');
  assert.equal(new URL(w.location.href).searchParams.get('project'), null);
});

// The Board on its Terminal tab with alerts on, and what it posts to the frame. block(...issues) blocks these cards.
async function alertBoard() {
  const d0 = full();
  d0.panels.machine.data.repos = ['alpha', 'beta'];
  d0.panels.needs.data.cards.blocked = [];
  const store = { [layoutKey]: JSON.stringify({ notify: { enabled: true, events: { needs: true, suite: true, idle: false, terminal: true } } }) };
  const w = live({ width: 1280, query: '?tab=terminal&project=beta', store,
    before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [{ id: "ct-1" }] }) };' }, d0);
  const stub = installNotifyStub(w, 'granted');
  await settle();
  await settle();
  const frame = $(w, '#term-frame'), posted = [];
  frame.contentWindow.postMessage = (data, origin) => { if (data.type === 'conveyor-term-alert') posted.push([data.alerts, origin]); };
  const block = async (...issues) => {
    const d1 = clone(d0);
    d1.panels.needs.data.cards.blocked = issues.map((issue) => ({ repo: 'alpha', card: `c${issue}`, issue, title: 'Broken', reason: 'fail', since: `2026-12-30T19:10:${issue - 60}Z` }));
    w.sources[0].emit('panel', { id: 'needs', part: d1.panels.needs, updatedAt: '2026-12-30T19:11:00Z' });
    await settle();
    return d1;
  };
  return { w, stub, frame, posted, block, toasts: () => $(w, '#toast-stack').children.length };
}

// Bug it catches (#4733): a wait that a background terminal reported itself had the time of the state before it, or a time
// by the browser's clock (here 5 seconds behind the host's), so a group of alerts named an earlier wait as the newest.
// Or the live wait took the time of a build host whose clock is 30 seconds ahead, and hid the local wait after it.
for (const { name, first, polledAt } of [
  { name: 'a browser clock behind the host\'s', first: 'ct-3', polledAt: '12:00:10' },
  { name: 'an earlier wait stamped by a build host whose clock is ahead', first: 'host-ct-3', polledAt: '12:00:40' },
]) {
  test(`a wait that a terminal reports before the next status poll is the newest of its group: ${name}`, async () => {
    const { w, frame, posted } = await alertBoard();
    frame.contentWindow.DASH_TERM_ALERT = true;
    frameState(w, 'complete');
    const at = (time) => `2026-12-31T${time}Z`;
    const row = (id) => ({ id, kind: 'shell-local', repo: 'alpha', label: id, agentState: 'working', agentUpdatedAt: at('11:00:00') });
    const sessions = [row('ct-1'), row('ct-2'), row(first), row('ct-4')];
    const hostNow = Date.parse(at('12:00:11'));
    const terms = () => ({ ...jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: sessions.map((s) => ({ ...s })), targets: [], foremen: [] }),
      headers: new Map([['X-Host-Time', String(hostNow)]]) });
    let page;
    try {
      const poll = async () => { w.termsReply = terms(); w.dispatchEvent(new w.Event('focus')); await settle(); };
      await poll();
      Object.assign(sessions[2], { agentState: 'waiting', agentUpdatedAt: at(polledAt) });
      await poll();
      page = await bootTerminalPage({
        parentUrl: 'https://localhost:8443/?tab=terminal',
        setup(p) {
          p.Date.now = () => hostNow - 5000;
          p.parent.postMessage = (data) => w.dispatchEvent(new w.MessageEvent('message', { source: frame.contentWindow, origin: w.location.origin, data }));
        },
        fetchHandler: (url) => (url === '/api/terms/ticket' ? jsonResp({ ticket: 'tok' }) : terms()),
      });
      for (const id of ['ct-2', 'ct-1']) {
        page.doc.querySelector(`.sitem[data-session-id="${id}"] .sitem-sel`).click();
        await settle();
        page.sockets.at(-1).open();
        await settle();
      }
      page.adapters[0].emitProgramStatus({ state: 'blocked', kind: 'permission' });
      const alerts = () => posted.flatMap(([list]) => list), said = () => w.CT_NOTIFY_RULES.alertLine(alerts()).text;
      const two = [[first, first === 'ct-3' ? at(polledAt) : ''], ['ct-2', at('12:00:11')]];
      assert.deepEqual(alerts().map((a) => [a.ref, a.since]), two);
      assert.equal(said(), '2 agents waiting for input · newest: ct-2');
      // The next local wait begins a second later and comes through a poll, while the alert is open.
      Object.assign(sessions[3], { agentState: 'waiting', agentUpdatedAt: at('12:00:12') });
      await poll();
      assert.deepEqual(alerts().map((a) => [a.ref, a.since]), [...two, ['ct-4', at('12:00:12')]]);
      assert.equal(said(), '3 agents waiting for input · newest: ct-4');
    } finally {
      page?.close();
    }
  });
}

// Bug it catches (#4733): an alert that came while the Terminal page loaded covered the tab as a toast, or was lost when
// the user left the tab, or the page did not come.
test('an alert that comes while the Terminal page loads waits for it, and is a toast if the tab is left first', async () => {
  const { w, frame, posted, block, toasts } = await alertBoard();
  await block(70);
  await block(70, 71);
  assert.deepEqual([toasts(), posted.length], [0, 0]);
  frame.contentWindow.DASH_TERM_ALERT = true;
  frameState(w, 'complete');
  assert.deepEqual([toasts(), posted.length], [0, 1]);
  assert.deepEqual(Array.from(posted[0][0], (a) => a.ref), ['#70', '#71']);

  frame.contentWindow.DASH_TERM_ALERT = false;
  frameState(w, 'loading');
  await block(70, 71, 72);
  assert.equal(toasts(), 0);
  $(w, '#nav-live').click();
  await settle();
  assert.deepEqual([toasts(), posted.length], [1, 1]);

  $(w, '#nav-terminal').click();
  await block(70, 71, 72, 73);
  assert.equal(toasts(), 1);
  frameState(w, 'complete');
  assert.deepEqual([toasts(), posted.length], [2, 1], 'the frame came with another page, such as the login page');
});

// Bug it catches (#4733): the line named the agent last in the saved order as the newest, not the one that waits last,
// here or on a build host, whose times count only among themselves.
for (const prefix of ['', 'host-']) {
  test(`waiting agents of one poll go to the frame with the one that began to wait last as the newest: ${prefix || 'local'}`, async () => {
    const { w, frame, posted } = await alertBoard();
    frame.contentWindow.DASH_TERM_ALERT = true;
    const rows = (agentState) => [['a', 'Late', '2026-12-30T10:05:00Z'], ['b', 'Early', '2026-12-30T10:01:00Z']]
      .map(([id, label, agentUpdatedAt]) => ({ id: prefix + id, label, agentState, agentUpdatedAt }));
    w.CT_NOTIFY.onTerminalSessions(rows('working'), null);
    w.CT_NOTIFY.onTerminalSessions(rows('waiting'), null);
    assert.equal(w.CT_NOTIFY_RULES.alertLine(posted[0][0]).text, '2 agents waiting for input · newest: Late');
  });
}

// Bug it catches (#4733): one poll brought a wait of a build host whose clock is 30 seconds ahead and a local wait, and
// the build host's stamp put its wait last. The server gives its time by the Board host's clock (waitingSince), if known.
// Or a slow connection left that time unknown, and the local wait was named the newest although it can be the earlier one.
for (const { name, waitingSince, newest } of [
  { name: 'the build host waits first', waitingSince: '2026-12-31T12:00:10Z', newest: ' · newest: Local' },
  { name: 'the build host waits last', waitingSince: '2026-12-31T12:00:14Z', newest: ' · newest: Remote' },
  { name: 'the build host\'s clock is not known', waitingSince: undefined, newest: '' },
]) {
  test(`a build host's wait and a local wait of one poll are in the order they began: ${name}`, async () => {
    const { w, frame, posted } = await alertBoard();
    frame.contentWindow.DASH_TERM_ALERT = true;
    const local = { id: 'ct-1', label: 'Local', agentUpdatedAt: '2026-12-31T12:00:12Z' };
    const remote = { id: 'host-ct-2', label: 'Remote', agentUpdatedAt: '2026-12-31T12:00:40Z', waitingSince, waitingBy: waitingSince ? undefined : '2026-12-31T12:00:13Z' };
    const poll = (agentState) => w.CT_NOTIFY.onTerminalSessions([local, remote].map((s) => ({ ...s, agentState })), null);
    poll('working');
    poll('waiting');
    assert.equal(w.CT_NOTIFY_RULES.alertLine(posted[0][0]).text, `2 agents waiting for input${newest}`);
  });
}

// Bug it catches: a card blocked at 19:10:11 was named the newest although a build host's wait with no known time began at
// 19:10:12, or that wait was named although it can be the earlier one. The two come by separate feeds, in either order.
for (const { name, order, waits, next, said } of [
  { name: 'the card comes first', order: ['card', 'waits'], waits: ['ct-1', 'host-ct-2'], said: '3 alerts' },
  { name: 'the card comes last', order: ['waits', 'card'], waits: ['ct-1', 'host-ct-2'], said: '3 alerts' },
  { name: 'the card comes before the one wait', order: ['card', 'waits'], waits: ['host-ct-2'], said: '2 alerts' },
  { name: 'the card comes after the one wait', order: ['waits', 'card'], waits: ['host-ct-2'], said: '2 alerts' },
  // Bug: a local wait that began after all of these was not named, though the build host's wait had begun by 19:10:13.
  { name: 'until a later local wait', order: ['card', 'waits', 'next'], waits: ['host-ct-2'], next: '14',
    said: '3 alerts · newest: Agent waiting for input · ct-3' },
  // Bug: naming each wait of a later poll. This one began before 19:10:13, so the build host's wait can be the newer one.
  { name: 'nor with a local wait that only came later', order: ['card', 'waits', 'next'], waits: ['host-ct-2'], next: '12', said: '3 alerts' },
]) {
  test(`a blocked card and a build host's wait with no known time have no newest: ${name}`, async () => {
    const { w, frame, posted, block } = await alertBoard();
    frame.contentWindow.DASH_TERM_ALERT = true;
    await block();
    const rows = { 'ct-1': { agentUpdatedAt: '2026-12-30T19:10:10Z' }, 'ct-3': { agentUpdatedAt: `2026-12-30T19:10:${next}Z` },
      'host-ct-2': { agentUpdatedAt: '2026-12-30T19:09:42Z', waitingBy: '2026-12-30T19:10:13Z' } };
    const poll = (...ids) => w.CT_NOTIFY.onTerminalSessions(ids.map((id) => ({ id, label: id, agentState: 'waiting', ...rows[id] })), null);
    poll();
    const come = { card: () => block(71), waits: () => poll(...waits), next: () => poll(...waits, 'ct-3') };
    for (const feed of order) await come[feed]();
    assert.equal(posted.length, order.length);
    assert.equal(w.CT_NOTIFY_RULES.alertLine(posted.flatMap(([list]) => Array.from(list))).text, said);
  });
}

// Bug it catches (#4733): alerts on the Terminal tab covered the message box as toasts, one update went to the frame as
// several messages (each read out), or Open did not open what the line is about.
test('on the Terminal tab one update\'s alerts go to the frame in one message with no toast, and its Open opens them', async () => {
  const { w, stub, frame, posted, block } = await alertBoard();
  frame.contentWindow.DASH_TERM_ALERT = true;
  const d1 = await block(70, 71, 72, 73, 74, 75, 76);
  assert.equal($(w, '#toast-stack').children.length, 0);
  assert.equal(posted.length, 1);
  assert.equal(posted[0][1], w.location.origin);
  assert.equal(w.CT_NOTIFY_RULES.alertLine(posted[0][0]).text, '7 cards blocked · newest: #76', 'the alerts past the first five count too');
  assert.equal(stub.created.length, 5, 'browser notifications do not change');
  assert.equal($(w, '#pill-needs .ct-mono').textContent, '0', 'the Board counts the project in Scope');

  const open = async (alerts, origin = w.location.origin) => {
    w.dispatchEvent(new w.MessageEvent('message', { source: frame.contentWindow, origin, data: { type: 'conveyor-term-alert-open', alerts } }));
    await settle();
  };
  const seen = () => [w.document.documentElement.dataset.ctDest, $(w, '.dock-fbtn[aria-pressed="true"]')?.dataset.dockFilter, new URL(w.location.href).searchParams.get('project')];
  const [first] = posted[0][0];
  await open([first], 'https://other.example');
  assert.equal(seen()[0], 'terminal', 'a message of another origin opens nothing');
  await open([first]);
  assert.deepEqual(seen(), ['live', 'blocked', null], 'one alert opens its own filter and project');
  assert.equal($(w, '#pill-needs .ct-mono').textContent, String(w.DASH_APP.needActions.needsTotal(d1.panels.needs.data)), 'the badge of /terminal has this count');

  $(w, '#nav-terminal').click();
  await settle();
  await open(posted[0][0]);
  assert.deepEqual(seen(), ['live', 'all', null], 'several alerts open Needs you');
  assert.equal($(w, '#action-dock').hidden, false);
});

// Bug it catches (#4620): multi-repo Push/Suite clicks ignored ev.repo instead of steering, kept a conflicting
// ?project= Scope filter that hid ev.repo, and Plan n.onclick omitted DASH_FOCUS.focusWindow().
test('multi-repo Push/Suite clicks clear conflicting ?project=, steer to ev.repo, and Plan notification click calls DASH_FOCUS.focusWindow()', async () => {
  const d0 = full();
  d0.panels.machine.data.repos = ['alpha', 'beta'];
  d0.panels.board.data.repo = 'alpha';
  d0.panels.board.data.repos = ['alpha', 'beta'];
  d0.panels.board.data.others = { beta: { repo: 'beta', queue: [], held: [], cards: [] } };
  d0.panels.belt.data.pushes = [{ repo: 'beta', suite: 'running', lastPushAt: '2026-12-30T19:00:00Z' }];
  d0.panels.release.data = { records: [
    { repo: 'alpha', release: { tag: 'v1.0.0', count: 0, next: '1.0.1', notes: false, head: 'a'.repeat(40), releases: true, commits: [] }, suites: [] },
    { repo: 'beta', release: { tag: 'v1.9.0', count: 0, next: '2.0.0', notes: false, head: 'b'.repeat(40), releases: true, commits: [] }, suites: [{ kind: 'release', version: '2.0.0', state: 'running', ended: null }] },
  ] };
  const store = { [layoutKey]: JSON.stringify({ notify: { enabled: true, events: { needs: false, suite: true, idle: false, terminal: false } } }) };
  const w = live({ width: 1280, query: '?tab=tests&project=alpha', store }, d0);
  const stub = installNotifyStub(w, 'granted');

  const d1 = clone(d0);
  d1.panels.belt.data.pushes[0].suite = 'passed';
  d1.panels.release.data.records[1].suites[0].state = 'passed';
  d1.panels.release.data.records[1].suites[0].ended = '2026-12-30T19:05:00Z';
  snap(w, d1);
  await settle();
  assert.equal(stub.created.length, 2);

  const relNote = stub.created.find((n) => /Release suite/.test(n.title));
  const pushNote = stub.created.find((n) => /Full test suite/.test(n.title));
  relNote.onclick();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'live');
  assert.equal(w.document.documentElement.dataset.ctSub, 'release');
  assert.equal(new URL(w.location.href).searchParams.get('project'), null, 'Release click clears conflicting ?project=alpha');
  assert.equal(new URL(w.location.href).searchParams.get('repo'), 'beta');
  assert.match($(w, '#panel-release').textContent, /beta/, 'Release view shows beta after clearing ?project=alpha');

  w.history.replaceState(w.history.state, '', `${w.location.origin}/?tab=tests&project=alpha&repo=alpha`);
  $(w, '#nav-tests').click();
  await settle();
  pushNote.onclick();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'live');
  assert.equal(w.document.documentElement.dataset.ctSub, 'push');
  assert.equal(new URL(w.location.href).searchParams.get('project'), null, 'Push click clears conflicting ?project=alpha');
  assert.equal(new URL(w.location.href).searchParams.get('repo'), 'beta');

  // Plan completion browser notification must call DASH_FOCUS.focusWindow() before opening the finished plan.
  const runningPlan = {
    id: 'abcdef012345', name: 'Notify focus', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high',
    planusd: 5, state: 'running', run: 1, created: '2026-12-30T19:00:00Z', updated: '2026-12-30T19:01:00Z',
    reason: '', spent: 0.1, saved: { decision: false, filed: false, mockup: false, review: false },
    live: { kind: 'chat', run: 1, alive: true },
  };
  const wp = v2({ query: '?tab=plan' });
  const pStub = installNotifyStub(wp, 'granted');
  let focused = 0;
  wp.focus = () => { focused += 1; };
  wp.listNow = [runningPlan];
  wp.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(wp.listNow) });
  deliver(wp, full());
  await settle();
  await settle();
  const toggle = $(wp, '#plan-notify-toggle');
  assert.ok(toggle, 'Notify when done toggle renders');
  toggle.checked = true;
  toggle.dispatchEvent(new wp.Event('change', { bubbles: true }));
  wp.listNow = [{ ...runningPlan, state: 'done', planRev: 2, live: null }];
  advance(wp, 2000);
  await settle();
  await settle();
  assert.equal(pStub.created.length, 1);
  pStub.created[0].onclick();
  await settle();
  assert.equal(focused, 1, 'Plan notification onclick calls DASH_FOCUS.focusWindow()');
});

// Bug it catches (#4637): Preferences keeps the 6-step .local cert guide when GET /api/remote reports Tailscale active,
// or fails to open CT_ACCOUNT on the remote tab when Set up on iPhone is clicked.
test('Preferences replaces .local cert guide with Set up on iPhone when /api/remote reports enabled', async () => {
  const w = v2({ list: [], width: 390 });
  const opened = [];
  w.CT_ACCOUNT = { ...w.CT_ACCOUNT, open: (from, tab) => opened.push({ id: from && from.id, tab }) };
  w.remoteReply = { ok: true, status: 200, json: async () => ({ enabled: true, origin: 'https://studio.example.ts.net' }) };
  installNotifyStub(w, 'denied');
  $(w, '#customize-open').click();
  await settle();

  const btn = $(w, '#iphone-remote-setup');
  assert.ok(btn, 'Set up on iPhone button renders when GET /api/remote reports enabled');
  assert.equal($(w, '#iphone-cert'), null, '.local certificate link is replaced');
  assert.equal($(w, '.notify-iphone-steps'), null, '.local 6-step list is replaced');
  btn.click();
  assert.deepEqual(opened, [{ id: 'iphone-remote-setup', tab: 'remote' }]);
});

// Bug it catches (#4637): on a *.ts.net origin, Preferences waits on or unnecessarily calls /api/remote before showing
// the Set up on iPhone shortcut.
test('Preferences shows Set up on iPhone on *.ts.net without fetching /api/remote', async () => {
  let remoteFetches = 0;
  const wTs = v2({ list: [], width: 390, origin: 'https://studio.example.ts.net' });
  const origFetch = wTs.fetch;
  wTs.fetch = (u, opt) => {
    if (u === '/api/remote') remoteFetches += 1;
    return origFetch(u, opt);
  };
  const openedTs = [];
  wTs.CT_ACCOUNT = { ...wTs.CT_ACCOUNT, open: (from, tab) => openedTs.push({ id: from && from.id, tab }) };
  $(wTs, '#customize-open').click();
  await settle();
  assert.equal(remoteFetches, 0, '*.ts.net host does not need to probe /api/remote');
  assert.ok($(wTs, '#iphone-remote-setup'));
  $(wTs, '#iphone-remote-setup').click();
  assert.deepEqual(openedTs, [{ id: 'iphone-remote-setup', tab: 'remote' }]);
});

// Bug it catches (#4637): probeRemote() leaves remoteEnabled stuck true after /api/remote flips to enabled: false.
test('Preferences restores .local cert guide when /api/remote switches to enabled: false', async () => {
  const w = v2({ list: [], width: 390 });
  w.remoteReply = { ok: true, status: 200, json: async () => ({ enabled: true }) };
  $(w, '#customize-open').click();
  await settle();
  assert.ok($(w, '#iphone-remote-setup'), 'starts in Tailscale mode');

  w.remoteReply = { ok: true, status: 200, json: async () => ({ enabled: false }) };
  $(w, '#customize-open').click();
  await settle();
  assert.equal($(w, '#iphone-remote-setup'), null);
  assert.equal($(w, '#iphone-cert')?.getAttribute('href'), '/conveyor.cer');
  assert.equal($(w, '.notify-iphone-steps')?.querySelectorAll('li').length, 6);
});

// Bug it catches (#4637): probeRemote() leaves remoteEnabled stuck true when /api/remote answers 403 (non-admin member).
test('Preferences restores .local cert guide when /api/remote switches to 403', async () => {
  const w = v2({ list: [], width: 390 });
  w.remoteReply = { ok: true, status: 200, json: async () => ({ enabled: true }) };
  $(w, '#customize-open').click();
  await settle();
  assert.ok($(w, '#iphone-remote-setup'), 'starts in Tailscale mode');

  w.remoteReply = { ok: false, status: 403, json: async () => ({}) };
  $(w, '#customize-open').click();
  await settle();
  assert.equal($(w, '#iphone-remote-setup'), null);
  assert.equal($(w, '#iphone-cert')?.getAttribute('href'), '/conveyor.cer');
  assert.equal($(w, '.notify-iphone-steps')?.querySelectorAll('li').length, 6);
});
