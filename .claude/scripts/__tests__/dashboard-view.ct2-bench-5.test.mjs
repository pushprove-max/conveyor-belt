// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Benchmarks workspace as its reads and actions answer: a delete keeps the Compare readings it
// did not touch, a project change keeps each project's readings, a late read does not end the arm check's polling, a
// read that answers while a control is pressed waits for the release, a run's delete leaves no result counted as
// staying because of it, Bench task cells reuse keyed nodes with keyboard/click parity, and completed-run redraws
// coalesce without bypassing stale-response guards. Shared setup: dashboard-view.helpers.mjs (BH) and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { settle, act, cases, BH, next, tick, later, advance, deliver, key } from './dashboard-view.helpers.mjs';
import { v2, two, showAt, flat as text } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { bp, page, TASKS } = BH;
const go = (w, p) => w.document.querySelector(`#sub-${p}`).click();
const bench = () => v2({ query: '?tab=bench' });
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
// A lost answer used to leave all seven pages reading forever, including on a refresh.
test('Benchmarks: a timed out history can be retried and keeps the last figures', async () => {
  const w = bench(), fetch = w.fetch;
  let stall = true;
  w.fetch = (url, opt) => {
    if (!stall || !/^bench\?repo=[^&]+$/.test(url)) return fetch(url, opt);
    return new Promise((resolve, reject) => {
      opt?.signal.addEventListener('abort', () => reject(opt.signal.reason));
    });
  };
  const d = BH.open(w, BH.study());
  advance(w, 60000);
  await settle(); await settle();
  assert.doesNotMatch(text(page(w)), /Reading the runs/);
  assert.match(text(page(w)), /did not answer/);
  const retry = act(bp(w), 'read-again');
  assert.equal(text(retry), 'Try again');
  stall = false;
  retry.click();
  await settle(); await settle();
  go(w, 'score');
  await settle();
  const figures = () => text(page(w).querySelector('.bench-crow'));
  const before = figures();
  assert.ok(before);
  stall = true;
  d.panels.bench.data.bench.runsKey = 'moved';
  next(w, d);
  advance(w, 60000);
  await settle(); await settle();
  assert.match(text(page(w)), /did not answer/);
  assert.equal(figures(), before);
});

