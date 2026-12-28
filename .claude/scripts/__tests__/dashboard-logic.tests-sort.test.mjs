// SPDX-License-Identifier: Apache-2.0
// The Tests table's sort (parts/tests-runs.js sortFiles, window.DASH_TESTS_RULES; called by parts/tests-rows.js
// shownOf()), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const ctx = { window: {} };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/tests-runs.js', import.meta.url), 'utf8'), ctx);

test('Explorer excludes slot wait from work and shows no ratio for missing or empty timings', () => {
  const { workShare } = ctx.window.DASH_TESTS_RULES;
  assert.equal(workShare({ runSec: 45, waitSec: 15 }), '75% work');
  assert.equal(workShare({ runSec: 45 }), '');
  assert.equal(workShare({ runSec: 0, waitSec: 0 }), '');
});

test('Explorer keeps the median change neutral at both colour thresholds', () => {
  const { deltaTone } = ctx.window.DASH_TESTS_RULES;
  assert.deepEqual([null, -0.06, -0.05, 0.2, 0.21].map(deltaTone), ['muted', 'ok', 'muted', 'muted', 'bad']);
});

// Files a, b and c are timed; u is not timed. Each has its CPU s and its Mutants caught.
const files = [
  { file: 'a', cpu: 3, mut: 1, timed: true }, { file: 'u', cpu: 0, mut: 9, timed: false },
  { file: 'b', cpu: 1, mut: 5, timed: true }, { file: 'c', cpu: 2, mut: 5, timed: true },
];
const names = (key, up) => ctx.window.DASH_TESTS_RULES.sortFiles(files, key, up, (f) => f.timed, (f) => f[key === 'mutants' ? 'mut' : key]).map((f) => f.file);

// Bug it catches: a file never timed has no CPU s, so a sort by a timing column put its 0 among the timed files; and a
// sort by Mutants caught (which no run gives) left it last though it has a value.
test('sortFiles: an untimed file sorts by Mutants caught and the name, and goes last by a timing column', () => {
  assert.deepEqual(names('cpu', 1), ['b', 'c', 'a', 'u'], 'CPU s up: u, not timed, last');
  assert.deepEqual(names('cpu', -1), ['a', 'c', 'b', 'u'], 'CPU s down: u, not timed, still last');
  assert.deepEqual(names('mutants', -1), ['u', 'b', 'c', 'a'], 'Mutants caught down: u (9) first; b and c (5 each) keep their order');
  assert.deepEqual(names('file', 1), ['a', 'b', 'c', 'u'], 'File up: u by its name');
});
