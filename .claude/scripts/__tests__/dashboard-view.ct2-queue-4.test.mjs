// SPDX-License-Identifier: Apache-2.0
// The open follow-up cards on Control Tower v2's page (index.html), at Queue's view Held & Queued: their count on the head
// of the Queue column, the queued follow-up cards with no GitHub issue in Queue's two groups, and
// their split line under the line of open issues (parts/board-followups.js). Shared setup: dashboard-view.helpers.mjs
// and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, deliver, next, settle, full, act, record, note, panel, board, column, cases, factText } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page on Queue, at Held & Queued.
const heldQueued = () => v2({ query: '?tab=overview&view=board' });
// The On the belt panel, which v2 draws at Live Floor's On the Belt: the page goes there first.
const onBelt = (w) => shown(w, 'belt');
// The belt part's follow-ups (followups, one record a project): the cards and queue the Board has, and the belt's
// c9-a in sample as the Board's building has it (snapshot() copies it from a widgetshop card), so the belt head counts
// the follow-ups queued and held that the Queue head counts, c9-a once, on the belt.
const beltFollowups = (d) => {
  const b = d.panels.board.data, a = d.panels.belt.data.cards.find((c) => c.card === 'c9-a');
  if (a) a.repo = 'sample';
  d.panels.belt.data.followups = [{ repo: 'sample', cards: b.cards, queue: b.queue }];
};

const FINDING = '[P1] [E1] conveyor/lib/x.sh:12 The `a b` check fails.';
const fu = (card, title, over = {}) => ({ card, title, kind: 'Review follow-up of #17', cardKind: 'followup', priority: 'P2', created: '2026-11-09T10:00:00Z', held: false, waitsFor: [], rule: null, ...over });
// 2 follow-up cards on the belt (followup, as the snapshot's belt gives it: c9-a has no issue, and #41, a follow-up
// issue that Conveyor picked, has the kind issue and is in review), one more that landed and waits for its push, and
// a card that is no follow-up. 3 queued follow-up cards with no issue (c9-z held, c9-y pinned first by the control
// record's order), c9-a again (it is on the belt: counted there once), 2 follow-up cards that cannot start (c9-r, that
// a rule skips; c9-w, that waits on #20: pick leaves both), c9-h, held and skipped by a rule (E11: in neither
// group, and not counted held), a queued card of another kind, and #20, a queued
// follow-up issue (full()).
function snapshot(now = T0) {
  const d = full(now), b = d.panels.board.data;
  b.control.order = ['c9-y'];
  b.building = [{ repo: 'sample', card: 'c9-a', issue: 0, title: '[P2] a.sh:1 One.', step: 'build', followup: true, landed: false },
    { repo: 'sample', card: 'c9-l', issue: 0, title: '[P2] l.sh:1 Landed.', step: 'push', followup: true, landed: true },
    { repo: 'widgetshop', card: 'c4-5', issue: 5, title: 'Plugin thing', step: 'build', followup: false, landed: false }];
  b.review = [{ repo: 'sample', card: 'c9-41', issue: 41, title: 'Two', review: 1, of: 3, followup: true }];
  b.cards = [fu('c9-x', FINDING, { priority: 'P1' }), fu('c9-z', '[P3] z.sh:3 Held one.', { held: true }), fu('c9-y', '[P2] y.sh:2 Pinned one.'),
    fu('c9-a', '[P2] a.sh:1 One.'), fu('c9-r', '[P2] r.sh:1 Skipped one.', { rule: 'follow-ups' }), fu('c9-w', '[P2] w.sh:1 Waiting one.', { waitsFor: [20] }),
    fu('c9-h', '[P2] h.sh:1 Held and skipped.', { held: true, rule: 'follow-ups' }), fu('c9-t', 'A test fix', { cardKind: 'test', kind: 'Test fix' })];
  const belt = d.panels.belt.data.cards;
  belt.push({ ...belt[1], card: 'c9-a', issue: 0, cardKind: 'followup', followup: true }, { ...belt[1], card: 'c9-41', issue: 41, cardKind: 'issue', followup: true },
    { ...belt[1], card: 'c9-l', issue: 0, cardKind: 'followup', followup: true, landed: true });
  return d;
}
const chipsIn = (el) => Array.from(el.querySelectorAll('.chip'), (c) => c.textContent);
const groups = (w) => Array.from(column(w, 'queue').querySelectorAll('details.queue-group'));
const splits = (w) => Array.from(board(w).querySelectorAll('.board-counts .board-split'));

