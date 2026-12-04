// SPDX-License-Identifier: Apache-2.0
// The Self-heals page's tiles as filters (issue 1691): a click on Seen again or Leave in 7 days shows the entries the
// tile counts, pressed and named above the rows, with a clear control; a click on Moved up to harm shows its entries in
// the rows the same way (issue 2616). Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, boot, panel, deliver, next, full, P, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const REPO = 'https://github.com/example/sample-project';
const DAY = 86400000;
const entry = (id, over) => ({ repo: 'sample', repoUrl: REPO, id, card: `c3-${id.slice(-2)}`, issue: 63, url: `${P}/63`, from: 'review', seen: null, sightings: null, area: 'area:board', ...over });
// Of 30 days: s1 and s2 seen again in the last 7 days; s3 seen again 10 days ago (and moved up to harm before a review
// listed it again); s4 has sightings but no sighting date (stale data) and 4 days left; l1 5 days left; n1 no date.
// Kinds: s1 and s4 wait, s2 and l1 run again.
const ENTRIES = [
  entry('h00000000000s1', { time: iso(T0 - 20 * DAY), seen: iso(T0 - 2 * DAY), sightings: 1, effect: 'self-heals', why: 'a slower redraw', heal: 'wait', finding: '[P2] a.js:1 the badge is late' }),
  entry('h00000000000s2', { time: iso(T0 - 15 * DAY), seen: iso(T0 - 3 * DAY), sightings: 3, effect: 'self-heals', why: 'the next turn picks it up', heal: 'again', finding: '[P2] b.js:1 the poll skips one turn' }),
  entry('h00000000000s3', { time: iso(T0 - 25 * DAY), seen: iso(T0 - 10 * DAY), sightings: 2, effect: 'self-heals', why: 'a slower redraw', heal: 'wait', finding: '[P3] c.js:1 an old sighting',
    expired: { time: iso(T0 - 10 * DAY), why: 'harm', filed: 811 } }),
  entry('h00000000000s4', { time: iso(T0 - 26 * DAY), seen: null, sightings: 1, effect: 'self-heals', why: 'a slower redraw', heal: 'wait', finding: '[P3] d.js:1 no sighting date' }),
  entry('h00000000000l1', { time: iso(T0 - 25 * DAY), effect: 'self-heals', why: 'the next turn picks it up', heal: 'again', finding: '[P2] e.js:1 leaves soon' }),
  entry('h00000000000n1', { time: null, effect: 'self-heals', why: 'a slower redraw', heal: 'wait', finding: '[P2] f.js:1 no date' }),
];
// Dropped: one moved up to harm 3 days ago, one moved up 40 days ago (out of the 30 days), one expired.
const DROPPED = [
  entry('h00000000000d1', { time: iso(T0 - 9 * DAY), effect: 'self-heals', why: 'w', finding: '[P2] up.js:1 seen in the logs', dropped: { time: iso(T0 - 3 * DAY), why: 'harm', filed: 812 } }),
  entry('h00000000000d2', { time: iso(T0 - 60 * DAY), effect: 'self-heals', why: 'w', finding: '[P2] old.js:1 moved up long ago', dropped: { time: iso(T0 - 40 * DAY), why: 'harm', filed: 700 } }),
  entry('h00000000000d3', { time: iso(T0 - 60 * DAY), effect: 'self-heals', why: 'w', finding: '[P2] gone.js:1 an old wait', dropped: { time: iso(T0 - 20 * DAY), why: 'expired' } }),
];
const data = () => { const d = full(); d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: REPO, sorted: null, days: 30, areas: [], entries: ENTRIES, dropped: DROPPED }]; return d; };
const page = (w) => panel(w, 'selfheals');
const q = (w, sel) => page(w).querySelector(sel);
const qa = (w, sel) => Array.from(page(w).querySelectorAll(sel));
const rowIds = (w) => qa(w, '.sh-entries .sh-row').map((r) => r.dataset.key.split(':')[1].slice(-2));
const ALL = ['s4', 'l1', 's3', 's2', 's1', 'n1'];
// The harm tile's rows: every item where the rows are, by its title ('' for a list entry's row, which is not one).
const rowItems = (w) => qa(w, '.sh-list > .sh-rows > li');
const harmTitles = (w) => rowItems(w).map((li) => (li.classList.contains('sh-harm') ? li.querySelector('.sh-row-title').textContent : ''));
const tile = (w, k) => q(w, `.sh-tile[data-tile="${k}"]`);
const pressed = (w) => qa(w, '.sh-tile[aria-pressed="true"]').map((t) => t.dataset.tile);
const filterSaid = (w) => { const f = q(w, '.sh-filter'); return f.hidden ? null : f.textContent; };
function open() {
  const w = boot({ tab: 'selfheals' });
  deliver(w, data());
  return w;
}

