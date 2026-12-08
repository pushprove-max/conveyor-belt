// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's shell rules that use no page (parts/ct-shell-rules.js, window.CT_SHELL), called with plain data:
// the destination each key opens, the Action Dock's fold on Plan, and the Plan stepper's stages and saved artifacts.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/ct-shell-rules.js', import.meta.url), 'utf8');
const ctx = { window: { DASH_BENCH_PAGES: [] } };  // the Benchmarks views come from panels/index.js, loaded before it
vm.runInNewContext(src, ctx);
const CT = ctx.window.CT_SHELL;
// Its results copied into this realm: an object of the vm's realm has another Object.prototype, so deepEqual refuses it.
const plain = (x) => JSON.parse(JSON.stringify(x));
const PLAN = { id: '0123456789ab', planRev: 3, state: 'done' };
const SAVED = (o = {}) => ({ decision: false, mockup: false, review: false, filed: false, ...o });

// Bug it catches: Plan put in the middle of DESTS moves a shortcut, 9 opens nothing, or 0 and other keys open one.
test('destByKey: 1 to 8 keep their destinations, 9 is Plan, any other key none', () => {
  assert.deepEqual(['1', '2', '3', '4', '5', '6', '7', '8', '9'].map((k) => CT.destByKey(k)[0]),
    ['live', 'queue', 'belt3d', 'tests', 'selfheals', 'benchmarks', 'telemetry', 'rules', 'plan']);
  ['0', '10', 'n', '', null].forEach((k) => assert.equal(CT.destByKey(k), null, `key ${k}`));
});

// Bug it catches: the dock open over the stepper on entry, a move inside Plan reopening it (so n's choice is lost), or
// a move out of Plan not putting back the state it had before.
test('dockMove: entry to Plan folds and keeps the state, a move in Plan keeps n\'s choice, leaving puts it back', () => {
  const into = CT.dockMove({ open: true, kept: null, at: 'live' }, 'plan');
  assert.deepEqual(plain(into), { open: false, kept: true, at: 'plan' });
  const shown = { ...plain(into), open: true };  // n on Plan
  assert.deepEqual(plain(CT.dockMove(shown, 'plan')), { open: true, kept: true, at: 'plan' });
  assert.deepEqual(plain(CT.dockMove(into, 'queue')), { open: true, kept: null, at: 'queue' });
  assert.deepEqual(plain(CT.dockMove({ open: false, kept: false, at: 'plan' }, 'rules')), { open: false, kept: null, at: 'rules' });
  assert.deepEqual(plain(CT.dockMove({ open: false, kept: null, at: 'live' }, 'tests')), { open: false, kept: null, at: 'tests' });
});

// Bug it catches: a stage marked done or opened from the stage asked for rather than from the saved artifacts, or a
// stage opened while one before it has no artifact.
test('planStages: done from saved alone, each stage open only after the ones before are done, at cut to the last open', () => {
  const none = plain(CT.planStages({}, 4));
  assert.deepEqual(none.stages.map((s) => [s.done, s.open]), [[false, true], [false, false], [false, false], [false, false], [false, false]]);
  assert.equal(none.at, 1);
  assert.equal(none.met, 0);
  const two = plain(CT.planStages({ plan: true, decision: true, review: true }, 5));
  assert.deepEqual(two.stages.map((s) => s.open), [true, true, true, false, false], 'a saved review does not open stage 4 with no mockup');
  assert.equal(two.at, 3);
  assert.equal(two.met, 3);
  assert.equal(CT.planStages({ plan: true }, 'x').at, 1, 'an unknown stage is 1');
});

// Bug it catches: the Board ignored what `plan list` reports saved (Decisions never done after a decision is stored),
// or took a saved of another shape (a string "true", an extra key) as done.
test('planSaved: the record\'s saved flags, only of the shape plansaved() gives', () => {
  assert.deepEqual(plain(CT.planSaved({ ...PLAN, saved: SAVED({ decision: true, review: true }) })),
    { plan: true, decision: true, filed: false, mockup: false, review: true });
  const off = { plan: true, decision: false, filed: false, mockup: false, review: false };
  assert.deepEqual(plain(CT.planSaved(PLAN)), off, 'no saved: an older engine');
  assert.deepEqual(plain(CT.planSaved({ ...PLAN, saved: SAVED({ decision: 'true' }) })), off);
  assert.deepEqual(plain(CT.planSaved({ ...PLAN, saved: { ...SAVED({ decision: true }), more: true } })), off);
  assert.deepEqual(plain(CT.planSaved({ id: 'nope', saved: SAVED({ decision: true }) })), { ...off, plan: false });
  assert.deepEqual(plain(CT.planSaved(null)), { ...off, plan: false });
});