// Bug it catches: no view added up the follow-up cards, and Overview listed no queued follow-up card with no issue
// (#2004): the head showed no follow-up count, Queue had no group of them and the Board no line that splits them.
// Bugs it catches too: a follow-up issue on the belt (cardKind issue) was not counted on the belt in the split line;
// and c9-r and c9-w, that cannot start, were listed and counted as to build next; and c9-h, held and skipped by a rule,
// was listed and counted as held. Bug it catches too: On the belt's head with no follow-up chip, or one with no icon.
// (v2's On the belt head counts the follow-ups queued and held: the count's rule is dashboard-logic.ct2-belt.test.mjs,
// queuedFollowups.)
test('follow-ups: the belt and Queue heads count them, Queue lists the queued ones in pick order, and the split line adds them up', () => {
  const w = heldQueued(), d = snapshot();
  beltFollowups(d);
  deliver(w, d);
  const head = column(w, 'queue').querySelector('.board-head');
  assert.deepEqual(chipsIn(head), ['4 follow-ups, 1 held'], `the Queue head, for the cards ${JSON.stringify(d.panels.board.data.cards.map((c) => c.card))} and #20`);
  assert.ok(head.querySelector('.chip-info svg.ico'), 'the Queue chip has its icon');
  const gs = groups(w);
  assert.deepEqual(gs.map((g) => [g.querySelector('summary').textContent, g.open]), [['Cards with no GitHub issue to build next (3)', true], ['Held follow-up cards (1)', true]]);
  assert.deepEqual(gs.map((g) => Array.from(g.querySelectorAll(':scope > ol.rows.numbered > li'), (li) => li.dataset.card)), [['c9-y', 'c9-x', 'c9-t'], ['c9-z']], 'the pinned card first, then record order, the test fix c9-t among them');
  const lines = splits(w);
  assert.equal(lines.length, 2, 'the line of open issues, then the line of follow-ups');
  assert.deepEqual(Array.from(lines[1].children, factText), ['6 follow-up cards', '2 on the belt', '2 queued', '1 held', '1 follow-up issues queued']);
  const acts = onBelt(w).querySelector('.panel-acts');
  assert.deepEqual(chipsIn(acts), ['4 follow-ups'], `On the belt's head, for the follow-ups ${JSON.stringify(d.panels.belt.data.followups[0].cards.map((c) => c.card))} and #20`);
  assert.ok(acts.querySelector('.chip-info svg.ico'), 'its chip has its icon');
});

// Bug it catches: a follow-up's title drawn as the raw finding ("[P1] [E1] conveyor/lib/x.sh:12 …"), its backticks shown.
test('follow-ups: a queued card draws its finding as a level chip, its words and its place at the end, with the kind, project and chips under it', () => {
  const w = heldQueued();
  deliver(w, snapshot());
  const [soon, held] = groups(w), row = soon.querySelector('li[data-card="c9-x"]'), title = row.querySelector('.board-title');
  const lead = title.firstElementChild;
  assert.ok(lead.matches('.chip.chip-warn') && lead.querySelector('svg.ico') && lead.textContent === 'P1', `the level chip first, in ${title.outerHTML}`);
  assert.doesNotMatch(title.textContent, /\[P1\]|\[E1\]/, `no marks, for the title ${FINDING}`);
  assert.deepEqual(Array.from(title.querySelectorAll('code.why-code'), (c) => c.textContent), ['a b', 'conveyor/lib/x.sh:12'], 'the backticked words and the place as code');
  assert.equal(title.lastElementChild.textContent, 'conveyor/lib/x.sh:12', 'the place at the end');
  assert.ok(!title.textContent.includes('`'), 'no backticks shown');
  const meta = (li) => [li.querySelector('.row-meta .issue').textContent, li.querySelector('.row-meta .project-tag').textContent, chipsIn(li.querySelector('.row-meta'))];
  assert.deepEqual(meta(row), ['Review follow-up of #17', 'sample', ['Follow-up']]);
  assert.deepEqual(meta(held.querySelector('li[data-card="c9-z"]')), ['Review follow-up of #17', 'sample', ['Follow-up', 'Held']]);
  // A group the owner closed stays closed at the next snapshot: each draw set it open again.
  held.open = false;
  held.dispatchEvent(new w.Event('toggle'));
  next(w, snapshot(T0 + 15000));
  assert.deepEqual(groups(w).map((g) => [g.dataset.group, g.open]), [['cards-next', true], ['followups-held', false]], 'the held group, closed, after a refresh');
});

