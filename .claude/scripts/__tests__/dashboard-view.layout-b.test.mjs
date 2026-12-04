// SPDX-License-Identifier: Apache-2.0
// Redesign B, the owner's approved layout: Overview is the live page and Rules holds each thing set once. Overview's
// fourteen panels in their order, with their headings and the ones that start closed; Rules first draws Rules and
// Projects and Foremen; the panels Queue and Held by you or a label are gone, and a held card with no GitHub issue is in
// the Held column; the setup's line is on the Rules tab only. The tab bar and the keys are in
// dashboard-view.page-tabs.test.mjs. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, STORE, OVERVIEW_IDS, OVERVIEW_CLOSED, boot, deliver, full, withOpen, panel, expand, order, tabBtn, column, settle, cases, css, queueCards, read } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// The Overview's panels in the order of the owner's table, each with its heading: a short name, never a question.
const TABLE = [['board-loop', 'Pause and stop'], ['needs', 'Needs you'], ['health', 'Health'], ['belt', 'On the belt'], ['lanes', 'Lanes'],
  ['board', 'Held and queued issues'], ['rules-issues', 'All open issues'], ['board-push', 'Push and tests'], ['metrics', 'Metrics'], ['cost', 'Cost'],
  ['landed', 'Landed today'], ['release', 'Release'], ['declined', 'Declined findings'], ['rules-produce', 'Queue forecast']];
const title = (w, id) => panel(w, id).querySelector('.panel-title').textContent;
// Whether el shows at desktop width under app.css, loaded into the page (jsdom applies no @media rule, so the phone
// rules that show .board-moves are not applied).
const styled = (w) => { const st = w.document.createElement('style'); st.textContent = css; w.document.head.append(st); };
const shown = (w, el) => { for (let e = el; e; e = e.parentElement) if (e.hidden || w.getComputedStyle(e).display === 'none') return false; return true; };

// Bug it catches: a panel left on its old tab or in its old place, a heading still a question or a code name, or a
// panel the table marks closed drawn open (or one marked open drawn closed).
test('Overview: with a snapshot of one project, the 14 panels in the order of the table, with its headings, the 7 marked closed collapsed', () => {
  const w = boot();
  deliver(w, full());
  assert.deepEqual(TABLE.map(([id]) => id), OVERVIEW_IDS, 'the shared list is the table');
  assert.deepEqual(order(w), TABLE.map(([id]) => id), 'the panels in the order of the table');
  assert.deepEqual(TABLE.map(([id]) => [id, title(w, id)]), TABLE, 'each heading is the table\'s');
  const closed = OVERVIEW_IDS.filter((id) => panel(w, id).dataset.collapsed === 'true');
  assert.deepEqual(closed, OVERVIEW_CLOSED, 'the 7 panels marked closed have data-collapsed="true", and no other');
  assert.equal(closed.length, 7);
  // Queue forecast starts closed and a closed panel is not drawn: open it, or its empty body meets the check below.
  const body = expand(w, 'rules-produce').querySelector('.panel-body');
  assert.ok(body.querySelector('.rules-side'), 'Queue forecast, once opened, draws its forecast');
  assert.doesNotMatch(body.textContent, /What these rules produce/, 'Queue forecast does not repeat its old name inside');
});

// The kept layout's key has the suffix -2, so each browser starts once from the new defaults. Bug it catches: a layout
// kept before the change (Queue and Landed today in the order, Cost wide) still read, so the new order never showed.
test('Overview: a layout kept under the key of before is not read; a change is kept under the key with the suffix -2', () => {
  assert.equal(STORE, 'conveyor-board-layout-2');
  const old = JSON.stringify({ tabs: { overview: { order: ['cost', 'landed', 'needs'], sizes: { cost: 'wide' }, lengths: {}, collapsed: [], hidden: ['belt'] } } });
  const w = boot({ store: { 'conveyor-board-layout': old } });
  deliver(w, full());
  assert.deepEqual(order(w), OVERVIEW_IDS, 'the old key is not read: the new default order, Belt shown');
  assert.equal(panel(w, 'cost').dataset.size, 'small', 'and the default width');
  panel(w, 'cost').querySelector('.tool.collapse').click();
  const kept = JSON.parse(w.localStorage.getItem(STORE));
  assert.ok(kept && kept.tabs.overview.order.length === OVERVIEW_IDS.length, `the change is kept under ${STORE}`);
  assert.equal(w.localStorage.getItem('conveyor-board-layout'), old, 'the old key is left as it was');
});

