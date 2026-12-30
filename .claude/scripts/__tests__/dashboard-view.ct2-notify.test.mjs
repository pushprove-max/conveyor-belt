// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Board-wide opt-in notifications, Preferences UI, Web Audio chime, background evaluation, and click navigation.
import assert from 'node:assert/strict';
import { cases, full, clone, deliver, installNotifyStub, settle, tick } from './dashboard-view.helpers.mjs';
import { v2, live, snap, $ } from './dashboard-view.ct2-helpers.mjs';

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

test('existing browser opt-in stays quiet until Agent waiting for input is enabled and Open targets the session', async () => {
  const { w, alerts, poll } = await terminalBoard('working', undefined, 'default');
  await poll('waiting');
  assert.equal($(w, '#toast-stack').children.length, 0);
  assert.equal(alerts.created.length, 0);
  $(w, '#customize-open').click();
  const toggle = $(w, '#notify-terminal');
  assert.equal(toggle.parentNode.textContent, 'Agent waiting for input');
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
