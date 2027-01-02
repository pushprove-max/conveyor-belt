// SPDX-License-Identifier: Apache-2.0
// Pure unit tests for Board-wide notification rules (parts/ct-notify-rules.js, window.CT_NOTIFY_RULES).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/ct-notify-rules.js', import.meta.url), 'utf8');
const ctx = { window: {} };
vm.runInNewContext(src, ctx);
const R = ctx.window.CT_NOTIFY_RULES;
const plain = (x) => JSON.parse(JSON.stringify(x));
const ON = { enabled: true, events: { needs: true, suite: true, idle: true }, sound: false };

const emptySnap = (overrides = {}) => ({
  needs: { data: { cards: { blocked: [], asks: [], waiting: [], before: [], pipeline: [] }, tests: [] } },
  belt: { data: { cards: [], pushes: [] } },
  release: { data: { records: [] } },
  landed: { data: { day: '2026-12-20', count: 0, cards: [] } },
  board: { data: { queue: [] } },
  ...overrides,
});

// Bug it catches: firing alerts on initial page load or unchanged repeats floods the operator with stale items.
test('initial load, baseline-per-part load, and unchanged repeats emit zero alerts', () => {
  const populated = emptySnap({
    needs: { data: { cards: { blocked: [{ repo: 'alpha', card: 'c1', issue: 11, title: 'Broken build' }], asks: [], waiting: [], before: [], pipeline: [] }, tests: [] } },
    belt: { data: { cards: [], pushes: [] } },
  });
  assert.deepEqual(plain(R.diff(null, populated, ON, new Set())), []);
  // A part that was missing/errored on the previous read establishes a baseline instead of firing on old items.
  const missingNeeds = emptySnap({ needs: { error: 'timeout', data: null } });
  assert.deepEqual(plain(R.diff(missingNeeds, populated, ON, new Set())), []);
  assert.deepEqual(plain(R.diff(populated, populated, ON, new Set())), []);
});

// Bug it catches: new blocked cards, asks, approvals, push failures, or main-red alerts failing to emit deduplicated events or routing to the wrong target.
test('new needs items emit deduplicated repo:kind:id:state events with matching targets', () => {
  const prev = emptySnap();
  const next = emptySnap({
    needs: {
      data: {
        cards: {
          blocked: [
            { repo: 'alpha', card: 'c-blk', issue: 10, title: 'Review failed' },
            { repo: 'alpha', card: 'c-psh', issue: 11, title: 'Push rejected', push: true },
          ],
          asks: [{ repo: 'alpha', card: 'c-ask', issue: 12, title: 'Pick layout' }],
          waiting: [{ repo: 'beta', card: 'c-wait', issue: 13, title: 'Visible change' }],
          before: [{ repo: 'beta', issue: 14, title: 'Before build' }],
          pipeline: [{ repo: 'beta', issue: 15, title: 'Pipeline edit' }],
        },
        tests: [{ repo: 'alpha', issue: 16 }],
      },
    },
  });
  const seen = new Set();
  const events = plain(R.diff(prev, next, ON, seen));
  assert.equal(events.length, R.MAX_BATCH, 'caps burst notifications at MAX_BATCH');
  const byKey = new Map(events.map((e) => [e.key, e]));
  assert.deepEqual(byKey.get('alpha:blocked:c-blk:blocked').target, { kind: 'dock', filter: 'blocked' });
  assert.deepEqual(byKey.get('alpha:push:c-psh:failed').target, { kind: 'view', dest: 'live', sub: 'push' });
  assert.deepEqual(byKey.get('alpha:ask:c-ask:asked').target, { kind: 'dock', filter: 'asks' });
  assert.deepEqual(byKey.get('beta:waiting:c-wait:approval').target, { kind: 'dock', filter: 'held' });
  assert.deepEqual(byKey.get('beta:before:14:approval').target, { kind: 'dock', filter: 'held' });

  // Burst capping drops items past MAX_BATCH in the driver because onSnapshot advances prevPanels = next.
  for (const e of events) seen.add(e.key);
  assert.deepEqual(plain(R.diff(next, next, ON, seen)), []);

  // Re-diffing the same prev/next pair with emitted keys in seen skips duplicates and returns only unseen keys.
  const rest = plain(R.diff(prev, next, ON, seen));
  assert.deepEqual(rest.map((e) => e.key), ['beta:pipeline:15:approval', 'alpha:main-red:16:failed']);
  assert.deepEqual(rest[0].target, { kind: 'dock', filter: 'held' });
  assert.deepEqual(rest[1].target, { kind: 'dock', filter: 'alerts' });
});

