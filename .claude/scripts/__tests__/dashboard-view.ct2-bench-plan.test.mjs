// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Benchmarks `Plan a Run` view (issue 2787) on its page, in jsdom: the view kept through a reload
// and a switch to another destination and back, with the arms and the task count picked; its figures (the arms table,
// the task count and the difference it shows, Before you start: size, cost, machine time, sessions, kept results reused
// and the usage guard, and the command) and the gates of Start and Check the arms first, as parts/bench-plan.js gives
// them. Then what the other files do not cover (issue 1430): the history read again when the control record's guard
// changes, and Start keeping the keyboard focus through its answer; and the mockup's parts (issue 2787's review):
// Start's second click and Live Run, the verdict and the order, the estimate tiles and Copy command, the task counts at
// one click, and the Arm check report. Shared setup: dashboard-view.helpers.mjs (BH) and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { settle, act, next, full, cases, BH, tick as clockTick, css } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { bp, page } = BH;
const text = (el) => el.textContent.replace(/\s+/g, ' ').trim();
const picked = (w) => Array.from(w.document.querySelectorAll('#subribbon [data-sub][aria-selected="true"]'), (b) => b.dataset.sub);
// index.html reloaded at ?view=plan with set served (BH.open), its reads answered.
async function opened(set) {
  const w = v2({ query: '?tab=bench&view=plan' });
  BH.open(w, set);
  await settle(); await settle();
  return w;
}
// A button's state: missing (null), on or off. A missing button is not "off".
const btn = (w, key) => { const b = act(bp(w), key); return b ? (b.disabled ? 'off' : 'on') : null; };
// The gates: Start, Check the arms first, and the line that says why one is off ('' with none).
function gates(w) {
  const why = page(w).querySelector('.bench-why');
  return { start: btn(w, 'start'), check: btn(w, 'check-arms'), why: why ? text(why) : '' };
}
// What the view shows: the page, the address and the ribbon's pick, the arms table, the task count and the difference
// it can show, Before you start (its size line, each estimate tile, the usage guard and the belt), the command and the gates.
function seen(w) {
  const p = page(w), before = p.querySelector('.bench-before');
  return { page: [p.dataset.page, new URL(w.location.href).searchParams.get('view'), ...picked(w)],
    arms: Array.from(p.querySelectorAll('.bench-planarms tbody tr'), (tr) => Array.from(tr.children, text).slice(1).join(' | ')),
    n: text(p.querySelector('.bench-pn')), det: text(p.querySelector('.bench-pdet')), size: text(before.querySelector('.bench-hsub')),
    before: [...Array.from(before.querySelectorAll('.bench-stat'), (t) => `${text(t.querySelector('.bench-stat-l'))}: ${text(t.querySelector('.bench-stat-n'))} ${text(t.querySelector('.bench-stat-d'))}`),
      `Usage guard: ${text(before.querySelector('.bench-guard .chip'))}`, text(before.querySelector('.bench-belt'))],
    cmd: p.querySelector('.bench-cmd').textContent, ...gates(w) };
}

// Bugs it catches: a reload at ?view=plan opened the Scoreboard (the view was not read from the address); a switch to
// another destination and back lost the view or the plan picked (an arm ticked, the task count); and a figure or a gate
// on index.html that is not the one parts/bench-plan.js gives for these arms and tasks.
// Each arm of the study: name, state, $ / task, min / task, kept results (the first 50 tasks).
const ARMS = ['Conveyor | ready | $1.92 | 21 | 50', 'Conveyor, Codex builds | ready | $1.38 | 18 | 50', 'Claude, then a review | ready | $0.61 | 6 | 50',
  'Codex alone | ready | $0.44 | 5 | 50', 'Claude + Superpowers | expired | $0.93 | 9 | 50', 'Claude alone | ready | $0.31 | 3 | 50', 'Claude + Caveman | changed | $0.27 | 3 | 50'];
