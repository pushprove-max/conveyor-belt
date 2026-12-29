// SPDX-License-Identifier: Apache-2.0
// The Board's lists a user moves through (panels/board.js column, checkTile, cards; parts/board-push.js pickCount): a
// drag onto the Queue under a sort, the parents' rows on Umbrellas after a count was pressed, and the lanes of a check
// run. Shared setup: dashboard-view.helpers.mjs (full(): the page's data) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { cases, boot, html, read, panel, deliver, full, queueCards, next, settle, bcard, column, inCol, dragTo, clone, OPEN, P, T0, iso } from './dashboard-view.helpers.mjs';
import { v2, shown, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('Board: Builds Next keeps pick order without repeating or counting held follow-ups', () => {
  const d = queueCards(full(), ['later', 'paused', 'first']), data = d.panels.board.data;
  data.control.order = ['paused', 'first'];
  data.cards[0].cardKind = data.cards[1].cardKind = 'followup';
  data.cards[1].held = true;
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, d);
  const queue = column(w, 'queue');
  assert.deepEqual(Array.from(queue.querySelectorAll('.queue-group [data-card]'), (el) => el.dataset.card), ['first', 'later']);
  assert.doesNotMatch(queue.textContent, /Held follow-up cards|paused/);
  assert.equal(queue.querySelector('.board-head > .chip').textContent, '2 follow-ups', 'the queued issue and the unheld follow-up card');
  assert.equal(column(w, 'held').querySelector('[data-card="paused"] .chip').textContent, 'Waiting for release');
});

test('Board: a refreshed parent leaves the owner filter and its Inspector stops offering release', () => {
  const d = full();
  d.panels.board.data.open = clone(OPEN);
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  const board = shown(w, 'board');
  board.querySelector('[data-filter="status-chip"]').click();
  board.querySelector('[data-filter="count:you"]').click();
  assert.match(board.querySelector('[data-filter="status-chip"]').textContent, /Held by you \(1\)/);
  const update = clone(d);
  update.panels.board.data.open.held[0].umbrella = [20, 21];
  next(w, update);
  assert.match(board.querySelector('[data-filter="status-chip"]').textContent, /Held by you \(0\)/);
  assert.equal(board.querySelector('[data-group="you"]'), null);
  board.querySelector('[data-act="count-all"]').click();
  const row = bcard(w, 76);
  assert.equal(row.closest('details').dataset.group, 'parents');
  row.click();
  const why = board.querySelector('.board-insp-why');
  assert.match(why.textContent, /Parent: closes when its parts land/);
  assert.doesNotMatch(why.textContent, /Release hold/);
});

// The old belt filter counted the split twice once parents had a filter of their own.
test('Board: a split stays in Parents of parts with one closure tag and no release action', () => {
  const d = full(), open = clone(OPEN), row = open.held[0], cards = ['ca', 'cb'];
  row.reasons = [{ kind: 'split', cards, waiting: 2 }];
  row.sliceCards = cards.map((card) => ({ card, state: 'waiting' }));
  open.issues = [{ issue: row.issue, title: row.title, url: row.url, countIn: 'belt' }, { issue: 63, title: 'Building', countIn: 'belt' }];
  open.split.you = 0;
  d.panels.board.data.open = open;
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, d);
  const card = bcard(w, row.issue);
  assert.match(card.textContent, /Split · 2 parts/);
  assert.match(card.textContent, /Parent: closes when its parts land/);
  assert.doesNotMatch(card.textContent, /Closes when parts land/);
  assert.doesNotMatch(card.textContent, /\bca\b|\bcb\b/, 'list row hides raw slice card IDs');
  assert.doesNotMatch(card.textContent, /by you/i);
  assert.equal(card.querySelector('[data-act="release"]'), null);
  card.click();
  const insp = shown(w, 'board').querySelector('.board-inspector');
  assert.match(insp.textContent, /Split into parts: waits for 2 parts/);
  assert.match(insp.textContent, /ca/);
  assert.match(insp.textContent, /cb/);
  const board = shown(w, 'board');
  board.querySelector('[data-filter="status-chip"]').click();
  assert.equal(board.querySelector('[data-filter="count:belt"] .panel-count').textContent, '1');
  board.querySelector('[data-filter="count:parents"]').click();
  assert.deepEqual(Array.from(column(w, 'held').querySelectorAll('details[data-group]'), (g) => g.dataset.group), ['parents'], 'empty groups hide');
  assert.ok(bcard(w, row.issue));
  board.querySelector('[data-filter="status-chip"]').click();
  board.querySelector('[data-filter="count:belt"]').click();
  assert.deepEqual(Array.from(board.querySelectorAll('.board-count-belt li'), (li) => li.dataset.issue), ['63']);
});

