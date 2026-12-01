// SPDX-License-Identifier: Apache-2.0
// The persistent Board test pool (run-board-pool.mjs), which .conveyor/test-full.sh runs every Board .test.mjs file
// through. Bug (#2049): each Board file started node and loaded jsdom again, which cost more than many files' cases.
// The pool runs several files in one process, prints each file's result and `TESTRUN sec` line as a run of one file
// does, and keeps the files apart: a page or a global one file left behind is gone before the next file starts.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const HELP = pathToFileURL(path.join(HERE, 'dashboard-view.helpers.mjs')).href;

// The pool's protocol is its process's stdin and stdout, so the case runs the process: no function of it shows that.
test('the pool runs several files in one process, with each file\'s result and time, and no DOM state of one file in the next', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'board-pool-'));
  try {
    const head = [`import { cases } from '${HELP}';`, "import assert from 'node:assert/strict';", "import { createRequire } from 'node:module';",
      "import { threadId } from 'node:worker_threads';", 'const test = cases(import.meta.url);', `const jsdom = () => createRequire('${HELP}')('jsdom');`];
    // a: leaves a page that listens for an event, and a global; b, on the same thread, must see neither.
    fs.writeFileSync(path.join(dir, 'dashboard-view.a.test.mjs'), [...head,
      "test('a leaves a page and a global behind', () => {",
      "  const w = new (jsdom().JSDOM)('<p>a</p>').window; process.heard = 0; w.addEventListener('ping', () => { process.heard += 1; });",
      "  process.pageOfA = w; process.threadOfA = threadId; process.jsdomOfA = jsdom(); globalThis.leftByA = 'a'; console.log('a said this');",
      '});'].join('\n'));
    fs.writeFileSync(path.join(dir, 'dashboard-view.b.test.mjs'), [...head,
      "test('b sees no page or global of a', () => {",
      "  assert.equal(threadId, process.threadOfA, 'b runs on the thread a ran on');",
      "  assert.equal(jsdom(), process.jsdomOfA, 'the thread loaded jsdom once, for both files');",
      "  assert.equal(globalThis.leftByA, undefined, 'the global a added is gone');",
      "  const w = process.pageOfA; w.dispatchEvent(new w.Event('ping'));",
      "  assert.equal(process.heard, 0, 'the page a made is closed: its listener heard nothing');",
      '});',
      // Bug: the helpers set TZ in a thread's own copy of the environment, so a pool started with TZ=UTC formatted in UTC.
      "test('b formats in the time zone the helpers set', () => {",
      "  assert.equal(Intl.DateTimeFormat().resolvedOptions().timeZone, process.env.TZ, 'the thread\\'s time zone');",
      '});'].join('\n'));
    fs.writeFileSync(path.join(dir, 'dashboard-view.c.test.mjs'), [...head,
      "test('c passes', () => {});", "test('c fails', () => { assert.equal(1, 2); });"].join('\n'));
    // d calls node:test itself: it runs alone, in a process of its own. Bug: a file that named cases() only in a text
    // (as this test file does) ran in the pool, where its own test() threw.
    fs.writeFileSync(path.join(dir, 'dashboard-view.d.test.mjs'),
      "import { test } from 'node:test';\nconst text = `\nconst test = cases(import.meta.url);\n`;\ntest('d runs alone', () => {});\n");
    // e's case starts a process that uses 0.6 s of CPU. Bug: a pooled file's time had only the pool's own CPU.
    fs.writeFileSync(path.join(dir, 'dashboard-view.e.test.mjs'), [...head, "import { execFileSync } from 'node:child_process';",
      "test('e starts a process', () => { execFileSync(process.execPath, ['-e', 'const t = process.cpuUsage(); while (process.cpuUsage(t).user < 6e5);']); });"].join('\n'));
    // A path that is no file fails, and the files after it still run; an empty line is no file.
    const files = ['dashboard-view.a.test.mjs', 'dashboard-view.b.test.mjs', 'gone.test.mjs', '', 'dashboard-view.c.test.mjs', 'dashboard-view.d.test.mjs',
      'dashboard-view.e.test.mjs'];
    const p = spawn(process.execPath, [path.join(HERE, 'run-board-pool.mjs')], { cwd: dir, stdio: ['pipe', 'pipe', 'pipe'], env: { ...process.env, TZ: 'UTC' } });
    let text = '', err = '';
    p.stdout.on('data', (d) => { text += d; });
    p.stderr.on('data', (d) => { err += d; });
    p.stdin.end(`${files.join('\n')}\n`);
    const code = await new Promise((res) => p.on('close', res));
    const said = `the pool given ${files.join(', ')} with TZ=UTC printed:\n${text}${err}`;
    assert.equal(code, 0, said);
    // Each file: its `==` line, its output, its `TESTRUN sec` line and its result, in the order given.
    const blocks = text.split(/^(?=== )/m).filter((b) => b.startsWith('== '));
    const want = { 'dashboard-view.a.test.mjs': 'ok', 'dashboard-view.b.test.mjs': 'ok', 'gone.test.mjs': 'FAIL', 'dashboard-view.c.test.mjs': 'FAIL', 'dashboard-view.d.test.mjs': 'ok',
      'dashboard-view.e.test.mjs': 'ok' };
    assert.deepEqual(blocks.map((b) => b.split('\n')[0].slice(3)), Object.keys(want), said);
    for (const b of blocks) {
      const f = b.split('\n')[0].slice(3), l = b.trimEnd().split('\n');
      assert.match(l.at(-2), new RegExp(`^TESTRUN sec\\t${f.replace(/\./g, '\\.')}\\t\\d+\\.\\d\\t\\d+\\.\\d$`), `${f}: ${said}`);
      assert.equal(l.filter((x) => x.startsWith('TESTRUN sec\t')).length, 1, `${f} has one TESTRUN sec line (d's testtime.sh line is not passed on): ${said}`);
      assert.equal(l.at(-1), `-- ${want[f]} ${f}`, `${f}: ${said}`);
    }
    const of = (f) => blocks.find((b) => b.startsWith(`== ${f}\n`));
    // The CPU of the process e's case started counts in e's time where /proc gives it (Linux); macOS has no /proc.
    if (fs.existsSync('/proc/self/stat')) {
      const cpu = Number(of('dashboard-view.e.test.mjs').match(/^TESTRUN sec\t.*\t([\d.]+)$/m)[1]);
      assert.ok(cpu >= 0.6, `e's CPU seconds are ${cpu}, under the 0.6 its case's process used: ${said}`);
    }
    assert.match(of('dashboard-view.a.test.mjs'), /a said this\n✔ a leaves a page and a global behind \([\d.]+ms\)\n/, said);
    assert.match(of('dashboard-view.b.test.mjs'), /✔ b sees no page or global of a \([\d.]+ms\)\n/, said);
    assert.match(of('dashboard-view.c.test.mjs'), /✔ c passes \([\d.]+ms\)\n✖ c fails \([\d.]+ms\)\n[\s\S]*expected: 2/, said);
    assert.match(of('dashboard-view.d.test.mjs'), /✔ d runs alone/, said);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
