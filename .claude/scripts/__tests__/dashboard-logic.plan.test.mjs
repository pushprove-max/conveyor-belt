// SPDX-License-Identifier: Apache-2.0
// The Plan stepper's stage rules (parts/ct-shell-rules.js, window.CT_SHELL.planStages), called with plain data: which
// stages are done and open from the saved artifacts alone, and the stage shown for the one asked for.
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
const ARTS = ['plan', 'decision', 'mockup', 'review', 'filed'];  // the artifact of stages 1 to 5, in order

// Bug it catches: a stage marked done or opened from the stage asked for rather than from the saved artifacts, or a
// stage opened while one before it has no artifact (a later artifact saved past a gap).
test('planStages: each stage opens only once every earlier stage has its artifact', () => {
  for (let k = 0; k <= ARTS.length; k += 1) {
    const saved = Object.fromEntries(ARTS.slice(0, k).map((a) => [a, true]));
    const r = plain(CT.planStages(saved, 5));
    assert.deepEqual(r.stages.map((s) => [s.n, s.done, s.open]),
      ARTS.map((_, i) => [i + 1, i < k, i <= k]), `the first ${k} artifacts saved`);
    assert.equal(r.met, k, `met with the first ${k} artifacts saved`);
  }
  const gap = plain(CT.planStages({ plan: true, decision: true, review: true, filed: true }, 5));
  assert.deepEqual(gap.stages.map((s) => s.open), [true, true, true, false, false], 'a saved review does not open stage 4 with no mockup');
  assert.deepEqual(gap.stages.map((s) => s.done), [true, true, false, true, true]);
  // Past the gap: stage 3 is shown, not stage 4 from the 4 artifacts saved; met counts each saved artifact, not only the
  // 2 before the gap.
  assert.equal(gap.at, 3, 'stage 5 asked for past a missing mockup shows stage 3');
  assert.equal(gap.met, 4, 'met counts the saved review and filing past the gap');
  assert.equal(plain(CT.planStages({ plan: 'true' }, 5)).stages[1].open, false, 'only true is a saved artifact');
});

// Bug it catches: the stepper shows a stage past the last open one (its way forward not shut), or an invalid stage
// number (0, 6, a fraction, a string) opens some stage other than 1.
test('planStages: a stage past the last open is cut back to it, an invalid stage number is 1', () => {
  const two = { plan: true, decision: true };  // stages 1 to 3 open
  assert.deepEqual([1, 2, 3, 4, 5].map((n) => CT.planStages(two, n).at), [1, 2, 3, 3, 3]);
  assert.equal(CT.planStages({}, 5).at, 1, 'nothing saved: only stage 1 is open');
  const all = Object.fromEntries(ARTS.map((a) => [a, true]));
  [0, -1, 6, 2.5, '3', 'x', null, undefined, NaN].forEach((n) => assert.equal(CT.planStages(all, n).at, 1, `stage ${String(n)}`));
});
