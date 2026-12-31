// SPDX-License-Identifier: Apache-2.0
// The Tests panel's mutation checks and row actions (parts/tests-mutation.js), run with the shared names it takes from
// panels/tests.js as plain stubs and a plain-data h, so no page is needed.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const el = (tag, cls, text) => ({ tag, cls, text, kids: [], dataset: {}, append(...x) { this.kids.push(...x); }, setAttribute() {} });
let heard = null;  // the next answer say() gives, other than "Sending…"
const said = () => new Promise((resolve) => { heard = resolve; });
const S = {
  mutAsked: new Map(), started: new Map(), open: new Set(), stopping: new Set(), d: { repo: 'r' }, from: 'tests', busy: false,
  ctx: { h: el, now: () => Date.parse('2026-01-01T00:00:10Z'), when: (iso) => iso, refusal: (t) => t, post: null },
};
const shared = {
  button: (text, cls, act, label, click) => ({ click }),
  S, ACTS: { run: 'Run this file now', 'suite-plan': 'Suite speed plan' }, ID: /^[0-9a-f]{12}$/, WAIT: 'wait', SENDING: 'sending', FILES_MAX: 20,
  num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null),
  obj: (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null),
  list: (v) => (Array.isArray(v) ? v : []),
  dk: (f) => f, draw() {}, actions: () => [], tmodel: () => 'm',
  say: (t) => { if (t !== 'Sending…' && heard) heard(t); },
};
let api;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/tests-mutation.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { update: { adminOnly: (b) => b }, part: (name, fn) => { api = fn(shared); } } }, Intl });
const textOf = (parts) => parts.map((p) => p.text).join(' ');

// Bug it catches: a check asked here that resumed a stopped one (its at older than the ask) stayed Queued after it
// ended done: the ask, timed by the browser's clock (00:00:10 here), was cleared only by an at or end of the build
// machine's clock after it, so a browser clock ahead of the build machine's (end 00:00:08) kept it Queued for good.
test('mutState: a resumed check that ended after the ask is Done, not Queued, whatever the two clocks say', async () => {
  S.ctx.post = () => Promise.resolve({ ok: true, status: 200, headers: null, text: () => Promise.resolve('queued') });
  const stopped = { state: 'stopped', at: '2026-01-01T00:00:01Z', tried: 1, of: 3, reason: 'a card needs a test slot' };
  const out = said();
  api.mutAsk([{ file: 'a.test.sh', mutation: stopped }], true);
  await out;
  assert.match(api.mutState({ file: 'a.test.sh', mutation: stopped }), /^Queued/, 'the snapshot from before the check went on');
  const f = { file: 'a.test.sh', mutation: { state: 'done', at: '2026-01-01T00:00:01Z', end: '2026-01-01T00:00:08Z', killed: 2, of: 3 } };
  assert.match(api.mutState(f), /^Done /);
  assert.equal(S.mutAsked.has('a.test.sh'), false);
});

// Bug it catches: an ask cleared only by a change of its check's at, state or end: a check that went on and paused
// again before the next snapshot (same at, still stopped, no end, one more mutant tried) stayed Queued, not Paused.
test('mutState: a resumed check that paused again before a snapshot is Paused, not Queued', async () => {
  S.ctx.post = () => Promise.resolve({ ok: true, status: 200, headers: null, text: () => Promise.resolve('queued') });
  const stopped = { state: 'stopped', at: '2026-01-01T00:00:01Z', tried: 1, of: 3, reason: 'a card needs a test slot' };
  const out = said();
  api.mutAsk([{ file: 'a.test.sh', mutation: stopped }], true);
  await out;
  assert.match(api.mutState({ file: 'a.test.sh', mutation: stopped }), /^Queued/, 'the snapshot from before the check went on');
  assert.match(api.mutState({ file: 'a.test.sh', mutation: { ...stopped, tried: 2 } }), /^Paused for a card: .*mutant 3 of 3/);
  assert.equal(S.mutAsked.has('a.test.sh'), false);
});

// Bug it catches: a markdown heading of four words or more ("## Why split this file") was quoted as the judge's reason.
test('reasonOf: a heading is never the reason', () => {
  assert.equal(api.reasonOf('## Why split this file\nIt holds two areas of cases. More.\nVERDICT: split'), 'It holds two areas of cases.');
});

test('Stop sends code audits to their dedicated control instead of testaction stop', async () => {
  const id = '0123456789ab';
  const sent = [];
  S.ctx.post = async (_, body) => {
    sent.push([body.action, ...body.args]);
    return { ok: true, text: async () => 'stopping' };
  };
  for (const action of ['ssot-audit', 'fallback-audit', 'guard-audit', 'deadcode-audit', 'contract-audit', 'pattern-scan', 'suite-plan', 'run']) {
    const out = said();
    api.stopButton({ action, id }, 'Stop').click();
    await out;
  }
  assert.deepEqual(sent, [
    ['ssot-audit-stop', id], ['fallback-audit-stop', id], ['guard-audit-stop', id], ['deadcode-audit-stop', id],
    ['contract-audit-stop', id], ['pattern-scan', 'stop', id], ['suite-plan', 'stop', id], ['testaction', 'stop', id],
  ]);
});

// Bug it catches: a suite plan's stop (no file) said "Stop sent: Suite speed plan, null."
test('stop: a suite plan with no file says its name alone', async () => {
  S.ctx.post = () => Promise.resolve({ ok: true, status: 200, headers: null, text: () => Promise.resolve('stopping') });
  const out = said();
  api.stopButton({ action: 'suite-plan', id: 'abcdefabcdef', file: null }, 'Stop').click();
  assert.equal(await out, 'Stop sent: Suite speed plan. stopping');
});

// Bug it catches: a Run whose 200 lost its body was shown running with a timer, though the engine may only have
// queued it (the ask prints the id either way); it says it was asked until the next snapshot says which.
test('start: an action whose answer was lost is asked, not running', async () => {
  S.ctx.post = () => Promise.resolve({ ok: true, status: 200, headers: null, text: () => Promise.reject(new Error('lost')) });
  const out = said();
  api.start('run', 'b.test.sh');
  assert.doesNotMatch(await out, /^Started/);
  const a = S.started.get('b.test.sh');
  assert.equal(a.state, 'asked');
  assert.match(textOf(api.actNow(a)), /^Asked: /);
});