// Bug it catches (E3): Unpin in Queue redraws the Board from its answer, not from a snapshot, and the reordered group
// showed the raw finding ("[P2] y.sh:2 …") with no level chip.
test('follow-ups: after Unpin in Queue, the reordered group still draws each title as a finding', async () => {
  const w = heldQueued();
  deliver(w, snapshot());
  w.reply = record({ order: [] });
  act(panel(w, 'board').querySelector('.board-pin[data-card="c9-y"]'), 'unpin').click();
  await settle(); await settle();
  const [soon] = groups(w);
  assert.deepEqual(Array.from(soon.querySelectorAll('li'), (li) => li.dataset.card), ['c9-x', 'c9-y', 'c9-t'], 'record order once the pin is gone');
  // The follow-ups' titles: the test fix c9-t's title, "A test fix", has no level to draw.
  soon.querySelectorAll('li:not([data-card="c9-t"]) .board-title').forEach((t) => {
    assert.ok(t.firstElementChild.matches('.chip'), `a level chip first after the Unpin of c9-y, in ${t.outerHTML}`);
    assert.doesNotMatch(t.textContent, /\[P\d\]/, `no level mark after the Unpin of c9-y, in ${t.outerHTML}`);
  });
});

// Bug it catches (E4): the Board's filter, which filters every column, left the follow-up rows in Queue shown when
// they did not match it. The heads and the split line count every follow-up still.
test('follow-ups: the Board filter hides the follow-up rows it does not keep', () => {
  const w = heldQueued();
  deliver(w, snapshot());
  const text = board(w).querySelector('.board-viewbar [data-filter="text"]');
  text.value = 'pinned'; text.dispatchEvent(new w.Event('input'));
  const gs = groups(w);
  assert.deepEqual(gs.map((g) => [g.querySelector('summary').textContent, Array.from(g.querySelectorAll('li'), (li) => li.dataset.card)]),
    [['Cards with no GitHub issue to build next (1 of 3)', ['c9-y']]], 'the filter "pinned" keeps c9-y alone; the held group, with none kept, is not drawn');
  assert.deepEqual(chipsIn(column(w, 'queue').querySelector('.board-head')), ['4 follow-ups, 1 held'], 'the Queue head counts every follow-up still, with the filter "pinned"');
});

// Bug it catches (E5): with no issue queued, Queue said "Nothing queued" above the follow-up card it lists to build next.
test('follow-ups: with no issue queued, Queue does not say "Nothing queued" over a follow-up card to build next', () => {
  // No pin: a pinned card's row takes the place of the empty line (withPins).
  const w = heldQueued(), d = snapshot();
  // No test fix c9-t: its row in cards-next also hides the empty line, so a Queue that ignores the follow-ups passed.
  d.panels.board.data.cards = d.panels.board.data.cards.filter((x) => x.cardKind !== 'test');
  d.panels.board.data.queue = [];
  d.panels.board.data.control.order = [];
  deliver(w, d);
  const col = column(w, 'queue');
  assert.equal(col.querySelector('.board-queue-empty'), null, `no empty line, with the queue [] and ${col.querySelector('.board-followups').textContent}`);
  assert.equal(groups(w)[0].dataset.group, 'cards-next', 'the cards to build next are listed');
  // With no follow-up card to build next either, the line shows.
  const e = snapshot(T0 + 15000);
  e.panels.board.data.queue = [];
  e.panels.board.data.cards = e.panels.board.data.cards.filter((x) => x.held === true);
  e.panels.board.data.control.order = [];
  next(w, e);
  assert.ok(col.querySelector('.board-queue-empty'), 'the empty line, with the queue [] and only a held follow-up card');
});

