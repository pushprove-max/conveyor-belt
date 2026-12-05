// SPDX-License-Identifier: Apache-2.0
// Queue on Control Tower v2's page (index.html): an open issue whose card landed and is not pushed (issue 875: its held
// reason is its landed card, notPushed) in Held & Queued, Umbrellas and All Open Issues; Held & Queued's held cards with
// no GitHub issue, card pins, Show the change and the issues built and waiting for a PROD deploy; and the one Pause of
// a project, the panels no destination draws and the setup's line on Rules only. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, deliver, full, withOpen, panel, expand, board, bcard, column, issuesP, OPEN, clone, settle, cases, css, cssAt, queueCards, read, factText } from './dashboard-view.helpers.mjs';
import { v2, CT, shown as reveal, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page at the Queue view given (Held & Queued by default), with the snapshot d.
function page(d, view = 'board') {
  const w = v2({ query: `?tab=overview&view=${view}` });
  deliver(w, d);
  return w;
}
// The sheets index.html loads, in its order, put in the page (jsdom applies no @media rule: this is the desktop width).
const SHEETS = [css, read('ct-shell.css')];
const styled = (w) => { for (const s of SHEETS) w.document.head.append(Object.assign(w.document.createElement('style'), { textContent: s })); };
// Whether el shows under the sheets: neither it nor a parent is hidden or display: none.
const shows = (w, el) => { for (let e = el; e; e = e.parentElement) if (e.hidden || w.getComputedStyle(e).display === 'none') return false; return true; };
const queueRows = (w) => Array.from(column(w, 'queue').querySelectorAll('.board-cards > li'), (x) => x.dataset.card || x.dataset.issue);

// --- A landed issue that is not pushed (issue 875) ---

const P = 'https://github.com/example/sample/issues';
const LANDED = { repo: 'sample', issue: 50, title: 'Landed one', url: `${P}/50`, priority: 'P2', labels: [],
  reasons: [{ kind: 'card', step: 'landed', card: 'c1-50', notPushed: true }] };

// Bug: with push off, the Board counted a landed, unpushed issue on the belt, so it looked like open work.
test('Held & Queued: a landed, unpushed issue is counted apart in the split and its card says Landed, not pushed', () => {
  const w = page(withOpen({ count: 10, split: { ...OPEN.split, landed: 1 }, held: clone(OPEN.held).concat([LANDED]) }));
  assert.equal(factText(board(w).querySelector('[data-figure="split"]')),
    '10 open3 queued1 held by you3 held by a label or skipped by a rule1 landed, not pushed2 on the belt');
  assert.deepEqual(Array.from(bcard(w, 50).querySelectorAll('.chip[data-reason]'), (c) => c.textContent), ['Landed, not pushed']);
});

// Bug: an empty queue said "Holds keep N issues back" with the landed, unpushed issue counted among them, though
// nothing holds it back: it is done and waits only for the push. The Queue panel's count is the collector's
// (dashboard-cards.test.sh).
test('Held & Queued: an empty queue does not count a landed, unpushed issue among those holds keep back', () => {
  const d = withOpen({ held: clone(OPEN.held).concat([LANDED]) });
  Object.assign(d.panels.board.data, { queue: [], waits: [] });
  const w = page(d);
  const held = Array.from(board(w).querySelectorAll('.board-col[data-col="held"] .bcard'), (c) => Number(c.dataset.issue));
  assert.ok(held.includes(50), 'Held shows the landed, unpushed issue with its chip');
  assert.equal(board(w).querySelector('.board-queue-empty').textContent, `Nothing queued. Holds keep ${held.length - 1} issues back: see Held.`);
});

// Bug: a part that landed on an earlier day and is not pushed was counted done in its parent's row, but listed there
// as waiting: Landed today no longer had it, and the row did not look at Held.
test('Umbrellas: a parent row shows a part that landed on an earlier day and is not pushed as landed', () => {
  const d = withOpen({ held: clone(OPEN.held).concat([LANDED]),
    umbrellas: [{ repo: 'sample', issue: 60, title: 'Big work', url: `${P}/60`, parts: ['#50', '#61'], done: 1, all: 2, inFlight: [], closed: [] }] });
  const w = page(d, 'umbrellas');
  const det = board(w).querySelector('.board-parents details.board-parent[data-issue="60"]');
  det.open = true;
  assert.deepEqual(Array.from(det.querySelectorAll('.board-part'), (li) => [li.dataset.part, li.dataset.state]), [['#50', 'landed'], ['#61', 'waiting']]);
});

// Bug: the Rules tab's open issues showed a landed, unpushed issue as Skipped by a rule, so it looked like open work.
test('All Open Issues: a landed, unpushed issue is Landed, not pushed among the open issues, not Skipped by a rule', () => {
  const d = full(), r = d.panels.rules.data;
  r.open.held = r.open.held.concat([LANDED]);
  r.open.issues = [{ repo: 'sample', issue: 50, title: 'Landed one', priority: 'P2', labels: [], created: '2026-11-01T00:00:00Z' }];
  const w = page(d, 'issues');
  const row = issuesP(w).querySelector('[data-issue="50"]');
  assert.ok(row, 'the open issues list #50');
  assert.match(row.textContent, /Landed, not pushed/);
  assert.doesNotMatch(row.textContent, /Skipped by a rule/);
});

// --- Held & Queued: held cards with no issue, card pins, Show the change, built and waiting ---

// The held cards with no GitHub issue were listed in Held by you or a label alone; with that panel gone they are a
// group of the Held column. Bug it catches: a held card with no issue shown nowhere, or a card not held shown as held.
test('Held & Queued: a held card with no GitHub issue shows in the Held column, in its own group', () => {
  const d = withOpen();
  d.panels.board.data.cards = [
    { card: 'c20261101T000000-sample-0', kind: 'Review follow-up of #12', title: '[P2] `pick()` takes a held card', priority: 'P2', held: true, waitsFor: [], rule: null },
    { card: 'c20261101T000001-sample-0', kind: 'Docs sweep', title: 'Docs sweep', priority: 'P3', held: false, waitsFor: [], rule: null },
  ];
  const w = page(d);
  const group = column(w, 'held').querySelector('.board-group[data-group="cards"]');
  assert.ok(group, 'the Held column has the group of held cards with no GitHub issue');
  assert.match(group.querySelector('summary').textContent, /^Held cards with no GitHub issue1$/);
  const rows = Array.from(group.querySelectorAll('[data-card]'), (x) => x.dataset.card);
  assert.deepEqual(rows, ['c20261101T000000-sample-0'], 'the held card alone, not the one waiting to be picked');
  const card = group.querySelector('[data-card]');
  assert.match(card.textContent, /Review follow-up of #12/, 'named by its kind');
  assert.deepEqual(Array.from(card.querySelectorAll('code'), (x) => x.textContent), ['pick()'], 'text in backticks is a code span');
  assert.doesNotMatch(card.textContent, /`/, 'no backtick shown');
  // A record with no held card draws no such group.
  const none = withOpen();
  none.panels.board.data.cards = [];
  assert.equal(column(page(none), 'held').querySelector('.board-group[data-group="cards"]'), null);
});

// Bug it catches: the group of held cards was added after the column's filter and count ran, so Held counted none of
// them and a search for another title still showed them; and the Board part had no repository address, so a file the
// title names drew as a code span with no link.
test('Held & Queued: a held card with no GitHub issue counts in Held, follows its filter, and links the file its title names', () => {
  const d = withOpen();
  d.panels.board.data.repoUrl = 'https://github.com/example/sample-project';
  d.panels.board.data.cards = [{ card: 'c20261101T000000-sample-0', kind: 'Review follow-up of #12', title: '[P2] conveyor/lib/pick.sh:20 takes a held card', priority: 'P2', held: true, waitsFor: [], rule: null }];
  const w = page(d);
  const held = () => column(w, 'held'), count = () => held().querySelector('.board-head .panel-count').textContent;
  const group = () => held().querySelector('.board-group[data-group="cards"]');
  const all = held().querySelectorAll('.bcard').length;
  assert.equal(count(), String(all), 'Held counts its issues and the held card');
  const link = group().querySelector('a[href*="conveyor/lib/pick.sh"]');
  assert.ok(link && link.href.startsWith('https://github.com/example/sample-project/'), `the file in the title links to it in the repository: ${group().innerHTML}`);
  const box = panel(w, 'board').querySelector('[data-filter="text"]');
  const type = (t) => { box.value = t; box.dispatchEvent(new w.Event('input')); };
  type('Split the PROD');
  assert.equal(group(), null, 'a search for another title hides the held card');
  assert.equal(count(), `1 of ${all}`, 'and the count says so');
  type('pick.sh');
  assert.deepEqual(Array.from(group().querySelectorAll('[data-card]'), (x) => x.dataset.card), ['c20261101T000000-sample-0'], 'a search for its title shows it');
  assert.equal(count(), `1 of ${all}`);
});

// Bug it catches: with the Rules panel's Pinned issues gone, a card id pinned by `control order` was text alone in the
// Queue: nothing on the Board moved or unpinned it.
test('Held & Queued: a pinned card with no GitHub issue has Move up, Move down and Unpin in the Queue', async () => {
  const d = withOpen();
  d.panels.board.data.control = { ...d.panels.board.data.control, order: [21, 'cA', 'cB'] };
  queueCards(d, ['cA', 'cB']);
  // #21 left the Queue (built or closed) but is still in the saved order: no row is drawn above the card ids.
  d.panels.board.data.queue = d.panels.board.data.queue.filter((x) => x.issue !== 21);
  const w = page(d);
  const pin = (id) => column(w, 'queue').querySelector(`.board-pin[data-card="${id}"]`);
  const acts = (id) => Array.from(pin(id).querySelectorAll('button'), (b) => b.dataset.act);
  assert.deepEqual(queueRows(w), ['cA', 'cB', '20', '22'], 'order [21, cA, cB], Queue [20, 22]: the card ids lead');
  assert.deepEqual([acts('cA'), acts('cB')], [['pin-down', 'unpin'], ['pin-up', 'unpin']], 'the first pin has no Move up, the last no Move down');
  // Bug it catches: the buttons in a board-moves div, which app.css hides above 700 px (jsdom applies no media query, so
  // this is the desktop width): a pinned card id had no control on desktop.
  styled(w);
  for (const id of ['cA', 'cB']) assert.notEqual(w.getComputedStyle(pin(id).querySelector('button').parentElement).display, 'none', `the buttons of pin ${id} show at desktop width`);
  for (const b of pin('cA').querySelectorAll('button')) assert.ok(shows(w, b), `${b.dataset.act} of pin cA shows at desktop width`);
  pin('cA').querySelector('[data-act="pin-down"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'order', args: ['--was', '["21","cA","cB"]', '21', 'cB', 'cA'], repo: 'sample' }], 'Move down swaps the two card ids; the issue keeps its place');
  pin('cB').querySelector('[data-act="unpin"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'unpin', args: ['cB'], repo: 'sample' }], 'Unpin takes that one id out of the order');
});

// Bug it catches: a kept pin's Move down used the issues of the draw that made its button, so after the filter went
// from #20 to #21 it swapped the card id with the hidden #20, not with #21 shown below it.
test('Held & Queued: Move down of a card pin after a filter change swaps it with the issue shown below it', async () => {
  const d = full();
  d.panels.board.data.control.order = ['cA', 20, 21];
  // The filter keeps a pin as it keeps an issue, by its title: this one matches both "20" and "21".
  queueCards(d, ['cA']).panels.board.data.cards[0].title = 'Card for 20 and 21';
  const w = page(d);
  const box = panel(w, 'board').querySelector('[data-filter="text"]');
  const type = (t) => { box.value = t; box.dispatchEvent(new w.Event('input')); };
  type('20');
  type('21');
  assert.deepEqual(queueRows(w), ['cA', '21'], 'order [cA, 20, 21], filter #20 then #21: the Queue rows');
  column(w, 'queue').querySelector('.board-pin[data-card="cA"] [data-act="pin-down"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'order', args: ['--was', '["cA","20","21"]', '21', '20', 'cA'], repo: 'sample' }], 'order [cA, 20, 21], filter #21: Move down of cA swaps it with #21');
});

// Bug it catches: a pinned issue that waits, drawn after the issues not pinned, made the Board drop the pinned issues
// from the lead, so with order [20, cA, 24] cA was drawn above #20 with no Move up.
test('Held & Queued: a pinned issue that waits leaves a card pin at its place after the ready pinned issue', async () => {
  const d = full();
  d.panels.board.data.control.order = [20, 'cA', 24];
  queueCards(d, ['cA']);
  d.panels.board.data.waits = [{ repo: 'sample', card: null, issue: 24, title: 'Second half', url: 'https://github.com/example/sample-project/issues/24', waitsFor: [20] }];
  const w = page(d);
  assert.deepEqual(queueRows(w), ['20', 'cA', '21', '22', '24'], 'order [20, cA, 24], #24 waits on #20: the Queue rows');
  const pin = column(w, 'queue').querySelector('.board-pin[data-card="cA"]');
  assert.deepEqual(Array.from(pin.querySelectorAll('button'), (b) => b.dataset.act), ['pin-up', 'unpin'], 'order [20, cA, 24]: cA moves up past #20, and no ready pin is below it');
  pin.querySelector('[data-act="pin-up"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'order', args: ['--was', '["20","cA","24"]', 'cA', '20', '24'], repo: 'sample' }], 'order [20, cA, 24]: Move up of cA swaps it with #20');
});

// Bug it catches: the card pins put the pinned issues back in the saved order, so Number, Descending with order
// [20, cA, 21, 22] showed #20, #21, #22.
test('Held & Queued: a sort keeps the pinned issues in its order when a card pin is pinned among them', () => {
  const d = full();
  d.panels.board.data.control.order = [20, 'cA', 21, 22];
  queueCards(d, ['cA']);
  const w = page(d);
  for (const [a, v] of [['bsort', 'number'], ['bdir', 'desc']]) {
    const s = panel(w, 'board').querySelector(`[data-act="${a}"]`);
    s.value = v;
    s.dispatchEvent(new w.Event('change'));
  }
  assert.deepEqual(queueRows(w), ['cA', '22', '21', '20'], 'order [20, cA, 21, 22], Number, Descending: the issues by number, the card id first');
  assert.deepEqual(Array.from(column(w, 'queue').querySelectorAll('.board-pin[data-card="cA"] button'), (b) => b.dataset.act), ['unpin'], 'sorted: cA has no card id or issue to move past');
});

// An issue held by you, edited by @someone after your yes.
function edited() {
  const d = withOpen();
  Object.assign(d.panels.board.data.open.held[0], { reasons: [{ kind: 'you', changed: 'someone' }], changed: { by: 'someone', before: 'Split it in two.', now: 'Split it in three.' } });
  return d;
}

// Bug it catches: with Held by you or a label gone, the Board dropped the text the owner said yes to beside the text
// now, so a card held again after an edit could only be read on GitHub, with nothing to compare.
test('Held & Queued: a card held again after an edit shows the text at your yes beside the text now', () => {
  const w = page(edited());
  const card = () => column(w, 'held').querySelector('.bcard[data-issue="76"]');
  assert.match(card().textContent, /Changed by @someone after your yes/);
  assert.equal(card().querySelector('.rules-change'), null, 'closed until asked for');
  // Bug it catches too: Show the change in the card's .board-moves, which app.css hides above phone width, so on
  // desktop the owner could queue the edited issue again without seeing the edit.
  styled(w);
  assert.ok(shows(w, card().querySelector('[data-act="show-change"]')), 'Show the change of held #76 (changed by @someone) shows at desktop width');
  card().querySelector('[data-act="show-change"]').click();
  // On v2 the change is the side-by-side diff: a pane title for each side, then each side's lines (data-side).
  const diff = card().querySelector('.rules-change .diff-split');
  const side = (s) => Array.from(diff.querySelectorAll(`.d-row[data-side="${s}"] .d-txt`), (r) => r.textContent).join('\n');
  const sides = Array.from(diff.querySelectorAll('.diff-pane-title'), (x, i) => [x.textContent, side(i ? 'right' : 'left')]);
  assert.deepEqual(sides, [['At your yes', 'Split it in two.'], ['Now (edited by @someone)', 'Split it in three.']]);
  assert.equal(card().querySelector('[data-act="show-change"]').textContent, 'Hide the change');
});

// Bug it catches: at 700 px Show the change's .rules-change grid (auto-fit, 16rem columns) still fit two columns, so
// "At your yes" and "Now" stayed side by side where the diff (.diff-split) stacks them, at 720 px or less.
test('Held & Queued: at 720 px or less, Show the change stacks the text at your yes over the text now', () => {
  // The proof's page: /index.html at 700 px, its Action Dock closed.
  const w = v2({ width: 700 });
  deliver(w, edited());
  // The dock opens at the start (the mockup's dockOpen): the proof closes it with its Close.
  w.document.getElementById('dock-close-btn').click();
  assert.equal(w.document.getElementById('action-dock').hidden, true, 'the Action Dock is closed');
  // jsdom applies no @media rule: the page gets the sheets index.html loads, in its order, each with every @media rule that
  // matches a 700 px window unwrapped (cssAt), as at 700 px: app.css folds the Held column there.
  for (const s of SHEETS) w.document.head.append(Object.assign(w.document.createElement('style'), { textContent: cssAt(700, s) }));
  // index.html opens on Live Floor, which hides Held & Queued: the owner goes there with its buttons, then opens the
  // Held column, folded at 700 px, with its Show.
  reveal(w, 'board');
  // Bug it catches too: a click on Held's Show with no check that it shows, so the check passed with the phone rule
  // that shows it (.board-fold, display: none on a wide window) gone, where no user can open Held at 700 px.
  const fold = column(w, 'held').querySelector('[data-act="fold-held"]');
  assert.ok(shows(w, fold), 'Held\'s Show shows at 700 px');
  fold.click();
  // Bug it catches too: the click on a Show the change the owner cannot see (Held & Queued hidden by the view in view,
  // or the Held column still folded), so the grid check passed on a diff no user can open at 700 px.
  const show = column(w, 'held').querySelector('.bcard[data-issue="76"] [data-act="show-change"]');
  assert.ok(shows(w, show), 'Show the change of held #76 shows at 700 px');
  show.click();
  // On index.html the change is the side-by-side diff (.diff-split, as the mockup draws it): its own grid stacks the sides.
  const box = column(w, 'held').querySelector('.bcard[data-issue="76"] .rules-change .diff-split');
  assert.ok(box, 'Show the change of held #76 is open');
  assert.equal(w.getComputedStyle(box).gridTemplateColumns, 'minmax(0px, 1fr)', 'one column at 700 px: At your yes over Now');
});

// Bug it catches: with the Queue panel gone, the issues built and waiting for a PROD deploy (never picked, so in no
// column) showed nowhere, nor how long each had waited.
test('Held & Queued: the issues built and waiting for a PROD deploy are a closed group under the Queue, each with its wait', () => {
  const d = withOpen();
  d.panels.board.data.awaitingDeploy = [{ repo: 'sample', issue: 802, title: 'Stack split', url: 'https://github.com/example/sample-project/issues/802', since: new Date(T0 - 7200000).toISOString() },
    { repo: 'sample', issue: 803, title: 'No time', url: 'https://github.com/example/sample-project/issues/803', since: null }];
  const w = page(d);
  const group = column(w, 'queue').querySelector('.board-built');
  assert.ok(group, 'the Queue column has the group');
  assert.equal(group.open, false, 'closed until opened');
  assert.equal(group.querySelector('summary').textContent, 'Built, waiting for your PROD deploy2');
  const rows = Array.from(group.querySelectorAll('[data-built]'), (x) => [x.dataset.built, /waiting/.test(x.textContent)]);
  assert.deepEqual(rows, [['802', true], ['803', false]], 'each issue, with how long it has waited when GitHub said');
});

// --- The page: one Pause, panels gone, the setup's line ---

// Bug it catches: the Queue panel or Held by you or a label still drawn, so the same issues show twice.
test('no destination draws the panel rules-held or the panel queue', () => {
  const w = page(full());
  for (const [dest] of CT.DESTS) {
    $(w, `#nav-${dest}`).click();
    assert.deepEqual([panel(w, 'rules-held'), panel(w, 'queue')], [null, null], `${dest}: no rules-held, no queue`);
  }
});

// One pause for a project, the one in the loop bar (Pause and stop). Bug it catches: a second Pause for the project
// (the one Projects and Foremen had) drawn on the page, so two controls paused one project.
test('the page holds one control with data-act="pause" for the project, in the loop bar', () => {
  const w = page(full(), 'board');
  reveal(w, 'board-loop');
  const pauses = () => Array.from(w.document.querySelectorAll('[data-act="pause"]'));
  assert.deepEqual(pauses().map((b) => b.closest('.panel').dataset.panel), ['board-loop'], 'On the Belt: the one Pause is in the loop bar');
  assert.equal(pauses()[0].textContent, 'Pause sample after current');
  reveal(w, 'machine');
  const machine = expand(w, 'machine');  // collapsed, it is not drawn until it opens
  assert.ok(machine.querySelector('.project[data-project="sample"]'), 'Projects and Foremen draws the project');
  assert.equal(machine.querySelector('[data-act="pause"], [data-act="resume"]'), null, 'Projects and Foremen has no Pause or Resume');
  // Rules holds each thing set once: a Pause of the project anywhere on it is a second control.
  $(w, '#nav-rules').click();
  assert.deepEqual(pauses(), [], 'Rules: no Pause of the project anywhere on the page');
});

// Bug it catches: Queue Forecast drawn with no forecast (an empty body), or still repeating its old name, What these
// rules produce, inside.
test('Queue Forecast draws its forecast and does not repeat its old name inside', () => {
  const w = page(full(), 'forecast');
  const body = expand(w, 'rules-produce').querySelector('.panel-body');
  assert.ok(body.querySelector('.rules-side'), `Queue Forecast draws its forecast: ${body.innerHTML.slice(0, 300)}`);
  assert.doesNotMatch(body.textContent, /What these rules produce/, 'Queue Forecast does not repeat its old name inside');
});

// The setup's line ("Conveyor is not set up for this repository yet.") is a thing set once: on Rules only. Bug it
// catches: the line drawn over Live Floor too.
test('the setup line: with onboarded null in the control record, Live Floor has none and Rules has it', () => {
  const d = full();
  d.panels.rules.data.control = { ...d.panels.rules.data.control, onboarded: null };
  const w = page(d, 'active');
  const line = () => w.document.getElementById('onboard-line');
  assert.ok(!line() || line().hidden, 'Live Floor: no setup line');
  $(w, '#nav-rules').click();
  assert.ok(line() && !line().hidden, 'Rules: the setup line');
  assert.match(line().textContent, /Conveyor is not set up for this repository yet/);
  $(w, '#nav-live').click();
  assert.ok(!line() || line().hidden, 'back on Live Floor the line is hidden again');
});
