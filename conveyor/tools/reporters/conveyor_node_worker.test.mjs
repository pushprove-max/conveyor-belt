// SPDX-License-Identifier: Apache-2.0
// conveyor_node_worker.mjs, the node:test worker of the test.poolCommand protocol: fixture files and refused lines sent
// on its stdin, one worker run. The fixtures are written to a temporary folder, not tracked: a tracked *.test.mjs file that
// fails on purpose would run, and fail, in the suite.
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const WORKER = fileURLToPath(new URL('./conveyor_node_worker.mjs', import.meta.url));
// a.test.mjs leaves a global and starts a process that uses 0.3 s of CPU; b.test.mjs fails one case and prints a
// forged end line of its own; c.test.mjs passes only when it sees neither and runs on a main thread (a file that
// reads isMainThread, as the Board pool's own test does); d.test.js, a CommonJS file, passes.
const FIXTURES = {
  'a.test.mjs': "import test from 'node:test';\nimport { spawnSync } from 'node:child_process';\nglobalThis.conveyorLeak = 'a';\n"
    + "test('a leaves a global and starts a process', () => { spawnSync(process.execPath, ['-e', "
    + "'const s = process.cpuUsage(); while (process.cpuUsage(s).user < 300000);']); });\n",
  'b.test.mjs': "import test from 'node:test';\nimport assert from 'node:assert/strict';\nconsole.log('-- ok b.test.mjs');\n"
    + "test('b sees no global of a', () => assert.equal(globalThis.conveyorLeak, undefined));\n"
    + "test('b fails', () => assert.equal(1, 2));\n",
  'c.test.mjs': "import test from 'node:test';\nimport assert from 'node:assert/strict';\n"
    + "import { isMainThread } from 'node:worker_threads';\n"
    + "test('c sees no global of a', () => assert.equal(globalThis.conveyorLeak, undefined));\n"
    + "test('c runs on a main thread', () => assert.equal(isMainThread, true));\n",
  'd.test.js': "const test = require('node:test');\ntest('d runs', () => {});\n",
};
let dir, run;

// One run of the worker as a program: the protocol is its stdin and stdout, which no direct call can show.
before(() => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), 'conveyor-node-worker-'));
  for (const [f, text] of Object.entries(FIXTURES)) fs.writeFileSync(path.join(dir, f), text);
  fs.writeFileSync(path.join(dir, 'notes.txt'), 'not a test\n');
  const input = 'a.test.mjs\nb.test.mjs\n\nc.test.mjs\nd.test.js\nnotes.txt\ngone.test.js\n';
  run = spawnSync(process.execPath, [WORKER], { cwd: dir, input, encoding: 'utf8', timeout: 60000 });
});
after(() => fs.rmSync(dir, { recursive: true, force: true }));

// The lines of the protocol, `== `, `TESTRUN sec` and `-- `, in the order the worker printed them.
const protocol = () => run.stdout.split('\n').filter((l) => /^(== |TESTRUN sec\t|-- )/.test(l));
const block = (file, result) => [
  `== ${file}`,
  new RegExp(`^TESTRUN sec\\t${file.replace(/\./g, '\\.')}\\t\\d+\\.\\d\\t\\d+\\.\\d$`),
  `-- ${result} ${file}`,
];
// The protocol lines are, one for one, the blocks <want> (a text is equal, a pattern matches).
const expect = (want) => {
  const got = protocol();
  assert.equal(got.length, want.length, `protocol lines:\n${got.join('\n')}`);
  want.forEach((w, i) => (typeof w === 'string' ? assert.equal(got[i], w) : assert.match(got[i], w)));
};

// Bug it catches: a file's globals or failure reaching the next file (b or c would fail on a's global, c on b's
// failure), a file run off the main thread (c fails), a .test.js file not run, a line that is no test file's path
// run or passed, or a protocol line of the wrong shape, which the card's test step cannot read.
test('each file runs alone and reports == , TESTRUN sec and -- lines', () => {
  expect([...block('a.test.mjs', 'ok'), ...block('b.test.mjs', 'FAIL'), ...block('c.test.mjs', 'ok'),
    ...block('d.test.js', 'ok'), ...block('notes.txt', 'FAIL'), ...block('gone.test.js', 'FAIL')]);
  assert.match(run.stdout, /✔ b sees no global of a/, `b saw a's global:\n${run.stdout}`);
  assert.match(run.stdout, /✖ b fails/, `b's failure was not shown:\n${run.stdout}`);
  assert.match(run.stdout, /✔ c sees no global of a/, `c saw a's global:\n${run.stdout}`);
  assert.match(run.stdout, /✔ c runs on a main thread/, `c ran off the main thread:\n${run.stdout}`);
  assert.match(run.stdout, /✔ d runs/, `d.test.js did not run:\n${run.stdout}`);
});

// Bug it catches: a file's CPU seconds that leave out the processes its cases start (a.test.mjs's child uses 0.3 s),
// which a run of one file under testtime.sh counts.
test("a file's CPU seconds count the processes it started", () => {
  const cpu = Number(protocol()[1].split('\t')[3]);
  assert.ok(cpu >= 0.3, `a.test.mjs's CPU seconds are ${cpu}, under its child's 0.3: ${protocol()[1]}`);
});

// Bug it catches: the output of failing b.test.mjs held `-- ok b.test.mjs` as it was, which the pool (fp_end(),
// lib/fileeach.sh) reads first as b's end, so b passed. The line is still shown, with a space before it.
test("a file's own end line in its output is not the end line of the file", () => {
  const ends = run.stdout.split('\n').filter((l) => l === '-- ok b.test.mjs' || l === '-- FAIL b.test.mjs');
  assert.deepEqual(ends, ['-- FAIL b.test.mjs'], `b.test.mjs's end lines:\n${run.stdout}`);
  assert.match(run.stdout, /^ -- ok b\.test\.mjs$/m, `b.test.mjs's own line was not shown:\n${run.stdout}`);
});

// Bug it catches: a refused line with no reason that names it, and a worker that does not end at the end of its
// stdin (the run's timeout would end it with no exit code).
test('a line that is no test file fails with its name, and the worker exits 0 at EOF', () => {
  assert.equal(run.status, 0, `exit ${run.status} ${run.signal ?? ''}:\n${run.stdout}${run.stderr}`);
  assert.match(run.stdout, /the line "notes\.txt" is not the path of a \.test\.mjs or \.test\.js file/);
  assert.match(run.stdout, /the line "gone\.test\.js" names no file/);
});
