// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination, part 1 (issue 2789) on its page, in jsdom: the six views of its ribbon, the
// Rules view's seven groups in 17 cards and its Reserved cores row, and Rules › Lanes (parts/rules-lanes.js lanesShort, lanesIndex), the view of
// the Belt concurrency card alone, which the Lanes row in the Rules view links to, and All projects (the all-projects
// daily dollar limit: the host file's dayUsd, the machine part's dayUsd and state) first in the Projects view, with its
// three rows and Save. The lanes planner's own sends are dashboard-view.rules-lanes.test.mjs's.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, act, cases, full, ruled, settle, panel, order, css } from './dashboard-view.helpers.mjs';
import { v2, $, dayLimited, flat } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The page at address query, with the snapshot d (full(): Cards at once 3, from the snapshot's cap, and no lanes).
function show(query, d = full()) { const w = v2({ query }); deliver(w, d); return w; }
const view = (w) => new URL(w.location.href).searchParams.get('view');
const tabs = (w) => Array.from(w.document.querySelectorAll('#subribbon .sub-tab'), (b) => [b.dataset.sub, b.firstChild.textContent]);
const active = (w) => $(w, '#subribbon .sub-tab.active').dataset.sub;
const lanesRow = (w) => ruled(w).querySelector('.rules-row[data-rule="lanes"]');
const short = (w) => lanesRow(w).querySelector('.lanes-short');
const planner = (w) => lanesRow(w).querySelector(':scope > .rules-ctl > .lanes, :scope > .rules-ctl > .lanes-one');
const shown = (w, sel) => Array.from(ruled(w).querySelectorAll(sel)).filter((x) => !x.closest('[hidden]'));
const setsShown = (w) => shown(w, '.rules-set').map((s) => s.dataset.set);
const rowsShown = (w) => shown(w, '.rules-row').map((r) => r.dataset.rule);
const pickShown = (w) => shown(w, '.rules-pick, .rules-hint').length;

// Bugs it catches: Rules with no Lanes view of its own, its views not under the mockup's labels or not in its order,
// and a Lanes tab with no figure (the mockup's "3 cards": Cards at once, each card a lane). The figure is the count of
// Rules' own bar (parts/rules-studio.js): a ribbon that looked those counts up by an id the bar's buttons do not have
// showed no figure on any Rules view.
test('v2 Rules: the ribbon has the mockup\'s six views, and Lanes says the cards at once', () => {
  const w = show('?tab=rules&view=lanes');
  assert.deepEqual(tabs(w), [['projects', 'All projects'], ['rules', 'Rules (7 groups)'], ['lanes', 'Lanes'], ['presets', 'Presets'],
    ['setup', 'Setup Wizard'], ['prices', 'Model Prices']]);
  assert.equal(active(w), 'lanes');
  assert.equal($(w, '#sub-lanes .sub-count').textContent, '3 cards', 'the snapshot\'s cap of 3 is in force');
});

// Bugs it catches: Rules › Lanes that shows the whole Rules list (or the group last picked, or a search's matches)
// in place of Cards at once and the lanes planner, that hides the planner, or that draws a second lending control
// (lending is one setting of the project, under the lanes).
test('v2 Rules › Lanes: Belt concurrency alone, with the planner and one lending control under its lanes', () => {
  const w = show('?tab=rules&view=lanes');
  assert.deepEqual([setsShown(w), rowsShown(w), pickShown(w)], [['belt'], ['cap', 'lanes'], 0], 'Cards at once and Lanes alone, no search or group index');
  assert.deepEqual([planner(w).hidden, short(w).hidden], [false, true], 'the planner, not the short form');
  assert.equal(planner(w).querySelectorAll('.lanes-grid > .lanes-lane').length, 3, 'a lane each card at once');
  const lend = ruled(w).querySelectorAll('[data-act="lanes-lend-on"]');
  assert.equal(lend.length, 1, 'one lending control');
  assert.ok(planner(w).querySelector('.lanes-grid').compareDocumentPosition(lend[0]) & w.Node.DOCUMENT_POSITION_FOLLOWING, 'under the lanes');
});

// Bugs it catches: the Rules view's Belt & lanes with no way to Rules › Lanes, its Lanes row that still draws the
// whole planner there, a link that leaves the focus on a control it hides, and a move back to Rules that keeps the
// Lanes view's rows (the panel is not drawn again at a view picked: rules-studio.js calls index()).
test('v2 Rules: Belt & lanes links to Rules › Lanes, and Rules (7 groups) shows every group again', () => {
  const w = show('?tab=rules&view=rules');
  ruled(w).querySelector('[data-act="rules-set-belt"]').click();
  assert.deepEqual([setsShown(w), planner(w).hidden, short(w).hidden, pickShown(w)], [['belt'], true, false, 2], 'the short form in Rules');
  act(lanesRow(w), 'lanes-open-view').click();
  assert.deepEqual([view(w), active(w), rowsShown(w), planner(w).hidden, short(w).hidden], ['lanes', 'lanes', ['cap', 'lanes'], false, true]);
  assert.equal(w.document.activeElement.closest('.rules-row').dataset.rule, 'cap', 'the focus on Cards at once, the view\'s first control');
  $(w, '#sub-rules').click();
  assert.deepEqual([view(w), setsShown(w), planner(w).hidden, short(w).hidden, pickShown(w)], ['rules', ['belt'], true, false, 2], 'back in Rules, at the group picked');
});

// Bugs it catches: the Rules view's rules in other cards than the mockups' 17 (Mutation testing a card of its own, Usage
// and Dollar budgets one card, Foreman acts without asking and Skip GitHub issues one card, Reviews the first card of
// Models & AI), a rule left out of every card, a rule in two, and a rule moved to a card that is not its own (Weekly
// guard in Host resources).
test('v2 Rules (7 groups): 61 rules in 17 cards, each rule in its own card', () => {
  // A project whose engine has every rule: full() has no Mutation checks, dollar limits or Split limits, whose rows an
  // older engine does not get.
  const d = full(), r = d.panels.rules.data, lim = { n: 4, from: 'default' };
  Object.assign(r.control.rules, { mutwhen: 'off', mutmin: 70, cardusd: 0, issueusd: 0, dayusd: 0 });
  r.packSplit = { doneWhen: lim, files: lim, areas: lim, chars: lim };
  const w = show('?tab=rules&view=rules', d);
  const cards = Array.from(ruled(w).querySelectorAll('.rules-set'), (s) => [s.dataset.set, Array.from(s.querySelectorAll(':scope > .rules-group'), (g) => g.dataset.group)]);
  assert.deepEqual(cards, [['queue', ['filter', 'start', 'split']], ['models', ['reviews', 'seats', 'routing', 'accounts']], ['belt', ['concurrency', 'host']],
    ['testing', ['checks', 'mutation', 'suite']], ['landing', ['publish', 'prepush']], ['spend', ['usage']], ['automation', ['standing', 'heals']]]);
  const each = Object.fromEntries(Array.from(ruled(w).querySelectorAll('.rules-group'), (g) => [g.dataset.group, Array.from(g.querySelectorAll('.rules-row'), (x) => x.dataset.rule)]));
  assert.deepEqual(each, {
    filter: ['build', 'never', 'dep-guard', 'followupdepth'], start: ['start', 'start-collaborator', 'start-outside', 'flakyheld'],
    split: ['split', 'split-donewhen', 'split-files', 'split-areas', 'split-chars'], reviews: ['reviewsmax', 'reviewsmin', 'minorstop', 'reviewstops'], seats: ['builder', 'reviewer', 'judge', 'judge-always'],
    routing: ['pick'], accounts: ['account', 'review-account', 'serena'], concurrency: ['cap', 'lanes'], host: ['cores'],
    checks: ['lint', 'testskip', 'teststep', 'teststeponly', 'failfast'], mutation: ['mutation'], suite: ['suite-mode', 'atonce', 'suite', 'nightly'],
    publish: ['visible', 'push', 'land-as', 'pr-merge'], prepush: ['push-check', 'pushbatch'], usage: ['guard', 'cardusd', 'issueusd', 'dayusd'],
    standing: ['standing-asked-fix', 'standing-review-followup', 'standing-release-check', 'standing-fixed-block', 'standing-review-retry',
      'testissues', 'foremanissues', 'followupissues', 'releaseissues', 'splitissues'],
    heals: ['healsdays', 'docsweeps', 'harmbatch'],
  }, 'each live rule in the card the issue\'s table gives it');
  const rules = Object.values(each).flat();
  assert.equal(new Set(rules).size, 61, `61 rules, none twice: ${rules}`);
  assert.equal(ruled(w).querySelectorAll('.rules-sets .rules-row:not(.rules-group .rules-row)').length, 0, 'no rule outside a card');
});

// Bugs it catches: Testing & checks (as each group) headed with no count, and its cards with none: the mockup heads a
// group with its rules, its cards and the project, and each card with its rules. The counts are of the rows shown, so
// a search and Rules › Lanes count only what they show.
test('v2 Rules (7 groups): a group\'s head counts its rules, cards and project, and each card its rules', () => {
  const d = full();
  Object.assign(d.panels.rules.data.control.rules, { mutwhen: 'off', mutmin: 70 });
  const w = show('?tab=rules&view=rules', d), set = () => ruled(w).querySelector('.rules-set[data-set="testing"]');
  const heads = () => [set().querySelector(':scope > .rules-set-count').textContent,
    Array.from(set().querySelectorAll(':scope > .rules-group:not([hidden])'), (g) => [g.querySelector('.rules-group-name').textContent, g.querySelector('.rules-group-count').textContent])];
  ruled(w).querySelector('[data-act="rules-set-testing"]').click();
  assert.deepEqual(heads(), ['10 rules · 3 sections · sample', [['Card checks', '5'], ['Mutation testing', '1'], ['Release test suite', '4']]]);
  const find = ruled(w).querySelector('[data-act="rules-find"]');
  find.value = 'failfast';  // the rule's key
  find.dispatchEvent(new w.Event('input'));
  assert.deepEqual(heads(), ['1 rule · 1 section · sample', [['Card checks', '1']]], 'a search counts its matches');
  $(w, '#sub-lanes').click();
  const belt = ruled(w).querySelector('.rules-set[data-set="belt"]');
  assert.deepEqual([belt.querySelector(':scope > .rules-set-count').textContent, belt.querySelector('.rules-group[data-group="concurrency"] .rules-group-count').textContent],
    ['2 rules · 1 section · sample', '2'], 'Rules › Lanes: Belt concurrency alone');
});

// Bugs it catches: a short form missing from the Lanes row, or one not drawn again from the next snapshot. Its text
// rules (the shape, each lane, stale kinds, the six-lane cutoff) are lanesBrief's: dashboard-logic.ct2-rules.test.mjs.
test('v2 Rules: the Lanes row in short shows the lanes of each snapshot', () => {
  const w = show('?tab=rules&view=rules'), d = full(), c = d.panels.rules.data.control;
  const said = () => [short(w).querySelector('.lanes-shape').textContent, short(w).querySelector('.rules-what').textContent];
  assert.deepEqual(said(), ['All open', 'Card 1: open · Card 2: open · Card 3: open'], 'no lanes in the record: every lane open');
  Object.assign(c, { cap: 4, lanes: [[], [], [], ['test', 'red']] });
  next(w, d);
  assert.deepEqual(said(), ['One kept for test fixes', 'Card 1: open · Card 2: open · Card 3: open · Card 4: 2 kinds']);
});

// Bugs it catches: Needs you's View in Lanes (a queued kind no lane takes) on Board v2 opened Rules › Rules, with the
// lane planner hidden: its ?view=lanes was put in the Live Floor address it left, and the jump landed on the first view
// of the Rules panel. Back then opened Live Floor's Lanes view, not On the Belt the owner left.
test('v2 Needs you: View in Lanes opens Rules › Lanes with its planner, and Back gives On the Belt again', async () => {
  const d = full();
  d.panels.needs.data.unserved = [{ repo: 'sample', kind: 'test', count: 2 }];
  const w = show('?tab=overview&view=active', d);
  $(w, '#panel-needs [data-group="unserved"] a[data-act="lanes-see"]').click();
  assert.deepEqual([view(w), active(w), setsShown(w), planner(w).hidden, short(w).hidden], ['lanes', 'lanes', ['belt'], false, true], 'Rules › Lanes, the planner shown');
  assert.equal(new URL(w.location.href).searchParams.get('project'), 'sample', 'the jump shows the row\'s project');
  // jsdom moves back and fires popstate in a later task: the event is the barrier.
  await new Promise((go) => { w.addEventListener('popstate', go, { once: true }); w.history.back(); });
  assert.deepEqual([new URL(w.location.href).searchParams.get('tab'), view(w), active(w)], ['overview', 'active', 'active'], 'the Live Floor view left');
  // Bug it catches too: the row's project was picked in the address left before the jump added a place in Back, so
  // Back gave On the Belt cut to that project, where the owner had every project shown.
  const q = new URL(w.location.href).searchParams;
  assert.deepEqual([q.get('project'), q.get('repo')], [null, null], `every project, as the owner left it: ${w.location.href}`);
});

// Bug it catches: on Rules › Model prices with every project shown, the dock's View in Model prices named the same
// view, so the jump pushed no place in Back and its project went in place of the address left: Back skipped the
// all-project view.
test('v2 Needs you: View in Model prices from Rules › Model prices adds a place in Back, and Back gives every project', async () => {
  const d = full();
  d.panels.needs.data.prices = [{ repo: 'sample', models: ['claude-new-9'] }];
  const w = show('?tab=rules&view=prices', d), before = w.history.length;
  $(w, '#panel-needs a[data-act="prices-see"]').click();
  const q = () => new URL(w.location.href).searchParams;
  assert.deepEqual([view(w), q().get('project'), w.history.length], ['prices', 'sample', before + 1], `the row's project, as a new place in Back: ${w.location.href}`);
  // jsdom moves back and fires popstate in a later task: the event is the barrier.
  await new Promise((go) => { w.addEventListener('popstate', go, { once: true }); w.history.back(); });
  assert.deepEqual([q().get('tab'), view(w), q().get('project'), q().get('repo')], ['rules', 'prices', null, null], `every project, as the owner left it: ${w.location.href}`);
});

// Bug it catches: the Belt & lanes link to Rules › Lanes put Lanes in place of the Rules view in the browser's
// history, so Back skipped the Rules view (the mockup's link adds a place in Back).
test('v2 Rules: Back after the link to Rules › Lanes gives the Rules view again', async () => {
  const w = show('?tab=rules&view=rules'), before = w.history.length;
  act(lanesRow(w), 'lanes-open-view').click();
  assert.deepEqual([view(w), w.history.length], ['lanes', before + 1], 'the link adds a place in Back');
  // jsdom moves back and fires popstate in a later task: the event is the barrier.
  await new Promise((go) => { w.addEventListener('popstate', go, { once: true }); w.history.back(); });
  assert.deepEqual([view(w), active(w), planner(w).hidden, short(w).hidden], ['rules', 'rules', true, false]);
});

// Issue 196, the Rules view's "Reserved cores": the machine's reserveCores, shown with the test slots left. Bugs this
// guards: the Board did not show which cores card work leaves to the user, nor how many test slots the cores left
// hold; on macOS the setting read as in force where no core can be kept.
test('Rules: Reserved cores names the kept cores and the slots left, or why this machine cannot keep cores', () => {
  const cores = (c) => { const d = full(); if (c) d.panels.rules.data.cores = c; return d; };
  const w = show('?tab=rules&view=rules', cores({ reserved: [14, 15], slots: 14, unavailable: null }));
  const text = () => ruled(w).querySelector('[data-rule="cores"]').textContent;
  assert.match(text(), /Cores 14, 15 · 14 test slots left/);
  next(w, cores({ reserved: [], slots: 4, unavailable: 'macOS lets no program keep a process off a core' }));
  assert.match(text(), /Not available on this machine: macOS lets no program keep a process off a core/);
  next(w, cores({ reserved: [], slots: 16, unavailable: null }));
  assert.match(text(), /None · 16 test slots/);
  next(w, cores(null));
  assert.match(text(), /needs a newer Conveyor/, 'an engine that does not say');
});

// ---- All projects: the all-projects daily dollar limit ----
const LIMIT = 'paused by all-projects daily limit';
const allP = (w) => panel(w, 'machine-all');

// Bug it catches: the panel missing, not first of the Rules panels or hidden in the Projects view, or drawing another figure than the machine part's
// (the spend of every project against the limit, the 90% mark, each project's own limit or Off); and Save sending
// another shape than the server takes, or a value the command refuses.
test('All projects is first in Rules › Projects with its three rows, and Save posts the limit chosen', async () => {
  const w = show('?tab=rules&view=projects', dayLimited('running'));
  assert.equal(order(w)[0], 'machine-all', `the Rules panels' order: ${order(w)}`);
  assert.equal(panel(w, 'machine-all').hasAttribute('data-view-off'), false, 'shown in the Projects view');
  const el = allP(w);
  assert.equal(el.querySelector('.panel-title').textContent, 'All projects');
  assert.equal(flat(el.querySelector('.allp-top .chip')), 'This machine');
  const rows = Array.from(el.querySelectorAll('.allp > .rules-row'));
  assert.deepEqual(rows.map((r) => r.querySelector('.board-label').textContent),
    ['All-projects daily dollar limit', 'Each project\'s own limit', 'Where it is kept']);
  const [limit, own, kept] = rows;
  assert.deepEqual(Array.from(limit.querySelectorAll('.rules-tog'), (b) => [b.textContent, b.getAttribute('aria-pressed')]), [['Off', 'false'], ['On', 'true']]);
  assert.equal(limit.querySelector('input').value, '800');
  // Bug it catches: the Rules rows' flex line (.rules-ctl, later in ct-shell.css) put the controls, bar and spend line side
  // by side. jsdom lays nothing out, so the computed display under ct-shell.css is what can be read.
  const style = w.document.createElement('style'); style.textContent = css; w.document.head.append(style);
  assert.equal(w.getComputedStyle(limit.querySelector('.allp-ctl')).display, 'grid', 'the limit row\'s parts one under another');
  assert.equal(limit.querySelector('.allp-meter').classList.contains('over'), false, 'running: not the paused colour');
  assert.equal(limit.querySelector('label').htmlFor, limit.querySelector('input').id, 'the label names its field');
  assert.equal(limit.querySelector('.board-guard').style.left, '90%', 'the mark where no project starts a new card');
  assert.match(limit.querySelector('.meter-fill').style.transform, /^scaleX\(0\.515/);
  // Today's spend, its share and the pause as measures (label, value): a figure lost or under another label fails.
  assert.deepEqual(Array.from(limit.querySelectorAll('.allp-figures .fact-measure'), (m) => [m.querySelector('.fact-label').textContent, m.querySelector('.fact-value').textContent]),
    [['Today', '$412.30 of $800.00'], ['Of the limit', '52%'], ['The pause comes at', '$720.00']]);
  assert.deepEqual(Array.from(own.querySelectorAll('tbody tr'), (r) => Array.from(r.children, flat)),
    [['sample', '$351.80', '$900.00', 'Edit project limit →'], ['widgetshop', '$60.50', 'Off', 'Edit project limit →']]);
  assert.ok(flat(own).includes('Whichever limit is reached first pauses.'));
  assert.ok(flat(kept).includes('Another machine keeps its own limit.'));
  // Bug it catches: the $ above its field (.allp-money wrapped or set to flex-direction: column, .rules-field's flex
  // later in ct-shell.css widened the field) or after it (row-reverse). jsdom lays nothing out: the $ and the field are the
  // two items, in that order, of one flex row that does not wrap.
  const money = limit.querySelector('.allp-money'), ms = w.getComputedStyle(money);
  assert.deepEqual([/flex$/.test(ms.display), ms.flexDirection, ms.flexWrap, Array.from(money.children, (c) => c.tagName === 'INPUT' ? c.id : c.textContent), w.getComputedStyle(limit.querySelector('.allp-usd')).flexGrow],
    [true, 'row', 'nowrap', ['$', 'allp-usd'], '0'], 'the $ on its field\'s line');
  // Bug it catches: Save on, and primary, with nothing changed (the limit as saved, or Off as it is): it is off then,
  // and on once a value differs; typed back to the limit saved, it is off again. Enter sends nothing unchanged either.
  const ctl = (a) => el.querySelector(`[data-act="${a}"]`);
  assert.equal(ctl('allp-save').disabled, true, 'Save with no change');
  ctl('allp-usd').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter' }));
  await settle();
  assert.equal(w.posts.filter((p) => p.url === 'machine').length, 0, 'Enter with no change sent the limit');
  const field = ctl('allp-usd');
  field.value = '800 '; field.dispatchEvent(new w.Event('input'));
  assert.equal(ctl('allp-save').disabled, true, 'the limit saved, typed again');
  // Then a new value, then Off: each posts machine {action: daylimit, usd}.
  field.value = '950'; field.dispatchEvent(new w.Event('input'));
  assert.equal(ctl('allp-save').disabled, false, 'Save with a new value');
  ctl('allp-save').click();
  await settle();
  ctl('allp-off').click();
  assert.equal(ctl('allp-usd').disabled, true, 'Off: no value to type');
  ctl('allp-save').click();
  await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'machine'), [
    { url: 'machine', body: { action: 'daylimit', usd: 950 } }, { url: 'machine', body: { action: 'daylimit', usd: 'off' } }]);
  assert.equal(ctl('allp-save').disabled, true, 'Off as saved: nothing to save');
  // Bug it catches: a value the command refuses (a fraction, 0, over 100000, words) sent to the host.
  const sent = w.posts.length;
  for (const v of ['12.5', '0', '100001', 'ten', '']) {
    ctl('allp-on').click();
    ctl('allp-usd').value = v; ctl('allp-usd').dispatchEvent(new w.Event('input'));
    ctl('allp-save').click();
    await settle();
    assert.equal(w.posts.length, sent, `the value "${v}" was sent`);
    assert.equal(flat(el.querySelector('.allp .board-note')), 'Not saved: the limit is a whole number of dollars from 1 to 100000.');
  }
});

