// SPDX-License-Identifier: Apache-2.0
// Tests of nodefile.mjs runNodeFile(), the node:test pool worker's run of one file, under the rule Stop a card's tests
// at the first failure.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));

// Bug it catches: with a red mark to make, the worker named node's default reporter to stdout even when NODE_OPTIONS
// named spec already (the pack's report settings that `conveyor.sh setup` writes), so each case printed twice.
// A real worker process: what node prints depends on the NODE_OPTIONS and command line the worker starts it with,
// and runNodeFile() reads NODE_OPTIONS from the environment its module was loaded in.
test('node worker prints each case once when NODE_OPTIONS names a reporter', { timeout: 60000 }, async (t) => {
  const d = fs.mkdtempSync(path.join(os.tmpdir(), 'nodefile-'));
  t.after(() => fs.rmSync(d, { recursive: true, force: true }));
  fs.writeFileSync(path.join(d, 'g.test.mjs'), "import test from 'node:test';\ntest('a passes', () => {});\n");
  const env = { ...process.env, CONVEYOR_TEST_RED: path.join(d, 'w.red'),
    NODE_OPTIONS: '--test-reporter=spec --test-reporter-destination=stdout' };
  delete env.NODE_TEST_CONTEXT;
  delete env.CONVEYOR_TEST_LOG;
  const c = spawn(process.execPath, [path.join(HERE, 'conveyor_node_worker.mjs')], { cwd: d, env, stdio: ['pipe', 'pipe', 'inherit'] });
  t.after(() => c.kill());
  let out = '';
  c.stdout.on('data', (x) => { out += x; });
  c.stdin.end('g.test.mjs\n');
  const code = await new Promise((done) => c.on('close', done));
  assert.equal(code, 0, out);
  assert.equal((out.match(/^\s*✔ a passes/gm) || []).length, 1, out);
});