test('Board: filtering keeps the build rank and gives no rank to an issue waiting on another card', () => {
  const d = full();
  d.panels.board.data.waits = [{ issue: 24, title: 'Later part', url: `${P}/24`, waitsFor: [20] }];
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  const input = shown(w, 'board').querySelector('[data-filter="text"]');
  input.value = 'Later';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.deepEqual(inCol(w, 'queue'), [21, 24]);
  const rank = (n) => bcard(w, n).querySelector('.bcard-top > .chip-info')?.textContent;
  assert.equal(rank(21), '#2');
  assert.equal(rank(24), undefined);
});

// Bug it catches: under a sort the Queue took a drag from the Queue as a drop (dragover's preventDefault, the column
// marked .over), though the drop then moved nothing, and the footer said a drop onto a queued card puts it first.
test('Board: under Number the Queue does not take a drag from the Queue as a drop', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board&bsort=number' }); next(w, full());
  const q = column(w, 'queue');
  assert.equal(dragTo(w, bcard(w, 20), bcard(w, 22)), false, 'the dragover was taken as a drop');
  assert.equal(q.classList.contains('over'), false);
  assert.deepEqual(inCol(w, 'queue'), [20, 21, 22]);
  shown(w, 'board').querySelector('[data-act="why-held"]').click();
  assert.match(w.document.querySelector('#board-why-pop .foot').textContent, /in Column order, onto a queued card/);
});

// Bug it catches: a count pressed on Held & Queued stayed set on Umbrellas, which draws the same panel, and hid every
// parent's row there.
test('Board: a count pressed on Held & Queued ends on Umbrellas, and the parents show', async () => {
  const d = full();
  d.panels.board.data.open = clone(OPEN);
  d.panels.board.data.open.umbrellas = [{ issue: 40, title: 'The parent', url: `${P}/40`, parts: ['#21', '#22'], closed: [], all: 2, done: 0 }];
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, d);
  const board = shown(w, 'board');
  board.querySelector('[data-filter="status-chip"]').click();
  board.querySelector('[data-filter="count:you"]').click();
  $(w, '#subribbon [data-sub="umbrellas"]').click();
  await settle();
  assert.equal(shown(w, 'board').querySelector('.board-parents').hidden, false, 'the parents stay hidden on Umbrellas');
});

// Bug it catches: a check run's lane list had Show more alone (5 lanes a click), so all 12 lanes took two clicks, not one.
test('Push & Checks: Show all shows every lane of a check run at once', () => {
  const d = full();
  const lanes = Array.from({ length: 12 }, (_, i) => ({ name: `lane${i + 1}`, state: 'passed', sec: 3 }));
  d.panels.board.data.checkRuns = [{ repo: 'sample', name: 'suite', sha: 'abc1234', started: iso(T0 - 60000), ended: iso(T0), done: 12, all: 12, counts: { passed: 12 }, lanes }];
  const w = v2({ list: ['board'], query: '?tab=overview&view=push' }); next(w, d);
  const run = () => shown(w, 'board-push').querySelector('.board-checkrun');
  assert.equal(run().querySelectorAll('.board-check-list > li').length, 5);
  run().querySelector('[data-act="lanes-all"]').click();
  assert.equal(run().querySelectorAll('.board-check-list > li').length, 12);
  assert.equal(run().querySelector('[data-act="lanes-all"]'), null, 'Show all stays when every lane shows');
});