// Bugs: the tiles were numbers only, so nothing showed which entries a tile counts; a filter that read another test
// than the count would show entries the tile does not count (s3's old sighting, s4 with no sighting date); a redraw
// dropped the pressed tile; the tile filter replaced the kind chip or the search instead of working with them.
test('Self-heals tiles: Seen again shows the entries it counts, pressed and named, with the kind chip, the search and a redraw', () => {
  const w = open();
  assert.deepEqual(rowIds(w), ALL);
  assert.deepEqual(qa(w, 'button.sh-tile').map((t) => t.dataset.tile), ['seen', 'leaving', 'harm', 'unchanged'], 'the four tiles are buttons (Fixed, file unchanged: #2741); On the list and Ready to batch are not');
  assert.equal(filterSaid(w), null, 'no filter line with no tile pressed');
  tile(w, 'seen').focus(); tile(w, 'seen').click();
  assert.equal(tile(w, 'seen').querySelector('.sh-tile-n').textContent, '2');
  assert.deepEqual(rowIds(w), ['s2', 's1'], 'only the entries seen again in the last 7 days');
  assert.deepEqual(pressed(w), ['seen']);
  assert.equal(filterSaid(w), 'Showing: seen again, last 7 days × clear');
  assert.equal(w.document.activeElement, tile(w, 'seen'), 'a tile pressed from the keyboard keeps the focus');
  const search = q(w, '.sh-search');
  // 'at' matches s1 ("late"), s4 and n1 ("date"), not s2: the search keeps s2 out, the tile filter keeps s4 and n1 out.
  search.value = 'at'; search.dispatchEvent(new w.Event('input'));
  assert.deepEqual(rowIds(w), ['s1'], 'the search narrows the tile filter, and the tile filter holds with a search');
  search.value = ''; search.dispatchEvent(new w.Event('input'));
  q(w, '.sh-chip[data-kind="again"]').click();
  assert.deepEqual(rowIds(w), ['s2'], 'the tile filter and the kind chip together');
  // New data, so the page is drawn again (the same data is not): x1 is seen again and runs again, x2 runs again only.
  const d = data();
  d.panels.declined.data.heals[0].entries = ENTRIES.concat(
    entry('h00000000000x1', { time: iso(T0 - 5 * DAY), seen: iso(T0 - 1 * DAY), sightings: 1, effect: 'self-heals', why: 'the next turn picks it up', heal: 'again', finding: '[P2] x.js:1 new' }),
    entry('h00000000000x2', { time: iso(T0 - 5 * DAY), effect: 'self-heals', why: 'the next turn picks it up', heal: 'again', finding: '[P2] y.js:1 new' }));
  const before = tile(w, 'seen');
  assert.equal(w.document.activeElement, before, 'the tile has the focus before the redraw');
  next(w, d);
  assert.deepEqual(rowIds(w), ['s2', 'x1'], 'the tile and the chip hold through a redraw, and apply to the new entries');
  assert.deepEqual(pressed(w), ['seen']);
  // Bug: a redraw replaced the tiles, and the focused tile lost the focus to the page. Since #1939 the tile is kept.
  assert.equal(tile(w, 'seen'), before, 'the redraw keeps the tile node');
  assert.equal(w.document.activeElement, tile(w, 'seen'), 'the focused tile keeps the focus through a redraw');
  assert.equal(filterSaid(w), 'Showing: seen again, last 7 days × clear');
  q(w, '.sh-chip[data-kind="all"]').click();
  tile(w, 'seen').click();
  // Days left, soonest first: s4 4, l1 5, s3 20, x2 25, s2 27, s1 28, x1 29, n1 none.
  assert.deepEqual(rowIds(w), ['s4', 'l1', 's3', 'x2', 's2', 's1', 'x1', 'n1'], 'a second click on the tile shows every entry again, the new ones too');
  assert.deepEqual(pressed(w), []);
  assert.equal(filterSaid(w), null);
});