// Bug it catches: a Save the build machine answers after the owner typed another value threw that value away, and
// showed the one saved in its field.
test('All projects: a value typed while a Save is out stays in the field after the answer', async () => {
  const w = show('?tab=rules&view=projects', dayLimited('running'));
  const ctl = (a) => allP(w).querySelector(`[data-act="${a}"]`);
  let answer;
  w.replies = { machine: new Promise((r) => { answer = r; }) };
  ctl('allp-usd').value = '950'; ctl('allp-usd').dispatchEvent(new w.Event('input'));
  ctl('allp-save').click();
  // Bug it catches: typing while the Save is out put Save on again (the field compared with the limit before it), so
  // a second click or Enter sent the same limit again.
  ctl('allp-usd').value = '950 '; ctl('allp-usd').dispatchEvent(new w.Event('input'));
  assert.equal(ctl('allp-save').disabled, true, 'Save on while a Save is out');
  ctl('allp-usd').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter' }));
  ctl('allp-usd').value = '1000'; ctl('allp-usd').dispatchEvent(new w.Event('input'));
  answer({ ok: true, status: 200, text: () => Promise.resolve('sent to main') });
  await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'machine').map((p) => p.body.usd), [950]);
  assert.match(flat(allP(w).querySelector('.board-note')), /^Saved: the all-projects daily limit is \$950\.00/);
  assert.equal(ctl('allp-usd').value, '1000', 'the value typed after Save');
  assert.equal(ctl('allp-save').disabled, false, 'once answered, Save is on for the value typed since');
  // Bug it catches: Enter sent the limit but left Save on, so a click before the answer sent the same limit again.
  ctl('allp-usd').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter' }));
  assert.equal(ctl('allp-save').disabled, true, 'Enter sent the limit: Save is off until the answer');
  ctl('allp-save').click();
  assert.deepEqual(w.posts.filter((p) => p.url === 'machine').map((p) => p.body.usd), [950, 1000], 'Enter then Save sent 1000 twice');
});