// Bug it catches: checking a held issue's always-on checkbox must keep its open Show the change comparison in the Issue Inspector.
test('Board: checking a row keeps a held issue\'s open comparison in the Issue Inspector', () => {
  const d = full();
  d.panels.board.data.held[0].changed = { by: 'octocat', before: 'Split the stack', now: 'Split the PROD stack' };
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, d);
  bcard(w, 76).click();
  const insp = () => shown(w, 'board').querySelector('.board-inspector');
  insp().querySelector('[data-act="show-change"]').click();
  assert.ok(insp().querySelector('.rules-change'), 'Show the change opens the comparison in the Issue Inspector');
  bcard(w, 76).querySelector('.sel-box').click();
  assert.ok(insp().querySelector('.rules-change'), 'checking the row keeps the Issue Inspector comparison open');
  assert.equal(bcard(w, 76).querySelector('[data-act="show-change"]'), null, 'list row draws no Show the change button');
});

// Bug it catches: cards() recomputed lanes()/unshaped() across followups(), split(), countLine(), parents(), raw,
// sliceList(), and selDrawn() on every draw pass, and a memoized lanes() that forgot to invalidate on heard()'s
// S.moved updates would keep an issue's old since timestamp after hold -> release on the same snapshot.
test('Board: cards() computes lanes() once per draw pass and invalidates on control moves', async () => {
  const d = queueCards(full(), ['first']), data = d.panels.board.data;
  const open = clone(OPEN);
  open.held[0].umbrella = [21, 22];
  open.umbrellas = [{ issue: 40, title: 'The parent', url: `${P}/40`, parts: ['#21', '#22'], closed: [], all: 2, done: 0 }];
  open.issues = [
    { issue: 20, title: 'First', url: `${P}/20`, countIn: 'queued' },
    { issue: 21, title: 'Second', url: `${P}/21`, countIn: 'queued' },
    { issue: 22, title: 'Third', url: `${P}/22`, countIn: 'queued' },
    { issue: 63, title: 'Building one', url: `${P}/63`, countIn: 'belt' },
  ];
  open.split.belt = 1;
  data.open = open;
  // Non-enumerable getters skip bareOf()'s JSON serialization so only lanes() (and FIGURES.queue.board() in drawSub())
  // reads skipped and only ownCols() reads waiting.
  let lanesRuns = 0, ownColsRuns = 0;
  const skipped = data.skipped, waiting = data.waiting;
  delete data.skipped;
  delete data.waiting;
  Object.defineProperty(data, 'skipped', { configurable: true, enumerable: false, get() { lanesRuns += 1; return skipped; } });
  Object.defineProperty(data, 'waiting', { configurable: true, enumerable: false, get() { ownColsRuns += 1; return waiting; } });

  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  const board = shown(w, 'board');
  bcard(w, 76).click();
  assert.ok(board.querySelector('.board-inspector .board-slices'), 'sliceList() ran in the Issue Inspector for the held umbrella card');
  assert.ok(board.querySelector('.board-parent[data-issue="40"]'), 'parents() ran on the open umbrella');
  assert.equal(lanesRuns, 2, 'initial cards() draw computes lanes() once across all helpers (plus one read by FIGURES.queue.board())');
  assert.equal(ownColsRuns, 2, 'unshaped() runs once during cards() (plus once in footChanged())');

  // count:belt exercises countLine()'s belt list and Queue filter typing redraws PART; both reuse cached lanes()/unshaped().
  board.querySelector('[data-filter="status-chip"]').click();
  board.querySelector('[data-filter="count:belt"]').click();
  assert.ok(board.querySelector('.board-count-belt'), 'countLine() drew the belt list');
  board.querySelector('[data-act="count-all"]').click();
  const input = board.querySelector('[data-filter="text"]');
  input.value = '20';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.deepEqual(inCol(w, 'queue'), [20]);
  input.value = '';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal(lanesRuns, 2, 'count:belt and Queue filter typing reuse memoized lanes()');
  assert.equal(ownColsRuns, 2, 'count:belt and Queue filter typing reuse memoized unshaped()');

  // Control moves (hold -> hold -> release -> release) must invalidate lanes() on both S.ctl and S.moved mutations so
  // #20 gets its later Release timestamp rather than keeping its earlier Hold timestamp.
  const replyCtl = (held, ms) => ({
    ok: true, status: 200,
    headers: new w.Headers({ 'X-Answered-At': String(ms / 1000) }),
    text: () => Promise.resolve(JSON.stringify({ mode: 'run', held, order: [] })),
  });
  w.reply = replyCtl([76, 20], T0 + 60000);
  bcard(w, 20).querySelector('[data-act="hold"]').click();
  await settle();
  assert.ok(inCol(w, 'held').includes(20), '#20 moved to Held after control reply');
  w.reply = replyCtl([76, 20, 21], T0 + 120000);
  bcard(w, 21).querySelector('[data-act="hold"]').click();
  await settle();
  w.reply = replyCtl([76, 20], T0 + 150000);
  bcard(w, 21).querySelector('[data-act="release"]').click();
  await settle();
  w.reply = replyCtl([76], T0 + 180000);
  bcard(w, 20).querySelector('[data-act="release"]').click();
  await settle();
  assert.ok(lanesRuns > 1, 'control moves invalidated memoized lanes()');
  const sort = board.querySelector('select[data-act="bsort"]');
  sort.value = 'time';
  sort.dispatchEvent(new w.Event('change', { bubbles: true }));
  assert.deepEqual(inCol(w, 'queue'), [21, 20, 22], 'Time-in-column sort reflects updated S.moved since timestamps (#21 at +150s before #20 at +180s, then undated #22)');
});

