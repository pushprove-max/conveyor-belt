// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Benchmarks workspace (issue 2786) on its page, in jsdom: the 7 views of panels/bench.js picked from
// the view ribbon, with the view, the task and Compare's two sides kept in the address (?view=, ?task=, ?cmpa=, ?cmpb=),
// so a reload, Back and a return to the destination show them again, and the views drawn in place; the moves within a
// view (Jump to, the Task page's Back and Switch task, the Events tail through a redraw); and Archive, Restore and
// Delete of runs in the Scoreboard's run history, with the diffs Compare and Versions ask for again after them. The
// views' figures, gating and states are dashboard-view.ct2-bench-2.test.mjs's to dashboard-view.ct2-bench-5.test.mjs's
// and dashboard-view.ct2-bench-plan.test.mjs's. Shared setup: dashboard-view.helpers.mjs
// (BH) and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { settle, act, cases, next, full, refresh, clone, read, BH, countTiles } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { bp, page } = BH;
const query = (w) => new URL(w.location.href).searchParams;
const shown = (w) => page(w).dataset.page;
const picked = (w) => Array.from(w.document.querySelectorAll('#subribbon [data-sub][aria-selected="true"]'), (b) => b.dataset.sub);
const vk = (w) => page(w).querySelector('.bench-vk').textContent;
// The third task of the study, which is not the Task page's first pick (the first shared task).
const third = (set) => set.shows[BH.STUDY].tasks[2].id;
// index.html opened at address q (its search) with set served (BH.open), its reads answered.
async function opened(set, q) {
  const w = v2({ query: q });
  const d = BH.open(w, set);
  await settle(); await settle();
  return { w, d };
}

// Bug it catches: a reload showed the Scoreboard and Compare's default sides (the Conveyor arm and Claude alone), as
// the page kept the view and the sides in memory alone; and a side picked was not put in the address.
test('Reload at ?view=compare with two sides: Compare shows them, the ribbon has Compare picked, a new side goes in the address', async () => {
  const [a, b, c] = [2, 3, 4].map((i) => `arm:${BH.ARMS[i][0]}`);
  const { w } = await opened(BH.study(), `?tab=bench&view=compare&cmpa=${a}&cmpb=${b}`);
  assert.deepEqual([shown(w), picked(w)], ['compare', ['compare']], w.location.href);
  assert.deepEqual([act(bp(w), 'cmp-a').value, act(bp(w), 'cmp-b').value], [a, b], 'the sides of the address');
  const sel = act(bp(w), 'cmp-b');
  sel.value = c;
  sel.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.deepEqual([query(w).get('view'), query(w).get('cmpa'), query(w).get('cmpb')], ['compare', a, c], w.location.href);
});

// Bug it catches: a link with the destination's name for its tab (?tab=benchmarks, not app.js's tab bench) opened Live
// Floor and lost its view, as app.js knows no tab of that name.
test('A link at ?tab=benchmarks&view=compare opens Benchmarks at Compare', async () => {
  const { w } = await opened(BH.study(), '?tab=benchmarks&view=compare');
  assert.deepEqual([w.document.querySelector('#top-nav [aria-current="page"]')?.id, shown(w), picked(w)], ['nav-benchmarks', 'compare', ['compare']], w.location.href);
  assert.deepEqual([query(w).get('tab'), query(w).get('view')], ['bench', 'compare'], 'the address in the form the Board writes');
});

// Bug it catches: a reload at a task showed the first shared task, not the one opened.
test('Reload at ?view=task&task=<the third task>: the Task page shows that task', async () => {
  const set = BH.study(), id = third(set);
  const { w } = await opened(set, `?tab=bench&view=task&task=${id}`);
  assert.deepEqual([shown(w), picked(w)], ['task', ['task']]);
  assert.match(vk(w), new RegExp(` · ${id}$`), 'the task of the address');
});

// Back to the place before, once the page has drawn it.
async function back(w) {
  const popped = new Promise((ok) => w.addEventListener('popstate', ok, { once: true }));
  w.history.back();
  await popped;
  await settle();
}
// Bug it catches: the Task page's Back button named the page the last task was opened from, not the one of the task
// Back restored: Back to a Task page opened at once said Back to Task Map, after a task opened from the map.
test('Task page, Task Map, a square, Back twice: the first Task page says Back to Scoreboard; Forward twice: Back to Task Map', async () => {
  const set = BH.study(), id = third(set);
  const { w } = await opened(set, '?tab=bench&view=task');
  const label = () => act(bp(w), 'task-back').textContent;
  assert.equal(label(), '← Back to Scoreboard');
  $(w, '#sub-map').click();
  await settle();
  act(bp(w), `sq-${id}`).click();
  await settle();
  assert.equal(label(), '← Back to Task Map', 'a task opened from the map');
  await back(w);
  await back(w);
  assert.deepEqual([shown(w), label()], ['task', '← Back to Scoreboard'], `Back twice: ${w.location.href}`);
  for (let i = 0; i < 2; i += 1) {
    const popped = new Promise((ok) => w.addEventListener('popstate', ok, { once: true }));
    w.history.forward();
    await popped;
    await settle();
  }
  assert.deepEqual([shown(w), query(w).get('task'), label()], ['task', id, '← Back to Task Map'], `Forward twice: ${w.location.href}`);
});

