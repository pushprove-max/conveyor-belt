// SPDX-License-Identifier: Apache-2.0
// The order of Queue forecast's "Builds next, in this order" (parts/rules-produce.js nextPlan), run as plain data:
// the issues and the ready cards with no GitHub issue, where pick takes them. And Order first's releases and their
// Undo (bulk), with the answer post() (parts/rules-moves.js) gives them.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (f) => readFileSync(new URL(`../../dashboard/${f}`, import.meta.url), 'utf8');
// One global, as the page has: app-followups.js sets DASH_FOLLOWUPS (the pick place of a card) on it, and
// rules-produce.js gives its part to DASH_APP.part, which these rules do not use.
const ctx = vm.createContext({ DASH_APP: { part: () => {} } });
ctx.window = ctx;
vm.runInContext(read('parts/app-followups.js'), ctx);
vm.runInContext(read('parts/rules-produce.js'), ctx);
const { nextPlan } = ctx.DASH_PRODUCE_RULES;
// The plan as text, in an array of this realm (the vm's arrays are not deepEqual to this one's).
const said = (plan) => Array.from(plan, (p) => (p.cards ? p.cards.map((x) => x.card).join(',') : `#${p.issue.issue}`));

// Bug it catches: with the pins [C, 7, 5], #7 waiting on #5 and C and #5 ready, Builds next drew #7, C, #5: card C went
// in only when the list reached the ready pinned issue #5, though pick takes C first.
test('nextPlan: a card pinned before a waiting pinned issue comes before that issue', () => {
  const i7 = { issue: 7, waitsFor: [5] }, i5 = { issue: 5 }, c = { card: 'C' };
  assert.deepEqual(said(nextPlan([i7, i5], [i5], [c], ['C', 7, 5])), ['C', '#7', '#5']);
});

// Order first (bulk('order'), parts/rules-produce.js) run through its part, with run() caught: the steps it sends and
// the Undo it keeps. RELEASE_MAX 50, as the page's (panels/rules.js).
function orderFirst(issues) {
  let factory = null;
  const c = vm.createContext({ DASH_APP: { part: (name, f) => { if (name === 'rules-produce') factory = f; } } });
  c.window = c;
  vm.runInContext(read('parts/app-followups.js'), c);
  vm.runInContext(read('parts/rules-produce.js'), c);
  const sent = {}, rec = { mode: 'run', order: [], held: issues.map(Number) };
  const list = (v) => (Array.isArray(v) ? v : []);
  const { bulk } = factory({ RELEASE_MAX: 50, S: { picked: new Set() }, list, ctl: () => rec, plural: (n, a, b) => `${n} ${n === 1 ? a : b}`,
    say: () => {}, run: (steps, what, done, back) => Object.assign(sent, { steps, back }) });
  bulk('order', issues.map((n) => ({ issue: Number(n), plainHold: true })));
  return sent;
}
const nums = (a, b) => Array.from({ length: b - a + 1 }, (_, i) => String(a + i));
const plainSaid = (ns) => `conveyor: control release --plain${ns.map((n) => ` ${n}`).join('')}: saved`;
const plain = (v) => JSON.parse(JSON.stringify(v));  // the vm's arrays as this realm's

// Bug it catches: Order first of 51 held issues sends two releases of at most 50. Another tab queues #51 after the
// first release's answer and before the second release: the host skips #51 under its lock and answers success. The
// Board counted #51 as released (the record no longer held it), so Undo held #51 again and undid the other tab's Queue.
test('bulk order: Undo does not hold again an issue another tab queued between two releases', () => {
  const all = nums(1, 51), { steps, back } = orderFirst(all);
  const first = steps[0][2]({ rec: { mode: 'run', order: all.map(Number), held: all.map(Number) } });
  assert.deepEqual(plain(first.map((s) => s.slice(0, 2))), [['release', ['--plain', ...nums(1, 50)]]]);
  const second = first[0][2]({ rec: { mode: 'run', held: [51] }, said: plainSaid(nums(1, 50)) });
  assert.deepEqual(plain(second.map((s) => s.slice(0, 2))), [['release', ['--plain', '51']]]);
  // The other tab's Queue took #51 first: this release released none, and the host's line names none.
  assert.deepEqual(plain(second[0][2]({ rec: { mode: 'run', held: [] }, said: plainSaid([]) })), []);
  const holds = plain(back.filter((s) => s[0] === 'hold'));
  assert.deepEqual(holds, [['hold', nums(1, 50)]], `the Undo holds ${JSON.stringify(holds)}`);
});

// Bug it catches: post() (parts/rules-moves.js) read the two-line answer of release --plain (the host's line, then the
// record: dashboard_server_handler.py) as one JSON text, so the step had no record and no line that names the issues
// released, and bulk order counted none.
test('post: release --plain gives the host line as said and the record as rec', async () => {
  let factory = null;
  const c = vm.createContext({ DASH_APP: { part: (name, f) => { if (name === 'rules-moves') factory = f; } } });
  c.window = c;
  vm.runInContext(read('parts/rules-moves.js'), c);
  const answer = `${plainSaid(['7'])}\n{"mode":"run","held":[]}`;
  const response = { ok: true, status: 200, headers: { get: () => null }, text: async () => answer };
  const { post } = factory({ ROWCOPY: { healbatch: ['Heals batch'] }, list: (v) => (Array.isArray(v) ? v : []),
    S: { ctx: { post: async () => response } } });
  const res = await post('release', ['--plain', '7'], 'o/r');
  assert.deepEqual(plain({ said: res.said, rec: res.rec }), { said: plainSaid(['7']), rec: { mode: 'run', held: [] } });
});