// Bugs: the leave tile counted the entries with 7 days or less left, but nothing showed them; an entry with no days
// left (n1, no date) would get through a filter that read "not more than 7" from a missing number; the filter had no way out;
// the clear control, removed with the filter line, took the keyboard focus with it.
test('Self-heals tiles: Leave in 7 days shows the entries it counts, and its clear control shows all again', () => {
  const w = open();
  tile(w, 'leaving').click();
  q(w, '.sh-filter-clear').focus();
  assert.equal(w.document.activeElement, q(w, '.sh-filter-clear'));
  assert.equal(tile(w, 'leaving').querySelector('.sh-tile-n').textContent, '2');
  assert.deepEqual(rowIds(w), ['s4', 'l1'], 'only the entries with 7 days or less left');
  assert.deepEqual(pressed(w), ['leaving']);
  assert.equal(q(w, '.sh-showing').textContent, 'Showing 2 of 6');
  assert.equal(filterSaid(w), 'Showing: leave in 7 days × clear');
  q(w, '.sh-filter-clear').click();
  assert.deepEqual(rowIds(w), ALL, 'the clear control shows every entry again');
  assert.deepEqual(pressed(w), []);
  assert.equal(filterSaid(w), null);
  assert.equal(w.document.activeElement, tile(w, 'leaving'), 'the focus goes to the tile the clear control cleared');
});

// Bug: with only dropped entries left, a zero-count tile said "No entry is on the list now." and not that no entry
// matches its filter.
test('Self-heals tiles: a list tile with no entries on the list says that no entry matches', () => {
  const w = boot({ tab: 'selfheals' });
  const d = data();
  d.panels.declined.data.heals[0].entries = [];
  deliver(w, d);
  assert.equal(q(w, '.sh-none').textContent, 'No entry is on the list now.', 'with no tile pressed');
  tile(w, 'seen').click();
  assert.equal(tile(w, 'seen').querySelector('.sh-tile-n').textContent, '0');
  assert.equal(q(w, '.sh-none').textContent, 'No entry matches this search, kind or tile.', 'with Seen again pressed');
});

// Bugs: a zero-count tile left the entries it does not count on the list; the harm tile with no harm move to show
// showed nothing, with no word that no entry matches.
test('Self-heals tiles: a zero-count tile hides the entries on the list, and a zero-count harm tile says that no entry matches', () => {
  const w = boot({ tab: 'selfheals' });
  const d = data();
  // l1 and n1 are not seen again; d2 moved up to harm out of the 30 days and d3 expired, so both tiles count 0.
  d.panels.declined.data.heals[0].entries = ENTRIES.filter((e) => /l1$|n1$/.test(e.id));
  d.panels.declined.data.heals[0].dropped = DROPPED.filter((e) => /d2$|d3$/.test(e.id));
  deliver(w, d);
  assert.deepEqual(rowIds(w), ['l1', 'n1']);
  tile(w, 'seen').click();
  assert.equal(tile(w, 'seen').querySelector('.sh-tile-n').textContent, '0');
  assert.deepEqual(rowIds(w), [], 'Seen again at 0 hides the entries on the list');
  assert.equal(q(w, '.sh-none').textContent, 'No entry matches this search, kind or tile.');
  tile(w, 'harm').click();
  assert.equal(tile(w, 'harm').querySelector('.sh-tile-n').textContent, '0');
  assert.deepEqual(pressed(w), ['harm']);
  assert.deepEqual(rowItems(w).map((li) => li.textContent), ['No entry matches this search, kind or tile.'],
    'the harm tile at 0 shows neither the old harm move nor the expired entry, and says that no entry matches');
});