// Bug it catches: Queue filter input in parts/board-filters.js called full draw() instead of draw(PART), redrawing
// board-loop and board-push on every keystroke; scoping to draw(PART) must also keep lock() on text parts and busy controls.
test('Board: Queue filter input redraws only PART and preserves lock() on text and busy controls', async () => {
  const d = full(), data = d.panels.board.data;
  data.queue[1].title = '[P1] src/cache.js:12 Fix stale lane cache';
  // doc: html skips V2_FILES (keeping all three panels visible without ct-shell.js); load ct-notify-rules.js for app-layout.js.
  const w = boot({ doc: html, list: ['board'], open: ['board-loop', 'board-push', 'board'], reducedMotion: true, extra: read('parts/ct-notify-rules.js') });
  deliver(w, d);
  const loopBody = panel(w, 'board-loop').querySelector('.panel-body');
  const pushBody = panel(w, 'board-push').querySelector('.panel-body');
  const boardBody = panel(w, 'board').querySelector('.panel-body');
  assert.ok(loopBody.querySelector('.board-top') && pushBody.querySelector('.board-pushes') && boardBody.querySelector('.board'), 'all three Board panels are drawn');

  // Narrow first so #21 leaves the DOM, then spy on visits to board-loop and board-push.
  const input = boardBody.querySelector('[data-filter="text"]');
  const type = (text) => { input.value = text; input.dispatchEvent(new w.Event('input', { bubbles: true })); };
  input.focus();
  type('20');
  assert.deepEqual(inCol(w, 'queue'), [20]);

  let loopVisits = 0, pushVisits = 0, boardVisits = 0;
  const spy = (el, sel, bump) => {
    const orig = el.querySelector.bind(el);
    el.querySelector = (s) => { if (s === sel) bump(); return orig(s); };
  };
  spy(loopBody, '.board-top', () => { loopVisits += 1; });
  spy(pushBody, '.board-pushes', () => { pushVisits += 1; });
  spy(boardBody, '.board', () => { boardVisits += 1; });

  // Typing while idle redraws only PART and keeps focus in the filter box.
  type('22');
  assert.equal(loopVisits, 0, 'Queue filter input does not redraw board-loop');
  assert.equal(pushVisits, 0, 'Queue filter input does not redraw board-push');
  assert.ok(boardVisits > 0, 'Queue filter input redraws PART (board)');
  assert.deepEqual(inCol(w, 'queue'), [22]);
  assert.equal(w.document.activeElement, input, 'focus stays on the Queue filter input');

  // Start an in-flight control request so S.busy is true, then type to reveal #21 with a finding title.
  let finish;
  w.reply = new Promise((resolve) => { finish = resolve; });
  loopBody.querySelector('[data-act="pause"]').click();
  loopVisits = pushVisits = boardVisits = 0;
  input.focus();
  type('21');
  assert.equal(loopVisits, 0, 'busy Queue filter input does not redraw board-loop');
  assert.equal(pushVisits, 0, 'busy Queue filter input does not redraw board-push');
  assert.ok(boardVisits > 0, 'busy Queue filter input redraws PART (board)');
  assert.deepEqual(inCol(w, 'queue'), [21]);
  const card21 = bcard(w, 21);
  assert.equal(card21.querySelector('.board-title .chip')?.textContent, 'P1', 'lock() still applies ctx.textParts to newly matched cards');
  assert.doesNotMatch(card21.querySelector('.board-title').textContent, /\[P1\]/, 'raw [P1] marker was replaced by textParts');
  const holdBtn = card21.querySelector('[data-act="hold"]');
  assert.equal(holdBtn.disabled, true, 'lock() still disables card buttons while S.busy is true');
  assert.equal(holdBtn.hasAttribute('data-busy'), true, 'busy button carries data-busy so completion re-enables it');
  assert.equal(w.document.activeElement, input, 'focus stays on the Queue filter input while busy');

  // Finishing the in-flight request re-enables #21's busy-disabled button.
  finish({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ mode: 'pause', held: [76], order: [] })) });
  await settle();
  assert.equal(bcard(w, 21).querySelector('[data-act="hold"]').disabled, false, 'card button re-enables after in-flight control finishes');
});

