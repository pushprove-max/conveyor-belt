// SPDX-License-Identifier: Apache-2.0
// The Benchmarks tab's Versions & Drift and Compare (parts/bench-versions.js) on the study of BH.study(): the diffs a
// pair asks for (`bench swe diff`). Its own file: the Benchmarks file
// (dashboard-view.ct2-bench-4.test.mjs) is at its size limit.
import assert from 'node:assert/strict';
import { settle, act, cases, BH } from './dashboard-view.helpers.mjs';
import { v2, flat as text } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { bp, page, TASKS } = BH;
const pick = async (w, a, v) => { const s = act(bp(w), a); s.value = v; s.dispatchEvent(new w.Event('change')); await settle(); await settle(); };

// Versions used to pay for readings. Its commits alone must not satisfy Compare for the same keys.
test('Versions skips readings and Compare asks for the visible task of the same pair', async () => {
  const w = v2({ query: '?tab=bench' }), reading = 'It read the review.';
  BH.open(w, BH.study());
  await settle(); await settle();
  // While Compare holds the request, Versions used to show missing steps and commits for every waiting pair.
  let finish;
  w.reply = new Promise((resolve) => { finish = resolve; });
  BH.go(w, 'compare');
  BH.go(w, 'versions');
  assert.equal(w.posts.splice(0).length, 1, 'only Compare has asked');
  const steps = Array.from(page(w).querySelectorAll('.bench-versions tbody tr'), (r) => text(r.lastElementChild));
  assert.deepEqual(steps.slice(1), Array(5).fill('Reading the diff…'));
  assert.equal(text(page(w).querySelector('.bench-flips tbody tr').lastElementChild), 'Reading the diff…');
  const flip = { task: TASKS[37], a: { resolved: false }, b: { resolved: true }, reading: null };
  w.reply = BH.reply(JSON.stringify({ flipped: [flip] }));
  finish(BH.reply(JSON.stringify({ flipped: [] })));
  // Versions asks for one pair at a time, each after the answer before it: 5 pairs.
  for (let i = 0; i < 12; i += 1) await settle();
  const requests = w.posts.splice(0).map((p) => p.body.args).filter((a) => a[0] === 'diff');
  requests.forEach((a) => assert.deepEqual(a.slice(3), ['--json', '--no-readings']));
  const read = new Set(requests.map((a) => `${a[1]}|${a[2]}`));
  assert.equal(read.size, 5, `Versions read each pair of the 6 versions: ${[...read].join(', ')}`);
  w.reply = BH.reply(JSON.stringify({ flipped: [{ ...flip, reading }] }));
  BH.go(w, 'compare');
  await settle(); await settle();
  await pick(w, 'cmp-a', 'ver:v1.7.0');
  await pick(w, 'cmp-b', 'ver:v1.8.0');
  const again = w.posts.splice(0).map((p) => p.body.args).filter((a) => a[0] === 'diff' && read.has(`${a[1]}|${a[2]}`));
  assert.deepEqual(again.map((a) => a.slice(3)), [['--json', '--readings', TASKS[37]]], 'Compare asks for the shown flip even after Versions');
  const row = page(w).querySelector(`.bench-flips tr[data-task="${TASKS[37]}"]`);
  assert.ok(row, 'Compare shows the flip of v1.7.0 to v1.8.0');
  assert.equal(text(row.lastElementChild), reading, 'the reading Compare requested');
});
