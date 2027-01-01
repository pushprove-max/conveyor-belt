// SPDX-License-Identifier: Apache-2.0
// A Board card's open Depends on… form through a refresh (parts/board-cards.js depForm, drawn in place by
// parts/board-rows.js and ctx.renew in parts/app-parts.js), and parts/board-rows.js glide() batching geometry reads
// before style writes across one layout barrier while keeping card movement, focus, selection and refresh state.
import assert from 'node:assert/strict';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';
import { bcard, panel, expand, deliver, next, advance, full, clone, cases, settle, produced, P } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// Bug it catches: the form's list of the other open issues carries their titles, so a renamed issue changed the form
// and renew put the whole form in anew: a new field, with the caret moved to the end of the text being typed.
test('an open Depends on… keeps its field, text and caret when another open issue is renamed', () => {
  const w = v2({ query: '?tab=overview&view=board' }), data = full(), iss = (issue, title) => ({ issue, title, url: `${P}/${issue}`, dependsOn: [] });
  data.panels.board.data.open = { count: 3, split: { queued: 3, you: 0, labelOrRule: 0, landed: 0, belt: 0 }, held: [],
    issues: [iss(20, 'Next up'), iss(21, 'Later'), iss(22, 'Last')] };
  expand(w, 'board');
  deliver(w, data);
  bcard(w, 20).click();
  const card = () => panel(w, 'board').querySelector('.board-inspector[data-issue="20"]');
  card().querySelector('[data-act="depends"]').click();
  const f = card().querySelector('[data-act="dep-input"]');
  f.focus(); f.value = '21, 22'; f.dispatchEvent(new w.Event('input', { bubbles: true })); f.setSelectionRange(3, 3);
  const renamed = clone(data);
  renamed.panels.board.data.open.issues[1].title = 'Later, renamed';
  next(w, renamed);
  const g = card().querySelector('[data-act="dep-input"]');
  assert.ok(g === f, 'the field is the node it was');
  assert.equal(w.document.activeElement, g);
  assert.deepEqual([g.value, g.selectionStart], ['21, 22', 3], 'the text and the caret stay');
  assert.deepEqual(Array.from(card().querySelectorAll('datalist option'), (o) => o.label), ['#21 Later, renamed', '#22 Last'], 'the list shows the new title');
});

