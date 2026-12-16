// SPDX-License-Identifier: Apache-2.0
// The Benchmarks tab's rules as the Board reads them, called with plain data: an arm's version label (panels/bench.js
// verOf, colName) and which kept diffs a run's delete makes stale (parts/bench-versions.js goneKeys, forget).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (name) => readFileSync(new URL(`../../dashboard/${name}`, import.meta.url), 'utf8');
// The panel gives its kit (K) to each part it uses: the stub keeps it, and the Versions part is made with it.
let K = null;
const parts = {}, noop = () => {};
const window = { DASH_BENCH_PAGES: [], addEventListener: noop, DASH_APP: { part: (name, fn) => { parts[name] = fn; }, use: (name, k) => { K = k; return {}; }, panel: noop } };
vm.runInNewContext(read('panels/bench.js'), { window, document: { addEventListener: noop } });
vm.runInNewContext(read('parts/bench-versions.js'), { window });
const { goneKeys, forget } = parts['bench-versions'](K);
vm.runInNewContext(read('parts/bench-score.js'), { window });
const { patchSaid, hiddenSaid, pricedSaid } = parts['bench-score'](K);
vm.runInNewContext(read('parts/bench-run.js'), { window });
const { reachable } = parts['bench-run'](K);
// A Scoreboard row of the few-task page (bench-score.js rowOf) as the notes read it: arm label, its cells' patches
// ([path, added, removed] each), its cost (null: not priced), resolved k of n and its kept classes (null: not kept).
const row = (label, patches, { cost = 1, k = 1, n = 1, cls = null } = {}) => ({ a: { label }, k, n, cls,
  f: { cost, cs: patches.map((p) => ({ patch: p.map(([path, added, removed]) => ({ path, added, removed })) })) } });
const E = 'abcdef0'.padEnd(40, '1');

// Bug it catches: a run of no version named was labelled "main <commit>", though its commit may not be main's tip.
test('verOf: a commit with no version is shown alone; main and a version keep their words', () => {
  assert.equal(K.verOf({ version: '', engine: E }), 'abcdef0');
  assert.equal(K.colName({ arm: 'conveyor', kind: 'conveyor', label: 'Conveyor', version: null, engine: E }), 'Conveyor abcdef0');
  assert.equal(K.verOf({ version: 'main', engine: E }), 'main abcdef0');
  assert.equal(K.verOf({ version: '1.9.0', engine: E }), 'v1.9.0');
  assert.equal(K.verOf({ version: '', engine: null }), 'not kept');
});

// Bug it catches: any delete emptied every kept diff, so Compare showed "not kept" and asked the model again for pairs
// whose results the delete left as they were (a refused run has none; a result another run shows stays).
test('goneKeys: only a key whose results the delete takes away makes its diffs stale', () => {
  const col = (key, done, notRun) => ({ key, done, notRun });
  const refused = { id: 'r1', state: 'refused', cols: [col('solo', 0, 0)], shared: {} };
  assert.deepEqual([...goneKeys([refused], ['r1'])], [], 'a run that ran nothing takes no result');
  const kept = { id: 'r2', cols: [col('solo', 2, 0)], shared: { 'solo/t1': ['r3'], 'solo/t2': ['r3'] } };
  assert.deepEqual([...goneKeys([kept], ['r2'])], [], 'each result stays: another run shows it');
  assert.deepEqual([...goneKeys([kept], ['r2', 'r3'])], ['solo'], 'the run that shows them is deleted too');
  const unread = { id: 'r4', cols: [{ key: 'caveman' }], shared: {} };
  assert.deepEqual([...goneKeys([unread], ['r4'])], ['caveman'], 'counts not read count as gone');
  const D = new Map([['conveyor-9|solo', { a: 'conveyor-9', b: 'solo' }], ['conveyor-9|caveman', { a: 'conveyor-9', b: 'caveman' }]]);
  forget(D, new Set(['caveman']));
  assert.deepEqual([...D.keys()], ['conveyor-9|solo'], 'a pair with no key gone keeps its diff');
});