// Bugs it catches: a view the panel opened (a square of the Task Map) left the ribbon and the address on the view
// before, so a reload lost the task; the task opened took the Task Map's place in Back (params() in place, not a new
// place), so Back skipped the map; and Back to an address with no task kept the task opened later, not the first
// shared task a reload of that address shows.
test('From the Task page with no task named: Task Map, a square, Back shows the Task Map, Back again the first shared task', async () => {
  const set = BH.study(), id = third(set), first = set.shows[BH.STUDY].tasks[0].id;
  const { w } = await opened(set, '?tab=bench&view=task');
  assert.match(vk(w), new RegExp(` · ${first}$`), 'no task in the address: the first shared task');
  $(w, '#sub-map').click();
  await settle();
  act(bp(w), `sq-${id}`).click();
  await settle();
  assert.deepEqual([shown(w), picked(w), query(w).get('view'), query(w).get('task')], ['task', ['task'], 'task', id], w.location.href);
  await back(w);
  assert.deepEqual([shown(w), picked(w), query(w).get('view'), query(w).get('task')], ['map', ['map'], 'map', null], `Back: ${w.location.href}`);
  await back(w);
  assert.deepEqual([shown(w), picked(w), query(w).get('task')], ['task', ['task'], null], `Back again: ${w.location.href}`);
  assert.match(vk(w), new RegExp(` · ${first}$`), 'the address names no task: the first shared task, not the one opened later');
});

// Bugs it catches: a side picked wrote both of Compare's parameters with the same side, while Compare showed another
// in the second picker (defaults() ran only at the draw after); and Back to an address with no sides kept the side
// picked later.
test('Compare: the second side picked as the first is another in the picker and the address alike; Back gives the sides Compare picks', async () => {
  const { w } = await opened(BH.study(), '?tab=bench&view=compare');
  const sides = () => [act(bp(w), 'cmp-a').value, act(bp(w), 'cmp-b').value];
  const [a, b] = sides(), c = `arm:${BH.ARMS[4][0]}`;
  assert.notEqual(a, b, 'two sides to start with');
  const pick = (v) => { const sel = act(bp(w), 'cmp-b'); sel.value = v; sel.dispatchEvent(new w.Event('change', { bubbles: true })); };
  pick(a);
  await settle();
  assert.deepEqual([query(w).get('cmpa'), query(w).get('cmpb')], sides(), `the address has the sides shown: ${w.location.href}`);
  assert.notEqual(query(w).get('cmpa'), query(w).get('cmpb'), 'never one side twice');
  pick(c);
  await settle();
  assert.deepEqual(sides(), [a, c]);
  await back(w);
  await back(w);
  assert.deepEqual([query(w).get('cmpa'), query(w).get('cmpb')], [null, null], w.location.href);
  assert.deepEqual(sides(), [a, b], 'no sides in the address: the ones Compare picks, not the one picked later');
});

// Bug it catches: a side picked wrote the address but not the sides last read from it (B.cmp.at), so Back to an
// address with no sides read as unchanged and Compare kept the side picked later.
test('Compare with no sides in the address: one other second side picked, Back gives the sides Compare picks', async () => {
  const { w } = await opened(BH.study(), '?tab=bench&view=compare');
  const sides = () => [act(bp(w), 'cmp-a').value, act(bp(w), 'cmp-b').value];
  const [a, b] = sides(), c = `arm:${BH.ARMS[4][0]}`;
  assert.notEqual(c, b, 'a side other than the one Compare picks');
  const sel = act(bp(w), 'cmp-b');
  sel.value = c;
  sel.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.deepEqual(sides(), [a, c]);
  await back(w);
  assert.deepEqual([query(w).get('cmpa'), query(w).get('cmpb')], [null, null], w.location.href);
  assert.deepEqual(sides(), [a, b], 'no sides in the address: the ones Compare picks, not the one picked later');
});

// Bug it catches: Wrap on a log's terminal box acted on a box the redraw left out of the page (patch() kept the box
// shown and gave it the new box's handler), so a press after the patch opened did nothing to the log in view.
test('Task: Wrap on a log stays on through a redraw, and a press after it unwraps the log in view', async () => {
  const set = BH.study(), id = third(set);
  set.shows[BH.STUDY].tasks[2].cells.filter((c) => c.arm.startsWith('conveyor')).forEach((c, i) => { c.log = `loop output ${i}`; });
  const { w } = await opened(set, `?tab=bench&view=task&task=${id}`);
  act(bp(w), 'open-logs').click();
  const body = () => page(w).querySelector('.bench-log .term-body'), wrap = () => page(w).querySelector('.bench-log .term-wrap');
  wrap().click();
  assert.equal(body().classList.contains('wrap'), true, 'Wrap wraps the log');
  act(bp(w), 'open-patch').click();
  assert.deepEqual([body().classList.contains('wrap'), wrap().textContent], [true, 'No wrap'], 'the redraw keeps Wrap as set');
  wrap().click();
  assert.deepEqual([body().classList.contains('wrap'), wrap().textContent], [false, 'Wrap'], 'the press acts on the log in view');
});

// Bugs it catches: the shell wrote ?view=score for an address with no view, so a run going did not open the Live Run;
// a view picked from the ribbon on Benchmarks drew no panel (app.js draws none for a tab that stays); and a return to
// Benchmarks from another destination opened the Live Run again, not the view left.
test('A run going, no view in the address: the Live Run; a view of the ribbon shows its page and stays through another destination', async () => {
  const { w } = await opened(BH.live(), '?tab=bench');
  assert.deepEqual([shown(w), picked(w), query(w).get('view')], ['run', ['run'], 'run'], w.location.href);
  $(w, '#sub-versions').click();
  await settle();
  assert.deepEqual([shown(w), picked(w), query(w).get('view')], ['versions', ['versions'], 'versions']);
  $(w, '#nav-live').click();
  await settle();
  $(w, '#nav-benchmarks').click();
  await settle();
  assert.deepEqual([shown(w), picked(w), query(w).get('view')], ['versions', ['versions'], 'versions'], `back on Benchmarks: ${w.location.href}`);
});

