// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › File Explorer (index.html): the Caught column (#75), how often each test file failed on a
// card whose landed change left it as it was (the engine's caught and changedToPass, testfiles.test.sh tfcaught), and
// the grey "Never caught anything" fact. Shared setup: dashboard-view.helpers.mjs (TESTS: e2e, merge and x, here with
// their counts) and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { TESTS, clone, deliver, full, act, panel, cases, iso } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const tp = (w) => panel(w, 'tests');
const page = () => v2({ query: '?tab=tests&view=explorer' });
const E2E = 'conveyor/tests/e2e.test.sh', MERGE = 'conveyor/tests/merge.test.sh', X = '.claude/scripts/__tests__/x.test.mjs';
// e2e: 30 runs, none caught (the fact); merge: 3 caught, 2 edited until they passed; x: 19 runs, none caught (too few runs for the fact).
const COUNTS = { [E2E]: { runsOnRecord: 30, caught: 0, changedToPass: 1 }, [MERGE]: { runsOnRecord: 40, caught: 3, changedToPass: 2 }, [X]: { runsOnRecord: 19, caught: 0, changedToPass: 0 } };
const rows = (w) => Array.from(tp(w).querySelectorAll('.tests-row'));
const rowOf = (w, f) => rows(w).find((r) => r.dataset.file === f);
const caughtCell = (w, f) => rowOf(w, f).querySelector('.tests-caught');

// Bug it catches: a page that could not show which test files ever caught a bug, so a file that never fails, and may
// check nothing, looked like any other; or a quiet file shown as a problem chip.
test('v2 Tests caught: the Caught column sorts, shows the edits until it passed on hover, and a file with 20 runs or more and no catch says "Never caught anything"', () => {
  const w = page();
  const d = full(), part = clone(TESTS);
  part.files = part.files.map((f) => ({ ...f, ...COUNTS[f.file] }));
  d.panels.tests.data.tests = part;
  deliver(w, d);
  assert.deepEqual([caughtCell(w, MERGE).textContent, caughtCell(w, MERGE).title], ['3', 'Edited until it passed: 2']);
  act(tp(w), 'sort-caught').click();
  assert.deepEqual(rows(w).map((r) => r.dataset.file), [MERGE, E2E, X], 'highest first; equal counts keep their order');
  act(tp(w), 'sort-caught').click();
  assert.deepEqual(rows(w).map((r) => r.dataset.file).slice(-1), [MERGE], 'lowest first');
  const never = (f) => rowOf(w, f).querySelector('.tests-never');
  assert.equal(never(E2E).textContent, 'Never caught anything');
  assert.equal(never(E2E).classList.contains('tests-quiet'), true, 'grey text, not a chip');
  assert.equal(never(X), null, '19 runs: too few');
  assert.equal(never(MERGE), null, 'it caught 3');
  assert.equal(Array.from(tp(w).querySelectorAll('[data-act="filter"]')).some((b) => /Never caught/.test(b.textContent)), false, 'not a problem filter');
});

// Bug it catches (issue 2634): the Status text counted the card-verdict failures ("caught 2 card changes") while the
// Caught column counted only landed changes that left the file as it was, so one row showed 0 and "caught 2".
test('v2 Tests caught: the Status text says "caught N card changes" with the Caught column\'s N, and names card failures that Caught does not count apart', () => {
  const w = page();
  const d = full(), part = clone(TESTS), card = (n) => ({ time: iso(Date.now() - n * 3600000), card: `c${n}`, issue: 700 + n, verdict: 'card', cases: ['one'] });
  // merge: 1 caught, 2 card failures (one card landed and left the file as it was, one never landed): a "caught" text
  // that counts the card failures says "caught 2" beside Caught 1. x: 0 caught (its 2 cards did not land), 2 card failures.
  const more = { [MERGE]: { caught: 1, failures: [card(1), card(2)] }, [X]: { caught: 0, failures: [card(3), card(4)] } };
  part.files = part.files.map((f) => ({ ...f, ...COUNTS[f.file], ...more[f.file] }));
  d.panels.tests.data.tests = part;
  deliver(w, d);
  const said = (f) => rowOf(w, f).querySelector('.tests-caught-cards')?.textContent ?? null;
  assert.deepEqual([caughtCell(w, MERGE).textContent, said(MERGE)], ['1', 'caught 1 card change'], 'merge: caught 1, failures [701 card, 702 card]');
  assert.equal(rowOf(w, MERGE).querySelector('.tests-card-fails').textContent, 'failed on 2 card changes', 'merge: caught 1, failures [701 card, 702 card]');
  assert.deepEqual([caughtCell(w, X).textContent, said(X)], ['0', null], 'x: caught 0, failures [703 card, 704 card]: no "caught" text beside 0');
  const fails = rowOf(w, X).querySelector('.tests-card-fails');
  assert.equal(fails.textContent, 'failed on 2 card changes', 'x: caught 0, failures [703 card, 704 card]');
  assert.equal(fails.title, 'The card\'s own change made it fail: #703, #704. Caught counts one only when its card landed and left the file as it was.');
});