const BELT = 'Belt: Cards and the run share the machine. Each task\'s container gets 4 CPUs and 8g.';
test('Reload at ?view=plan, 100 tasks and Codex alone picked, another destination and back: the same plan, its figures and gates', async () => {
  const w = await opened(BH.study());
  const range = act(bp(w), 'plan-n');
  range.value = '100'; range.dispatchEvent(new w.Event('input'));
  act(bp(w), 'arm-codex-sol').click();
  await settle();
  // 3 arms, each with tasks 0 to 49 kept: 50 new task runs an arm. Sessions 50 × (4 + 1 + 1) usual, twice that at
  // worst; machine time 50 × (21 + 5 + 3) min = 24.2 h; 150 task runs reused.
  const want = { page: ['plan', 'plan', 'plan'], arms: ARMS, n: '100', det: 'Shows a difference of 15 tasks (15%) or more', size: '3 arms × 100 tasks',
    before: ['Estimated cost: $134 at list prices', 'Machine time: 24.2 h tasks run one after another', 'Sessions: 300 usual, 600 at worst across 3 arms',
      'Kept results: 150 reused at no cost; 150 new task runs', 'Usage guard: not kept', BELT],
    cmd: 'conveyor.sh bench swe 100 --arm conveyor --arm codex-sol --arm solo', start: 'on', check: 'on', why: '' };
  assert.deepEqual(seen(w), want, 'the plan picked');
  $(w, '#nav-live').click();
  await settle();
  $(w, '#nav-benchmarks').click();
  await settle(); await settle();
  assert.deepEqual(seen(w), want, `back on Benchmarks: ${w.location.href}`);
  // startWhy() and checkWhy(): with no arm ticked, both buttons are off and the note says why.
  ['conveyor', 'codex-sol', 'solo'].forEach((a) => act(bp(w), `arm-${a}`).click());
  await settle();
  assert.deepEqual(gates(w), { start: 'off', check: 'off', why: 'Start is off: no arm is ticked. Check the arms first is off: no arm is ticked.' }, 'no arm ticked');
});

// Bug it catches: on index.html, a usage guard reached left Start on, or the plan's figures did not follow the kept
// results (the default plan's 2 arms have all 50 tasks kept: no new run, no cost).
test('?view=plan, the Conveyor usage guard reached: Start is off with the reason, Check stays on, the plan costs nothing new', async () => {
  const set = BH.study();
  set.hist.guard.conveyor = true;
  const w = await opened(set);
  assert.deepEqual(seen(w), { page: ['plan', 'plan', 'plan'], arms: ARMS, n: '50', det: 'Shows a difference of 10 tasks (20%) or more', size: '2 arms × 50 tasks',
    before: ['Estimated cost: $0.00 at list prices', 'Machine time: 0 min tasks run one after another', 'Sessions: 0 usual, 0 at worst across 2 arms',
      'Kept results: 100 reused at no cost; 0 new task runs', 'Usage guard: would reach the guard; the run stops there', BELT],
    cmd: 'conveyor.sh bench swe 50 --arm conveyor --arm solo', start: 'off', check: 'on', why: 'Start is off: the usage guard is reached.' });
});

// Bug it catches: on index.html, a benchmark run going left Start on, so a second run could start beside it.
test('?view=plan while a run goes: Start is off with the reason, Check stays on', async () => {
  const w = await opened(BH.live());
  assert.deepEqual(gates(w), { start: 'off', check: 'on', why: 'Start is off: a run goes now.' });
});

// Bugs it catches: on index.html, Check the arms first stayed on while every ticked arm is being checked, or Start was on
// with a ticked arm not ready; and Check went off when a ticked arm that is not ready can be checked.
test('?view=plan, the ticked arms being checked: both off; an expired arm ticked: Check is on again, Start stays off', async () => {
  const set = BH.study();
  set.hist.arms.forEach((a) => { if (a.name === 'conveyor' || a.name === 'solo') a.state = 'checking'; });
  const w = await opened(set);
  assert.deepEqual(gates(w), { start: 'off', check: 'off',
    why: 'Start is off: Conveyor, Claude alone are not ready. Check the arms first is off: the ticked arms are being checked.' });
  act(bp(w), 'arm-superpowers').click();
  await settle();
  assert.deepEqual(gates(w), { start: 'off', check: 'on', why: 'Start is off: Conveyor, Claude + Superpowers, Claude alone are not ready.' });
});

