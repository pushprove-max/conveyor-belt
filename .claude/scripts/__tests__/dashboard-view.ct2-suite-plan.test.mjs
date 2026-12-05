// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › Test Map & Suite Speed view (index.html): the Suite speed box (#2067, parts/tests-suite.js):
// the newest whole-suite run, the CPU budget of the Target (min), the accelerator chips, Plan suite speedup (disabled
// with no Tests model), a running plan's bar, text, Stop and Copy, and the drawer of the newest plan that ended done,
// whose Apply and File are the only controls that send. Shared setup: dashboard-view.helpers.mjs (TA.snap()) and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, act, cases, TA } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { snap, tp, rec, type, said, reply, ID1 } = TA;
// v2's page at Tests › Test Map & Suite Speed, the view that shows the box.
const page = () => v2({ query: '?tab=tests&view=map' });
const PLAN_ID = 'aaaaaaaaaaa1';
const box = (w) => tp(w).querySelector('.tests-speed');
const SUITE = { time: '2026-11-20T00:00:00Z', cpu: 1500.5, wall: 488, files: 42 };
// This machine now: 4 cores, tmpfs on, no worker pool, the manifest cache off.
const NOW = { cores: 4, accelerators: { testTmpfs: { on: true, value: 'auto' }, 'test.poolCommand': { on: false, value: null },
  'test.cache': { on: false, value: 'off' } } };
const PLAN = {
  id: PLAN_ID, start: '2026-11-21T00:00:00Z', end: '2026-11-21T00:10:00Z', commit: 'abc', target: 10, skipped: [],
  accelerators: { testTmpfs: { on: false, value: false }, 'test.poolCommand': { on: false, value: null } },
  toggles: [{ setting: 'test.cache', value: 'manifest', reason: 'Skips the files whose inputs did not change.' },
    { setting: 'suiteAtOnce', value: '6', reason: 'Six files at once fit the cores.' }],
  cards: [{ n: 1, title: 'Pool the runner', wave: 2, depends: [2], saves: 120, body: 'Pool it.\n\n## Done when\n- pooled' },
    { n: 2, title: 'Share one fixture', wave: 1, depends: [], saves: 300, body: 'Make it once.\n\n## Done when\n- once' },
    { n: 3, title: 'Drop a sleep', wave: 1, depends: [], saves: 20, body: 'Drop it.\n\n## Done when\n- dropped' },
    { n: 4, title: 'Cache the build', wave: 1, depends: [], saves: 10, body: 'Cache it.\n\n## Done when\n- cached' }],
  filed: { 3: '#100' }, before: { time: '2026-11-20T00:00:00Z', wall: 900, cpu: 3000 }, landed: null,
};
// A snapshot of the Tests page with the timed full-suite run <suite>, the plan <plan> and this machine <now>
// (tests.suiteNow.run, tests.suitePlan, tests.suiteNow).
function withSuite(o = {}, { suite = SUITE, plan = PLAN, now = NOW } = {}) {
  const d = snap(o), t = d.panels.tests.data.tests;
  t.suitePlan = plan; t.suiteNow = now && { ...now, run: suite };
  return d;
}
const chips = (w) => Array.from(box(w).querySelectorAll('.tests-speed-chips > *'), (c) => c.textContent);

// Bugs it guards: with no whole-suite run the box showed made-up figures; on a fresh install (no plan, no Tests
// model) the Target had no CPU budget and the chips no state, as both were read only from a finished plan; the CPU
// budget did not follow the Target typed; after Apply the chips kept the state at the plan's start, not the one now;
// with no Tests model, Plan suite speedup could be clicked and sent a plan the build machine refuses, with no word of why.
test('v2 Suite speed: the run, the target and its CPU budget, the chips, and Plan disabled with no Tests model', () => {
  const w = page();
  deliver(w, withSuite({ model: null }, { suite: null, plan: null }));
  assert.ok(box(w), 'the Test Map & Suite Speed view has the Suite speed box');
  assert.equal(box(w).querySelector('.tests-speed-run').textContent, 'No full-suite run timed yet.');
  assert.equal(act(box(w), 'suite-target').value, '10', 'the target starts at 10 minutes');
  assert.equal(box(w).querySelector('.tests-speed-budget').textContent, 'CPU budget: 2400 CPU s (4 cores × 10 min).', 'with no plan, the budget is of the cores now');
  assert.deepEqual(chips(w), ['tmpfs: on', 'Worker pool: off', 'Manifest cache: off'], 'with no plan, the chips are the accelerators now');
  const plan = act(box(w), 'suite-plan');
  assert.equal(plan.disabled, true, 'Plan suite speedup is disabled with no Tests model');
  assert.equal(plan.nextElementSibling.textContent, 'Set the Tests model first.');
  plan.click();
  assert.equal(w.posts.length, 0, 'a click on the disabled button sends nothing');

  next(w, withSuite({ model: null }, { suite: null, plan: null, now: null }));
  assert.equal(box(w).querySelector('.tests-speed-budget').textContent, 'CPU budget: not known: the cores of this machine could not be read.');
  assert.deepEqual(chips(w), ['tmpfs: not known', 'Worker pool: not known', 'Manifest cache: not known']);

  // The plan's accelerators at its start (tmpfs off, no cache) differ from those now (tmpfs on, the cache applied).
  next(w, withSuite({ model: null }, { now: { cores: 4, accelerators: { ...NOW.accelerators, 'test.cache': { on: true, value: 'manifest' } } } }));
  // Its measures, each label and value, are in dashboard-view.ct2-tests-facts.test.mjs.
  assert.match(box(w).querySelector('.tests-speed-run').textContent, /^Latest full-suite runWall time8 min 8 sCPU1500\.5 sFiles42Ended/);
  assert.equal(box(w).querySelector('.tests-speed-budget').textContent, 'CPU budget: 2400 CPU s (4 cores × 10 min).');
  type(act(box(w), 'suite-target'), '5');
  assert.equal(box(w).querySelector('.tests-speed-budget').textContent, 'CPU budget: 1200 CPU s (4 cores × 5 min).', 'the budget follows the target typed');
  type(act(box(w), 'suite-target'), '0');
  assert.equal(box(w).querySelector('.tests-speed-budget').textContent, 'The target is a whole number of minutes from 1 to 1440.');
  assert.deepEqual(chips(w), ['tmpfs: on', 'Worker pool: off', 'Manifest cache: on'], 'the chips are the accelerators now, not the plan\'s at its start');
});