// Bug it catches: Projects and Foremen left on Overview (or not next under the rules), or a heading that names the
// project. Presets comes above the rules (#1885), under All projects, the machine's panel that is first on the tab.
test('Rules: the tab draws All projects, then Presets, Rules and Projects and Foremen, with those headings', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, full());
  assert.deepEqual(order(w).slice(0, 4), ['machine-all', 'rules-presets', 'rules', 'machine']);
  assert.deepEqual([title(w, 'rules'), title(w, 'machine')], ['Rules', 'Projects and Foremen']);
  assert.equal(panel(w, 'machine').dataset.collapsed, 'true', 'Projects and Foremen starts closed');
});

// Bug it catches: the Queue panel or Held by you or a label still drawn, so the same issues show twice.
test('no tab draws the panel rules-held or the panel queue', () => {
  const w = boot();
  deliver(w, full());
  for (const t of ['overview', 'belt3d', 'rules', 'tests', 'selfheals', 'bench']) {
    tabBtn(w, t).click();
    assert.deepEqual([panel(w, 'rules-held'), panel(w, 'queue')], [null, null], `${t}: no rules-held, no queue`);
  }
});

// Redesign B: one pause for a project, the one in Pause and stop. Bug it catches: a second Pause for the project (the
// one Projects and Foremen had) drawn on either page, so two controls paused one project.
test('the page holds one control with data-act="pause" for the project, in Pause and stop', () => {
  const w = boot();
  deliver(w, full());
  const pauses = () => Array.from(w.document.querySelectorAll('[data-act="pause"]'));
  assert.deepEqual(pauses().map((b) => b.closest('.panel').dataset.panel), ['board-loop'], 'Overview: the one Pause is in Pause and stop');
  assert.equal(pauses()[0].textContent, 'Pause sample after current');
  tabBtn(w, 'rules').click();
  const machine = expand(w, 'machine');  // collapsed, it is not drawn until it opens
  assert.ok(machine.querySelector('.project[data-project="sample"]'), 'Projects and Foremen draws the project');
  assert.equal(machine.querySelector('[data-act="pause"], [data-act="resume"]'), null, 'Projects and Foremen has no Pause or Resume');
  assert.deepEqual(pauses(), [], 'Rules: no Pause of the project anywhere on the tab');
});

// The held cards with no GitHub issue were listed in Held by you or a label alone; with that panel gone they are a
// group of the Held column. Bug it catches: a held card with no issue shown nowhere, or a card not held shown as held.
test('Held and queued issues: a held card with no GitHub issue shows in the Held column, in its own group', () => {
  const d = withOpen();
  d.panels.board.data.cards = [
    { card: 'c20261101T000000-sample-0', kind: 'Review follow-up of #12', title: '[P2] `pick()` takes a held card', priority: 'P2', held: true, waitsFor: [], rule: null },
    { card: 'c20261101T000001-sample-0', kind: 'Docs sweep', title: 'Docs sweep', priority: 'P3', held: false, waitsFor: [], rule: null },
  ];
  const w = boot();
  deliver(w, d);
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
  const n = boot();
  deliver(n, none);
  assert.equal(column(n, 'held').querySelector('.board-group[data-group="cards"]'), null);
});

