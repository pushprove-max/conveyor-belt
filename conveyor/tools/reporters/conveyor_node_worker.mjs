// SPDX-License-Identifier: Apache-2.0
// A test worker of the pack's test.poolCommand protocol (docs/configuration.md) for node:test files. It reads a test
// file's path a line on its stdin (from its working folder, the top of the checkout) and, for each, prints
// `== <file>`, the file's output, `TESTRUN sec<TAB><file><TAB><clock s><TAB><CPU s>` and `-- ok <file>` or
// `-- FAIL <file>`, then reads the next path. It exits 0 at the end of its stdin. A line of the file's output that
// starts as an end line does (`-- ok `, `-- FAIL `, `-- timeout `) gets a space before it.
// Each file runs alone, `node --max-old-space-size=4096 --test <file>` timed by testtime.sh (beside this file's
// folder), as a run of one file does: in a process of its own, on its main thread, so its globals, its failures and
// its process.exit() end with it, and its CPU seconds are those of all it started. Only a path that ends in .test.mjs
// or .test.js runs; any other line, and a file that is not there, fails with a line that names it. A file that leaves
// a timer or handle open never ends, as under `node --test`: its time limit stops the worker (its `# timeout:`).
import fs from 'node:fs';
import readline from 'node:readline';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const TESTTIME = fileURLToPath(new URL('../testtime.sh', import.meta.url));
// Not given the NODE_TEST_CONTEXT of a node:test run the worker is in: with it, node runs no file and passes.
const env = { ...process.env };
delete env.NODE_TEST_CONTEXT;
const out = (s) => process.stdout.write(s);
// A line of a file's output that starts as an end line does gets a space before it, so no output of a test is read as
// the file's end (fp_end(), lib/fileeach.sh). Read as latin1, so each byte goes out as it came.
const unend = (l) => (/^-- (ok|FAIL|timeout) /.test(l) ? ` ${l}` : l);
const relay = (s) => {
  let part = '';
  s.setEncoding('latin1');
  s.on('data', (d) => {
    const ls = (part + d).split('\n');
    part = ls.pop();
    if (ls.length) out(Buffer.from(ls.map((l) => `${unend(l)}\n`).join(''), 'latin1'));
  });
  s.on('end', () => { if (part) out(Buffer.from(unend(part), 'latin1')); });
};

// runFile(file) -> true when the file's run passed; its output, and testtime's TESTRUN line last, printed a whole line
// at a time as they come (relay).
const runFile = (file) => new Promise((done) => {
  const c = spawn('bash', [TESTTIME, file, '--', 'bash', '-c', 'exec node --max-old-space-size=4096 --test "$1" 2>&1', 'conveyor_node_worker', file],
    { env, stdio: ['ignore', 'pipe', 'pipe'] });
  relay(c.stdout);
  relay(c.stderr);
  c.on('error', (e) => { out(`conveyor_node_worker: ${file} could not be started: ${e.message}\n`); done(false); });
  c.on('close', (code) => done(code === 0));
});

const lines = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
for await (const file of lines) {
  if (file === '') continue;
  out(`== ${file}\n`);
  let why = '';
  if (!/\.test\.m?js$/.test(file)) why = 'is not the path of a .test.mjs or .test.js file';
  else if (!fs.statSync(file, { throwIfNoEntry: false })?.isFile()) why = 'names no file';
  // A refused line runs nothing: its timing line says so, as the protocol needs one for each file.
  if (why) out(`conveyor_node_worker: the line "${file}" ${why}\nTESTRUN sec\t${file}\t0.0\t0.0\n`);
  const ok = !why && await runFile(file);
  out(`-- ${ok ? 'ok' : 'FAIL'} ${file}\n`);
}