// Bug (issue 2616): a click on Moved up to harm left every list entry in the rows and put its entries only in the
// Dropped entries at the foot of the page, under every row, so the owner saw no change where the rows are.
test('Self-heals tiles: Moved up to harm shows its entries in the rows, and the Dropped entries stay closed', () => {
  const w = boot({ tab: 'selfheals' });
  const d = data();
  d.panels.declined.data.heals[0].entries = ENTRIES.filter((e) => /s1$|s2$|l1$/.test(e.id));
  d.panels.declined.data.heals[0].dropped = [DROPPED[0], entry('h00000000000d5', { time: iso(T0 - 12 * DAY), effect: 'self-heals', why: 'w',
    finding: '[P2] late.js:1 found in a record', dropped: { time: iso(T0 - 5 * DAY), why: 'harm', filed: 814 } })];
  deliver(w, d);
  const LISTED = ['l1', 's2', 's1'];
  assert.deepEqual(rowIds(w), LISTED);
  tile(w, 'harm').click();
  assert.equal(tile(w, 'harm').querySelector('.sh-tile-n').textContent, '2');
  assert.deepEqual(harmTitles(w), ['seen in the logs', 'found in a record'], 'exactly the 2 harm entries are in the rows, newest first, and no list entry');
  assert.deepEqual(qa(w, '.sh-list > .sh-rows .sh-gone-why').map((t) => t.textContent), ['moved up to harm as #812', 'moved up to harm as #814']);
  assert.equal(qa(w, '.sh-list > .sh-rows .sh-check').length + qa(w, '.sh-list [data-act="pick-all"]').length, 0, 'no check box: these entries are not on the list');
  assert.deepEqual(pressed(w), ['harm']);
  assert.equal(filterSaid(w), 'Showing: moved up to harm, last 30 days × clear');
  assert.equal(q(w, '.sh-showing').textContent, 'Showing 2 of 2');
  assert.equal(q(w, '.sh-dropped'), null, 'the Dropped entries at the foot stay closed');
  assert.equal(q(w, '.sh-dropped-link').getAttribute('aria-expanded'), 'false');
  const search = q(w, '.sh-search');
  search.value = 'logs'; search.dispatchEvent(new w.Event('input'));
  assert.deepEqual(harmTitles(w), ['seen in the logs'], 'the search applies to the harm rows');
  assert.equal(q(w, '.sh-showing').textContent, 'Showing 1 of 2');
  search.value = ''; search.dispatchEvent(new w.Event('input'));
  q(w, '.sh-filter-clear').click();
  assert.deepEqual(rowIds(w), LISTED, '× clear brings back the 3 list entries');
  assert.deepEqual(harmTitles(w), ['', '', ''], 'and no harm row stays');
  assert.deepEqual(pressed(w), []);
  assert.equal(filterSaid(w), null);
  tile(w, 'harm').click();
  assert.deepEqual(harmTitles(w), ['seen in the logs', 'found in a record']);
  tile(w, 'harm').click();
  assert.deepEqual(rowIds(w), LISTED, 'a second click brings back the 3 list entries');
  assert.deepEqual(pressed(w), []);
});

