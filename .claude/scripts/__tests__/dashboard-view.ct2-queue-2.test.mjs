// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Queue, its view Held & Queued (the Board panel), with the loop bar at Live Floor's On the Belt and
// Push and tests at its Push & Checks, on index.html's page: the loop steered from the page, one POST control a change. dashboard-view.ct2-queue-3.test.mjs holds the rest,
// split so the runner runs the two side by side. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, clone, state, deliver, next, tick, later, settle, key, P, CONTROL, full, bcard, column, inCol, act, note, record, dragTo, ruled, queueCards, cases, factText } from './dashboard-view.helpers.mjs';
import { v2, $, shown, pulseHead } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page on Queue, at Held & Queued.
const queue = () => v2({ query: '?tab=overview&view=board' });
// Each panel in the view that shows it (shown()): Held & Queued shows only the Board, the loop bar is Live Floor's On
// the Belt and Push and tests its Push & Checks. Bug it catches: a check that read or clicked a hidden panel.
const board = (w) => shown(w, 'board'), loopP = (w) => shown(w, 'board-loop'), pushP = (w) => shown(w, 'board-push');

// Redesign B: On the belt, Needs you and Landed today show the cards being built, in review, that need the owner and
// that landed today, so Held and queued issues draws Held and Queue only. Bug it catches: a column Building, Review,
// Needs you or Landed today drawn again, or one of those cards shown in this panel, for a snapshot with a card in each.
test('the Board: Held and Queue only, with their cards, each one empty, and the queue when GitHub did not list the issues', () => {
  const w = queue();
  const data = full(), b = data.panels.board.data;
  assert.ok(b.building.length && b.review.length && b.waiting.length && b.blocked.length && b.landed.length, 'the snapshot has a card in each state');
  deliver(w, data);
  assert.deepEqual(Array.from(board(w).querySelectorAll('.board-col'), (x) => x.dataset.col), ['held', 'queue'], 'the columns Held and Queue');
  assert.deepEqual(Array.from(board(w).querySelectorAll('.board-head'), (x) => x.firstChild.textContent), ['Held (not built)', 'Queue (builds next)']);
  for (const k of ['building', 'review', 'needs', 'landed']) assert.equal(column(w, k), null, `no column ${k}`);
  // The rule-skipped #23 is not queued: it is in Held, with its rule.
  assert.deepEqual(['held', 'queue'].map((k) => inCol(w, k)), [[76, 23], [20, 21, 22]]);
  for (const n of [5, 63, 12, 13, 7, 8]) assert.equal(bcard(w, n), null, `#${n} (building, review, needs you or landed) is not in this panel`);
  assert.deepEqual(Array.from(board(w).querySelectorAll('.board-col > .board-head .panel-count'), (x) => x.textContent), ['2', '3']);
  assert.equal(bcard(w, 76).getAttribute('draggable'), 'true');
  assert.equal(bcard(w, 20).getAttribute('draggable'), 'true');
  const none = clone(data);
  Object.assign(none.panels.board.data, { held: [], queue: [], skipped: [], building: [], review: [], waiting: [], blocked: [], landed: [], today: { landed: 0, usd: 0 } });
  next(w, none);
  assert.equal(state(w, 'board'), 'ready', 'a board with no card is still the loop to steer');
  assert.deepEqual(Array.from(board(w).querySelectorAll('.board-empty'), (x) => x.textContent),
    ['Drag a card here to hold it.', 'Nothing queued, and nothing holds an issue: each open issue is on the belt, or Conveyor built it.']);
  assert.deepEqual(Array.from(board(w).querySelectorAll('.board-head .panel-count'), (x) => x.textContent), ['0', '0']);
  assert.ok(act(loopP(w), 'pause'), 'the bar stays');
  const unlisted = clone(data);
  Object.assign(unlisted.panels.board.data, { held: null, queue: null, skipped: null, issuesError: 'GitHub did not list the open issues on buildhost.' });
  next(w, unlisted);
  shown(w, 'board');
  for (const k of ['held', 'queue']) {
    assert.equal(column(w, k).querySelector('.warn-note').textContent, 'GitHub did not list the open issues on buildhost.', `${k} says why it is not listed`);
    assert.equal(column(w, k).querySelector('.board-empty'), null, `${k} is never shown as empty`);
  }
});

