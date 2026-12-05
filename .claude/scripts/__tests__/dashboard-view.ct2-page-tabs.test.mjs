// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's page (index.html): an old ?tab= address, the page keys app.js keeps (/ and Ctrl), and the KPI
// ribbon's tiles (head.js, drawn by app.js in #stats). Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, clone, deliver, next, full, withOpen, tiles, tile, fig, shownTiles, cases } from './dashboard-view.helpers.mjs';
import { v2, $, key, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const current = (w) => Array.from(w.document.querySelectorAll('#top-nav [aria-current="page"]'), (b) => b.dataset.nav);
const page = (o = {}, data = full()) => { const w = v2({ tab: 'overview', ...o }); deliver(w, data); return w; };

// The Control tab's parts are on Overview: an old link or bookmark to ?tab=control must not open an empty page.
test('v2 page: an address with ?tab=control shows Live Floor, and the page names Overview in its address', () => {
  const w = page({ tab: 'control' });
  assert.deepEqual([current(w), w.DASH_APP.tab], [['live'], 'overview'], '?tab=control opens Live Floor, on the Overview tab');
  assert.equal(new w.URL(w.location.href).searchParams.get('tab'), 'overview');
  assert.equal($(w, '#nav-control'), null, '?tab=control: no Control button is drawn');
  assert.equal(shown(w, 'belt').dataset.state, 'ready', 'Live Floor draws its panels');
});

// Issue 598. Bugs it catches: a key handler that also ran while a field had focus would take the "3" the owner typed
// in the Board filter, or would take a browser's own Ctrl key; and / with the Board out of view focused a filter that
// was not shown.
test('v2 page: / goes to the Board filter; no page key while typing in it or with Ctrl', () => {
  const w = page();
  key(w, '3', w.document.body, { ctrlKey: true });
  assert.deepEqual(current(w), ['live'], 'Ctrl+3 is left to the browser');
  key(w, '/');
  const filter = $(w, '#panel-board [data-filter="text"]');
  assert.ok(filter && w.document.activeElement === filter, '/ focuses the Board filter');
  assert.ok(!$(w, '#panel-board').hasAttribute('data-ct-off'), 'with the Board shown');
  const before = current(w);
  assert.equal(key(w, '1', filter), true, 'a key typed in the filter is not taken from it');
  assert.equal(key(w, '3', filter), true);
  assert.deepEqual(current(w), before, 'typing 1 or 3 in the Board filter opens no destination');
  // Bug it catches: ? that no longer opens the Keys list (ct-overlays.js), or that is taken from the Board filter, or
  // a close that leaves the focus on the list's hidden Close button.
  const keys = $(w, '#keys');
  assert.equal(key(w, '?', filter), true, 'a ? typed in the filter is not taken from it');
  assert.equal(keys.hidden, true, 'and opens no list');
  const was = $(w, '#nav-live');
  was.focus();
  key(w, '?', was);
  assert.equal(keys.hidden, false, '? shows the list of keys');
  key(w, 'Escape', w.document.activeElement);
  assert.deepEqual([keys.hidden, w.document.activeElement], [true, was], 'Esc hides it and gives the focus back to where it was');
  key(w, '?', was);
  $(w, '#keys-close').click();
  assert.deepEqual([keys.hidden, w.document.activeElement], [true, was], 'Close gives the focus back too');
});

// ---- the KPI ribbon's tiles ----
// Bug it catches: a tile with a label or figure other than the snapshot's, or a tile that links to another panel than
// its own (Landed today to Cost).
test('v2 page: the ribbon shows seven tiles in order with the figures of the snapshot, each a link to its panel', () => {
  const w = page({}, withOpen());
  assert.deepEqual(tiles(w).map((t) => t.querySelector('.stat-label').textContent), ['Cost today', 'Cost, 7 days', 'Cost per landed card', 'Cards building', 'Waiting to build', 'Landed today', 'Needs you']);
  assert.deepEqual(tiles(w).map((t) => fig(w, t.dataset.stat)), ['$4.25', '$14.00', '$1.00', '2 of 3', '3 · 4 held', '2', '2']);
  for (const t of tiles(w)) assert.equal(t.tagName, 'A', 'a tile is a link, reached by keyboard');
  // Queued links to Held & Queued (the Board), On the belt to the belt: each to the tab and view that show the panel,
  // at its anchor. Bug it catches: a link that opens another view (Landed today at view=cost shows Cost, not Landed).
  const at = (t) => { const u = new w.URL(t.getAttribute('href'), w.location.href); return [u.searchParams.get('tab'), u.searchParams.get('view'), u.hash]; };
  assert.deepEqual(tiles(w).map(at), [['cost', 'cost'], ['cost', 'cost'], ['cost', 'cost'], ['belt', 'active'], ['board', 'board'], ['landed', 'landed'], ['needs', null]].map(([id, view]) => ['overview', view, `#panel-${id}`]));
});

// Held: the Board's split of the open issues (by the owner, by a label or rule) when the snapshot has it. Bug it
// catches: the Held count that drops the owner's split.
test('v2 page: the Waiting to build tile counts the held issues of the Board\'s split', () => {
  const data = full();
  data.panels.board.data.open = { count: 186, split: { queued: 2, you: 3, labelOrRule: 180, belt: 1 }, held: [] };
  assert.equal(fig(page({}, data), 'queued'), '2 · 183 held');
});

// Without the Board's split (GitHub did not list the issues) the count is not known. Bug it catches: a 0 shown for a
// count that is not known.
test('v2 page: the Waiting to build tile shows a dash when the Board has no split', () => {
  const none = full();
  none.panels.board.data.open = { count: 9, held: [] };
  assert.equal(fig(page({}, none), 'queued'), '—', 'no split is no count');
});

// Bug it catches: with no record on the main checkout the Board part has no open of its own (repo null), only its
// others; the tile showed a dash where the Queue panel had counted both projects' ready issues.
test('v2 page: the Waiting to build tile counts every project when no record is steered', () => {
  const two = full();
  const split = (queued, you, labelOrRule) => ({ open: { count: 9, split: { queued, you, labelOrRule, belt: 0 }, held: [] } });
  two.panels.board.data = { repo: null, repos: ['sample', 'widgetshop'], others: { sample: split(2, 1, 0), widgetshop: split(3, 0, 2) } };
  assert.equal(fig(page({}, two), 'queued'), '5 · 3 held', 'every project is counted when no record is steered');
});

// Bug it catches: a count that showed a fraction on its way from 1 to 2.
test('v2 page: the tiles: a count moves through whole numbers only', () => {
  const data = full();
  // The tile reads the day's count, not the cards the snapshot keeps: both drop to one landing.
  data.panels.landed.data.cards = data.panels.landed.data.cards.slice(0, 1);
  data.panels.landed.data.count = 1;
  const w = page({}, data);
  assert.equal(fig(w, 'landed'), '1');
  next(w, full());
  const seen = [];
  for (let i = 0; i < 6; i += 1) {
    w.clock += 60;
    for (const f of w.frames.splice(0)) f();
    seen.push(fig(w, 'landed'));
  }
  for (const s of seen) assert.match(s, /^[12]$/, `no fraction on the way: ${s}`);
  assert.equal(seen[seen.length - 1], '2');
});

// Bug it catches: a figure not read shown as 0, which says nothing is spent or waiting.
test('v2 page: the tiles: a figure that is missing shows a dash, never 0', () => {
  const w = v2({ tab: 'overview' });
  assert.deepEqual(tiles(w).map((t) => fig(w, t.dataset.stat)), Array(7).fill('—'), 'before any data');
  const data = full();
  data.panels.cost.data.cards = null;
  data.panels.cost.data.cardsError = 'no cards.jsonl';
  data.panels.belt = { error: 'the belt was not read', data: null };
  data.panels.board.data.open = null;
  data.panels.needs.data.cards = null;
  delete data.panels.landed;
  deliver(w, data);
  assert.deepEqual(tiles(w).map((t) => fig(w, t.dataset.stat)), Array(7).fill('—'));
  for (const t of tiles(w)) assert.equal(t.dataset.known, 'false');
  assert.equal(tile(w, 'needs').dataset.tone, undefined, 'a Needs you not read is neither red nor green');
  const again = full();
  again.panels.cost.data.cards.perLandedUsd = null;
  again.panels.belt.data.cap = null;
  next(w, again);
  assert.equal(fig(w, 'per'), '—', 'no card landed: no average');
  assert.equal(fig(w, 'belt'), '2', 'no cap read: no "of"');
  assert.equal(fig(w, 'today'), '$4.25');
});

// Bug it catches: Needs you said its state by colour alone, or stayed red at zero.
test('v2 page: the tiles: Needs you is red when not zero and green at zero', () => {
  const w = page();
  assert.equal(tile(w, 'needs').dataset.tone, 'bad');
  assert.match(tile(w, 'needs').textContent, /2 cards are stopped for you/, 'said to a screen reader, not colour alone');
  const data = full();
  data.panels.needs.data.cards = { waiting: [], blocked: [] };
  next(w, data);
  w.clock += 400;
  while (w.frames.length) w.frames.shift()();
  assert.equal(fig(w, 'needs'), '0');
  assert.equal(tile(w, 'needs').dataset.tone, 'ok');
});

// Bug it catches: a 7-day total that left out steps with no price and did not say so.
test('v2 page: the tiles: 7 days says when steps are left out for want of a price', () => {
  const w = page();
  const week = tile(w, 'week');
  assert.equal(week.querySelector('.stat-mark').hidden, true, 'nothing left out: no mark');
  const data = full();
  Object.assign(data.panels.cost.data.cards, { unpricedSteps: 29, todayLeftOut: 0, weekLeftOut: 29, perLandedLeftOut: 0, unpriced: [] });
  next(w, data);
  assert.equal(week.querySelector('.stat-mark').hidden, false, 'a mark beside the figure');
  assert.equal(week.querySelector('.sr-only').textContent, ', 29 steps have no price', 'said to a screen reader');
  assert.match(week.title, /29 steps have no price/, 'and on hover');
  assert.equal(tile(w, 'today').querySelector('.stat-mark').hidden, true, 'today leaves none out');
  // A host from before the priced-steps figures gives no figure with an unpriced step in it: a dash, with the mark.
  const old = full();
  Object.assign(old.panels.cost.data.cards, { weekUsd: null, unpricedSteps: 3 });
  next(w, old);
  assert.equal(fig(w, 'week'), '—');
  assert.equal(week.querySelector('.stat-mark').hidden, false);
  assert.match(week.querySelector('.sr-only').textContent, /3 steps have no price/);
});

// Bug it catches: tiles that wrapped onto a second line, or dropped Today or Needs you, at a narrow width.
test('v2 page: the tiles: at a narrow width tiles drop from the right end of the order, Today and Needs you remain', () => {
  const w = page();
  const box = $(w, '#stats');
  let room = 250;
  Object.defineProperty(box, 'clientWidth', { get: () => room });
  for (const t of tiles(w)) t.getBoundingClientRect = () => ({ left: 0, top: 0, right: 100, bottom: 40, width: 100, height: 40 });
  w.dispatchEvent(new w.Event('resize'));
  assert.deepEqual(shownTiles(w), ['today', 'needs']);
  assert.equal(box.style.minWidth, '200px', 'the two that always show are the least room the tiles take');
  room = 450;
  w.dispatchEvent(new w.Event('resize'));
  assert.deepEqual(shownTiles(w), ['today', 'belt', 'queued', 'needs'], '7 days, per landed card and landed today go first');
  room = 520;
  w.dispatchEvent(new w.Event('resize'));
  assert.deepEqual(shownTiles(w), ['today', 'belt', 'queued', 'landed', 'needs']);
  room = 100;
  w.dispatchEvent(new w.Event('resize'));
  assert.deepEqual(shownTiles(w), ['today', 'needs'], 'never fewer than the two');
  room = 2000;
  next(w, full());
  w.dispatchEvent(new w.Event('resize'));
  assert.equal(shownTiles(w).length, 7, 'room again: all seven');
});

// Bug it catches: a figure that lands wider after its count kept the fit measured at its old width.
test('v2 page: the tiles: a figure that lands wider after its count is fitted again when the count ends', () => {
  const data = full();
  data.panels.landed.data.cards = data.panels.landed.data.cards.slice(0, 1);
  data.panels.landed.data.count = 1;
  const w = page({}, data);
  const box = $(w, '#stats');
  Object.defineProperty(box, 'clientWidth', { get: () => 640 });
  // A tile is 100 px wide, the Today tile as wide as its figure's text in 20 px characters.
  for (const t of tiles(w)) t.getBoundingClientRect = () => ({ width: t.dataset.stat === 'today' ? fig(w, 'today').length * 20 : 100 });
  w.dispatchEvent(new w.Event('resize'));
  assert.equal(shownTiles(w).length, 6, '$4.25 (100) and five more fit; the seventh does not');
  const wide = full();
  wide.panels.landed.data.cards = data.panels.landed.data.cards;
  // Landed today stays at 1: a count of its own that changed would end after Cost today's and refit the whole head,
  // so the case would succeed with Cost today skipping its own refit (the bug it catches).
  wide.panels.landed.data.count = 1;
  wide.panels.cost.data.cards.todayUsd = 1234.5;
  w.frames.length = 0;
  next(w, wide);
  w.clock += 400;
  while (w.frames.length) w.frames.shift()();
  assert.ok(fig(w, 'today').length > 5, `the figure landed wider: ${fig(w, 'today')}`);
  assert.equal(shownTiles(w).length, 5, 'the landed figure was measured: one more tile gives way');
});

// Bug it catches: a tile that jumped to its new figure with motion on, or moved under reduced motion.
test('v2 page: the tiles move with the live feed, counting with motion on and at once under reduced motion', () => {
  const w = v2({ tab: 'overview', feed: true });
  w.sources[0].emit('open');
  w.sources[0].emit('snapshot', full());
  assert.equal(fig(w, 'today'), '$4.25');
  const part = clone(full().panels.cost);
  part.data.cards.todayUsd = 6.25;
  w.frames.length = 0;
  w.sources[0].emit('panel', { id: 'cost', part, updatedAt: iso(T0) });
  // The head is drawn at the next frame, once for all the events that came before it (issue 498): the count starts there.
  for (const f of w.frames.splice(0)) f();
  assert.equal(fig(w, 'today'), '$4.25', 'the count starts from the value shown');
  w.clock += 400;
  while (w.frames.length) w.frames.shift()();
  assert.equal(fig(w, 'today'), '$6.25');
  const r = page({ reducedMotion: true });
  // The round the first draw queued (each panel measured again at its new width and with its grip shown): no motion.
  while (r.frames.length) r.frames.shift()();
  const d = full();
  d.panels.landed.data.cards.pop();
  d.panels.landed.data.count = 1;
  next(r, d);
  assert.equal(fig(r, 'landed'), '1', 'the new value at once');
  assert.equal(r.frames.length, 0, 'no frame was asked for');
});