const histAsks = (w) => w.benchAsks.filter((u) => !/&run=/.test(u)).length;

// Bug it guards: the history was read again only when the run in progress moved, so `conveyor.sh control guard off` or
// `guard 1` (no run moved) left Plan's guard chip on the old history.
test('Plan a run, a snapshot whose control guard changed and no run moved: the history is read again and the chip follows it', async () => {
  const set = BH.study(), w = await opened(set);
  const guard = () => text(page(w).querySelector('.bench-guard .chip'));
  assert.equal(guard(), 'not kept', 'the history keeps no share of the week left');
  const asked = histAsks(w);
  set.hist.guard = { conveyor: true, agent: true };
  const d = full();
  Object.assign(d.panels.bench.data.bench, { live: set.live, versions: set.versions });
  d.panels.bench.data.drift = set.drift;
  d.panels.bench.data.guard = 1;
  next(w, d);
  await settle(); await settle();
  assert.equal(histAsks(w), asked + 1, 'a new guard reads the history again');
  assert.equal(guard(), 'would reach the guard; the run stops there');
});

// Bug it guards: a redraw keeps the slider on the page and gives it the handler of the new draw, which wrote the task
// count, the arms table and Before you start into that draw's copies, off the page: the page and Start stayed at 50.
test('Plan a run, the slider moved after a redraw (Codex alone ticked): the page and Start follow the new task count', async () => {
  // Codex alone has kept results for tasks 50 to 69 too: else its Kept results cell reads 50 at 50 and at 100 tasks, and
  // a stale Arms table after the redraw (bug: the table and the task bar written into the new draw's copies) would pass.
  const set = BH.study();
  set.hist.keys.filter((k) => k.key === 'codex-sol').forEach((k) => { k.at = [...k.at, ...Array.from({ length: 20 }, (_, i) => 50 + i)]; });
  const w = await opened(set);
  const range = act(bp(w), 'plan-n');
  act(bp(w), 'arm-codex-sol').click();
  assert.equal(act(bp(w), 'plan-n'), range, 'the redraw keeps the slider');
  const kept = () => text(page(w).querySelector('.bench-planarms tr[data-arm="codex-sol"]').children[5]);
  const fill = () => page(w).querySelector('.bench-box > .bench-bar > .bench-fill').style.width;
  assert.deepEqual([kept(), fill()], ['50', '80%'], 'Codex alone\'s kept results and the task bar at 50 tasks');
  range.value = '100'; range.dispatchEvent(new w.Event('input'));
  assert.deepEqual([kept(), fill()], ['70', '85%'], 'Codex alone\'s kept results and the task bar after slider input 100');
  const p = page(w);
  assert.equal(text(p.querySelector('.bench-pn')), '100', 'the task count after slider input 100');
  assert.equal(text(p.querySelector('.bench-pdet')), 'Shows a difference of 15 tasks (15%) or more', 'the difference after slider input 100');
  assert.equal(text(p.querySelector('.bench-before .bench-hsub')), '3 arms × 100 tasks', 'Before you start after slider input 100');
  assert.equal(p.querySelector('.bench-cmd').textContent, 'conveyor.sh bench swe 100 --arm conveyor --arm codex-sol --arm solo', 'the command after slider input 100');
  w.reply = BH.reply('conveyor: run r20261109T170000-9 started');
  act(bp(w), 'start').click(); act(bp(w), 'start').click();
  const [sent] = w.posts.splice(0);
  assert.deepEqual(sent.body.args, ['run', '100', '--arm', 'conveyor', '--arm', 'codex-sol', '--arm', 'solo'], 'Start after slider input 100');
});

