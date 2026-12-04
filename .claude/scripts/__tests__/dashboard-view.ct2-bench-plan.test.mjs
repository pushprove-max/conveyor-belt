// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Benchmarks `Plan a Run` view (issue 2787) on its page, in jsdom: the view kept through a reload
// and a switch to another destination and back, with the arms and the task count picked; its figures (the arms table,
// the task count and the difference it shows, Before you start: size, cost, machine time, sessions, kept results reused
// and the usage guard, and the command) and the gates of Start and Check the arms first, as parts/bench-plan.js gives
// them. Shared setup: dashboard-view.helpers.mjs (BH) and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { settle, act, cases, BH } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { bp, page } = BH;
const text = (el) => el.textContent.replace(/\s+/g, ' ').trim();
const picked = (w) => Array.from(w.document.querySelectorAll('#subribbon [data-sub][aria-selected="true"]'), (b) => b.dataset.sub);
// v2.html reloaded at ?view=plan with set served (BH.open), its reads answered.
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
// on v2.html that is not the one parts/bench-plan.js gives for these arms and tasks.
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

// Bug it catches: on v2.html, a usage guard reached left Start on, or the plan's figures did not follow the kept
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

// Bug it catches: on v2.html, a benchmark run going left Start on, so a second run could start beside it.
test('?view=plan while a run goes: Start is off with the reason, Check stays on', async () => {
  const w = await opened(BH.live());
  assert.deepEqual(gates(w), { start: 'off', check: 'on', why: 'Start is off: a run goes now.' });
});

// Bugs it catches: on v2.html, Check the arms first stayed on while every ticked arm is being checked, or Start was on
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