// A long check run holds the loop paused: without its tile the Board looks as if nothing runs.
test('the Board: a check run shows its counts, failed and running lanes, every lane five at a time, and the loop paused for it', () => {
  const w = queue();
  const data = full();
  const lane = (name, st, more = {}) => ({ name, state: st, started: null, sec: null, ...more });
  const lanes = [lane('p0', 'passed', { sec: 60 }), lane('p1', 'passed', { sec: 60 }), lane('p2', 'passed', { sec: 60 }), lane('broken-0', 'failed', { sec: 120 }),
    lane('busy-0', 'running', { started: iso(T0 - 90000) }), lane('busy-1', 'running', { started: iso(T0 - 30000) }),
    lane('q0', 'queued'), lane('q1', 'queued'), lane('q2', 'queued'), lane('q3', 'queued')];
  const run = { repo: 'sample', name: 'nightly', sha: '0123456789ab', started: iso(T0 - 600000), ended: null, result: null, lanes,
    counts: { passed: 3, failed: 1, running: 2, queued: 4, reused: 0 }, done: 4, all: 10, leftSec: 225 };
  Object.assign(data.panels.board.data, { state: 'paused', control: { ...clone(CONTROL), mode: 'pause' }, checkRuns: [run] });
  deliver(w, data);
  const tile = () => pushP(w).querySelector('[data-figure="checkrun"]');
  const t = factText(tile());
  for (const s of ['nightly', '0123456', '10 min', 'Lanes 4 of 10', 'Left ~3 min', '3 passed', '1 failed', '2 running', '4 queued', 'Failed: broken-0', 'Running: busy-0 (1 min), busy-1 (30 s)']) {
    assert.ok(t.includes(s), `the tile says ${s}: ${t}`);
  }
  assert.ok(!t.includes('0123456789ab'), 'the commit is short');
  // Bug it catches (#2955): the check run's facts drawn as words in a run of text ("4/10 lanes  3 passed  1 failed"):
  // the lanes not a measure with its share bar, a count not a tile, a failed count with no colour, a 0 not dim, or a
  // failed or running lane's name not drawn as code.
  const ms = Array.from(tile().querySelectorAll('.fact-measure'), factText);
  assert.deepEqual(ms, ['Lanes 4 of 10 ', 'Left ~3 min'], 'the lanes and the time left are measures, the lanes with their share');
  assert.equal(tile().querySelector('.fact-measure .fact-fill').style.width, '40%', 'the bar is the lanes done of all');
  assert.deepEqual(Array.from(tile().querySelectorAll('.board-split > .fact-count'), (c) => [factText(c), c.className]),
    [['3 passed', 'fact-count fact-ok'], ['1 failed', 'fact-count fact-bad'], ['2 running', 'fact-count fact-info'], ['4 queued', 'fact-count']]);
  assert.deepEqual(Array.from(tile().querySelectorAll('.board-check-failed > code'), (c) => c.textContent), ['broken-0'], 'a failed lane is code');
  assert.deepEqual(Array.from(tile().querySelectorAll('.board-check-running > code'), (c) => c.textContent), ['busy-0', 'busy-1'], 'a running lane is code');
  assert.match(loopP(w).querySelector('.board-state').textContent, /Paused for nightly/);
  // The same snapshot a minute on: the run's time and its running lanes' times count on.
  tick(w, 60000);
  next(w, clone(data));
  for (const s of ['11 min', 'Running: busy-0 (2 min), busy-1 (1 min)']) assert.ok(tile().textContent.includes(s), `a minute on, the tile says ${s}: ${tile().textContent}`);
  const items = () => tile().querySelectorAll('.board-check-list li').length;
  assert.equal(items(), 5, 'every lane, five at first');
  act(tile(), 'lanes-more').click();
  assert.equal(items(), 10, 'Show more shows the rest');
  assert.equal(act(tile(), 'lanes-more'), null, 'no Show more once every lane is shown');
  // Fewer than a quarter done: the host gives no estimate, and none is drawn.
  // The same redraw with no failed case: its 0 is dim and stays in its place.
  next(w, Object.assign(clone(data), { panels: { ...clone(data.panels), board: { error: null, data: { ...clone(data.panels.board.data), checkRuns: [{ ...run, done: 2, leftSec: null, counts: { ...run.counts, failed: 0 } }] } } } }));
  // Bug it catches: a Left measure kept from the draw before, after the host stopped sending an estimate.
  assert.deepEqual(Array.from(tile().querySelectorAll('.fact-measure'), factText), ['Lanes 2 of 10 '], 'no time left without an estimate');
  // Bug it catches: a 0 count that looks like any other, or a tile out of order after the redraw.
  assert.deepEqual(Array.from(tile().querySelectorAll('.board-split > .fact-count'), (c) => [factText(c), c.className]),
    [['3 passed', 'fact-count fact-ok'], ['0 failed', 'fact-count fact-bad fact-zero'], ['2 running', 'fact-count fact-info'], ['4 queued', 'fact-count']]);
  const bad = clone(data); bad.panels.board.data.checkRuns = [{ repo: 'sample', error: 'check run: progress unreadable: jq: parse error' }];
  next(w, bad);
  assert.ok(tile().textContent.includes('check run: progress unreadable: jq: parse error'), 'an unreadable run is said');
  shown(w, 'board');
  assert.deepEqual(inCol(w, 'queue'), [20, 21, 22], 'the rest of the Board still draws');
  assert.match(loopP(w).querySelector('.board-state .chip').textContent, /Paused$/,'paused, and not for a run it cannot read');
  // A record the Board does not steer: its run is drawn, named by its repo, and the loop is not paused for it.
  const other = clone(data); other.panels.board.data.checkRuns = [{ ...run, repo: 'widgetshop' }];
  next(w, other);
  assert.ok(tile().textContent.includes('Check run, widgetshop'), `the run of another record names it: ${tile().textContent}`);
  assert.match(loopP(w).querySelector('.board-state .chip').textContent, /Paused$/,'paused, and not for another record\'s run');
  // No record steered: the Board says so, and another record's run is still drawn, its lanes still five at a time.
  const unsteered = clone(data); unsteered.panels.board = { error: null, data: { repo: null, checkRuns: [{ ...run, repo: 'widgetshop' }] } };
  next(w, unsteered);
  assert.match(board(w).textContent, /Nothing to steer here/);
  assert.ok(tile().textContent.includes('Check run, widgetshop'), `the run with no record steered: ${board(w).textContent}`);
  act(tile(), 'lanes-more').click();
  assert.equal(items(), 10, 'Show more shows the rest with no record steered');
  const none = clone(data); delete none.panels.board.data.checkRuns;
  next(w, none);
  assert.equal(tile(), null, 'a part without a check run draws no tile');
});

