// SPDX-License-Identifier: Apache-2.0
// The Benchmarks tab drawn in place (#1940, part 6 of #1930; panels/bench.js draw, ctx.patch): when the tab reads its
// runs again, each arm's row of Plan a run (by its arm) stays the node it is and shows its new state, only the arms that
// came or left are added or taken out, and no replaceChildren is called on the panel's body or a kept row. Bug it
// catches: each draw built the whole tab anew, so it flashed and the row the owner was on lost the focus. (A new run
// shows "Reading the run …" until its tasks are read: a state of the page, drawn anew, so the arms are the rows here.)
// The other panels of #1940: dashboard-inplace.test.mjs. Shared setup: dashboard-view.helpers.mjs (BH).
import assert from 'node:assert/strict';
import { boot, settle, next, clone, cases, BH } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const rowsOf = (body) => new Map(Array.from(body.querySelectorAll('tr[data-arm]'), (n) => [n.dataset.key, n]));
// Each call of replaceChildren on a node on the page from now on: the node it was called on.
function spy(w) {
  const own = w.Element.prototype.replaceChildren, on = [];
  w.Element.prototype.replaceChildren = function (...a) { if (this.isConnected) on.push(this); return own.apply(this, a); };
  return on;
}
// A snapshot whose guard moved: the tab reads its runs again (readHist) and draws what it read.
async function reread(w, d, n) {
  const x = clone(d);
  x.panels.bench.data.guard = { moved: n };
  next(w, x);
  await settle(); await settle();
}
const where = (n) => n.className || n.tagName;

test('bench: runs read again keep each arm row in place, and add and take out only the arms that came or left', async () => {
  const w = boot({ tab: 'bench' }), set = BH.few(), d = BH.open(w, set);
  await settle(); await settle();
  BH.go(w, 'plan');
  const body = BH.bp(w).querySelector('.panel-body'), was = rowsOf(body);
  assert.ok(was.size >= 2 && was.has('arm:solo'), `Plan a run lists the arms, solo among them: ${[...was.keys()]}`);
  const name = was.get('arm:conveyor').children[1], calls = spy(w);
  const inKept = (n) => n === body || [...was.values()].some((row) => row.contains(n));

  // The Conveyor arm's check expired: each row and the arm's name cell stay the nodes they were, with its new state.
  set.hist.arms = set.hist.arms.map((a) => (a.name === 'conveyor' ? { ...a, state: 'expired' } : a));
  await reread(w, d, 1);
  const now = rowsOf(body);
  assert.deepEqual([...now.keys()], [...was.keys()], 'the same arms');
  for (const [k, row] of was) assert.equal(now.get(k), row, `the row of ${k} is the node it was`);
  assert.equal(was.get('arm:conveyor').children[1], name, 'the name cell of the row kept is the node it was');
  assert.match(was.get('arm:conveyor').textContent, /expired/, `the row kept shows its new state: ${was.get('arm:conveyor').textContent}`);
  assert.deepEqual(calls.filter(inKept).map(where), [], 'no replaceChildren on the body or a kept row');

  // One arm leaves and one comes: only those rows change, and no node is taken out and put back.
  calls.length = 0;
  const removed = [], moves = new w.MutationObserver((ms) => ms.forEach((m) => removed.push(...m.removedNodes)));
  moves.observe(body, { childList: true, subtree: true });
  set.hist.arms = set.hist.arms.filter((a) => a.name !== 'solo').concat({ ...set.hist.arms.find((a) => a.name === 'solo'), name: 'solo-haiku', label: 'solo-haiku' });
  await reread(w, d, 2);
  removed.push(...moves.takeRecords().flatMap((m) => Array.from(m.removedNodes)));
  assert.deepEqual(removed.filter((n) => n.isConnected).map(where), [], 'no node is moved when arms come and leave');
  const after = rowsOf(body), keys = [...after.keys()];
  assert.deepEqual(keys.filter((k) => !was.has(k)), ['arm:solo-haiku'], `only the arm that came is added: ${keys}`);
  assert.deepEqual([...was.keys()].filter((k) => !after.has(k)), ['arm:solo'], `only the arm that left is taken out: ${keys}`);
  for (const [k, row] of after) if (was.has(k)) assert.equal(row, was.get(k), `the row of ${k} is the node it was`);
  assert.deepEqual(calls.filter(inKept).map(where), [], 'no replaceChildren on the body or a kept row');
});

// Bug it catches: a Scoreboard table row with no run, arm or task id (the few-tasks tables) was matched by place, so
// when the first arm left, its node was given the next arm's figures and the next arm's node was taken out.
test('bench: when the first arm of a Scoreboard table leaves, each arm row after it stays the node it was', async () => {
  const w = boot({ tab: 'bench' }), set = BH.few(), d = BH.open(w, set);
  await settle(); await settle();
  BH.go(w, 'score');
  const body = BH.bp(w).querySelector('.panel-body'), rows = () => Array.from(body.querySelectorAll('table:not(.bench-leader) tr[data-key^="row:"]'));
  const was = rows(), gone = 'conveyor-codex-claude';
  assert.equal(was[0] && was[0].dataset.key, 'row:Conveyor, Codex builds v1.7.0', `the first row is the arm that leaves: ${was.map((r) => r.dataset.key)}`);
  set.hist.runs.forEach((r) => { r.arms = r.arms.filter((a) => a !== gone); r.cols = r.cols.filter((c) => c.arm !== gone); });
  await reread(w, d, 3);
  const now = rows();
  assert.deepEqual(now.map((r) => r.dataset.key), was.slice(1).map((r) => r.dataset.key), 'only the arm that left is taken out');
  now.forEach((r, i) => assert.equal(r, was[i + 1], `the row ${r.dataset.key} is the node it was`));
});
