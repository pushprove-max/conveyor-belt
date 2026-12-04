// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Queue, its view Held & Queued (the Board panel: panels/board.js, parts/board-cards.js and
// parts/board-followups.js) on v2.html's page, in jsdom: Held on the left and Queue on the right, the filters and the
// sort, the moves (buttons and arrow keys), Start now, Depends on…, the Seats, the tags of why a card waits, Held's
// groups, and the three groups of follow-up cards and cards with no GitHub issue under Queue. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (v2.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, clone, board, bcard, column, inCol, act, dragTo, OPEN, P, cases } from './dashboard-view.helpers.mjs';
import { v2, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

const fu = (card, title, over = {}) => ({ card, title, kind: 'Review follow-up of #17', cardKind: 'followup', priority: 'P2', created: '2026-11-09T10:00:00Z', held: false, waitsFor: [], rule: null, ...over });
// The snapshot of the cases: the open issues listed (Area and Label read their labels; #76 depends on #20), every lane
// that takes an issue busy (Card 1 to Card 2) and the follow-up lanes 1 and 3; #21 held back by the machine and #22 by
// a release; #76 pinned and held, and waiting on #20 as the snapshot says of an issue whose Depends on: line names an
// open one (snapopen.py: its waits reason); #78 held by you alone; an umbrella #50 split into #90 and #91, #51 held as a
// card of a split, #24 held only by its wait on #20; 3 follow-up and issue-less cards (c9-z held); 1 card landed and
// not pushed.
function snap() {
  const d = full(), b = d.panels.board.data;
  b.areaPrefix = 'area:';
  const held = clone(OPEN.held).map((x) => (x.issue === 76 ? { ...x, reasons: [{ kind: 'you' }, { kind: 'waits', waitsFor: [20] }] } : x)).concat([
    { repo: 'sample', issue: 78, title: 'Held by you', url: `${P}/78`, labels: [], reasons: [{ kind: 'you' }] },
    { repo: 'sample', issue: 50, title: 'Umbrella', url: `${P}/50`, umbrella: [90, 91], labels: [], reasons: [{ kind: 'you' }] },
    { repo: 'sample', issue: 51, title: 'Slice of it', url: `${P}/51`, labels: [], reasons: [{ kind: 'you', split: true }] },
    { repo: 'sample', issue: 24, title: 'Second half', url: `${P}/24`, labels: [], reasons: [{ kind: 'waits', waitsFor: [20] }] }]);
  b.open = { ...clone(OPEN), held, split: { ...OPEN.split, landed: 1 }, issues: [
    { issue: 20, title: 'Next up', labels: ['area:web'] }, { issue: 21, title: 'Later', labels: ['area:api', 'ux-change'] },
    { issue: 22, title: 'Last', labels: ['area:web'] }, { issue: 76, title: 'Split the PROD stack', labels: [], dependsOn: [20] }] };
  b.queue.forEach((x) => { x.cardKind = 'issue'; });
  b.queue[1].room = 'The machine holds it: 3 of 3 cards';
  b.queue[2].release = '1.28.0';
  b.laneBusy = [{ kind: 'issue', count: 3, cards: [20, 21, 22], lanes: [1, 2] }, { kind: 'followup', count: 1, cards: ['c9-x'], lanes: [1, 3] }];
  Object.assign(b.control, { held: [76, 78, 50, 51], order: [76] });
  b.cards = [fu('c9-x', '[P1] x.sh:1 The `a b` check.'), fu('c9-z', '[P3] z.sh:3 Held one.', { held: true }), fu('c9-t', 'A test fix', { cardKind: 'test', kind: 'Test fix' })];
  return d;
}
// v2's page on Queue, Held & Queued, with the snapshot d.
function page(d = snap()) {
  const w = v2({ query: '?tab=overview&view=board' });
  deliver(w, d);
  return w;
}
const chips = (el) => Array.from(el.querySelectorAll('.chip'), (c) => c.textContent);
const query = (w) => new URL(w.location.href).searchParams;
const posted = (w) => w.posts.splice(0).map((p) => p.body);
const pick = (w, a, v) => { const s = act(board(w), a); s.value = v; s.dispatchEvent(new w.Event('change')); };
const options = (w, a) => Array.from(act(board(w), a).options, (o) => o.value);
const groupsOf = (w) => Array.from(column(w, 'queue').querySelectorAll('details.queue-group'), (g) => [g.dataset.group, g.querySelector('summary').textContent]);
const groupRows =(w, g) => Array.from(column(w, 'queue').querySelectorAll(`details.queue-group[data-group="${g}"] li[data-card]`));

// Bugs it catches: Queue drawn left of Held (so → Queue and ← Hold point the wrong way), Area and Label with no
// choice when only the open issues carry the labels, Clear that drops the sort too, a reorder under Number sort
// (Move down, the down arrow, a drag or a drop from Held posts an order the sorted Queue does not show: only Column
// order moves a card),
// and Move down that sends an order with no --was (the host then cannot refuse an order another tab changed).
test('v2 Held & Queued: Held left of Queue, Area and Label from the open issues, Clear keeps the sort, no reorder under a sort, Move down sends order --was', async () => {
  const w = page();
  assert.deepEqual(Array.from(board(w).querySelectorAll('.board-col'), (c) => c.dataset.col), ['held', 'queue']);
  assert.deepEqual([options(w, 'barea'), options(w, 'blabel')], [['', 'area:api', 'area:web'], ['', 'area:api', 'area:web', 'ux-change']]);
  pick(w, 'blabel', 'ux-change');
  assert.deepEqual(inCol(w, 'queue'), [21], 'the label filter keeps #21 alone in Queue');
  pick(w, 'bsort', 'number');
  pick(w, 'bprio', 'P0');
  act(column(w, 'queue'), 'filter-clear').click();
  assert.deepEqual(['bprio', 'barea', 'blabel', 'bsort'].map((k) => query(w).get(k) || ''), ['', '', '', 'number'], `Clear keeps the sort: ${w.location.href}`);
  assert.deepEqual([act(bcard(w, 20), 'up'), act(bcard(w, 20), 'down')], [null, null], 'no Move up or Move down on #20 under Number sort');
  assert.equal(bcard(w, 20).getAttribute('aria-label'), '#20 Next up: queued; the left arrow holds it', 'nor does its label offer the up and down arrows');
  key(w, 'ArrowDown', bcard(w, 20));
  dragTo(w, bcard(w, 20), bcard(w, 22));
  await settle();
  assert.deepEqual(posted(w), [], 'the down arrow and a drag on #20 under Number sort post no order');
  // Catches a drop from Held onto a Queue card under Number sort that posts an order putting #78 before #20.
  dragTo(w, bcard(w, 78), bcard(w, 20));
  await settle();
  assert.deepEqual(posted(w), [{ action: 'release', args: ['78'], repo: 'sample' }], 'held #78 dropped on #20 under Number sort is released with no order');
  pick(w, 'bsort', '');
  act(bcard(w, 20), 'down').click();
  await settle();
  assert.deepEqual(posted(w), [{ action: 'order', args: ['--was', '["76"]', '76', '21', '20'], repo: 'sample' }]);
});

// Bugs it catches: Start now that sends on the first click (it spends a card's cost), a Held card with no Start now,
// Start now offered on a Held card that waits on an open issue (control now refuses it: nowrefuse in lib/control.sh),
// Depends on… missing from a Held or a Queue card or naming a dependency with no title, and the arrow keys that do
// not move a card from Held (left) to Queue (right) and back.
test('v2 Held & Queued: Start now acts on the second click, Depends on… shows on every card with titles, and the arrows move cards', async () => {
  const w = page();
  // jsdom has no layout, so this reads the row that holds it: app.css hides .board-moves above phone width, and
  // Depends on… there is gone from every desktop card.
  for (const n of [76, 40, 24, 20, 21, 50]) assert.equal(act(bcard(w, n), 'depends')?.closest('.board-moves'), null, `#${n} has Depends on… outside .board-moves`);
  act(bcard(w, 76), 'depends').click();
  assert.deepEqual(Array.from(bcard(w, 76).querySelectorAll('.board-dep'), (x) => x.textContent), ['× #20Next up']);
  assert.equal(act(bcard(w, 76), 'now'), null, 'no Start now on held #76, which waits on open #20');
  act(bcard(w, 78), 'now').click();
  await settle();
  assert.deepEqual(posted(w), [], 'the first click of Start now on held #78 sends nothing');
  act(bcard(w, 78), 'now').click();
  await settle();
  assert.deepEqual(posted(w), [{ action: 'now', args: ['78'], repo: 'sample' }]);
  key(w, 'ArrowRight', bcard(w, 76));
  await settle();
  assert.deepEqual(posted(w).map((b) => [b.action, b.args[0]]), [['release', '76']], 'the right arrow queues held #76');
  key(w, 'ArrowLeft', bcard(w, 22));
  await settle();
  assert.deepEqual(posted(w), [{ action: 'hold', args: ['22'], repo: 'sample' }], 'the left arrow holds queued #22');
});

// Bugs it catches: a Queue card's Settings with no Project's to clear the card's own seat, the left arrow in a seat's
// select that reaches the card and holds it, and Pick for me with no reason for a seat.
test('v2 Held & Queued: a Queue card\'s Seats clear an own seat with Project\'s, and Pick for me gives a reason for each seat', async () => {
  const d = snap();
  d.panels.board.data.control.cards = { 20: { judge: { model: 'claude-sonnet-5-5', effort: 'low' } } };
  const w = page(d);
  act(bcard(w, 20), 'seats').click();
  const judge = act(bcard(w, 20).querySelector('.board-seats-form'), 'seat-model-judge');
  assert.match(Array.from(judge.options).find((o) => o.value === '').textContent, /^Project's/);
  judge.focus();
  key(w, 'ArrowLeft', judge);
  await settle();
  assert.deepEqual(posted(w), [], 'the left arrow in #20\'s Judge model select does not hold #20');
  judge.value = ''; judge.dispatchEvent(new w.Event('change'));
  act(bcard(w, 20), 'seats-save').click();
  for (let i = 0; i < 6; i += 1) await settle();
  assert.deepEqual(posted(w), [{ action: 'card', args: ['20', 'judge', 'clear'], repo: 'sample' }]);
  const seat = (model, why) => ({ model, effort: 'high', why });
  const answer = { issue: 21, builder: seat('claude-fable-5-2', 'a wide change'), reviewer: seat('gpt-6-astra', 'a small diff'), judge: seat('claude-sonnet-5-5', 'reads it well'), model: 'claude-opus-5-5' };
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(answer)), headers: { get: () => null } };
  act(bcard(w, 21), 'seats-pick').click();
  for (let i = 0; i < 6; i += 1) await settle();
  assert.deepEqual(Array.from(bcard(w, 21).querySelectorAll('.board-seat-pick'), (p) => p.textContent),
    ['Builder: claude-fable-5-2 at high. a wide change', 'Reviewer: gpt-6-astra at high. a small diff', 'Judge: claude-sonnet-5-5 at high. reads it well']);
});

