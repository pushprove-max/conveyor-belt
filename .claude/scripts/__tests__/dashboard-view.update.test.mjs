// SPDX-License-Identifier: Apache-2.0
// jsdom tests for the 2-tab Conveyor Update modal (parts/update-modal.js) and machine-wide
// Conveyor updates / version pin rows in Rules -> All projects (panels/machine.js).
import assert from 'node:assert/strict';
import { full, clone, cases, deliver, next, panel, settle, iso, advance, T0 } from './dashboard-view.helpers.mjs';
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
