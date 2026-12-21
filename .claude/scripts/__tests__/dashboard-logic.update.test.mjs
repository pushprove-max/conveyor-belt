// SPDX-License-Identifier: Apache-2.0
// Pure unit tests for Conveyor update rules (parts/update-rules.js, window.UPDATE_RULES).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/update-rules.js', import.meta.url), 'utf8');
const ctx = { window: {} };
vm.runInNewContext(src, ctx);
const R = ctx.window.UPDATE_RULES;
const plain = (x) => JSON.parse(JSON.stringify(x));

const SHA_OLD = 'a'.repeat(40);
const SHA_NEW = 'b'.repeat(40);
const SHA_PIN = 'c'.repeat(40);
const ADMIN = { user: 'owner', role: 'admin' };
const MEMBER = { user: 'viewer', role: 'member' };

const baseCu = (overrides = {}) => ({
  checkedAt: '2026-12-20T12:00:00Z',
  install: SHA_OLD.slice(0, 12),
  channel: 'releases',
  current: { version: '1.61.0', commit: SHA_OLD, source: 'install', machineCommit: SHA_OLD, defaultVersion: SHA_OLD },
  latest: { version: '1.62.0', commit: SHA_NEW, publishedAt: '2026-12-20T10:00:00Z', url: 'https://example.com/v1.62.0', notes: 'Notes' },
  policy: { mode: 'auto', channel: 'releases', when: 'idle', windowUtc: '03:00-05:00', checkMinutes: 30, keepVersions: 3, pin: null },
  pin: null,
  launcher: { path: '$HOME/.local/bin/conveyor', state: 'user-managed', target: null },
  activity: { activeCards: 2, releaseRunning: false, releaseRepo: null },
  projects: [],
  worker: null,
  error: null,
  autoApplied: false,
  autoSkipReason: null,
  backoffUntil: null,
  skipped: null,
  drift: false,
  host: { name: 'build-linux', version: '1.61.0', commit: SHA_OLD },
  board: { version: '1.61.0', commit: SHA_OLD },
  ...overrides,
});

// Bug it catches: mode=auto suppressing the update banner on detection, or failing to render idle-drain vs quiet-window timing and skip guards.
test('auto mode shows immediate banner with idle-drain or windowUtc timing and honors skipped/snoozed', () => {
  const idleCu = baseCu();
  const bIdle = plain(R.bannerOf(idleCu, { me: ADMIN }));
  assert.equal(bIdle.visible, true);
  assert.equal(bIdle.state, 'scheduled');
  assert.equal(bIdle.tone, 'info');
  assert.equal(bIdle.chipLabel, 'Auto-update scheduled');
  assert.match(bIdle.text, /`v1\.62\.0`.*`v1\.61\.0`.*Stable releases/);
  assert.match(bIdle.text, /drain 2 running cards/);
  assert.deepEqual(bIdle.actions.map((a) => a.id), ['whats-new', 'apply-idle', 'hide']);
  assert.equal(bIdle.actions[1].label, 'Drain & update');

  const emptyBelt = plain(R.bannerOf(baseCu({ activity: { activeCards: 0, releaseRunning: false, releaseRepo: null } }), { me: ADMIN }));
  assert.match(emptyBelt.text, /belt is idle/);
  assert.equal(emptyBelt.actions[1].label, 'Update now');

  const winCu = baseCu({ policy: { mode: 'auto', channel: 'releases', when: 'window', windowUtc: '03:00-05:00', pin: null } });
  const bWin = plain(R.bannerOf(winCu, { me: ADMIN }));
  assert.equal(bWin.visible, true);
  assert.match(bWin.text, /`03:00-05:00 UTC`/);

  assert.equal(R.bannerOf(baseCu({ skipped: 'v1.62.0' }), { me: ADMIN }).visible, false);
  assert.equal(R.bannerOf(baseCu({ skipped: SHA_NEW }), { me: ADMIN }).visible, false);
  assert.equal(R.bannerOf(baseCu(), { me: ADMIN, snoozedVer: 'v1.62.0' }).visible, false);
  assert.equal(R.bannerOf(baseCu({ latest: { version: '1.61.0', commit: SHA_OLD } }), { me: ADMIN }).visible, false);
  assert.equal(R.bannerOf(null, { me: ADMIN }).visible, false);
});