// Bugs it catches: a queued row with no reason it waits (every lane of its kind busy, the machine's room, a release),
// with no place in the queue, and a Held card without its state (pinned but held, a card of a split, a standing rule,
// an umbrella's slices) or without Hold when only a wait holds it.
test('v2 Held & Queued: the tags say why a card waits, and Held names each hold', () => {
  const w = page();
  const tagged = [20, 21, 22].map((n) => [chips(bcard(w, n)).filter((t) => /^(Waits for|The machine)/.test(t)), bcard(w, n).querySelector('.board-from').textContent]);
  assert.deepEqual(tagged, [
    [['Waits for Card 1 to Card 2'], 'Next in the queue'],
    [['Waits for Card 1 to Card 2', 'The machine holds it: 3 of 3 cards'], '#2 in the queue'],
    [['Waits for Card 1 to Card 2', 'Waits for release 1.28.0'], '#3 in the queue']]);
  assert.ok(chips(bcard(w, 76)).includes('Pinned, still held'));
  assert.deepEqual(chips(bcard(w, 42)), ['P1', 'Skipped by a rule: area:prism verification-integrity issues are never built by the loop'], 'a standing rule');
  assert.equal(bcard(w, 51).closest('details').dataset.group, 'card');
  assert.match(bcard(w, 51).closest('details').querySelector('summary').textContent, /^A card of it/);
  assert.deepEqual(Array.from(bcard(w, 50).querySelectorAll('.board-slice'), (x) => x.dataset.slice), ['90', '91'], 'the umbrella lists its slices');
  assert.equal(act(bcard(w, 50), 'now'), null, 'no Start now on an umbrella');
  assert.ok(act(bcard(w, 24), 'hold'), '#24, held only by its wait, has Hold');
  assert.equal(act(bcard(w, 40), 'hold'), null, '#40, held by a label, has no Hold');
});