// Bug it catches (E10): with no issue queued and the filter hiding every follow-up card Queue lists, Queue said
// "Nothing queued", while its head still counts those cards. One case a group: with cards in both, a count that left
// out fu.next or fu.held alone (board.js, listed) still passed, as the other group kept it above zero.
const filterHides = (group, held) => test(`follow-ups: with no issue queued and only ${group} cards, a filter that hides them says nothing queued matches it`, () => {
  const w = heldQueued(), d = snapshot();
  // No test fix c9-t: it alone made the filter-empty count nonzero. No follow-up card of the other group.
  d.panels.board.data.cards = d.panels.board.data.cards.filter((x) => x.cardKind !== 'test' && x.held === held);
  d.panels.board.data.queue = [];
  d.panels.board.data.control.order = [];
  deliver(w, d);
  assert.deepEqual(groups(w).map((g) => g.dataset.group), [group], `with no filter, Queue lists the ${group} group alone`);
  const text = board(w).querySelector('.board-viewbar [data-filter="text"]');
  text.value = 'nomatchanywhere'; text.dispatchEvent(new w.Event('input'));
  const col = column(w, 'queue');
  assert.equal(groups(w).length, 0, 'no follow-up group is kept by the filter "nomatchanywhere"');
  assert.equal(col.querySelector('.board-queue-empty'), null, `no "Nothing queued", with the filter "nomatchanywhere" and the queue []: ${col.textContent}`);
  assert.match(col.querySelector('.board-unmatched').textContent, /^Nothing queued matches the filter/, 'the line of a filter that hides what Queue lists');
});
filterHides('cards-next', false);
filterHides('followups-held', true);

// Bug it catches: a follow-up chip, group or line drawn (as "0 follow-ups") for a snapshot with no follow-up card.
test('follow-ups: with none open, no chip, group or split line', () => {
  const w = heldQueued(), d = snapshot(), b = d.panels.board.data;
  b.queue = b.queue.map((x) => ({ ...x, followup: false }));
  b.cards = b.cards.filter((x) => x.cardKind !== 'followup');
  [b.building, b.review, d.panels.belt.data.cards].forEach((l) => l.forEach((x) => { x.followup = false; }));
  beltFollowups(d);
  deliver(w, d);
  assert.deepEqual(chipsIn(column(w, 'queue').querySelector('.board-head')), [], 'no chip on the Queue head');
  assert.deepEqual(groups(w).map((g) => g.dataset.group), ['cards-next'], 'no follow-up group: the test fix c9-t alone, in the group of cards with no issue');
  assert.equal(splits(w).length, 1, 'the line of open issues alone');
  assert.deepEqual(chipsIn(onBelt(w).querySelector('.panel-acts')), [], 'no chip on the belt head');
});