// Bug it catches: the task and the sides of one project stayed in the address when another project was picked, so its
// Task page and Compare opened on names the other project has not.
test('Another project steered: the view, the task and the sides of the one before leave the address', async () => {
  const set = BH.study(), id = third(set);
  const { w, d } = await opened(set, `?tab=bench&view=task&task=${id}&cmpa=arm:solo&cmpb=arm:conveyor`);
  const b = d.panels.bench.data;
  Object.assign(b, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...JSON.parse(JSON.stringify(b)), repo: 'widgetshop' } } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  next(w, d);
  await settle();
  $(w, '#sub-versions').click();  // a new place in Back: the task link stays the one before
  await settle();
  w.document.querySelector('#steer [data-project="widgetshop"]').click();
  await settle(); await settle();
  assert.deepEqual(['view', 'task', 'cmpa', 'cmpb'].map((k) => query(w).get(k)), ['score', null, null, null], w.location.href);
  assert.deepEqual([shown(w), picked(w)], ['score', ['score']], 'the page is chosen again: no run goes, so the Scoreboard');
  // Bug it catches: Back to the first project's task cleared that address too (any change of project did), so the
  // task opened there was lost.
  await back(w);
  assert.deepEqual([query(w).get('view'), query(w).get('task'), shown(w)], ['task', id, 'task'], `Back to the first project: ${w.location.href}`);
  assert.match(vk(w), new RegExp(` · ${id}$`), 'its task again');
});

// Bug it catches: the address the panel last left (B.seen) had no project and no place in Back, so Back from the
// second project's Scoreboard to the first one's, an address of the same page, read as a project steered in place: the
// page was chosen again, and the first project, with a run going, opened the Live Run, not its Scoreboard.
test('Back to a project\'s Scoreboard from the same page of another project steered to keeps the Scoreboard', async () => {
  const set = BH.live();
  const { w, d } = await opened(set, '?tab=bench&view=score');
  const b = d.panels.bench.data, other = JSON.parse(JSON.stringify(b));
  other.bench.live = null;
  Object.assign(b, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...other, repo: 'widgetshop' } } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  next(w, d);
  await settle();
  assert.equal(shown(w), 'score', 'the view of the address, with a run going');
  $(w, '#sub-versions').click();
  await settle();
  w.document.querySelector('#steer [data-project="widgetshop"]').click();
  await settle(); await settle();
  assert.deepEqual([query(w).get('repo'), query(w).get('view'), shown(w)], ['widgetshop', 'score', 'score'], w.location.href);
  await back(w);
  assert.deepEqual([query(w).get('repo'), query(w).get('view'), shown(w), picked(w)], [null, 'score', 'score', ['score']], `Back to the first project: ${w.location.href}`);
});

// A stylesheet rule, with no layout in jsdom to show it: the panel's own row of 7 page buttons is hidden on index.html,
// where the ribbon's tabs are the views (the mockup draws one row). Bug it catches: two rows of the same 7 views.
test('index.html hides the panel\'s own page buttons: the ribbon is the one row of views', () => {
  assert.match(read('ct-shell.css'), /^\.ct \.bench-pnav \{ display: none; \}$/m);
});

// The views drawn in place (#1940, part 6 of #1930; panels/bench.js draw, ctx.patch): when the workspace reads its
// runs again, each arm's row of Plan a Run (by its arm) stays the node it is and shows its new state, only the arms
// that came or left are added or taken out, and no replaceChildren is called on the panel's body or a kept row. Bug
// it catches: each draw built the whole view anew, so it flashed and the row the owner was on lost the focus. (A new
// run shows "Reading the run …" until its tasks are read: a state of the page, drawn anew, so the arms are the rows
// here.) The other panels of #1940: dashboard-inplace.test.mjs.
const rowsOf = (body) => new Map(Array.from(body.querySelectorAll('tr[data-arm]'), (n) => [n.dataset.key, n]));
// Each call of replaceChildren on a node on the page from now on: the node it was called on.
function spy(w) {
  const own = w.Element.prototype.replaceChildren, on = [];
  w.Element.prototype.replaceChildren = function (...a) { if (this.isConnected) on.push(this); return own.apply(this, a); };
  return on;
}
// A snapshot whose guard moved: the workspace reads its runs again (readHist) and draws what it read.
async function reread(w, d, n) {
  const x = clone(d);
  x.panels.bench.data.guard = { moved: n };
  next(w, x);
  await settle(); await settle();
}
const where = (n) => n.className || n.tagName;