// Each later GET bench of the history waits for the test: held[i].res(body) answers it, held[i].rej(e) fails it.
function holdReads(w) {
  const held = [], serve = w.benchBody;
  w.benchBody = (url) => (/&run=/.test(url) ? serve(url) : new Promise((res, rej) => { held.push({ res, rej }); }));
  return held;
}
// Each later GET bench&run= waits for the test: held[i].res(body) answers it, held[i].rej(e) fails it.
function holdRunReads(w) {
  const held = [], serve = w.benchBody;
  w.benchBody = (url) => {
    const m = /&run=([^&]+)$/.exec(url);
    return m ? new Promise((res, rej) => { held.push({ id: decodeURIComponent(m[1]), url, res, rej }); }) : serve(url);
  };
  return held;
}
// Counts each panel-bench redraw (ctx.patch calls box.closest('#panel-metrics, #panel-cost') once per draw).
function countDraws(w) {
  const body = bp(w).querySelector('.panel-body'), own = body.closest.bind(body);
  const spy = { n: 0, reset() { spy.n = 0; }, restore() { delete body.closest; } };
  body.closest = (sel) => { if (sel === '#panel-metrics, #panel-cost') spy.n += 1; return own(sel); };
  return spy;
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

// Bug it catches: Live run task cells had no run/task/arm keys, so inserting a task shifted unkeyed cells onto the
// wrong DOM nodes and starting a new run reused the old run's cells.
test('Live run: task cells reuse DOM nodes by run, task, and arm across refreshes and isolate new runs', async () => {
  const set = BH.live(), LT = BH.LIVE_TASKS, w = bench(), d = BH.open(w, set);
  await settle(); await settle();
  const cellAt = (t, a) => page(w).querySelector(`.bench-gc[data-task="${t}"][data-arm="${a}"]`);
  const workBefore = cellAt(LT[10], 'codex-sol'), doneBefore = cellAt(LT[0], 'conveyor');
  assert.equal(workBefore.dataset.key, `cell:${BH.LIVE}|${LT[10]}|codex-sol`);
  assert.equal(doneBefore.dataset.key, `cell:${BH.LIVE}|${LT[0]}|conveyor`);
  // Prepend a new task row to shift DOM indices, and finish the active cell in place.
  const addedId = 'django__django-09999';
  set.shows[BH.LIVE].tasks.unshift({ id: addedId, title: 'Prepended task', cells: set.shows[BH.LIVE].run.cols.map((c) => ({ arm: c.arm, result: null, state: 'waiting' })) });
  const activeCell = set.shows[BH.LIVE].tasks.find((t) => t.id === LT[10]).cells.find((c) => c.arm === 'codex-sol');
  Object.assign(activeCell, { state: 'finished', result: 'resolved', resolved: true });
  const d2 = JSON.parse(JSON.stringify(d));
  d2.panels.bench.data.bench.live.seq += 1;
  next(w, d2);
  await settle(); await settle();
  assert.equal(cellAt(LT[10], 'codex-sol'), workBefore, 'active cell reuses its keyed node when it finishes after a row is prepended');
  assert.equal(workBefore.className, 'bench-gc bench-g-ok');
  assert.equal(workBefore.title, 'Resolved');
  assert.equal(cellAt(LT[0], 'conveyor'), doneBefore, 'finished cell reuses its keyed node after a row is prepended');
  // A new run on the same tasks carries keys scoped to the new run and does not reuse the previous run's nodes.
  const nextRun = 'r20261110T010000-9';
  const line2 = { ...set.shows[BH.LIVE].run, id: nextRun };
  set.hist.runs.unshift(line2);
  set.shows[nextRun] = { ...set.shows[BH.LIVE], run: line2 };
  const d3 = JSON.parse(JSON.stringify(d2));
  Object.assign(d3.panels.bench.data.bench.live, { id: nextRun, seq: 1 });
  next(w, d3);
  await settle(); await settle();
  const freshCell = cellAt(LT[0], 'conveyor');
  assert.equal(freshCell.dataset.key, `cell:${nextRun}|${LT[0]}|conveyor`);
  assert.notEqual(freshCell, doneBefore, 'a new run does not reuse cells keyed to the previous run');
});

// Bug it catches: Task map squares had no run/task/arm keys and attached per-button click handlers without delegated
// keyboard activation, so prepending a task shifted unkeyed squares and lost focus, and Enter/Space did not match click.
test('Task map: keyed squares reuse nodes with focus preserved across refreshes and share keyboard/click parity', async () => {
  const set = BH.study(), w = bench(), d = BH.open(w, set);
  await settle(); await settle();
  go(w, 'map');
  await settle();
  const target = TASKS[0], other = TASKS[30], unrunId = BH.ORDER[60];
  const sq = (id) => page(w).querySelector(`.bench-sq[data-t="${id}"]`);
  const before = sq(target), unrunBefore = sq(unrunId);
  assert.equal(before.dataset.key, `sq:${BH.STUDY}|${target}|all`);
  assert.equal(unrunBefore.dataset.key, `sq:|${unrunId}|all`);
  before.focus();
  assert.equal(w.document.activeElement, before);
  // Prepend a new unrun django task to shift DOM positions, then refresh.
  set.hist.order.unshift('django__django-09999');
  d.panels.bench.data.bench.runsKey = 'moved';
  next(w, d);
  await settle(); await settle();
  assert.equal(sq(target), before, 'keyed ran square reuses its DOM node when an earlier task is added');
  assert.equal(sq(unrunId), unrunBefore, 'keyed unrun square reuses its DOM node when an earlier task is added');
  assert.equal(w.document.activeElement, before, 'focus remains on the reused square across refresh');
  // Keyboard Enter and Space open the same Task view as click via the delegated handler.
  key(w, before, 'Enter');
  await settle();
  assert.equal(page(w).dataset.page, 'task');
  assert.ok(text(page(w).querySelector('.bench-vk')).endsWith(` · ${target}`), 'Enter opens the focused task');
  go(w, 'map');
  await settle();
  key(w, sq(other), ' ');
  await settle();
  assert.equal(page(w).dataset.page, 'task');
  assert.ok(text(page(w).querySelector('.bench-vk')).endsWith(` · ${other}`), 'Space opens the focused task');
  go(w, 'map');
  await settle();
  const by = act(bp(w), 'map-by');
  by.value = 'solo';
  by.dispatchEvent(new w.Event('change'));
  await settle();
  assert.equal(sq(target).dataset.key, `sq:${BH.STUDY}|${target}|solo`, 'arm filter scopes the square key');
  sq(target).click();
  await settle();
  assert.equal(page(w).dataset.page, 'task');
  assert.ok(text(page(w).querySelector('.bench-vk')).endsWith(` · ${target}`), 'click opens the same task as keyboard');
});

// Bug it catches: each completed-run read called draw() on its own promise resolution, triggering back-to-back redraws
// when several runs settled in the same tick, and stale responses from another project could redraw if guards were skipped.
test('Completed runs: responses settling in the same tick coalesce into one redraw and ignore switched-project responses', async () => {
  const set = BH.study(), w = bench(), d = two();
  w.benchBody = (url) => { const m = /&run=([^&]+)$/.exec(url); return m ? set.shows[decodeURIComponent(m[1])] || null : set.hist; };
  const held = holdRunReads(w);
  const part = d.panels.bench.data;
  Object.assign(part.bench, { live: set.live, versions: set.versions });
  part.drift = set.drift;
  Object.assign(part, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...JSON.parse(JSON.stringify(part)), repo: 'widgetshop' } } });
  deliver(w, d);
  await settle(); await settle();
  const draws = countDraws(w);
  try {
    showAt(w, 'sample');
    await settle(); await settle();
    assert.deepEqual(held.map((h) => h.id), [BH.STUDY], 'Scoreboard starts reading the study run first');
    held.splice(0)[0].res(set.shows[BH.STUDY]);
    await settle();
    assert.equal(held.length, BH.OLDS.length, 'Scoreboard starts reading all 5 older completed runs together');
    draws.reset();
    for (const h of held.splice(0)) h.res(set.shows[h.id]);
    await settle();
    assert.equal(draws.n, 1, 'all 5 completed-run responses settling in one tick coalesce into a single redraw');
    go(w, 'versions');
    await settle();
    assert.equal(page(w).querySelectorAll('table.bench-versions tbody tr').length, 6, 'all 6 versions are ready from the coalesced reads');
    // Project-switch isolation: start completed-run reads on widgetshop, switch back to sample, then settle widgetshop's.
    showAt(w, 'widgetshop');
    await settle(); await settle();
    held.splice(0)[0].res(set.shows[BH.STUDY]);
    await settle();
    const stale = held.splice(0);
    assert.equal(stale.length, BH.OLDS.length, 'widgetshop has 5 older completed-run reads in flight');
    showAt(w, 'sample');
    await settle(); await settle();
    held.splice(0)[0].res(set.shows[BH.STUDY]);
    await settle();
    for (const h of held.splice(0)) h.res(set.shows[h.id]);
    await settle();
    draws.reset();
    for (const h of stale) h.res(set.shows[h.id]);
    await settle();
    assert.equal(draws.n, 0, 'stale completed-run responses from another project trigger no redraw');
  } finally {
    draws.restore();
  }
});