// Bugs it catches: board-followups.js's head chip, its split line or a group under Queue lost, a held row tagged with
// the lanes it does not wait for, a group row's Start now that sends on the first click, a group that shows the rows
// the Board's filter hides, and a group the owner closed drawn open again at the next snapshot.
test('v2 Held & Queued: the follow-up counts, the three groups under Queue, their lane tags and their two-click Start now', async () => {
  const w = page();
  assert.equal(column(w, 'queue').querySelector('.chip').textContent, '3 follow-ups, 1 held');
  assert.deepEqual(Array.from(board(w).querySelectorAll('.board-counts .board-split'), (x) => x.textContent), [
    '9 open3 queued1 held by you3 held by a label or skipped by a rule1 landed, not pushed2 on the belt',
    '3 follow-up cards0 on the belt1 queued1 held1 follow-up issues queued']);
  assert.deepEqual(groupsOf(w), [['followups-next', 'Follow-up cards to build next (1)'], ['followups-held', 'Held follow-up cards (1)'], ['cards-next', 'Cards with no GitHub issue to build next (1)']]);
  assert.deepEqual(['followups-next', 'followups-held', 'cards-next'].map((g) => groupRows(w, g).map((li) => [li.dataset.card, chips(li).filter((t) => t.startsWith('Waits for'))])),
    [[['c9-x', ['Waits for Card 1, Card 3']]], [['c9-z', []]], [['c9-t', []]]], 'the follow-up lanes 1 and 3 on the queued follow-up row alone');
  act(groupRows(w, 'followups-next')[0], 'now').click();
  await settle();
  assert.deepEqual(posted(w), [], 'the first click of Start now on c9-x sends nothing');
  act(groupRows(w, 'followups-next')[0], 'now').click();
  await settle();
  assert.deepEqual(posted(w), [{ action: 'now', args: ['c9-x'], repo: 'sample' }]);
  const text = board(w).querySelector('[data-filter="text"]');
  const type = (v) => { text.value = v; text.dispatchEvent(new w.Event('input')); };
  type('Held one');
  assert.deepEqual(groupsOf(w), [['followups-held', 'Held follow-up cards (1)']], 'the text filter keeps c9-z alone: the other groups are not drawn');
  type('');
  const heldGroup = () => column(w, 'queue').querySelector('details.queue-group[data-group="followups-held"]');
  heldGroup().open = false;
  heldGroup().dispatchEvent(new w.Event('toggle'));
  next(w, snap());
  assert.deepEqual(Array.from(column(w, 'queue').querySelectorAll('details.queue-group'), (g) => [g.dataset.group, g.open]),
    [['followups-next', true], ['followups-held', false], ['cards-next', true]], 'the closed group stays closed at the next snapshot');
});