test('the Board: a card dragged between Held and Queue, or onto a queued card, sends that one change', async () => {
  const w = queue();
  deliver(w, full());
  assert.equal(dragTo(w, bcard(w, 21), column(w, 'held')), true, 'Held takes a queued card');
  await settle();
  assert.deepEqual(w.posts.pop(), { url: 'control', body: { action: 'hold', args: ['21'], repo: 'sample' } });
  dragTo(w, bcard(w, 22), bcard(w, 20));
  await settle();
  assert.deepEqual(w.posts.pop(), { url: 'control', body: { action: 'order', args: ['--was', '[]', '22'], repo: 'sample' } }, 'dropped on #20, #22 goes first');
  // Released onto a queued card: put before it while still held, then released, so the loop never picks it out of
  // place between the two; the issues the record already put first keep their place.
  dragTo(w, bcard(w, 76), bcard(w, 21));
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'order', args: ['--was', '[]', '20', '76'], repo: 'sample' } }, { url: 'control', body: { action: 'release', args: ['76'], repo: 'sample' } }]);
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('bad issue') };
  dragTo(w, bcard(w, 76), bcard(w, 21));
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'order', args: ['--was', '[]', '20', '76'], repo: 'sample' } }], 'an order the host refused releases nothing');
  w.reply = null;
  dragTo(w, bcard(w, 76), column(w, 'queue'));
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'release', args: ['76'], repo: 'sample' } }], 'released where the loop puts it');
  dragTo(w, bcard(w, 76), column(w, 'held'));
  dragTo(w, bcard(w, 20), bcard(w, 20));
  await settle();
  assert.deepEqual(w.posts, [], 'a drop that changes nothing sends nothing');
  // The host's answer moves the card at once; the next snapshot is the loop as it stands.
  w.reply = record({ held: [76, 21] });
  dragTo(w, bcard(w, 21), column(w, 'held'));
  await settle();
  assert.deepEqual([inCol(w, 'held'), inCol(w, 'queue')], [[76, 21, 23], [20, 22]]);
  assert.match(note(w), /^Done\./);
  w.reply = record({ order: [22, 20] });
  dragTo(w, bcard(w, 22), bcard(w, 20));
  await settle();
  assert.deepEqual(inCol(w, 'queue'), [22, 20, 21]);
  assert.equal(bcard(w, 22).textContent.includes('Next in the queue'), true);
  const later2 = full(T0 + 60000); later2.panels.board.data.landed.pop();  // begun after the answers
  next(w, later2);
  assert.deepEqual([inCol(w, 'held'), inCol(w, 'queue')], [[76, 23], [20, 21, 22]], 'the snapshot replaces what the host answered');
});

// Bug it catches (#1798): with no pins before a move in the queue, its Undo sent `control order` with no issues, which
// the engine refuses (it would clear the list), so the move could not be undone; Undo unpins what the move pinned.
test('the Board: Undo of a move in the queue, with no pins before, unpins the issues the move pinned', async () => {
  const w = queue();
  deliver(w, full());
  dragTo(w, bcard(w, 22), bcard(w, 20));
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'order', args: ['--was', '[]', '22'], repo: 'sample' }], 'saved order [], #22 dragged onto #20');
  w.document.querySelector('[data-act="undo"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'unpin', args: ['22'], repo: 'sample' }], 'Undo of order [22] over saved order []');
});

// Bug (#1558): a pin of an issue filed after the open list was read (#90, above every listed number) is kept by the
// engine, but a move in the queue sent the order without it, and the host replaced the saved order, so #90 lost its pin.
test('the Board: a move in the queue keeps the pin of an issue newer than the open list', async () => {
  const w = queue();
  const d = full();
  d.panels.board.data.control.order = [90, 21];
  d.panels.board.data.open = { issues: [20, 21, 22].map((issue) => ({ issue })) };
  deliver(w, d);
  dragTo(w, bcard(w, 22), bcard(w, 20));
  await settle();
  assert.deepEqual(w.posts.pop(), { url: 'control', body: { action: 'order', args: ['--was', '["90","21"]', '90', '22', '20', '21'], repo: 'sample' } }, 'the order sent keeps #90 first');
});

// Bug it catches: a pinned card id (`control order` takes card ids) is in no issue queue, so a move in the queue sent
// the order without it, and the host saved the order with the card's pin lost.
test('the Board: a move in the queue keeps a pinned card id', async () => {
  const w = queue();
  const d = full(), id = 'c20261101T000001-sample-0';
  d.panels.board.data.control.order = [id, 21];
  d.panels.board.data.open = { issues: [20, 21, 22].map((issue) => ({ issue })) };
  deliver(w, d);
  dragTo(w, bcard(w, 22), bcard(w, 20));
  await settle();
  assert.deepEqual(w.posts.pop(), { url: 'control', body: { action: 'order', args: ['--was', JSON.stringify([id, '21']), id, '22', '20', '21'], repo: 'sample' } }, `saved order [${id}, 21], #22 dragged onto #20: the card id stays first`);
});

// Bug it catches: the Queue drew only issue rows, so a card pinned by its id (`control order`) showed nowhere on the
// Board. Bug it catches too: the card pins were drawn after all the pinned issues, so with order [C, 20] #20 showed
// first, though pick() takes ordered issues and cards by their place in the order.
test('the Board: the Queue shows a pinned card id as text, at its place among the pinned issues', () => {
  const w = queue();
  const d = full(), id = 'c20261101T000001-sample-0';
  d.panels.board.data.control.order = [id, 20];
  deliver(w, queueCards(d, [id]));
  const rows = Array.from(w.document.querySelectorAll('.board-col[data-col="queue"] .board-cards > li'), (x) => x.dataset.card || x.dataset.issue);
  assert.deepEqual(rows, [id, '20', '21', '22'], `order [${id}, 20], queue #20 #21 #22: the Queue's rows`);
  // The queued card also has its own row in the Queue's card group (with Start now): these read the pin's row.
  assert.equal(w.document.querySelector(`.board-col[data-col="queue"] .board-pin[data-card="${id}"] code`).textContent, id, `order [${id}, 20]: the card id is not shown as its text`);
  const acts = Array.from(w.document.querySelectorAll(`.board-col[data-col="queue"] .board-pin[data-card="${id}"] button`), (b) => b.dataset.act);
  assert.deepEqual(acts, ['pin-down', 'unpin'], `order [${id}, 20]: the first row has no Move up, and Move down past #20`);
});

