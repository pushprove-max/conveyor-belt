// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › File Explorer (index.html): the table, a page of rows at a time (#2628): a project's
// thousands of test files drawn at once made some 35,000 nodes and froze the page for over a second. Shared setup:
// dashboard-view.helpers.mjs (TA.snap(): the Tests part's three files) and dashboard-view.ct2-helpers.mjs (index.html's
// page).
import assert from 'node:assert/strict';
import { deliver, next, act, cases, TA } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { snap, tp, rowOf } = TA;
const page = () => v2({ query: '?tab=tests&view=explorer' });
const N = 250, PAGE = 100, FAR = 't/f200.test.sh';
const nameOf = (i) => `t/f${String(i).padStart(3, '0')}.test.sh`;
// TA.snap()'s three timed files, then N files never run, which come after them in the snapshot's order: FAR, past the
// first page, is the only one with an issue. Given a page (was), the files come to it as its next snapshot.
function show(was) {
  const d = snap(), files = d.panels.tests.data.tests.files, before = files.length;
  for (let i = 0; i < N; i += 1) files.push({ file: nameOf(i), runs: [], issue: nameOf(i) === FAR ? 7 : null, flaky: 0, slower: false });
  const w = was || page();
  (was ? next : deliver)(w, d);
  return { w, all: before + N };
}
const names = (w) => Array.from(tp(w).querySelectorAll('.tests-row'), (r) => r.dataset.file);
const box = (w) => tp(w).querySelector('.tests-files > .show-more');

// Bug it guards: every test file was drawn at once. The table must stop at a page, while the search, a filter and a
// sort still read every file, and Show more and Show all draw the rest.
test('Tests pages: a page of rows at first; search, filter, sort, Show more and Show all reach every file', () => {
  const { w, all } = show();
  assert.equal(names(w).length, PAGE, 'the first page of rows only');
  assert.ok(!names(w).includes(FAR), 'a file past the page is not drawn');
  assert.equal(act(box(w), 'list-all').textContent, `Show all (${all})`);
  const search = tp(w).querySelector('[data-act="search"]');
  search.value = 'f200'; search.dispatchEvent(new w.Event('input'));
  assert.deepEqual(names(w), [FAR], 'the search finds a file past the page');
  assert.equal(box(w).hidden, true, 'no Show more under a table that is all drawn');
  search.value = ''; search.dispatchEvent(new w.Event('input'));
  tp(w).querySelector('[data-act="filter"][data-filter="issue"]').click();
  assert.ok(names(w).includes(FAR), `the Has an issue filter shows a file past the page: ${names(w)}`);
  // An open row stays drawn when the filter that showed it ends, after the page. Bug it guards: opening one file drew
  // every row down to it, so a file near the end (a Health link opens one) undid the page.
  act(rowOf(w, FAR), 'open').click();
  tp(w).querySelector('[data-act="filter"][data-filter="all"]').click();
  assert.deepEqual(names(w).slice(PAGE), [FAR], `the open row past the page is drawn alone after it: ${names(w).length} rows`);
  act(rowOf(w, FAR), 'open').click();
  assert.ok(!names(w).includes(FAR), 'closed again, it is past the page');
  const byFile = () => act(tp(w), 'sort-file').click();
  byFile(); byFile();  // Z to A
  assert.equal(names(w)[0], nameOf(N - 1), 'the sort puts the last file, past the page before, first');
  // Bug it guards: the Show more clicked left the page, and the focus with it; it goes to the first row added.
  act(box(w), 'list-more').click();
  assert.equal(names(w).length, 2 * PAGE, 'Show more draws one page more');
  assert.equal(w.document.activeElement.closest('.tests-row')?.dataset.file, names(w)[PAGE], `the focus is on the first row added: ${w.document.activeElement.outerHTML.slice(0, 120)}`);
  // Bug it guards: two Show more clicks drew every file first, so a Show all that did nothing still passed.
  assert.ok(names(w).length < all && box(w).hidden === false, `rows are left for Show all: ${names(w).length} of ${all}`);
  act(box(w), 'list-all').click();
  assert.equal(names(w).length, all, 'Show all draws every row');
  assert.equal(box(w).hidden, true);
});

// Bug it guards: the table is drawn in place, which kept the first draw's Show more box, and its buttons acted on that
// draw's files. With 3 files first and 253 after a refresh, Show more drew 103 rows, put the focus on row 4 and hid the box.
test('Tests pages: Show more after a refresh adds a page of the new files', () => {
  const w = page();
  deliver(w, snap());
  assert.equal(box(w).hidden, true, 'three files: no Show more');
  const { all } = show(w);
  assert.equal(names(w).length, PAGE, 'the refresh draws the first page of the new files');
  act(box(w), 'list-more').click();
  assert.equal(names(w).length, 2 * PAGE, 'Show more draws one page more of the new files');
  assert.equal(w.document.activeElement.closest('.tests-row')?.dataset.file, names(w)[PAGE], `the focus is on the first row added: ${w.document.activeElement.outerHTML.slice(0, 120)}`);
  assert.equal(box(w).hidden, false, `Show more stays while files are left: ${names(w).length} of ${all}`);
  // Bug it guards (self-heals list h3acc484c8bb9): no case clicked Show more on the last page, which is not full
  // (53 of 253), so a Show more that drew only whole pages, or lost the focus there, passed.
  act(box(w), 'list-more').click();
  assert.equal(names(w).length, all, `Show more draws the last ${all - 2 * PAGE} files`);
  assert.equal(w.document.activeElement.closest('.tests-row')?.dataset.file, names(w)[2 * PAGE], `the focus is on the first row added: ${w.document.activeElement.outerHTML.slice(0, 120)}`);
  assert.equal(box(w).hidden, true, 'no Show more once every file is drawn');
});
