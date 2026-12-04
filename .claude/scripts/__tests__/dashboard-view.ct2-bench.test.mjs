// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Benchmarks workspace (issue 2786) on its page, in jsdom: the 7 views of panels/bench.js picked from
// the view ribbon, with the view, the task and Compare's two sides kept in the address (?view=, ?task=, ?cmpa=, ?cmpb=),
// so a reload, Back and a return to the destination show them again, and the views drawn in place. The views' figures,
// gating and states are dashboard-view.ct2-bench-2.test.mjs's, dashboard-view.ct2-bench-3.test.mjs's and the
// dashboard-view.bench*.test.mjs files'. Shared setup: dashboard-view.helpers.mjs (BH) and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { settle, act, cases, next, clone, read, BH } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { bp, page } = BH;
const query = (w) => new URL(w.location.href).searchParams;
const shown = (w) => page(w).dataset.page;
const picked = (w) => Array.from(w.document.querySelectorAll('#subribbon [data-sub][aria-selected="true"]'), (b) => b.dataset.sub);
const vk = (w) => page(w).querySelector('.bench-vk').textContent;
// The third task of the study, which is not the Task page's first pick (the first shared task).
const third = (set) => set.shows[BH.STUDY].tasks[2].id;
// v2.html opened at address q (its search) with set served (BH.open), its reads answered.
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

// A stylesheet rule, with no layout in jsdom to show it: the panel's own row of 7 page buttons is hidden on v2.html,
// where the ribbon's tabs are the views (the mockup draws one row). Bug it catches: two rows of the same 7 views.
test('v2.html hides the panel\'s own page buttons: the ribbon is the one row of views', () => {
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