// Bug it catches: Move up and Move down of a card pin swapped it only with another card pin, so with order [20, C]
// the card could never go ahead of #20, though pick() would take it first.
test('the Board: Move up of a pinned card id moves it past the pinned issue above it', async () => {
  const w = queue();
  const d = full(), id = 'c20261101T000001-sample-0';
  d.panels.board.data.control.order = [20, id];
  deliver(w, queueCards(d, [id]));
  act(w.document.querySelector(`.board-col[data-col="queue"] .board-pin[data-card="${id}"]`), 'pin-up').click();
  await settle();
  assert.deepEqual(w.posts.pop(), { url: 'control', body: { action: 'order', args: ['--was', JSON.stringify(['20', id]), id, '20'], repo: 'sample' } }, `Move up of ${id} in order [20, ${id}]`);
});

// Bug: the newer pin was put at the front of the order sent, so with saved order [20, 90, 21] a drag of #22 onto #21
// sent 90 20 22 21, and the host saved #90 ahead of #20, against the order the user set.
test('the Board: a move in the queue keeps a newer pin behind the pins that were above it', async () => {
  const w = queue();
  const d = full();
  d.panels.board.data.control.order = [20, 90, 21];
  d.panels.board.data.open = { issues: [20, 21, 22].map((issue) => ({ issue })) };
  deliver(w, d);
  dragTo(w, bcard(w, 22), bcard(w, 21));
  await settle();
  assert.deepEqual(w.posts.pop(), { url: 'control', body: { action: 'order', args: ['--was', '["20","90","21"]', '20', '90', '22', '21'], repo: 'sample' } }, 'saved order [20, 90, 21], #22 dragged onto #21: #90 stays after #20');
});

// Bug: the newer pin went just after the pin the record had above it even when that pin was the issue moved, so with
// saved order [20, 21, 90] a drag of #21 onto #20 sent 21 90 20, and the host saved #90 ahead of #20.
test('the Board: a move in the queue keeps a newer pin behind a pin the moved issue moves past', async () => {
  const w = queue();
  const d = full();
  d.panels.board.data.control.order = [20, 21, 90];
  d.panels.board.data.open = { issues: [20, 21, 22].map((issue) => ({ issue })) };
  deliver(w, d);
  dragTo(w, bcard(w, 21), bcard(w, 20));
  await settle();
  assert.deepEqual(w.posts.pop(), { url: 'control', body: { action: 'order', args: ['--was', '["20","21","90"]', '21', '20', '90'], repo: 'sample' } }, 'saved order [20, 21, 90], #21 dragged onto #20: #90 stays after #20');
});

// Bug: the issue moved was never taken as a pin above the newer one, so with saved order [20, 90, 21] a drag of #20
// onto #21, which leaves the Queue as it was, sent 90 20 21, and the host saved #90 ahead of #20.
test('the Board: a move in the queue that keeps the moved issue in place keeps a newer pin behind it', async () => {
  const w = queue();
  const d = full();
  d.panels.board.data.control.order = [20, 90, 21];
  d.panels.board.data.open = { issues: [20, 21, 22].map((issue) => ({ issue })) };
  deliver(w, d);
  dragTo(w, bcard(w, 20), bcard(w, 21));
  await settle();
  assert.deepEqual(w.posts.pop(), { url: 'control', body: { action: 'order', args: ['--was', '["20","90","21"]', '20', '90', '21'], repo: 'sample' } }, 'saved order [20, 90, 21], #20 dragged onto #21: #90 stays after #20');
});

// Bug: the newer pin followed the issue moved even when it moved down past a pin the record had below the newer pin,
// so with saved order [20, 90, 21, 22] a drag of #20 onto #22 sent 21 20 90 22, and the host saved #90 below #21.
test('the Board: a move down in the queue keeps a newer pin above a pin that was below it', async () => {
  const w = queue();
  const d = full();
  d.panels.board.data.control.order = [20, 90, 21, 22];
  d.panels.board.data.open = { issues: [20, 21, 22].map((issue) => ({ issue })) };
  deliver(w, d);
  dragTo(w, bcard(w, 20), bcard(w, 22));
  await settle();
  assert.deepEqual(w.posts.pop(), { url: 'control', body: { action: 'order', args: ['--was', '["20","90","21","22"]', '90', '21', '20', '22'], repo: 'sample' } }, 'saved order [20, 90, 21, 22], #20 dragged onto #22: #90 stays above #21');
});

test('the Board at phone width: Hold, Release, Move up and Move down on each card, and the arrow keys', async () => {
  const w = queue();
  deliver(w, full());
  const cases = [
    [() => act(bcard(w, 20), 'hold').click(), { action: 'hold', args: ['20'] }],
    [() => act(bcard(w, 76), 'release').click(), { action: 'release', args: ['76'] }],
    [() => act(bcard(w, 21), 'up').click(), { action: 'order', args: ['--was', '[]', '21'] }],
    [() => act(bcard(w, 20), 'down').click(), { action: 'order', args: ['--was', '[]', '21', '20'] }],
    [() => key(w, bcard(w, 22), 'ArrowUp'), { action: 'order', args: ['--was', '[]', '20', '22'] }],
    [() => key(w, bcard(w, 21), 'ArrowLeft'), { action: 'hold', args: ['21'] }],
    [() => key(w, bcard(w, 76), 'ArrowRight'), { action: 'release', args: ['76'] }],
  ];
  for (const [fn, body] of cases) {
    fn();
    await settle();
    assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { ...body, repo: 'sample' } }]);
  }
  act(bcard(w, 20), 'up').click();
  act(bcard(w, 22), 'down').click();
  key(w, bcard(w, 76), 'ArrowLeft');
  key(w, bcard(w, 23), 'ArrowUp');
  dragTo(w, bcard(w, 23), bcard(w, 20));
  await settle();
  assert.deepEqual(w.posts, [], 'the first cannot go up, the last cannot go down, a held card is held already, and a rule-skipped card has no place in the order');
  assert.equal(act(bcard(w, 76), 'hold'), null, 'a held card has Release only');
  assert.deepEqual([act(bcard(w, 23), 'up'), act(bcard(w, 23), 'down')], [null, null], 'a rule-skipped card is not moved');
  for (const b of board(w).querySelectorAll('.board-moves button')) assert.ok(b.type === 'button' && /#\d+/.test(b.getAttribute('aria-label')), 'each names its card');
  assert.match(bcard(w, 20).getAttribute('aria-label'), /the up and down arrows move it/);
});