test('bench: runs read again keep each arm row in place, and add and take out only the arms that came or left', async () => {
  const set = BH.few(), { w, d } = await opened(set, '?tab=bench&view=plan');
  const body = bp(w).querySelector('.panel-body'), was = rowsOf(body);
  assert.ok(was.size >= 2 && was.has('arm:solo'), `Plan a Run lists the arms, solo among them: ${[...was.keys()]}`);
  const name = was.get('arm:conveyor').children[1], calls = spy(w);
  const inKept = (n) => n === body || [...was.values()].some((row) => row.contains(n));

  // The Conveyor arm's check expired: each row and the arm's name cell stay the nodes they were, with its new state.
  set.hist.arms = set.hist.arms.map((a) => (a.name === 'conveyor' ? { ...a, state: 'expired' } : a));
  await reread(w, d, 1);
  const now = rowsOf(body);
  assert.deepEqual([...now.keys()], [...was.keys()], 'the same arms');
  for (const [k, row] of was) assert.equal(now.get(k), row, `the row of ${k} is the node it was`);
  assert.equal(was.get('arm:conveyor').children[1], name, 'the name cell of the row kept is the node it was');
  assert.match(was.get('arm:conveyor').textContent, /expired/, `the row kept shows its new state: ${was.get('arm:conveyor').textContent}`);
  assert.deepEqual(calls.filter(inKept).map(where), [], 'no replaceChildren on the body or a kept row');

  // One arm leaves and one comes: only those rows change, and no node is taken out and put back.
  calls.length = 0;
  const removed = [], moves = new w.MutationObserver((ms) => ms.forEach((m) => removed.push(...m.removedNodes)));
  moves.observe(body, { childList: true, subtree: true });
  set.hist.arms = set.hist.arms.filter((a) => a.name !== 'solo').concat({ ...set.hist.arms.find((a) => a.name === 'solo'), name: 'solo-haiku', label: 'solo-haiku' });
  await reread(w, d, 2);
  removed.push(...moves.takeRecords().flatMap((m) => Array.from(m.removedNodes)));
  assert.deepEqual(removed.filter((n) => n.isConnected).map(where), [], 'no node is moved when arms come and leave');
  const after = rowsOf(body), keys = [...after.keys()];
  assert.deepEqual(keys.filter((k) => !was.has(k)), ['arm:solo-haiku'], `only the arm that came is added: ${keys}`);
  assert.deepEqual([...was.keys()].filter((k) => !after.has(k)), ['arm:solo'], `only the arm that left is taken out: ${keys}`);
  for (const [k, row] of after) if (was.has(k)) assert.equal(row, was.get(k), `the row of ${k} is the node it was`);
  assert.deepEqual(calls.filter(inKept).map(where), [], 'no replaceChildren on the body or a kept row');
});

// Bug it catches: a Scoreboard table row with no run, arm or task id (the few-tasks tables) was matched by place, so
// when the first arm left, its node was given the next arm's figures and the next arm's node was taken out.
test('bench: when the first arm of a Scoreboard table leaves, each arm row after it stays the node it was', async () => {
  const set = BH.few(), { w, d } = await opened(set, '?tab=bench&view=score');
  const body = bp(w).querySelector('.panel-body'), rows = () => Array.from(body.querySelectorAll('table:not(.bench-leader) tr[data-key^="row:"]'));
  const was = rows(), gone = 'conveyor-codex-claude';
  assert.equal(was[0] && was[0].dataset.key, 'row:Conveyor, Codex builds v1.7.0', `the first row is the arm that leaves: ${was.map((r) => r.dataset.key)}`);
  set.hist.runs.forEach((r) => { r.arms = r.arms.filter((a) => a !== gone); r.cols = r.cols.filter((c) => c.arm !== gone); });
  await reread(w, d, 3);
  const now = rows();
  assert.deepEqual(now.map((r) => r.dataset.key), was.slice(1).map((r) => r.dataset.key), 'only the arm that left is taken out');
  now.forEach((r, i) => assert.equal(r, was[i + 1], `the row ${r.dataset.key} is the node it was`));
});

// ---- Moves within a view: the Scoreboard's Jump to row (parts/bench-score.js jumps()), the Task page's Back to the
// view the task was opened from and Switch task (parts/bench-run.js taskNav()), and the Live Run's Events tail through
// a redraw (tail()).
const text = (el) => el.textContent.replace(/\s+/g, ' ').trim();
// The view p (a key of DASH_BENCH_PAGES) picked from the view ribbon.
const go = (w, p) => $(w, `#sub-${p}`).click();
// index.html at Benchmarks with set served (BH.open), its reads answered; at the view p, picked from the ribbon, when given.
async function at(set, p) {
  const w = v2({ query: '?tab=bench' });
  BH.open(w, set);
  await settle(); await settle();
  if (p) { go(w, p); await settle(); await settle(); }
  return w;
}

// Bug it catches: the Scoreboard went from its figures straight to the Leaderboard, with no Jump to row, so a reader
// scrolled the whole page to reach Run history; and a jump to Run history left the fold shut.
test('Scoreboard, 7 arms on 50 tasks: the Jump to row lists the 7 sections, and each button scrolls to its section', async () => {
  const w = await at(BH.study());
  const scrolled = [];
  w.Element.prototype.scrollIntoView = function () { scrolled.push(this); };
  const nav = page(w).querySelector('nav.bench-jumps');
  assert.ok(nav, 'a Jump to row');
  assert.equal(nav.nextElementSibling.querySelector('.bench-h')?.firstChild.textContent, 'Leaderboard', 'just before the Leaderboard');
  assert.deepEqual(Array.from(nav.querySelectorAll('button'), (b) => b.textContent),
    ['Leaderboard', 'Value & Pareto', 'Hidden Tests', 'Patch Quality', 'LOC & Effort', 'Losses & Agreement', 'Run History']);
  assert.deepEqual(countTiles(nav.lastElementChild), ['50 shared tasks', '7 arms'], 'the shared tasks and the arms as count tiles');
  // Each button against the heading of the section it scrolls to: a section with no scroll target scrolls nowhere.
  const heads = [['leaderboard', /^Leaderboard/], ['value', /^Value: resolve rate/], ['hidden', /^Hidden tests/],
    ['patch', /^Patch quality/], ['loc', /^Lines of code/], ['losses', /^Where Conveyor loses tasks/]];
  heads.forEach(([k, re]) => {
    scrolled.length = 0;
    act(bp(w), `jump-${k}`).click();
    assert.equal(scrolled.length, 1, `jump-${k} scrolls once`);
    assert.match(scrolled[0].querySelector('.bench-h')?.textContent || '', re, `jump-${k} scrolls to its section`);
  });
  const fold = page(w).querySelector('details[data-fold="history"]');
  assert.equal(fold.open, false, 'Run history starts folded');
  act(bp(w), 'jump-history').click();
  assert.deepEqual([scrolled.pop(), fold.open], [fold, true], 'Run History opens the fold it scrolls to');
});