// Bug it catches: notify mode claiming auto-update or off mode still showing passive update banners while hiding active worker states.
test('notify shows manual banner, off hides passive banner, and active states override off', () => {
  const notifyCu = baseCu({ policy: { mode: 'notify', channel: 'main', when: 'idle', windowUtc: '03:00-05:00', pin: null } });
  const bNotify = plain(R.bannerOf(notifyCu, { me: ADMIN }));
  assert.equal(bNotify.visible, true);
  assert.equal(bNotify.state, 'available');
  assert.equal(bNotify.chipLabel, 'Update available');
  assert.match(bNotify.text, /Main/);
  assert.match(bNotify.text, /Manual update required/);

  const offCu = baseCu({ policy: { mode: 'off', channel: 'releases', when: 'idle', windowUtc: '03:00-05:00', pin: null } });
  assert.equal(R.bannerOf(offCu, { me: ADMIN }).visible, false);
  assert.equal(R.stateOf(offCu), 'off');
  assert.equal(R.pulsePipOf(offCu), null);

  // An active worker running under mode=off still surfaces its banner.
  const offDraining = baseCu({
    policy: { mode: 'off', channel: 'releases', when: 'idle', windowUtc: '03:00-05:00', pin: null },
    worker: { state: 'draining', kind: 'update', step: 3, target: { version: '1.62.0', commit: SHA_NEW }, busyCards: ['#412'], completedAt: null },
  });
  assert.equal(R.bannerOf(offDraining, { me: ADMIN }).visible, true);
  assert.equal(R.stateOf(offDraining), 'draining');
});

// Bug it catches: draining, applying, or blocked states getting suppressed by skipped tags or failing to disable Update now during release runs.
test('draining, applying, and blocked banners stay visible even when skipped and reflect worker state', () => {
  const drainingCu = baseCu({
    skipped: 'v1.62.0',
    activity: { activeCards: 2, releaseRunning: true, releaseRepo: 'acme-web' },
    worker: { state: 'draining', kind: 'rollback', step: 3, target: { version: '1.60.0', commit: SHA_PIN }, busyCards: ['#412', '#419'], completedAt: null },
  });
  const bDrain = plain(R.bannerOf(drainingCu, { me: ADMIN }));
  assert.equal(bDrain.visible, true);
  assert.equal(bDrain.state, 'draining');
  assert.equal(bDrain.chipLabel, 'Rolling back to v1.60.0');
  assert.match(bDrain.text, /release run/);
  const nowBtn = bDrain.actions.find((a) => a.id === 'apply-now');
  assert.equal(nowBtn.label, 'Rollback now');
  assert.equal(nowBtn.disabled, true);

  const drainCards = plain(R.bannerOf(baseCu({
    activity: { activeCards: 2, releaseRunning: false, releaseRepo: null },
    worker: { state: 'draining', kind: 'update', step: 3, target: { version: '1.62.0', commit: SHA_NEW }, busyCards: ['#412', '#419'], completedAt: null },
  }), { me: ADMIN }));
  assert.match(drainCards.text, /`#412`, `#419`/);
  assert.equal(drainCards.actions.find((a) => a.id === 'apply-now').disabled, false);

  const applyingCu = baseCu({
    skipped: 'v1.62.0',
    worker: { state: 'applying', kind: 'update', step: 4, target: { version: '1.62.0', commit: SHA_NEW }, busyCards: [], completedAt: null },
  });
  const bApply = plain(R.bannerOf(applyingCu, { me: ADMIN }));
  assert.equal(bApply.visible, true);
  assert.equal(bApply.spinner, true);
  assert.match(bApply.text, /Step 4 of 5:.*`conveyor-machine`.*`~\/\.local\/bin\/conveyor`/);
  assert.deepEqual(bApply.actions.map((a) => a.id), ['progress']);

  const refusedCu = baseCu({
    skipped: 'v1.62.0',
    projects: [{ repo: 'acme-api', refused: { commit: SHA_NEW, reason: 'pack check failed' } }],
    board: { version: '1.60.0', commit: SHA_PIN },
    drift: true,
  });
  const bBlocked = plain(R.bannerOf(refusedCu, { me: ADMIN }));
  assert.equal(bBlocked.visible, true);
  assert.equal(bBlocked.state, 'blocked');
  assert.equal(bBlocked.tone, 'bad');
  assert.match(bBlocked.text, /`v1\.62\.0`.*`acme-api`.*`v1\.61\.0`.*`v1\.60\.0`/);
  assert.deepEqual(bBlocked.actions.map((a) => a.id), ['details', 'sync-board', 'retry']);
});