test('the Board: a rule-skipped card is in Held with its rule, shown once, and a drag does not queue it', async () => {
  const w = queue();
  deliver(w, full());
  assert.deepEqual([inCol(w, 'held'), inCol(w, 'queue')], [[76, 23], [20, 21, 22]], 'it is not queued, so it is held');
  assert.ok(bcard(w, 23).textContent.includes('Skipped by a rule: area:infra'));
  assert.equal(act(bcard(w, 23), 'release'), null, 'no one but the rule holds it: there is nothing to release');
  assert.match(bcard(w, 23).textContent, /change it in Rules to queue it/);
  dragTo(w, bcard(w, 23), column(w, 'queue'));
  await settle();
  assert.deepEqual(w.posts, [], 'a drag alone does not queue it');
  assert.match(note(w), /A rule skips #23\. To queue it, change the rule in Rules\./);
  // The next snapshot lists it under holding and under skipped: it is one card, in Held, held by you and by the rule.
  const later = full();
  later.panels.board.data.control.held = [76, 23];
  later.panels.board.data.held.push({ repo: 'sample', card: null, issue: 23, title: 'Infra thing', url: `${P}/23` });
  next(w, later);
  assert.deepEqual([inCol(w, 'held'), inCol(w, 'queue')], [[76, 23], [20, 21, 22]]);
  assert.deepEqual(Array.from(bcard(w, 23).querySelectorAll('.chip[data-reason]'), (c) => c.dataset.reason), ['you', 'rule']);
  w.reply = record({ held: [76] });
  act(bcard(w, 23), 'release').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'release', args: ['23'], repo: 'sample' } }]);
  assert.deepEqual([inCol(w, 'held'), inCol(w, 'queue')], [[76, 23], [20, 21, 22]], 'released by you, the rule still holds it');
});

test('the Board: a card released with no place in the order goes where pick puts it, not first', async () => {
  const released = async (priority, followup, over, dates) => {
    const w = queue(), d = full();
    Object.assign(d.panels.board.data.held[0], { priority, followup, retried: false });
    d.panels.board.data.queue[0].priority = 'P0';
    if (dates) [d.panels.board.data.held[0], ...d.panels.board.data.queue].forEach((x, i) => { x.created = dates[i]; });
    deliver(w, d);
    w.reply = record({ held: [], ...over });
    act(bcard(w, 76), 'release').click();
    await settle();
    assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'release', args: ['76'], repo: 'sample' } }]);
    return inCol(w, 'queue');
  };
  assert.deepEqual(await released('P2', false), [20, 21, 22, 76], 'a P2 beside queued P0 work is not shown next; the older P2s go first');
  assert.deepEqual(await released('P0', false), [20, 76, 21, 22], 'a P0 goes before the P2s, after the follow-up');
  assert.deepEqual(await released('P3', true), [20, 76, 21, 22], 'a P3 follow-up goes before the P2s that are not, after the P0 follow-up');
  assert.deepEqual(await released('P1', false, { order: [22] }), [22, 20, 76, 21], 'the ordered issues keep the front');
  const dates = ['2026-01-01T00:00:00Z', '2026-01-15T00:00:00Z', '2026-02-01T00:00:00Z', '2026-03-01T00:00:00Z'];
  assert.deepEqual(await released('P2', false, {}, dates), [20, 76, 21, 22], 'an older issue with a higher number (moved in) goes before the newer P2s, by its createdAt');
  assert.deepEqual(await released('P2', false, {}, [dates[3], ...dates.slice(0, 3)]), [20, 21, 22, 76], 'a newer one goes after them');
});

test('the Board: Stop now asks for a second click, and forgets the first after a while', async () => {
  const w = queue();
  deliver(w, full());
  act(loopP(w), 'stop').focus();
  act(loopP(w), 'stop').click();
  await settle();
  assert.deepEqual(w.posts, [], 'one click stops nothing');
  assert.equal(act(loopP(w), 'stop').textContent, 'Click again: stop and requeue 2 cards', 'its second click names what it ends');
  assert.equal(act(loopP(w), 'stop').getAttribute('aria-pressed'), 'true');
  assert.equal(w.document.activeElement, act(loopP(w), 'stop'), 'the focus stays on it');
  act(loopP(w), 'stop').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'stop', args: [], repo: 'sample' } }]);
  assert.equal(act(loopP(w), 'stop').textContent, 'Stop now and requeue 2 cards');
  act(loopP(w), 'stop').click();
  later(w);
  assert.equal(act(loopP(w), 'stop').textContent, 'Stop now and requeue 2 cards', 'the first click is forgotten');
  act(loopP(w), 'stop').click();
  await settle();
  assert.deepEqual(w.posts, [], 'so the next click is a first one again');
});

