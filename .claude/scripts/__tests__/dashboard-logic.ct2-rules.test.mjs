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

// The Rules view's Reviews rows, with no page: the review rules in force and the chips of why cards stopped reviewing
// (parts/rules-suite.js reviewsNow and reviewStopChips). What the view draws with them: dashboard-view.rules-reviews.test.mjs.
const R = (() => {
  let make = null;
  new Function('window', fs.readFileSync(new URL('../../dashboard/parts/rules-suite.js', import.meta.url), 'utf8'))({ DASH_APP: { part: (name, f) => { make = f; } } });
  return make({});
})();

// Bugs it catches: a rule the record leaves null read as the default where the pack sets another (the page pressed 3
// while the engine reviews to the pack's 6); the record's value not winning over the pack's; a least over the most
// shown as it is, where the engine reads it as the most; a missing record, pack or odd value (a string, 0, 51, 2.5)
// breaking the row or taken as a value.
test('reviewsNow: the record, else the pack, else 3, 1 and On; a least over the most reads as the most', () => {
  assert.deepEqual(R.reviewsNow({}, null), { max: 3, min: 1, minorStop: true, from: { max: 'default', min: 'default', minorStop: 'default' } });
  assert.deepEqual(R.reviewsNow(undefined, { max: 6, min: 2, minorStop: false }), { max: 6, min: 2, minorStop: false, from: { max: 'pack', min: 'pack', minorStop: 'pack' } });
  assert.deepEqual(R.reviewsNow({ reviewsmax: 12, reviewsmin: null, minorstop: true }, { max: 6, min: 2, minorStop: false }),
    { max: 12, min: 2, minorStop: true, from: { max: 'set', min: 'pack', minorStop: 'set' } });
  assert.equal(R.reviewsNow({ reviewsmin: 5 }, { max: 2, min: 1, minorStop: true }).min, 2, "a least of 5 over the pack's most of 2 reads as 2");
  for (const odd of ['4', 0, 51, 2.5]) assert.equal(R.reviewsNow({ reviewsmax: odd }, { max: 6 }).max, 6, `reviewsmax ${JSON.stringify(odd)} is not a value`);
  assert.equal(R.reviewsNow({ minorstop: 'off' }, {}).minorStop, true, 'minorstop "off" (a string) is not a value');
});

// Bugs it catches: a reason left out, two swapped, the limit's chip not naming Most reviews per card, or a missing or
// odd count (none, a string, -1) shown as it is; a snapshot with no reviewStops (an older engine) or one that is not
// an object drawn as chips, where the row says it needs a newer Conveyor.
test('reviewStopChips: one chip a reason, with its count, in order; none with no reviewStops', () => {
  assert.deepEqual(R.reviewStopChips({ go: 29, newP2: 14, maxReviews: 4, repeat: 2, other: 1 }, 3),
    [['Clean review 29', 'ok'], ['Minor findings 14', 'info'], ['Limit of 3 reached 4', 'warn'], ['Repeat finding 2', 'quiet'], ['Conflict or test fix 1', 'quiet']]);
  assert.deepEqual(R.reviewStopChips({ go: '7', newP2: -1 }, 12).map(([w]) => w),
    ['Clean review 0', 'Minor findings 0', 'Limit of 12 reached 0', 'Repeat finding 0', 'Conflict or test fix 0']);
  for (const none of [undefined, null, [], 5]) assert.equal(R.reviewStopChips(none, 3), null, `reviewStops ${JSON.stringify(none)}`);
});

// Bugs it catches (#2993): a record with no rules.nightly (an older engine) or an odd value ('true', 1, null) read as
// On or as Off, where the Nightly whole-suite test row must draw it disabled; a boolean not read as itself.
test('nightlyNow: true or false only from a boolean rules.nightly, else null', () => {
  assert.equal(R.nightlyNow({ nightly: true }), true);
  assert.equal(R.nightlyNow({ nightly: false, push: true }), false);
  for (const odd of [undefined, null, {}, { nightly: 'true' }, { nightly: 1 }, { nightly: null }, { nightly: 'off' }]) {
    assert.equal(R.nightlyNow(odd), null, `rules ${JSON.stringify(odd)}`);
  }
});