// Bug it guards (F1 of the review of issue 2630): an arm whose model priced no session of the project, as the built-in
// gpt-6.2-astra arm, said "not priced". Its session is now priced at its model's list rate (perTask.estimate, from
// bench swe history), and the cell marks that figure as an estimate; an arm priced from its own sessions has no mark.
test('Plan a run, an arm priced from its model\'s list rate: its $ / task cell has the figure and says it is an estimate', async () => {
  const set = BH.study(), a = set.hist.arms.find((x) => x.name === 'codex-sol');
  a.perTask = { ...a.perTask, usual: 1, session: 14, estimate: true };
  const w = await opened(set);
  const cell = (name) => page(w).querySelector(`.bench-planarms tr[data-arm="${name}"]`).children[3];
  const mark = (name) => { const t = cell(name).querySelector('.bench-tie'); return t && text(t); };
  assert.equal(cell('codex-sol').firstChild.textContent, '$14.00', 'the figure of the arm priced from its list rate');
  assert.equal(mark('codex-sol'), 'estimate, list rate', 'the mark of the arm priced from its list rate');
  assert.equal(mark('solo'), null, 'an arm priced from its own sessions has no estimate mark');
});

// Bug it guards: Start is off while its answer is out (K.B.busy), so the redraw could not give it the focus back and the
// focus fell to the page's body; the answer's redraw then found no control to focus. A refused Start keeps the page (an
// accepted one opens Live Run).
test('Plan a run, Start pressed from the keyboard and refused: after the answer the focus is on Start again', async () => {
  const w = await opened(BH.few());
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: a run goes now') };
  const start = act(bp(w), 'start');
  start.focus();
  start.click(); start.click();
  assert.equal(act(bp(w), 'start').disabled, true, 'Start is off while the answer is out');
  await settle(); await settle();
  const now = act(bp(w), 'start');
  assert.equal(now.disabled, false, 'Start is on again');
  assert.equal(w.document.activeElement, now, `the focus is on Start, not ${w.document.activeElement.tagName}`);
});

// Bugs it guards (F1 and F4 of the review of issue 2787): Start sent the run on its first click, with no word of the cost,
// and an accepted run left the page on Plan a run. The first click asks again with the plan's cost; the second sends the
// run, and its answer opens Live Run. And a Start armed for one plan, then a plan changed, never sends the new plan on
// the next click: that click arms again with the new cost.
test('Plan a run, Start clicked once, then again: the first asks with the cost, the second sends the run and opens Live Run', async () => {
  const w = await opened(BH.study());
  act(bp(w), 'plan-n-100').click();
  w.reply = BH.reply('conveyor: run r20261109T170000-9 started');
  act(bp(w), 'start').click();
  assert.deepEqual(w.posts.splice(0), [], 'the first click sends nothing');
  assert.equal(text(act(bp(w), 'start')), 'Click again to start ($112)');
  act(bp(w), 'plan-n-50').click();
  act(bp(w), 'start').click();
  assert.deepEqual(w.posts.splice(0), [], 'a Start armed for 100 tasks, the plan changed to 50: the next click arms again');
  assert.equal(text(act(bp(w), 'start')), 'Click again to start ($0.00)');
  act(bp(w), 'start').click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args), [['run', '50', '--arm', 'conveyor', '--arm', 'solo']], 'the second click sends the run');
  await settle(); await settle();
  assert.deepEqual([page(w).dataset.page, new URL(w.location.href).searchParams.get('view'), picked(w)], ['run', 'run', ['run']], 'an accepted run opens Live Run');
});

// Bug it guards: with no session that can be priced, the estimate tile said "not priced" but the first click of Start
// said only "Click again to start", with no word of the cost. It says the cost is not priced.
test('Plan a run, no session priced: Start\'s first click says the cost is not priced', async () => {
  const set = BH.study();
  set.hist.arms.forEach((a) => { a.perTask.session = null; });
  const w = await opened(set);
  act(bp(w), 'plan-n-100').click();
  assert.equal(text(page(w).querySelector('.bench-before .bench-stat-n')), 'not priced', 'the Estimated cost tile');
  act(bp(w), 'start').click();
  assert.deepEqual(w.posts.splice(0), [], 'the first click sends nothing');
  assert.equal(text(act(bp(w), 'start')), 'Click again to start (not priced)');
});