// Bug it catches: the Task page had no Back to the view the task was opened from and no Switch task, so a task opened
// from the Task Map left only the browser's Back, and another task meant a trip back to the map.
test('Task opened from the Task Map: Back to Task Map opens the map, and Switch task shows the task picked', async () => {
  const set = BH.study(), tasks = set.shows[BH.STUDY].tasks, id = tasks[2].id, other = tasks[4].id;
  const w = await at(set, 'map');
  act(bp(w), `sq-${id}`).click();
  await settle();
  assert.equal(shown(w), 'task');
  const sw = act(bp(w), 'task-switch');
  assert.equal(sw.value, id, 'the switcher has the task shown');
  assert.ok(Array.from(sw.options, (o) => o.value).includes(other), 'and the other shared tasks');
  sw.value = other;
  sw.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.match(vk(w), new RegExp(` · ${other}$`), 'Switch task shows the task picked');
  const back = act(bp(w), 'task-back');
  assert.equal(back.textContent, '← Back to Task Map', 'a switch keeps the view the task was opened from');
  back.click();
  await settle();
  assert.equal(shown(w), 'map');
});

// Bug it catches: a redraw for a new event kept the Events tail box in view but bound its Wrap to the new box, which
// the patch left out of the page, so Wrap did nothing to the lines in view.
test('Live Run, a new event redraws the Events tail: Wrap then wraps the lines in view', async () => {
  const set = BH.live();
  const w = await at(set);
  const lines = () => page(w).querySelectorAll('.bench-tail .t-txt').length;
  assert.equal(lines(), 3);
  set.shows[BH.LIVE].tail.push({ at: set.shows[BH.LIVE].tail[2].at, arm: 'conveyor', task: BH.LIVE_TASKS[11], event: 'Running agent' });
  set.live = { ...set.live, seq: set.live.seq + 1 };
  refresh(w);
  BH.open(w, set);
  await settle(); await settle();
  assert.equal(lines(), 4, 'the redraw has the new event');
  page(w).querySelector('.bench-tail .term-wrap').click();
  assert.equal(page(w).querySelector('.bench-tail .term-body').classList.contains('wrap'), true, 'Wrap wraps the lines in view');
});

// Bug it catches: with no view the task was opened from (the Task page opened at once, as a reload or a link does),
// Back had no view to name; the mockup's is the Scoreboard.
test('Task opened with no view before it: Back to Scoreboard opens the Scoreboard', async () => {
  // Opened at its address, as a link does: a load at ?tab=bench and a click on the ribbon's Task has the Scoreboard before it.
  const { w } = await opened(BH.study(), '?tab=bench&view=task');
  assert.deepEqual([shown(w), w.history.length], ['task', 1], 'the Task page is the first page drawn');
  const back = act(bp(w), 'task-back');
  assert.equal(back.textContent, '← Back to Scoreboard');
  back.click();
  await settle();
  assert.equal(shown(w), 'score');
});

// ---- Archive, Restore and Delete of runs (#1053), in the Scoreboard's run history (folded at the foot of the view,
// for any number of shared tasks). Each sends `bench swe runs archive | restore | delete <id>...`; an archived run
// leaves the figures and stays in the run history, marked; Delete takes one confirm that names the runs; a run that has
// not ended has both off.
const { OLDS, STUDY } = BH;
const tickRun = (w, id) => { const b = act(bp(w), `pick-${id}`); b.checked = !b.checked; b.dispatchEvent(new w.Event('change')); };
const V14 = OLDS[4][1];
// The requests sent since the last call, as their args, without the diffs that Versions and Compare ask for by themselves.
const sent = (w) => w.posts.splice(0).map((p) => p.body.args).filter((a) => a[0] !== 'diff');
// The runs' lines of the set served changed as `over` says (by run id), as the history reads after an action: BH.open
// serves the set's history as it is at each read.
const mark = (set, over) => { set.hist.runs = set.hist.runs.map((r) => ({ ...r, ...(over[r.id] || {}) })); };
// A snapshot of the set's live run, versions and drift with the control guard at guard: the workspace reads its runs again.
function guarded(w, set, guard) {
  const d = full();
  Object.assign(d.panels.bench.data.bench, { live: set.live, versions: set.versions });
  Object.assign(d.panels.bench.data, { drift: set.drift, guard });
  next(w, d);
}

// Bug it guards: the rebuilt tab had no History, so a failed or test run stayed in the figures for good. In the
// Scoreboard's run history (folded, kept open through a redraw), Archive of a run ticked sends `bench swe runs archive
// <id>`; once the history reads it archived, it is marked there and leaves the Versions trend, and Restore of it brings it back.
test('Scoreboard run history: Archive takes a run out of the figures and marks it archived; Restore brings it back', async () => {
  const set = BH.study(), w = await at(set);
  const fold = page(w).querySelector('details.bench-history');
  fold.open = true; fold.dispatchEvent(new w.Event('toggle'));
  tickRun(w, V14);
  const bar = () => page(w).querySelector('.bench-history .bench-selbar');
  assert.equal(page(w).querySelector('details.bench-history').open, true, 'the fold stays open through the redraw');
  assert.deepEqual(Array.from(bar().children, text), ['1 run selected', 'Archive', 'Delete', 'Clear']);
  w.reply = BH.reply(`conveyor: archived ${V14}.`);
  act(bar(), 'archive-runs').click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'bench', args: ['runs', 'archive', V14], repo: 'sample' }]);
  mark(set, { [V14]: { archived: '2026-11-09T10:00:00Z' } });
  await settle(); await settle();
  assert.equal(text(page(w).querySelector('.bench-history .bench-said')), `Archived ${V14}.`);
  assert.match(text(page(w).querySelector(`.bench-history tr[data-run="${V14}"]`)), /done archived/);
  assert.equal(bar(), null, 'the run archived is no longer ticked');
  go(w, 'versions');
  assert.ok(!Array.from(page(w).querySelectorAll('.bench-versions tbody tr'), (r) => r.firstChild.textContent).includes('v1.4.0'), 'an archived run is in no figure');
  go(w, 'score');
  tickRun(w, V14);
  w.reply = BH.reply(`conveyor: restored ${V14}.`);
  act(bar(), 'restore-runs').click();
  assert.deepEqual(sent(w), [['runs', 'restore', V14]], 'an archived run offers Restore');
  mark(set, { [V14]: { archived: undefined } });
  await settle(); await settle();
  go(w, 'versions');
  assert.equal(page(w).querySelector('.bench-versions tbody tr').firstChild.textContent, 'v1.4.0', 'the run restored is back in the figures');
});

