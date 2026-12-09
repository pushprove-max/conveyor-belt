// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › File Explorer (index.html): the Card Spine's files (the snapshot's tests.spine) each carry
// the chip "Spine", and the filters get "Spine <n>", which leaves only those files; while no card runs the Spine
// (runs false), the page head warns.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part's three timed files) and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, cases, TA } from './dashboard-view.helpers.mjs';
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

// Bug it catches: a jump to a rule that put ?rule= in the address it left as well (a replaceState before the push):
// after Back, the Rules tab copied that rule into its new entry and opened that rule's group again, not the group
// the owner chose last.
test('Tests page head: the warning link puts ?rule= in the Rules entry alone, never in the entry it leaves', () => {
  const off = withSpine();
  off.panels.tests.data.tests.spine.runs = false;
  // left: the address of each entry a push leaves, as it is when the push comes (nothing writes it after).
  const w = show(off), left = [], push = w.history.pushState.bind(w.history);
  w.history.pushState = (s, t, url) => { left.push(w.location.href); return push(s, t, url); };
  tp(w).querySelector('a[data-act="spine-rule"]').click();
  assert.equal(new URL(w.location.href).searchParams.get('tab'), 'rules', `the jump did not open Rules: ${w.location.href}`);
  assert.ok(left.length > 0, 'the jump pushed no entry');
  assert.deepEqual(left.map((u) => new URL(u).searchParams.get('rule')).filter((r) => r !== null), [], `an entry left holds ?rule=: ${left}`);
});

// Bug it catches: a Spine that no card runs (the rule Skip the Test step on: runs false) shows no word of it at the
// Tests page head, or its warning has no way to that rule, or the warning stays once cards run the Spine again.
test('Tests page head: a warning chip linked to Skip the Test step while runs is false, none when true', () => {
  const off = withSpine();
  off.panels.tests.data.tests.spine.runs = false;
  const w = show(off), a = tp(w).querySelector('a[data-act="spine-rule"]');
  assert.ok(a, `no Spine warning in the Tests page head: ${tp(w).outerHTML.slice(0, 600)}`);
  assert.equal(a.textContent, 'The Spine is set, but cards do not run it: Skip the Test step is on');
  assert.ok(a.querySelector('.chip.chip-warn'), `the warning is not a warning chip: ${a.outerHTML}`);
  assert.equal(new URL(a.href, 'https://board.example.com/').searchParams.get('rule'), 'testskip', `the link: ${a.href}`);
  next(w, withSpine());
  assert.equal(tp(w).querySelector('[data-act="spine-rule"]'), null, 'a Spine warning while cards run the Spine');
});

// Bug it catches: with All projects shown and the page steered to another project (?repo=b), the warning's link drops
// that project, so opened in a new tab it shows the main project's rule.
test('Tests page head: the Spine warning of a steered project links to that project\'s rule', () => {
  const d = withSpine(), t = d.panels.tests.data, b = JSON.parse(JSON.stringify(t));
  b.repo = 'b'; b.tests.spine.runs = false;
  d.panels.machine.data.repos = ['sample', 'b'];
  t.repos = ['sample', 'b']; t.others = { b };
  const w = v2({ query: '?tab=tests&view=explorer&repo=b' }); deliver(w, d);
  const a = tp(w).querySelector('a[data-act="spine-rule"]');
  assert.ok(a, `no Spine warning for the steered project b: ${tp(w).outerHTML.slice(0, 600)}`);
  const url = new URL(a.href, 'https://board.example.com/');
  assert.deepEqual(['rule', 'repo', 'project'].map((k) => url.searchParams.get(k)), ['testskip', 'b', null], `the link: ${a.href}`);
});

// Bug it catches: a snapshot from an engine with no spine part (or one with an empty list) breaks the Tests page, or
// draws a Spine filter or chip of nothing.
test('Tests: a snapshot with no spine part draws no Spine chip and no Spine filter', () => {
  const w = show(snap());
  assert.equal(spineFilter(w), null, 'a Spine filter with no spine part');
  assert.deepEqual(names(w), [X, E2E, MERGE].sort(), 'the rows with no spine part');
  for (const f of [X, E2E, MERGE]) assert.ok(!hasSpine(w, f), `a Spine mark on ${f} with no spine part: ${chips(w, f)}`);
});