// Bug it catches: pinned state losing its purple badge/chip, hiding behind skipped update tags, or ignoring available newer releases.
test('pinned state shows purple banner and pip even when skipped and reports available release', () => {
  const pinnedCu = baseCu({
    skipped: 'v1.62.0',
    pin: { version: '1.60.0', commit: SHA_PIN, at: '2026-12-20T11:00:00Z', by: 'owner', reason: 'Testing hook' },
  });
  const bPin = plain(R.bannerOf(pinnedCu, { me: ADMIN }));
  assert.equal(bPin.visible, true);
  assert.equal(bPin.state, 'pinned');
  assert.equal(bPin.chipTone, 'purple');
  assert.equal(bPin.chipLabel, 'Pinned at v1.60.0');
  assert.match(bPin.text, /`ccccccc`/);
  assert.match(bPin.text, /`v1\.62\.0` is available/);
  assert.match(bPin.text, /Testing hook/);
  assert.deepEqual(bPin.actions.map((a) => a.id), ['versions', 'unpin', 'hide']);

  const pip = plain(R.pulsePipOf(pinnedCu));
  assert.deepEqual(pip, { label: 'Pinned v1.60.0', tone: 'purple', spinner: false, dotTone: null });

  assert.equal(R.bannerOf(pinnedCu, { me: ADMIN, snoozedVer: `pin:${SHA_PIN}` }).visible, false);
});

// Bug it catches: non-admin members or missing /me data receiving mutating update buttons in banner or Machine Pulse.
test('isAdmin fails closed and strips all mutating actions for non-admin members', () => {
  assert.equal(R.isAdmin(ADMIN), true);
  assert.equal(R.isAdmin(MEMBER), false);
  assert.equal(R.isAdmin(null), false);
  assert.equal(R.isAdmin(undefined), false);
  assert.equal(R.isAdmin({ user: 'x' }), false);
  assert.equal(R.isAdmin('admin'), false);

  const states = [
    baseCu(),
    baseCu({ policy: { mode: 'notify', channel: 'releases', when: 'idle', windowUtc: '03:00-05:00', pin: null } }),
    baseCu({ worker: { state: 'draining', kind: 'update', step: 3, target: { version: '1.62.0', commit: SHA_NEW }, busyCards: ['#1'], completedAt: null } }),
    baseCu({
      projects: [{ repo: 'acme-api', refused: { commit: SHA_NEW, reason: 'bad pack' } }],
      board: { version: '1.60.0', commit: SHA_PIN },
      drift: true,
    }),
    baseCu({ pin: { version: '1.60.0', commit: SHA_PIN, at: '2026-12-20T11:00:00Z', by: 'owner', reason: '' } }),
  ];

  for (const cu of states) {
    const b = plain(R.bannerOf(cu, { me: MEMBER }));
    assert.equal(b.visible, true);
    assert.equal(b.readonlyNote, 'Admin only');
    for (const a of b.actions) {
      assert.equal(R.MUTATING_ACTS.includes(a.id), false, `unexpected mutating banner action ${a.id} in ${b.state}`);
    }
    const blk = plain(R.pulseBlockOf(cu, { me: MEMBER, checkedAgo: '4 min ago' }));
    assert.match(blk.readonlyNote, /Admin account/);
    for (const a of blk.actions) {
      assert.equal(R.MUTATING_ACTS.includes(a.id), false, `unexpected mutating pulse action ${a.id} in ${blk.state}`);
    }
  }
});