// Bugs it guards (F2, F6 and F8 of the review of issue 2787): the plan had no verdict above the questions, put Before you
// start beside Arms, showed its figures as a list of rows, and showed the command as text with no way to copy it. The
// mockup's order is the verdict, the questions, Arms, Tasks, then Before you start with four estimate tiles and the
// command in a box with Copy command, which puts the command on the clipboard and is off with no arm ticked.
test('Plan a run, the study\'s arms: the verdict first, Before you start last with four tiles, and Copy command copies the command', async () => {
  const w = await opened(BH.study()), copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: (s) => { copied.push(s); return Promise.resolve(); } } });
  assert.deepEqual(Array.from(page(w).children, (c) => c.dataset.key || c.className.split(' ')[0]),
    ['bench-answers', 'bench-verdict', 'bench-grid', 'box:Arms', 'box:Tasks', 'box:Before you start']);
  assert.equal(text(page(w).querySelector('.bench-vv')), '50 tasks across 2 arms noise 10 tasks (20%)');
  const range = act(bp(w), 'plan-n');
  range.value = '100'; range.dispatchEvent(new w.Event('input'));
  assert.equal(text(page(w).querySelector('.bench-vv')), '100 tasks across 2 arms noise 15 tasks (15%)', 'the verdict follows the slider');
  assert.deepEqual(Array.from(page(w).querySelectorAll('.bench-before .bench-stat-l'), text), ['Estimated cost', 'Machine time', 'Sessions', 'Kept results']);
  act(bp(w), 'copy-cmd').click();
  await settle();
  assert.deepEqual(copied, ['conveyor.sh bench swe 100 --arm conveyor --arm solo']);
  assert.equal(text(page(w).querySelector('.bench-cmdbox .output-note')), 'Copied.');
  // Bug it guards: the command had no box and no styled head, as ct-shell.css (index.html's stylesheet) styles a box
  // only as a code block's (.code-box, .tests-md-code). jsdom has no layout, so the classes and ct-shell.css's rules
  // for them are read.
  const box = page(w).querySelector('.bench-cmdbox');
  assert.deepEqual([box.classList.contains('code-box'), box.querySelector('.term-body').classList.contains('tests-md-code')], [true, true], 'the command box takes the code block\'s classes');
  assert.match(css, /^\.code-box \.term-head \{/m, 'ct-shell.css styles the head of a .code-box');
  assert.match(css, /^\.tests-md-code \{[^}]*background/m, 'ct-shell.css draws the box of .tests-md-code');
  ['conveyor', 'solo'].forEach((a) => act(bp(w), `arm-${a}`).click());
  assert.equal(act(bp(w), 'copy-cmd').disabled, true, 'no arm ticked: no command to copy');
});

// Bug it guards (F5 of the review of issue 2787): Tasks had only a slider, so 100 tasks took a drag. Each count of the
// mockup the set holds is one click, and the count picked is marked, by a click or by the slider.
test('Plan a run, Tasks: one click on 100 sets 100 tasks, and the slider marks the count it reaches', async () => {
  const w = await opened(BH.study());
  const presets = () => Array.from(page(w).querySelectorAll('.bench-presets button'), (b) => `${text(b)}${b.getAttribute('aria-pressed') === 'true' ? '*' : ''}`);
  assert.deepEqual(presets(), ['5', '30', '50*', '100', '250', '500']);
  act(bp(w), 'plan-n-100').click();
  assert.deepEqual([act(bp(w), 'plan-n').value, text(page(w).querySelector('.bench-pn')), page(w).querySelector('.bench-cmd').textContent],
    ['100', '100', 'conveyor.sh bench swe 100 --arm conveyor --arm solo']);
  assert.deepEqual(presets(), ['5', '30', '50', '100*', '250', '500']);
  const range = act(bp(w), 'plan-n');
  range.value = '250'; range.dispatchEvent(new w.Event('input'));
  assert.deepEqual(presets(), ['5', '30', '50', '100', '250*', '500'], 'the slider at 250 marks 250');
});

