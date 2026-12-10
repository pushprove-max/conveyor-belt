// SPDX-License-Identifier: Apache-2.0
// More of dashboard-logic.tests-mutation.test.mjs: when a Mutation check asked here stops showing Queued
// (parts/tests-mutation.js mutAsk, mutQueued). The part runs with the shared names it takes from panels/tests.js as
// plain stubs and a plain-data h, so no page is needed.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const el = (tag, cls, text) => ({ tag, cls, text, kids: [], dataset: {}, append(...x) { this.kids.push(...x); }, setAttribute() {} });
let heard = null;  // the next answer say() gives, other than "Sending…"
const S = {
  mutAsked: new Map(), started: new Map(), notes: new Map(), d: { repo: 'r' }, from: 'tests', busy: false,
  ctx: { h: el, now: () => Date.parse('2026-01-01T00:00:10Z'), when: (iso) => iso, refusal: (t) => t,
    post: () => Promise.resolve({ ok: true, status: 200, headers: null, text: () => Promise.resolve('queued') }) },
};
const shared = {
  S, ACTS: {}, WAIT: 'wait', SENDING: 'sending', FILES_MAX: 20,
  num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null),
  obj: (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null),
  list: (v) => (Array.isArray(v) ? v : []),
  dk: (f) => f, draw() {}, actions: () => [],
  say: (t) => { if (t !== 'Sending…' && heard) heard(t); },
};
let api;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/tests-mutation.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn(shared); } } }, Intl });

// Bug it catches: an ask cleared only by a change of its check's at, state or end: a check that went on and paused
// again before the next snapshot (same at, still stopped, no end, one more mutant tried) stayed Queued, not Paused.
test('mutState: a resumed check that paused again before a snapshot is Paused, not Queued', async () => {
  const stopped = { state: 'stopped', at: '2026-01-01T00:00:01Z', tried: 1, of: 3, reason: 'a card needs a test slot' };
  const out = new Promise((resolve) => { heard = resolve; });
  api.mutAsk([{ file: 'a.test.sh', mutation: stopped }], true);
  await out;
  assert.match(api.mutState({ file: 'a.test.sh', mutation: stopped }), /^Queued/, 'the snapshot from before the check went on');
  assert.match(api.mutState({ file: 'a.test.sh', mutation: { ...stopped, tried: 2 } }), /^Paused for a card: .*mutant 3 of 3/);
});