// Bugs it catches: a card with no GitHub issue had no Start now in Held or Queue, so only `conveyor.sh control now
// <card id>` on the host could start it; Start now on such a card that waits on an open issue (the engine refuses it);
// its line or the belt's "beyond the cap: control now" mark named no card (a "#" with no number).
test('follow-ups: Start now on a card with no issue in Held and Queue sends now with its card id, and the belt names it', async () => {
  const w = heldQueued(), d = snapshot(), b = d.panels.board.data;
  b.cards.push(fu('c9-q', '[P2] q.sh:1 Held and waiting.', { held: true, waitsFor: [20] }));
  // c9-a (no issue) and c9-41 (#41) took a slot beyond the cap by Start now: in the belt's rows, of the project shown,
  // and in the Board's building and review, which draw their lines (foot).
  const belt = d.panels.belt.data.cards;
  [...belt, ...b.building, ...b.review].filter((c) => c.card === 'c9-a' || c.card === 'c9-41').forEach((c) => Object.assign(c, { repo: 'sample', beyond: 'control now' }));
  deliver(w, d);
  const held = column(w, 'held'), queue = column(w, 'queue');
  const start = (col, card) => act(col.querySelector(`li[data-card="${card}"]`), 'now');
  assert.ok(start(held, 'c9-z'), 'Start now on held card c9-z in Held');
  assert.ok(start(queue, 'c9-x'), 'Start now on card c9-x in Queue');
  assert.equal(start(held, 'c9-q'), null, 'no Start now on held card c9-q, waiting on #20');
  start(queue, 'c9-x').click();
  await settle();
  assert.deepEqual(w.posts, [], 'one click on Start now of c9-x sends nothing');
  assert.equal(start(queue, 'c9-x').textContent, 'Click again to start c9-x now');
  w.reply = record({ held: [], mode: 'run' });
  start(queue, 'c9-x').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'now', args: ['c9-x'], repo: 'sample' } }], 'the second click on Start now of c9-x sends now c9-x');
  assert.match(note(w), /^c9-x starts at the next pick, beyond the cap when no slot is free\./, 'the line names the card by its id');
  start(held, 'c9-z').click();
  start(held, 'c9-z').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'now', args: ['c9-z'], repo: 'sample' } }], 'two clicks on Start now of held c9-z in Held send now c9-z');
  // The slot beyond the cap is said in the card's Card Inspector (its summary), not on its row.
  const rows = onBelt(w), row = (key) => {
    const li = rows.querySelector(`li[data-key="${key}"]`);
    assert.equal(li.querySelector('[data-note="beyond"]'), null, `${key}: no beyond chip on the row`);
    li.querySelector('[data-act="inspect"]').click();
    return w.document.querySelector('#card-inspect .insp-top').textContent;
  };
  assert.ok(row('sample:c9-a').includes('beyond the cap: control now c9-a'), `c9-a, no issue, beyond "control now": ${row('sample:c9-a')}`);
  assert.ok(/beyond the cap: control now(?! c9)/.test(row('sample:c9-41')), `c9-41, issue #41, beyond "control now": ${row('sample:c9-41')}`);
});

// Bug it catches: Queue drew only the follow-up cards with no GitHub issue, so the unheld first slice of a split
// filed as cards (cardKind issue, no dependency) was not in Queue and had no Start now, though pick takes it next.
// Its later slice waits on it, a held slice stays in Held only, and a slice already on the belt and a second copy of
// one id are not drawn again; the test fix c9-t, which pick can start, is listed too.
test('cards with no issue: Queue lists the ready ones of any kind with Start now, and Start now sends now with the card id', async () => {
  const w = heldQueued(), d = snapshot(), b = d.panels.board.data;
  const slice = (card, title, over) => fu(card, title, { cardKind: 'issue', kind: 'Split part of #30', ...over });
  b.cards.push(slice('c9-s1', 'Slice one'), slice('c9-s2', 'Slice two', { waitsFor: ['c9-s1'] }), slice('c9-s3', 'Slice three', { held: true }),
    slice('c9-s1', 'Slice one again'), slice('c9-a', 'On the belt'));
  b.control.order = ['c9-s1'];
  deliver(w, d);
  const queue = column(w, 'queue'), g = queue.querySelector('details.queue-group[data-group="cards-next"]');
  assert.ok(g, `a group of the ready cards with no issue in Queue, for the cards ${JSON.stringify(b.cards.map((x) => [x.card, x.cardKind, x.held, x.waitsFor]))}`);
  assert.equal(g.querySelector('summary').textContent, 'Cards with no GitHub issue to build next (4)');
  assert.deepEqual(Array.from(g.querySelectorAll(':scope > ol.rows.numbered > li'), (li) => li.dataset.card), ['c9-s1', 'c9-x', 'c9-y', 'c9-t'], 'the pinned slice first, then record order');
  const li = g.querySelector('li[data-card="c9-s1"]');
  assert.deepEqual([li.querySelector('.row-meta .issue').textContent, chipsIn(li.querySelector('.row-meta'))], ['Split part of #30', []], 'its kind, and no Follow-up chip');
  assert.ok(column(w, 'held').querySelector('li[data-card="c9-s3"]') && !queue.querySelector('li[data-card="c9-s3"]'), 'the held slice c9-s3 in Held only');
  const start = () => act(column(w, 'queue').querySelector('details[data-group="cards-next"] li[data-card="c9-s1"]'), 'now');
  start().click();
  await settle();
  assert.deepEqual(w.posts, [], 'one click on Start now of c9-s1 sends nothing');
  w.reply = record({ held: [], mode: 'run' });
  start().click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'now', args: ['c9-s1'], repo: 'sample' } }], 'the second click on Start now of c9-s1 sends now c9-s1');
});