// Bug it catches: the few-task patch note said "made the same one-line fix" for two different one-line edits of one
// file (the results keep each file's counts, not its lines), and called +1 in a.py with -1 in b.py a one-line fix
// (the larger of the totals, not the sum over the files).
test('patchSaid: same files and counts say a change of that size to the same files, its size summed over the files', () => {
  const one = patchSaid([row('Conveyor', [[['a.py', 1, 1]]]), row('Solo', [[['a.py', 1, 1]]])]);
  assert.doesNotMatch(one, /same .*fix/, one);
  assert.match(one, /All two made a one-line change to the same code file\./);
  const two = patchSaid([row('Conveyor', [[['a.py', 1, 0], ['b.py', 0, 1]]]), row('Solo', [[['a.py', 1, 0], ['b.py', 0, 1]]])]);
  assert.match(two, /All two made a 2-line change to the same 2 code files\./, two);
});

// Bug it catches: with one arm keeping the harness report and one not, the callout counted both arms and said the
// report is removed from all the results.
test('hiddenSaid: only the arms whose results lack the harness report are counted and named', () => {
  const said = hiddenSaid([row('Conveyor', [[]], { cls: ['resolved'] }), row('Solo', [[]], { k: 0 })]);
  assert.match(said, /^Solo did not pass the task's hidden tests: that is all its results keep\. Its run records/, said);
  assert.doesNotMatch(said, /Conveyor|all the results|of 2 arms/, said);
  assert.equal(hiddenSaid([row('Conveyor', [[]], { cls: ['resolved'] })]), '', 'no callout when every arm keeps the report');
});

// A Scoreboard row (bench-score.js rowOf) as hiddenSaid reads each task's class: cls is null when any task has none.
const classRow = (label, classes, k) => ({ a: { label }, k, n: classes.length, cls: classes.every(Boolean) ? classes : null, f: { cs: classes.map((c) => ({ class: c })) } });

// Bug it catches: an arm with an older task result that has no harness report and a newer one that has it (rowOf's cls
// is null) was said to keep resolved yes or no alone, with its harness report removed.
test('hiddenSaid: an arm that keeps the report for some tasks only is not said to have it removed', () => {
  const said = hiddenSaid([classRow('Conveyor', [undefined, 'resolved'], 2), classRow('Solo', [undefined, undefined], 1)]);
  assert.match(said, /^Solo did not pass the tasks' hidden tests: that is all its results keep\./, said);
  assert.match(said, /Conveyor keeps the harness report for some tasks only/, said);
  assert.doesNotMatch(said, /Conveyor (each|and|passed|did not)/, said);
});

// Bug it catches: a task with no patch keeps class "nopatch" (conveyor/bench/swe.sh) with no harness run, but the
// callout counted any kept class as a kept report, so an arm with an older classless task and a nopatch task was said
// to keep the report for some tasks, though neither task has one.
test('hiddenSaid: a nopatch class is not a kept harness report', () => {
  const said = hiddenSaid([classRow('Solo', [undefined, 'nopatch'], 0)]);
  assert.doesNotMatch(said, /for some tasks only/, said);
  assert.match(said, /^Solo did not pass the tasks' hidden tests: that is all its results keep\./, said);
});

// Bug it catches: an arm with one task not priced made the note say agent arms report no usage that can be priced,
// though its other tasks were priced.
test('pricedSaid: a cost left out says one task was not priced, not that no usage can be priced', () => {
  const said = pricedSaid([row('Conveyor', [[]], { cost: null }), row('Solo', [[]])]);
  assert.match(said, /^"Not priced": an arm's cost is left out when one of its tasks/, said);
  assert.doesNotMatch(said, /report no usage/);
  assert.equal(pricedSaid([row('Solo', [[]])]), '', 'no note when every cost shows');
});

// Bug it catches: Run this task again stayed off for a task run with a non-default seed when the build machine had no
// default task list, as the empty default order was read as "the task is not in the pinned order".
test('reachable: an unknown default order or a run on its own revision does not keep Run this task again off', () => {
  assert.equal(reachable([], 'astropy__astropy-12907', ['{"seed":"other"}']), true, 'no default task list: the engine decides');
  assert.equal(reachable(['django__django-11099'], 'astropy__astropy-12907', ['{"revision":"r2"}']), true, 'its own revision takes its own list');
  assert.equal(reachable(['django__django-11099'], 'astropy__astropy-12907', ['{"seed":"other"}']), false, 'a seed alone keeps the default revision\'s tasks');
  assert.equal(reachable(['django__django-11099'], 'django__django-11099', ['{}']), true);
});