// Start now (`control now <issue>`) builds an issue beyond the cap, so it costs a card: one click must send nothing.
// Bugs it catches: `now` sent on the first click; Start now shown on a split's umbrella or on a card that waits on an
// open issue (the engine refuses both), or missing on a card control force sent past its wait (the engine takes it) or
// on a Held card; a refusal that hides the engine's words.
test('the Board: Start now sends now only on the second click, and is not on an umbrella or a card that waits', async () => {
  const w = queue(), d = full(), b = d.panels.board.data;
  b.held[0].umbrella = [90, 91];
  Object.assign(b.queue[1], { waitsFor: [99], forced: true });
  b.held.push({ repo: 'sample', card: null, issue: 77, title: 'Waits on one', url: `${P}/77`, reasons: [{ kind: 'you' }, { kind: 'waits', waitsFor: [99] }] },
    { repo: 'sample', card: null, issue: 78, title: 'Held by you', url: `${P}/78`, reasons: [{ kind: 'you' }] },
    { repo: 'sample', card: null, issue: 79, title: 'Held, forced', url: `${P}/79`, forced: true, waitsFor: [99], reasons: [{ kind: 'you' }, { kind: 'waits', waitsFor: [99] }] });
  b.control.held = [76, 77, 78, 79];
  deliver(w, d);
  assert.deepEqual([act(bcard(w, 76), 'now'), act(bcard(w, 77), 'now')], [null, null], 'no Start now on umbrella #76 [90, 91] or held #77 waiting on #99');
  assert.ok(act(bcard(w, 21), 'now'), 'Start now on queued #21, forced past #99');
  // The engine's snapshot keeps forced on a Held card (deps.test.sh t_depguard: queue.holding); its Start now stays.
  assert.ok(act(bcard(w, 79), 'now'), 'Start now on held #79, forced past #99');
  act(bcard(w, 20), 'now').click();
  await settle();
  assert.deepEqual(w.posts, [], 'one click on Start now of #20 sends nothing');
  assert.equal(act(bcard(w, 20), 'now').textContent, 'Click again to start #20 now');
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: #20 already has a card on the belt') };
  act(bcard(w, 20), 'now').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'now', args: ['20'], repo: 'sample' } }], 'the second click on Start now of #20 sends now');
  assert.match(note(w), /^Not done: .*#20 already has a card on the belt/, 'a refusal shows the engine\'s words');
  assert.equal(act(bcard(w, 20), 'now').textContent, 'Start now', 'the button is a first click again');
  w.reply = record({ held: [76, 77] });
  act(bcard(w, 78), 'now').click();
  act(bcard(w, 78), 'now').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'now', args: ['78'], repo: 'sample' } }], 'two clicks on Start now of held #78 send now');
});

// Bug it catches: Depends on… added an open issue to a ready card, the card said "Now waits on", and Start now stayed
// on it until the next snapshot, for a start the engine refuses.
test('the Board: Start now goes from a card once Depends on… adds an issue to it', async () => {
  const w = queue();
  deliver(w, full());
  assert.ok(act(bcard(w, 20), 'now'), 'Start now on ready #20');
  act(bcard(w, 20), 'depends').click();
  await settle();
  const f = act(bcard(w, 20), 'dep-input');
  f.value = '76'; f.dispatchEvent(new w.Event('input'));
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('conveyor: #20 now waits on #76'), headers: { get: () => null } };
  act(bcard(w, 20), 'dep-add').click();
  await settle(); await settle();
  assert.match(bcard(w, 20).textContent, /Now waits on #76/);
  assert.equal(act(bcard(w, 20), 'now'), null, 'no Start now on #20 once it waits on #76');
});

// Bug it catches: a Start now the host took, on a loop that picks nothing, said it starts, so the owner waited for a
// card that never came. Each case is the state the snapshot shows when Start now on #20 is answered.
for (const [name, over, said] of [
  ['running', {}, /^#20 starts at the next pick, beyond the cap when no slot is free\./],
  ['project paused', { state: 'paused', mode: 'pause' }, /^#20 does not start yet\. Paused by you \(Pause sample\)\. Resume sample to pick again\. Then #20 starts/],
  ['daily limit', { state: 'paused by daily limit' }, /^#20 does not start yet\. Paused: today's spend .* daily limit\./],
  ['loop not running', { loop: false }, /^#20 does not start yet\. Conveyor's loop does not run for sample\./],
  // Pause all projects pauses the machine and leaves the project's own state running.
  ['every project paused', { machine: 'paused' }, /^#20 does not start yet\. Every project paused by you \(Pause all projects\)\. Resume all projects to pick again\. Then #20 starts/],
]) {
  test(`the Board: Start now's line says what stops the pick: ${name}`, async () => {
    const w = queue(), d = full(), b = d.panels.board.data;
    if (over.state) b.state = over.state;
    if (over.machine) d.panels.machine.data.state = over.machine;
    if (over.loop === false) b.loop = false;
    b.control.mode = over.mode || 'run';
    deliver(w, d);
    w.reply = record({ held: [], mode: over.mode || 'run' });
    act(bcard(w, 20), 'now').click();
    act(bcard(w, 20), 'now').click();
    await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body.action), ['now']);
    assert.match(note(w), said, `state ${JSON.stringify(over)}`);
  });
}

// Bug it catches: a project paused while already over its daily dollar limit (or its weekly-limit guard), resumed and
// sent Start now before the next snapshot: the host's record says run, so the line said the issue starts at the next
// pick, while state() in lib/control.sh still gives the picker "paused by daily limit" (or "paused by guard").
for (const [name, over, said] of [
  ['daily limit', { todayUsd: 9.5, rules: { dayusd: 10 } }, /^#20 does not start yet\. Paused: today's spend .* daily limit\./],
  ['weekly-limit guard', { reading: 95 }, /^#20 does not start yet\. .*Then #20 starts at the next pick/],
]) {
  test(`the Board: Start now's line on a project resumed while over its ${name}, before a snapshot shows the resume`, async () => {
    const w = queue(), d = full(), b = d.panels.board.data;
    Object.assign(b, { state: 'paused', todayUsd: over.todayUsd ?? 0, todayEstimate: 0 });
    b.guard.reading = over.reading ?? 44;
    b.control.mode = 'pause';
    if (over.rules) Object.assign(b.control.rules, over.rules);
    deliver(w, d);
    w.reply = record({ held: [], mode: 'run', rules: { ...CONTROL.rules, ...over.rules } });
    act(bcard(w, 20), 'now').click();
    act(bcard(w, 20), 'now').click();
    await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body.action), ['now']);
    assert.match(note(w), said, `snapshot paused, today's spend ${b.todayUsd}, reading ${b.guard.reading}, record ${JSON.stringify(b.control.rules)} answered with mode run`);
  });
}

// Bug it catches: after Pause all projects in the machine head, before a snapshot shows it, Start now said the issue
// starts at the next pick (machineState read the snapshot alone) while the picker refused every card. An Undo the host
// took (Resume all projects) puts the line back to the start.
test('the Board: Start now\'s line after Pause all projects that no snapshot shows yet, and after its Undo', async () => {
  const w = queue(), d = full();
  d.panels.board.data.control.mode = 'run';
  deliver(w, d);
  // Bug it catches too: Pause and Undo clicked in a closed Machine Pulse, where no user can press them: pulseHead()
  // opens it by its pill and throws when the head stays hidden.
  act(pulseHead(w), 'machine-pause').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.action), ['pause'], 'Pause all projects sends pause');
  const start = async (n) => {
    w.reply = record({ held: [], mode: 'run' });
    act(bcard(w, n), 'now').click(); act(bcard(w, n), 'now').click();
    await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body.action), ['now'], `Start now on #${n} sends now`);
    w.reply = null;
    return note(w);
  };
  assert.match(await start(20), /^#20 does not start yet\. Every project paused by you \(Pause all projects\)\. Resume all projects to pick again\. Then #20 starts/,
    'machine read running, Pause all projects taken, no snapshot since');
  act(pulseHead(w), 'undo').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.action), ['resume'], 'Undo sends resume');
  assert.match(await start(21), /^#21 starts at the next pick, beyond the cap when no slot is free\./, 'machine read running, Resume all projects taken');
});