// Bug it catches (#3908, E1): FIGURES.queue.board summed only b.queue.length + b.held.length and then omitted pinned
// card ids counted by pinCount(), so Held & Queued showed 0 or undercounted when split/waiting/skipped issues appeared
// only in b.open.held, b.waits, or b.skipped, when issues overlapped across lists, when held issue-less cards were in
// b.cards, or when live unheld issue-less card ids were pinned in b.control.order.
test('Queue: Held & Queued sub-tab badge matches deduplicated lanesOf(), held cards, and pinned card ids', () => {
  const d = queueCards(full(), ['held-a', 'pinned-c', 'free-b']), data = d.panels.board.data, open = clone(OPEN);
  data.held = [];
  data.control.held = [];
  data.control.order = ['pinned-c', 'pinned-c', 'alias-c', 'held-a', 'stale-pin', 20];
  open.held = [
    { issue: 81, title: 'Split umbrella', url: `${P}/81`, reasons: [{ kind: 'split', cards: ['ca', 'cb'], waiting: 2 }], sliceCards: [{ card: 'ca', state: 'waiting' }, { card: 'cb', state: 'waiting' }] },
    { issue: 82, title: 'Waiting issue', url: `${P}/82`, reasons: [{ kind: 'waits', waitsFor: [81] }] },
  ];
  data.open = open;
  data.queue = [{ issue: 20, title: 'Ready', url: `${P}/20` }];
  data.waits = [
    { issue: 82, title: 'Waiting issue', url: `${P}/82`, waitsFor: [81] },
    { issue: 83, title: 'Also waiting', url: `${P}/83`, waitsFor: [81] },
  ];
  data.skipped = [
    { issue: 81, title: 'Split umbrella', url: `${P}/81`, rule: 'skip' },
    { issue: 84, title: 'Skipped', url: `${P}/84`, rule: 'never' },
  ];
  data.cards[0].held = true;
  data.cards[1].pins = ['alias-c'];
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  const heldCount = Number(column(w, 'held').querySelector('.board-head .panel-count').textContent);
  const queueCount = Number(column(w, 'queue').querySelector('.board-head .panel-count').textContent);
  assert.deepEqual([heldCount, queueCount], [4, 4], 'lanesOf() + heldCardsOf() renders 3 held issues + 1 held card; Queue renders 2 queued/waiting issues + 2 live pinned card ids');
  assert.equal($(w, '#sub-board .sub-count')?.textContent, String(heldCount + queueCount), 'sub-tab badge matches deduplicated lanesOf() + held issue-less cards + live pinned card ids');
  const unread = clone(d);
  unread.panels.board.data.queue = null;
  unread.panels.board.data.held = null;
  next(w, unread);
  assert.equal($(w, '#sub-board .sub-count'), null, 'sub-tab badge stays hidden when queue or held is not listed');
});