// Bug (issue 2619): the harm tile counted and showed every move up to harm of the 30 days, also those whose card had
// landed or closed (ended on the mark), so finished work looked open: 70 on the tile when 6 were open.
test('Self-heals tiles: Moved up to harm leaves out a move whose card ended, which stays in the Dropped entries', () => {
  const w = boot({ tab: 'selfheals' });
  const d = data();
  d.panels.declined.data.heals[0].entries = [];
  d.panels.declined.data.heals[0].dropped = [{ ...DROPPED[0], dropped: { ...DROPPED[0].dropped, ended: false } },
    entry('h00000000000d5', { time: iso(T0 - 12 * DAY), effect: 'self-heals', why: 'w', finding: '[P2] late.js:1 its card landed',
      dropped: { time: iso(T0 - 2 * DAY), why: 'harm', filed: 814, ended: true } })];
  deliver(w, d);
  assert.equal(tile(w, 'harm').querySelector('.sh-tile-n').textContent, '1', 'the tile counts the open move up alone');
  tile(w, 'harm').click();
  assert.deepEqual(harmTitles(w), ['seen in the logs'], 'a click shows the one open move up, not the one whose card landed');
  assert.equal(q(w, '.sh-showing').textContent, 'Showing 1 of 1');
  q(w, '.sh-dropped-link').click();
  assert.deepEqual(qa(w, '.sh-dropped > li .sh-row-title').map((t) => t.textContent), ['its card landed', 'seen in the logs'],
    'the Dropped entries still show both, with the move whose card landed');
});

// Bug: the harm tile would show the expired entry or the move up to harm of 40 days ago, which it does not count, or
// miss the entry a review listed again after its move (s3).
test('Self-heals tiles: Moved up to harm shows the harm moves of the last 30 days alone', () => {
  const w = open();
  tile(w, 'harm').click();
  assert.equal(tile(w, 'harm').querySelector('.sh-tile-n').textContent, '2');
  assert.deepEqual(harmTitles(w), ['seen in the logs', 'an old sighting'],
    'the harm moves of the last 30 days: the dropped one and the one a review listed again');
  assert.deepEqual(qa(w, '.sh-list > .sh-rows .sh-gone-why').map((t) => t.textContent), ['moved up to harm as #812', 'moved up to harm as #811']);
  assert.equal(q(w, '.sh-dropped-link').textContent, 'Dropped entries (3) ›', 'the Dropped entries button counts every dropped entry');
});

// Bug: an entry moved up to harm that a review listed again, and that then left the list again (Drop now, or expiry),
// keeps its move only in its expired mark; the tile read the dropped mark alone, so it stopped counting that move.
test('Self-heals tiles: Moved up to harm counts a move kept in the expired mark of an entry dropped again', () => {
  const w = boot({ tab: 'selfheals' });
  const d = data();
  d.panels.declined.data.heals[0].entries = ENTRIES.filter((e) => !/s3$/.test(e.id));
  d.panels.declined.data.heals[0].dropped = [entry('h00000000000d4', { time: iso(T0 - 9 * DAY), effect: 'self-heals', why: 'w', finding: '[P2] again.js:1 dropped after its move',
    expired: { time: iso(T0 - 5 * DAY), why: 'harm', filed: 813 }, dropped: { time: iso(T0 - DAY), why: 'dropped' } })];
  deliver(w, d);
  assert.equal(tile(w, 'harm').querySelector('.sh-tile-n').textContent, '1');
  tile(w, 'harm').click();
  assert.deepEqual(qa(w, '.sh-list > .sh-rows .sh-gone-why').map((t) => t.textContent), ['moved up to harm as #813'], 'the move is shown with the card it was filed as');
});

// Bug: with no dropped entries, the harm tile showed nothing of the entry a review listed again after its move (s3).
test('Self-heals tiles: with no dropped entries, the harm tile shows the entry a review listed again', () => {
  const w = boot({ tab: 'selfheals' });
  const d = data();
  d.panels.declined.data.heals[0].dropped = [];
  deliver(w, d);
  tile(w, 'harm').click();
  assert.deepEqual(harmTitles(w), ['an old sighting']);
  assert.equal(q(w, '.sh-dropped-link'), null, 'no Dropped entries button with no dropped entries');
});