// Bug it guards: the owner keeps Archive, Restore, Delete and the "archived" chip on the run history (#1216); a run
// already archived shows the chip, and ticked it offers Restore and Delete (not Archive), each sending its request.
test('Scoreboard, a run archived: its row shows the archived chip, and ticked it offers Restore and Delete, each sending its request', async () => {
  const w = await at(BH.study()), id = BH.ARCHIVED;
  assert.deepEqual(Array.from(page(w).querySelectorAll(`.bench-history tr[data-run="${id}"] .chip`), text), ['done', 'archived']);
  assert.equal(Array.from(page(w).querySelectorAll('.bench-history tbody .chip'), text).filter((t) => t === 'archived').length, 1, 'only the run archived has the chip');
  tickRun(w, id);
  const bar = () => page(w).querySelector('.bench-history .bench-selbar');
  assert.deepEqual(Array.from(bar().children, text), ['1 run selected', 'Restore', 'Delete', 'Clear']);
  w.reply = BH.reply(`conveyor: restored ${id}.`);
  act(bar(), 'restore-runs').click();
  assert.deepEqual(sent(w), [['runs', 'restore', id]]);
  await settle(); await settle();
  tickRun(w, id);
  const del = act(bar(), 'delete-runs');
  del.click(); w.reply = BH.reply(`conveyor: deleted ${id}.`); del.click();
  assert.deepEqual(sent(w), [['runs', 'delete', id]], 'Delete sends its request after the second click');
});

// Bug it guards: runs could not be deleted, one or several at once. Delete of two runs ticked asks once, in words that
// name both and say a result another run shows stays (history's shared), then sends one request for both. A result only
// the runs ticked show is not counted as staying.
test('Scoreboard run history: Delete of two runs ticked takes one confirm that names them and the result that stays', async () => {
  const set = BH.study(), [a, b] = [OLDS[3][1], V14];
  mark(set, { [a]: { shared: { 'k/t-1': [b], 'k/t-2': [STUDY] } }, [b]: { shared: { 'k/t-1': [a] } } });
  const w = await at(set);
  tickRun(w, a); tickRun(w, b);
  const del = page(w).querySelector('.bench-history .bench-selbar [data-act="delete-runs"]');
  del.click();
  assert.deepEqual(w.posts, [], 'the first click sends nothing');
  assert.equal(del.textContent, `Click again: delete ${a} and ${b} (1 result another run shows stays; the rest goes)`);
  // Bug it guards: the button's own aria-label ('Delete <runs>') hid the confirm, so a screen reader never heard the
  // shared-result warning.
  assert.equal(del.getAttribute('aria-label'), del.textContent, 'a screen reader hears the confirm, not "Delete <runs>"');
  w.reply = BH.reply(`conveyor: deleted ${a}, ${b}; 1 result stays: another run shows it.`);
  del.click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args), [['runs', 'delete', a, b]], 'one request deletes both');
  set.hist.runs = set.hist.runs.filter((r) => r.id !== a && r.id !== b);
  await settle(); await settle();
  assert.equal(text(page(w).querySelector('.bench-history .bench-said')), `Deleted ${a}, ${b}; 1 result stays: another run shows it.`);
  assert.deepEqual(Array.from(page(w).querySelectorAll('.bench-history tbody tr'), (r) => r.dataset.run), [STUDY, ...OLDS.slice(0, 3).map(([, id]) => id), BH.ARCHIVED]);
});

// Bug it guards: Compare kept the diff of a pair while the Board was open, through a Delete of the run whose results it
// read, so a new run under the same results key showed the deleted run's reading. After a Delete, Compare asks again.
test('Scoreboard run history: after a Delete, Compare asks for the diff of a pair it read before', async () => {
  const set = BH.study(), w = await at(set, 'compare');
  const diffs = () => w.posts.splice(0).map((p) => p.body.args).filter((a) => a[0] === 'diff');
  assert.equal(diffs().length, 1, 'Compare asks for its pair once');
  go(w, 'score'); go(w, 'compare'); await settle(); await settle();
  assert.deepEqual(diffs(), [], 'a second draw of the pair asks for nothing');
  go(w, 'score');
  tickRun(w, V14);
  const del = act(page(w).querySelector('.bench-history .bench-selbar'), 'delete-runs');
  del.click(); w.reply = BH.reply(`conveyor: deleted ${V14}.`); del.click();
  set.hist.runs = set.hist.runs.filter((r) => r.id !== V14);
  await settle(); await settle();
  go(w, 'compare'); await settle(); await settle();
  assert.equal(diffs().length, 1, 'the pair read before the Delete is asked for again');
});

