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
