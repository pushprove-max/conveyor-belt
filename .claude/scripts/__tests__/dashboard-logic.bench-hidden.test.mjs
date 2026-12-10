// SPDX-License-Identifier: Apache-2.0
// The Scoreboard's hidden-tests callout (parts/bench-score.js hiddenSaid), called with plain rows: what it says of an
// arm whose results keep the harness report for some tasks only.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (name) => readFileSync(new URL(`../../dashboard/${name}`, import.meta.url), 'utf8');
// The panel gives its kit (K) to each part it uses: the stub keeps it, and the Scoreboard part is made with it.
let K = null;
const parts = {}, noop = () => {};
const window = { DASH_BENCH_PAGES: [], addEventListener: noop, DASH_APP: { part: (name, fn) => { parts[name] = fn; }, use: (name, k) => { K = k; return {}; }, panel: noop } };
vm.runInNewContext(read('panels/bench.js'), { window, document: { addEventListener: noop } });
vm.runInNewContext(read('parts/bench-score.js'), { window });
const { hiddenSaid } = parts['bench-score'](K);
// A Scoreboard row (bench-score.js rowOf) as the callout reads it: arm label, resolved k of n, its kept classes (null:
// one task's class is not kept) and each task's own class.
const row = (label, classes, k) => ({ a: { label }, k, n: classes.length, cls: classes.every(Boolean) ? classes : null, f: { cs: classes.map((c) => ({ class: c })) } });

// Bug it catches: an arm with an older task result that has no harness report and a newer one that has it (rowOf's cls
// is null) was said to keep resolved yes or no alone, with its harness report removed.
test('hiddenSaid: an arm that keeps the report for some tasks only is not said to have it removed', () => {
  const said = hiddenSaid([row('Conveyor', [undefined, 'resolved'], 2), row('Solo', [undefined, undefined], 1)]);
  assert.match(said, /^Solo did not pass the tasks' hidden tests: that is all its results keep\./, said);
  assert.match(said, /Conveyor keeps the harness report for some tasks only/, said);
  assert.doesNotMatch(said, /Conveyor (each|and|passed|did not)/, said);
});

// Bug it catches: a task with no patch keeps class "nopatch" (conveyor/bench/swe.sh) with no harness run, but the
// callout counted any kept class as a kept report, so an arm with an older classless task and a nopatch task was said
// to keep the report for some tasks, though neither task has one.
test('hiddenSaid: a nopatch class is not a kept harness report', () => {
  const said = hiddenSaid([row('Solo', [undefined, 'nopatch'], 0)]);
  assert.doesNotMatch(said, /for some tasks only/, said);
  assert.match(said, /^Solo did not pass the tasks' hidden tests: that is all its results keep\./, said);
});
