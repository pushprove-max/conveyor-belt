// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Board-wide opt-in notifications, Preferences UI, Web Audio chime, background evaluation, and click navigation.
import assert from 'node:assert/strict';
import { cases, full, clone, settle } from './dashboard-view.helpers.mjs';
import { v2, live, snap, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

function installNotifyStub(w, permission = 'default', onRequest = null) {
  const created = [];
  let requested = 0;
  function FakeNotification(title, opts) {
    this.title = title;
    this.opts = opts;
    this.closed = false;
    this.onclick = null;
    this.close = () => { this.closed = true; };
    created.push(this);
  }
  FakeNotification.permission = permission;
  FakeNotification.requestPermission = () => {
    requested += 1;
    if (onRequest) return onRequest(FakeNotification);
    FakeNotification.permission = 'granted';
    return Promise.resolve('granted');
  };
  w.Notification = FakeNotification;
  return { created, requested: () => requested, ctor: FakeNotification };
}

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
  assert.deepEqual(saved.notify, { enabled: true, sound: true, events: { needs: true, suite: true, idle: true } });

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