// Bug it catches: glide() scanned col.querySelectorAll('.bcard') for every moving card and interleaved
// getBoundingClientRect() reads with style.transition/transform writes and per-card offsetWidth forced layouts.
test('glide() batches all card geometry reads before any style writes across one layout barrier with no sibling scans', () => {
  const w = v2({ query: '?tab=overview&view=board', rects: true }), data = full();
  expand(w, 'board');
  deliver(w, data);
  const body = panel(w, 'board').querySelector('.panel-body');
  const ops = [];
  let siblingScans = 0;

  const origQsa = w.Element.prototype.querySelectorAll;
  w.Element.prototype.querySelectorAll = function (sel) {
    if (sel === '.bcard' && this.classList && this.classList.contains('board-col')) siblingScans += 1;
    return origQsa.call(this, sel);
  };
  const origRect = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    if (this.classList && this.classList.contains('bcard') && body.contains(this)) ops.push({ kind: 'rect', issue: this.dataset.issue });
    return origRect.call(this);
  };
  const origOffset = Object.getOwnPropertyDescriptor(w.HTMLElement.prototype, 'offsetWidth');
  Object.defineProperty(w.HTMLElement.prototype, 'offsetWidth', {
    configurable: true,
    get() {
      if (this === body || body.contains(this)) ops.push({ kind: 'layout', tag: this.tagName });
      return origOffset.get.call(this);
    },
  });
  const styleOwner = new WeakMap();
  const watchStyle = (el) => styleOwner.set(el.style, el);
  body.querySelectorAll('.bcard').forEach(watchStyle);
  const styleProto = Object.getPrototypeOf(body.style);
  for (const prop of ['transition', 'transform']) {
    const desc = Object.getOwnPropertyDescriptor(styleProto, prop);
    Object.defineProperty(styleProto, prop, {
      configurable: true,
      get() { return desc.get.call(this); },
      set(v) {
        const el = styleOwner.get(this);
        if (el) ops.push({ kind: prop, issue: el.dataset.issue, value: v });
        return desc.set.call(this, v);
      },
    });
  }

  const origAdd = w.DOMTokenList.prototype.add;
  w.DOMTokenList.prototype.add = function (...tokens) {
    if (tokens.includes('enter')) {
      const el = Array.from(origQsa.call(body, '.bcard')).find((c) => c.classList === this);
      if (el) ops.push({ kind: 'enter', issue: el.dataset.issue });
    }
    return origAdd.apply(this, tokens);
  };

  // Put new card #24 first so an unbatched loop would write its 'enter' class before reading the moved cards' rects.
  const reordered = clone(data);
  const [c20, c21, c22] = reordered.panels.board.data.queue;
  const c24 = { repo: 'sample', card: null, issue: 24, title: 'Added card', url: `${P}/24`, priority: 'P2', followup: false, retried: false };
  reordered.panels.board.data.queue = [c24, c22, c20, c21];
  next(w, reordered);

  assert.equal(siblingScans, 0, 'places() computes card indexes in one pass without per-card col.querySelectorAll(".bcard")');
  const firstWrite = ops.findIndex((o) => o.kind === 'enter' || o.kind === 'transition' || o.kind === 'transform');
  const lastWrite = ops.findLastIndex((o) => o.kind === 'transition' || o.kind === 'transform');
  assert.ok(firstWrite > 0 && lastWrite > firstWrite, 'both geometry reads and style writes ran');
  const duringGlide = ops.slice(firstWrite, lastWrite + 1);
  assert.equal(duringGlide.some((o) => o.kind === 'rect'), false, 'no getBoundingClientRect runs after the first class/style write of glide()');
  assert.deepEqual(
    ops.slice(firstWrite - 3, firstWrite),
    [{ kind: 'rect', issue: '22' }, { kind: 'rect', issue: '20' }, { kind: 'rect', issue: '21' }],
    'all three moved cards read getBoundingClientRect in one batch before the first write',
  );
  assert.deepEqual(ops[firstWrite], { kind: 'enter', issue: '24' }, 'newly added card gets its enter class after all geometry reads');

  const layouts = duringGlide.map((o, i) => (o.kind === 'layout' ? firstWrite + i : -1)).filter((i) => i >= 0);
  assert.equal(layouts.length, 1, `exactly one layout barrier runs for all three moved cards: ${layouts.length}`);
  const barrier = layouts[0];
  const beforeBarrier = ops.slice(firstWrite, barrier);
  const afterBarrier = ops.slice(barrier + 1, lastWrite + 1);
  assert.deepEqual(
    beforeBarrier.filter((o) => o.kind === 'transform').map((o) => [o.issue, o.value]),
    [['22', 'translate(0px, 100px)'], ['20', 'translate(0px, -200px)'], ['21', 'translate(0px, -200px)']],
    'all start transforms are written before the single layout barrier',
  );
  assert.deepEqual(
    afterBarrier.filter((o) => o.kind === 'transform').map((o) => [o.issue, o.value]),
    [['22', ''], ['20', ''], ['21', '']],
    'all glide-to-rest transforms are written after the single layout barrier',
  );
  assert.equal(ops.some((o) => (o.kind === 'transition' || o.kind === 'transform') && o.issue === '76'), false, 'unmoved card in Held gets no style write');
  for (const issue of ['22', '20', '21']) {
    const c = body.querySelector(`.bcard[data-issue="${issue}"]`);
    assert.match(c.style.transition, /^transform 260ms /, `moved card #${issue} has its glide transition`);
  }

  // Rapid second reorder before the first timeout fires: the older timeout must not clear the newer glide's transition.
  advance(w, 100);
  const second = clone(reordered);
  second.panels.board.data.queue = [c20, c22, c21, c24];
  next(w, second);
  advance(w, 180);
  assert.match(body.querySelector('.bcard[data-issue="20"]').style.transition, /^transform 260ms /, 'stale timeout from first glide does not clear the newer glide transition');
  advance(w, 100);
  for (const issue of ['20', '22', '21']) {
    assert.equal(body.querySelector(`.bcard[data-issue="${issue}"]`).style.transition, '', `transition clears after MOTION_MS + 20 for #${issue}`);
  }
});