// Bug it catches (#2874): Queue built its cards with no GitHub issue from the review follow-ups alone, so a Tests page
// action's card (cardKind test) or a Foreman order (cardKind issue), made with Skip GitHub issues on, was in no list
// until it started. Each is listed with its kind as the snapshot names it (cards.py: "Tests page", the label "Foreman
// order"), in pick order (the pinned Foreman order first); a held Tests page card is under Held, not in Queue.
// Bug it catches too: Queue drew the review follow-ups in a group of their own above the other cards, so the unpinned
// follow-ups c9-x and c9-y showed before the pinned Foreman order c9-fo that pick takes first.
test('cards with no issue: Queue lists a Tests page card and a Foreman order with their kinds, and Held a held Tests page card', () => {
  const w = heldQueued(), d = snapshot(), b = d.panels.board.data;
  const card = (id, title, kind, cardKind, over = {}) => fu(id, title, { kind, cardKind, priority: 'P3', ...over });
  b.cards.push(card('c9-tp', 'Optimize lintyes.test.sh', 'Tests page', 'test'), card('c9-fo', 'Order one', 'Foreman order', 'issue'),
    card('c9-th', 'Optimize machinehold.test.sh', 'Tests page', 'test', { held: true }));
  b.control.order = ['c9-fo'];
  deliver(w, d);
  const queue = column(w, 'queue'), g = queue.querySelector('details.queue-group[data-group="cards-next"]');
  const kinds = g ? Array.from(g.querySelectorAll(':scope > ol.rows.numbered > li'), (li) => [li.dataset.card, li.querySelector('.row-meta .issue').textContent]) : null;
  assert.deepEqual(kinds, [['c9-fo', 'Foreman order'], ['c9-x', 'Review follow-up of #17'], ['c9-y', 'Review follow-up of #17'], ['c9-t', 'Test fix'], ['c9-tp', 'Tests page']],
    `the cards to build next, pinned c9-fo first, for the cards ${JSON.stringify(b.cards.map((x) => [x.card, x.cardKind, x.held]))}`);
  const held = column(w, 'held').querySelector('li[data-card="c9-th"]');
  assert.equal(held && held.querySelector('.issue').textContent, 'Tests page', 'the held Tests page card c9-th is under Held, with its kind');
  assert.equal(queue.querySelector('li[data-card="c9-th"]'), null, 'the held c9-th is not in Queue');
});

// Bug it catches: with no issue and no follow-up card queued, Queue said "Nothing queued" over a ready slice it lists.
test('cards with no issue: with no issue queued, Queue does not say "Nothing queued" over a card to build next', () => {
  const w = heldQueued(), d = snapshot(), b = d.panels.board.data;
  b.queue = []; b.control.order = [];
  b.cards = [fu('c9-s1', 'Slice one', { cardKind: 'issue', kind: 'Split part of #30' })];
  deliver(w, d);
  const col = column(w, 'queue');
  assert.equal(col.querySelector('.board-queue-empty'), null, `no empty line, with the queue [] and the cards ${JSON.stringify(b.cards)}: ${col.textContent}`);
  assert.deepEqual(groups(w).map((x) => x.dataset.group), ['cards-next']);
});

