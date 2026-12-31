// SPDX-License-Identifier: Apache-2.0
// jsdom tests for the 2-tab Conveyor Update modal (parts/update-modal.js) and machine-wide
// Conveyor updates / version pin rows in Rules -> All projects (panels/machine.js).
import assert from 'node:assert/strict';
import { full, clone, cases, deliver, next, panel, settle, iso, advance, T0, cssAt } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

const SHA_OLD = 'a'.repeat(40);
const SHA_NEW = 'b'.repeat(40);
const SHA_PREV = 'c'.repeat(40);

function baseCu(overrides = {}) {
  return {
    checkedAt: iso(T0 - 120000),
    install: SHA_OLD.slice(0, 12),
    channel: 'releases',
    current: { version: '1.61.0', commit: SHA_OLD, source: 'install', machineCommit: SHA_OLD, defaultVersion: SHA_OLD },
    latest: {
      version: '1.62.0',
      commit: SHA_NEW,
      publishedAt: iso(T0 - 3600000),
      url: 'https://github.com/example/conveyor/releases/tag/v1.62.0',
      notes: 'Added update modal and pin support.',
    },
    policy: { mode: 'auto', channel: 'releases', when: 'idle', windowUtc: '03:00-05:00', checkMinutes: 30, keepVersions: 3, pin: null },
    pin: null,
    launcher: { state: 'user-managed', path: '$HOME/.local/bin/conveyor' },
    activity: { activeCards: 2, releaseRunning: false, releaseRepo: null },
    projects: [
      { repo: 'acme-web', pinned: false, release: '1.61.0', engineCommit: SHA_OLD },
      { repo: 'payments-core', pinned: true, release: '1.59.0', pluginCommit: 'd'.repeat(40) },
    ],
    host: { name: 'build-linux', version: '1.61.0', commit: SHA_OLD },
    board: { version: '1.61.0', commit: SHA_OLD },
    drift: false,
    ...overrides,
  };
}

function versionsFixture() {
  return {
    running: SHA_OLD,
    previous: SHA_PREV,
    limit: 20,
    versions: [
      { version: '1.62.0', commit: SHA_NEW, local: false, running: false, previous: false, pinned: false, notes: 'Latest release notes' },
      { version: '1.61.0', commit: SHA_OLD, local: true, running: true, previous: false, pinned: false, notes: 'Running build' },
      { version: '1.60.0', commit: SHA_PREV, local: true, running: false, previous: true, pinned: false, notes: 'Previous stable build' },
    ],
  };
}

function mountPage(query, cu, role = 'admin', versions = versionsFixture()) {
  const d = full();
  d.panels.machine.data.conveyorUpdate = cu;
  d.panels.health.data.conveyorUpdate = cu;
  const posts = [];
  const fetches = [];
  const w = v2({
    query,
    before: `window.meReply = { ok: true, status: 200, json: () => Promise.resolve({ user: "tester", role: "${role}" }) };`,
  });
  const origFetch = w.fetch;
  w.fetch = (url, init) => {
    const u = String(url);
    const method = (init?.method || 'GET').toUpperCase();
    fetches.push({ method, url: u });
    if (u === 'api/update/versions') {
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(versions) });
    }
    if (method === 'POST' && u.startsWith('api/update/')) {
      posts.push({ url: u, body: JSON.parse(init.body || '{}') });
      return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve('{"status":"started"}') });
    }
    return origFetch ? origFetch(url, init) : Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };
  deliver(w, d);
  return { w, d, posts, fetches };
}

// Bug it catches: Update modal fails to render both tabs inside CT_OVERLAYS, ignores Escape/backdrop close, or fails to restore focus to opener.
test('Update modal renders both tabs inside CT_OVERLAYS, closes on Escape and backdrop, and restores focus', async () => {
  const { w, fetches } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  const opener = w.document.querySelector('button[data-act="update-whats-new"]');
  assert.ok(opener, 'banner What\'s new opener is present');
  opener.focus();
  opener.click();
  await settle();

  const modal = w.document.getElementById('update-modal');
  const bg = w.document.getElementById('overlay-bg');
  assert.ok(modal && !modal.hidden && !bg.hidden && bg.contains(modal), 'modal mounted inside CT_OVERLAYS #overlay-bg');
  const tabs = Array.from(modal.querySelectorAll('[role="tab"]'));
  assert.deepEqual(tabs.map((b) => b.textContent), ['Overview & Status', 'Versions, Pin & Rollback']);
  assert.equal(tabs[0].getAttribute('aria-selected'), 'true');
  assert.match(modal.textContent, /v1\.61\.0.*v1\.62\.0/);
  assert.match(modal.textContent, /Pinned \(unchanged\)/);
  assert.ok(modal.querySelector('details.upd-notes-details'), 'collapsible release notes rendered');
  assert.ok(modal.querySelector('a[href="https://github.com/example/conveyor/releases/tag/v1.62.0"]'), 'GitHub release link rendered');

  // Switch to Versions tab and confirm fetch of GET api/update/versions.
  tabs[1].click();
  await settle();
  assert.ok(fetches.some((f) => f.method === 'GET' && f.url === 'api/update/versions'), 'fetches api/update/versions on tab open');
  assert.match(modal.textContent, /Local \(instant\)/);
  assert.match(modal.textContent, /GitHub fetch/);

  // Escape closes modal and restores focus to opener.
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
  assert.equal(modal.hidden, true, 'Escape hides modal');
  assert.equal(bg.hidden, true, 'Escape hides overlay backdrop');
  assert.equal(w.document.activeElement, opener, 'focus restored to opener on Escape');

  // Reopen and close via direct backdrop click.
  opener.click();
  await settle();
  assert.equal(modal.hidden, false);
  bg.dispatchEvent(new w.MouseEvent('click', { bubbles: true }));
  assert.equal(modal.hidden, true, 'backdrop click hides modal');
  assert.equal(w.document.activeElement, opener, 'focus restored to opener on backdrop click');
});