// Bug it catches: a completed-run response that settled after that run was deleted could still trigger a redraw if the
// coalesced redraw queue did not check at flush time that the entry still owns its slot in B.runs.
test('Completed runs: a stale response for a deleted run triggers no redraw', async () => {
  const set = BH.study(), oldId = BH.OLDS[4][1], w = bench();
  BH.open(w, set);
  const held = holdRunReads(w), draws = countDraws(w);
  try {
    await settle(); await settle();
    held.splice(0)[0].res(set.shows[BH.STUDY]);
    await settle();
    const stale = held.find((h) => h.id === oldId);
    assert.ok(stale, 'the older run read is in flight');
    const after = { ...set.hist, runs: set.hist.runs.filter((r) => r.id !== oldId) }, serve = w.benchBody;
    w.benchBody = (url) => (/&run=/.test(url) ? serve(url) : after);
    await del(w, oldId, 2);
    draws.reset();
    stale.res(set.shows[oldId]);
    await settle();
    assert.equal(draws.n, 0, 'the stale response for the deleted run triggers no redraw');
  } finally {
    draws.restore();
  }
});

// Bug it catches: fewBoard() keyed the compact Leaderboard by arm (byArm) but left the Code lines table keyed by its
// versioned label text, so archiving the newer of two single-task Conveyor runs replaced the surviving Code lines row.
test('Compact Scoreboard: archiving a newer Conveyor run reuses the arm row in both Leaderboard and Code lines', async () => {
  const set = BH.few();
  const base = set.hist.runs[1], newerId = 'r20261108T220000-1111111';
  const newerCol = { ...base.cols[0], key: `conveyor-${'8'.repeat(40)}`, engine: '8'.repeat(40), version: 'v1.8.0' };
  const newerRun = { ...base, id: newerId, started: '2026-11-08T22:00:00Z', ended: '2026-11-08T22:06:00Z', cols: [newerCol] };
  set.shows[newerId] = { ...set.shows[base.id], run: newerRun };
  // Load with the v1.7.0 run cached first, then add v1.8.0, then archive v1.8.0 so the redraw runs in place.
  const w = bench(), d = BH.open(w, set);
  await settle(); await settle();
  set.hist = { ...set.hist, runs: [newerRun, ...set.hist.runs], keys: [{ key: newerCol.key, at: [0], live: [0], figures: { sameTwice: null } }, ...set.hist.keys] };
  d.panels.bench.data.bench.runsKey = 'added-v18';
  next(w, d);
  await settle(); await settle();
  const tables = () => Array.from(page(w).querySelectorAll('table:not(.bench-runs)'));
  const leaderRow = () => tables()[0].querySelector('tbody tr[data-arm="conveyor"]');
  const linesRow = () => Array.from(tables()[1].querySelectorAll('tbody tr')).find((tr) => /^Conveyor v/.test(tr.firstElementChild.textContent));
  const beforeLeader = leaderRow(), beforeLines = linesRow();
  assert.ok(beforeLeader && beforeLines, 'both compact Scoreboard tables show the Conveyor row');
  assert.match(beforeLines.firstElementChild.textContent, /^Conveyor v1\.8\.0/, 'Code lines starts on the newer Conveyor version');
  assert.equal(beforeLines.dataset.arm, 'conveyor', 'Code lines row is keyed by data-arm');
  set.hist = { ...set.hist, runs: set.hist.runs.map((r) => (r.id === newerId ? { ...r, archived: '2026-11-09T00:00:00Z' } : r)) };
  d.panels.bench.data.bench.runsKey = 'archived-v18';
  next(w, d);
  await settle(); await settle();
  assert.equal(leaderRow(), beforeLeader, 'Leaderboard reuses the Conveyor row when its version changes');
  assert.equal(linesRow(), beforeLines, 'Code lines reuses the Conveyor row when its version changes');
  assert.match(beforeLines.firstElementChild.textContent, /^Conveyor v1\.7\.0/, 'Code lines updated to the surviving Conveyor version');
});

