// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Queue, its view Held & Queued (the Board panel: panels/board.js, parts/board-cards.js and
// parts/board-followups.js) on index.html's page, in jsdom: Held on the left and Queue on the right, the filters and the
// sort, the moves (buttons and arrow keys), Start now, Depends on…, the Seats, the tags of why a card waits, Held's
// groups, and the three groups of follow-up cards and cards with no GitHub issue under Queue. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, clone, board, bcard, column, inCol, act, dragTo, OPEN, P, cases, loopP, record, produced, issuesP, panel, factText } from './dashboard-view.helpers.mjs';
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
// v2's page on Queue, its view (Held & Queued unless named), with the snapshot d.
function page(d = snap(), view = 'board') {
  const w = v2({ query: `?tab=overview&view=${view}` });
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
  // jsdom has no layout, so this reads the row that holds it: ct-shell.css hides .board-moves above phone width, and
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
  // #78, held by you alone, can move (#76 waits on open #20 and stays in Held once released). The host's answer
  // releases it: an arrow that sent nothing, or a Board that kept #78 in Held after that answer, fails here.
  w.reply = record({ held: [76, 50, 51], order: [76] });
  key(w, 'ArrowRight', bcard(w, 78));
  await settle();
  assert.deepEqual(posted(w).map((b) => [b.action, b.args[0]]), [['release', '78']], 'the right arrow queues held #78');
  assert.deepEqual([inCol(w, 'queue').includes(78), inCol(w, 'held').includes(78)], [true, false], 'released #78 moves from Held to Queue');
  w.reply = null;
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
  // Bug it catches (#2979): the group of the reason card headed "A card of it", words that do not say why its issues
  // are held, and with no line under the heading that says it.
  const cardGroup = bcard(w, 51).closest('details');
  assert.match(cardGroup.querySelector('summary').textContent, /^Already has a card\d+$/);
  assert.equal(Array.from(column(w, 'held').querySelectorAll('.board-group > summary'), (s) => s.textContent).filter((t) => /card of it/i.test(t)).length, 0);
  assert.equal(cardGroup.querySelector(':scope > summary + p.help-line').textContent,
    'Each of these issues has a card that landed, is blocked or was stopped. The chip on the issue says which.');
  assert.equal(bcard(w, 40).closest('details').querySelector(':scope > p.help-line'), null, 'a group whose heading says enough has no help line');
  assert.deepEqual(Array.from(bcard(w, 50).querySelectorAll('.board-slice'), (x) => x.dataset.slice), ['90', '91'], 'the umbrella lists its slices');
  assert.equal(act(bcard(w, 50), 'now'), null, 'no Start now on an umbrella');
  assert.ok(act(bcard(w, 24), 'hold'), '#24, held only by its wait, has Hold');
  assert.equal(act(bcard(w, 40), 'hold'), null, '#40, held by a label, has no Hold');
});

