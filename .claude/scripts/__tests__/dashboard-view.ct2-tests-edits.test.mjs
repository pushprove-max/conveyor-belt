// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests destination (index.html): Test edits by cards (#76), what each landed card did to a test file
// main had (the engine's testedits, testfiles.test.sh tfedits), its Weakened and All edits filters, and an opened row's
// own edits. Shared setup: dashboard-view.helpers.mjs (TESTS: e2e, merge and x) and dashboard-view.ct2-helpers.mjs
// (index.html's page).
import assert from 'node:assert/strict';
import { TESTS, clone, deliver, full, act, panel, cases } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const tp = (w) => panel(w, 'tests');
const E2E = 'conveyor/tests/e2e.test.sh', MERGE = 'conveyor/tests/merge.test.sh', X = '.claude/scripts/__tests__/x.test.mjs';
const zero = { read: true, removedAsserts: 0, changedExpected: 0, skipsAdded: 0, timeoutsRaised: 0, casesDeleted: 0 };
const none = { read: false, removedAsserts: null, changedExpected: null, skipsAdded: null, timeoutsRaised: null, casesDeleted: null };
// Newest first: c-4 weakened merge, c-3 changed x and weakened nothing, c-2 edited e2e (not read), c-1 weakened merge.
const EDITS = [
  { card: 'c-4', issue: 44, time: '2026-11-12T10:00:00Z', file: MERGE, ...zero, removedAsserts: 1, changedExpected: 1, skipsAdded: 1 },
  { card: 'c-3', issue: 43, time: '2026-11-11T10:00:00Z', file: X, ...zero },
  { card: 'c-2', issue: 42, time: '2026-11-10T10:00:00Z', file: E2E, ...none },
  { card: 'c-1', issue: 41, time: '2026-11-09T10:00:00Z', file: MERGE, ...zero, casesDeleted: 2 }];
// Each edit as [its card's issue, its file]. Bug it catches (#130): an edit named its card by the card's id
// (c20261116T161028-…), which means nothing to a reader; it names the issue alone.
const shown = (root) => Array.from(root.querySelectorAll('.tests-edit'), (li) => {
  assert.doesNotMatch(li.textContent, /\bc-\d\b/, 'no card id');
  return [li.querySelector('.issue').textContent, li.dataset.file];
});
const section = (w) => tp(w).querySelector('.tests-edits');
const filter = (w, k) => Array.from(section(w).querySelectorAll('[data-act="edits-filter"]')).find((b) => b.dataset.filter === k);

// Bug it catches: an edit's issue drawn with no link when no kept test run has an issue URL, though the payload names
// the project's GitHub repository (repoUrl), in Test edits by cards and in an opened row's Timeline.
test('v2 Tests edits: an edit\'s issue links in the project\'s repoUrl when no test run has an issue URL, in Test edits and the Timeline', () => {
  const w = v2({ query: '?tab=tests&view=history' });
  const d = full(), part = clone(TESTS), R = 'https://github.com/example/sample-project';
  part.edits = EDITS;
  part.files.forEach((f) => { f.runs = f.runs.map((r) => ({ ...r, url: null })); });
  d.panels.tests.data.tests = part;
  d.panels.tests.data.repoUrl = R;
  deliver(w, d);
  const link = (li) => { const a = li.querySelector('.issue'); return [a.tagName, a.textContent, a.href]; };
  assert.deepEqual(link(section(w).querySelector('.tests-edit')), ['A', '#44', `${R}/issues/44`], 'Test edits by cards');
  $(w, '#subribbon [data-sub="explorer"]').click();
  act(Array.from(tp(w).querySelectorAll('.tests-row')).find((r) => r.dataset.file === MERGE), 'open').click();
  const more = Array.from(tp(w).querySelectorAll('.tests-open')).find((r) => r.dataset.file === MERGE);
  assert.deepEqual(link(more.querySelector('.tests-tl .tests-edit')), ['A', '#44', `${R}/issues/44`], 'the Timeline');
});

// Bug it catches: a card that weakened a test to get green (an assertion removed, an expected value changed, a skip
// added) looked like any other edit, so the pattern across cards did not show; or a file's row did not list its own.
test('v2 Tests edits: Weakened shows only the edits with a count above zero, All edits shows every one, and an opened row lists its own', () => {
  const w = v2({ query: '?tab=tests&view=history' });
  const d = full(), part = clone(TESTS);
  part.edits = EDITS;
  d.panels.tests.data.tests = part;
  deliver(w, d);
  assert.equal(section(w).querySelector('.board-head').textContent, 'Test edits by cards');
  assert.equal(section(w).previousElementSibling, null, 'the first part of Edits, Removed & Actions');
  assert.equal(tp(w).querySelector('.tests-files'), null, 'the table is on File Explorer, not here');
  assert.deepEqual([filter(w, 'weakened').textContent, filter(w, 'weakened').getAttribute('aria-pressed'), filter(w, 'all').textContent], ['Weakened 2', 'true', 'All edits 4']);
  assert.deepEqual(shown(section(w)), [['#44', MERGE], ['#41', MERGE]], 'Weakened: the edits with a count above zero, newest first');
  // Its counts as red count tiles (#2957): [the number, the word, the tile's classes].
  assert.deepEqual(Array.from(section(w).querySelector('.tests-edit-counts').children, (c) => [c.querySelector('.fact-n').textContent, c.querySelector('.fact-word').textContent, c.className]),
    [['1', 'assertion removed', 'fact-count fact-bad'], ['1', 'expected value changed', 'fact-count fact-bad'], ['1', 'skip, only or todo mark added', 'fact-count fact-bad']]);
  assert.match(section(w).querySelector('.tests-edit').textContent, /^#44/, 'it names the card\'s issue');
  filter(w, 'all').click();
  assert.deepEqual(shown(section(w)), [['#44', MERGE], ['#43', X], ['#42', E2E], ['#41', MERGE]]);
  assert.deepEqual(Array.from(section(w).querySelectorAll('.tests-edit-counts')).slice(1, 3).map((s) => [s.textContent, s.querySelector('.chip').className]),
    [['Edited, nothing weakened', 'chip chip-ok'], ['Edited, not read', 'chip chip-warn']]);
  $(w, '#subribbon [data-sub="explorer"]').click();
  assert.equal(section(w), null, 'File Explorer shows the rows, not the edits section');
  const row = Array.from(tp(w).querySelectorAll('.tests-row')).find((r) => r.dataset.file === MERGE);
  act(row, 'open').click();
  const more = Array.from(tp(w).querySelectorAll('.tests-open')).find((r) => r.dataset.file === MERGE);
  // On the row's Timeline, each with its time; the first one is marked Weakened.
  assert.deepEqual(shown(more), [['#44', MERGE], ['#41', MERGE]], 'its own edits alone');
  assert.equal(more.querySelector('.tests-edit').closest('.tests-pane').dataset.pane, 'timeline');
  assert.match(more.querySelector('.tests-edit').textContent, /^.+Test edit#44 · 1 assertion removed.*Weakened$/);
  assert.equal(more.querySelector('.tests-edit-counts').textContent, ' · 1 assertion removed, 1 expected value changed, 1 skip, only or todo mark added');
});