// Bug this guards (#2529): the Tests page did not say how long the newest full-suite run (a Board full run) waited
// for card test runs, so a run that gave way read as a slow suite.
test('v2 Suite speed: a run that waited for card test runs says for how long; one that did not, or a release\'s run, says nothing', () => {
  const w = page();
  const note = () => box(w).querySelector('[data-figure="yield"]');
  deliver(w, withSuite({ model: null }, { suite: { ...SUITE, yieldSec: 150 } }));
  assert.equal(note().textContent, 'Waited 2 min for card test runs to get a test slot');
  assert.equal(note().previousElementSibling, box(w).querySelector('.tests-speed-run'), 'the wait is under the run it is of');
  for (const yieldSec of [0, null, undefined, 'x', -5]) {
    next(w, withSuite({ model: null }, { suite: { ...SUITE, yieldSec } }));
    assert.equal(note(), null, `yieldSec ${String(yieldSec)} showed a wait`);
  }
});

// Bugs it guards: Plan suite speedup sent no target, or the default in place of the one typed; a running plan showed
// no bar, no text, no Stop or no Copy, or its Stop stopped another action.
test('v2 Suite speed: Plan sends the target, and a running plan shows its bar, text, Stop and Copy', async () => {
  const w = page();
  deliver(w, withSuite({}, { plan: null }));
  type(act(box(w), 'suite-target'), '7');
  w.reply = reply('0123456789ab');
  act(box(w), 'suite-plan').click();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.action, p.body.args]), [['suite-plan', ['--target', '7']]]);
  await settle();
  next(w, withSuite({ acts: [rec({ action: 'suite-plan', file: null, text: 'Reading the facts.\n' })] }, { plan: null }));
  const live = box(w).querySelector('.tests-speed-live');
  assert.ok(live, 'a running plan has its box');
  assert.equal(act(box(w), 'suite-plan'), null, 'no second Plan while one runs');
  const bar = live.querySelector('progress');
  assert.deepEqual([bar.max, bar.getAttribute('aria-label')], [900, 'Time used: Suite speed plan']);
  assert.equal(live.querySelector('pre.tests-out').textContent, 'Reading the facts.\n', 'the text so far shows as it comes');
  assert.ok(act(live, 'suite-copy'), 'Copy is offered');
  w.reply = reply('conveyor: stopped');
  act(live, 'suite-stop').click();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.action, p.body.args]), [['suite-plan', ['stop', ID1]]]);
  await settle();
});

// Bug it guards: a plan queued behind another action said only "Queued.", not how many actions wait before it, as
// the Tests page's other actions say (actNow(), parts/tests-mutation.js).
test('v2 Suite speed: a queued plan says how many actions wait before it', () => {
  const w = page();
  const first = rec({ id: 'bbbbbbbbbbb1', state: 'queued', asked: '2026-11-21T00:00:00Z' });
  const mine = rec({ action: 'suite-plan', file: null, state: 'queued', asked: '2026-11-21T00:01:00Z', text: '' });
  deliver(w, withSuite({ acts: [first, mine] }, { plan: null }));
  const live = box(w).querySelector('.tests-speed-live');
  assert.equal(live.querySelector('progress').getAttribute('aria-label'), 'Waiting: Suite speed plan');
  assert.equal(live.querySelector('.tests-box-head .board-from').textContent, 'Queued, 1 ahead');
});