// Bug it catches: Plan a run's slider input called studyOf()/versionsOf() on every tick and replaced the whole
// .bench-planarms table, re-walking all historical runs and destroying checkbox DOM nodes during a drag.
test('Plan a run: slider input reuses planner-draw aggregates synchronously, updates Kept results in place, and refreshes after async run load', async () => {
  const set = BH.study(), oldId = BH.OLDS[0][1], w = v2({ query: '?tab=bench&view=plan' });
  BH.open(w, set);
  const held = holdRunReads(w);
  await settle(); await settle();
  // Resolve the study run and 4 older versions first, holding v1.8.0 so a later async load can trigger a planner redraw.
  for (const h of held.filter((x) => x.id !== oldId)) h.res(set.shows[h.id]);
  await settle();
  let taskReads = 0;
  Object.values(set.shows).forEach((show) => {
    const tasks = show.tasks;
    Object.defineProperty(show, 'tasks', { configurable: true, get() { taskReads += 1; return tasks; } });
  });
  const tableBefore = page(w).querySelector('.bench-planarms');
  const convBox = act(bp(w), 'arm-conveyor'), soloBox = act(bp(w), 'arm-solo');
  const range = act(bp(w), 'plan-n');
  const keptCell = (arm) => page(w).querySelector(`.bench-planarms tbody tr[data-arm="${arm}"]`).lastElementChild;
  range.value = '10'; range.dispatchEvent(new w.Event('input'));
  assert.equal(taskReads, 0, 'slider input reuses planner-draw study/version aggregates without re-walking run tasks');
  assert.equal(page(w).querySelector('.bench-planarms'), tableBefore, 'slider input keeps the arms table node intact');
  assert.equal(act(bp(w), 'arm-conveyor'), convBox, 'Conveyor checkbox node stays intact across slider input');
  assert.equal(act(bp(w), 'arm-solo'), soloBox, 'Solo checkbox node stays intact across slider input');
  assert.equal(text(keptCell('conveyor')), '10', 'Kept results cell updates synchronously in place');
  assert.match(text(page(w).querySelector('.bench-before .bench-callout')), /^Too small: only a gap of 50% or more shows\. Conveyor against Claude alone was 24 points\./);
  assert.equal(page(w).querySelector('.bench-cmd').textContent, 'conveyor.sh bench swe 10 --arm conveyor --arm solo');
  range.value = '100'; range.dispatchEvent(new w.Event('input'));
  assert.equal(taskReads, 0, 'repeated slider ticks still avoid re-aggregating runs');
  assert.equal(text(keptCell('conveyor')), '50');
  const beforeResolve = text(page(w).querySelector('.bench-before .bench-callout'));
  assert.match(beforeResolve, /Two Conveyor versions differ by 4 to 40 points: a 40-point gap needs 13 tasks\.$/);
  // Resolving the held v1.8.0 run redraws the planner once, refreshing version gaps, and subsequent drags reuse them.
  held.find((h) => h.id === oldId).res(set.shows[oldId]);
  await settle();
  assert.ok(taskReads > 0, 'planner redraw after async run load recomputes aggregates');
  const afterResolve = text(page(w).querySelector('.bench-before .bench-callout'));
  assert.notEqual(afterResolve, beforeResolve, 'newly loaded version updates the version-gap summary');
  assert.match(afterResolve, /Two Conveyor versions differ by 2 to 40 points: a 40-point gap needs 13 tasks\.$/);
  taskReads = 0;
  range.value = '200'; range.dispatchEvent(new w.Event('input'));
  assert.equal(taskReads, 0, 'slider input after the redraw reuses the refreshed aggregates');
  assert.equal(text(page(w).querySelector('.bench-before .bench-callout')),
    'Good for arms: a gap of 10% or more shows, and Conveyor against Claude alone was 24 points in the last study. Two Conveyor versions differ by 2 to 40 points: a 40-point gap needs 13 tasks.');
});