// Bug it catches (#4733): the Terminal tab's one line named the wrong newest alert, or called alerts of several kinds
// by the kind of one.
test('alertLine() says one alert, a group of one kind, and a group of several kinds', () => {
  const cards = { blocked: [{ repo: 'alpha', card: 'c1', issue: 10, title: 'Late one', since: '2026-12-20T03:00:00Z' },
    { repo: 'alpha', card: 'c2', issue: 11, title: 'Early one', since: '2026-12-20T01:00:00Z' }],
  asks: [{ repo: 'alpha', card: 'c3', issue: 12, title: 'Pick layout', since: '2026-12-20T02:00:00Z' }], waiting: [], before: [], pipeline: [] };
  const [late, early, ask] = R.diff(emptySnap(), emptySnap({ needs: { data: { cards, tests: [] } } }), ON, new Set());
  assert.deepEqual(plain(R.alertLine([late])), { text: 'Blocked: #10 Late one', tone: 'bad' });
  assert.deepEqual(plain(R.alertLine([late, early])), { text: '2 cards blocked · newest: #10', tone: 'bad' });
  assert.deepEqual(plain(R.alertLine([early, ask])), { text: '2 alerts · newest: Needs answer: #12 Pick layout', tone: 'bad' });
});

// Bug it catches (#4733): after a wait whose time is not known, one that began before both was named the newest.
test('alertLine() counts an alert with no known time as begun when it came', () => {
  const wait = (ref, since) => ({ kind: 'terminal', tone: 'warn', ref, since, line: ref });
  const newest = (...alerts) => R.alertLine(alerts).text.split('newest: ')[1];
  const live = wait('live', '2026-12-31T12:00:11Z'), remote = wait('remote', '');
  assert.equal(newest(live, remote, wait('before', '2026-12-31T12:00:10Z')), 'remote');
  assert.equal(newest(live, remote, wait('after', '2026-12-31T12:00:12Z')), 'after');
});

// Bug it catches: a build host's wait with no known time (its connection was slow) began at 12:00:12, and the local wait
// of 12:00:11 was named the newest, also when a later poll brought it. Or the line named no newest for an alert that began
// after 12:00:13, by when that wait had begun, or for two waits of that host alone.
test('a wait with no known time leaves no newest until an alert began after it for certain', () => {
  const at = (sec) => `2026-12-31T12:00:${sec}Z`;
  const row = { id: 'host-ct-2', agentUpdatedAt: '2026-12-31T11:59:42Z', waitingBy: at(13) };
  const wait = (ref, s) => ({ kind: 'terminal', tone: 'warn', ref, since: R.waitSince(s), by: R.waitBy(s), line: ref });
  const remote = wait('remote', row), local = (sec) => wait(`local ${sec}`, { id: 'ct-1', agentUpdatedAt: at(sec) });
  const said = (...alerts) => R.alertLine(alerts).text;
  assert.deepEqual(plain(R.alertLine([remote, local(11)])), { text: '2 agents waiting for input', tone: 'warn' });
  assert.equal(said(remote, local(11), local(12)), '3 agents waiting for input');
  assert.equal(said(remote, local(11), local(13)), '3 agents waiting for input · newest: local 13');
  assert.equal(said(remote, wait('remote 2', row)), '2 agents waiting for input · newest: remote 2');
  assert.equal(R.waitBy({ ...row, waitingSince: at(12) }), '', 'a known time needs no bound');
});