// Bugs it catches: board-followups.js's head chip, its split line or a group under Queue lost, a held row tagged with
// the lanes it does not wait for, a group row's Start now that sends on the first click, a group that shows the rows
// the Board's filter hides, and a group the owner closed drawn open again at the next snapshot.
test('v2 Held & Queued: the follow-up counts, the two groups under Queue, their lane tags and their two-click Start now', async () => {
  const w = page();
  assert.equal(column(w, 'queue').querySelector('.chip').textContent, '3 follow-ups, 1 held');
  assert.deepEqual(Array.from(board(w).querySelectorAll('.board-counts .board-split'), factText), [
    '9 open3 queued1 held by you3 held by a label or skipped by a rule1 landed, not pushed2 on the belt',
    '3 follow-up cards0 on the belt1 queued1 held1 follow-up issues queued']);
  // Bug it catches (#2955): the queue and follow-up counts drawn as words in a run of text: a count not a tile with its
  // number first in b.fact-n, the total not first, a held count with no colour, or a count of 0 that looks like any other.
  const row = (i) => Array.from(board(w).querySelectorAll('.board-counts .board-split')[i].children, (c) => [c.className, c.firstChild.localName, c.firstChild.textContent]);
  assert.deepEqual(row(0), [['fact-count', 'b', '9'], ['fact-count', 'b', '3'], ['fact-count fact-warn', 'b', '1'], ['fact-count', 'b', '3'],
    ['fact-count fact-warn', 'b', '1'], ['fact-count fact-info', 'b', '2']], 'the queue row: each count a tile, the total first');
  assert.deepEqual(row(1), [['fact-count', 'b', '3'], ['fact-count fact-info fact-zero', 'b', '0'], ['fact-count', 'b', '1'], ['fact-count fact-warn', 'b', '1'],
    ['fact-count', 'b', '1']], 'the follow-up row: the 0 on the belt is dim');
  const none = snap();
  none.panels.board.data.open.split.you = 0;
  next(w, none);
  // Bug it catches too: the redraw keeps the old amber held tile for the landed count, before the label-or-rule one.
  assert.deepEqual(row(0), [['fact-count', 'b', '9'], ['fact-count', 'b', '3'], ['fact-count fact-warn fact-zero', 'b', '0'], ['fact-count', 'b', '3'],
    ['fact-count fact-warn', 'b', '1'], ['fact-count fact-info', 'b', '2']], 'the queue row: 0 held by you is dim, still shown, and in its place');
  assert.deepEqual(groupsOf(w), [['cards-next', 'Cards with no GitHub issue to build next (2)'], ['followups-held', 'Held follow-up cards (1)']]);
  assert.deepEqual(['cards-next', 'followups-held'].map((g) => groupRows(w, g).map((li) => [li.dataset.card, chips(li).filter((t) => t.startsWith('Waits for'))])),
    [[['c9-x', ['Waits for Card 1, Card 3']], ['c9-t', []]], [['c9-z', []]]], 'the follow-up lanes 1 and 3 on the queued follow-up row alone');
  act(groupRows(w, 'cards-next')[0], 'now').click();
  await settle();
  assert.deepEqual(posted(w), [], 'the first click of Start now on c9-x sends nothing');
  act(groupRows(w, 'cards-next')[0], 'now').click();
  await settle();
  assert.deepEqual(posted(w), [{ action: 'now', args: ['c9-x'], repo: 'sample' }]);
  const text = board(w).querySelector('[data-filter="text"]');
  const type = (v) => { text.value = v; text.dispatchEvent(new w.Event('input')); };
  type('Held one');
  assert.deepEqual(groupsOf(w), [['followups-held', 'Held follow-up cards (1)']], 'the text filter keeps c9-z alone: the other groups are not drawn');
  type('');
  const heldGroup = () => column(w, 'queue').querySelector('details.queue-group[data-group="followups-held"]');
  const closed = heldGroup();
  closed.open = false;
  closed.dispatchEvent(new w.Event('toggle'));
  // A snapshot that differs (c9-z's title), so the Board draws the groups again: the same snapshot is not drawn
  // (app-feed.js), and the group read would be the one closed by hand, whatever the toggle kept.
  const d = snap();
  d.panels.board.data.cards[1].title = '[P3] z.sh:3 Held one, renamed.';
  next(w, d);
  assert.equal(groupRows(w, 'followups-held')[0].textContent.includes('renamed'), true, 'the next snapshot is drawn');
  assert.deepEqual(Array.from(column(w, 'queue').querySelectorAll('details.queue-group'), (g) => [g.dataset.group, g.open]),
    [['cards-next', true], ['followups-held', false]], 'the closed group stays closed at the next snapshot');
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

// Bugs it catches: Resume from a stopped loop that offers Undo (it would stop the loop again, and Stop now cannot be
// undone; Resume from a pause keeps its Undo), a loop paused while a check run goes that does not name the run, and
// Stop now counting the cards the engine's stop leaves running (stays).
test('v2 loop bar: Resume from stopped has no Undo, Paused for <check run>, and Stop now leaves out the cards that stay', async () => {
  const d = snap(), b = d.panels.board.data, card = (issue, more = {}) => ({ repo: 'sample', card: `c9-${issue}`, issue, title: `Issue ${issue}`, step: 'build', ...more });
  Object.assign(b, { state: 'stopped', control: { ...b.control, mode: 'stop' }, review: [], building: [card(5), card(9, { step: 'push', stays: true }), card(12, { step: 'landing', stays: true })] });
  const w = page(d);
  assert.equal(act(loopP(w), 'stop').textContent, 'Stop now and requeue 1 card', 'only #5 goes back: #9 and #12 stay');
  w.reply = record({ mode: 'run' });
  act(loopP(w), 'resume').click();
  await settle();
  assert.deepEqual(posted(w), [{ action: 'resume', args: [], repo: 'sample' }]);
  assert.equal(act(loopP(w), 'undo'), null, 'no Undo after Resume from stopped');
  const p = snap(), run = { repo: 'sample', name: 'nightly', sha: '0123456789ab', started: '2026-11-09T11:00:00Z', ended: null, result: null, lanes: [], counts: {}, done: 0, all: 4, leftSec: null };
  Object.assign(p.panels.board.data, { state: 'paused', control: { ...p.panels.board.data.control, mode: 'pause' }, checkRuns: [run] });
  const v = page(p);
  assert.equal(loopP(v).querySelector('.board-state .chip').textContent, 'Paused for nightly');
  v.reply = record({ mode: 'run' });
  act(loopP(v), 'resume').click();
  await settle();
  assert.ok(act(loopP(v), 'undo'), 'Resume from a pause keeps its Undo');
});

// Bugs it catches: the forecast's dollars that price the cards with no GitHub issue too (or say nothing of them), a
// guard warning that does not name the exact issue it pauses before, and 6 such cards drawn as 6 rows in Builds next.
test('v2 Queue Forecast: prices the issues alone, names the issue the guard pauses before, and folds 6 cards with no issue', () => {
  const d = snap(), r = d.panels.rules.data, q = (issue, title) => ({ repo: 'sample', card: null, issue, title, url: `${P}/${issue}`, priority: 'P2', followup: false, retried: false, areas: [] });
  const cards = [1, 2, 3, 4, 5, 6].map((k) => fu(`c9-n${k}`, `Card ${k}`, { cardKind: 'test', kind: 'Test fix' }));
  Object.assign(r, { queue: [q(20, 'Next up'), q(22, 'Last')], waits: [], cards, control: { ...r.control, order: [] },
    forecast: { cards: 2, usd: 1.9, perCard: { usd: 0.95, pct: null }, guard: 90, reading: 89, pausesAt: 22 } });
  const w = page(d, 'forecast');
  assert.equal(produced(w).querySelector('[data-figure="usd"]').textContent, 'Forecast for the queue: about $1.90 for 2 issues. Not priced: 6 cards with no GitHub issue.');
  assert.equal(produced(w).querySelector('.rules-warn').textContent, 'Conveyor will pause when the weekly limit reaches 90%, before it picks #22 Last.');
  const rows = Array.from(produced(w).querySelectorAll('.rules-flow > li'), (x) => (x.classList.contains('rules-cards') ? x.querySelector('.rules-group-toggle').textContent : x.dataset.issue));
  assert.deepEqual(rows, ['▸Cards with no GitHub issue6', '20', '22'], 'the 6 cards are one row before #20 and #22');
});

// Bugs it catches: bulk Hold offered for an issue you already hold, Queue for one you do not hold or for a split
// umbrella (a release would build nothing), and Order first for an issue on the belt.
test('v2 All Open Issues: Hold needs !mine, Queue needs mine and not split, Order first needs a state other than building', async () => {
  const d = snap(), r = d.panels.rules.data, o = (issue, reasons, more = {}) => ({ repo: 'sample', issue, title: `Issue ${issue}`, url: `${P}/${issue}`, labels: [], reasons, ...more });
  Object.assign(r, { onBelt: [63], control: { ...r.control, held: [76, 50], order: [] } });
  r.open = { ...r.open, held: [o(76, [{ kind: 'you' }]), o(50, [{ kind: 'you' }], { umbrella: [90] })],
    issues: [20, 21, 50, 63, 76].map((issue) => ({ repo: 'sample', issue, title: `Issue ${issue}`, priority: 'P2', labels: [], created: '2026-11-01T00:00:00Z' })) };
  const w = page(d, 'issues');
  const all = act(issuesP(w), 'pick-all');
  all.checked = true; all.dispatchEvent(new w.Event('change'));
  assert.deepEqual(['hold', 'release', 'order'].map((a) => act(issuesP(w), `bulk-${a}`).textContent), ['Hold 3', 'Queue 1', 'Order first 4'],
    'Hold: #20, #21, #63; Queue: #76 alone (#50 is a split umbrella); Order first: all but #63 on the belt');
  // Which issues each action goes to, not only how many: Queue with #50 in place of #76 would still say Queue 1.
  const sent = [];
  for (const a of ['hold', 'release', 'order']) {
    const box = act(issuesP(w), 'pick-all');
    box.checked = true; box.dispatchEvent(new w.Event('change'));
    act(issuesP(w), `bulk-${a}`).click(); await settle(); sent.push(posted(w)[0]);
  }
  assert.deepEqual(sent.map((p) => [p.action, p.args]), [['hold', ['20', '21', '63']], ['release', ['76']], ['order', ['--was', '[]', '20', '21', '50', '76']]]);
});

// Bugs it catches: an umbrella's slice or part being built with no step (`#90 building`), and a part being built,
// blocked or landed with no way to see its card: each opens its drawer (Card, Blocked, Landed), as the mockup draws them,
// with its facts: the building card's start and seats, the blocked card's failed step and command output, the landed
// card's overall time, and a part split again said as Split, not built, never Already fixed. And Retry sent to the
// project shown when it is confirmed, not the one the drawer was opened for (Back to another project in between).
// And a part in Review opening the building drawer with no Started fact (the Board's Review card had no pickedAt).
test('v2 Umbrellas: a part being built says its step, and Show its card opens the building, blocked and landed drawers', async () => {
  const d = snap(), b = d.panels.board.data;
  const six = { at: 3, steps: ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) => ({ name, state: i < 3 ? 'done' : i === 3 ? 'failed' : 'todo' })) };
  Object.assign(b, { building: [{ repo: 'sample', card: 'c9-90', issue: 90, title: 'First `slice`', step: 'tests', stepAt: '2026-11-09T11:50:00Z', pickedAt: '2026-11-09T11:20:00Z', usd: 0.5,
    seats: { run: { builder: { model: 'claude-opus-5-5', effort: 'high', by: 'judge' }, reviewer: null, judge: null } } }],
  // #92 is in Review: its card is the Review column's, with the pick-up time (pickedAt) the Board's review list carries.
  review: [{ repo: 'sample', card: 'c9-92', issue: 92, title: 'Second slice', review: 2, of: 3, stepAt: '2026-11-09T11:55:00Z', pickedAt: '2026-11-09T11:10:00Z', usd: 0.4 }],
  blocked: [{ repo: 'sample', card: 'c2-13', issue: 13, title: 'Broken build', reason: 'tests failed in `x.sh`', since: '2026-11-09T11:00:00Z', track: six, tail: 'not ok 1 - x.sh\nexit 1' }],
  landed: [{ repo: 'sample', card: 'c5-7', issue: 7, title: 'Landed one', step: 'landed', time: '2026-11-09T11:00:00Z', start: '2026-11-09T10:30:00Z', tookSec: 1800, usd: 2.5, reviews: 2 },
    { repo: 'sample', card: 'c5-8', issue: 8, title: 'Split again', step: 'closed', time: '2026-11-09T11:10:00Z', usd: 0.2, reviews: 0, split: { result: 'split', filed: [81, 82] } }] });
  // The same Board for a second project, which the address can show (?repo=widgetshop).
  Object.assign(b, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(b), repo: 'widgetshop' } } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  // #90 (being built) and #13 (blocked) are open; #7 landed and #8 was split again, so their issues are closed.
  b.open.umbrellas = [{ issue: 60, title: 'Big work', url: `${P}/60`, parts: ['#90', '#92', '#13', '#7', '#8'], closed: ['#7', '#8'], all: 5, done: 2 }];
  b.open.issues = b.open.issues.concat([{ issue: 90, title: 'First slice', labels: [] }, { issue: 92, title: 'Second slice', labels: [] }, { issue: 13, title: 'Broken build', labels: [] }]);
  const w = page(d, 'umbrellas');
  assert.equal(bcard(w, 50).querySelector('.board-slice[data-slice="90"]').textContent, '#90 building: testing', 'the split umbrella #50');
  const part = (n) => board(w).querySelector(`.board-parent[data-issue="60"] .board-part[data-part="#${n}"]`);
  assert.equal(part(90).querySelector('.chip').textContent, 'building: testing', 'the parent #60');
  const drawer = () => w.document.querySelector('#overlay-bg .board-drawer:not([hidden])');
  const show = (n) => { act(part(n), 'part-drawer').click(); return drawer(); };
  const facts = (el) => Array.from(el.querySelectorAll('dt'), (t) => `${t.textContent}: ${t.nextElementSibling.textContent}`);
  let el = show(90);
  assert.deepEqual([el.dataset.state, el.querySelector('h2').textContent, el.querySelector('.board-drawer-title code')?.textContent], ['building', 'Card #90 — sample', 'slice'], 'the title\'s code span shows as code');
  assert.deepEqual(facts(el).map((f) => f.split(': ')[0]), ['Step', 'Started', 'At this step since', 'Cost'], 'the start (pickedAt) is among the facts');
  assert.deepEqual(facts(el).filter((f) => /^(Step|Cost)/.test(f)), ['Step: testing', 'Cost: $0.50']);
  assert.deepEqual(Array.from(el.querySelectorAll('.board-seat'), (r) => [r.dataset.seat, r.querySelector('.board-seat-by').textContent]),
    [['builder', "Judge's pick"], ['reviewer', "project's"], ['judge', "project's"]], 'the seats the card runs on');
  act(el, 'drawer-belt').click();
  assert.equal(w.document.getElementById('overlay-bg').hidden, true, 'Open on Live Floor closes the drawer');
  assert.equal(query(w).get('view'), 'active', `and opens On the Belt: ${w.location.href}`);
  const back = new Promise((ok) => w.addEventListener('popstate', ok, { once: true }));
  w.history.back();
  await back;
  assert.equal(query(w).get('view'), 'umbrellas', `Back shows Umbrellas again: ${w.location.href}`);
  el = show(13);
  assert.deepEqual([el.querySelector('h2').textContent, el.querySelector('.why-text code')?.textContent, el.querySelector('.board-drawer-row .issue').textContent],
    ['Blocked #13 — sample', 'x.sh', '#13 · Test'], 'the reason\'s code span shows as code, and the row names the failed step');
  assert.match(el.querySelector('.term-box').textContent, /Command output.*not ok 1 - x\.sh/s, 'the command output shows');
  act(el, 'drawer-retry').click();
  await settle();
  assert.deepEqual(posted(w), [], 'the first click of Retry sends nothing');
  // The page shows widgetshop before the second click: the retry still goes to sample, the drawer's project.
  w.document.querySelector('#steer [data-project="widgetshop"]').click();
  assert.equal(query(w).get('repo'), 'widgetshop', `the page shows widgetshop: ${w.location.href}`);
  act(el, 'drawer-retry').click();
  await settle();
  assert.deepEqual(posted(w), [{ action: 'retry', args: ['13'], repo: 'sample' }]);
  w.document.querySelector('#steer [data-project="sample"]').click();
  el = show(7);
  assert.deepEqual([el.querySelector('h2').textContent, el.querySelector('.board-drawer-row .chip').textContent, ...facts(el).filter((f) => /^(Reviews|Cost)/.test(f))],
    ['Landed #7 — sample', 'Landed', 'Reviews: 2', 'Cost: $2.50']);
  assert.deepEqual(facts(el).map((f) => f.split(': ')[0]), ['Started', 'Landed', 'Reviews', 'Cost'], 'the start is among the facts');
  assert.match(facts(el)[1], /^Landed: \S.* \(30\s?m\w* overall\)$/, 'the overall time (tookSec 1800) beside the landing time');
  // Bug it catches too: each closed drawer kept in the page, one more at each Show its card.
  assert.equal(w.document.querySelectorAll('#overlay-bg > .board-drawer').length, 1, 'the closed drawers of #90 and #13 are gone');
  key(w, 'Escape', el);
  assert.equal(w.document.activeElement, act(part(7), 'part-drawer'), 'Esc gives the focus back to Show its card');
  el = show(8);
  assert.equal(el.querySelector('.board-drawer-row .chip').textContent, 'Split, not built', 'a part split again is not Already fixed');
  key(w, 'Escape', el);
  el = show(92);
  assert.deepEqual([el.dataset.state, ...facts(el).map((f) => f.split(': ')[0])], ['building', 'Step', 'Started', 'At this step since', 'Cost'], 'a part in Review shows when it started');
  assert.deepEqual(facts(el).filter((f) => /^(Step|Cost)/.test(f)), ['Step: review 2 of 3', 'Cost: $0.40']);
});

