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

// Bug it catches: Versions reads an older pair (v1.7.0 to v1.8.0) whole, but its answer marked no task as read, so
// Compare of the same pair in the same order asked `bench swe diff` again for a flipped task whose reading it had.
test('Compare of a pair Versions read whole asks no second diff, and shows the reading it has', async () => {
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
  // Each pair's answer has the one flip of v1.7.0 to v1.8.0 (task 37, now resolved) with its reading.
  w.reply = BH.reply(JSON.stringify({ flipped: [{ task: TASKS[37], a: { resolved: false }, b: { resolved: true }, reading }] }));
  finish(BH.reply(JSON.stringify({ flipped: [] })));
  // Versions asks for one pair at a time, each after the answer before it: 5 pairs.
  for (let i = 0; i < 12; i += 1) await settle();
  const read = new Set(w.posts.splice(0).map((p) => p.body.args).filter((a) => a[0] === 'diff').map((a) => `${a[1]}|${a[2]}`));
  assert.equal(read.size, 5, `Versions read each pair of the 6 versions: ${[...read].join(', ')}`);
  BH.go(w, 'compare');
  await settle(); await settle();
  await pick(w, 'cmp-a', 'ver:v1.7.0');
  await pick(w, 'cmp-b', 'ver:v1.8.0');
  const again = w.posts.splice(0).map((p) => p.body.args).filter((a) => a[0] === 'diff' && read.has(`${a[1]}|${a[2]}`));
  assert.deepEqual(again, [], 'Compare asks no diff of a pair Versions read whole');
  const row = page(w).querySelector(`.bench-flips tr[data-task="${TASKS[37]}"]`);
  assert.ok(row, 'Compare shows the flip of v1.7.0 to v1.8.0');
  assert.equal(text(row.lastElementChild), reading, 'the reading Versions read');
});
