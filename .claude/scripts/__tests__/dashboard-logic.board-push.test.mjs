// SPDX-License-Identifier: Apache-2.0
// Push & Checks' rules as data (parts/board-push.js): pushScope, the Board records whose push controls the panel draws,
// caseCounts, the summary of a red run's failed cases fold, and countMap, the count at the Queue page's head each open
// issue is in, which a pressed count keeps (dashboard-view.ct2-queue-counts.test.mjs: the page).
// The part runs alone in a sandbox that only keeps what it registers. What the page does with them:
// dashboard-view.ct2-belt.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const parts = {};
vm.runInNewContext(fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard', 'parts', 'board-push.js'), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
const { pushScope, caseCounts, autoPushHelp, countMap } = parts['board-push']({});
// Its names, as arrays of this realm (the sandbox's arrays are not deepEqual to them).
const repos = (x) => ({ recs: Array.from(x.recs, (d) => d.repo), missing: Array.from(x.missing) });
const idle = (repo) => ({ repo, unpushed: [], fullTest: { command: true, running: null, last: null }, pushing: null, landingPr: null });
const host = (a, b, c) => ({ ...a, repos: [a.repo, b.repo, 'shop'], others: { [b.repo]: b, ...(c ? { shop: c } : {}) } });

// Bug it catches (F2): with every project shown, the panel drew the project steered alone, so a second project with
// landed cards not pushed had no controls; or it drew projects with nothing to push beside those with something.
test('pushScope: with no filter, each project of repos with something to push or check, in the host\'s order', () => {
  const a = { ...idle('sample'), unpushed: [{ issue: 7 }] }, b = { ...idle('widget'), unpushed: [{ issue: 9 }] };
  assert.deepEqual(repos(pushScope(host(a, b, idle('shop')), b, null)), { recs: ['sample', 'widget'], missing: [] }, 'two projects with landed cards');
  for (const [why, busy] of [['a push in progress', { pushing: { pid: 1 } }], ['a full run under way', { fullTest: { command: true, running: { sha: 'a' } } }],
    ['a red full run', { fullTest: { command: true, last: { state: 'failed' } } }], ['an open Landing PR', { landingPr: { number: 4 } }],
    ['a check run of its own', { checkRuns: [{ repo: 'shop', name: 'ci' }] }]]) {
    assert.deepEqual(repos(pushScope(host(a, idle('widget'), { ...idle('shop'), ...busy }), a, null)).recs, ['sample', 'shop'], why);
  }
  assert.deepEqual(repos(pushScope(host(a, idle('widget'), { ...idle('shop'), checkRuns: [{ repo: 'sample' }], fullTest: { last: { state: 'passed' } } }), a, null)).recs, ['sample'],
    'another project\'s check run, or a green run, is nothing to do');
});

// Bug it catches: with nothing to push anywhere the panel drew no controls at all, or with a filter it drew projects
// the page is not filtered to; a host of one project drew more than the project shown.
test('pushScope: none busy gives every project; a filter or one project gives the project shown alone', () => {
  const a = idle('sample'), b = idle('widget');
  assert.deepEqual(repos(pushScope(host(a, b, idle('shop')), a, null)).recs, ['sample', 'widget', 'shop']);
  const wb = { ...b, unpushed: [{ issue: 2 }] }, busy = host({ ...a, unpushed: [{ issue: 1 }] }, wb);
  assert.deepEqual(repos(pushScope(busy, wb, 'widget')), { recs: ['widget'], missing: [] }, 'the filter: no other project, held or not');
  assert.deepEqual(repos(pushScope(busy, wb, 'gone')).recs, ['sample', 'widget'], 'a filter that names no project of repos is no filter');
  assert.deepEqual(repos(pushScope({ ...a, repos: ['sample'] }, a, null)), { recs: ['sample'], missing: [] }, 'one project');
});

// Bug it catches: odd data (no repos, no others, a project the page holds no record of, a record that is not an
// object, a repeated or non-text name, no view) threw, drew a project twice, or dropped the project shown.
test('pushScope: odd data', () => {
  const a = { ...idle('sample'), unpushed: [{ issue: 1 }] };
  assert.deepEqual(repos(pushScope(null, a, null)), { recs: ['sample'], missing: [] }, 'no part');
  assert.deepEqual(repos(pushScope({ repo: 'sample' }, a, null)), { recs: ['sample'], missing: [] }, 'no repos');
  assert.deepEqual(repos(pushScope({ ...a, repos: [], others: {} }, a, null)), { recs: ['sample'], missing: [] }, 'empty repos');
  assert.deepEqual(repos(pushScope({ ...a, repos: ['sample', 'sample', 7, '', 'widget', 'shop'], others: { shop: 'stale' } }, a, null)), { recs: ['sample'], missing: ['widget', 'shop'] },
    'a repeated or non-text name once, and the projects with no record (none, or not an object) as missing');
  assert.deepEqual(repos(pushScope({ ...a, repos: ['sample', 'widget'] }, null, null)), { recs: [], missing: [] }, 'no view');
  const b = { ...idle('widget'), unpushed: [{ issue: 2 }] }, view = { ...b, repos: ['sample', 'widget'] };
  assert.equal(pushScope(host(a, b), view, null).recs[1], view, 'the project shown is drawn from its own record (S.d), not the copy in others');
});

// Bug it catches (#2875): the fold of a red run's failed cases is closed, so its summary is all the reader sees of
// them: a summary with no count, a wrong count of a verdict, or one that drops a case with an unknown verdict hides it.
// Bug it catches too (#2955): the counts given as one sentence, not as count tiles [n, word, kind] with the total first
// and a failed count with no colour (the total and the code bugs bad, flaky warn).
test('caseCounts: the number of failed cases, then each verdict\'s count in the order the cases show, none left out', () => {
  const v = (verdict, n) => Array.from({ length: n }, (_, i) => ({ case: `${verdict}.test: c${i}`, verdict }));
  const counts = (cases) => Array.from(caseCounts(cases), (t) => Array.from(t));  // as arrays of this realm
  assert.deepEqual(counts([...v('unconfirmed', 108), ...v('fix', 5)]),
    [[113, 'failed cases', 'bad'], [5, 'confirmed as code bugs', 'bad'], [108, 'not confirmed as code bugs', null]]);
  assert.deepEqual(counts([...v('declined', 2), ...v('flaky', 1), ...v('fix', 1), ...v('unconfirmed', 1)]),
    [[5, 'failed cases', 'bad'], [1, 'confirmed as a code bug', 'bad'], [1, 'flaky', 'warn'], [2, 'declined', null], [1, 'not confirmed as a code bug', null]],
    'one and many of each verdict');
  assert.deepEqual(counts([...v('fix', 1), { case: 'x' }, null, ...v('odd', 1)]), [[4, 'failed cases', 'bad'], [1, 'confirmed as a code bug', 'bad'], [3, 'not judged', null]],
    'a case with no verdict, an unknown one, or no case object is counted as not judged, as its row says');
  assert.deepEqual(counts([v('flaky', 1)[0]]), [[1, 'failed case', 'bad'], [1, 'flaky', 'warn']], 'one case');
  assert.deepEqual(counts([]), [[0, 'failed cases', 'bad']], 'empty');
  assert.deepEqual(counts(undefined), [[0, 'failed cases', 'bad']], 'missing');
});

// Bug it catches: with Auto-push landed cards and Batch pushes after combined tests both On, the help line under a
// button that cannot work still said Conveyor pushes each card by itself, where it pushes them together.
test('autoPushHelp: the cards pushed together with Batch pushes On, each by itself otherwise', () => {
  const EACH = 'With the rule Auto-push landed cards On (Rules page), Conveyor pushes each card by itself.';
  const ctl = (rules) => ({ mode: 'run', rules });
  assert.equal(autoPushHelp(ctl({ push: true, pushbatch: true })),
    'With the rules Auto-push landed cards and Batch pushes after combined tests On (Rules page), Conveyor pushes the cards together after their combined test run has passed.');
  assert.equal(autoPushHelp(ctl({ pushbatch: false })), EACH, 'Batch pushes Off');
  assert.equal(autoPushHelp(ctl({})), EACH, 'pushbatch missing');
  assert.equal(autoPushHelp(ctl({ pushbatch: 'true' })), EACH, 'pushbatch not a boolean');
  for (const odd of [null, undefined, {}, [], { rules: null }, { rules: [] }]) assert.equal(autoPushHelp(odd), EACH, JSON.stringify(odd));
});

// Bugs it catches (#2981): a count filter that puts an issue in another count than the one the snapshot's split
// counts it in (open.issues' countIn, openpart() in pylib/snapshot/snapopen.py), a guess of the Board's own from the
// held reasons in place of it, and an odd row (no number, a card id, a countIn of another shape) that a count keeps.
test('countMap: each open issue is in the count the snapshot\'s split counts it in', () => {
  const by = (open) => Object.fromEntries(Array.from(countMap(open)));
  assert.deepEqual([null, undefined, 'x', {}, { issues: null }, { issues: {} }].map(by), [{}, {}, {}, {}, {}, {}], 'no open part, or no list: no issue in a count');
  const issues = [{ issue: 20, countIn: 'queued' }, { issue: 21, countIn: 'queued' }, { issue: 5, countIn: 'belt' }, { issue: 76, countIn: 'you' },
    { issue: 77, countIn: 'labelOrRule' }, { issue: 30, countIn: 'landed' }, { issue: 9, countIn: 'nope' }, { issue: 10 }, { issue: 11, countIn: 'constructor' },
    { issue: 12, countIn: 'count' }, { issue: '13', countIn: 'queued' }, { issue: NaN, countIn: 'you' }, { issue: 'c9-z', countIn: 'you' }, null, 'x'];
  // #77 has a hold of yours alone in held: countIn, not its reasons, says its count.
  const held = [{ issue: 77, reasons: [{ kind: 'you' }] }];
  assert.deepEqual(by({ held, issues }), { 20: 'queued', 21: 'queued', 5: 'belt', 76: 'you', 77: 'labelOrRule', 30: 'landed' });
});