// Bug it catches: batching glide() or precomputing card places breaks card DOM order, keyboard focus, row
// checkboxes/bar, open Held folds, or scroll position across live queue reorders.
test('live queue reorders keep card movement, focus, selection, open folds and scroll position', () => {
  const w = v2({ query: '?tab=overview&view=board', rects: true }), data = full();
  expand(w, 'board');
  deliver(w, data);
  const p = panel(w, 'board'), body = p.querySelector('.panel-body');
  const queueIds = () => Array.from(body.querySelectorAll('.board-col[data-col="queue"] .bcard'), (c) => c.dataset.issue);
  assert.deepEqual(queueIds(), ['20', '21', '22']);

  const heldFold = body.querySelector('.board-col[data-col="held"] details.board-group');
  assert.equal(heldFold.open, true, 'Held group starts open');
  const card20 = body.querySelector('.bcard[data-issue="20"]');
  card20.focus();
  body.scrollTop = 120;

  // Reorder queue and move #76 from Held into Queue while keeping another Held card so the fold remains.
  const first = clone(data);
  const [c20, c21, c22] = first.panels.board.data.queue;
  const c76 = first.panels.board.data.held[0];
  first.panels.board.data.control.held = [77];
  first.panels.board.data.held = [{ repo: 'sample', card: null, issue: 77, title: 'Still held', url: `${P}/77` }];
  first.panels.board.data.queue = [c22, c20, c21, c76];
  next(w, first);

  assert.deepEqual(queueIds(), ['22', '20', '21', '76'], 'Queue reflects reordered and moved cards');
  assert.equal(body.querySelector('.bcard[data-issue="20"]'), card20, 'reordered card keeps its DOM node');
  assert.equal(w.document.activeElement, card20, 'keyboard focus stays on the moved card');
  assert.equal(body.querySelector('.board-col[data-col="held"] details.board-group').open, true, 'open Held fold stays open');
  assert.equal(body.scrollTop, 120, 'scroll position stays unchanged');
  advance(w, 280);

  // Check #20 and #22 using the always-on checkboxes, focus #20's checkbox, and reorder again.
  body.querySelector('.bcard[data-issue="20"] [data-act="select-row"]').click();
  body.querySelector('.bcard[data-issue="22"] [data-act="select-row"]').click();
  const box20 = body.querySelector('.bcard[data-issue="20"] [data-act="select-row"]');
  box20.focus();

  const second = clone(first);
  second.panels.board.data.queue = [c21, c22, c20, c76];
  next(w, second);

  assert.deepEqual(queueIds(), ['21', '22', '20', '76'], 'Queue reflects second live reorder with rows checked');
  assert.equal(w.document.activeElement, body.querySelector('.bcard[data-issue="20"] [data-act="select-row"]'), 'focus stays on the selected card checkbox');
  assert.equal(body.querySelector('.bcard[data-issue="20"]').classList.contains('sel-on'), true, '#20 stays selected');
  assert.equal(body.querySelector('.bcard[data-issue="22"]').classList.contains('sel-on'), true, '#22 stays selected');
  assert.equal(body.querySelector('.bcard[data-issue="21"]').classList.contains('sel-on'), false, '#21 stays unselected');
  assert.match(w.document.querySelector('.board-selbar').textContent, /2 selected/, 'selection bar keeps the count');
  assert.equal(body.scrollTop, 120, 'scroll position stays unchanged across reorder with rows checked');
});

const twenty = Array.from({ length: 20 }, (_, i) => String(i + 101));
const twentyOne = [...twenty, '121'];

const check = async (w, input, addBtn, noteEl, label) => {
  w.posts.length = 0;
  input.value = twentyOne.join(', ');
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  addBtn.click();
  await settle();
  assert.equal(w.posts.length, 0, `${label}: 21 issues must not send a POST`);
  assert.match(noteEl().textContent, /At most 20 issues at once\./, `${label}: 21 issues must show limit message`);

  input.value = twenty.join(', ');
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  addBtn.click();
  await settle();
  assert.deepEqual(
    w.posts.map((p) => p.body),
    [{ action: 'depends', args: ['20', 'add', ...twenty], repo: 'sample' }],
    `${label}: 20 issues must send depends`,
  );
};

