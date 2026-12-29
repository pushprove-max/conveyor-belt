// SPDX-License-Identifier: Apache-2.0
// The rules of On the belt's row that use no page (parts/belt-rules.js, window.BELT_RULES), run as plain data: the
// words of a waiting row (waitWords), what a row says in place of a model (idleWords) and the card the Card
// Inspector follows (sameCard).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const win = {};
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/belt-rules.js', import.meta.url), 'utf8'), { window: win });
const R = win.BELT_RULES;
test('Quota totals use the selected project and keep missing API prices out of the weekly count', () => {
  const machine = { todayUsd: 45, projects: [{ repo: 'app', todayUsd: 0 }] };
  const limit = { billing: 'api', api: { spentUsd: null, limitUsd: 50 } };
  const rows = R.usageRows(machine, null, { limit }, [], 'app', { SEATS: [] });
  const { totals, quotas } = R.usageSummary(machine, 'app', rows);
  assert.equal(totals.todayUsd, 0);
  assert.equal(quotas, 0);
  assert.match(rows[0].error, /could not price/);
});
test('A five-hour hold cannot replace the weekly reading or leak into another project or account', () => {
  const guard = { window: 'five_hour', at: 80, fiveHourAt: 80, account: 'b', reading: 99, fiveHourReading: 99, resetsAt: 'short' };
  const limits = [{ repo: 'app', account: 'a', pct: 0 }, { repo: 'app', account: 'b', pct: 56 }, { repo: 'other', pct: 12 }];
  const rows = R.usageRows({ projects: [{ repo: 'other' }, { repo: 'app' }] }, { repo: 'app', guard }, { limits }, [], 'app', { SEATS: [] });
  assert.equal(rows.length, 2);
  assert.equal(rows[0].week.pct, 0);
  assert.equal(rows[0].week.mark, undefined, 'A five-hour hold must not enable an unset weekly guard');
  assert.equal(rows[0].five.pct, undefined);
  assert.equal(rows[1].week.pct, 56);
  assert.equal(rows[1].five.pct, 99);
  assert.ok(!rows[1].week.reset);
});
test('A five-hour hold at 80 cannot turn a weekly reading of 84 red below its own guard', () => {
  const machine = { projects: [{ repo: 'app', guard: 90 }] };
  const guard = { window: 'five_hour', at: 80, fiveHourAt: 80, fiveHourReading: 85 };
  const [row] = R.usageRows(machine, { repo: 'app', guard }, { limits: [{ repo: 'app', pct: 84 }] }, [], null, { SEATS: [] });
  assert.equal(row.week.mark, 90);
  assert.equal(row.week.hit, false);
  assert.equal(row.five.hit, true);
});
test('a fit check without a track belongs in Test instead of Build', () => {
  assert.equal(R.stageOf({ step: 'fit' }), 'Test');
});
test('Live Floor hid the age and cause of a stalled snapshot on a live stream', () => {
  const at = '2026-12-28T11:44:00Z';
  const data = { snapshots: [{ repo: 'sample', at, building: true }], behind: [{ repo: 'sample', at }] };
  assert.equal(R.ageLines(data, Date.parse(at) + 60000)[0].notice, undefined);
  const lines = R.ageLines(data, Date.parse(at) + 600000);
  assert.equal(lines.length, 1);
  assert.match(lines[0].notice, /10 minutes old.*building the card summaries/);
});
test('Live Floor called an idle snapshot late before its next refresh', () => {
  const at = '2026-12-28T11:44:00Z';
  const data = { snapshots: [{ repo: 'sample', at, every: 300 }] };
  assert.match(R.ageLines(data, Date.parse(at) + 120000)[0].notice, /2 minutes old.*not due yet/);
  assert.match(R.ageLines(data, Date.parse(at) + 301000)[0].notice, /has not arrived/);
});
const NAMES = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
const track = (label, land = {}) => ({ label, steps: NAMES.map((name, i) => (i === 4 ? { name, state: 'now', ...land } : { name, state: i < 2 ? 'done' : 'todo' })) });

