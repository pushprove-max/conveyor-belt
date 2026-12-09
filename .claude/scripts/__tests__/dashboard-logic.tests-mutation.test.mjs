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
  S, ACTS: { run: 'Run this file now', 'suite-plan': 'Suite speed plan' }, ID: /^[0-9a-f]{12}$/, WAIT: 'wait', SENDING: 'sending',
  num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null),
  obj: (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null),
  list: (v) => (Array.isArray(v) ? v : []),
  dk: (f) => f, draw() {}, actions: () => [], tmodel: () => 'm',
  say: (t) => { if (t !== 'Sending…' && heard) heard(t); },
};
let api;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/tests-mutation.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn(shared); } } }, Intl });
const textOf = (parts) => parts.map((p) => p.text).join(' ');

// Bug it catches: a check asked here that resumed a stopped one (its at older than the ask) stayed Queued after it
// ended done, as the ask was cleared only by the record's at.
test('mutState: a resumed check that ended after the ask is Done, not Queued', () => {
  S.mutAsked.set('a.test.sh', Date.parse('2026-01-01T00:00:05Z'));
  const f = { file: 'a.test.sh', mutation: { state: 'done', at: '2026-01-01T00:00:01Z', end: '2026-01-01T00:00:08Z', killed: 2, of: 3 } };
  assert.match(api.mutState(f), /^Done /);
  assert.equal(S.mutAsked.has('a.test.sh'), false);
});

// Bug it catches: a markdown heading of four words or more ("## Why split this file") was quoted as the judge's reason.
test('reasonOf: a heading is never the reason', () => {
  assert.equal(api.reasonOf('## Why split this file\nIt holds two areas of cases. More.\nVERDICT: split'), 'It holds two areas of cases.');
});

// Bug it catches: a suite plan's stop (no file) said "Stop sent: Suite speed plan, null."
test('stop: a suite plan with no file says its name alone', async () => {
  S.ctx.post = () => Promise.resolve({ ok: true, status: 200, headers: null, text: () => Promise.resolve('stopping') });
  const out = said();
  api.stop({ action: 'suite-plan', id: 'abcdefabcdef', file: null });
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