// Bug it catches: overTime() called K.armOf(r, col, o.data).cells.get(id) for every historical Conveyor run,
// scanning every task's cells in each run to build a full Map just to look up 1 task ID.
test('Task: overTime looks up the shown task directly without scanning unrelated tasks in historical runs', async () => {
  const set = BH.study(), id = TASKS[0], id7 = BH.OLDS[1][1], id6 = BH.OLDS[2][1];
  set.shows[id7].tasks[0].cells[0] = { ...set.shows[id7].tasks[0].cells[0], result: 'not run: image failed', resolved: null };
  set.shows[id6].tasks = set.shows[id6].tasks.filter((t) => t.id !== id);
  let otherCellReads = 0;
  BH.OLDS.forEach(([, runId]) => {
    set.shows[runId].tasks.forEach((t) => {
      if (t.id === id) return;
      const cells = t.cells;
      Object.defineProperty(t, 'cells', { configurable: true, get() { otherCellReads += 1; return cells; } });
    });
  });
  const w = v2({ query: '?tab=bench&view=task' });
  BH.open(w, set);
  await settle(); await settle();
  const dots = Array.from(page(w).querySelectorAll('.bench-vd'), (d) => d.textContent);
  assert.deepEqual(dots, ['1.4.0', '1.5.0', '1.8.0', '1.9.0'], 'graded runs keep their dots while ungraded and missing-task runs are skipped');
  assert.equal(otherCellReads, 0, 'overTime does not read cells of unrelated tasks to build a per-run Map');
});

