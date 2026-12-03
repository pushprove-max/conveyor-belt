// SPDX-License-Identifier: Apache-2.0
// The Self-heals page's entry rows, a page at a time (#2628): a list of 2,400 entries drawn whole made some 52,000 nodes
// and froze the tab. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, boot, panel, deliver, full, act, P, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const REPO = 'https://github.com/example/sample-project';
const N = 250, PAGE = 100, NEEDLE = 10, ALPHA = 3, WAIT = 5, SEEN = 7;
const idOf = (i) => `h${String(i).padStart(12, '0')}`;
// N entries a minute apart, all with the same days left, so Leaves soonest (the default sort) puts the newest first and
// the oldest past the first page. Each of these, past the page, is the only one a way to find it shows: entry NEEDLE
// (its finding names needle.js: the search), ALPHA (area:alpha: the Area sort and its area card's pill), WAIT (kind
// Waits longer: its kind chip) and SEEN (seen again a minute ago: the Seen again tile; with more days left it is last).
const entry = (i) => ({ repo: 'sample', repoUrl: REPO, id: idOf(i), card: `c3-${i}`, issue: 63, url: `${P}/63`, from: 'review',
  seen: i === SEEN ? iso(T0 - 60000) : null, sightings: i === SEEN ? 2 : null, area: i === ALPHA ? 'area:alpha' : 'area:board', effect: 'self-heals',
  heal: i === WAIT ? 'wait' : 'again', why: 'it runs again', time: iso(T0 - (N - i) * 60000), finding: `[P2] ${i === NEEDLE ? 'needle' : `f${i}`}.js:1 a finding` });
const page = (w) => panel(w, 'selfheals');
const q = (w, sel) => page(w).querySelector(sel);
const rowIds = (w) => Array.from(page(w).querySelectorAll('.sh-entries .sh-row'), (r) => r.dataset.key.split(':')[1]);
const box = (w) => q(w, '.sh-list > .show-more');
function show() {
  const w = boot({ tab: 'selfheals' }), d = full();
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: REPO, sorted: null, days: 30, areas: [], entries: Array.from({ length: N }, (_, i) => entry(i)), dropped: [] }];
  deliver(w, d);
  return w;
}

// Bug it guards: every entry was drawn at once. The rows must stop at a page, while the search, each filter (a kind chip,
// a tile, an area card's pill) and the sort still read every entry, and Show more and Show all draw the rest.
test('Self-heals rows: a page of rows at first; search, filters, sort, Show more and Show all reach every entry', () => {
  const w = show();
  assert.deepEqual(rowIds(w), Array.from({ length: PAGE }, (_, i) => idOf(N - 1 - i)), 'the first page of rows only, in the default sort');
  assert.equal(box(w).hidden, false, 'Show more shows under a cut list');
  assert.equal(act(box(w), 'list-all').textContent, `Show all (${N})`);
  assert.equal(q(w, '.sh-showing').textContent, `Showing ${PAGE} of ${N}`, 'the footer counts the rows drawn of every entry');
  const search = q(w, '.sh-search');
  search.value = 'needle'; search.dispatchEvent(new w.Event('input'));
  assert.deepEqual(rowIds(w), [idOf(NEEDLE)], 'the search finds an entry past the first page');
  assert.equal(box(w).hidden, true, 'no Show more under a list that is all drawn');
  search.value = ''; search.dispatchEvent(new w.Event('input'));
  q(w, 'button.sh-chip[data-kind="wait"]').click();
  assert.deepEqual(rowIds(w), [idOf(WAIT)], 'the Waits longer chip finds an entry past the first page');
  q(w, 'button.sh-chip[data-kind="all"]').click();
  q(w, 'button.sh-tile[data-tile="seen"]').click();
  assert.deepEqual(rowIds(w), [idOf(SEEN)], 'the Seen again tile finds an entry past the first page');
  q(w, 'button.sh-tile[data-tile="seen"]').click();
  q(w, 'button.sh-kind[data-pill="sample|area:alpha|again"]').click();
  assert.deepEqual(rowIds(w), [idOf(ALPHA)], 'the area card\'s pill finds an entry past the first page');
  q(w, 'button.sh-kind[data-pill="sample|area:alpha|again"]').click();
  const sort = q(w, '.sh-sort');
  sort.value = 'area'; sort.dispatchEvent(new w.Event('change'));
  assert.equal(rowIds(w)[0], idOf(ALPHA), 'the Area sort puts area:alpha, past the first page before, first');
  assert.equal(rowIds(w).length, PAGE, 'still a page of rows after the sort');
  act(box(w), 'list-more').click();
  assert.equal(rowIds(w).length, 2 * PAGE, 'Show more draws one page more');
  act(box(w), 'list-all').click();
  assert.equal(rowIds(w).length, N, 'Show all draws every row');
  assert.equal(box(w).hidden, true);
});

// Bug it guards: Select all shown checked every entry that matched, the rows past the page too, so Move up to harm and
// File a batch card acted on entries the owner never saw. It checks the rows drawn, and Show more's rows join it.
test('Self-heals rows: Select all shown checks only the rows on the page', () => {
  const w = show(), all = () => q(w, '.sh-pick input');
  assert.equal(all().nextSibling.textContent, `Select all shown (${PAGE})`);
  all().checked = true; all().dispatchEvent(new w.Event('change'));
  assert.equal(q(w, '.sh-bar-n').textContent, `${PAGE} selected`, 'only the rows drawn are checked');
  act(box(w), 'list-more').click();
  assert.equal(all().nextSibling.textContent, `Select all shown (${2 * PAGE})`, 'Show more\'s rows join it');
  assert.equal(all().checked, false, 'the new rows are not checked yet');
  assert.equal(q(w, '.sh-showing').textContent, `Showing ${2 * PAGE} of ${N}`);
});
