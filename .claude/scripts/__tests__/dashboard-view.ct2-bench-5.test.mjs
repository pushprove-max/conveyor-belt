// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Benchmarks workspace as its reads and actions answer: a delete keeps the Compare readings it
// did not touch, a project change keeps each project's readings, a late read does not end the arm check's polling, a
// read that answers while a control is pressed waits for the release, and a run's delete leaves no result counted as
// staying because of it. Shared setup: dashboard-view.helpers.mjs (BH) and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { settle, act, cases, BH, next, tick, later, deliver } from './dashboard-view.helpers.mjs';
import { v2, two, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { bp, page, TASKS } = BH;
const go = (w, p) => w.document.querySelector(`#sub-${p}`).click();
const bench = () => v2({ query: '?tab=bench' });
const text = (el) => el.textContent.replace(/\s+/g, ' ').trim();
// The model's reading of the first flipped task on Compare.
const reading = (w) => text(page(w).querySelector('.bench-flips tbody tr').children[3]);
const READ = JSON.stringify({ flipped: [{ task: TASKS[25], a: { resolved: true }, b: { resolved: false }, reading: 'It read the review.' }] });
const sent = (w) => w.posts.splice(0).map((p) => p.body.args);
async function opened(set) {
  const w = bench();
  BH.open(w, set);
  await settle(); await settle();
  return w;
}
// Each later GET bench of the history waits for the test: held[i].res(body) answers it, held[i].rej(e) fails it.
function holdReads(w) {
  const held = [], serve = w.benchBody;
  w.benchBody = (url) => (/&run=/.test(url) ? serve(url) : new Promise((res, rej) => { held.push({ res, rej }); }));
  return held;
}
// The run history's run id ticked, then Delete (one click, or two to send it).
async function del(w, id, clicks) {
  const box = act(bp(w), `pick-${id}`);
  box.checked = true; box.dispatchEvent(new w.Event('change'));
  await settle();
  for (let i = 0; i < clicks; i += 1) act(bp(w), 'delete-runs').click();
  await settle(); await settle();
}

// Bug it guards: a delete emptied every kept diff, so Compare showed "not kept" for a reading it had and asked the
// model again, also when the run deleted had no result under either side's results key.
test('Compare: deleting a run of neither side keeps the reading and asks the model nothing again', async () => {
  const set = BH.study(), old = BH.OLDS[4][1];
  const w = await opened(set);
  w.reply = BH.reply(READ);
  go(w, 'compare');
  await settle(); await settle();
  assert.equal(reading(w), 'It read the review.');
  go(w, 'score');
  await settle();
  sent(w);
  // The build machine's history once the run is gone (a copy: the Board holds the object it was given).
  const after = { ...set.hist, runs: set.hist.runs.filter((r) => r.id !== old) }, serve = w.benchBody;
  w.benchBody = (url) => (/&run=/.test(url) ? serve(url) : after);
  await del(w, old, 2);
  assert.deepEqual(sent(w), [['runs', 'delete', old]]);
  go(w, 'compare');
  assert.equal(reading(w), 'It read the review.', 'the reading of the pair is shown at once');
  await settle(); await settle();
  assert.deepEqual(sent(w), [], 'no diff is asked for again');
});

// Bug it guards: a project change emptied the diffs, so a pair read before was asked for again (a model call) on the
// return to the project, even while its first ask still ran.
test('Compare: a pair read for a project is not asked for again after a change of project and back', async () => {
  const set = BH.study(), w = bench(), d = two();
  w.benchBody = (url) => { const m = /&run=([^&]+)$/.exec(url); return m ? set.shows[decodeURIComponent(m[1])] || null : set.hist; };
  const part = d.panels.bench.data;
  Object.assign(part.bench, { live: set.live, versions: set.versions });
  part.drift = set.drift;
  Object.assign(part, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...JSON.parse(JSON.stringify(part)), repo: 'widgetshop' } } });
  deliver(w, d);
  await settle(); await settle();
  w.reply = BH.reply(READ);
  showAt(w, 'sample');
  await settle(); await settle();
  go(w, 'compare');
  await settle(); await settle();
  assert.deepEqual(sent(w).map((a) => a[0]), ['diff'], 'the first draw asks once');
  showAt(w, 'widgetshop');
  await settle(); await settle();
  showAt(w, 'sample');
  await settle(); await settle();
  go(w, 'compare');
  await settle(); await settle();
  assert.equal(reading(w), 'It read the review.');
  assert.deepEqual(sent(w), [], 'the pair read before asks for nothing');
});

// Bug it guards: an older read of the history that answered after a newer one failed ended the arm check's polling
// (B.checks), so the arms being checked were never read again.
test('Check the arms first: an older read that answers after the newer one failed leaves the arms read again', async () => {
  const set = BH.study(), w = bench(), d = BH.open(w, set);
  await settle(); await settle();
  go(w, 'plan');
  await settle(); await settle();
  const held = holdReads(w);
  // An older read in flight: a snapshot whose runs file moved.
  d.panels.bench.data.bench.runsKey = 'moved';
  next(w, d);
  await settle(); await settle();
  assert.equal(held.length, 1, 'an older read of the history is in flight');
  act(bp(w), 'check-arms').click();
  await settle(); await settle();
  assert.equal(held.length, 2, 'the check sends a newer read');
  held[1].rej(new Error('no answer'));
  await settle(); await settle();
  held[0].res(set.hist);
  await settle(); await settle();
  const asked = w.benchAsks.length;
  tick(w, 6000);
  await settle();
  assert.equal(w.benchAsks.length, asked + 1, 'the arms are read again');
});