// Bug it catches (D4, E1, E4): Archive for selected runs showed a fake count on a single request, hid per-run failure outcomes,
// double-fired button()'s addEventListener alongside ACT_FEEDBACK's Retry onclick, or kept stale failed state on selection change.
test('Archive selected runs: single request shows unnumbered ring, failure shows per-run outcome, and Retry sends unfinished runs', async () => {
  const set = BH.study(), [r1, r2, r3] = [BH.OLDS[3][1], BH.OLDS[4][1], BH.OLDS[2][1]];
  const w = await opened(set);
  go(w, 'score');
  await settle();
  const box1 = act(bp(w), `pick-${r1}`), box2 = act(bp(w), `pick-${r2}`);
  box1.checked = true; box1.dispatchEvent(new w.Event('change'));
  box2.checked = true; box2.dispatchEvent(new w.Event('change'));
  await settle();
  let resolveReq;
  w.reply = new Promise((r) => { resolveReq = r; });
  w.posts.splice(0);
  act(bp(w), 'archive-runs').click();
  await settle();
  const archBtn = () => act(bp(w), 'archive-runs');
  assert.equal(archBtn().textContent, 'Archiving', 'unnumbered ring for single request with no confirmed items');
  assert.equal(archBtn().querySelector('.af-fill'), null, 'no fill bar with 0 confirmed runs');
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => p.body.args), [['runs', 'archive', r1, r2]]);
  resolveReq({ ok: false, status: 409, text: () => Promise.resolve(`conveyor: run ${r2} has not ended: stop it first`) });
  await settle(); await settle();
  assert.equal(archBtn().textContent, 'Try again');
  assert.match(archBtn().nextElementSibling?.textContent || '', /1 not archived, 1 not sent/);
  const row2 = page(w).querySelector(`tr[data-run="${r2}"]`);
  assert.ok(row2.classList.contains('is-bad'), 'failed run row is marked bad');
  assert.match(row2.textContent, /Not archived.*has not ended/);
  // E1: clicking Retry must send exactly one request (no double-fire from button()'s addEventListener).
  w.posts.splice(0);
  let resolveRetry;
  w.reply = new Promise((r) => { resolveRetry = r; });
  archBtn().click();
  await settle();
  assert.equal(w.posts.filter((p) => p.url === 'control').length, 1, 'Retry sends exactly one control request');
  assert.equal(page(w).querySelector('[data-said="runs"]'), null, 'no Wait for the answer to the last action message');
  resolveRetry({ ok: false, status: 409, text: () => Promise.resolve(`conveyor: run ${r2} still busy`) });
  await settle(); await settle();
  // E4: changing selection to r3 clears the stale failed state from [r1, r2].
  const b1 = act(bp(w), `pick-${r1}`), b2 = act(bp(w), `pick-${r2}`), b3 = act(bp(w), `pick-${r3}`);
  b1.checked = false; b1.dispatchEvent(new w.Event('change'));
  b2.checked = false; b2.dispatchEvent(new w.Event('change'));
  b3.checked = true; b3.dispatchEvent(new w.Event('change'));
  await settle();
  assert.equal(archBtn().textContent, 'Archive', 'changing selection clears stale Try again state');
  assert.equal(archBtn().dataset.afRetry, undefined, 'afRetry cleared after selection change');
});

// Bug it catches (F6): runActs() compared st.items.join(',') to ids.join(','), so retrying only the unarchived run
// after a partial failure wiped the retry's own failure state, row error, and Retry button while B.sel still held both.
test('Archive selected runs: partial retry failure keeps failure state, row error, and Retry button while both stay selected', async () => {
  const set = BH.study(), [r1, r2] = [BH.OLDS[3][1], BH.OLDS[4][1]];
  const w = bench(), d = BH.open(w, set);
  await settle(); await settle();
  go(w, 'score');
  await settle();
  for (const id of [r1, r2]) {
    const b = act(bp(w), `pick-${id}`);
    b.checked = true; b.dispatchEvent(new w.Event('change'));
  }
  await settle();
  // Hold the first Archive request while a new snapshot + history read confirms r1 archived, then fail with 409 on r2.
  let resolveReq;
  w.reply = new Promise((r) => { resolveReq = r; });
  act(bp(w), 'archive-runs').click();
  await settle();
  set.hist = { ...set.hist, runs: set.hist.runs.map((r) => (r.id === r1 ? { ...r, archived: '2026-12-30T00:00:00Z' } : r)) };
  const snap = JSON.parse(JSON.stringify(d));
  snap.panels.bench.data.bench.runsKey = 'partial-r1';
  next(w, snap);
  await settle(); await settle();
  resolveReq({ ok: false, status: 409, text: () => Promise.resolve(`conveyor: run ${r2} has not ended: stop it first`) });
  await settle(); await settle();
  const archBtn = () => act(bp(w), 'archive-runs');
  assert.equal(archBtn().textContent, 'Try the 1 again', 'only unarchived r2 is queued for retry');
  w.posts.splice(0);
  w.reply = Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve(`conveyor: run ${r2} still locked`) });
  archBtn().click();
  await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => p.body.args), [['runs', 'archive', r2]]);
  assert.equal(archBtn().textContent, 'Try again', 'retry failure keeps Retry button while both runs remain selected');
  assert.equal(archBtn().dataset.afRetry, '1', 'afRetry stays set after partial retry failure');
  const row2 = page(w).querySelector(`tr[data-run="${r2}"]`);
  assert.ok(row2.classList.contains('is-bad'), 'r2 row stays marked bad after partial retry failure');
  assert.match(row2.textContent, /Not archived.*still locked/, 'r2 keeps refusal reason after partial retry failure');
});