// Bug it catches: suite completions not firing for passed/failed/flaky transitions or duplicating full-test events between release and belt.pushes.
test('suite transitions emit once for passed, failed, and flaky and avoid release/belt duplicates', () => {
  const prev = emptySnap({
    release: {
      data: {
        records: [
          { repo: 'alpha', suites: [{ kind: 'release', version: '2.1.0', state: 'running', ended: null }, { kind: 'full test', sha: 'abcdef1234', state: 'running', ended: null }] },
          { repo: 'beta', suites: [{ kind: 'release', version: '1.0.0', state: 'running', ended: null }] },
        ],
      },
    },
    belt: {
      data: {
        cards: [],
        pushes: [
          { repo: 'alpha', suite: 'running', lastPushAt: '2026-12-20T01:00:00Z' },
          { repo: 'gamma', suite: 'running', lastPushAt: '2026-12-20T01:00:00Z' },
        ],
      },
    },
  });
  const next = emptySnap({
    release: {
      data: {
        records: [
          { repo: 'alpha', suites: [{ kind: 'release', version: '2.1.0', state: 'passed', ended: '2026-12-20T01:10:00Z' }, { kind: 'full test', sha: 'abcdef1234', state: 'flaky', ended: '2026-12-20T01:10:00Z' }] },
          { repo: 'beta', suites: [{ kind: 'release', version: '1.0.0', state: 'failed', ended: '2026-12-20T01:10:00Z' }] },
        ],
      },
    },
    belt: {
      data: {
        cards: [],
        pushes: [
          { repo: 'alpha', suite: 'flaky', lastPushAt: '2026-12-20T01:10:00Z' },
          { repo: 'gamma', suite: 'failed', lastPushAt: '2026-12-20T01:10:00Z' },
        ],
      },
    },
  });
  const seen = new Set();
  const events = plain(R.diff(prev, next, ON, seen));
  assert.deepEqual(events.map((e) => e.key), [
    'alpha:release:2.1.0-2026-12-20T01-10-00Z:passed',
    'alpha:fulltest:abcdef1-2026-12-20T01-10-00Z:flaky',
    'beta:release:1.0.0-2026-12-20T01-10-00Z:failed',
    'gamma:fulltest:2026-12-20T01-10-00Z:failed',
  ]);
  assert.deepEqual(events[0].target, { kind: 'view', dest: 'live', sub: 'release' });
  assert.deepEqual(events[1].target, { kind: 'view', dest: 'live', sub: 'push' });
  assert.equal(events[0].tone, 'ok');
  assert.equal(events[1].tone, 'warn');
  assert.equal(events[2].tone, 'bad');

  // Re-running a suite on the same version or commit emits a new alert once its run timestamp advances.
  for (const e of events) seen.add(e.key);
  const rerunStart = emptySnap({
    release: {
      data: {
        records: [
          { repo: 'alpha', suites: [{ kind: 'full test', sha: 'abcdef1234', state: 'running', ended: null }] },
          { repo: 'beta', suites: [{ kind: 'release', version: '1.0.0', state: 'running', ended: null }] },
        ],
      },
    },
    belt: { data: { cards: [], pushes: [{ repo: 'gamma', suite: 'running', lastPushAt: '2026-12-20T01:10:00Z' }] } },
  });
  const rerunEnd = emptySnap({
    release: {
      data: {
        records: [
          { repo: 'alpha', suites: [{ kind: 'full test', sha: 'abcdef1234', state: 'flaky', ended: '2026-12-21T01:10:00Z' }] },
          { repo: 'beta', suites: [{ kind: 'release', version: '1.0.0', state: 'failed', ended: '2026-12-21T01:10:00Z' }] },
        ],
      },
    },
    belt: { data: { cards: [], pushes: [{ repo: 'gamma', suite: 'failed', lastPushAt: '2026-12-20T01:10:00Z' }] } },
  });
  // rearmSeen clears gamma's fallback key because gamma has no release full test entry, while keeping alpha's ended run key.
  R.rearmSeen(rerunStart, seen);
  assert.equal(seen.has('gamma:fulltest:2026-12-20T01-10-00Z:failed'), false);
  assert.equal(seen.has('alpha:fulltest:abcdef1-2026-12-20T01-10-00Z:flaky'), true);
  const rerunEvents = plain(R.diff(rerunStart, rerunEnd, ON, seen));
  assert.deepEqual(rerunEvents.map((e) => e.key), [
    'alpha:fulltest:abcdef1-2026-12-21T01-10-00Z:flaky',
    'beta:release:1.0.0-2026-12-21T01-10-00Z:failed',
    'gamma:fulltest:2026-12-20T01-10-00Z:failed',
  ]);
  // Re-checking the same ended run with seen populated emits zero duplicates.
  for (const e of rerunEvents) seen.add(e.key);
  assert.deepEqual(plain(R.diff(rerunStart, rerunEnd, ON, seen)), []);

  // Bug caught (E14): a terminal concurrent release-prep for the same version must not match a running release.
  const prepPrev = emptySnap({
    release: {
      data: {
        records: [{
          repo: 'alpha',
          suites: [
            { kind: 'release', step: 'release', version: '1.3.0', state: 'running', since: '2026-12-20T00:50:00Z', ended: null },
            { kind: 'release', step: 'release-prep', version: '1.3.0', state: 'passed', since: '2026-12-20T00:55:00Z', ended: '2026-12-20T01:00:00Z' },
          ],
        }],
      },
    },
  });
  const prepNext = emptySnap({
    release: {
      data: {
        records: [{
          repo: 'alpha',
          suites: [
            { kind: 'release', step: 'release', version: '1.3.0', state: 'running', since: '2026-12-20T00:50:00Z', ended: null },
            { kind: 'release', step: 'release-prep', version: '1.3.0', state: 'passed', since: '2026-12-20T00:55:00Z', ended: '2026-12-20T01:00:00Z' },
          ],
        }],
      },
    },
  });
  assert.deepEqual(plain(R.diff(prepPrev, prepNext, ON, new Set())), []);
  // A release-prep with the same version and timestamp as a running release still stays distinct by step.
  const prepSameSince = emptySnap({
    release: {
      data: {
        records: [{
          repo: 'alpha',
          suites: [
            { kind: 'release', step: 'release', version: '1.3.0', state: 'running', since: '2026-12-20T00:50:00Z', ended: null },
            { kind: 'release', step: 'release-prep', version: '1.3.0', state: 'passed', since: '2026-12-20T00:50:00Z', ended: '2026-12-20T01:00:00Z' },
          ],
        }],
      },
    },
  });
  assert.deepEqual(plain(R.diff(prepPrev, prepSameSince, ON, new Set())), []);
});