// Bugs (F1, F2 of the review of issue 2616): the harm rows sorted by when each entry was listed, not by the move up to
// harm each row shows (list A, then B; move B, then A: B came first, with Leaves soonest and with Newest alike); and no
// case changed the sort or picked a kind chip with the harm tile pressed, so a harm row list that kept one sort or
// obeyed the kind chip passed.
test('Self-heals tiles: harm rows sort by their move up to harm, follow the sort, and ignore the kind chip', () => {
  const w = boot({ tab: 'selfheals' });
  const d = data();
  // A: listed first, moved up last, seen once, waits. B: listed after A, moved up before A, seen 3 times, runs again.
  // B is sent before A (self-heals list h35d9e87aebe0): sent as A, B, the expected order, a sort that gave every harm row
  // the same time kept it and passed; sent as B, A, only a sort by the move time puts A first.
  d.panels.declined.data.heals[0].dropped = [
    entry('h00000000000dB', { time: iso(T0 - 5 * DAY), sightings: 3, effect: 'self-heals', why: 'w', heal: 'again', finding: '[P2] b.js:1 listed second',
      dropped: { time: iso(T0 - 4 * DAY), why: 'harm', filed: 821 } }),
    entry('h00000000000dA', { time: iso(T0 - 9 * DAY), sightings: 1, effect: 'self-heals', why: 'w', heal: 'wait', finding: '[P2] a.js:1 listed first',
      dropped: { time: iso(T0 - 2 * DAY), why: 'harm', filed: 820 } }),
  ];
  d.panels.declined.data.heals[0].entries = ENTRIES.filter((e) => !/s3$/.test(e.id));
  deliver(w, d);
  tile(w, 'harm').click();
  const BY_MOVE = ['listed first', 'listed second'];
  assert.deepEqual(harmTitles(w), BY_MOVE, 'Leaves soonest: the latest move up to harm first, not the latest listing');
  const sort = q(w, '.sh-sort'), sortBy = (k) => { sort.value = k; sort.dispatchEvent(new w.Event('change')); };
  sortBy('newest');
  assert.deepEqual(harmTitles(w), BY_MOVE, 'Newest: the latest move up to harm first, not the latest listing');
  sortBy('seen');
  assert.deepEqual(harmTitles(w), ['listed second', 'listed first'], 'Seen most reorders the harm rows: B is seen 3 times, A once');
  q(w, '.sh-chip[data-kind="wait"]').click();
  assert.deepEqual(harmTitles(w), ['listed second', 'listed first'], 'the Waits longer chip leaves both harm rows, B runs again');
  q(w, '.sh-chip[data-kind="again"]').click();
  assert.deepEqual(harmTitles(w), ['listed second', 'listed first'], 'the Runs again chip leaves both harm rows, A waits');
  assert.deepEqual(pressed(w), ['harm']);
});

// Bug (F3 of the review of issue 2616): no case opened the Dropped entries with the harm tile pressed, so a list that
// held only the harm moves then, or a close that cleared the tile, passed.
test('Self-heals tiles: the Dropped entries opened and closed with the harm tile pressed hold every dropped entry and keep the tile', () => {
  const w = open();
  tile(w, 'harm').click();
  q(w, '.sh-dropped-link').click();
  assert.equal(q(w, '.sh-dropped-link').getAttribute('aria-expanded'), 'true');
  assert.deepEqual(qa(w, '.sh-dropped > li .sh-row-title').map((t) => t.textContent), ['seen in the logs', 'an old wait', 'moved up long ago'],
    'every dropped entry, latest drop first: the expired one and the harm move of 40 days ago too');
  assert.deepEqual(pressed(w), ['harm'], 'opening the Dropped entries keeps the harm tile pressed');
  assert.deepEqual(harmTitles(w), ['seen in the logs', 'an old sighting'], 'and the harm rows stay');
  q(w, '.sh-dropped-link').click();
  assert.equal(q(w, '.sh-dropped'), null, 'a second click closes the Dropped entries');
  assert.deepEqual(pressed(w), ['harm'], 'closing the Dropped entries keeps the harm tile pressed');
  assert.deepEqual(harmTitles(w), ['seen in the logs', 'an old sighting']);
  assert.equal(filterSaid(w), 'Showing: moved up to harm, last 30 days × clear');
});
