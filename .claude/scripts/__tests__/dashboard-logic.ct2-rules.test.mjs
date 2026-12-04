// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination, with no page: the Lanes row in short (parts/rules-lanes.js lanesBrief), the
// starting shape the lanes are and each lane's kinds. What the Rules view draws with it: dashboard-view.ct2-rules-a.test.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/rules-lanes.js', import.meta.url), 'utf8');
// The part as panels/rules.js asks for it, given the two helpers lanesBrief uses: rules.js's list and plural, which
// are not exported, so the same one-line forms here. The part's load adds an Escape listener: a stub document takes it.
const L = (() => {
  let make = null;
  const win = { DASH_APP: { part: (name, f) => { make = f; } } };
  new Function('window', 'document', SRC)(win, { addEventListener() {} });
  return make({ list: (v) => (Array.isArray(v) ? v : []), plural: (k, one, many) => `${k} ${k === 1 ? one : many}` });
})();
const brief = (c, cap) => { const b = L.lanesBrief(c, cap); return [b.shape, b.each]; };

// Bugs it catches: a short form missing with no lanes in the record (a stale or empty control), or with a lanes field
// that is not a list.
test('lanesBrief: no lanes, or lanes that are not a list, are every lane open', () => {
  assert.deepEqual(brief({}, 3), ['All open', 'Card 1: open · Card 2: open · Card 3: open']);
  assert.deepEqual(brief({ lanes: [] }, 2), ['All open', 'Card 1: open · Card 2: open']);
  assert.deepEqual(brief({ lanes: 'test' }, 2), ['All open', 'Card 1: open · Card 2: open']);
  assert.deepEqual(brief(null, 2), ['All open', 'Card 1: open · Card 2: open']);
});

// Bug it catches: a short form that names a starting shape the lanes are not (the planner's buttons read the same
// lookup), or none they are.
test('lanesBrief: the lanes named by the starting shape they are, else Custom', () => {
  assert.deepEqual(brief({ lanes: [[], [], [], ['test', 'red']] }, 4), ['One kept for test fixes', 'Card 1: open · Card 2: open · Card 3: open · Card 4: 2 kinds']);
  assert.deepEqual(brief({ lanes: [['issue'], ['followup'], ['test', 'red']] }, 3), ['A lane a kind', 'Card 1: 1 kind · Card 2: 1 kind · Card 3: 2 kinds']);
  assert.deepEqual(brief({ lanes: [['test', 'red'], [], [], []] }, 4), ['Custom', 'Card 1: 2 kinds · Card 2: open · Card 3: open · Card 4: open'], 'the kept lane not last');
});

// Bug it catches: a stale record's kind the Board does not know counted as a kind, or a kind listed twice counted twice.
test('lanesBrief: an unknown kind or a kind twice is not counted', () => {
  assert.deepEqual(brief({ lanes: [['issue', 'bogus'], ['test', 'test']] }, 2), ['Custom', 'Card 1: 1 kind · Card 2: 1 kind']);
  assert.deepEqual(brief({ lanes: [['bogus'], []] }, 2), ['All open', 'Card 1: open · Card 2: open'], 'only unknown kinds: an open lane');
});

// Bug it catches: every one of up to 100 lanes listed on one line; lanes past the cap counted.
test('lanesBrief: the first six lanes, then how many more; none past the cap', () => {
  assert.deepEqual(brief({ lanes: [['issue'], ['followup']] }, 8), ['Custom', 'Card 1: 1 kind · Card 2: 1 kind · Card 3: open · Card 4: open · Card 5: open · Card 6: open · 2 more']);
  assert.deepEqual(brief({ lanes: Array(6).fill([]) }, 6)[1].endsWith('Card 6: open'), true, 'six lanes: no "more"');
  assert.deepEqual(brief({}, 100)[1].endsWith('Card 6: open · 94 more'), true);
  assert.deepEqual(brief({ lanes: [[], [], ['heal']] }, 2), ['All open', 'Card 1: open · Card 2: open'], 'a lane past the cap');
});

// Bug it catches: at 1 card at once, the record's lanes shown, though the one lane runs every kind.
test('lanesBrief: one card at once is one open lane, whatever the record', () => {
  assert.deepEqual(brief({ lanes: [['issue']] }, 1), ['All open', 'Card 1: open']);
  assert.deepEqual(brief({ lanes: [['issue']] }, 0), ['All open', 'Card 1: open']);
});