// Bug it catches: belt-idle firing while work remains queued, when queue state is unknown, or on steady idle polls.
test('belt idle fires only on active >= 1 to 0 transition with confirmed empty queue', () => {
  const active = emptySnap({
    belt: { data: { cards: [{ repo: 'alpha', card: 'c1', landed: false }], pushes: [] } },
    board: { data: { queue: [] } },
  });
  const idleEmpty = emptySnap({
    belt: { data: { cards: [{ repo: 'alpha', card: 'c1', landed: true }], pushes: [] } },
    board: { data: { queue: [] } },
    landed: { data: { day: '2026-12-20', count: 3, cards: [] } },
  });
  const idleQueued = emptySnap({
    belt: { data: { cards: [], pushes: [] } },
    board: { data: { queue: [{ issue: 42 }] } },
  });
  const idleUnknownQueue = emptySnap({
    belt: { data: { cards: [], pushes: [] } },
    board: { data: { queue: null } },
  });
  const events = plain(R.diff(active, idleEmpty, ON, new Set()));
  assert.equal(events.length, 1);
  assert.equal(events[0].key, 'all:idle:belt:idle');
  assert.match(events[0].body, /3 landed today/);
  assert.deepEqual(events[0].target, { kind: 'view', dest: 'live', sub: 'active' });

  assert.deepEqual(plain(R.diff(active, idleQueued, ON, new Set())), []);
  assert.deepEqual(plain(R.diff(active, idleUnknownQueue, ON, new Set())), []);
  // Multi-repo snapshot missing another repo's queue must not report the whole belt idle.
  const idleCutMultiRepo = emptySnap({
    belt: { data: { cards: [], pushes: [] } },
    board: { data: { repo: 'alpha', repos: ['alpha', 'beta'], queue: [], others: {} } },
  });
  assert.deepEqual(plain(R.diff(active, idleCutMultiRepo, ON, new Set())), []);
  assert.deepEqual(plain(R.diff(idleEmpty, idleEmpty, ON, new Set())), []);
  // Repeated diff with seen key stays suppressed; rearmSeen clears it once active work resumes.
  const idleSeen = new Set(['all:idle:belt:idle']);
  assert.deepEqual(plain(R.diff(active, idleEmpty, ON, idleSeen)), []);
  R.rearmSeen(active, idleSeen);
  assert.equal(idleSeen.has('all:idle:belt:idle'), false);
});

