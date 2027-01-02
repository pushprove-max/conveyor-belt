// SPDX-License-Identifier: Apache-2.0
// The Board's lists a user moves through (panels/board.js column, checkTile, cards; parts/board-push.js pickCount): a
// drag onto the Queue under a sort, the parents' rows on Umbrellas after a count was pressed, and the lanes of a check
// run. Shared setup: dashboard-view.helpers.mjs (full(): the page's data) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { cases, boot, html, read, panel, deliver, full, queueCards, next, settle, bcard, column, inCol, dragTo, clone, record, act, note, OPEN, P, T0, iso } from './dashboard-view.helpers.mjs';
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

// Bug it catches (#4976): a no live benefit issue listed in both open.held (standing) and skipped (rule) could not be
// dragged or released from the Board, showed "cannot queue"/"prevents queuing" refusal text, did not move to Up Next
// when control.released gained it, and its Undo added an owner hold instead of sending guarded release --undo; an issue
// held by the configured awaiting-deploy label (which upnext() skips before assigning a rule) stays label-held.
test('Board: a no live benefit issue releases by drag, Inspector and guarded Undo, and a label hold stays label-held', async () => {
  const d = full(), data = d.panels.board.data, open = clone(OPEN);
  open.held = [
    { issue: 4879, title: 'Benefit only', url: `${P}/4879`, reasons: [{ kind: 'standing', rule: 'no live benefit' }] },
    { issue: 4880, title: 'Label held', url: `${P}/4880`, reasons: [{ kind: 'label', label: 'awaiting-deploy' }] },
  ];
  open.issues = open.held.map(({ issue, title, url }) => ({ issue, title, url, labels: [] }));
  data.open = open;
  data.queue = [{ issue: 20, title: 'Ready', url: `${P}/20` }];
  data.held = [];
  data.waits = [];
  data.skipped = [
    { issue: 4879, title: 'Benefit only', url: `${P}/4879`, rule: 'no live benefit' },
  ];
  data.control.held = [];
  data.control.released = {};
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  assert.doesNotMatch(shown(w, 'board').textContent, /cannot queue it from the Board|prevents queuing from the Board/);
  // Label-held issue: keeps the label hold named, offers Remove the label, and drag refuses with the label message.
  bcard(w, 4880).click();
  const insp80 = shown(w, 'board').querySelector('.board-inspector[data-issue="4880"]');
  assert.match(insp80.textContent, /Held by a label: awaiting-deploy/);
  assert.doesNotMatch(insp80.textContent, /No live benefit is stated/);
  assert.ok(act(insp80, 'unlabel'));
  assert.equal(act(insp80, 'release'), null);
  dragTo(w, bcard(w, 4880), bcard(w, 20));
  assert.match(note(w), /A label holds #4880 \(awaiting-deploy\)/);
  assert.equal(w.posts.filter((p) => p.url === 'control').length, 0);
  // Benefit only: Inspector shows the requested text, Release hold and Start now, with no refusal text.
  bcard(w, 4879).click();
  const insp79 = shown(w, 'board').querySelector('.board-inspector[data-issue="4879"]');
  assert.match(insp79.textContent, /No live benefit is stated\. Release it to build it anyway\./);
  assert.doesNotMatch(insp79.textContent, /cannot queue|prevents queuing/);
  assert.ok(act(insp79, 'release'));
  assert.ok(act(insp79, 'now'));
  const savedReply = (line, rec, atMs) => ({
    ok: true, status: 200,
    headers: { get: (k) => (k.toLowerCase() === 'x-answered-at' ? String(Math.ceil(atMs / 1000)) : null) },
    text: () => Promise.resolve(`${line}\n${JSON.stringify({ ...d.panels.board.data.control, ...rec })}`),
  });
  // Dragging #4879 to Up Next sends order + release --benefit, captures --at from the saved line (not the unlocked
  // trailing JSON record), and moves it out of Held Back.
  const relAt = iso(T0 + 1000), newerAt = iso(T0 + 9000);
  w.reply = savedReply(`conveyor: control release --at ${relAt} 4879: saved`, { held: [], released: { 4879: newerAt } }, T0 + 1000);
  dragTo(w, bcard(w, 4879), column(w, 'queue'));
  await settle(); await settle();
  const sent = w.posts.filter((p) => p.url === 'control').map((p) => p.body);
  assert.deepEqual(sent.map((b) => [b.action, b.args]), [['release', ['--benefit', '4879']]]);
  assert.ok(inCol(w, 'queue').includes(4879), 'released benefit issue moves to Up Next');
  assert.equal(inCol(w, 'held').includes(4879), false);
  // Undo sends guarded release --undo <relAt> 4879 (using the saved line, not newerAt from the trailing record).
  w.reply = record({ held: [], released: {} }, T0 + 2000);
  shown(w, 'board').querySelector('.board-note [data-act="undo"], .board-note button').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [['release', ['--benefit', '4879']], ['release', ['--undo', relAt, '4879']]]);
  assert.ok(inCol(w, 'held').includes(4879), 'Undo moves the issue back to Held Back');
  assert.doesNotMatch(bcard(w, 4879).textContent, /Held by you/);
  // F1: a release reply whose saved line omits --at refuses to capture a timestamp from the trailing JSON record.
  w.posts.length = 0;
  w.reply = savedReply('conveyor: control release 4879: saved', { held: [], released: { 4879: newerAt } }, T0 + 2500);
  act(shown(w, 'board').querySelector('.board-inspector[data-issue="4879"]'), 'release').click();
  await settle(); await settle();
  shown(w, 'board').querySelector('.board-note [data-act="undo"], .board-note button').click();
  await settle(); await settle();
  assert.match(note(w), /Undo has no release time for #4879/);
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [['release', ['--benefit', '4879']]]);
  const freshSnap = (base, ms) => { const s = clone(base); s.panels.board.data.readAt = iso(ms); return s; };
  // One-click Start now in Inspector sends control now in one click; Undo sends guarded now --undo <at> 4879 and F7:
  // does not report that --undo will start.
  next(w, freshSnap(d, T0 + 3000));
  w.posts.length = 0;
  const nowAt = iso(T0 + 3000);
  w.reply = savedReply(`conveyor: control now --at ${nowAt} 4879: saved`, { held: [], now: [4879], nowSince: { 4879: nowAt }, nowAt: { 4879: 1 }, released: { 4879: newerAt } }, T0 + 3000);
  act(shown(w, 'board').querySelector('.board-inspector[data-issue="4879"]'), 'now').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [['now', ['4879']]]);
  w.reply = record({ held: [], now: [], nowSince: {}, nowAt: {}, released: {} }, T0 + 4000);
  shown(w, 'board').querySelector('.board-note [data-act="undo"], .board-note button').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [['now', ['4879']], ['now', ['--undo', nowAt, '4879']]]);
  assert.doesNotMatch(note(w), /--undo|starts at the first pick/);
  assert.ok(inCol(w, 'held').includes(4879), 'Start now Undo moves the issue back to Held Back');
  assert.doesNotMatch(bcard(w, 4879).textContent, /Held by you/);
  // F5: dragging unpinned benefit-held #4879 before unpinned queued #20 pins #19 and #4879 and releases; Undo un-releases then unpins both.
  const f5D = freshSnap(d, T0 + 4100);
  f5D.panels.board.data.queue = [{ issue: 19, title: 'First', url: `${P}/19` }, { issue: 20, title: 'Ready', url: `${P}/20` }];
  next(w, f5D);
  w.posts.length = 0;
  const dragAt = iso(T0 + 4500);
  const replies = [
    record({ held: [], order: [19, 4879], released: {} }, T0 + 4400),
    savedReply(`conveyor: control release --at ${dragAt} 4879: saved`, { held: [], order: [19, 4879], released: { 4879: dragAt } }, T0 + 4500),
    record({ held: [], order: [19, 4879], released: {} }, T0 + 4600),
    record({ held: [], order: [], released: {} }, T0 + 4700),
  ];
  Object.defineProperty(w, 'reply', { configurable: true, get: () => replies.shift() });
  dragTo(w, bcard(w, 4879), bcard(w, 20));
  await settle(); await settle(); await settle();
  shown(w, 'board').querySelector('.board-note [data-act="undo"], .board-note button').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [
    ['order', ['--was', '[]', '19', '4879']],
    ['release', ['--benefit', '4879']],
    ['release', ['--undo', dragAt, '4879']],
    ['unpin', ['--was', '["19","4879"]', '19', '4879']],
  ]);
  // Multiple selection with only #4879 sends now --batch in one click and reads --at from results[].reason even after a warning line (E1).
  const selD = freshSnap(d, T0 + 4800);
  selD.panels.board.data.open.held.push({ issue: 4881, title: 'Benefit two', url: `${P}/4881`, reasons: [{ kind: 'standing', rule: 'no live benefit' }] });
  selD.panels.board.data.open.issues.push({ issue: 4881, title: 'Benefit two', url: `${P}/4881`, labels: [] });
  selD.panels.board.data.skipped.push({ issue: 4881, title: 'Benefit two', url: `${P}/4881`, rule: 'no live benefit' });
  next(w, selD);
  w.posts.length = 0;
  bcard(w, 4879).querySelector('.sel-box').click();
  const selAt = iso(T0 + 5000), relAt1 = iso(T0 + 7000), relAt2 = iso(T0 + 8000), relAt3 = iso(T0 + 9000);
  const batchReplies = [
    {
      ok: true, status: 200,
      headers: { get: (k) => (k.toLowerCase() === 'x-answered-at' ? selAt : null) },
      text: () => Promise.resolve(JSON.stringify({
        record: { ...selD.panels.board.data.control, held: [], now: [4879], nowSince: { 4879: selAt }, nowAt: { 4879: 2 }, released: { 4879: newerAt } },
        results: [{ id: '4879', state: 'accepted', reason: `conveyor: #4879: edit history has more than 100 versions\nconveyor: control now --at ${selAt} 4879: saved` }],
      })),
    },
    record({ held: [], now: [], nowSince: {}, nowAt: {}, released: {} }, T0 + 6000),
    savedReply(`conveyor: control release --at ${relAt1} 4879: saved`, { held: [], released: { 4879: relAt1 } }, T0 + 7000),
    savedReply(`conveyor: control release --at ${relAt2} 4881: saved`, { held: [], released: { 4879: relAt1, 4881: relAt2 } }, T0 + 8000),
    record({ held: [], released: { 4881: relAt2 } }, T0 + 8200),
    record({ held: [], released: {} }, T0 + 8400),
    savedReply('conveyor: control release 4879: saved', { held: [], released: { 4879: relAt1 } }, T0 + 8800),
    savedReply(`conveyor: control release --at ${relAt3} 4881: saved`, { held: [], released: { 4879: relAt1, 4881: relAt3 } }, T0 + 9000),
    record({ held: [], released: { 4879: relAt1 } }, T0 + 9200),
  ];
  Object.defineProperty(w, 'reply', { configurable: true, get: () => batchReplies.shift() });
  shown(w, 'board').querySelector('.board-selbar [data-act="sel-now"]').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [['now', ['--batch', '4879']]]);
  shown(w, 'board').querySelector('.board-note [data-act="undo"], .board-note button').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [['now', ['--batch', '4879']], ['now', ['--undo', selAt, '4879']]]);
  assert.ok(inCol(w, 'held').includes(4879), 'selection Start now Undo moves the issue back to Held Back');
  assert.doesNotMatch(bcard(w, 4879).textContent, /Held by you/);
  // F4/E5: Queue from multiple selection of two benefit-only issues sends release --benefit for each; distinct timestamps yield two Undo requests.
  w.posts.length = 0;
  bcard(w, 4879).querySelector('.sel-box').click();
  bcard(w, 4881).querySelector('.sel-box').click();
  shown(w, 'board').querySelector('.board-selbar [data-act="sel-release"]').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [
    ['release', ['--benefit', '4879']],
    ['release', ['--benefit', '4881']],
  ]);
  shown(w, 'board').querySelector('.board-note [data-act="undo"], .board-note button').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [
    ['release', ['--benefit', '4879']],
    ['release', ['--benefit', '4881']],
    ['release', ['--undo', relAt1, '4879']],
    ['release', ['--undo', relAt2, '4881']],
  ]);
  // E2: when the first selected issue returns no --at (already released elsewhere), Undo still covers the second.
  w.posts.length = 0;
  bcard(w, 4879).querySelector('.sel-box').click();
  bcard(w, 4881).querySelector('.sel-box').click();
  shown(w, 'board').querySelector('.board-selbar [data-act="sel-release"]').click();
  await settle(); await settle(); await settle();
  assert.match(note(w), /Undo covers #4881\./);
  shown(w, 'board').querySelector('.board-note [data-act="undo"], .board-note button').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [
    ['release', ['--benefit', '4879']],
    ['release', ['--benefit', '4881']],
    ['release', ['--undo', relAt3, '4881']],
  ]);
  // E1/E5/E6: valid card ids (dashboard_server_base.py CARD) and a host stub that enforces --was like core.py:was().
  const pinA = 'c20270102T090001-repo-0', pinB = 'c20270102T090002-repo-0';
  let hostOrder = [pinA, pinB], hostAt = T0 + 11000;
  const hostReply = () => {
    const req = w.posts[w.posts.length - 1].body, args = req.args;
    const hasWas = args[0] === '--was', rest = hasWas ? args.slice(2) : args;
    if (hasWas && JSON.stringify(hostOrder) !== args[1]) {
      return { ok: false, status: 409, text: () => Promise.resolve(`conveyor: control ${req.action}: the pins changed since this order was worked out; nothing changed`) };
    }
    hostOrder = req.action === 'unpin' ? hostOrder.filter((n) => !rest.includes(n)) : rest;
    hostAt += 1000;
    return record({ held: [], order: [...hostOrder], released: {} }, hostAt);
  };
  Object.defineProperty(w, 'reply', { configurable: true, get: hostReply });
  // E1/E6: Move down on pinned card A sends expected order [pinB, pinA] on Undo after tab B unpins B; host refuses and keeps [pinA].
  const pinD = freshSnap(d, T0 + 11000);
  pinD.panels.board.data.cards = [
    { card: pinA, kind: 'followup', cardKind: 'followup', title: 'Pin A', held: false },
    { card: pinB, kind: 'followup', cardKind: 'followup', title: 'Pin B', held: false },
  ];
  pinD.panels.board.data.control.order = [...hostOrder];
  next(w, pinD);
  w.posts.length = 0;
  shown(w, 'board').querySelector(`.board-pin[data-card="${pinA}"] [data-act="pin-down"]`).click();
  await settle();
  hostOrder = [pinA];
  const afterB = freshSnap(pinD, T0 + 13000);
  afterB.panels.board.data.control.order = [...hostOrder];
  next(w, afterB);
  shown(w, 'board').querySelector('.board-note [data-act="undo"], .board-note button').click();
  await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [
    ['order', ['--was', JSON.stringify([pinA, pinB]), pinB, pinA]],
    ['order', ['--was', JSON.stringify([pinB, pinA]), pinA, pinB]],
  ]);
  assert.deepEqual(hostOrder, [pinA]);
  assert.match(note(w), /Not done:.*the pins changed/);
  // E1/E6: Unpin on pinned card A sends --was; after tab B unpins B, Undo sends expected [pinB], host refuses and keeps [].
  hostOrder = [pinA, pinB];
  const unpinD = freshSnap(pinD, T0 + 15000);
  unpinD.panels.board.data.control.order = [...hostOrder];
  next(w, unpinD);
  w.posts.length = 0;
  shown(w, 'board').querySelector(`.board-pin[data-card="${pinA}"] [data-act="unpin"]`).click();
  await settle();
  hostOrder = [];
  const afterUnpinB = freshSnap(unpinD, T0 + 17000);
  afterUnpinB.panels.board.data.control.order = [...hostOrder];
  next(w, afterUnpinB);
  shown(w, 'board').querySelector('.board-note [data-act="undo"], .board-note button').click();
  await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [
    ['unpin', ['--was', JSON.stringify([pinA, pinB]), pinA]],
    ['order', ['--was', JSON.stringify([pinB]), pinA, pinB]],
  ]);
  assert.deepEqual(hostOrder, []);
  assert.match(note(w), /Not done:.*the pins changed/);
  // E5: Unpin on a stale snapshot (tab B already removed pinB on the host) is refused with --was and offers no Undo.
  hostOrder = [pinB];
  const staleUnpinD = freshSnap(pinD, T0 + 19000);
  staleUnpinD.panels.board.data.control.order = [pinB];
  next(w, staleUnpinD);
  hostOrder = [];
  w.posts.length = 0;
  shown(w, 'board').querySelector(`.board-pin[data-card="${pinB}"] [data-act="unpin"]`).click();
  await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.args]), [
    ['unpin', ['--was', JSON.stringify([pinB]), pinB]],
  ]);
  assert.deepEqual(hostOrder, []);
  assert.match(note(w), /Not done:.*the pins changed/);
  assert.equal(shown(w, 'board').querySelector('.board-note [data-act="undo"], .board-note button'), null);
});