// Bugs it catches: a Held group of more than 8 cards drawn open (it pushes Queue's view off the page), and an empty
// Queue whose see Held does not take the owner to Held (scroll to its column and focus its head).
test('v2 Held & Queued: a Held group of 9 starts closed, and an empty Queue says see Held', () => {
  const d = snap(), b = d.panels.board.data;
  b.queue = []; b.cards = [];
  b.open.held = b.open.held.concat(Array.from({ length: 7 }, (_, i) => ({ repo: 'sample', issue: 100 + i, title: `Backlog ${i}`, url: `${P}/${100 + i}`, labels: ['backlog'], reasons: [{ kind: 'label', label: 'backlog' }] })));
  const w = page(d);
  const open = Array.from(column(w, 'held').querySelectorAll('details.board-group'), (g) => [g.dataset.group, g.open]);
  assert.deepEqual(open.find(([g]) => g === 'label:backlog'), ['label:backlog', false], 'the 9 cards held by the label backlog start closed');
  assert.deepEqual(open.find(([g]) => g === 'you'), ['you', true], 'the 3 cards held by you (#76, #78, #50) start open');
  const see = column(w, 'queue').querySelector('.board-queue-empty a');
  assert.equal(see.textContent, 'see Held');
  // jsdom has no scrollIntoView: this window's own records which element it scrolls to (the window ends with the case).
  const scrolled = [];
  w.Element.prototype.scrollIntoView = function into() { scrolled.push(this); };
  see.click();
  assert.deepEqual(scrolled, [column(w, 'held')], 'see Held scrolls to the Held column');
  assert.equal(w.document.activeElement, column(w, 'held').querySelector('.board-head'), 'see Held focuses the Held column\'s head');
});