// Bug it catches: a spend refresh put focus back on the first Edit project limit (both rows share one act), so Enter
// after it opened sample's limit when the owner was on widgetshop's.
test('All projects: a spend refresh keeps focus on the Edit project limit of the same project', () => {
  const w = show('?tab=rules&view=projects', dayLimited('running'));
  const edit = (r) => allP(w).querySelector(`[data-act="allp-edit"][data-project="${r}"]`);
  edit('widgetshop').focus();
  const d = dayLimited('running');
  d.panels.machine.data.projects[1].todayUsd = 75;  // widgetshop's spend moves: the table is drawn again
  next(w, d);
  assert.equal(flat(allP(w).querySelector('.allp-own tbody tr:nth-child(2) td:nth-child(2)')), '$75.00', 'drawn again');
  assert.equal(w.document.activeElement, edit('widgetshop'), `focus on: ${w.document.activeElement && w.document.activeElement.getAttribute('aria-label')}`);
});

// Bug it catches: on Board v2's Rules › All projects, each project's row ended at Its own limit, with no way to edit
// that limit: Edit project limit opens the project's Rules view at Spend & limits, where its own limit is, and Back
// gives All projects again.
test('v2 All projects: Edit project limit opens that project\'s Rules at Spend & limits, and Back gives All projects', async () => {
  const d = dayLimited('running'), rp = d.panels.rules.data;
  rp.control.rules.dayusd = 0;  // an engine with the dollar limits: the row the edit goes to
  // Each project its own Rules part (app-tabs.js project()): widgetshop's limit at $200, sample's Off, so the row on
  // screen tells which project's Rules opened; with no part of widgetshop the view falls back to sample's.
  const ws = JSON.parse(JSON.stringify(rp));
  Object.assign(ws, { repo: 'widgetshop' }); ws.control.rules.dayusd = 200;
  Object.assign(rp, { repos: ['sample', 'widgetshop'], others: { widgetshop: ws } });
  const w = show('?tab=rules&view=projects', d);
  const q = (k) => new URL(w.location.href).searchParams.get(k);
  const edits = Array.from(allP(w).querySelectorAll('.allp-own tbody tr [data-act="allp-edit"]'));
  assert.deepEqual(edits.map((b) => b.getAttribute('aria-label')), ['Edit the own limit of sample', 'Edit the own limit of widgetshop'], 'one a project');
  edits[1].click();
  const rules = panel(w, 'rules'), spend = rules.querySelector('.rules-set[data-set="spend"]');
  assert.deepEqual([q('tab'), q('view'), q('repo'), q('rule')], ['rules', 'rules', 'widgetshop', null], 'the Rules view of widgetshop, the rule read once');
  assert.deepEqual([w.document.documentElement.dataset.ctSub, rules.hasAttribute('data-ct-off'), spend.hidden, spend.querySelector('[data-rule="dayusd"]').hidden], ['rules', false, false, false], 'at Spend & limits');
  const on = Array.from(spend.querySelectorAll('[data-rule="dayusd"] [aria-pressed="true"]')).map(flat);
  assert.ok(on.length === 1 && /200/.test(on[0]), `widgetshop's own limit, $200, chosen in its row, not sample's Off: ${JSON.stringify(on)}`);
  // jsdom moves back and fires popstate in a later task: the event is the barrier.
  await new Promise((go) => { w.addEventListener('popstate', go, { once: true }); w.history.back(); });
  assert.deepEqual([q('view'), w.document.documentElement.dataset.ctSub], ['projects', 'projects'], 'Back: All projects');
});

// Bug it catches: the bar in the paused colour while the engine still picks: the pause counts only the steps priced
// exactly, so a day over 90% with steps priced as an estimate need not have paused.
test('All projects: the bar takes the paused colour from the machine\'s state, not from a figure with estimates in it', () => {
  const d = dayLimited('running');
  Object.assign(d.panels.machine.data, { todayUsd: 780, todayEstimate: 2 });
  const w = show('?tab=rules&view=projects', d);
  assert.equal(allP(w).querySelector('.allp-meter').classList.contains('over'), false, 'running at 97% with estimates');
  const p = dayLimited(LIMIT);
  Object.assign(p.panels.machine.data, { todayUsd: 780, todayEstimate: 2 });
  p.updatedAt = new Date(Date.parse(d.updatedAt) + 10000).toISOString();
  next(w, p);
  assert.equal(allP(w).querySelector('.allp-meter').classList.contains('over'), true, 'the same figures, paused by the limit');
});