// Bug it catches: Overview modal drops stepper, blocked error + Sync Board, Skip action, or Auto-update settings jump.
test('Overview & Status shows stepper while draining, blocked error with Sync Board, Skip, and settings jump', async () => {
  const drainingCu = baseCu({
    worker: { state: 'draining', kind: 'update', step: 3, target: { version: '1.62.0', commit: SHA_NEW }, busyCards: ['#412'] },
  });
  const { w, posts } = mountPage('?tab=overview&view=active', drainingCu, 'admin');
  await settle();
  w.DASH_APP.update.openModal('overview');
  await settle();
  const modal = w.document.getElementById('update-modal');
  assert.equal(modal.querySelectorAll('.upd-step').length, 5, '5-step progress stepper rendered while draining');
  assert.ok(modal.querySelector('.upd-step-dot.active'), 'active step highlighted');
  assert.ok(modal.querySelector('button[data-act="update-cancel"]'), 'Cancel drain button rendered');
  const stepCodes = Array.from(modal.querySelectorAll('.upd-step code')).map((c) => c.textContent);
  ['board-venv', 'pack.sh check', 'hooksmissing', 'relfreeze()', 'conveyor-machine', 'default-version', '~/.local/bin/conveyor', 'conveyor-term', 'servicecheck()'].forEach((tok) => {
    assert.ok(stepCodes.includes(tok), `stepper renders ${tok} as a code span`);
  });
  assert.doesNotMatch(modal.querySelector('.upd-steps').textContent, /`/, 'stepper leaves no raw backticks');

  // Switch to blocked with host/board drift and verify Sync Board.
  const blockedD = full();
  const blockedCu = baseCu({
    drift: true,
    board: { version: '1.60.0', commit: SHA_PREV },
    projects: [{ repo: 'acme-api', pinned: false, refused: { commit: SHA_NEW, reason: 'legacyRunner removed' } }],
  });
  blockedD.panels.machine.data.conveyorUpdate = blockedCu;
  blockedD.panels.health.data.conveyorUpdate = blockedCu;
  next(w, blockedD);
  await settle();
  assert.match(modal.textContent, /legacyRunner removed/);
  const syncBtn = modal.querySelector('button[data-act="update-sync-board"]');
  assert.ok(syncBtn, 'Sync Board button shown on drift');
  syncBtn.click();
  await settle();
  assert.deepEqual(posts[0], { url: 'api/update/apply', body: { scope: 'board-only', target: SHA_OLD, mode: 'now' } });

  // Scheduled state: Skip <ver> posts api/update/skip and Auto-update settings jumps to Rules -> All projects.
  const schedD = full();
  schedD.panels.machine.data.conveyorUpdate = baseCu();
  schedD.panels.health.data.conveyorUpdate = baseCu();
  next(w, schedD);
  w.DASH_APP.update.openModal('overview');
  await settle();
  modal.querySelector('button[data-act="update-skip"]').click();
  await settle();
  assert.deepEqual(posts[1], { url: 'api/update/skip', body: { version: 'v1.62.0' } });

  w.DASH_APP.update.openModal('overview');
  await settle();
  modal.querySelector('button[data-act="update-go-settings"]').click();
  await settle();
  assert.equal(modal.hidden, true, 'modal closes on settings jump');
  assert.match(w.location.search, /tab=rules/, 'navigates to Rules');
  assert.match(w.location.search, /view=projects/, 'navigates to All projects');
});

// Bug it catches: Update now or Rollback now fires on a single click, omits mode: "now", or stays enabled during an active release run.
test('Update now and Rollback now require 2 clicks via ctx.twice() and stay disabled during release runs', async () => {
  const { w, posts } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  w.DASH_APP.update.openModal('overview');
  await settle();
  const modal = w.document.getElementById('update-modal');

  // 2-click Update now on Overview tab.
  const updNow = modal.querySelector('button[data-act="update-apply-now"]');
  assert.equal(updNow.disabled, false);
  updNow.click();
  assert.equal(posts.length, 0, 'first click on Update now only arms');
  assert.equal(updNow.dataset.armed, '', 'Update now marked armed after first click');
  assert.match(updNow.textContent, /Click again/);
  updNow.click();
  await settle();
  assert.deepEqual(posts[0], { url: 'api/update/apply', body: { mode: 'now' } });

  // 2-click Rollback now on Versions tab inline confirmation box.
  w.DASH_APP.update.openModal('versions');
  await settle();
  modal.querySelector(`button[data-act="update-ver-rollback"][data-commit="${SHA_PREV}"]`).click();
  const reasonIn = modal.querySelector('#upd-reason');
  reasonIn.value = 'hook regression';
  reasonIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.match(modal.textContent, /pauses auto-update until unpinned/);
  const rbNow = modal.querySelector('button[data-act="update-confirm-now"]');
  rbNow.click();
  assert.equal(posts.length, 1, 'first click on Rollback now only arms');
  assert.equal(rbNow.dataset.armed, '', 'Rollback now marked armed after first click');
  rbNow.click();
  await settle();
  assert.deepEqual(posts[1], { url: 'api/update/rollback', body: { target: SHA_PREV, mode: 'now', reason: 'hook regression' } });

  // Active release run disables both Update now and Rollback now.
  const busyD = full();
  const busyCu = baseCu({ activity: { activeCards: 1, releaseRunning: true, releaseRepo: 'acme-web' } });
  busyD.panels.machine.data.conveyorUpdate = busyCu;
  busyD.panels.health.data.conveyorUpdate = busyCu;
  next(w, busyD);
  w.DASH_APP.update.openModal('overview');
  await settle();
  assert.equal(modal.querySelector('button[data-act="update-apply-now"]').disabled, true, 'Update now disabled during release run');
  w.DASH_APP.update.openModal('versions');
  await settle();
  modal.querySelector(`button[data-act="update-ver-rollback"][data-commit="${SHA_PREV}"]`).click();
  assert.equal(modal.querySelector('button[data-act="update-confirm-now"]').disabled, true, 'Rollback now disabled during release run');
});

// Bug it catches: Versions tab filter loses focus or fails to filter rows, invalid SHA silently passes, or Pin here skips zero-restart pin.
test('Versions tab filters in place, validates 40-char SHA, and supports zero-restart Pin here', async () => {
  const { w, posts } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  w.DASH_APP.update.openModal('versions');
  await settle();
  const modal = w.document.getElementById('update-modal');

  const filterIn = modal.querySelector('#upd-filter');
  filterIn.focus();
  filterIn.value = '1.60';
  filterIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal(w.document.activeElement, filterIn, 'filter keeps focus while typing');
  const rows = modal.querySelectorAll('.upd-table tbody tr');
  assert.equal(rows.length, 1);
  assert.match(rows[0].textContent, /v1\.60\.0/);
  filterIn.value = '';
  filterIn.dispatchEvent(new w.Event('input', { bubbles: true }));

  // Reject invalid short SHA.
  const shaIn = modal.querySelector('#upd-custom-sha');
  shaIn.value = 'deadbeef';
  shaIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  modal.querySelector('button[data-act="update-pin-sha"]').click();
  assert.match(modal.textContent, /40-character hexadecimal/);
  assert.equal(posts.length, 0);

  // Zero-restart Pin here on running version.
  modal.querySelector(`button[data-act="update-ver-pin-current"][data-commit="${SHA_OLD}"]`).click();
  assert.match(modal.textContent, /without restarting services/);
  modal.querySelector('button[data-act="update-confirm-pin"]').click();
  await settle();
  assert.deepEqual(posts[0], { url: 'api/update/pin', body: { target: SHA_OLD, mode: 'idle', reason: '', version: '1.61.0' } });
});

// Bug it catches: Rules -> All projects fails to save policy/pin/unpin via /api/update/*, lets non-admins edit, or drops quiet-window input/focus on live redraw.
test('Rules -> All projects saves policy and pin for admins, keeps window draft/focus across redraws, and locks controls for members', async () => {
  const { w, d, posts } = mountPage('?tab=rules&view=projects', baseCu(), 'admin');
  await settle();
  const root = () => panel(w, 'machine-all');

  // Switch mode, channel, interval, and restart timing -> quiet window.
  root().querySelector('button[data-act="upd-mode"][data-val="notify"]').click();
  await settle();
  assert.deepEqual(posts.at(-1), { url: 'api/update/policy', body: { mode: 'notify' } });

  root().querySelector('button[data-act="upd-mode"][data-val="auto"]').click();
  await settle();
  root().querySelector('button[data-act="upd-channel"][data-val="main"]').click();
  await settle();
  assert.deepEqual(posts.at(-1), { url: 'api/update/policy', body: { channel: 'main' } });

  root().querySelector('button[data-act="upd-every"][data-val="60"]').click();
  await settle();
  assert.deepEqual(posts.at(-1), { url: 'api/update/policy', body: { checkMinutes: 60 } });

  root().querySelector('button[data-act="upd-when"][data-val="window"]').click();
  await settle();
  assert.deepEqual(posts.at(-1), { url: 'api/update/policy', body: { when: 'window' } });

  // Type quiet window start and trigger a live redraw with updated conveyorUpdate; draft and focus stay intact.
  const startIn = root().querySelector('#upd-win-start');
  // The mock clock is five hours behind UTC. Midnight at the end must survive a start-only edit.
  assert.equal(startIn.value, '10:00 PM', '03:00 UTC starts on the previous evening in the detected zone');
  assert.equal(root().querySelector('#upd-win-end').value, '12:00 AM');
  startIn.focus();
  startIn.value = '04:00';
  startIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  const liveSnap = clone(d);
  liveSnap.panels.machine.data.conveyorUpdate.checkedAt = iso(T0 - 5000);
  next(w, liveSnap);
  await settle();
  const startAfter = root().querySelector('#upd-win-start');
  assert.equal(startAfter.value, '04:00', 'in-progress quiet window start preserved across live redraw');
  assert.equal(w.document.activeElement, startAfter, 'focus preserved on quiet window input across live redraw');
  root().querySelector('button[data-act="upd-win-save"]').click();
  await settle();
  assert.deepEqual(posts.at(-1), { url: 'api/update/policy', body: { windowUtc: '09:00-05:00' } });

  // Pin at current and Unpin & resume.
  root().querySelector('button[data-act="upd-pin-current"]').click();
  await settle();
  assert.deepEqual(posts.at(-1), { url: 'api/update/pin', body: { target: SHA_OLD, version: 'v1.61.0', mode: 'idle', reason: '' } });

  const pinnedSnap = clone(d);
  pinnedSnap.panels.machine.data.conveyorUpdate.pin = { version: 'v1.61.0', commit: SHA_OLD, at: iso(T0), by: 'tester', reason: 'hold' };
  next(w, pinnedSnap);
  await settle();
  root().querySelector('button[data-act="upd-unpin"]').click();
  await settle();
  assert.deepEqual(posts.at(-1), { url: 'api/update/unpin', body: {} });

  // Non-admin member sees disabled controls and read-only note, with no mutating buttons.
  const mem = mountPage('?tab=rules&view=projects', baseCu({ policy: { ...baseCu().policy, when: 'window' } }), 'member');
  await settle();
  const memRoot = panel(mem.w, 'machine-all');
  assert.match(memRoot.textContent, /Read-only: signed in as a member/);
  const modeBtns = Array.from(memRoot.querySelectorAll('button[data-act="upd-mode"]'));
  assert.ok(modeBtns.length === 3 && modeBtns.every((b) => b.disabled), 'policy controls disabled for non-admin');
  assert.equal(memRoot.querySelector('button[data-act="upd-check"]'), null, 'Check now hidden for non-admin');
  assert.equal(memRoot.querySelector('button[data-act="upd-pin-current"]'), null, 'Pin at current hidden for non-admin');
  const changeZone = memRoot.querySelector('.upd-zone .zone-link');
  assert.equal(changeZone.textContent, 'Change in Account & Security');
  changeZone.click();
  await settle();
  assert.ok(mem.w.document.querySelector('#account #acct-tz-select'), 'members can change timezone even when policy is read-only');
  const noteCodes = Array.from(memRoot.querySelectorAll('.board-note code')).map((c) => c.textContent);
  ['conveyor-machine', 'conveyor-term', '~/.local/bin/conveyor'].forEach((tok) => {
    assert.ok(noteCodes.includes(tok), `Conveyor updates note renders ${tok} as a code span`);
  });
});

// Bug it catches (E1): live-feed snapshots rebuilt the open Update modal, closing Release notes, resetting scrollTop, and dropping button focus.
test('Update modal ignores unchanged live snapshots and preserves Release notes, scroll, and focus on updates', async () => {
  const { w, d } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  w.DASH_APP.update.openModal('overview');
  await settle();
  const modal = w.document.getElementById('update-modal');
  const det = modal.querySelector('details.upd-notes-details');
  const body = modal.querySelector('.sheet-body');
  const settings = modal.querySelector('button[data-act="update-go-settings"]');
  det.open = true;
  body.scrollTop = 42;
  settings.focus();

  // Identical live snapshot skips redraw completely.
  next(w, clone(d));
  await settle();
  assert.equal(modal.querySelector('details.upd-notes-details'), det, 'unchanged snapshot keeps same details node');
  assert.equal(det.open, true, 'Release notes stays open on unchanged snapshot');
  assert.equal(modal.querySelector('.sheet-body').scrollTop, 42, 'scroll stays put on unchanged snapshot');
  assert.equal(w.document.activeElement, settings, 'focus stays on button on unchanged snapshot');

  // Changed snapshot redraws with new data while keeping Release notes open, scrollTop, and focus.
  const changed = clone(d);
  changed.panels.machine.data.conveyorUpdate.latest.notes = 'Updated release notes.';
  changed.panels.health.data.conveyorUpdate.latest.notes = 'Updated release notes.';
  next(w, changed);
  await settle();
  assert.match(modal.querySelector('details.upd-notes-details').textContent, /Updated release notes\./, 'changed snapshot redrew modal');
  assert.equal(modal.querySelector('details.upd-notes-details').open, true, 'Release notes stays open on changed snapshot');
  assert.equal(modal.querySelector('.sheet-body').scrollTop, 42, 'scroll preserved on changed snapshot');
  assert.equal(w.document.activeElement, modal.querySelector('button[data-act="update-go-settings"]'), 'focus restored on changed snapshot');
});

// Bug it catches (E2): quick Rollback to <prev> did not appear on the first open of Overview & Status because versions were fetched only on the Versions tab.
test('Overview & Status loads versions on first open for up-to-date admins and shows quick Rollback', async () => {
  const upToDateCu = baseCu({
    latest: {
      version: '1.61.0',
      commit: SHA_OLD,
      publishedAt: iso(T0 - 3600000),
      url: 'https://github.com/example/conveyor/releases/tag/v1.61.0',
      notes: '',
    },
  });
  const { w, fetches } = mountPage('?tab=overview&view=active', upToDateCu, 'admin');
  await settle();
  w.DASH_APP.update.openModal('overview');
  await settle();
  assert.ok(fetches.some((f) => f.method === 'GET' && f.url === 'api/update/versions'), 'fetches api/update/versions when opening Overview up to date');
  const modal = w.document.getElementById('update-modal');
  const rbBtn = modal.querySelector('button[data-act="update-quick-rollback"]');
  assert.ok(rbBtn, 'quick Rollback button shown on first Overview open');
  assert.match(rbBtn.textContent, /Rollback to v1\.60\.0/);
  rbBtn.click();
  await settle();
  assert.equal(modal.querySelector('[role="tab"][aria-selected="true"]').textContent, 'Versions, Pin & Rollback');
  assert.ok(modal.querySelector('.upd-confirm'), 'quick Rollback opens confirmation box on Versions tab');
});

// Bug it catches (self-heals h4e79c9aac794): modalKey() omitted relative time labels (pinAgo, agoOf(publishedAt),
// checkedAgo), so an open modal kept stale "ago" text when identical live snapshots arrived after the clock advanced.
test('Update modal redraws relative ages when clock advances on unchanged snapshots', async () => {
  const pinnedCu = baseCu({
    pin: { version: 'v1.61.0', commit: SHA_OLD, at: iso(T0 - 120000), by: 'tester', reason: 'hold' },
  });
  const { w, d } = mountPage('?tab=overview&view=active', pinnedCu, 'admin');
  await settle();
  w.DASH_APP.update.openModal('overview');
  await settle();
  const modal = w.document.getElementById('update-modal');
  assert.match(modal.querySelector('.upd-pin-banner').textContent, /2 min ago/);
  advance(w, 3600000);
  next(w, clone(d));
  await settle();
  assert.match(modal.querySelector('.upd-pin-banner').textContent, /1 h 02 min ago/, 'pin banner relative time refreshes');
  assert.match(modal.querySelector('.upd-ver-arrow').parentElement.textContent, /Published 2 h 00 min ago/, 'hero published age refreshes');
});

// Bug it catches (#4624 E1): Update buttons (apply-idle, retry, draining apply-now, shell apply-now) sent cached
// cu.latest.commit as target instead of omitting target so self-update apply fetches the newest commit first.
test('Update buttons omit cached latest.commit target on api/update/apply', async () => {
  const { w, posts } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  w.DASH_APP.update.openModal('overview');
  await settle();
  const modal = w.document.getElementById('update-modal');
  modal.querySelector('button[data-act="update-apply-idle"]').click();
  await settle();
  assert.deepEqual(posts[0], { url: 'api/update/apply', body: { mode: 'idle' } });

  // Shell action handler apply-now omits cached target.
  w.DASH_APP.update.act('apply-now', baseCu(), null);
  await settle();
  assert.deepEqual(posts[1], { url: 'api/update/apply', body: { mode: 'now' } });

  // Blocked Retry update button omits cached target.
  const blockedD = full();
  const blockedCu = baseCu({
    worker: { state: 'blocked', kind: 'update', step: 2, target: { version: '1.62.0', commit: SHA_NEW }, error: 'precheck failed' },
  });
  blockedD.panels.machine.data.conveyorUpdate = blockedCu;
  blockedD.panels.health.data.conveyorUpdate = blockedCu;
  next(w, blockedD);
  w.DASH_APP.update.openModal('overview');
  await settle();
  modal.querySelector('button[data-act="update-retry"]').click();
  await settle();
  assert.deepEqual(posts[2], { url: 'api/update/apply', body: { mode: 'idle' } });

  // Draining Update now (2 clicks) omits cached target.
  const drainingD = full();
  const drainingCu = baseCu({
    worker: { state: 'draining', kind: 'update', step: 3, target: { version: '1.62.0', commit: SHA_NEW }, busyCards: ['#412'] },
  });
  drainingD.panels.machine.data.conveyorUpdate = drainingCu;
  drainingD.panels.health.data.conveyorUpdate = drainingCu;
  next(w, drainingD);
  w.DASH_APP.update.openModal('overview');
  await settle();
  const drainNow = modal.querySelector('button[data-act="update-apply-now"]');
  drainNow.click();
  drainNow.click();
  await settle();
  assert.deepEqual(posts[3], { url: 'api/update/apply', body: { mode: 'now' } });
});

// Bug it catches (#4645 slice 1): update actions lacked ACT_FEEDBACK progress/done/failure states, hid queued server replies
// after closing the modal, showed duplicate Checking… / Checking GitHub releases… lines, or closed the modal on refusal.
test('Update actions use ACT_FEEDBACK, keep modal open with reason on failure, and surface queued reply in toast on close', async () => {
  const upToDateCu = baseCu({
    latest: {
      version: '1.61.0',
      commit: SHA_OLD,
      publishedAt: iso(T0 - 3600000),
      url: 'https://github.com/example/conveyor/releases/tag/v1.61.0',
      notes: '',
    },
  });
  const { w } = mountPage('?tab=overview&view=active', upToDateCu, 'admin');
  await settle();
  let resolvePost;
  const calls = [];
  w.fetch = (url, init) => {
    const u = String(url);
    if (u === 'api/update/versions') {
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(versionsFixture()) });
    }
    if ((init?.method || 'GET').toUpperCase() === 'POST' && u.startsWith('api/update/')) {
      calls.push({ url: u, body: JSON.parse(init.body || '{}') });
      return new Promise((res) => { resolvePost = res; });
    }
    return Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };

  // Check now in Update modal shows ring + Checking (no duplicate Checking… or Checking GitHub releases…), then ✓ Checked.
  w.DASH_APP.update.openModal('overview');
  await settle();
  const modal = w.document.getElementById('update-modal');
  const checkBtn = modal.querySelector('button[data-act="update-check"]');
  checkBtn.click();
  assert.ok(checkBtn.classList.contains('is-run'), 'Check now shows active ACT_FEEDBACK ring');
  assert.equal(checkBtn.textContent, 'Checking');
  assert.doesNotMatch(modal.textContent, /Checking…/);
  resolvePost({ ok: true, status: 200, text: () => Promise.resolve('{"message":"GitHub check complete."}') });
  await settle();
  const checkAfter = modal.querySelector('button[data-act="update-check"]');
  assert.ok(checkAfter.classList.contains('is-ok'), 'Check now turns green on success');
  assert.equal(checkAfter.textContent, '✓ Checked');
  assert.equal(modal.hidden, false, 'Check now keeps modal open');

  // Refused rollback keeps modal open with entered reason and shows Try again + reason beside button.
  w.DASH_APP.update.openModal('versions');
  await settle();
  modal.querySelector(`button[data-act="update-ver-rollback"][data-commit="${SHA_PREV}"]`).click();
  const reasonIn = modal.querySelector('#upd-reason');
  reasonIn.value = 'rollback for regression';
  reasonIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  const rbIdle = modal.querySelector('button[data-act="update-confirm-idle"]');
  rbIdle.click();
  assert.ok(rbIdle.classList.contains('is-run'));
  assert.equal(rbIdle.textContent, 'Rolling back');
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"release lock held"}') });
  await settle();
  assert.equal(modal.hidden, false, 'modal stays open on rollback refusal');
  assert.equal(modal.querySelector('#upd-reason').value, 'rollback for regression', 'entered reason is retained');
  const rbRetry = modal.querySelector('button[data-act="update-confirm-idle"]');
  assert.equal(rbRetry.textContent, 'Try again');
  assert.match(modal.querySelector('[role="alert"]').textContent, /release lock held/);

  // Retry succeeds, closes modal, and surfaces queued reply in the shared toast (no double-fire).
  const beforeRetry = calls.length;
  rbRetry.click();
  assert.equal(calls.length, beforeRetry + 1, 'Try again sends exactly one request');
  resolvePost({ ok: true, status: 202, text: () => Promise.resolve('{"message":"Queued for 03:00 UTC."}') });
  await settle();
  assert.equal(modal.hidden, true, 'modal closes on success');
  const toasts = Array.from(w.document.querySelectorAll('#toast-stack .toast.ok'));
  const toast = toasts.at(-1);
  assert.ok(toast, 'shared success toast shown when modal closes');
  assert.match(toast.textContent, /Rollback queued/);
  assert.match(toast.textContent, /Queued for 03:00 UTC\./);
});

// Bug it catches (#4645 slice 1): Pulse popover kept duplicate Checking… and Checking GitHub releases… lines while checking.
test('Pulse popover Check now uses shared feedback without duplicate checking line', async () => {
  const { w } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  let resolveCheck;
  w.fetch = (url, init) => {
    if ((init?.method || 'GET').toUpperCase() === 'POST' && String(url) === 'api/update/check') {
      return new Promise((res) => { resolveCheck = res; });
    }
    return Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };
  w.document.getElementById('pill-pulse').click();
  await settle();
  const pop = w.document.getElementById('pulse-pop');
  const btn = pop.querySelector('button[data-act="update-check"]');
  btn.click();
  await settle();
  const afterBtn = pop.querySelector('button[data-act="update-check"]');
  assert.ok(afterBtn.classList.contains('is-run'), 'Pulse Check now stays in shared running state across redraw');
  assert.equal(afterBtn.textContent, 'Checking');
  assert.doesNotMatch(pop.textContent, /Checking GitHub releases…/);
  resolveCheck({ ok: true, status: 200, text: () => Promise.resolve('{"status":"ok"}') });
  await settle();
  assert.ok(pop.querySelector('button[data-act="update-check"]').classList.contains('is-ok'));
});

// Bug it catches (E2): version row Unpin reused update:modal:unpin from the pin banner, leaving the row button stuck
// in .is-run while painting Try again and .af-why on the banner button.
test('Version row Unpin uses a distinct data-focus from the pin banner Unpin & resume button', async () => {
  const pinnedCu = baseCu({
    pin: { version: 'v1.61.0', commit: SHA_OLD, at: iso(T0 - 60000), by: 'tester', reason: 'hold' },
  });
  const versions = versionsFixture();
  versions.versions = versions.versions.map((v) => (v.commit === SHA_OLD ? { ...v, pinned: true } : v));
  const { w } = mountPage('?tab=overview&view=active', pinnedCu, 'admin', versions);
  await settle();
  let resolvePost;
  w.fetch = (url, init) => {
    const u = String(url);
    if (u === 'api/update/versions') {
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(versions) });
    }
    if ((init?.method || 'GET').toUpperCase() === 'POST' && u === 'api/update/unpin') {
      return new Promise((res) => { resolvePost = res; });
    }
    return Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };
  w.DASH_APP.update.openModal('versions');
  await settle();
  const modal = w.document.getElementById('update-modal');
  const bannerBtn = modal.querySelector('button[data-act="update-unpin"]');
  const rowBtn = modal.querySelector('button[data-act="update-ver-unpin"]');
  assert.ok(bannerBtn && rowBtn, 'both banner and row Unpin buttons render');
  assert.notEqual(bannerBtn.dataset.focus, rowBtn.dataset.focus, 'row Unpin has distinct data-focus');
  rowBtn.click();
  assert.ok(rowBtn.classList.contains('is-run'));
  assert.equal(bannerBtn.classList.contains('is-run'), false);
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"pin lock held"}') });
  await settle();
  assert.equal(rowBtn.classList.contains('is-run'), false, 'row button exits running state on failure');
  assert.equal(rowBtn.textContent, 'Try again');
  assert.match(rowBtn.parentElement.querySelector('[role="alert"]').textContent, /pin lock held/);
  assert.equal(bannerBtn.textContent, 'Unpin & resume', 'banner button stays untouched');
  assert.equal(bannerBtn.parentElement.querySelector('[role="alert"]'), null);
});

// Bug it catches (E3, E5): Update modal allowed Escape/Close/tab-switch while a request ran and kept stale bad/lost
// feedback after Cancel, tab switch, or modal close.
test('Update modal locks close/Escape/tabs while running, unlocks on failure, and clears bad feedback on dismiss', async () => {
  const { w } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  let resolvePost;
  w.fetch = (url, init) => {
    const u = String(url);
    if (u === 'api/update/versions') {
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(versionsFixture()) });
    }
    if ((init?.method || 'GET').toUpperCase() === 'POST' && u.startsWith('api/update/')) {
      return new Promise((res) => { resolvePost = res; });
    }
    return Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };
  w.DASH_APP.update.openModal('versions');
  await settle();
  const modal = w.document.getElementById('update-modal');
  modal.querySelector(`button[data-act="update-ver-rollback"][data-commit="${SHA_PREV}"]`).click();
  const reasonIn = modal.querySelector('#upd-reason');
  reasonIn.value = 'keep me';
  reasonIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  const rbIdle = modal.querySelector('button[data-act="update-confirm-idle"]');
  const rbKey = rbIdle.dataset.focus;
  rbIdle.click();
  assert.equal(modal.getAttribute('aria-busy'), 'true', 'modal marks aria-busy while running');
  assert.ok(Array.from(modal.querySelectorAll('[data-close-overlay]')).every((b) => b.disabled), 'Close buttons disabled while running');
  assert.ok(modal.querySelector('button[data-act="update-pick-cancel"]').disabled, 'Cancel disabled while running');
  assert.ok(Array.from(modal.querySelectorAll('[role="tab"]')).every((b) => b.disabled), 'tabs disabled while running');
  assert.equal(modal.querySelector('#upd-reason').disabled, true, 'reason input disabled while running');
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
  assert.equal(modal.hidden, false, 'Escape does not close modal while running');

  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"release lock held"}') });
  await settle();
  assert.equal(modal.getAttribute('aria-busy'), null, 'aria-busy cleared after failure');
  assert.ok(Array.from(modal.querySelectorAll('[data-close-overlay]')).every((b) => !b.disabled), 'Close buttons re-enabled after failure');
  assert.equal(modal.querySelector('#upd-reason').value, 'keep me', 'entered reason retained on failure');
  modal.querySelector('button[data-act="update-pick-cancel"]').click();
  assert.equal(w.ACT_FEEDBACK.stateOf(rbKey), null, 'confirm Cancel clears failed feedback state');

  // Closing the modal after a failed Overview Skip clears its failed feedback state too.
  modal.querySelectorAll('[role="tab"]')[0].click();
  await settle();
  const skipBtn = modal.querySelector('button[data-act="update-skip"]');
  const skipKey = skipBtn.dataset.focus;
  skipBtn.click();
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"cannot skip"}') });
  await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf(skipKey)?.phase, 'bad');
  modal.querySelector('.sheet-head [data-close-overlay]').click();
  await settle();
  assert.equal(modal.hidden, true);
  assert.equal(w.ACT_FEEDBACK.stateOf(skipKey), null, 'closing modal clears failed feedback state');
});

// Bug it catches (E6): Command Palette update actions had no button, bypassed ACT_FEEDBACK, allowed duplicate posts,
// and dropped res.msg from the completion toast.
test('Command Palette update action runs through ACT_FEEDBACK without a button and shows server message in toast', async () => {
  const drainingCu = baseCu({
    worker: { state: 'draining', kind: 'update', step: 1, target: { version: '1.62.0', commit: SHA_NEW }, error: '' },
  });
  const { w } = mountPage('?tab=overview&view=active', drainingCu, 'admin');
  await settle();
  let resolvePost;
  const posts = [];
  w.fetch = (url, init) => {
    const u = String(url);
    if ((init?.method || 'GET').toUpperCase() === 'POST' && u === 'api/update/cancel') {
      posts.push(u);
      return new Promise((res) => { resolvePost = res; });
    }
    return Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };
  w.DASH_APP.update.act('cancel', drainingCu, null);
  w.DASH_APP.update.act('cancel', drainingCu, null);
  assert.equal(posts.length, 1, 'duplicate palette action blocked while running');
  assert.equal(w.ACT_FEEDBACK.isRunning('update:cancel'), true, 'running state tracked in ACT_FEEDBACK');
  assert.match(w.document.querySelector('#toast-stack .toast.run')?.textContent || '', /Canceling/);
  resolvePost({ ok: true, status: 200, text: () => Promise.resolve('{"status":"cancelled","message":"Canceled drain for v1.62.0"}') });
  await settle();
  const okToast = Array.from(w.document.querySelectorAll('#toast-stack .toast.ok')).at(-1);
  assert.ok(okToast, 'completion toast rendered');
  assert.match(okToast.textContent, /Canceled/);
  assert.match(okToast.textContent, /Canceled drain for v1\.62\.0/);
});

// Bug it catches (E4): alertNode called ACT_FEEDBACK.sync(row) on a detached node before renderAlerts checked keyed(),
// moving IntersectionObserver to a discarded node and spawning a duplicate toast while #alert-strip stayed visible.
test('alertNode does not move IntersectionObserver to a detached row on unchanged redraws', async () => {
  const { w, d } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  const observed = [];
  w.IntersectionObserver = class {
    constructor(cb) { this.cb = cb; }
    observe(target) {
      observed.push(target);
      this.cb([{ isIntersecting: target.isConnected }]);
    }
    disconnect() {}
  };
  let resolvePost;
  w.fetch = (url, init) => {
    if ((init?.method || 'GET').toUpperCase() === 'POST' && String(url) === 'api/update/apply') {
      return new Promise((res) => { resolvePost = res; });
    }
    return Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };
  const liveBtn = w.document.querySelector('#ct-alerts button[data-act="update-apply-idle"]');
  assert.ok(liveBtn, 'alert strip button mounted');
  liveBtn.click();
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"busy"}') });
  await settle();
  const countBefore = observed.length;
  next(w, clone(d));
  await settle();
  assert.equal(observed.length, countBefore, 'unchanged redraw did not re-observe a detached alert node');
  assert.equal(w.document.querySelector('#toast-stack .toast.bad'), null, 'no duplicate toast while alert strip is visible');
});

// Bug it catches (E8): narrow-screen flex-basis rule did not allow .ct-row inside .upd-modal or .pulse-update to wrap.
// jsdom has no layout, so assert the @media rule directly through cssAt().
test('narrow-screen CSS wraps .af-why and .af-sum inside update modal and pulse .ct-row containers', () => {
  for (const width of [390, 660]) {
    const active = cssAt(width);
    assert.match(active, /\.upd-modal\s+\.ct-row,\s*\.pulse-update\s+\.ct-row\s*\{[^}]*flex-wrap:\s*wrap/, `${width}px wraps .ct-row`);
    assert.match(active, /\.upd-modal\s+\.af-why/, `${width}px sets flex-basis for .upd-modal .af-why`);
    assert.match(active, /\.pulse-update\s+\.af-why/, `${width}px sets flex-basis for .pulse-update .af-why`);
  }
  assert.doesNotMatch(cssAt(1280), /\.upd-modal\s+\.ct-row,\s*\.pulse-update\s+\.ct-row\s*\{[^}]*flex-wrap:\s*wrap/, '1280px keeps nowrap .ct-row');
});

// Bug it catches (E12): startUpdateFb passed onRetry: null, so Try again did nothing on 2-click (armTwice/app.twice)
// Update now and Rollback now buttons after HTTP 409 because twice() ignores clicks while dataset.afRetry is set.
test('Try again retries 2-click Update now and Rollback now after HTTP 409 without double-fire', async () => {
  const { w } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  let resolvePost;
  const calls = [];
  w.fetch = (url, init) => {
    const u = String(url);
    if (u === 'api/update/versions') {
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(versionsFixture()) });
    }
    if ((init?.method || 'GET').toUpperCase() === 'POST' && u.startsWith('api/update/')) {
      calls.push({ url: u, body: JSON.parse(init.body || '{}') });
      return new Promise((res) => { resolvePost = res; });
    }
    return Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };

  // Overview 2-click Update now.
  w.DASH_APP.update.openModal('overview');
  await settle();
  const modal = w.document.getElementById('update-modal');
  const updNow = modal.querySelector('button[data-act="update-apply-now"]');
  updNow.click();
  updNow.click();
  assert.equal(calls.length, 1);
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"busy"}') });
  await settle();
  const updRetry = modal.querySelector('button[data-act="update-apply-now"]');
  assert.equal(updRetry.textContent, 'Try again');
  updRetry.click();
  assert.equal(calls.length, 2, 'Try again on Update now sends exactly one retry');
  assert.deepEqual(calls[1], { url: 'api/update/apply', body: { mode: 'now' } });
  resolvePost({ ok: true, status: 200, text: () => Promise.resolve('{"message":"Restarting"}') });
  await settle();
  assert.equal(modal.hidden, true, 'modal closes when Update now retry succeeds');

  // Versions tab 2-click Rollback now with edited reason before retry.
  w.DASH_APP.update.openModal('versions');
  await settle();
  modal.querySelector(`button[data-act="update-ver-rollback"][data-commit="${SHA_PREV}"]`).click();
  const reasonIn = modal.querySelector('#upd-reason');
  reasonIn.value = 'first reason';
  reasonIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  const rbNow = modal.querySelector('button[data-act="update-confirm-now"]');
  rbNow.click();
  rbNow.click();
  assert.equal(calls.length, 3);
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"lock held"}') });
  await settle();
  const rbReasonAfter = modal.querySelector('#upd-reason');
  rbReasonAfter.value = 'edited reason';
  rbReasonAfter.dispatchEvent(new w.Event('input', { bubbles: true }));
  const rbRetry = modal.querySelector('button[data-act="update-confirm-now"]');
  assert.equal(rbRetry.textContent, 'Try again');
  rbRetry.click();
  assert.equal(calls.length, 4, 'Try again on Rollback now sends exactly one retry');
  assert.deepEqual(calls[3], { url: 'api/update/rollback', body: { target: SHA_PREV, mode: 'now', reason: 'edited reason' } });
  resolvePost({ ok: true, status: 200, text: () => Promise.resolve('{"message":"Rolling back"}') });
  await settle();
  assert.equal(modal.hidden, true, 'modal closes when Rollback now retry succeeds');
});

// Bug it catches (F1): renderAlerts called ACT_FEEDBACK.sync(box) before unhiding #alert-strip, causing
// phase === 'ok' to see isShown(btn) === false and prematurely set toastDoneShown = true.
test('renderAlerts calls ACT_FEEDBACK.sync once after unhiding #alert-strip', async () => {
  const upToDate = baseCu({ latest: { ...baseCu().latest, version: '1.61.0', commit: SHA_OLD } });
  const { w } = mountPage('?tab=overview&view=active', upToDate, 'admin');
  await settle();
  const strip = w.document.getElementById('alert-strip');
  assert.equal(strip.hidden, true, 'strip starts hidden when up to date');
  const key = 'update:alert:apply-idle';
  const fb = w.ACT_FEEDBACK.start({ key, focus: key, done: 'Update queued', dest: w.document.documentElement.dataset.ctDest || '' });
  fb.ok({ doneText: 'Update queued' });
  const st = w.ACT_FEEDBACK.stateOf(key);
  st.toastDoneShown = false;
  w.document.querySelectorAll('#toast-stack .toast').forEach((n) => n.remove());
  const calls = [];
  const box = w.document.getElementById('ct-alerts');
  const origSync = w.ACT_FEEDBACK.sync;
  w.ACT_FEEDBACK.sync = function (root) {
    if (root === box) {
      if (calls.length === 0) {
        st.toastDoneShown = false;
        w.document.querySelectorAll('#toast-stack .toast').forEach((n) => n.remove());
      }
      calls.push({ stripHidden: strip.hidden });
    }
    return origSync.call(this, root);
  };
  try {
    const snap = full();
    snap.panels.machine.data.conveyorUpdate = baseCu();
    snap.panels.health.data.conveyorUpdate = baseCu();
    next(w, snap);
    await settle();
    assert.equal(calls.length, 1, 'ACT_FEEDBACK.sync runs once per replacement');
    assert.equal(calls[0].stripHidden, false, '#alert-strip is unhidden before sync runs');
    assert.equal(st.toastDoneShown, false, 'ok feedback does not set toastDoneShown prematurely');
    assert.equal(w.document.querySelectorAll('#toast-stack .toast.ok').length, 0);
  } finally {
    w.ACT_FEEDBACK.sync = origSync;
    w.ACT_FEEDBACK.clear(key);
  }
});

// Bug it catches (F2): switching version/PIN targets or quick-rolling back from Overview unmounted failed
// buttons before clearing bad/lost feedback, spawning persistent error toasts that closing never cleared.
test('Update modal clears bad feedback before switching targets, quick-rolling back, or closing orphaned keys', async () => {
  const { w } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  let resolvePost;
  w.fetch = (url, init) => {
    const u = String(url);
    if (u === 'api/update/versions') return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(versionsFixture()) });
    if ((init?.method || 'GET').toUpperCase() === 'POST' && u.startsWith('api/update/')) {
      return new Promise((res) => { resolvePost = res; });
    }
    return Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };
  const badToasts = () => w.document.querySelectorAll('#toast-stack .toast.bad').length;

  // Versions: fail Rollback on SHA_PREV, then pick SHA_NEW without clicking Cancel.
  w.DASH_APP.update.openModal('versions');
  await settle();
  const modal = w.document.getElementById('update-modal');
  modal.querySelector(`button[data-act="update-ver-rollback"][data-commit="${SHA_PREV}"]`).click();
  const rbPrev = modal.querySelector('button[data-act="update-confirm-idle"]');
  const rbPrevKey = rbPrev.dataset.focus;
  rbPrev.click();
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"lock held"}') });
  await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf(rbPrevKey)?.phase, 'bad');
  modal.querySelector(`[data-commit="${SHA_NEW}"]`).click();
  assert.equal(w.ACT_FEEDBACK.stateOf(rbPrevKey), null, 'switching version clears prior bad feedback');
  assert.equal(badToasts(), 0, 'no orphaned error toast after switching version');

  // Versions: fail Switch & pin on SHA_NEW, then click Pin at current, fail it, then Pin SHA.
  const swNew = modal.querySelector('button[data-act="update-confirm-idle"]');
  const swNewKey = swNew.dataset.focus;
  swNew.click();
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"lock held"}') });
  await settle();
  modal.querySelector('button[data-act="update-pin-current"]').click();
  assert.equal(w.ACT_FEEDBACK.stateOf(swNewKey), null, 'Pin at current clears prior bad feedback');
  assert.equal(badToasts(), 0);
  const pinCur = modal.querySelector('button[data-act="update-confirm-pin"]');
  const pinCurKey = pinCur.dataset.focus;
  pinCur.click();
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"lock held"}') });
  await settle();
  const shaIn = modal.querySelector('#upd-custom-sha');
  shaIn.value = SHA_PREV;
  shaIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  modal.querySelector('button[data-act="update-pin-sha"]').click();
  assert.equal(w.ACT_FEEDBACK.stateOf(pinCurKey), null, 'Pin SHA clears prior bad feedback');
  assert.equal(badToasts(), 0);
  modal.querySelector('.sheet-head [data-close-overlay]').click();
  await settle();

  // Overview: fail Check now, then click Rollback to <prev>.
  const upToDate = full();
  const upToDateCu = baseCu({ latest: { ...baseCu().latest, version: '1.61.0', commit: SHA_OLD } });
  upToDate.panels.machine.data.conveyorUpdate = upToDateCu;
  upToDate.panels.health.data.conveyorUpdate = upToDateCu;
  next(w, upToDate);
  w.DASH_APP.update.openModal('overview');
  await settle();
  modal.querySelector('button[data-act="update-check"]').click();
  resolvePost({ ok: false, status: 502, text: () => Promise.resolve('{"error":"host unreachable"}') });
  await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf('update:modal:check')?.phase, 'bad');
  modal.querySelector('button[data-act="update-quick-rollback"]').click();
  await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf('update:modal:check'), null, 'quick rollback clears Overview Check now bad feedback');
  assert.equal(badToasts(), 0, 'no orphaned error toast after quick rollback');

  // Orphaned unmounted key: fail Check now, live snapshot switches Overview to Update available, then close modal.
  modal.querySelectorAll('[role="tab"]')[0].click();
  await settle();
  modal.querySelector('button[data-act="update-check"]').click();
  resolvePost({ ok: false, status: 502, text: () => Promise.resolve('{"error":"host unreachable"}') });
  await settle();
  const withUpdate = full();
  withUpdate.panels.machine.data.conveyorUpdate = baseCu();
  withUpdate.panels.health.data.conveyorUpdate = baseCu();
  next(w, withUpdate);
  await settle();
  assert.equal(modal.querySelector('button[data-act="update-check"]'), null, 'Check now unmounted by live snapshot');
  modal.querySelector('.sheet-head [data-close-overlay]').click();
  await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf('update:modal:check'), null, 'closing modal clears already-unmounted modal key');
  assert.equal(badToasts(), 0, 'closing modal removes orphaned error toast');
});

// Bug it catches (F3, E1): syncBusy left Auto-update settings, version-pick buttons, quick Rollback, and #upd-filter
// enabled while a modal update request ran, allowing close mid-flight or wiping ctx.pending and #upd-reason.
test('syncBusy disables settings, version-pick, Pin SHA, #upd-filter, and quick Rollback while requests are pending', async () => {
  const { w } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  let resolvePost;
  w.fetch = (url, init) => {
    const u = String(url);
    if (u === 'api/update/versions') return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(versionsFixture()) });
    if ((init?.method || 'GET').toUpperCase() === 'POST' && u.startsWith('api/update/')) {
      return new Promise((res) => { resolvePost = res; });
    }
    return Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };
  w.DASH_APP.update.openModal('versions');
  await settle();
  const modal = w.document.getElementById('update-modal');
  modal.querySelector(`button[data-act="update-ver-rollback"][data-commit="${SHA_PREV}"]`).click();
  const reasonIn = modal.querySelector('#upd-reason');
  reasonIn.value = 'keep reason';
  reasonIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  modal.querySelector('button[data-act="update-confirm-idle"]').click();
  assert.equal(modal.getAttribute('aria-busy'), 'true');
  const verLocked = Array.from(modal.querySelectorAll(
    '[data-act="update-go-settings"], [data-act^="update-ver-"], [data-act="update-pin-current"], [data-act="update-pin-sha"], #upd-filter',
  ));
  assert.ok(verLocked.length >= 5, 'settings, version-pick, and filter controls present');
  assert.ok(verLocked.every((b) => b.disabled), 'settings, version-pick, Pin at current, Pin SHA, and #upd-filter disabled while pending');
  const filterIn = modal.querySelector('#upd-filter');
  filterIn.value = '1.62.0';
  filterIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.ok(modal.querySelector(`[data-commit="${SHA_PREV}"]`), 'synthetic filter input while busy does not rebuild version rows');
  modal.querySelector('[data-act="update-go-settings"]').click();
  modal.querySelector(`[data-commit="${SHA_NEW}"]`).click();
  assert.equal(modal.hidden, false, 'settings click cannot close modal while pending');
  assert.equal(modal.getAttribute('aria-busy'), 'true', 'aria-busy stays set');
  assert.equal(modal.querySelector('#upd-reason').value, 'keep reason', 'reason preserved while pending');
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"busy"}') });
  await settle();
  assert.ok(Array.from(modal.querySelectorAll(
    '[data-act="update-go-settings"], [data-act^="update-ver-"], [data-act="update-pin-current"], [data-act="update-pin-sha"], #upd-filter',
  )).every((b) => !b.disabled), 'controls re-enabled after failure');

  // Overview quick Rollback disabled while Check now is pending.
  const upToDate = full();
  const upToDateCu = baseCu({ latest: { ...baseCu().latest, version: '1.61.0', commit: SHA_OLD } });
  upToDate.panels.machine.data.conveyorUpdate = upToDateCu;
  upToDate.panels.health.data.conveyorUpdate = upToDateCu;
  next(w, upToDate);
  w.DASH_APP.update.openModal('overview');
  await settle();
  modal.querySelector('button[data-act="update-check"]').click();
  assert.equal(modal.querySelector('[data-act="update-quick-rollback"]').disabled, true, 'quick Rollback disabled while Check now runs');
  assert.equal(modal.querySelector('[data-act="update-go-settings"]').disabled, true, 'settings disabled while Check now runs');
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"busy"}') });
  await settle();
  assert.equal(modal.querySelector('[data-act="update-quick-rollback"]').disabled, false, 'quick Rollback re-enabled after failure');
});

// Bug it catches (F4): retrying a 2-click update action after a live modal redraw passed a detached spec.btn,
// causing startUpdateFb to skip ctx.modal.syncBusy() and leave Escape/Close enabled while the retry POST ran.
test('Retrying Update now after a live modal redraw still calls syncBusy and blocks Escape and Close', async () => {
  const { w, d } = mountPage('?tab=overview&view=active', baseCu(), 'admin');
  await settle();
  let resolvePost;
  const calls = [];
  w.fetch = (url, init) => {
    const u = String(url);
    if ((init?.method || 'GET').toUpperCase() === 'POST' && u.startsWith('api/update/')) {
      calls.push({ url: u, body: JSON.parse(init.body || '{}') });
      return new Promise((res) => { resolvePost = res; });
    }
    return Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };
  w.DASH_APP.update.openModal('overview');
  await settle();
  const modal = w.document.getElementById('update-modal');
  const updNow = modal.querySelector('button[data-act="update-apply-now"]');
  updNow.click();
  updNow.click();
  assert.equal(calls.length, 1);
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"busy"}') });
  await settle();
  const firstRetry = modal.querySelector('button[data-act="update-apply-now"]');
  assert.equal(firstRetry.textContent, 'Try again');

  // Live snapshot redraws modal and detaches the button held by onRetry closure.
  const snap = clone(d);
  snap.panels.machine.data.conveyorUpdate.checkedAt = iso(T0 - 5000);
  snap.panels.health.data.conveyorUpdate.checkedAt = iso(T0 - 5000);
  next(w, snap);
  await settle();
  const liveRetry = modal.querySelector('button[data-act="update-apply-now"]');
  assert.notEqual(liveRetry, firstRetry, 'live redraw replaced Update now button');
  liveRetry.click();
  assert.equal(calls.length, 2, 'retry sent POST');
  assert.ok(liveRetry.classList.contains('is-run'), 'live replacement button shows running state');
  assert.equal(modal.getAttribute('aria-busy'), 'true', 'modal locked with aria-busy during retry after redraw');
  assert.ok(Array.from(modal.querySelectorAll('[data-close-overlay]')).every((b) => b.disabled), 'Close disabled during retry');
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
  assert.equal(modal.hidden, false, 'Escape cannot dismiss modal during retry');
  resolvePost({ ok: false, status: 409, text: () => Promise.resolve('{"error":"still busy"}') });
  await settle();
  assert.equal(modal.getAttribute('aria-busy'), null, 'aria-busy cleared after retry failure');
  assert.ok(Array.from(modal.querySelectorAll('[data-close-overlay]')).every((b) => !b.disabled), 'Close re-enabled after retry failure');
});

// Bug it catches (E1, E2): syncBusy re-enabled completed button[data-act="update-ver-unpin"].is-ok when reopening
// Versions before refresh removed cu.pin (allowing a duplicate POST api/update/unpin), and filtering did not sync
// ACT_FEEDBACK onto rebuilt tbody rows or lock #upd-filter while row Unpin was running.
test('Version row Unpin stays disabled in is-ok across reopen and filtering, and #upd-filter locks while running', async () => {
  const pinnedCu = baseCu({
    pin: { version: 'v1.61.0', commit: SHA_OLD, at: iso(T0 - 60000), by: 'tester', reason: 'hold' },
  });
  const versions = versionsFixture();
  versions.versions = versions.versions.map((v) => (v.commit === SHA_OLD ? { ...v, pinned: true } : v));
  const { w } = mountPage('?tab=overview&view=active', pinnedCu, 'admin', versions);
  await settle();
  let resolvePost;
  const posts = [];
  w.fetch = (url, init) => {
    const u = String(url);
    if (u === 'api/update/versions') {
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(versions) });
    }
    if ((init?.method || 'GET').toUpperCase() === 'POST' && u === 'api/update/unpin') {
      posts.push(u);
      return new Promise((res) => { resolvePost = res; });
    }
    return Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };
  w.DASH_APP.update.openModal('versions');
  await settle();
  const modal = w.document.getElementById('update-modal');
  const rowBtn = modal.querySelector('button[data-act="update-ver-unpin"]');
  const unpinKey = rowBtn.dataset.focus;
  try {
    rowBtn.click();
    assert.equal(posts.length, 1, 'initial Unpin sent one POST');
    assert.equal(modal.querySelector('#upd-filter').disabled, true, '#upd-filter disabled while row Unpin runs');
    const filterBusy = modal.querySelector('#upd-filter');
    filterBusy.value = '1.62.0';
    filterBusy.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.ok(modal.querySelector('button[data-act="update-ver-unpin"].is-run'), 'running row Unpin not detached by synthetic filter input');

    resolvePost({ ok: true, status: 200, text: () => Promise.resolve('{"message":"Unpinned"}') });
    await settle();
    assert.equal(modal.hidden, true, 'modal closes on Unpin success');

    // Reopen before app.refresh() removes cu.pin; ACT_FEEDBACK still holds phase === 'ok' for OK_MS.
    w.DASH_APP.update.openModal('versions');
    await settle();
    const reopenedBtn = modal.querySelector('button[data-act="update-ver-unpin"]');
    assert.ok(reopenedBtn, 'row Unpin still rendered while cu.pin is stale');
    assert.ok(reopenedBtn.classList.contains('is-ok'), 'row Unpin keeps is-ok state on reopen');
    assert.equal(reopenedBtn.textContent, '✓ Unpinned');
    assert.equal(reopenedBtn.disabled, true, 'syncBusy does not re-enable completed is-ok row Unpin');
    reopenedBtn.click();
    assert.equal(posts.length, 1, 'clicking completed row Unpin does not send duplicate POST');

    // Rebuilding tbody via #upd-filter preserves is-ok disabled state on row Unpin.
    const filterIn = modal.querySelector('#upd-filter');
    filterIn.value = '1.61.0';
    filterIn.dispatchEvent(new w.Event('input', { bubbles: true }));
    const filteredBtn = modal.querySelector('button[data-act="update-ver-unpin"]');
    assert.ok(filteredBtn && filteredBtn !== reopenedBtn, 'filter rebuilt row Unpin button');
    assert.ok(filteredBtn.classList.contains('is-ok'), 'filtered row Unpin retains is-ok state');
    assert.equal(filteredBtn.disabled, true, 'filtered row Unpin remains disabled');
    filteredBtn.click();
    assert.equal(posts.length, 1, 'clicking filtered completed row Unpin does not send duplicate POST');
  } finally {
    w.ACT_FEEDBACK.clear(unpinKey);
  }
});