// Bug it catches: the Hidden tests bars had no key and the Scoreboard tables keyed a row by its arm's label, so with
// the top arm gone and the next arm's version changed, that arm took the gone arm's bar and its table row was drawn anew.
test('Scoreboard: an arm that stays keeps its Hidden tests bar and row when the top arm leaves and its version changes', async () => {
  const set = BH.study(), w = bench(), d = BH.open(w, set);
  await settle(); await settle();
  go(w, 'score');
  await settle();
  const codex = BH.ARMS[1][1], mine = (sel) => Array.from(page(w).querySelectorAll(sel)).find((n) => text(n).startsWith(codex));
  const bar = mine('.bench-crow'), row = mine('.bench-crow ~ table tbody tr');
  assert.ok(bar && row, 'the arm has its bar and its Hidden tests row');
  // The top arm (Conveyor) graded no task in any run, and the Codex arm's run now names version v1.9.1.
  set.hist.runs.forEach((r) => r.cols.forEach((c) => { if (c.arm === BH.ARMS[0][0]) c.done = 0; if (c.arm === BH.ARMS[1][0]) c.version = 'v1.9.1'; }));
  d.panels.bench.data.bench.runsKey = 'moved';
  next(w, d);
  await settle(); await settle();
  assert.ok(!Array.from(page(w).querySelectorAll('.bench-crow')).some((n) => text(n).startsWith(`${BH.ARMS[0][1]} `)), 'the top arm is gone');
  assert.equal(mine('.bench-crow'), bar, `the arm keeps its own bar; the old one now shows: ${text(bar)}`);
  assert.match(text(bar), /v1\.9\.1/, 'the bar shows the new version');
  assert.equal(mine('.bench-crow ~ table tbody tr'), row, 'and its Hidden tests row');
});

// Bug it guards: a read of the history that answered while a control of the panel was pressed drew the page at once,
// so the control pressed was put in anew and its click was lost.
test('A read that answers while a control is pressed draws the page after the release', async () => {
  const set = BH.study(), id = BH.OLDS[4][1], w = bench(), d = BH.open(w, set);
  await settle(); await settle();
  go(w, 'score');
  await settle();
  await del(w, id, 0);
  const held = holdReads(w), b = act(bp(w), 'delete-runs');
  assert.equal(b.disabled, false);
  d.panels.bench.data.bench.runsKey = 'moved';
  next(w, d);
  await settle(); await settle();
  b.dispatchEvent(new w.Event('pointerdown', { bubbles: true }));
  // The run now has not ended: its Delete is drawn off, a control drawn otherwise.
  held[held.length - 1].res({ ...set.hist, runs: set.hist.runs.map((r) => (r.id === id ? { ...r, state: 'running' } : r)) });
  await settle(); await settle();
  assert.equal(act(bp(w), 'delete-runs'), b, 'the control pressed stays the node it is');
  assert.equal(b.disabled, false);
  w.document.dispatchEvent(new w.Event('pointerup', { bubbles: true }));
  later(w);
  await settle();
  assert.equal(act(bp(w), 'delete-runs').disabled, true, 'the draw comes after the release');
});

// Bug it guards: after a run was deleted, the other runs still named it in their shared lists, so Delete on a run
// whose results only the deleted run showed too said those results stay.
test('Delete: a result shared only with a run deleted before is not counted as staying', async () => {
  const set = BH.study(), [one, other] = [BH.OLDS[3][1], BH.OLDS[4][1]];
  set.hist.runs.find((r) => r.id === one).shared = { 'conveyor/t1': [other] };
  set.hist.runs.find((r) => r.id === other).shared = { 'conveyor/t1': [one] };
  const w = await opened(set);
  go(w, 'score');
  await settle();
  holdReads(w);
  await del(w, other, 2);
  await del(w, one, 1);
  assert.equal(text(act(bp(w), 'delete-runs')), `Click again: delete ${one}`, 'no result stays');
});

// Bug it catches: This task over time read the tasks of every Conveyor run, one request each, a run refused before it
// graded any task (its history says 0 done) too, though such a run can add no dot.
test('Task: This task over time sends no read for a Conveyor run that did no task', async () => {
  const set = BH.study(), line = set.hist.runs.find((r) => r.id === BH.OLDS[0][1]), refused = [];
  for (let i = 0; i < 13; i += 1) {
    const id = `r20261110T0000${String(i).padStart(2, '0')}-${i}`;
    refused.push(id);
    set.hist.runs.unshift({ ...line, id, state: 'refused', cols: line.cols.map((c) => ({ ...c, done: 0, resolved: 0 })) });
  }
  const w = await opened(set), serve = w.benchBody, read = [];
  w.benchBody = (url) => { read.push(url); return serve(url); };
  go(w, 'task');
  await settle(); await settle();
  assert.deepEqual(read.filter((u) => refused.some((id) => u.endsWith(`&run=${id}`))), [], 'no run that did no task is read');
  assert.ok(page(w).querySelectorAll('.bench-vd').length > 0, 'the graded runs still have their dots');
});

// Bug it catches: a partial cost (work that could not be priced left out) showed on Live run as the whole cost: Spent
// so far said "21% of the estimate" and the verdict's line "Spent $61.24 of the $293 estimate".
test('Live run, a partial cost so far: Spent so far and the verdict say the cost is partial', async () => {
  const set = BH.live();
  set.shows[BH.LIVE].run.cost = { usd: 61.24, state: 'partial' };
  const w = await opened(set), spent = Array.from(page(w).querySelectorAll('.bench-stat')).find((s) => text(s.children[1]) === 'Spent so far');
  assert.equal(text(spent.children[2]), 'partial: not all work priced');
  assert.equal(text(page(w).querySelector('.bench-vw')), 'Spent at least $61.24, a partial cost: work that could not be priced is left out. The estimate is $293. The usage guard\'s week left: not kept.');
});
