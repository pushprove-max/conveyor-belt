// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination, part 1 (issue 2789) on its page, in jsdom: the six views of its ribbon, the
// Rules view's seven groups in 16 cards, and Rules › Lanes (parts/rules-lanes.js lanesShort, lanesIndex), the view of
// the Belt concurrency card alone, which the Lanes row in the Rules view links to. All projects is
// dashboard-view.allprojects.test.mjs's; the lanes planner's own sends are dashboard-view.rules-lanes.test.mjs's.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (v2.html's page).
import assert from 'node:assert/strict';
import { deliver, next, act, cases, full, ruled } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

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

// Bugs it catches: the Rules view's rules in 17 cards, not the mockup's 16 (Mutation testing a card of its own, Usage
// and Dollar budgets one card, Foreman acts without asking and Skip GitHub issues one card), a rule left out of
// every card, a rule in two, and a rule moved to a card that is not its own (Weekly guard in Host resources).
test('v2 Rules (7 groups): 56 rules in 16 cards, each rule in its own card', () => {
  // A project whose engine has every rule: full() has no Mutation checks, dollar limits or Split limits, whose rows an
  // older engine does not get.
  const d = full(), r = d.panels.rules.data, lim = { n: 4, from: 'default' };
  Object.assign(r.control.rules, { mutwhen: 'off', mutmin: 70, cardusd: 0, issueusd: 0, dayusd: 0 });
  r.packSplit = { doneWhen: lim, files: lim, areas: lim, chars: lim };
  const w = show('?tab=rules&view=rules', d);
  const cards = Array.from(ruled(w).querySelectorAll('.rules-set'), (s) => [s.dataset.set, Array.from(s.querySelectorAll(':scope > .rules-group'), (g) => g.dataset.group)]);
  assert.deepEqual(cards, [['queue', ['filter', 'start', 'split']], ['models', ['seats', 'routing', 'accounts']], ['belt', ['concurrency', 'host']],
    ['testing', ['checks', 'mutation', 'suite']], ['landing', ['publish', 'prepush']], ['spend', ['usage']], ['automation', ['standing', 'heals']]]);
  const each = Object.fromEntries(Array.from(ruled(w).querySelectorAll('.rules-group'), (g) => [g.dataset.group, Array.from(g.querySelectorAll('.rules-row'), (x) => x.dataset.rule)]));
  assert.deepEqual(each, {
    filter: ['build', 'never', 'dep-guard', 'followupdepth'], start: ['start', 'start-collaborator', 'start-outside', 'flakyheld'],
    split: ['split', 'split-donewhen', 'split-files', 'split-areas', 'split-chars'], seats: ['builder', 'reviewer', 'judge', 'judge-always'],
    routing: ['pick'], accounts: ['account', 'review-account', 'serena'], concurrency: ['cap', 'lanes'], host: ['cores'],
    checks: ['lint', 'testskip', 'teststep', 'teststeponly', 'failfast'], mutation: ['mutation'], suite: ['suite-mode', 'atonce', 'suite'],
    publish: ['visible', 'push', 'land-as', 'pr-merge'], prepush: ['push-check', 'pushbatch'], usage: ['guard', 'cardusd', 'issueusd', 'dayusd'],
    standing: ['standing-asked-fix', 'standing-review-followup', 'standing-release-check', 'standing-fixed-block', 'standing-review-retry',
      'testissues', 'foremanissues', 'followupissues', 'releaseissues', 'splitissues'],
    heals: ['healsdays', 'docsweeps', 'harmbatch'],
  }, 'each live rule in the card the issue\'s table gives it');
  const rules = Object.values(each).flat();
  assert.equal(new Set(rules).size, 56, `56 rules, none twice: ${rules}`);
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
  assert.deepEqual(heads(), ['9 rules · 3 sections · sample', [['Card checks', '5'], ['Mutation testing', '1'], ['Release test suite', '3']]]);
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
  // jsdom moves back and fires popstate in a later task: the event is the barrier.
  await new Promise((go) => { w.addEventListener('popstate', go, { once: true }); w.history.back(); });
  assert.deepEqual([new URL(w.location.href).searchParams.get('tab'), view(w), active(w)], ['overview', 'active', 'active'], 'the Live Floor view left');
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