// Bug it guards: a run deleted on the build machine (`bench swe runs delete`, not the Board's Delete) left Compare's
// diffs kept, so a new run under the same results key showed the deleted run's reading. A history read that finds a
// run gone asks again; one that finds every run still there asks for nothing.
test('Compare: a history read with a run gone from the build machine asks for the diff again', async () => {
  const set = BH.study(), w = await at(set, 'compare');
  const diffs = () => w.posts.splice(0).map((p) => p.body.args).filter((a) => a[0] === 'diff');
  assert.equal(diffs().length, 1, 'Compare asks for its pair once');
  const again = async (guard) => { guarded(w, set, guard); await settle(); await settle(); };
  await again(1);
  assert.deepEqual(diffs(), [], 'a history read with every run still there asks for nothing');
  // A new object, as each read of the server's history is: the Board's kept history must not change with it.
  set.hist = { ...set.hist, runs: set.hist.runs.filter((r) => r.id !== V14) };
  await again(2);
  assert.equal(diffs().length, 1, `the history read without ${V14} asks for the pair again`);
});

// Bug it guards: Compare kept a diff of a pair that had every reading, and a later run that added a flipped task under the
// same results keys showed that task's reading as "not kept" until a picker changed: the diff read before the run has no
// entry for it. A flipped task no ask of the pair named asks once more; a redraw after that asks for nothing.
test('Compare: a later run that adds a flipped task under keys already read asks for the diff again', async () => {
  const set = BH.study(), w = await at(set, 'compare'), arms = ['conveyor', 'conveyor-codex-claude'], [NEW, NEW2] = BH.ORDER.slice(50, 52);
  const diffs = () => w.posts.splice(0).map((p) => p.body.args).filter((a) => a[0] === 'diff');
  const flipsTable = () => Array.from(page(w).querySelectorAll('.bench-flips tbody tr'), (r) => [r.dataset.task, text(r.lastElementChild)]);
  const answer = (ids) => BH.reply(JSON.stringify({ flipped: ids.map((task) => ({ task, a: { resolved: true }, b: { resolved: false }, reading: `Read ${task}.` })) }));
  diffs();
  w.reply = answer([BH.TASKS[35], BH.TASKS[36]]);
  const b = act(bp(w), 'cmp-b'); b.value = 'arm:conveyor-codex-claude'; b.dispatchEvent(new w.Event('change'));
  await settle(); await settle();
  assert.equal(diffs().length, 1, 'the picked pair is asked for once');
  assert.deepEqual(flipsTable(), [[BH.TASKS[35], `Read ${BH.TASKS[35]}.`], [BH.TASKS[36], `Read ${BH.TASKS[36]}.`]], 'the pair\'s two flips have their readings');
  // A later run: both arms on one more task, under the same results keys, Conveyor resolving it and Codex builds not
  // (the cells of TASKS[35], which flipped the same way), then a poll that reads it (a new guard stamp makes the tab read
  // the history again).
  const later = async (task, id, guard) => {
    const show = structuredClone(set.shows[STUDY]), src = show.tasks[35];
    const line = { ...show.run, id, n: 1, arms, cols: show.run.cols.filter((c) => arms.includes(c.arm)).map((c) => ({ ...c, done: 1, resolved: c.arm === 'conveyor' ? 1 : 0 })) };
    set.shows[id] = { run: line, tasks: [{ id: task, title: 'A later task', cells: src.cells.filter((c) => arms.includes(c.arm)) }], tail: [] };
    set.hist = { ...set.hist, runs: [line, ...set.hist.runs] };
    guarded(w, set, guard);
    await settle(); await settle(); await settle();
  };
  // That ask fails (the Board's time limit): the complete answer read before stays, with no entry for the new task.
  w.reply = { ok: false, status: 504, text: () => Promise.resolve('conveyor: the request took too long') };
  await later(NEW, 'r20261109T180000-6', 1);
  assert.deepEqual(flipsTable().map(([id]) => id).sort(), [BH.TASKS[35], BH.TASKS[36], NEW].sort(), 'the later run\'s task is shown as flipped');
  assert.equal(diffs().length, 1, `the flipped task ${NEW}, not in the diff read before, asks for the pair again`);
  assert.equal(new Map(flipsTable()).get(NEW), 'not kept', 'a failed ask leaves the new task\'s reading missing');
  go(w, 'score'); go(w, 'compare'); await settle(); await settle();
  assert.deepEqual(diffs(), [], 'a failed ask is not asked again on each draw');
  // Bug it guards: a failed ask blocked every later automatic ask of the pair, so a flip a later run added under the same
  // pickers stayed "not kept" too. Its ask fails again, and a redraw after it asks for nothing.
  await later(NEW2, 'r20261109T190000-7', 2);
  assert.ok(new Map(flipsTable()).has(NEW2), `the second later run's task ${NEW2} is shown as flipped`);
  assert.equal(diffs().length, 1, `the flipped task ${NEW2}, which no ask named, asks for the pair again after a failed ask`);
  go(w, 'score'); go(w, 'compare'); await settle(); await settle();
  assert.deepEqual(diffs(), [], 'that failed ask is not asked again on each draw');
  // Bug it guards: the failed ask marked the new task as asked, and the answer read before had every reading, so a picker
  // that came back to the pair asked for nothing and the task stayed "not kept".
  w.reply = answer([]);
  // The picker on the page now: the redraw above replaced b, whose handler still runs, so a change to b would pass with
  // the visible picker broken.
  const solo = act(bp(w), 'cmp-b');
  assert.notEqual(solo, b, 'the switch to Scoreboard and back drew a new picker');
  solo.value = 'arm:solo'; solo.dispatchEvent(new w.Event('change'));
  await settle(); await settle();
  assert.deepEqual([act(bp(w), 'cmp-b').value, query(w).get('cmpb')], ['arm:solo', 'arm:solo'], 'the visible picker moved Compare to Claude alone');
  diffs();
  w.reply = answer([BH.TASKS[35], BH.TASKS[36], NEW, NEW2]);
  const b2 = act(bp(w), 'cmp-b'); b2.value = 'arm:conveyor-codex-claude'; b2.dispatchEvent(new w.Event('change'));
  await settle(); await settle();
  assert.equal(diffs().length, 1, `a picker back on the pair asks again: its diff has no entry for ${NEW} or ${NEW2}`);
  assert.equal(new Map(flipsTable()).get(NEW), `Read ${NEW}.`, 'the new answer gives its reading');
  assert.equal(new Map(flipsTable()).get(NEW2), `Read ${NEW2}.`, 'the new answer gives the second task\'s reading');
  go(w, 'score'); go(w, 'compare'); await settle(); await settle();
  assert.deepEqual(diffs(), [], 'a redraw after that asks for nothing');
});