// Bug it catches (F2, F7): Bench cleared stale runs feedback only inside runActs(picked) when picked.length > 0, so
// Clear, unchecking the last row, or unchecking pick-all left stale row states, error toasts, and afRetry=1 (bypassing twice()).
test('Scoreboard: Clear, unchecking the last row, and unchecking pick-all clear stale Archive and Delete feedback', async () => {
  const selectAndFail = async (verb, mode) => {
    const set = BH.study(), [r1, r2] = [BH.OLDS[3][1], BH.OLDS[4][1]];
    const w = await opened(set);
    go(w, 'score');
    await settle();
    for (const id of [r1, r2]) {
      const b = act(bp(w), `pick-${id}`);
      b.checked = true; b.dispatchEvent(new w.Event('change'));
    }
    await settle();
    w.reply = Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve(`conveyor: run ${r2} busy`) });
    const btn = act(bp(w), `${verb}-runs`);
    btn.click();
    if (verb === 'delete') btn.click();
    await settle(); await settle();
    assert.equal(act(bp(w), `${verb}-runs`).dataset.afRetry, '1');
    if (mode === 'clear') act(bp(w), 'sel-clear').click();
    else if (mode === 'pick-all') { const all = act(bp(w), 'pick-all'); all.checked = false; all.dispatchEvent(new w.Event('change')); }
    else {
      for (const id of [r1, r2]) {
        const b = act(bp(w), `pick-${id}`);
        b.checked = false; b.dispatchEvent(new w.Event('change'));
      }
    }
    await settle();
    assert.equal(w.ACT_FEEDBACK.stateOf(`bench:sample:runs:${verb}`), null, `${verb}/${mode}: runs feedback cleared`);
    assert.equal(w.document.querySelector('#toast-stack .toast.bad'), null, `${verb}/${mode}: no stale error toast`);
    for (const id of [r1, r2]) {
      const tr = page(w).querySelector(`tr[data-run="${id}"]`);
      assert.equal(tr.classList.contains('is-bad'), false, `${verb}/${mode}: ${id} drops .is-bad`);
      assert.equal(tr.querySelector('.af-state'), null, `${verb}/${mode}: ${id} drops .af-state`);
    }
    if (verb === 'delete') {
      for (const id of [r1, r2]) {
        const b = act(bp(w), `pick-${id}`);
        b.checked = true; b.dispatchEvent(new w.Event('change'));
      }
      await settle();
      const del = act(bp(w), 'delete-runs');
      assert.equal(del.textContent, 'Delete', `${mode}: re-selected Delete does not keep Try again`);
      assert.equal(del.dataset.afRetry, undefined, `${mode}: re-selected Delete drops afRetry`);
      w.posts.splice(0);
      del.click();
      assert.equal(w.posts.filter((p) => p.url === 'control').length, 0, `${mode}: Delete re-arms twice()`);
    }
  };
  await selectAndFail('archive', 'clear');
  await selectAndFail('archive', 'uncheck');
  await selectAndFail('delete', 'clear');
  await selectAndFail('delete', 'pick-all');
});
