// SPDX-License-Identifier: Apache-2.0
// The Rules › Lanes forecast rules (parts/rules-lanes.js slotsNow, laneFlow and laneIdle), run as plain data with no
// page: how many slots the cap leaves when a card is landing, and when a free lane waits on a full belt rather than
// having none of its kinds queued.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

let factory = null;
const S = { d: {} };
const c = vm.createContext({
  document: { addEventListener() {} },
  DASH_APP: { part: (n, f) => { if (n === 'rules-lanes') factory = f; } },
});
c.window = c;
vm.runInContext(readFileSync(new URL('../../dashboard/parts/app-followups.js', import.meta.url), 'utf8'), c);
vm.runInContext(readFileSync(new URL('../../dashboard/parts/rules-lanes.js', import.meta.url), 'utf8'), c);
const { slotsNow, laneFlow, laneIdle, queueNow } = factory({ S, ctl: () => S.d.control, list: (v) => (Array.isArray(v) ? v : []) });

test('opening Card 2 starts the P0 issue ahead of the test that fit the saved lanes', () => {
  const control = { cap: 2, lanes: [['issue'], ['test']] }, busy = new Set([0]);
  S.d = { control, building: 1, queue: [
    { issue: 9, p: 'P2', title: 'Flaky test: x', cardKind: 'test', pick: 0, previewPick: 1 },
    { issue: 5, p: 'P0', cardKind: 'issue', pick: 1, previewPick: 0 },
  ] };
  const starts = (lanes) => laneFlow(lanes, control.cap, false, queueNow(), busy, slotsNow(control.cap, busy))
    .flow.find((f) => f.to === 1).x.x.issue;
  assert.equal(starts(control.lanes), 9);
  assert.equal(starts([['issue'], []]), 5);
});

// Bug it catches: a card that lands keeps its lane (busy: Card 2) but the loop does not count it against the cap
// (building 0, offcap() in conveyor/lib/run.sh): the forecast took the held lane for a full belt, though the loop
// starts a card on Card 1.
test('slotsNow and laneFlow: at 1 card at once with a card landing on Card 2, Card 1 starts the first queued card', () => {
  const busy = new Set([1]), queue = [{ kind: 'issue' }, { kind: 'test' }];
  S.d = { building: 0 };
  const slots = slotsNow(1, busy);
  assert.equal(slots, 1, 'the landing card takes no slot');
  const { flow, wants } = laneFlow([[]], 1, false, queue, busy, slots);
  assert.deepEqual(flow.map((f) => f.to), [0, 'wait'], 'Card 1 starts the first queued card');
  assert.doesNotMatch(laneIdle(0, busy, slots, wants), /the belt is full/);
  // With a card still building on Card 2 (building 1), or no building count in the snapshot, the belt is full.
  S.d = { building: 1 };
  assert.equal(slotsNow(1, busy), 0);
  S.d = {};
  assert.equal(slotsNow(1, busy), 0);
  const full = laneFlow([[]], 1, false, queue, busy, 0);
  assert.deepEqual(full.flow.map((f) => f.to), ['wait', 'wait']);
  assert.equal(full.wants(0), true);
  assert.match(laneIdle(0, busy, 0, full.wants), /the belt is full/);
});

// Bug it catches: with the belt over a lowered cap and only a test fix queued, which no lane runs, the free Card 1
// said it waited for a card on the belt to end, while the same preview kept the test fix in the queue for good.
test('laneFlow and laneIdle: a free lane with nothing of its kinds queued does not wait on the full belt', () => {
  const lanes = [['issue'], ['issue']], busy = new Set([1, 2]);
  S.d = { building: 2 };
  const slots = slotsNow(2, busy);
  assert.equal(slots, 0);
  const { flow, wants } = laneFlow(lanes, 2, false, [{ kind: 'test' }], busy, slots);
  assert.equal(wants(0), false, 'Card 1 runs only issues, not the queued test fix');
  assert.equal(laneIdle(0, busy, slots, wants), 'nothing it runs is queued');
  assert.deepEqual(flow.map((f) => f.to), ['never'], 'the test fix stays in the queue');
  // When a card of its kind is queued (or lending is on), the free lane waits on the full belt.
  const waiting = laneFlow(lanes, 2, false, [{ kind: 'issue' }], busy, slots);
  assert.equal(waiting.wants(0), true);
  assert.match(laneIdle(0, busy, slots, waiting.wants), /the belt is full/);
  const lending = laneFlow(lanes, 2, true, [{ kind: 'test' }], busy, slots);
  assert.equal(lending.wants(0), true);
  assert.match(laneIdle(0, busy, slots, lending.wants), /the belt is full/);
});
