// SPDX-License-Identifier: Apache-2.0
// The Benchmarks tab's moves within a page, as the owner's approved mockup has them: the Scoreboard's Jump to row
// (parts/bench-score.js jumps()), and the Task page's Back to the page the task was opened from and Switch task
// (parts/bench-run.js taskNav()), and the Live Run's Events tail through a redraw (tail()). The tests use jsdom only. Shared setup: dashboard-view.helpers.mjs (BH).
import assert from 'node:assert/strict';
import { boot, settle, act, cases, refresh, BH } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const { bp, page } = BH;
async function opened(set, p) {
  const w = boot({ tab: 'bench' });
  BH.open(w, set);
  await settle(); await settle();
  if (p) { BH.go(w, p); await settle(); await settle(); }
  return w;
}
const vk = (w) => page(w).querySelector('.bench-vk').textContent;

// Bug it catches: the Scoreboard went from its figures straight to the Leaderboard, with no Jump to row, so a reader
// scrolled the whole page to reach Run history; and a jump to Run history left the fold shut.
test('Scoreboard, 7 arms on 50 tasks: the Jump to row lists the 7 sections, and each button scrolls to its section', async () => {
  const w = await opened(BH.study());
  const scrolled = [];
  w.Element.prototype.scrollIntoView = function () { scrolled.push(this); };
  const nav = page(w).querySelector('nav.bench-jumps');
  assert.ok(nav, 'a Jump to row');
  assert.equal(nav.nextElementSibling.querySelector('.bench-h')?.firstChild.textContent, 'Leaderboard', 'just before the Leaderboard');
  assert.deepEqual(Array.from(nav.querySelectorAll('button'), (b) => b.textContent),
    ['Leaderboard', 'Value & Pareto', 'Hidden Tests', 'Patch Quality', 'LOC & Effort', 'Losses & Agreement', 'Run History']);
  assert.equal(nav.lastElementChild.textContent, '50 shared tasks · 7 arms');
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

// Bug it catches: the Task page had no Back to the page the task was opened from and no Switch task, so a task opened
// from the Task Map left only the browser's Back, and another task meant a trip back to the map.
test('Task opened from the Task Map: Back to Task Map opens the map, and Switch task shows the task picked', async () => {
  const set = BH.study(), tasks = set.shows[BH.STUDY].tasks, id = tasks[2].id, other = tasks[4].id;
  const w = await opened(set, 'map');
  act(bp(w), `sq-${id}`).click();
  await settle();
  assert.equal(page(w).dataset.page, 'task');
  const sw = act(bp(w), 'task-switch');
  assert.equal(sw.value, id, 'the switcher has the task shown');
  assert.ok(Array.from(sw.options, (o) => o.value).includes(other), 'and the other shared tasks');
  sw.value = other;
  sw.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.match(vk(w), new RegExp(` · ${other}$`), 'Switch task shows the task picked');
  const back = act(bp(w), 'task-back');
  assert.equal(back.textContent, '← Back to Task Map', 'a switch keeps the page the task was opened from');
  back.click();
  await settle();
  assert.equal(page(w).dataset.page, 'map');
});

// Bug it catches: a redraw for a new event kept the Events tail box in view but bound its Wrap to the new box, which
// the patch left out of the page, so Wrap did nothing to the lines in view.
test('Live Run, a new event redraws the Events tail: Wrap then wraps the lines in view', async () => {
  const set = BH.live();
  const w = await opened(set);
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

// Bug it catches: with no page the task was opened from (the Task page opened at once, as a reload or a link does),
// Back had no page to name; the mockup's is the Scoreboard.
test('Task opened with no page before it: Back to Scoreboard opens the Scoreboard', async () => {
  const w = await opened(BH.study(), 'task');
  const back = act(bp(w), 'task-back');
  assert.equal(back.textContent, '← Back to Scoreboard');
  back.click();
  await settle();
  assert.equal(page(w).dataset.page, 'score');
});