// Bug it catches: an old landing record with waits.on gives the row step "waiting", and
// the row said "Waiting on #N" in place of "Waiting for the landing turn" that its track names.
test('waitWords: a landing-turn wait says the track\'s words; a same-file wait names the card it waits on', () => {
  const on = { issue: 12, state: 'landing' };
  assert.equal(R.waitWords({ step: 'waiting', waitsOn: on, track: track('waiting for the landing turn', { ready: true }) }), 'waiting for the landing turn');
  const fix = 'waits for the Self-heals fix run to land';
  assert.equal(R.waitWords({ step: 'waiting', track: track(fix, { ready: true }) }), fix, 'a fix wait must not name a missing card');
  assert.equal(R.waitWords({ step: 'waiting', waitsOn: on, track: track('landing') }), 'waiting on #12 (landing)', 'a wait at a claim: its track names the landing');
  assert.equal(R.waitWords({ step: 'waiting', waitsOn: null, track: { label: 'waiting for ' } }), 'waiting on a card', 'a label that names nothing, and no card');
});

// Bug it catches: the Card Inspector lost a card that a retry started again under a new card id, or followed a card of
// another project whose earlier attempts hold the same id.
test('sameCard: the same card, else its retry in the same project, else none', () => {
  const shown = { repo: 'a', card: 'c1' }, same = { repo: 'a', card: 'c1' }, retry = { repo: 'a', card: 'c2', earlier: [{ card: 'c1' }] };
  assert.equal(R.sameCard([retry, same], shown), same, 'the card itself first');
  assert.equal(R.sameCard([null, { repo: 'b', card: 'c9', earlier: [{ card: 'c1' }] }, retry], shown), retry);
  assert.equal(R.sameCard([{ repo: 'b', card: 'c1' }, { repo: 'a', card: 'c3', earlier: 'odd' }], shown), null);
  assert.equal(R.sameCard(undefined, shown), null);
});

// Bug it catches: after a GO, a card checking that its change still fits main has step "tests" (rowsview.py), so its
// row said "running tests" beside its getting-ready track; a Test step in work is no getting ready.
test('idleWords: a card getting ready for Test or Land runs no tests', () => {
  const step = { name: 'Test', state: 'now' };
  assert.equal(R.idleWords({ step: 'tests', track: { steps: [{ ...step, ready: true }] } }), 'no AI model in this step');
  assert.equal(R.idleWords({ step: 'tests', track: { steps: [step] } }), 'running tests');
  assert.equal(R.idleWords({ step: 'tests', track: track('checking that the change still fits main', { ready: true }) }), 'no AI model in this step');
  assert.equal(R.idleWords({ step: 'tests', track: track('tests after the rebuild') }), 'running tests', 'tests after a rebuild run on Land, not ready');
  assert.equal(R.idleWords({ step: 'tests', track: { steps: 'odd' } }), 'running tests', 'steps that are no list');
});

// Bug it catches: Card Inspector omitted the Diff tab or mis-mapped source badges, line totals, or malformed /diff payloads.
test('tabs and diffMeta: includes Diff tab, maps source badges, sums line counts, and rejects malformed payloads', () => {
  const ts = R.tabs({ reviews: [{ round: 1 }], doneWhen: { met: 2, items: 3 } });
  assert.deepEqual(Array.from(ts.find(([k]) => k === 'diff')), ['diff', 'Diff']);
  const meta = R.diffMeta({
    card: 'c1',
    source: 'kept',
    files: [{ path: 'a.js', added: 5, removed: 2 }, { path: 'b.js', added: 1, removed: 4 }],
    diff: '@@ -1 +1 @@\n-old\n+new',
    truncated: true,
    totalBytes: 300000,
  });
  assert.equal(meta.label, 'Kept patch');
  assert.equal(meta.tone, 'warn');
  assert.equal(meta.fileCount, 2);
  assert.equal(meta.added, 6);
  assert.equal(meta.removed, 6);
  assert.equal(meta.truncated, true);
  assert.equal(R.diffMeta({ source: 'worktree', files: [], diff: '', truncated: false, totalBytes: 0 }).label, 'Live worktree');
  assert.equal(R.diffMeta({ source: 'landed', files: [], diff: '', truncated: false, totalBytes: 0 }).label, 'Landed commit');
  assert.equal(R.diffMeta({ source: 'unknown', files: [], diff: '', truncated: false, totalBytes: 0 }), null);
  assert.equal(R.diffMeta({ source: 'worktree', files: [{ path: 'a.js', added: -1, removed: 0 }], diff: '', truncated: false, totalBytes: 0 }), null);
  assert.equal(R.diffMeta({ source: 'worktree', files: 'bad', diff: '', truncated: false, totalBytes: 0 }), null);
  assert.equal(R.diffBytes(512), '512 B');
  assert.equal(R.diffBytes(262144), '256 KiB');
});