// Bug it catches: two-machine drift misclassifying normalized versions, 12-char commit prefixes, checkout mode, or commit-only mismatches.
test('driftOf detects version and commit mismatch across SSH hosts without false positives', () => {
  const verDrift = plain(R.driftOf(baseCu({ host: { name: 'box', version: '1.61.0', commit: SHA_OLD }, board: { version: '1.60.0', commit: SHA_PIN }, drift: false })));
  assert.equal(verDrift.drift, true);
  assert.equal(verDrift.versionMismatch, true);
  assert.equal(verDrift.commitMismatch, true);
  assert.match(verDrift.summary, /`v1\.60\.0`.*`box`.*`v1\.61\.0`/);

  const shaDrift = plain(R.driftOf(baseCu({ host: { name: 'box', version: '1.61.0', commit: SHA_OLD }, board: { version: 'v1.61.0', commit: SHA_NEW }, drift: false })));
  assert.equal(shaDrift.drift, true);
  assert.equal(shaDrift.versionMismatch, false);
  assert.equal(shaDrift.commitMismatch, true);

  const prefixOk = plain(R.driftOf(baseCu({ host: { name: 'box', version: '1.61.0', commit: SHA_OLD }, board: { version: 'v1.61.0', commit: SHA_OLD.slice(0, 12) }, drift: false })));
  assert.equal(prefixOk.drift, false);

  const checkoutOk = plain(R.driftOf(baseCu({ host: { name: 'box', version: '1.61.0', commit: SHA_OLD }, board: { version: '1.61.0', commit: null }, drift: false })));
  assert.equal(checkoutOk.drift, false);

  const downOk = plain(R.driftOf(baseCu({ host: { name: 'box', version: null, commit: null }, board: { version: '1.61.0', commit: SHA_OLD.slice(0, 12) }, drift: false })));
  assert.equal(downOk.drift, false);

  const backendFlag = plain(R.driftOf(baseCu({ drift: true })));
  assert.equal(backendFlag.drift, true);
});

// Bug it catches: Machine Pulse pip or version block returning wrong state for blocked, applying, draining, drift, or up-to-date installs.
test('pulsePipOf and pulseBlockOf cover blocked, applying, draining, available, drift, and up-to-date states', () => {
  const upToDate = baseCu({ latest: { version: '1.61.0', commit: SHA_OLD } });
  assert.equal(R.pulsePipOf(upToDate), null);
  const upBlk = plain(R.pulseBlockOf(upToDate, { me: ADMIN, checkedAgo: '2 min ago' }));
  assert.equal(upBlk.verChip.tone, 'ok');
  assert.match(upBlk.verChip.label, /Up to date/);
  assert.deepEqual(upBlk.actions.map((a) => a.id), ['check', 'versions']);

  const driftUp = baseCu({ latest: { version: '1.61.0', commit: SHA_OLD }, board: { version: '1.60.0', commit: SHA_PIN }, drift: true });
  assert.deepEqual(plain(R.pulsePipOf(driftUp)), { label: 'Drift', tone: 'warn', spinner: false, dotTone: 'warn' });

  const blocked = baseCu({ worker: { state: 'blocked', kind: 'update', step: 2, target: { version: '1.62.0', commit: SHA_NEW }, error: 'bad pack', completedAt: '2026-12-20T12:00:00Z' } });
  assert.deepEqual(plain(R.pulsePipOf(blocked)), { label: 'Update blocked', tone: 'bad', spinner: false, dotTone: 'warn' });

  const applying = baseCu({ worker: { state: 'precheck', kind: 'update', step: 2, target: { version: '1.62.0', commit: SHA_NEW }, completedAt: null } });
  assert.deepEqual(plain(R.pulsePipOf(applying)), { label: '2/5', tone: 'info', spinner: true, dotTone: null });

  const draining = baseCu({ worker: { state: 'draining', kind: 'update', step: 3, target: { version: '1.62.0', commit: SHA_NEW }, busyCards: ['#1'], completedAt: null } });
  assert.deepEqual(plain(R.pulsePipOf(draining)), { label: 'Draining → v1.62.0', tone: 'info', spinner: false, dotTone: null });

  assert.deepEqual(plain(R.pulsePipOf(baseCu())), { label: 'v1.62.0', tone: 'info', spinner: false, dotTone: null });
});