// Bug it catches: an Undo of Pause all projects that the host refused (the machine stays paused) made Start now say
// the issue starts at the next pick, as if the resume had gone through.
test('the Board: Start now\'s line after Pause all projects and an Undo the host refused', async () => {
  const w = queue(), d = full();
  d.panels.board.data.control.mode = 'run';
  deliver(w, d);
  // Pause, Undo and the refusal in an open Machine Pulse (pulseHead()), as the user sees them.
  act(pulseHead(w), 'machine-pause').click();
  await settle(); await settle();
  w.replies = { machine: { ok: false, status: 500, text: () => Promise.resolve('conveyor: the machine state could not be written') } };
  act(pulseHead(w), 'undo').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.action), ['pause', 'resume'], 'Pause all projects, then its Undo');
  assert.match(pulseHead(w).querySelector('.machine-note').textContent, /^Not changed: conveyor: the machine state could not be written/, 'the head shows the refusal');
  w.reply = record({ held: [], mode: 'run' });
  act(bcard(w, 20), 'now').click(); act(bcard(w, 20), 'now').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.action), ['now'], 'Start now on #20 sends now');
  assert.match(note(w), /^#20 does not start yet\. Every project paused by you \(Pause all projects\)\./,
    'machine read running, Pause all projects taken, its Undo refused (500), no snapshot since');
});