// Bug it catches: notifications firing when master switch or individual category toggle is disabled.
test('master toggle and per-category preferences suppress disabled event kinds', () => {
  const prev = emptySnap({
    belt: { data: { cards: [{ repo: 'alpha', card: 'c1', landed: false }], pushes: [{ repo: 'alpha', suite: 'running' }] } },
  });
  const next = emptySnap({
    needs: { data: { cards: { blocked: [{ repo: 'alpha', card: 'c2', issue: 2, title: 'Blocked' }], asks: [], waiting: [], before: [], pipeline: [] }, tests: [] } },
    belt: { data: { cards: [], pushes: [{ repo: 'alpha', suite: 'passed', lastPushAt: 't1' }] } },
  });
  assert.deepEqual(plain(R.diff(prev, next, { enabled: false, events: { needs: true, suite: true, idle: true } }, new Set())), []);
  const onlySuite = plain(R.diff(prev, next, { enabled: true, events: { needs: false, suite: true, idle: false } }, new Set()));
  assert.deepEqual(onlySuite.map((e) => e.category), ['suite']);
});

test('terminal alerts skip existing waits and foreground sessions, and only rearm after a wait ends', () => {
  const prefs = R.toggleTerminal(ON);
  assert.equal(R.samePrefs(prefs, ON), false);
  const seen = new Set(['other']);
  const next = [{ id: 'a', agentState: 'waiting', label: 'a\n`shell`' }, { id: 'b', agentState: 'waiting' }];
  const diff = prev => plain(R.terminalDiff(prev, next, prefs, seen, 'b'));
  assert.deepEqual(diff(null), []);
  assert.deepEqual(diff(next), []);
  assert.deepEqual(plain(R.terminalDiff([], next, ON, seen, null)), []);
  const [event] = diff([]);
  assert.equal(event.key, 'conveyor-term-waiting:a');
  assert.equal(event.body, 'a shell');
  seen.add(event.key);
  R.rearmTerminalSeen(next, seen);
  assert.deepEqual(diff([]), []);
  R.rearmTerminalSeen([next[1]], seen);
  assert.deepEqual([...seen], ['other']);
  assert.deepEqual(diff([]), [event]);
});

// Bug it catches: backticks, control characters, or malformed prefs leaking into notification state or text.
test('cleanText removes code formatting and normalizePrefs/samePrefs reject invalid shapes', () => {
  assert.equal(R.cleanText('Fix `rm\n-rf\tfoo` now', 16), 'Fix rm -rf foo…');
  assert.deepEqual(plain(R.normalizePrefs({ enabled: 'yes', sound: true, events: { needs: false, idle: '1' } })), {
    enabled: false,
    events: { needs: false, suite: true, idle: false, terminal: false },
    sound: true,
  });
  assert.equal(R.samePrefs({ enabled: true, sound: false, events: { needs: true, suite: false, idle: true } }, { enabled: true, sound: false, events: { needs: true, suite: false, idle: true } }), true);
  assert.equal(R.samePrefs({ enabled: true, sound: false }, { enabled: true, sound: true }), false);
});

// Bug it catches: JS notification rules diverging from dashboard_server_webpush_rules.py on shared fixture cases.
test('shared notify-rules-cases.json matches CT_NOTIFY_RULES outputs', () => {
  const cases = JSON.parse(readFileSync(new URL('./notify-rules-cases.json', import.meta.url), 'utf8'));
  for (const c of cases.cleanText) {
    assert.equal(R.cleanText(c.input, c.max), c.expected, c.name);
  }
  for (const c of cases.normalizePrefs) {
    assert.deepEqual(plain(R.normalizePrefs(c.input)), c.expected, c.name);
  }
  for (const c of cases.diff) {
    const got = plain(R.diff(c.prev, c.next, c.prefs, new Set(c.seen)));
    assert.deepEqual(got.map((e) => e.key), c.expectedKeys, c.name);
    assert.deepEqual(got.map((e) => e.target), c.expectedTargets, c.name);
    if (c.expectedBodies) assert.deepEqual(got.map((e) => e.body), c.expectedBodies, c.name);
    if (c.expectedLastBodySuffix) assert.ok(got.at(-1).body.endsWith(c.expectedLastBodySuffix), c.name);
  }
  for (const c of cases.terminalDiff) {
    const got = plain(R.terminalDiff(c.prev, c.next, c.prefs, new Set(c.seen), c.active));
    assert.deepEqual(got.map((e) => e.key), c.expectedKeys, c.name);
    assert.deepEqual(got.map((e) => e.body), c.expectedBodies, c.name);
  }
});