// Bugs it guards: a box ticked or a text typed in the drawer changed a setting or filed a card; Apply sent a setting
// not checked, or File a card not selected (card 4, unticked), one filed before, or the plan's text in place of the
// one edited; the cards were not in their waves, or did not say what each saves; once the filed cards landed, the
// suite's times before and after were not shown, or a before time was shown with no full-suite run timed before the plan.
test('v2 Suite speed: the drawer\'s toggles and wave cards send only on Apply and File, with the boxes checked and the texts edited', async () => {
  const w = page();
  deliver(w, withSuite());
  const drawer = () => box(w).querySelector('.tests-speed-plan');
  assert.ok(drawer().open, 'the drawer is open');
  const toggles = () => Array.from(drawer().querySelectorAll('[data-act="suite-toggle"]'));
  assert.deepEqual(Array.from(drawer().querySelectorAll('.tests-speed-toggle'), (li) => li.textContent.trim()),
    ['test.cache to manifest: Skips the files whose inputs did not change.', 'suiteAtOnce to 6: Six files at once fit the cores.']);
  assert.equal(act(drawer(), 'suite-apply').textContent, 'Apply 2 settings');
  toggles()[1].click();
  assert.equal(act(drawer(), 'suite-apply').textContent, 'Apply 1 setting');
  const waves = Array.from(drawer().querySelectorAll('.tests-speed-wave'), (ul) => Array.from(ul.children, (li) => li.textContent.split(' CPU s saved')[0].trim()));
  assert.deepEqual(waves, [['Wave 1', '2. Share one fixture 300.0', '3. Drop a sleep 20.0', '4. Cache the build 10.0'], ['Wave 2', '1. Pool the runner 120.0']], 'the cards by wave, each with its saving');
  const card = (n) => drawer().querySelector(`.tests-speed-card[data-item="card:${n}"]`);
  assert.equal(act(card(3), 'suite-card').disabled, true, 'a card filed before cannot be chosen');
  assert.match(card(3).textContent, /Filed as #100/);
  assert.equal(act(drawer(), 'suite-file').textContent, 'File 3 selected cards');
  act(card(4), 'suite-card').click();
  assert.equal(act(drawer(), 'suite-file').textContent, 'File 2 selected cards');
  type(act(card(1), 'suite-card-title'), 'Pool the node runner');
  type(act(card(1), 'suite-card-body'), 'Pool it in one worker.\n\n## Done when\n- pooled');
  assert.equal(w.posts.length, 0, 'ticking a box or typing a text sends nothing');

  w.reply = reply('Set test.cache to manifest in the pack');
  act(drawer(), 'suite-apply').click();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.action, p.body.args]), [['suite-plan-apply', [PLAN_ID, 'test.cache']]]);
  await settle();
  w.reply = reply('Card 2: #101\nCard 1: #102');
  act(drawer(), 'suite-file').click();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.action, p.body.args]),
    [['suite-plan-file', [PLAN_ID, '--cards', '1,2', '--edit', '1', 'Pool the node runner', 'Pool it in one worker.\n\n## Done when\n- pooled']]]);
  await settle();
  assert.match(said(w), /^Filed: Card 2: #101 Card 1: #102/);

  const done = { ...PLAN, filed: { 1: '#102', 2: '#101', 3: '#100', 4: '#103' }, landed: '2026-11-25T00:00:00Z' };
  next(w, withSuite({}, { plan: done }));
  assert.equal(drawer().querySelector('.tests-speed-after').textContent, 'Its filed cards landed. The times after show once a full-suite run has run since.');
  next(w, withSuite({}, { suite: { ...SUITE, time: '2026-11-26T00:00:00Z', wall: 400, cpu: 1200 }, plan: { ...done, before: null } }));
  assert.equal(drawer().querySelector('.tests-speed-after').textContent, 'Its filed cards landed. No full-suite run was timed before the plan, so there are no times to compare.');
  // Bug (F2 of #2067's review): a release run started before the last card landed ends after it, on an older commit;
  // its end time was taken for a run of the cards. Only the plan's after (a run of a commit that holds them) counts.
  next(w, withSuite({}, { suite: { ...SUITE, time: '2026-11-26T00:00:00Z', wall: 400, cpu: 1200 }, plan: { ...done, after: null } }));
  assert.equal(drawer().querySelector('.tests-speed-after').textContent, 'Its filed cards landed. The times after show once a full-suite run has run since.');
  next(w, withSuite({}, { plan: { ...done, after: { time: '2026-11-26T00:00:00Z', wall: 400, cpu: 1200 } } }));
  assert.equal(drawer().querySelector('.tests-speed-after').textContent, 'Full suite, before → after its cards: wall 15 min 0 s → 6 min 40 s · CPU 3000.0 → 1200.0 CPU s.');
  assert.equal(act(drawer(), 'suite-file').disabled, true, 'with every card filed, File is disabled');
});
