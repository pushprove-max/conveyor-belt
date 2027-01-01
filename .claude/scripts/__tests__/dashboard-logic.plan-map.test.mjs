// SPDX-License-Identifier: Apache-2.0
// Plan's stage 5 Mockup control map (parts/plan-file.js mockupOf, mapOf, batchOf): which mockup version the map
// draws for the plan's batch, as planbatch() (lib/planrun.sh) gives its name and digest.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { trackerWords } from './dashboard-logic.tracker.mjs';

const ctx = { window: { DASH_TRACKER: trackerWords() } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-file.js', import.meta.url), 'utf8'), ctx);
const PF = ctx.window.PLAN_FILE;
const A = 'a'.repeat(64), C = 'c'.repeat(64);
const item = (at, more) => ({ at, title: 't', body: 'b', ui: false, mockupLines: null, mockupRanges: null, batchMockup: 'ui', batchMockupSha: A,
  seen: 'none', section: null, approved: false, benefit: 'ok', ...more });

test('a standalone mockup issue reaches review and File without becoming a parent', () => {
  const issue = item(1, { ui: true, mockupLines: 'Mockup lines: M1-5', mockupRanges: [[1, 5]] });
  const p = { planRev: 1, batch: [issue] };
  const st = { yes: {}, pre: { rev: 1, key: PF.preKey(p), ok: true } };
  assert.ok(PF.batchOf({ batch: [] }).error);
  assert.equal(PF.batchOf(p).list[0]?.role, 'Issue');
  const gate = PF.gate(p, st);
  assert.equal(gate.ok, true, gate.why);
  assert.equal(gate.label, 'File 1 held issue');
  assert.equal(gate.count, '1 standalone issue');
  const issues = [{ at: 1, title: issue.title, state: 'unfiled', url: null, number: null, ready: false, attached: null, ui: true, mockup: false }];
  const filing = { state: 'stopped', reason: null, running: false, issues };
  assert.equal(PF.gate({ ...p, filing }, st).count, '1 of 1 issue left to file');
  assert.deepEqual(Array.from(PF.batchOf({ batch: [item(1), item(2)] }).list, (x) => x.role), ['Parent', 'Child']);
});

// Bug it catches: a filed batch froze `ui` with Start on M3; `ui` was then saved again with Cancel on M3, and the map
// matched the name alone, so the filed issue's chip went on Cancel. The digest the batch was filed with must match.
test('plan map mockupOf: a version of the batch\'s name but another digest is not drawn', () => {
  const list = [item(1), item(2)];
  assert.deepEqual(JSON.parse(JSON.stringify(PF.mockupOf([{ name: 'ui', digest: C }], list))),
    { why: 'The mockup `ui` was saved again after the batch was filed with it, so the map does not show it.' });
  assert.equal(PF.mockupOf([{ name: 'ui', digest: A }, { name: 'v2', digest: C }], list).v.name, 'ui', 'the same digest is drawn');
});

// Bug it catches: plan list refuses a batch whose mockup the version limit removed, and the map then drew the newest
// mockup with No issue chips, as if the batch named it.
test('plan map mapOf: a refused batch draws no mockup and says why', () => {
  const r = PF.mapOf([{ name: 'v11', digest: C }], { list: [], refused: true });
  assert.equal(r.v, undefined, 'the newest is not drawn');
  assert.match(r.why, /^The stored batch is refused, so the map shows no mockup\. Run preflight/);
});

// Bug it catches: when a draft batch names a mockup the version limit removed (v1), plan list refused the batch and
// the map told the user to run preflight instead of naming the missing mockup directly.
test('plan map batchOf and mapOf: a refused batch naming a missing mockup reports that mockup directly', () => {
  const b = PF.batchOf({ batch: 'refused', batchMissingMockup: 'v1' });
  assert.equal(b.refused, true);
  assert.equal(b.error, '');
  const r = PF.mapOf([{ name: 'v11', digest: C }], b);
  assert.equal(r.v, undefined);
  assert.equal(r.why, 'The batch names the mockup `v1`, which the plan no longer has.');
  const bad = PF.batchOf({ batch: 'refused', batchMissingMockup: '../etc' });
  assert.notEqual(bad.error, '', 'an invalid mockup name shape is refused');
});

// Bug it catches: a batch item whose digest is not a sha256, or differs from @1's, was read, so the map compared
// the version with a digest the engine did not give.
test('plan map batchOf: the batch mockup digest is a sha256, the same on each issue', () => {
  const ok = (two) => PF.batchOf({ batch: [item(1), item(2, two)] }).error === '';
  assert.ok(ok({}));
  assert.ok(!ok({ batchMockupSha: C }), 'another digest than @1');
  assert.notEqual(PF.batchOf({ batch: [item(1, { batchMockupSha: 'x' }), item(2, { batchMockupSha: 'x' })] }).error, '', 'not a sha256');
  assert.ok(!ok({ batchMockup: null, batchMockupSha: null }), 'no mockup on @2 only');
});

// Bug it catches (review E2 of #3600, E1 of #4654): renderKey left out readDoc()'s mockup cache state, so a delayed
// mockup read never triggered a redraw after the draft read finished (or on a filing-only or pre-draft plan with a mockup).
test('PLAN_FILE.docState: transitions unread -> loading -> ready, failed and retry across readDoc', async () => {
  let resolveFetch;
  const localCtx = { window: { AbortController, setTimeout, clearTimeout, DASH_APP: { goLogin: (r) => r },
    fetch: () => new Promise((r) => { resolveFetch = r; }) } };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-state.js', import.meta.url), 'utf8'), localCtx);
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-file.js', import.meta.url), 'utf8'), localCtx);
  const LPF = localCtx.window.PLAN_FILE;
  const okRes = (text) => ({ ok: true, headers: new Map([['Content-Type', 'text/plain; charset=utf-8']]), text: async () => text });

  assert.equal(LPF.docState('sample', null), null);
  assert.equal(LPF.docState('sample', { id: '0123456789ab', batch: null, filing: null, mockups: [] }), null);
  assert.equal(LPF.docState('sample', { id: '0123456789ab', batch: null, filing: null, mockups: [{ name: 'ui', sha256: A }] }), 'unread');
  const filingOnly = { id: '0123456789ab', batch: null, filing: { state: 'done', reason: null, running: false, issues: [] }, mockups: [{ name: 'ui', sha256: A }] };
  assert.equal(LPF.docState('sample', filingOnly), 'unread');

  const plan = { id: '0123456789ab', batch: [item(1)], mockups: [{ name: 'ui', sha256: A }] };
  assert.equal(LPF.docState('sample', plan), 'unread', 'unread before readDoc starts');
  let doneCount = 0;
  LPF.readDoc('sample', plan, { name: 'ui', digest: A }, () => { doneCount += 1; });
  assert.equal(LPF.docState('sample', plan), 'loading', 'loading while readDoc fetch is in flight');
  resolveFetch(okRes('<button>Save</button>'));
  await new Promise((r) => setImmediate(r));
  assert.equal(doneCount, 1, 'readDoc invokes done callback when fetch finishes');
  assert.equal(LPF.docState('sample', plan), 'ready', 'ready once readDoc resolves');

  const failPlan = { id: '0123456789ab', batch: [item(1, { batchMockup: 'v2', batchMockupSha: C })], mockups: [{ name: 'v2', sha256: C }] };
  assert.equal(LPF.docState('sample', failPlan), 'unread');
  LPF.readDoc('sample', failPlan, { name: 'v2', digest: C }, () => { doneCount += 1; });
  assert.equal(LPF.docState('sample', failPlan), 'loading');
  resolveFetch({ ok: false, status: 503 });
  await new Promise((r) => setImmediate(r));
  assert.deepEqual(JSON.parse(JSON.stringify(LPF.docState('sample', failPlan))), ['failed', 'the server answered 503']);
  assert.equal(LPF.docState('sample', { ...failPlan }), 'retry', 'a later plan snapshot retries a failed mockup read');
});