// Bug it catches (#4000): issues landed with 1 unmet Done-when item showed "Skipped by a rule" in All open issues
// and Queue forecast, and unknown reason kinds were dropped from Held Back by reasonsOf() in panels/board.js.
test('Board: landed-open issues show Landed, open for 1 item(s) across lists, and unknown reasons stay visible', () => {
  const d = full(), data = d.panels.board.data, rdata = d.panels.rules.data, open = clone(OPEN);
  open.held = [
    { issue: 4461, title: 'Landed with unmet item', url: `${P}/4461`, landedOpen: 1, reasons: [{ kind: 'card', step: 'landed', open: 1 }] },
    { issue: 99, title: 'Unknown hold', url: `${P}/99`, reasons: [{ kind: 'mystery' }] },
    { issue: 84, title: 'Rule skipped', url: `${P}/84`, reasons: [{ kind: 'rule', rule: 'area:infra' }] },
  ];
  open.issues = open.held.map(({ issue, title, url }) => ({ issue, title, url, labels: [] }));
  for (const part of [data, rdata]) {
    part.open = clone(open);
    part.queue = [];
    part.held = [];
    part.waits = [];
    part.skipped = [];
    part.control.held = [];
  }
  const w = v2({ list: ['board', 'rules'], query: '?tab=overview&view=board' });
  next(w, d);
  const held = column(w, 'held');
  assert.match(bcard(w, 4461).textContent, /Landed, open for 1 item\(s\)/);
  assert.doesNotMatch(bcard(w, 4461).textContent, /Skipped by a rule/);
  assert.match(bcard(w, 99).textContent, /Held: reason not known/);
  assert.match(held.querySelector('[data-group="other"]').textContent, /Held: reason not known/);
  assert.match(bcard(w, 84).textContent, /Skipped by a rule: area:infra/);
  const rulesPanel = shown(w, 'rules-issues');
  assert.match(rulesPanel.querySelector('[data-issue="4461"]').textContent, /Landed, open for 1 item\(s\)/);
  assert.doesNotMatch(rulesPanel.querySelector('[data-issue="4461"]').textContent, /Skipped by a rule/);
  assert.match(rulesPanel.querySelector('[data-issue="99"]').textContent, /Held: reason not known/);
  assert.match(rulesPanel.querySelector('[data-issue="84"]').textContent, /Skipped by a rule/);
  const forecast = shown(w, 'rules-produce');
  assert.equal(forecast.querySelector('[data-figure="skipped"] .rules-big').textContent, '1', 'only the named rule skip counts');
});