// Bug it guards (F5, odd data): a count over the set's size would run tasks the set does not have; a set of 60 tasks
// offers no count over 60.
test('Plan a run, Tasks, a set of 60 tasks: the counts at one click are 5, 30 and 50', async () => {
  const set = BH.study();
  set.hist.order = set.hist.order.slice(0, 60);
  const w = await opened(set);
  assert.deepEqual(Array.from(page(w).querySelectorAll('.bench-presets button'), text), ['5', '30', '50']);
});

// Bugs it guards (F3 and F7 of the review of issue 2787): Check the arms first showed nothing while the check ran or
// after it, only a refusal. The Arm check report names the arms checked while the answer is out and while they are being
// checked, then says they are ready, or which are not; a refused check shows no report, and a changed tick takes it away.
test('Plan a run, Check the arms first for Claude + Caveman: the report says checking, then ready; refused, no report', async () => {
  const set = BH.study(), w = await opened(set), cav = set.hist.arms.find((a) => a.name === 'caveman'), body = w.benchBody;
  // Each read a copy, as the server's JSON is: a state set below shows only through a read of the arms.
  w.benchBody = (url) => JSON.parse(JSON.stringify(body(url)));
  const report = () => { const r = page(w).querySelector('.bench-armcheck'); return r ? [text(r), r.className.replace(/.*bench-callout-?/, '').replace(' bench-armcheck', '')] : null; };
  act(bp(w), 'arm-caveman').click();
  assert.equal(report(), null, 'no report before a check');
  w.reply = BH.reply('caveman: checking c1');
  act(bp(w), 'check-arms').click();
  assert.deepEqual(report(), ['Arm check Checking Claude + Caveman (1 small task each).', ''], 'the answer is out');
  cav.state = 'checking';
  await settle(); await settle();
  assert.deepEqual(report(), ['Arm check Checking Claude + Caveman (1 small task each).', ''], 'the arm read is being checked');
  cav.state = 'ready';
  clockTick(w, 5000);
  await settle(); await settle();
  assert.deepEqual(report(), ['Arm check Checked Claude + Caveman: ready.', 'ok'], 'the check ended with the arm ready');
  act(bp(w), 'arm-caveman').click();
  assert.equal(report(), null, 'a changed tick takes the report away');
  act(bp(w), 'arm-caveman').click();
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: a run goes now') };
  act(bp(w), 'check-arms').click();
  await settle(); await settle();
  assert.equal(report(), null, 'a refused check shows no report');
  assert.match(text(page(w).querySelector('[data-said="check"]')), /Not done: .*a run goes now/);
});

// Bug it catches: the Arm check report appended a failed arm's reason as plain text, so the backticks round
// `docker info` in the reason of swe.sh's swe_setup showed as typed, not as a code span (DASH_APP.text.fill).
test('Plan a run, Check the arms first with Docker stopped: the failed arm\'s reason shows its code as a code span', async () => {
  const set = BH.study(), w = await opened(set), cav = set.hist.arms.find((a) => a.name === 'caveman'), body = w.benchBody;
  w.benchBody = (url) => JSON.parse(JSON.stringify(body(url)));
  act(bp(w), 'arm-caveman').click();
  w.reply = BH.reply('caveman: checking c1');
  act(bp(w), 'check-arms').click();
  Object.assign(cav, { state: 'failed', why: 'Docker did not answer on the build machine. Check that `docker info` works, then check again.' });
  clockTick(w, 5000);
  await settle(); await settle();
  const r = page(w).querySelector('.bench-armcheck');
  const not = r && Array.from(r.querySelectorAll('.fact-measure')).find((m) => m.querySelector('.fact-label').textContent === 'Not ready');
  assert.ok(not && /^Claude \+ Caveman failed Docker did not answer/.test(text(not.querySelector('.fact-value'))), `the report says the arm failed and why under Not ready: ${r && text(r)}`);
  assert.ok(Array.from(not.querySelectorAll('.chip')).some((c) => c.textContent.includes('failed')), 'failed is a chip');
  assert.deepEqual(Array.from(r.querySelectorAll('code'), (c) => c.textContent), ['docker info'], 'the code in the reason is a code span');
  assert.ok(!r.textContent.includes('`'), `no backtick shows: ${r.textContent}`);
});