// The Control tab repeated the settings the Rules tab has (cards at once, pause at, the build, review and judge
// models), so the owner had two places for one setting; they are on Rules only. The bar keeps what steers the loop
// now and what it reads: the loop's state with its two buttons and the weekly limit. Redesign B: today's landed count
// and cost are the machine head's tiles, so the bar has no Today part. Bugs it catches: a press on Pause after current
// sent twice or not at all, or the bar not showing the mode the host answered with; the Today part drawn again.
test('the Board: the bar pauses and starts the loop and shows the weekly limit, with no Today part; the settings are on Rules only', async () => {
  const w = queue();
  deliver(w, full());
  const sends = async (fn, body) => { fn(); await settle(); assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { ...body, repo: 'sample' } }]); };
  const SETTINGS = ['cards at once-up', 'cards at once-down', 'cap-off', 'guard-up', 'guard-down', 'guard-off', 'guard-on', 'builder-model', 'builder-effort',
    'reviewer-model', 'reviewer-effort', 'judge-on', 'judge-off', 'judge-model', 'judge-effort', 'judge-kind'];
  const bar = () => loopP(w).querySelector('.board-bar');
  // A control anywhere on the Board part's three panels, each read in the view that shows it.
  const onTab = (a) => [loopP, pushP, board].map((p) => act(p(w), a)).find(Boolean) || null;
  for (const a of SETTINGS) assert.equal(onTab(a), null, `Queue draws no ${a}`);
  assert.equal(bar().querySelector('.board-stepper, .board-models, .board-model, [data-role]'), null, 'no stepper, and no Build, Review or Judge row');
  assert.doesNotMatch(bar().textContent, /At once|Pause at|pause at/, 'neither cards at once nor pause at is named');
  assert.ok(bar().querySelector('.board-state').textContent.includes('Running'), 'the loop state');
  assert.ok(act(loopP(w), 'pause') && act(loopP(w), 'stop'), 'Pause after current and Stop now');
  assert.equal(act(loopP(w), 'pause').textContent, 'Pause sample after current');
  assert.equal(act(loopP(w), 'stop').textContent, 'Stop now and requeue 2 cards');
  const meter = loopP(w).querySelector('.board-meter');
  assert.equal(meter.querySelector('.board-guard').style.left, '90%', 'the guard is marked on the meter');
  assert.equal(meter.querySelector('.meter-fill').style.transform, 'scaleX(0.44)');
  assert.match(meter.getAttribute('aria-label'), /44 percent of the weekly limit used, Conveyor pauses when the weekly limit reaches 90 percent/);
  assert.equal(loopP(w).querySelector('[data-figure="limit"] .board-value').textContent, '44%', 'the weekly limit with its percentage');
  assert.equal(loopP(w).querySelector('.board-today, [data-figure="today"]'), null, 'Pause and stop has no Today part');
  assert.doesNotMatch(bar().textContent, /Today|landed/, 'nor today\'s landed count');
  // Rules, its view Rules, still draws every one of them.
  $(w, '#nav-rules').click();
  $(w, '#sub-rules').click();
  for (const a of ['cards at once-up', 'cards at once-down', 'guard-off', 'guard-90', 'guard-95', 'guard-98', 'builder-model', 'builder-effort', 'reviewer-model', 'reviewer-effort',
    'judge-on', 'judge-off', 'judge-model', 'judge-effort', 'judge-kind', 'rule-P0', 'rule-P1', 'rule-P2', 'rule-P3', 'rule-followups']) assert.ok(act(ruled(w), a), `Rules draws ${a}`);
  for (const k of ['build', 'cap', 'guard', 'builder', 'reviewer', 'judge']) assert.ok(ruled(w).querySelector(`[data-rule="${k}"]`), `Rules has its ${k} row`);
  $(w, '#nav-queue').click();
  w.reply = record({ mode: 'pause' });
  await sends(() => act(loopP(w), 'pause').click(), { action: 'pause', args: [] });
  assert.ok(loopP(w).querySelector('.board-state').textContent.includes('Paused'), 'the host\'s answer shows at once');
  w.reply = record({ mode: 'run' });
  await sends(() => act(loopP(w), 'resume').click(), { action: 'resume', args: [] });
  assert.ok(act(loopP(w), 'pause'));
  w.reply = undefined;
  const guarded = full(T0 + 60000);
  Object.assign(guarded.panels.board.data, { state: 'paused by guard', limit: { pct: 92, from: 'loop' }, control: { ...CONTROL, guard: null, cap: 5 }, cap: 5 });
  next(w, guarded);
  assert.ok(loopP(w).textContent.includes('Paused by guard') && loopP(w).textContent.includes('no automatic pause set'));
  assert.equal(loopP(w).querySelector('.board-guard'), null);
  assert.equal(loopP(w).querySelector('[data-figure="limit"] .board-value').textContent, '92%');
  for (const a of SETTINGS) assert.equal(onTab(a), null, `with no guard set either, Queue draws no ${a}`);
});

// #1865: the live feed dates a read after the pause while the record in it was read before, so the bar showed
// Running and offered Pause again seconds after Pause after current.
const paused = async (w) => {
  w.reply = record({ mode: 'pause' }, T0);
  act(loopP(w), 'pause').click();
  await settle();
  w.reply = undefined;
};
const stateOf = (w) => loopP(w).querySelector('.board-state').textContent;
test('the Board: after a pause, a later read whose record still says run keeps the bar paused until one says pause', async () => {
  const w = queue();
  deliver(w, full());
  await paused(w);
  next(w, full(T0 + 60000));
  assert.ok(stateOf(w).includes('Paused') && act(loopP(w), 'resume') && !act(loopP(w), 'pause'), `a read dated after the pause with mode run: ${stateOf(w)}`);
  const caught = full(T0 + 90000);
  Object.assign(caught.panels.board.data, { state: 'paused', control: { ...CONTROL, mode: 'pause' } });
  next(w, caught);
  assert.ok(stateOf(w).includes('Paused') && act(loopP(w), 'resume'), `the read with mode pause: ${stateOf(w)}`);
  next(w, full(T0 + 120000));
  assert.ok(stateOf(w).includes('Running') && act(loopP(w), 'pause'), 'once a read had the pause, the next read is shown as it is');
});

test('the Board: after a pause that no read shows for 3 minutes, a read with mode run shows Running', async () => {
  const w = queue();
  deliver(w, full());
  await paused(w);
  w.clock = T0 + 180000;
  next(w, full(T0 + 200000));
  assert.ok(stateOf(w).includes('Running') && act(loopP(w), 'pause'), `a read with mode run 3 minutes after the pause: ${stateOf(w)}`);
});

test('the Board: while a change is out its controls are off, and a second click sends nothing', async () => {
  const w = queue();
  deliver(w, full());
  let answer;
  w.reply = { ok: true, status: 200, text: () => new Promise((r) => { answer = r; }) };
  const pause = act(loopP(w), 'pause');
  pause.focus();
  pause.click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'pause', args: [], repo: 'sample' } }]);
  const off = [...loopP(w).querySelectorAll('.board-top button, .board-top select'), ...board(w).querySelectorAll('.board-cards button')];
  assert.ok(off.length > 2, 'the bar\'s controls and the cards\' are there');
  for (const b of off) assert.equal(b.disabled, true, `${b.dataset.act} is off while the change is out`);
  key(w, bcard(w, 20), 'ArrowLeft');
  await settle();
  assert.match(note(w), /^Wait/);
  act(loopP(w), 'pause').click();
  await settle();
  assert.deepEqual(w.posts, [], 'nothing more is sent until the host answers');
  answer(JSON.stringify(CONTROL));
  await settle();
  assert.equal(act(loopP(w), 'pause').disabled, false, 'the answer turns the controls back on');
  assert.equal(w.document.activeElement, act(loopP(w), 'pause'), 'and gives the focus back');
  w.reply = record({ mode: 'pause' });
  act(loopP(w), 'pause').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'pause', args: [], repo: 'sample' } }]);
  assert.ok(act(loopP(w), 'resume'), 'the host\'s answer is what the bar offers next');
});