test('Rules removes a split wait using the two card IDs', async () => {
  const w = v2({ query: '?tab=overview' }), d = full();
  const card = 'c20261101T000002-sample-0', before = 'c20261101T000001-sample-0';
  d.panels.rules.data.cards = [{ card, kind: 'Split part of #7', title: 'Consumer', waitsFor: [before], dependsOn: [before] }];
  deliver(w, d);
  shown(w, 'rules-produce');
  produced(w).querySelector(`#rules-waits [data-card="${card}"] [data-act="dep-remove"]`).click();
  await settle();
  assert.deepEqual(w.posts[0].body, { action: 'depends', args: [card, 'remove', before], repo: 'sample' });
});

test('Rules waiting list names lint instead of losing the step of the card it waits on', () => {
  const w = v2({ query: '?tab=overview' }), d = full();
  d.panels.rules.data.beltSteps = [{ issue: 20, step: 'lint', landed: false }];
  deliver(w, d);
  shown(w, 'rules-produce');
  assert.match(produced(w).querySelector('#rules-waits [data-issue="24"]').textContent, /waits on #20 \(lint\)/);
});

// Bug it catches (F2): after moving DEPENDS_MAX to window.DASH_APP.DEPENDS_MAX, dropping or mis-wiring the shared
// value in panels/board.js would stop the Board card from accepting 20 depends issues or refusing 21.
test('Board card accepts 20 depends issues and refuses 21', async () => {
  const w = v2({ query: '?tab=overview&view=board' }), d = full();
  d.panels.board.data.open = {
    count: 1, split: { queued: 1, you: 0, labelOrRule: 0, landed: 0, belt: 0 }, held: [],
    issues: [{ issue: 20, title: 'Next up', url: `${P}/20`, dependsOn: [] }],
  };
  expand(w, 'board');
  deliver(w, d);
  const bCard = w.document.querySelector('#panel-board .board-inspector[data-issue="20"]');
  bCard.querySelector('[data-act="depends"]').click();
  await check(
    w,
    bCard.querySelector('[data-act="dep-input"]'),
    bCard.querySelector('[data-act="dep-add"]'),
    () => w.document.querySelector('#panel-board-body .board-note'),
    'Board card',
  );
});

// Bug it catches (F2): after moving DEPENDS_MAX to window.DASH_APP.DEPENDS_MAX, dropping or mis-wiring the shared
// value in panels/board.js would stop the Board selection bar from accepting 20 depends issues or refusing 21.
test('Board selection bar accepts 20 depends issues and refuses 21', async () => {
  const w = v2({ query: '?tab=overview&view=board' }), d = full();
  expand(w, 'board');
  deliver(w, d);
  w.document.querySelector('#panel-board .bcard[data-issue="20"] [data-act="select-row"]').click();
  w.document.querySelector('.board-selbar [data-act="sel-depends"]').click();
  await check(
    w,
    w.document.querySelector('.board-selbar [data-act="sel-dep-input"]'),
    w.document.querySelector('.board-selbar [data-act="sel-dep-add"]'),
    () => w.document.querySelector('#panel-board-body .board-note'),
    'Board selection bar',
  );
});

// Bug it catches (F2): after moving DEPENDS_MAX to window.DASH_APP.DEPENDS_MAX, dropping or mis-wiring the shared
// value in panels/rules.js would stop the Rules issue row from accepting 20 depends issues or refusing 21.
test('Rules issue row accepts 20 depends issues and refuses 21', async () => {
  const w = v2({ query: '?tab=overview' }), d = full();
  d.panels.rules.data.open.issues = [{ repo: 'sample', issue: 20, title: 'Next up', priority: 'P2', labels: [], created: '2026-11-01T00:00:00Z', dependsOn: [] }];
  d.panels.rules.data.waits = [{ repo: 'sample', issue: 20, title: 'Next up', waitsFor: [99] }];
  deliver(w, d);
  shown(w, 'rules-produce');
  await check(
    w,
    produced(w).querySelector('#rules-waits [data-issue="20"] [data-act="dep-input"]'),
    produced(w).querySelector('#rules-waits [data-issue="20"] [data-act="dep-add"]'),
    () => w.document.querySelector('#panel-rules-produce-body > .rules-note'),
    'Rules issue row',
  );
});