// Bug it catches: the edited held issue's change drawn as two plain lists, not the mockup's side-by-side diff of
// At your yes and Now (edited by @login), with the changed line marked; and a line's text in backticks shown with its
// backticks, not as a code span.
test('v2 Held & Queued: Show the change of an edited held issue is the side-by-side diff, At your yes beside Now (edited by @login)', () => {
  const d = snap();
  Object.assign(d.panels.board.data.open.held.find((x) => x.issue === 78), { changed: { by: 'someone', before: 'One.\nRun `make test`.', now: 'One.\nRun `make check`.' } });
  const w = page(d);
  act(bcard(w, 78), 'show-change').click();
  const diff = bcard(w, 78).querySelector('.rules-change .diff-split');
  assert.deepEqual(Array.from(diff.querySelectorAll('.diff-pane-title'), (x) => x.textContent), ['At your yes', 'Now (edited by @someone)']);
  assert.deepEqual(Array.from(diff.querySelectorAll('.d-del, .d-add'), (x) => `${x.dataset.side} ${x.querySelector('.d-txt').textContent} [${x.querySelector('.d-txt code')?.textContent}]`),
    ['left Run make test. [make test]', 'right Run make check. [make check]']);
});

// An area's name on v2's Queue from a pack whose area prefix does not hold the separator (`labels.areaPrefix` "area",
// labels "area:x"). Bug it catches (issue 289): the name kept the colon, so the lists named an area ":x".
function bare() {
  const d = full();
  const issues = [{ repo: 'sample', issue: 76, title: 'Sample open issue', url: `${P}/76`, priority: 'P1', labels: ['P1', 'area:x'], created: '2026-11-01T00:00:00Z' }];
  d.panels.rules.data.areaPrefix = 'area';
  d.panels.rules.data.open.held[0].labels = ['P1', 'area:x'];
  d.panels.rules.data.open.issues = issues;
  d.panels.board.data.areaPrefix = 'area';
  d.panels.board.data.open = { ...(d.panels.board.data.open || {}), issues };
  return d;
}
const areaTexts = (sel) => Array.from(sel.options, (o) => o.textContent);

test('Areas: with the prefix "area", Open issues and its area filter name the area without the colon', () => {
  const w = v2({ query: '?tab=overview&view=issues' });
  deliver(w, bare());
  const list = panel(w, 'rules-issues');
  assert.match(list.querySelector('.rules-issue[data-issue="76"] .board-from').textContent, /^x$/);
  assert.deepEqual(areaTexts(act(list, 'iarea')), ['Any area', 'x']);
});

test('Areas: with the prefix "area", Held & Queued\'s area filter names the area without the colon', () => {
  const w = v2({ query: '?tab=overview&view=board' });
  deliver(w, bare());
  assert.deepEqual(areaTexts(act(board(w), 'barea')), ['Any area', 'x']);
});
