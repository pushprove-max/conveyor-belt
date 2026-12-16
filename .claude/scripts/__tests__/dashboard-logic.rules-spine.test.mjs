// SPDX-License-Identifier: Apache-2.0
// The Rules tab's Card Spine picker's rule, data alone (spineDraft(), parts/rules-spine.js): the files picked, what a
// Save sends, their total time and whether it is over the warning limit. The part file is run in a bare context that
// gives it only DASH_APP.part, so no page is built.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

let api = null;
// list and num, as panels/rules.js shares them; median, the middle run time (DASH_APP.median), for filesOf().
const shared = { list: (v) => (Array.isArray(v) ? v : []), num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null) };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/rules-spine.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn(shared); }, median: (xs) => (xs.length ? xs[0] : null) } } });
// Its objects come from the other context: copied as plain data, so deepEqual compares values, not prototypes.
const spineDraft = (...a) => JSON.parse(JSON.stringify(api.spineDraft(...a)));
const secOf = new Map([['a.test.sh', 60], ['b.test.sh', 50], ['c.test.sh', 20], ['d.test.sh', null]]);

// Bug it catches: a draft that sends a box changed back to the list's value, sends the whole list, or warns at the
// limit itself or not over it (the picker's total over 120 s is drawn in the warning colour).
test('spineDraft: picked, the difference a Save sends, the total and the warning over 120 s', () => {
  const now = ['a.test.sh', 'b.test.sh'];
  assert.deepEqual(spineDraft(now, new Map(), secOf), { picked: now, total: 110, over: false, args: [] });
  assert.deepEqual(spineDraft(now, new Map([['a.test.sh', true], ['c.test.sh', false]]), secOf).args, [], 'a box changed back sends nothing');
  const v = spineDraft(now, new Map([['c.test.sh', true], ['d.test.sh', true], ['b.test.sh', false]]), secOf);
  assert.deepEqual(v, { picked: ['a.test.sh', 'c.test.sh', 'd.test.sh'], total: 80, over: false, args: ['add', 'c.test.sh', 'd.test.sh', 'remove', 'b.test.sh'] });
  assert.equal(spineDraft(['a.test.sh', 'c.test.sh'], new Map([['b.test.sh', true]]), new Map([['a.test.sh', 60], ['b.test.sh', 40], ['c.test.sh', 20]])).over, false, '120 s is not over the limit');
  assert.equal(spineDraft(now, new Map([['c.test.sh', true]]), secOf).over, true, '130 s is over the limit');
});

// Bug it catches (self-heals entry h73589e885fc5): if a checked file disappears from the picker (deleted from main
// while the picker was open, so secOf no longer holds it), Save sent `tests spine add` for the deleted file.
test('spineDraft: drops a pending addition when the file disappears from the picker (absent from secOf)', () => {
  const now = ['a.test.sh'];
  assert.deepEqual(spineDraft(now, new Map([['gone.test.sh', true]]), secOf),
    { picked: ['a.test.sh'], total: 60, over: false, args: [] }, 'deleted file alone leaves nothing to save');
  assert.deepEqual(spineDraft(now, new Map([['gone.test.sh', true], ['c.test.sh', true]]), secOf),
    { picked: ['a.test.sh', 'c.test.sh'], total: 80, over: false, args: ['add', 'c.test.sh'] }, 'keeps valid addition and drops missing file');
});

// Bug it catches: a test file deleted with no Optimize card keeps its row for its runs (removed false), and the picker
// offered it, though `tests spine add` refuses a file main does not track. A row with no tracked (an older engine) stays.
test('filesOf: the picker offers the Spine, then the files on main, not one deleted or removed', () => {
  const t = { files: [{ file: 'gone.test.sh', removed: false, tracked: false, runs: [{ sec: 3 }] }, { file: 'opt.test.sh', removed: true, tracked: false },
    { file: 'b.test.sh', removed: false, tracked: true, runs: [{ sec: 4 }] }, { file: 'old.test.sh', runs: [] }] };
  const sp = { files: ['a.test.sh'], sec: new Map([['a.test.sh', 8]]) };
  assert.deepEqual(JSON.parse(JSON.stringify(api.filesOf(t, sp))), [{ file: 'a.test.sh', sec: 8 }, { file: 'b.test.sh', sec: 4 }, { file: 'old.test.sh', sec: null }]);
});