// Bug it catches: the group of held cards was added after the column's filter and count ran, so Held counted none of
// them and a search for another title still showed them; and the Board part had no repository address, so a file the
// title names drew as a code span with no link.
test('Held and queued issues: a held card with no GitHub issue counts in Held, follows its filter, and links the file its title names', () => {
  const d = withOpen();
  d.panels.board.data.repoUrl = 'https://github.com/example/sample-project';
  d.panels.board.data.cards = [{ card: 'c20261101T000000-sample-0', kind: 'Review follow-up of #12', title: '[P2] conveyor/lib/pick.sh:20 takes a held card', priority: 'P2', held: true, waitsFor: [], rule: null }];
  const w = boot();
  deliver(w, d);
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
test('Held and queued issues: a pinned card with no GitHub issue has Move up, Move down and Unpin in the Queue', async () => {
  const d = withOpen();
  d.panels.board.data.control = { ...d.panels.board.data.control, order: [21, 'cA', 'cB'] };
  queueCards(d, ['cA', 'cB']);
  // #21 left the Queue (built or closed) but is still in the saved order: no row is drawn above the card ids.
  d.panels.board.data.queue = d.panels.board.data.queue.filter((x) => x.issue !== 21);
  const w = boot();
  deliver(w, d);
  const pin = (id) => column(w, 'queue').querySelector(`.board-pin[data-card="${id}"]`);
  const acts = (id) => Array.from(pin(id).querySelectorAll('button'), (b) => b.dataset.act);
  const rows = Array.from(column(w, 'queue').querySelectorAll('.board-cards > li'), (x) => x.dataset.card || x.dataset.issue);
  assert.deepEqual(rows, ['cA', 'cB', '20', '22'], 'order [21, cA, cB], Queue [20, 22]: the card ids lead');
  assert.deepEqual([acts('cA'), acts('cB')], [['pin-down', 'unpin'], ['pin-up', 'unpin']], 'the first pin has no Move up, the last no Move down');
  // Bug it catches: the buttons in a board-moves div, which app.css hides above 700 px (jsdom applies no media query, so
  // this is the desktop width): a pinned card id had no control on desktop.
  w.document.head.append(Object.assign(w.document.createElement('style'), { textContent: css }));
  for (const id of ['cA', 'cB']) assert.notEqual(w.getComputedStyle(pin(id).querySelector('button').parentElement).display, 'none', `the buttons of pin ${id} show at desktop width`);
  styled(w);
  for (const b of pin('cA').querySelectorAll('button')) assert.ok(shown(w, b), `${b.dataset.act} of pin cA shows at desktop width`);
  pin('cA').querySelector('[data-act="pin-down"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'order', args: ['--was', '["21","cA","cB"]', '21', 'cB', 'cA'], repo: 'sample' }], 'Move down swaps the two card ids; the issue keeps its place');
  pin('cB').querySelector('[data-act="unpin"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'unpin', args: ['cB'], repo: 'sample' }], 'Unpin takes that one id out of the order');
});

// Bug it catches: a kept pin's Move down used the issues of the draw that made its button, so after the filter went
// from #20 to #21 it swapped the card id with the hidden #20, not with #21 shown below it.
test('Held and queued issues: Move down of a card pin after a filter change swaps it with the issue shown below it', async () => {
  const d = full();
  d.panels.board.data.control.order = ['cA', 20, 21];
  // The filter keeps a pin as it keeps an issue, by its title: this one matches both "20" and "21".
  queueCards(d, ['cA']).panels.board.data.cards[0].title = 'Card for 20 and 21';
  const w = boot();
  deliver(w, d);
  const box = panel(w, 'board').querySelector('[data-filter="text"]');
  const type = (t) => { box.value = t; box.dispatchEvent(new w.Event('input')); };
  type('20');
  type('21');
  const rows = Array.from(column(w, 'queue').querySelectorAll('.board-cards > li'), (x) => x.dataset.card || x.dataset.issue);
  assert.deepEqual(rows, ['cA', '21'], 'order [cA, 20, 21], filter #20 then #21: the Queue rows');
  column(w, 'queue').querySelector('.board-pin[data-card="cA"] [data-act="pin-down"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'order', args: ['--was', '["cA","20","21"]', '21', '20', 'cA'], repo: 'sample' }], 'order [cA, 20, 21], filter #21: Move down of cA swaps it with #21');
});

// Bug it catches: a pinned issue that waits, drawn after the issues not pinned, made the Board drop the pinned issues
// from the lead, so with order [20, cA, 24] cA was drawn above #20 with no Move up.
test('Held and queued issues: a pinned issue that waits leaves a card pin at its place after the ready pinned issue', async () => {
  const d = full();
  d.panels.board.data.control.order = [20, 'cA', 24];
  queueCards(d, ['cA']);
  d.panels.board.data.waits = [{ repo: 'sample', card: null, issue: 24, title: 'Second half', url: 'https://github.com/example/sample-project/issues/24', waitsFor: [20] }];
  const w = boot();
  deliver(w, d);
  const rows = Array.from(column(w, 'queue').querySelectorAll('.board-cards > li'), (x) => x.dataset.card || x.dataset.issue);
  assert.deepEqual(rows, ['20', 'cA', '21', '22', '24'], 'order [20, cA, 24], #24 waits on #20: the Queue rows');
  const pin = column(w, 'queue').querySelector('.board-pin[data-card="cA"]');
  assert.deepEqual(Array.from(pin.querySelectorAll('button'), (b) => b.dataset.act), ['pin-up', 'unpin'], 'order [20, cA, 24]: cA moves up past #20, and no ready pin is below it');
  pin.querySelector('[data-act="pin-up"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'order', args: ['--was', '["20","cA","24"]', 'cA', '20', '24'], repo: 'sample' }], 'order [20, cA, 24]: Move up of cA swaps it with #20');
});

// Bug it catches: the card pins put the pinned issues back in the saved order, so Number, Descending with order
// [20, cA, 21, 22] showed #20, #21, #22.
test('Held and queued issues: a sort keeps the pinned issues in its order when a card pin is pinned among them', () => {
  const d = full();
  d.panels.board.data.control.order = [20, 'cA', 21, 22];
  queueCards(d, ['cA']);
  const w = boot();
  deliver(w, d);
  for (const [a, v] of [['bsort', 'number'], ['bdir', 'desc']]) {
    const s = panel(w, 'board').querySelector(`[data-act="${a}"]`);
    s.value = v;
    s.dispatchEvent(new w.Event('change'));
  }
  const rows = Array.from(column(w, 'queue').querySelectorAll('.board-cards > li'), (x) => x.dataset.card || x.dataset.issue);
  assert.deepEqual(rows, ['cA', '22', '21', '20'], 'order [20, cA, 21, 22], Number, Descending: the issues by number, the card id first');
  assert.deepEqual(Array.from(column(w, 'queue').querySelectorAll('.board-pin[data-card="cA"] button'), (b) => b.dataset.act), ['unpin'], 'sorted: cA has no card id or issue to move past');
});

// Bug it catches: with Held by you or a label gone, the Board dropped the text the owner said yes to beside the text
// now, so a card held again after an edit could only be read on GitHub, with nothing to compare.
test('Held and queued issues: a card held again after an edit shows the text at your yes beside the text now', () => {
  const d = withOpen();
  Object.assign(d.panels.board.data.open.held[0], { reasons: [{ kind: 'you', changed: 'someone' }], changed: { by: 'someone', before: 'Split it in two.', now: 'Split it in three.' } });
  const w = boot();
  deliver(w, d);
  const card = () => column(w, 'held').querySelector('.bcard[data-issue="76"]');
  assert.match(card().textContent, /Changed by @someone after your yes/);
  assert.equal(card().querySelector('.rules-change'), null, 'closed until asked for');
  // Bug it catches too: Show the change in the card's .board-moves, which app.css hides above phone width, so on
  // desktop the owner could queue the edited issue again without seeing the edit.
  styled(w);
  assert.ok(shown(w, card().querySelector('[data-act="show-change"]')), 'Show the change of held #76 (changed by @someone) shows at desktop width');
  card().querySelector('[data-act="show-change"]').click();
  const sides = Array.from(card().querySelectorAll('.rules-change-side'), (x) => [x.querySelector('.reason').textContent, Array.from(x.querySelectorAll('.text-row'), (r) => r.textContent).join('\n')]);
  assert.deepEqual(sides, [['At your yes', 'Split it in two.'], ['Now', 'Split it in three.']]);
  assert.equal(card().querySelector('[data-act="show-change"]').textContent, 'Hide the change');
});

// Bug it catches: at 700 px Show the change's .rules-change grid (auto-fit, 16rem columns) still fit two columns, so
// "At your yes" and "Now" stayed side by side where the diff (.diff-split) stacks them, at 720 px or less.
test('Held and queued issues: at 720 px or less, Show the change stacks the text at your yes over the text now', () => {
  const d = withOpen();
  Object.assign(d.panels.board.data.open.held[0], { reasons: [{ kind: 'you', changed: 'someone' }], changed: { by: 'someone', before: 'Split it in two.', now: 'Split it in three.' } });
  // The proof's page: /v2.html at 700 px, its Action Dock closed.
  const w = v2({ width: 700 });
  deliver(w, d);
  // The dock opens at the start (the mockup's dockOpen): the proof closes it with its Close.
  w.document.getElementById('dock-close-btn').click();
  assert.equal(w.document.getElementById('action-dock').hidden, true, 'the Action Dock is closed');
  // jsdom applies no @media rule: the page gets the sheets v2.html loads, in its order, then the body of each of their
  // 720 px rules, as at 700 px.
  const sheets = [css, read('ct-shell.css')];
  const phone = sheets.flatMap((s) => Array.from(s.matchAll(/^@media \(max-width: 720px\) \{(?: (.*) \}$|\n([\s\S]*?)^\})/gm), (m) => m[1] ?? m[2])).join('\n');
  for (const text of [...sheets, phone]) w.document.head.append(Object.assign(w.document.createElement('style'), { textContent: text }));
  column(w, 'held').querySelector('.bcard[data-issue="76"] [data-act="show-change"]').click();
  // On v2.html the change is the side-by-side diff (.diff-split, as the mockup draws it): its own grid stacks the sides.
  const box = column(w, 'held').querySelector('.bcard[data-issue="76"] .rules-change .diff-split');
  assert.ok(box, 'Show the change of held #76 is open');
  assert.equal(w.getComputedStyle(box).gridTemplateColumns, 'minmax(0px, 1fr)', 'one column at 700 px: At your yes over Now');
});

// Bug it catches: with the Queue panel gone, the issues built and waiting for a PROD deploy (never picked, so in no
// column) showed nowhere, nor how long each had waited.
test('Held and queued issues: the issues built and waiting for a PROD deploy are a closed group under the Queue, each with its wait', () => {
  const d = withOpen();
  d.panels.board.data.awaitingDeploy = [{ repo: 'sample', issue: 802, title: 'Stack split', url: 'https://github.com/example/sample-project/issues/802', since: new Date(T0 - 7200000).toISOString() },
    { repo: 'sample', issue: 803, title: 'No time', url: 'https://github.com/example/sample-project/issues/803', since: null }];
  const w = boot();
  deliver(w, d);
  const group = column(w, 'queue').querySelector('.board-built');
  assert.ok(group, 'the Queue column has the group');
  assert.equal(group.open, false, 'closed until opened');
  assert.equal(group.querySelector('summary').textContent, 'Built, waiting for your PROD deploy2');
  const rows = Array.from(group.querySelectorAll('[data-built]'), (x) => [x.dataset.built, /waiting/.test(x.textContent)]);
  assert.deepEqual(rows, [['802', true], ['803', false]], 'each issue, with how long it has waited when GitHub said');
});

// Redesign B: the setup's line ("Conveyor is not set up for this repository yet.") is a thing set once: on Rules only.
// Bug it catches: the line drawn over Overview too.
test('the setup line: with onboarded null in the control record, Overview has none and Rules has it', () => {
  const d = full();
  d.panels.rules.data.control = { ...d.panels.rules.data.control, onboarded: null };
  const w = boot();
  deliver(w, d);
  const line = () => w.document.getElementById('onboard-line');
  assert.ok(!line() || line().hidden, 'Overview: no setup line');
  tabBtn(w, 'rules').click();
  assert.ok(line() && !line().hidden, 'Rules: the setup line');
  assert.match(line().textContent, /Conveyor is not set up for this repository yet/);
  tabBtn(w, 'overview').click();
  assert.equal(line().hidden, true, 'back on Overview the line is hidden again');
});
