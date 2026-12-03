// SPDX-License-Identifier: Apache-2.0
// The Benchmarks tab's Plan a run, what its other files do not cover (issue 1430): the history read again when the
// control record's guard changes, and Start keeping the keyboard focus through its answer. Shared setup:
// dashboard-view.helpers.mjs (BH).
import assert from 'node:assert/strict';
import { boot, settle, act, next, full, cases, BH } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const { bp, page } = BH;
const text = (el) => el.textContent.replace(/\s+/g, ' ').trim();
const kv = (el) => Array.from(el.querySelectorAll('dt'), (d) => [d.textContent, text(d.nextElementSibling)]);
async function opened(set) {
  const w = boot({ tab: 'bench' });
  BH.open(w, set);
  await settle(); await settle();
  BH.go(w, 'plan'); await settle(); await settle();
  return w;
}
const histAsks = (w) => w.benchAsks.filter((u) => !/&run=/.test(u)).length;

// Bug it guards: the history was read again only when the run in progress moved, so `conveyor.sh control guard off` or
// `guard 1` (no run moved) left Plan's guard chip on the old history.
test('Plan a run, a snapshot whose control guard changed and no run moved: the history is read again and the chip follows it', async () => {
  const set = BH.study(), w = await opened(set);
  const guard = () => kv(page(w).querySelector('.bench-before')).find(([k]) => k === 'Usage guard')[1];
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
  act(bp(w), 'start').click();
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
// focus fell to the page's body; the answer's redraw then found no control to focus.
test('Plan a run, Start pressed from the keyboard: after the answer the focus is on Start again', async () => {
  const w = await opened(BH.few());
  w.reply = BH.reply('conveyor: started r20261109T160000-1');
  const start = act(bp(w), 'start');
  start.focus();
  start.click();
  assert.equal(act(bp(w), 'start').disabled, true, 'Start is off while the answer is out');
  await settle(); await settle();
  const now = act(bp(w), 'start');
  assert.equal(now.disabled, false, 'Start is on again');
  assert.equal(w.document.activeElement, now, `the focus is on Start, not ${w.document.activeElement.tagName}`);
});
