// SPDX-License-Identifier: Apache-2.0
// Pure unit tests for Conveyor update rules (parts/update-rules.js, window.UPDATE_RULES).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/update-rules.js', import.meta.url), 'utf8');
const versionsSrc = readFileSync(new URL('../../dashboard/parts/update-versions.js', import.meta.url), 'utf8');
const scopeSrc = readFileSync(new URL('../../dashboard/parts/update-scope.js', import.meta.url), 'utf8');
const ctx = { window: { DASH_APP: { schedule: () => ({ local: (s) => s === '03:00-05:00' ? '8:30 AM-10:30 AM' : assert.fail(s), abbr: 'IST' }) } } };
vm.runInNewContext(src, ctx);
vm.runInNewContext(versionsSrc, ctx);
vm.runInNewContext(scopeSrc, ctx);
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
  assert.match(bWin.text, /`8:30 AM-10:30 AM IST`/);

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

// Bug it catches (#3921): Board's update row showed "Auto-update scheduled" even when autoSkipReason was failed-before,
// cancelled-before, or history-invalid, hiding why automatic updates stopped for the target.
test('bannerOf and healthChecksOf display failed-before, cancelled-before, and history-invalid skip reasons', () => {
  for (const reason of ['failed-before', 'cancelled-before', 'history-invalid']) {
    const cu = baseCu({ autoSkipReason: reason });
    const b = plain(R.bannerOf(cu, { me: ADMIN }));
    assert.equal(b.visible, true);
    assert.equal(b.chipLabel, 'Auto-update skipped');
    assert.equal(b.chipTone, 'warn');
    assert.match(b.text, new RegExp(`\`${reason}\``));
    assert.ok(b.actions.some((a) => a.id === 'apply-idle'), `missing manual apply action for ${reason}`);
    const rows = plain(R.healthChecksOf(cu, { me: ADMIN, checkedAgo: '1 min ago' }));
    assert.match(rows[0].next, new RegExp(`\`${reason}\``));
  }
  // Bug it catches (#3921 E1): blocked banner and Health row showed only failed-before, dropping cancelled-before
  // and history-invalid when a failed update or rollback coincided with an auto-update history skip.
  for (const [reason, kind] of [['failed-before', 'update'], ['cancelled-before', 'rollback'], ['history-invalid', 'rollback']]) {
    const failedBlocked = baseCu({
      autoSkipReason: reason,
      worker: { state: 'failed', kind, step: kind === 'rollback' ? 1 : 4, target: { version: '1.62.0', commit: SHA_NEW }, busyCards: [], error: 'servicecheck failed', completedAt: '2026-12-20T12:01:00Z' },
    });
    const bb = plain(R.bannerOf(failedBlocked, { me: ADMIN }));
    assert.equal(bb.state, 'blocked');
    assert.match(bb.text, new RegExp(`\`${reason}\``));
    const hRows = plain(R.healthChecksOf(failedBlocked, { me: ADMIN, checkedAgo: '1 min ago' }));
    assert.match(hRows[0].next, new RegExp(`\`${reason}\``));
  }
  const unknownSkipBlocked = baseCu({
    autoSkipReason: 'toString',
    worker: { state: 'failed', kind: 'update', step: 4, target: { version: '1.62.0', commit: SHA_NEW }, busyCards: [], error: 'servicecheck failed', completedAt: '2026-12-20T12:01:00Z' },
  });
  assert.doesNotMatch(plain(R.bannerOf(unknownSkipBlocked, { me: ADMIN })).text, /Auto-update skipped/);
  assert.doesNotMatch(plain(R.healthChecksOf(unknownSkipBlocked, { me: ADMIN, checkedAgo: '1 min ago' }))[0].next, /Auto-update skipped/);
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
test('a live checkout cannot look up to date from the matching host install', () => {
  const cu = baseCu({
    host: { version: '1.62.0', commit: SHA_NEW },
    current: { version: '1.62.0', commit: SHA_NEW, machineState: 'checkout', machineCommit: null },
  });
  assert.equal(R.runningOf(cu).commit, '');
  assert.equal(R.hasUpdate(cu), true);
});

test('checkout version views lost Main and invented stable releases when the Host policy was missing', () => {
  const cu = { policy: { channel: 'main', mode: 'auto', when: 'idle' }, checkedAt: '2026-12-28T09:20:00Z' };
  const opts = { checkedAgo: '10 min ago' };
  assert.equal(R.pulseBlockOf(cu, opts).metaLine, 'Checked 10 min ago · Main');
  const row = R.healthChecksOf(cu, opts)[0];
  assert.match(row.text, /Main/);
  assert.match(row.next, /Checked 10 min ago/);
  for (const view of [R.pulseBlockOf({}), R.healthChecksOf({})[0]]) {
    assert.match(JSON.stringify(view), /Update policy not known/);
    assert.doesNotMatch(JSON.stringify(view), /Stable releases|Not checked yet|Auto · when idle/);
  }
});

test('missing policy printed a default mode and null channel in the palette', () => {
  const settings = R.paletteEntriesOf({}).find(entry => entry.dest === 'rules');
  assert.equal(settings.hint, 'Update policy not known');
});

test('missing policy hid live worker progress and recovery instructions in Health', () => {
  const next = state => R.healthChecksOf({ policy: null, worker: { state, step: 3 } })[0].next;
  assert.match(next('blocked'), /Resolve the update error, then retry/);
  assert.match(next('draining'), /Draining active work/);
  assert.equal(next('applying'), 'Step 3 of 5 is running.');
});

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

// Bug it catches: Health checks missing Conveyor version/drift/launcher/pinned rows, showing mutating actions to non-admins, or omitting refusal output when blocked.
test('healthChecksOf covers update states, drift, launcher modes, pinned projects, and non-admin gating', () => {
  assert.equal(R.healthChecksOf(null), null);

  const up = plain(R.healthChecksOf(baseCu({ latest: { version: '1.61.0', commit: SHA_OLD } }), { me: ADMIN, checkedAgo: '3 min ago' }));
  assert.deepEqual(up.map((r) => r.label), ['Conveyor version', 'CLI launcher', 'Board & Terminal service', 'Pinned projects']);
  assert.equal(up[0].chip.label, 'Up to date');
  assert.equal(up[0].chip.tone, 'ok');
  assert.equal(up[0].alwaysShow, true);
  assert.deepEqual(up[0].actions.map((a) => a.id), ['versions', 'check']);
  assert.equal(up[1].chip.label, 'Synced');
  assert.match(up[1].text, /`\$HOME\/\.local\/bin\/conveyor`.*`default-version`.*`v1\.61\.0`/);
  assert.equal(up[2].chip.label, 'Installed');
  assert.equal(up[3].chip.label, 'None');

  const blockedDriftPinned = baseCu({
    board: { version: '1.60.0', commit: SHA_PIN },
    drift: true,
    launcher: { path: '/opt/homebrew/bin/conveyor', state: 'homebrew', target: '../Cellar/conveyor/1.61.0/bin/conveyor' },
    projects: [
      { repo: 'payments-core', pinned: true, pluginCommit: SHA_PIN, release: '1.59.0' },
      { repo: 'acme-api', pinned: false, refused: { commit: SHA_NEW, reason: 'legacyRunner removed' } },
    ],
  });
  const admRows = plain(R.healthChecksOf(blockedDriftPinned, { me: ADMIN, checkedAgo: '1 min ago' }));
  assert.deepEqual(admRows.map((r) => r.label), ['Conveyor version', 'Host / Board drift', 'CLI launcher', 'Board & Terminal service', 'Pinned projects']);
  assert.equal(admRows[0].chip.tone, 'bad');
  assert.equal(admRows[0].output.tail, 'legacyRunner removed');
  assert.deepEqual(admRows[0].actions.map((a) => a.id), ['details', 'check']);
  assert.equal(admRows[1].chip.tone, 'warn');
  assert.deepEqual(admRows[1].actions.map((a) => a.id), ['sync-board']);
  assert.equal(admRows[2].chip.label, 'Homebrew');
  assert.match(admRows[2].text, /Cellar\/conveyor/);
  assert.equal(admRows[4].chip.label, '1 pinned');
  assert.match(admRows[4].text, /`payments-core` pins `v1\.59\.0` \(`ccccccc`\)/);

  const memRows = plain(R.healthChecksOf(blockedDriftPinned, { me: MEMBER }));
  assert.equal(memRows[0].readonlyNote, 'Admin only');
  assert.deepEqual(memRows[0].actions.map((a) => a.id), ['details']);
  assert.equal(memRows[1].readonlyNote, 'Admin only');
  assert.deepEqual(memRows[1].actions, []);

  const absentLauncher = plain(R.healthChecksOf(baseCu({ launcher: { path: '$HOME/.local/bin/conveyor', state: 'absent', target: null } }), { me: ADMIN }));
  assert.equal(absentLauncher[1].chip.label, 'Not found');
  assert.match(absentLauncher[1].text, /`\$HOME\/\.local\/bin\/conveyor` does not exist on this machine\./);

  const otherLauncher = plain(R.healthChecksOf(baseCu({ launcher: { path: '$HOME/.local/bin/conveyor', state: 'other', target: null } }), { me: ADMIN }));
  assert.equal(otherLauncher[1].chip.label, 'Unmanaged');
  assert.equal(otherLauncher[1].chip.tone, 'warn');

  // Bug it catches: checkout Boards showing "Not read" / "Pinned projects: None" when launcher or projects are absent,
  // or saying "this machine" / exposing a home path when the launcher came from the build machine.
  const hostBase = {
    policy: { mode: 'notify', channel: 'main', when: 'idle' },
    channel: 'main',
    checkedAt: '2026-12-20T12:00:00Z',
    error: null,
    skipped: null,
    drift: false,
    host: { name: 'build-linux', version: '1.61.0', commit: SHA_OLD },
    board: { version: '1.61.0', commit: null },
  };
  const noLauncherNoProjects = plain(R.healthChecksOf(hostBase, { me: ADMIN }));
  assert.deepEqual(noLauncherNoProjects.map((r) => r.label), ['Conveyor version', 'Board & Terminal service']);

  const hostAbsent = plain(R.healthChecksOf({
    ...hostBase,
    launcherFromHost: true,
    launcher: { path: '/home/dev/.local/bin/conveyor', state: 'absent', target: null },
  }, { me: ADMIN }));
  assert.deepEqual(hostAbsent.map((r) => r.label), ['Conveyor version', 'CLI launcher', 'Board & Terminal service']);
  assert.equal(hostAbsent[1].chip.label, 'Not found');
  assert.equal(hostAbsent[1].text, '`~/.local/bin/conveyor` does not exist on build-linux. It is optional.');

  const hostMacSynced = plain(R.healthChecksOf({
    ...hostBase,
    launcherFromHost: true,
    launcher: { path: '/Users/dev/.local/bin/conveyor', state: 'user-managed', target: null },
  }, { me: ADMIN }));
  assert.equal(hostMacSynced[1].chip.label, 'Synced');
  assert.equal(hostMacSynced[1].text, '`~/.local/bin/conveyor` is a regular file on build-linux (refreshed on each Conveyor update).');

  const hostBrew = plain(R.healthChecksOf({
    ...hostBase,
    launcherFromHost: true,
    launcher: { path: '/opt/homebrew/bin/conveyor', state: 'homebrew', target: '../Cellar/conveyor/1.61.0/bin/conveyor' },
  }, { me: ADMIN }));
  assert.equal(hostBrew[1].chip.label, 'Homebrew');
  assert.equal(hostBrew[1].text, '`/opt/homebrew/bin/conveyor` is a symlink to `../Cellar/conveyor/1.61.0/bin/conveyor` on build-linux. Conveyor leaves it unchanged.');

  const hostOtherNoName = plain(R.healthChecksOf({
    ...hostBase,
    host: { name: '', version: '1.61.0', commit: SHA_OLD },
    launcherFromHost: true,
    launcher: { path: '$HOME/.local/bin/conveyor', state: 'other', target: null },
  }, { me: ADMIN }));
  assert.equal(hostOtherNoName[1].chip.label, 'Unmanaged');
  assert.match(hostOtherNoName[1].text, /`~\/\.local\/bin\/conveyor` is not a regular file or symlink on the build host\./);
  assert.match(hostOtherNoName[1].next, /on the build host/);

  const pinnedCu = baseCu({
    pin: { version: '1.60.0', commit: SHA_PIN, at: '2026-12-20T11:00:00Z', by: 'owner', reason: 'Hold' },
  });
  const pinAdm = plain(R.healthChecksOf(pinnedCu, { me: ADMIN, pinAgo: '5 min ago' }));
  assert.equal(pinAdm[0].chip.tone, 'purple');
  assert.equal(pinAdm[0].chip.label, 'Pinned (v1.60.0)');
  assert.match(pinAdm[0].next, /Pinned by owner \(5 min ago\)/);
  assert.doesNotMatch(pinAdm[0].next, /2026-12-20T11:00:00Z/);
  assert.deepEqual(pinAdm[0].actions.map((a) => a.id), ['versions', 'unpin', 'check']);
  const pinNoAgo = plain(R.healthChecksOf(pinnedCu, { me: ADMIN }));
  assert.match(pinNoAgo[0].next, /Pinned by owner\. Unpin to resume auto\./);
  assert.doesNotMatch(pinNoAgo[0].next, /2026-12-20T11:00:00Z/);
  const pinMem = plain(R.healthChecksOf(pinnedCu, { me: MEMBER }));
  assert.deepEqual(pinMem[0].actions.map((a) => a.id), ['versions']);
});

// Bug it catches: Command Palette exposing mutating update/rollback/pin/unpin entries to non-admins or omitting read-only pin/drift status hints.
test('paletteEntriesOf exposes read-only status to non-admins and full update/rollback/pin entries to admins', () => {
  assert.deepEqual(plain(R.paletteEntriesOf(null, { me: ADMIN })), []);

  const pinnedDrift = baseCu({
    pin: { version: '1.60.0', commit: SHA_PIN, at: '2026-12-20T11:00:00Z', by: 'owner', reason: '' },
    board: { version: '1.59.0', commit: SHA_PIN },
    drift: true,
  });
  const mem = plain(R.paletteEntriesOf(pinnedDrift, { me: MEMBER }));
  assert.equal(mem.length, 3);
  assert.equal(mem[0].label, 'Open Conveyor Update details');
  assert.equal(mem[0].act, 'update-details');
  assert.match(mem[0].hint, /Pinned at v1\.60\.0.*Drift/);
  assert.equal(mem[1].dest, 'rules');
  assert.equal(mem[1].sub, 'projects');
  assert.equal(mem[2].label, 'Open Telemetry › Health');
  assert.equal(mem[2].dest, 'telemetry');
  assert.equal(mem[2].sub, 'health');

  const adm = plain(R.paletteEntriesOf(pinnedDrift, { me: ADMIN }));
  const acts = adm.map((e) => e.act || e.dest);
  assert.ok(acts.includes('update-versions'));
  assert.ok(acts.includes('update-unpin'));
  assert.ok(acts.includes('update-sync-board'));
  assert.ok(acts.includes('update-check'));
  assert.equal(acts.includes('update-apply-idle'), false, 'no apply-idle while pinned');

  const draining = plain(R.paletteEntriesOf(baseCu({
    worker: { state: 'draining', kind: 'update', step: 3, target: { version: '1.62.0', commit: SHA_NEW }, busyCards: ['#1'], completedAt: null },
  }), { me: ADMIN }));
  assert.ok(draining.some((e) => e.act === 'update-cancel'));
  assert.equal(draining.some((e) => e.act === 'update-apply-idle'), false);

  const blocked = plain(R.paletteEntriesOf(baseCu({
    projects: [{ repo: 'acme-api', refused: { commit: SHA_NEW, reason: 'bad pack' } }],
  }), { me: ADMIN }));
  assert.ok(blocked.some((e) => e.act === 'update-retry'));
});

// Bug it catches: Versions modal accepting malformed commit SHAs or offering rollback/pin actions to non-admins or on truncated SHAs.
test('validatePinSha and versionsRowsOf enforce full SHAs, filtering, and admin-only actions', () => {
  assert.deepEqual(plain(R.validatePinSha(`  ${SHA_NEW.toUpperCase()}  `)), { ok: true, sha: SHA_NEW });
  assert.equal(R.validatePinSha(SHA_NEW.slice(0, 12)).ok, false);
  assert.equal(R.validatePinSha('z'.repeat(40)).ok, false);
  assert.equal(R.validatePinSha('').ok, false);

  const resp = {
    running: SHA_OLD,
    previous: SHA_PIN,
    versions: [
      { version: '1.62.0', commit: SHA_NEW, local: false, running: false, previous: false, pinned: false, notes: 'New release' },
      { version: '1.61.0', commit: SHA_OLD, local: true, running: true, previous: false, pinned: false, notes: 'Current' },
      { version: '1.60.0', commit: SHA_PIN, local: true, running: false, previous: true, pinned: false, notes: 'Rollback target' },
      { version: '1.59.0', commit: 'deadbee', local: true, running: false, previous: false, pinned: false, notes: 'Truncated' },
    ],
  };
  const adm = plain(R.versionsRowsOf(resp, baseCu(), { me: ADMIN }));
  assert.deepEqual(adm.map((r) => r.action && r.action.kind), ['pin', 'pin-current', 'rollback', null]);
  assert.equal(adm[0].action.label, 'Switch & pin');
  assert.equal(adm[2].action.label, 'Rollback & pin');

  const pinnedCur = plain(R.versionsRowsOf(resp, baseCu({ pin: { version: '1.61.0', commit: SHA_OLD } }), { me: ADMIN }));
  assert.equal(pinnedCur[1].action.kind, 'unpin');

  const mem = plain(R.versionsRowsOf(resp, baseCu(), { me: MEMBER }));
  assert.deepEqual(mem.map((r) => r.action), [null, null, null, null]);

  const filtered = plain(R.versionsRowsOf(resp, baseCu(), { me: ADMIN, query: 'rollback' }));
  assert.deepEqual(filtered.map((r) => r.version), ['v1.60.0']);
  assert.deepEqual(plain(R.versionsRowsOf(null, baseCu(), { me: ADMIN })), []);
});

// Bug it catches (#3999 slice 2, E5): healthChecksOf omitted machine-restart warnings from worker.warnings, or kept
// showing the warning after the machine restarted onto the target commit.
test('healthChecksOf surfaces machine-restart warnings and clears them once the machine runs the target', () => {
  const mrWorker = {
    state: 'done',
    kind: 'update',
    step: 5,
    target: { version: '1.62.0', commit: SHA_NEW },
    busyCards: [],
    warnings: [{ step: 'machine-restart', message: 'machine process runs with no commit and updates.mode is off' }],
    completedAt: '2026-12-23T12:00:00Z',
  };
  const withoutWarn = plain(R.healthChecksOf(baseCu(), { me: ADMIN }));
  assert.equal(withoutWarn.some((r) => r.key === 'machine-restart'), false);

  const withWarn = plain(R.healthChecksOf(baseCu({ worker: mrWorker }), { me: ADMIN }));
  const row = withWarn.find((r) => r.key === 'machine-restart');
  assert.ok(row, 'expected machine-restart warning row');
  assert.equal(row.chip.label, 'Warning');
  assert.equal(row.chip.tone, 'warn');
  assert.match(row.text, /updates\.mode is off/);

  const stillCheckout = plain(R.healthChecksOf(baseCu({
    current: { version: '1.62.0', commit: SHA_NEW, source: 'install', machineState: 'checkout', machineCommit: null, defaultVersion: SHA_NEW },
    worker: mrWorker,
  }), { me: ADMIN }));
  assert.equal(stillCheckout.some((r) => r.key === 'machine-restart'), true);

  const resolved = plain(R.healthChecksOf(baseCu({
    current: { version: '1.62.0', commit: SHA_NEW, source: 'install', machineState: 'commit', machineCommit: SHA_NEW, defaultVersion: SHA_NEW },
    worker: mrWorker,
  }), { me: ADMIN }));
  assert.equal(resolved.some((r) => r.key === 'machine-restart'), false);

  // Bug caught (#3999 E12): a "no commit" warning stayed visible after install-service restarted the machine on a
  // pinned commit different from the target.
  const resolvedOtherCommit = plain(R.healthChecksOf(baseCu({
    current: { version: '1.60.0', commit: SHA_PIN, source: 'install', machineState: 'commit', machineCommit: SHA_PIN, defaultVersion: SHA_PIN },
    worker: mrWorker,
  }), { me: ADMIN }));
  assert.equal(resolvedOtherCommit.some((r) => r.key === 'machine-restart'), false);

  // Other machine-restart warnings still stay visible until the machine runs the target commit.
  const otherWarn = {
    ...mrWorker,
    warnings: [{ step: 'machine-restart', message: 'install-service failed: boom' }],
  };
  const otherWarnPinned = plain(R.healthChecksOf(baseCu({
    current: { version: '1.60.0', commit: SHA_PIN, source: 'install', machineState: 'commit', machineCommit: SHA_PIN, defaultVersion: SHA_PIN },
    worker: otherWarn,
  }), { me: ADMIN }));
  assert.equal(otherWarnPinned.some((r) => r.key === 'machine-restart'), true);

  // Bug caught (E1): a carried warning about commit A stored under target B stayed visible after the machine ran A,
  // because healthChecksOf compared only against worker.target.commit instead of the warning's own commit.
  const carriedWorker = {
    ...mrWorker,
    target: { version: '1.62.0', commit: SHA_NEW },
    warnings: [
      { step: 'machine-restart', message: 'install-service failed: boom', commit: SHA_PIN },
      { step: 'machine-restart', message: 'restart failed: other', commit: SHA_NEW },
    ],
  };
  const onPin = plain(R.healthChecksOf(baseCu({
    current: { version: '1.60.0', commit: SHA_PIN, source: 'install', machineState: 'commit', machineCommit: SHA_PIN, defaultVersion: SHA_PIN },
    worker: carriedWorker,
  }), { me: ADMIN }));
  const onPinRow = onPin.find((r) => r.key === 'machine-restart');
  assert.ok(onPinRow, 'expected warning for SHA_NEW to stay while machine runs SHA_PIN');
  assert.equal(onPinRow.text, 'restart failed: other');

  const onlyPinWarn = plain(R.healthChecksOf(baseCu({
    current: { version: '1.60.0', commit: SHA_PIN, source: 'install', machineState: 'commit', machineCommit: SHA_PIN, defaultVersion: SHA_PIN },
    worker: { ...carriedWorker, warnings: [carriedWorker.warnings[0]] },
  }), { me: ADMIN }));
  assert.equal(onlyPinWarn.some((r) => r.key === 'machine-restart'), false);

  // Bug caught (E2): a carried warning about commit A stayed visible while the machine ran the state target B.
  const onTarget = plain(R.healthChecksOf(baseCu({
    current: { version: '1.62.0', commit: SHA_NEW, source: 'install', machineState: 'commit', machineCommit: SHA_NEW, defaultVersion: SHA_NEW },
    worker: { ...carriedWorker, warnings: [carriedWorker.warnings[0]] },
  }), { me: ADMIN }));
  assert.equal(onTarget.some((r) => r.key === 'machine-restart'), false);

  const onThird = plain(R.healthChecksOf(baseCu({
    current: { version: '1.61.0', commit: SHA_OLD, source: 'install', machineState: 'commit', machineCommit: SHA_OLD, defaultVersion: SHA_OLD },
    worker: { ...carriedWorker, warnings: [carriedWorker.warnings[0]] },
  }), { me: ADMIN }));
  const onThirdRow = onThird.find((r) => r.key === 'machine-restart');
  assert.ok(onThirdRow, 'expected carried warning for SHA_PIN to stay while machine runs a third commit');
  assert.equal(onThirdRow.text, 'install-service failed: boom');

  const stoppedStale = plain(R.healthChecksOf(baseCu({
    current: { version: '1.62.0', commit: SHA_NEW, source: 'install', machineState: 'stopped', machineCommit: SHA_NEW, defaultVersion: SHA_NEW },
    worker: mrWorker,
  }), { me: ADMIN }));
  assert.equal(stoppedStale.some((r) => r.key === 'machine-restart'), true);
});

// Bug it catches (#4584): missing latest reported Up to date instead of Not checked, dropped Check failed on error,
// hid a service running older than defaultVersion, or interpolated raw policy modes ("Auto-update is auto.").
test('missing latest reports Not checked, older service names both versions and idle wait, and mode text is plain English', () => {
  const noLat = baseCu({ latest: null, policy: { mode: 'auto', channel: 'main', when: 'idle' } });
  assert.equal(R.stateOf(noLat), 'unchecked');
  assert.equal(R.bannerOf(noLat, { me: ADMIN }).visible, false);
  assert.equal(R.pulseBlockOf(noLat, { me: ADMIN, checkedAgo: '31 min ago' }).verChip.label, 'Not checked');
  assert.equal(R.rulesStatusChipOf(noLat).label, 'Not checked');
  assert.equal(R.paletteEntriesOf(noLat, { me: MEMBER })[0].hint, 'Not checked');
  const [noLatRow] = plain(R.healthChecksOf(noLat, { me: ADMIN, checkedAgo: '31 min ago' }));
  assert.equal(noLatRow.chip.label, 'Not checked');
  assert.equal(noLatRow.chip.tone, 'quiet');
  assert.equal(noLatRow.next, 'Checked 31 min ago. Auto-update is on.');

  const failedNoLat = baseCu({ latest: null, error: 'rate limited', policy: { mode: 'notify', channel: 'main', when: 'idle' } });
  assert.equal(R.healthChecksOf(failedNoLat, { me: ADMIN })[0].chip.label, 'Check failed');
  assert.equal(R.pulseBlockOf(failedNoLat, { me: ADMIN }).verChip.label, 'Check failed');
  assert.equal(R.rulesStatusChipOf(failedNoLat).label, 'Check failed');

  const notifyNoLat = baseCu({ latest: null, policy: { mode: 'notify', channel: 'main', when: 'idle' } });
  assert.equal(R.healthChecksOf(notifyNoLat, { me: ADMIN, checkedAgo: '5 min ago' })[0].next, 'Checked 5 min ago. Auto-update only notifies.');
  const offNoLat = baseCu({ latest: null, policy: { mode: 'off', channel: 'main', when: 'idle' } });
  assert.equal(R.healthChecksOf(offNoLat, { me: ADMIN, checkedAgo: '5 min ago' })[0].next, 'Checked 5 min ago. Auto-update is off.');
  assert.equal(R.pulseBlockOf(offNoLat, { me: ADMIN }).verChip.label, 'Not checked');
  assert.equal(R.paletteEntriesOf(offNoLat, { me: MEMBER })[0].hint, 'Not checked');
  assert.equal(R.rulesStatusChipOf(offNoLat).label, 'Not checked');

  const hostOnlyBehind = {
    policy: { mode: 'auto', channel: 'main', when: 'idle' },
    channel: 'main',
    checkedAt: '2026-12-30T14:00:00Z',
    latest: { version: 'bbbbbbb', commit: SHA_NEW },
    defaultVersion: SHA_NEW,
    error: null,
    skipped: null,
    drift: false,
    host: { name: 'build-linux', version: '1.61.0', commit: SHA_OLD },
    board: { version: '1.61.0', commit: null },
  };
  const [behindRow] = plain(R.healthChecksOf(hostOnlyBehind, { me: ADMIN, checkedAgo: '31 min ago' }));
  assert.equal(behindRow.chip.label, 'Update available');
  assert.match(behindRow.text, /Service runs `aaaaaaa`; default is `bbbbbbb` \(waits for the belt to be idle\)/);
  assert.doesNotMatch(behindRow.text, /`bbbbbbb` is out/);
  assert.equal(behindRow.next, 'Auto-update is on (when idle). Checked 31 min ago.');
  assert.doesNotMatch(behindRow.next, /Auto-update is auto/);

  const notifyAvail = { ...hostOnlyBehind, policy: { mode: 'notify', channel: 'main', when: 'idle' } };
  assert.equal(R.healthChecksOf(notifyAvail, { me: ADMIN, checkedAgo: '31 min ago' })[0].next, 'Auto-update only notifies. Checked 31 min ago.');
  const windowBehind = { ...hostOnlyBehind, policy: { mode: 'auto', channel: 'main', when: 'window', windowUtc: '03:00-05:00' } };
  assert.match(R.healthChecksOf(windowBehind, { me: ADMIN, checkedAgo: '31 min ago' })[0].text, /waits for quiet window `8:30 AM-10:30 AM IST`/);
});
