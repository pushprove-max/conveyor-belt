// SPDX-License-Identifier: Apache-2.0
// Tests of the case-progress reporters (jest.cjs, node-test.mjs) and of the node:test pool worker
// (conveyor_node_worker.mjs) under the rule Stop a card's tests at the first failure.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const tmp = (t) => {
  const d = fs.mkdtempSync(path.join(os.tmpdir(), 'reporters-'));
  t.after(() => fs.rmSync(d, { recursive: true, force: true }));
  return d;
};

// Bug it catches: jest.cjs marked each case as it ended but printed `TESTRUN cases=` only at the file's end, so while
// the file ran the Board had marks and no total. The first ended case prints its count at once; the file's end prints
// only the rest, so the lines still add up to the file's two cases.
test('jest reporter prints a case count before its file ends', (t) => {
  const Reporter = createRequire(import.meta.url)('./jest.cjs');
  const r = new Reporter();
  r.log = tmp(t);
  const said = [];
  t.mock.method(process.stdout, 'write', (s) => { said.push(String(s)); return true; });
  const file = path.join(process.cwd(), 'a.test.js');
  const a = { status: 'passed', title: 'a', ancestorTitles: [] }, b = { status: 'failed', title: 'b', ancestorTitles: [] };
  r.onTestCaseResult({ path: file }, a);
  const before = said.join('');
  r.onTestCaseResult({ path: file }, b);
  r.onTestFileResult({ path: file }, { testFilePath: file, testResults: [a, b] });
  t.mock.restoreAll();
  assert.equal(before, 'TESTRUN cases=1\n', 'no count was printed as the first case ended');
  const sum = said.join('').match(/^TESTRUN cases=\d+$/gm).reduce((n, l) => n + Number(l.slice('TESTRUN cases='.length)), 0);
  assert.equal(sum, 2, `the count lines do not add up to the file's 2 cases: ${JSON.stringify(said)}`);
});

// Bug it catches: node-test.mjs counted a file's cases as they ended but yielded the count only at the file's
// test:summary, so while the file ran the Board had marks and no total. The count of the first ended case comes before
// the summary is read; the lines add up to the file's two cases.
test('node:test reporter yields a case count before its file ends', async (t) => {
  const was = process.env.CONVEYOR_TEST_LOG;
  process.env.CONVEYOR_TEST_LOG = tmp(t);
  // A copy of its own: the reporter reads CONVEYOR_TEST_LOG as it loads.
  const { default: reporter } = await import(`./node-test.mjs?log=${Date.now()}`);
  if (was === undefined) delete process.env.CONVEYOR_TEST_LOG; else process.env.CONVEYOR_TEST_LOG = was;
  const file = path.join(process.cwd(), 'a.test.mjs');
  const said = [];
  let summaryRead = false;
  const ev = (type, name) => ({ type, data: { file, name, nesting: 0, details: { type: 'test' } } });
  async function* source() {
    for (const n of ['a', 'b']) { yield ev('test:start', n); yield ev('test:pass', n); yield ev('test:complete', n); }
    summaryRead = true;
    yield { type: 'test:summary', data: { file, counts: { skipped: 0, todo: 0 } } };
  }
  for await (const s of reporter(source())) said.push([s, summaryRead]);
  assert.deepEqual(said[0], ['TESTRUN cases=1\n', false], `no count came before the file's end: ${JSON.stringify(said)}`);
  assert.deepEqual(said.pop(), ['TESTRUN skip\ta.test.mjs\t0\t0\n', true]);
  const sum = said.map(([s]) => Number(/^TESTRUN cases=(\d+)$/m.exec(s)[1])).reduce((n, x) => n + x, 0);
  assert.equal(sum, 2, `the count lines do not add up to the file's 2 cases: ${JSON.stringify(said)}`);
});

// Only the real pool shows if runAlone drops the reporter's counts or adds a second line of zeros.
test('Board pool reports zero once for pooled cases and preserves partial skips for files run alone', (t) => {
  const d = tmp(t);
  const board = path.resolve(HERE, '../../../.claude/scripts/__tests__');
  fs.writeFileSync(path.join(d, 'pool.test.mjs'), `import { cases } from ${JSON.stringify(path.join(board, 'dashboard-view.helpers.mjs'))};
const test = cases(import.meta.url);
test('passes', () => {});
`);
  fs.writeFileSync(path.join(d, 'alone.test.mjs'), `import test from 'node:test';
test('first', () => {});
test('second', () => {});
test.skip('later', () => {});
test.todo('planned');
`);
  const env = { ...process.env, CONVEYOR_WORKER_THREADS: '1',
    NODE_OPTIONS: `--test-reporter="${HERE}/node-test.mjs" --test-reporter-destination=stdout` };
  delete env.NODE_TEST_CONTEXT;
  delete env.CONVEYOR_TEST_LOG;
  const r = spawnSync(process.execPath, [path.join(board, 'run-board-pool.mjs')], {
    cwd: d, env, input: 'pool.test.mjs\nalone.test.mjs\n', encoding: 'utf8', timeout: 60000,
  });
  assert.equal(r.status, 0, r.stderr || r.error?.message);
  assert.deepEqual(r.stdout.split('\n').filter((s) => /^(TESTRUN skip|-- )/.test(s)), [
    'TESTRUN skip\tpool.test.mjs\t0\t0', '-- ok pool.test.mjs',
    'TESTRUN skip\talone.test.mjs\t1\t1', '-- ok alone.test.mjs',
  ], r.stdout + r.stderr);
});

// Bug it catches: the node:test pool worker never made its CONVEYOR_TEST_RED mark, so with the rule Stop a card's
// tests at the first failure the other workers ran on until the failed file ended. The fixture's case b waits for the
// mark that case a's failure must make (an fs.watch event, no poll), and times out without it; the file still fails.
// A real worker process: the mark is made by the node --test run that the worker starts.
test('node worker makes its red mark while the failed file still runs', { timeout: 60000 }, async (t) => {
  const d = tmp(t), red = path.join(d, 'w.red');
  fs.writeFileSync(path.join(d, 'f.test.mjs'), `import fs from 'node:fs';
import test from 'node:test';
test('a fails', () => { throw new Error('a'); });
test('b sees the red mark', { timeout: 10000 }, (tc) => new Promise((done) => {
  const seen = () => { if (fs.existsSync(${JSON.stringify(red)})) { w.close(); done(); } };
  // Closed by the case's own time limit too: an open watcher would keep the file's process from ending.
  const w = fs.watch(${JSON.stringify(d)}, { signal: tc.signal }, seen);
  seen();
}));
`);
  const env = { ...process.env, CONVEYOR_TEST_RED: red };
  delete env.NODE_TEST_CONTEXT;
  delete env.CONVEYOR_TEST_LOG;
  const c = spawn(process.execPath, [path.join(HERE, 'conveyor_node_worker.mjs')], { cwd: d, env, stdio: ['pipe', 'pipe', 'inherit'] });
  t.after(() => c.kill());
  let out = '';
  c.stdout.on('data', (x) => { out += x; });
  c.stdin.end('f.test.mjs\n');
  const code = await new Promise((done) => c.on('close', done));
  assert.equal(code, 0, out);
  assert.match(out, /^-- FAIL f\.test\.mjs$/m, out);
  assert.ok(fs.existsSync(red), `no red mark was made:\n${out}`);
  assert.match(out, /^\s*(✔|ok \d+ -) b sees the red mark/m, `case b did not see the mark while its file ran:\n${out}`);
});