// Bug it catches: a completed blocked/failed worker record in self-update.json masking a later pin, blocking a newer release in notify mode, or staying blocked once running that commit.
test('stale completed blocked or failed worker does not mask a pin, newer release, or running target', () => {
  const SHA_NEWER = 'd'.repeat(40);
  // Pin without timestamp after a failed update still renders purple Pinned pip and Unpin & resume.
  const pinnedAfterFail = baseCu({
    worker: { state: 'blocked', completedAt: '2026-12-20T12:00:00Z', target: { version: '1.62.0' } },
    pin: { version: '1.61.0', commit: SHA_OLD },
  });
  assert.equal(R.stateOf(pinnedAfterFail), 'pinned');
  assert.deepEqual(plain(R.pulsePipOf(pinnedAfterFail)), { label: 'Pinned v1.61.0', tone: 'purple', spinner: false, dotTone: null });
  assert.deepEqual(plain(R.bannerOf(pinnedAfterFail, { me: ADMIN })).actions.map((a) => a.id), ['versions', 'unpin', 'hide']);

  // Pin set after worker completion supersedes the failed worker.
  const pinnedLater = baseCu({
    worker: { state: 'failed', kind: 'update', completedAt: '2026-12-20T12:00:00Z', target: { version: '1.62.0', commit: SHA_NEW }, error: 'stage failed' },
    pin: { version: '1.61.0', commit: SHA_OLD, at: '2026-12-20T12:05:00Z' },
  });
  assert.equal(R.stateOf(pinnedLater), 'pinned');

  // Failed pin attempt completed after an existing pin stays blocked so the admin sees the failure.
  const failedNewPin = baseCu({
    worker: { state: 'blocked', kind: 'pin', completedAt: '2026-12-20T12:10:00Z', target: { version: '1.62.0', commit: SHA_NEW }, error: 'pack refused' },
    pin: { version: '1.61.0', commit: SHA_OLD, at: '2026-12-20T12:05:00Z' },
  });
  assert.equal(R.stateOf(failedNewPin), 'blocked');

  // Stale blocked update for v1.62.0 does not block a newer v1.63.0 release in notify mode.
  const newerInNotify = baseCu({
    policy: { mode: 'notify', channel: 'releases', when: 'idle', windowUtc: '03:00-05:00', pin: null },
    latest: { version: '1.63.0', commit: SHA_NEWER },
    worker: { state: 'blocked', kind: 'update', completedAt: '2026-12-20T12:00:00Z', target: { version: '1.62.0', commit: SHA_NEW }, error: 'old error' },
  });
  assert.equal(R.stateOf(newerInNotify), 'available');
  const bNewer = plain(R.bannerOf(newerInNotify, { me: ADMIN }));
  assert.equal(bNewer.chipLabel, 'Update available');
  assert.match(bNewer.text, /`v1\.63\.0`/);

  // Stale blocked worker does not hijack a refusal banner for the newer release.
  const refusedNewer = baseCu({
    latest: { version: '1.63.0', commit: SHA_NEWER },
    projects: [{ repo: 'acme-api', refused: { commit: SHA_NEWER, reason: 'new pack check failed' } }],
    worker: { state: 'blocked', kind: 'update', completedAt: '2026-12-20T12:00:00Z', target: { version: '1.62.0', commit: SHA_NEW }, error: 'old error' },
  });
  const bRefused = plain(R.bannerOf(refusedNewer, { me: ADMIN }));
  assert.equal(bRefused.state, 'blocked');
  assert.match(bRefused.text, /`v1\.63\.0`.*`acme-api`/);
  assert.doesNotMatch(bRefused.text, /old error/);

  // Blocked worker whose target is already running is treated as stale.
  const alreadyRunning = baseCu({
    host: { name: 'build-linux', version: '1.62.0', commit: SHA_NEW },
    board: { version: '1.62.0', commit: SHA_NEW },
    current: { version: '1.62.0', commit: SHA_NEW },
    latest: { version: '1.62.0', commit: SHA_NEW },
    worker: { state: 'blocked', kind: 'update', completedAt: '2026-12-20T12:00:00Z', target: { version: '1.62.0', commit: SHA_NEW }, error: 'old error' },
  });
  assert.equal(R.stateOf(alreadyRunning), 'uptodate');
});
