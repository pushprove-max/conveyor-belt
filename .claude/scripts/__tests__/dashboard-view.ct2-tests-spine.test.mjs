// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › File Explorer (index.html): the Card Spine's files (the snapshot's tests.spine) each carry
// the chip "Spine", and the filters get "Spine <n>", which leaves only those files.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part's three timed files) and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, cases, TA } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, X, snap, tp, rowOf } = TA;
const E2E = 'conveyor/tests/e2e.test.sh';
const show = (d) => { const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d); return w; };
const names = (w) => Array.from(tp(w).querySelectorAll('.tests-row'), (r) => r.dataset.file).sort();
// The parts of a row's Status: an info chip (the site's chip part, `chip chip-info`) as "chip:<its word>", any other
// part (plain text, a link, a note) as its text alone, so a plain "Spine" in place of the chip does not pass.
const chips = (w, f) => Array.from(rowOf(w, f).querySelectorAll('.tests-status .rules-marks > *'),
  (c) => `${c.matches('.chip.chip-info') ? 'chip:' : ''}${c.textContent.trim()}`);
const hasSpine = (w, f) => chips(w, f).some((c) => c.endsWith('Spine'));
const spineFilter = (w) => tp(w).querySelector('[data-act="filter"][data-filter="spine"]');
// TA.snap() with a Spine of MERGE and X, and a file that is no longer in the table (it counts for nothing).
function withSpine() {
  const d = snap();
  d.panels.tests.data.tests.spine = { files: [{ file: MERGE, sec: 12 }, { file: X, sec: 2 }, { file: 'conveyor/tests/gone.test.sh', sec: null }],
    total: 14, runs: true };
  return d;
}

// Bug it catches: a Spine file looks like any other file on the Tests page (no chip), or the Spine filter is missing,
// counts a Spine file the table does not list, or leaves a file that is not in the Spine.
test('Tests: each Spine file has the chip "Spine", and the filter Spine 2 leaves only the Spine files', () => {
  const w = show(withSpine());
  assert.ok(chips(w, MERGE).includes('chip:Spine'), `the chips of ${MERGE}: ${chips(w, MERGE)}`);
  assert.ok(chips(w, X).includes('chip:Spine'), `the chips of ${X}: ${chips(w, X)}`);
  assert.ok(!hasSpine(w, E2E), `a Spine mark on ${E2E}, which is not in the Spine: ${chips(w, E2E)}`);
  const b = spineFilter(w);
  assert.ok(b, 'no Spine filter');
  assert.equal(b.textContent.trim(), 'Spine 2');
  b.click();
  assert.deepEqual(names(w), [X, MERGE].sort(), 'the rows the Spine filter leaves');
});

// Bug it catches: a snapshot from an engine with no spine part (or one with an empty list) breaks the Tests page, or
// draws a Spine filter or chip of nothing.
test('Tests: a snapshot with no spine part draws no Spine chip and no Spine filter', () => {
  const w = show(snap());
  assert.equal(spineFilter(w), null, 'a Spine filter with no spine part');
  assert.deepEqual(names(w), [X, E2E, MERGE].sort(), 'the rows with no spine part');
  for (const f of [X, E2E, MERGE]) assert.ok(!hasSpine(w, f), `a Spine mark on ${f} with no spine part: ${chips(w, f)}`);
});