const filterBy = (w, words) => { const t = board(w).querySelector('.board-viewbar [data-filter="text"]'); t.value = words; t.dispatchEvent(new w.Event('input')); };

// Bug it catches: with no issue queued and a filter that keeps the ready slice, Queue said "Nothing queued matches the
// filter" above the slice it still showed.
test('cards with no issue: a filter that keeps a slice to build next does not say nothing matches it', () => {
  const w = heldQueued(), d = snapshot(), b = d.panels.board.data;
  b.queue = []; b.control.order = [];
  b.cards = [fu('c9-s1', 'Slice one', { cardKind: 'issue', kind: 'Split part of #30' })];
  deliver(w, d);
  filterBy(w, 'Slice one');
  const col = column(w, 'queue');
  assert.deepEqual(groups(w).map((x) => x.dataset.group), ['cards-next'], 'the filter "Slice one" keeps the slice group');
  assert.equal(col.querySelector('.board-unmatched'), null, `no "no match" line over the slice the filter "Slice one" keeps: ${col.textContent}`);
});

// Bug it catches: the control record keeps the pin of a card that landed (adopted(), lib/control.sh), and Queue drew
// it as a pinned card under an empty queue, with Move up past it; a pinned card that the filter does not keep showed too.
test('pinned card ids: Queue draws the pin only of a queued card that the filter keeps', () => {
  const w = heldQueued(), d = snapshot(), b = d.panels.board.data;
  b.queue = []; b.control.order = ['c9-gone', 'c9-s1'];
  b.cards = [fu('c9-s1', 'Slice one', { cardKind: 'issue', kind: 'Split part of #30' })];
  deliver(w, d);
  const pins = () => Array.from(column(w, 'queue').querySelectorAll('.board-pin'), (li) => li.dataset.card);
  const count = () => column(w, 'queue').querySelector('.board-head .panel-count').textContent;
  assert.deepEqual(pins(), ['c9-s1'], 'order [c9-gone, c9-s1] with only c9-s1 queued: the landed c9-gone draws no pin');
  assert.equal(column(w, 'queue').querySelector('.board-pin [data-act="pin-up"]'), null, 'c9-s1 has no Move up past the landed c9-gone');
  // Bug it catches: the Queue head counted only GitHub issues, so it said 0 over the pin it drew, and the landed pin
  // counted too once pins counted.
  assert.equal(count(), '1', 'order [c9-gone, c9-s1], queue [], only c9-s1 queued: Queue counts its one drawn pin');
  filterBy(w, 'unrelated');
  assert.deepEqual(pins(), [], 'the filter "unrelated" hides the pin of c9-s1 ("Slice one")');
  assert.equal(count(), '0 of 1', 'the filter "unrelated" hides the one pin: Queue counts 0 of 1');
  filterBy(w, 'Slice');
  assert.deepEqual(pins(), ['c9-s1'], 'the filter "Slice" keeps the pin of c9-s1 ("Slice one")');
  assert.equal(count(), '1', 'the filter "Slice" keeps the pin of c9-s1: Queue counts it');
});

// Bug it catches: a snapshot with no queue record (cards null: no testactions/cards.json) drew every pinned card id,
// so a landed card stayed pinned in Queue, under any filter.
test('pinned card ids: with no queue record, Queue draws no pin and counts none', () => {
  const w = heldQueued(), d = snapshot(), b = d.panels.board.data;
  b.queue = []; b.control.order = ['c9-gone']; b.cards = null;
  deliver(w, d);
  const col = column(w, 'queue');
  assert.deepEqual(Array.from(col.querySelectorAll('.board-pin'), (li) => li.dataset.card), [], 'order [c9-gone], cards null: no pin drawn');
  assert.equal(col.querySelector('.board-head .panel-count').textContent, '0', 'order [c9-gone], cards null: Queue counts 0');
});
