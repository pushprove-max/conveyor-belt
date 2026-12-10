// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Benchmarks workspace across a change of project and back: Compare asks its reading again for a
// side whose results were replaced while the other project was shown, and not for a pair whose results stayed. Shared
// setup: dashboard-view.helpers.mjs (BH) and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { settle, act, cases, BH, deliver } from './dashboard-view.helpers.mjs';
import { v2, two, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { bp, TASKS } = BH;
const go = (w, p) => w.document.querySelector(`#sub-${p}`).click();
const sent = (w) => w.posts.splice(0).map((p) => p.body.args);
const flip = (reading) => JSON.stringify({ flipped: [{ task: TASKS[25], a: { resolved: true }, b: { resolved: false }, ...(reading ? { reading } : {}) }] });
const tick2 = async () => { await settle(); await settle(); };
// Benchmarks with two projects, sample shown, both served from set (its history read at each GET), the model's
// answer to a diff reply.
async function twoProjects(set, reply) {
  const w = v2({ query: '?tab=bench' }), d = two();
  w.benchBody = (url) => { const m = /&run=([^&]+)$/.exec(url); return m ? set.shows[decodeURIComponent(m[1])] || null : set.hist; };
  const part = d.panels.bench.data;
  Object.assign(part.bench, { live: set.live, versions: set.versions });
  part.drift = set.drift;
  Object.assign(part, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...JSON.parse(JSON.stringify(part)), repo: 'widgetshop' } } });
  deliver(w, d);
  await tick2();
  w.reply = BH.reply(reply);
  showAt(w, 'sample');
  await tick2();
  go(w, 'compare');
  await tick2();
  return w;
}
async function awayAndBack(w) {
  showAt(w, 'widgetshop');
  await tick2();
  return async () => { showAt(w, 'sample'); await tick2(); go(w, 'compare'); await tick2(); };
}

// Bug it guards: the first history read after a return had no runs of before to compare with, so a run deleted on the
// build machine while another project was shown, and run again under the same results keys, left the old reading kept.
test('Compare: a side run again while another project was shown has its reading asked again on return', async () => {
  const set = BH.study();
  const w = await twoProjects(set, flip('It read the review.'));
  assert.deepEqual(sent(w).map((a) => a[0]), ['diff'], 'the first draw asks once');
  const back = await awayAndBack(w);
  // On the build machine: the study run deleted and run again, the same arms and keys under a new id.
  const again = 'r20261109T030000-9';
  set.hist = { ...set.hist, runs: set.hist.runs.map((r) => (r.id === BH.STUDY ? { ...r, id: again } : r)) };
  set.shows = { ...set.shows, [again]: set.shows[BH.STUDY] };
  await back();
  assert.deepEqual(sent(w).map((a) => a[0]), ['diff'], 'the pair of results replaced is asked again');
});

// Bug it guards: a change of project set Compare's change count back to 0, so on return a pair with a reading missing
// looked changed since its last ask and the model was asked again, though no picker or result changed.
test('Compare: a reading missing is not asked again after a change of project and back', async () => {
  const set = BH.study();
  const w = await twoProjects(set, flip(null));
  const pick = async (a, v) => { const s = act(bp(w), a); s.value = v; s.dispatchEvent(new w.Event('change')); await tick2(); };
  const first = act(bp(w), 'cmp-a').value;
  await pick('cmp-a', 'arm:caveman');
  await pick('cmp-a', first);
  assert.equal(sent(w).filter((a) => a[0] === 'diff').length > 0, true, 'the pickers asked');
  const back = await awayAndBack(w);
  await back();
  assert.equal(act(bp(w), 'cmp-a').value, first, 'the same pair is shown');
  assert.deepEqual(sent(w), [], 'the missing reading is not asked again');
});

// Bug it catches: a change of project set Compare's sides to none, so Back to the project's address with the same pair
// read the sides as a picker change and the model was asked again for a reading still missing.
test('Compare: a reading missing is not asked again after Scoreboard, a change of project and Back', async () => {
  const w = await twoProjects(BH.study(), flip(null)), s = act(bp(w), 'cmp-a');
  s.value = 'arm:caveman'; s.dispatchEvent(new w.Event('change'));
  await tick2();
  assert.equal(sent(w).filter((a) => a[0] === 'diff').length, 2, 'the first draw and the pair picked each ask once');
  const pair = [act(bp(w), 'cmp-a').value, act(bp(w), 'cmp-b').value];
  go(w, 'score');
  await tick2();
  showAt(w, 'widgetshop');
  await tick2();
  const back = new Promise((r) => w.addEventListener('popstate', r, { once: true }));  // jsdom moves Back in a later task
  w.history.back();
  await back;
  await tick2();
  assert.match(w.location.search, /cmpa=/, `Back gave no address with Compare's sides: ${w.location.href}`);
  go(w, 'compare');
  await tick2();
  assert.deepEqual([act(bp(w), 'cmp-a').value, act(bp(w), 'cmp-b').value], pair, 'the same pair is shown');
  assert.deepEqual(sent(w), [], 'the missing reading is not asked again');
});