// Bug it guards: the same on Versions. Its newest pair's diff was asked for once while the Board was open, so a later run
// of each version on a task that flipped showed that task's commits as "not kept" for good.
test('Versions: later runs that add a flipped task under keys already read ask for the newest pair\'s diff again', async () => {
  const set = BH.study(), w = await at(set), NEW = BH.ORDER[50], [V18] = OLDS[0], key = (v) => `conveyor-${v[3].repeat(40)}`;
  const diffs = () => w.posts.splice(0).map((p) => p.body.args).filter((a) => a[0] === 'diff');
  const commits = () => new Map(Array.from(page(w).querySelectorAll('.bench-flips tbody tr'), (r) => [r.dataset.task, text(r.lastElementChild)]));
  const answer = (ids) => BH.reply(JSON.stringify({ flipped: ids.map((task) => ({ task, a: { resolved: false }, b: { resolved: true }, changes: [{ commit: 'abc1234', title: `fixed ${task}` }] })), steps: ['review'] }));
  w.reply = answer([]);
  go(w, 'versions');
  for (let i = 0; i < 30; i += 1) await settle();
  assert.equal(diffs().length, 5, 'each pair of the 6 versions is asked for once');
  // A later run of each version on one more task: v1.8.0 does not resolve it and v1.9.0 does (the cells of TASKS[35], which
  // flipped the same way).
  const later = (from, id, started) => {
    const show = structuredClone(set.shows[from]), line = { ...show.run, id, n: 1, arms: ['conveyor'], started, cols: show.run.cols.filter((c) => c.arm === 'conveyor').map((c) => ({ ...c, done: 1, resolved: from === STUDY ? 1 : 0 })) };
    set.shows[id] = { run: line, tasks: [{ id: NEW, title: 'A later task', cells: show.tasks[35].cells.filter((c) => c.arm === 'conveyor') }], tail: [] };
    return line;
  };
  set.hist = { ...set.hist, runs: [later(STUDY, 'r20261109T180000-6', set.hist.runs[0].started), later(OLDS[0][1], 'r20261108T180000-6', set.hist.runs[1].started), ...set.hist.runs] };
  w.reply = answer([NEW]);
  guarded(w, set, 1);
  for (let i = 0; i < 10; i += 1) await settle();
  assert.ok(commits().has(NEW), `the later runs' task ${NEW} is shown as flipped from ${V18}`);
  assert.deepEqual(diffs(), [['diff', key(V18), key('v1.9.0'), '--json']], `the flipped task ${NEW}, not in the diff read before, asks for the newest pair again`);
  assert.equal(commits().get(NEW), `abc1234 fixed ${NEW}`, 'the new answer gives its commits');
  go(w, 'score'); go(w, 'versions'); await settle(); await settle();
  assert.deepEqual(diffs(), [], 'a redraw after that asks for nothing');
});

// Bug it guards: a run that has not ended (its process may still write its results) could be archived or deleted. With a
// run going ticked in the run history, Archive and Delete are off with the reason; ticked with an ended run, one request
// archives both runs.
test('Scoreboard run history: a run going ticked has Archive and Delete off with the reason; two ended runs archive in one request', async () => {
  const v = await at(BH.live(), 'score');
  tickRun(v, BH.LIVE);
  const acts = page(v).querySelector('.bench-history .bench-selbar');
  assert.deepEqual(['archive-runs', 'delete-runs'].map((x) => act(acts, x).disabled), [true, true]);
  assert.match(text(acts), new RegExp(`${BH.LIVE} has not ended: stop it first to archive or delete\\.`));
  const w = await at(BH.study());
  tickRun(w, OLDS[0][1]); tickRun(w, STUDY);
  w.reply = BH.reply(`conveyor: archived ${OLDS[0][1]}, ${STUDY}.`);
  act(page(w).querySelector('.bench-history .bench-selbar'), 'archive-runs').click();
  assert.deepEqual(sent(w), [['runs', 'archive', STUDY, OLDS[0][1]]]);
});

// Bug it guards: the run history showed the subtotal of a run only some of whose work could be priced (state "partial")
// or priced from tokens (state "estimate") with a word after the figure; the mockup's Cost cell is the figure alone.
test('Scoreboard run history: the cost of a run priced in part or from tokens is the figure alone', async () => {
  const set = BH.study(), [a, b, c] = [OLDS[0][1], OLDS[1][1], OLDS[2][1]];
  mark(set, { [a]: { cost: { usd: 3.5, state: 'partial' } }, [b]: { cost: { usd: 4.25, state: 'known' } }, [c]: { cost: { usd: 5.75, state: 'estimate' } } });
  const w = await at(set);
  const cost = (id) => text(page(w).querySelector(`.bench-history tr[data-run="${id}"]`).lastElementChild);
  assert.deepEqual([cost(a), cost(b), cost(c)], ['$3.50', '$4.25', '$5.75']);
});
