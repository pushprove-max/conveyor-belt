// SPDX-License-Identifier: Apache-2.0
// The Commit patterns box's rules that use no page (parts/tests-patterns.js landedRow(), effLine() and patternRow()):
// the Recurrence text and the Outcome chip of a landed pattern from its tracked entry (pssnap(), lib/patternscan.sh),
// the box's line of how many counted landed patterns are Lower after, and the drawer's Matches chip of a matched
// pattern. The part is run in a bare context that gives it only DASH_APP.part, so no page is built.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

let api = null;
// num, obj, list and plural as panels/tests.js gives them to the part; tests(), field() and button() as stubs, with
// no pattern in the store, for patternRow().
const shared = {
  S: {}, ACTS: {},
  tests: () => ({ patternScan: { patterns: [] } }),
  field: () => ({}), button: () => ({}),
  plural: (k, one, many) => `${k} ${k === 1 ? one : many}`,
  num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null),
  obj: (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null),
  list: (v) => (Array.isArray(v) ? v : []),
};
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/tests-patterns.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn(shared); } } } });
const X = { id: 'p', signature: 'gnu-only-call', signatureKnown: true };
const row = (t) => ({ ...api.landedRow(t, X) });

// Bug it catches (issue 3094): a landed pattern shown with the two rates a week of other counts (the model's number
// before, the code's after) and Helped, not the hits and exposed commits the counter counted on each side.
test('landedRow: a counted pattern shows its hits of exposed commits on each side and its outcome', () => {
  assert.deepEqual(row({ id: 'p', before: { hits: 2, exposed: 50 }, after: { hits: 0, exposed: 120 }, outcome: 'Lower after', estimate: null }),
    { rate: '2 of 50 commits before, 0 of 120 after', word: 'Lower after', tone: 'ok' });
});

// Bug it catches: a record kept with only the old rates a week shown as a count (or as Waiting for commits), not as
// an estimate.
test('landedRow: a record with only the old rates shows them as an estimate', () => {
  assert.deepEqual(row({ id: 'p', before: null, after: null, outcome: null, estimate: { baselinePerWeek: 2, afterPerWeek: 0.5 } }),
    { rate: 'Before → After: 2 → 0.5 a week, estimate', word: 'Estimate', tone: 'quiet' });
});

// Bug it catches: a count the time limit ended shown as Waiting for commits, or with numbers it does not have.
test('landedRow: a count the time limit ended shows that state and no numbers', () => {
  assert.deepEqual(row({ id: 'p', before: null, after: null, outcome: 'Rate not available: time limit', estimate: null }),
    { rate: 'No numbers: the count was ended', word: 'Rate not available: time limit', tone: 'quiet' });
});

// Bug it catches: a count the time limit ended taken as a counted landed pattern in the box's line, so one such
// pattern read "Lower after: 0 of 1 counted landed pattern" while the table shows no numbers for it.
test('effLine: a count the time limit ended is not a counted landed pattern', () => {
  const ended = { id: 'e', before: null, after: null, outcome: 'Rate not available: time limit', estimate: null };
  assert.equal(api.effLine([ended]), 'No landed pattern has a count after it yet.');
  assert.equal(api.effLine([ended, { id: 'p', before: { hits: 2, exposed: 50 }, after: { hits: 0, exposed: 120 }, outcome: 'Lower after' }]),
    'Lower after: 1 of 1 counted landed pattern.');
});

// Bug it catches (issue 3094): the drawer's row of a pattern whose MATCH line the scan tested on its proof commits
// has no Matches chip (or one that says "proven"), or a pattern with no matchProof (not matched, or no MATCH line)
// gets one anyway. patternRow() is run with a ctx of plain objects: chip() gives {chip, tone}, so the row's chips are
// read with no page.
test('patternRow: a matched pattern has the Matches chip of its proof commits, another pattern none', () => {
  const node = (tag, cls, text) => ({ tag, cls, text, dataset: {}, kids: [], append(...k) { this.kids.push(...k); } });
  shared.S.ctx = { h: node, chip: (chip, tone) => ({ chip, tone }), text: { fill: (el) => el } };
  const chips = (p) => api.patternRow({ id: 's' }, { severity: 'P2', target: 'a.sh', summary: 's', ...p }, [], { why: new Map() }, '')
    .kids.filter((k) => k && k.chip && k.chip.startsWith('Matches'));
  assert.deepEqual(chips({ id: 'm', match: 'x', matchGlob: '*.sh', matchProof: { shows: 2, of: 3 } }),
    [{ chip: 'Matches 2 of 3 proof commits', tone: 'ok' }]);
  assert.deepEqual(chips({ id: 'n', match: null, matchProof: null }), []);
});
