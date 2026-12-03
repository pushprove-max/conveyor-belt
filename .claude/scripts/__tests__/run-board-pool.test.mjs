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
import { poolSize, pooled } from './run-board-pool.mjs';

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
    // g runs alone (it names node:test), its cases on the workers of cases(), and each case ends its worker. Bug: when
    // the last worker exited, the cases still queued were left pending, and node:test ended the file with "Promise
    // resolution is still pending but the event loop has already resolved"; now each one fails, and names why.
    fs.writeFileSync(path.join(dir, 'dashboard-view.g.test.mjs'), [...head, '// node:test runs this file alone.',
      ...[1, 2, 3, 4, 5, 6].map((n) => `test('g ${n} ends its worker', () => { process.exit(0); });`)].join('\n'));
    // h's 6 cases each print the thread they ran on. Bug: the pool sized its threads with no poolSize() and no
    // CONVEYOR_WORKER_THREADS (12 at least), so with CONVEYOR_WORKER_THREADS=3 they ran on 6 threads, not 3.
    fs.writeFileSync(path.join(dir, 'dashboard-view.h.test.mjs'), [...head,
      ...[1, 2, 3, 4, 5, 6].map((n) => `test('h ${n}', () => { console.log(\`h ran on thread \${threadId}\`); });`)].join('\n'));
    // A path that is no file fails, and the files after it still run; an empty line is no file.
    const files = ['dashboard-view.a.test.mjs', 'dashboard-view.b.test.mjs', 'gone.test.mjs', '', 'dashboard-view.c.test.mjs', 'dashboard-view.d.test.mjs',
      'dashboard-view.e.test.mjs', 'dashboard-view.g.test.mjs', 'dashboard-view.h.test.mjs'];
    const p = spawn(process.execPath, [path.join(HERE, 'run-board-pool.mjs')], { cwd: dir, stdio: ['pipe', 'pipe', 'pipe'],
      env: { ...process.env, TZ: 'UTC', CONVEYOR_WORKER_THREADS: '3' } });
    let text = '', err = '';
    p.stdout.on('data', (d) => { text += d; });
    p.stderr.on('data', (d) => { err += d; });
    p.stdin.end(`${files.join('\n')}\n`);
    const code = await new Promise((res) => p.on('close', res));
    const said = `the pool given ${files.join(', ')} with TZ=UTC and CONVEYOR_WORKER_THREADS=3 printed:\n${text}${err}`;
    assert.equal(code, 0, said);
    // Each file: its `==` line, its output, its `TESTRUN sec` line and its result, in the order given.
    const blocks = text.split(/^(?=== )/m).filter((b) => b.startsWith('== '));
    const want = { 'dashboard-view.a.test.mjs': 'ok', 'dashboard-view.b.test.mjs': 'ok', 'gone.test.mjs': 'FAIL', 'dashboard-view.c.test.mjs': 'FAIL', 'dashboard-view.d.test.mjs': 'ok',
      'dashboard-view.e.test.mjs': 'ok', 'dashboard-view.g.test.mjs': 'FAIL', 'dashboard-view.h.test.mjs': 'ok' };
    assert.deepEqual(blocks.map((b) => b.split('\n')[0].slice(3)), Object.keys(want), said);
    for (const b of blocks) {
      const f = b.split('\n')[0].slice(3), l = b.trimEnd().split('\n');
      assert.match(l.at(-2), new RegExp(`^TESTRUN sec\\t${f.replace(/\./g, '\\.')}\\t\\d+\\.\\d\\t\\d+\\.\\d$`), `${f}: ${said}`);
      assert.equal(l.filter((x) => x.startsWith('TESTRUN sec\t')).length, 1, `${f} has one TESTRUN sec line (d's testtime.sh line is not passed on): ${said}`);
      assert.equal(l.at(-1), `-- ${want[f]} ${f}`, `${f}: ${said}`);
    }
    const of = (f) => blocks.find((b) => b.startsWith(`== ${f}\n`));
    // The CPU of the process e's case started counts in e's time: from /proc on Linux, from testtime.sh where e runs
    // alone with no /proc (macOS).
    const cpu = Number(of('dashboard-view.e.test.mjs').match(/^TESTRUN sec\t.*\t([\d.]+)$/m)[1]);
    assert.ok(cpu >= 0.6, `e's CPU seconds are ${cpu}, under the 0.6 its case's process used: ${said}`);
    assert.match(of('dashboard-view.a.test.mjs'), /a said this\n✔ a leaves a page and a global behind \([\d.]+ms\)\n/, said);
    assert.match(of('dashboard-view.b.test.mjs'), /✔ b sees no page or global of a \([\d.]+ms\)\n/, said);
    assert.match(of('dashboard-view.c.test.mjs'), /✔ c passes \([\d.]+ms\)\n✖ c fails \([\d.]+ms\)\n[\s\S]*expected: 2/, said);
    assert.match(of('dashboard-view.d.test.mjs'), /✔ d runs alone/, said);
    assert.doesNotMatch(of('dashboard-view.g.test.mjs'), /Promise resolution is still pending/, said);
    assert.match(of('dashboard-view.g.test.mjs'), /no case worker is left to run it: the last one exited \(0\)/, said);
    assert.match(of('dashboard-view.g.test.mjs'), /ℹ fail 6\n/, said);
    const ran = [...of('dashboard-view.h.test.mjs').matchAll(/^h ran on thread (\d+)$/gm)].map((m) => m[1]);
    assert.equal(ran.length, 6, `h's 6 cases each said their thread: ${said}`);
    assert.equal(new Set(ran).size, 3, `h's 6 cases ran on ${new Set(ran).size} threads, not the 3 CONVEYOR_WORKER_THREADS=3 sets: ${said}`);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

// Bug: with no /proc (macOS) the pool's caller of pooled() could keep a file whose case starts a process on its
// threads (pooled(text, true)), and the file's time dropped that process's 0.6 CPU seconds. The pool runs here with
// /proc hidden (fs.existsSync of it false, set before the pool loads), so a Linux run takes the macOS route; the case
// runs the pool's process, as the route and the time are chosen in its main program, which no function of it returns.
test('with no /proc the pool runs a file whose case starts a process alone, and its time has that process\'s CPU', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'board-noproc-'));
  try {
    const hide = path.join(dir, 'no-proc.mjs');
    fs.writeFileSync(hide, "import fs from 'node:fs';\nconst real = fs.existsSync;\nfs.existsSync = (p) => p !== '/proc/self/stat' && real(p);\n");
    const file = 'dashboard-view.e.test.mjs';
    fs.writeFileSync(path.join(dir, file), [`import { cases } from '${HELP}';`, "import { execFileSync } from 'node:child_process';",
      'const test = cases(import.meta.url);',
      "test('e starts a process', () => { console.log(`e ran in process ${process.pid}`); execFileSync(process.execPath, ['-e', 'const t = process.cpuUsage(); while (process.cpuUsage(t).user < 6e5);']); });"].join('\n'));
    const p = spawn(process.execPath, ['--import', pathToFileURL(hide).href, path.join(HERE, 'run-board-pool.mjs')], { cwd: dir, stdio: ['pipe', 'pipe', 'pipe'] });
    let text = '', err = '';
    p.stdout.on('data', (d) => { text += d; });
    p.stderr.on('data', (d) => { err += d; });
    p.stdin.end(`${file}\n`);
    const code = await new Promise((res) => p.on('close', res));
    const said = `the pool (pid ${p.pid}) given ${file} with /proc hidden printed:\n${text}${err}`;
    assert.equal(code, 0, said);
    assert.match(text, new RegExp(`^-- ok ${file.replace(/\./g, '\\.')}$`, 'm'), said);
    const ran = text.match(/^e ran in process (\d+)$/m);
    assert.ok(ran && Number(ran[1]) !== p.pid, `e's case ran in the pool's own process, not alone: ${said}`);
    const cpu = Number(text.match(/^TESTRUN sec\t.*\t([\d.]+)$/m)[1]);
    assert.ok(cpu >= 0.6, `e's CPU seconds are ${cpu}, under the 0.6 its case's process used: ${said}`);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

// Bug: caseNames() waited only for its worker's list or error, so a file that ended the worker left the promise
// pending, and node:test ended the whole file with "Promise resolution is still pending".
test('caseNames() fails when its worker exits with no list', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'board-names-')), tz = process.env.TZ;
  try {
    const file = path.join(dir, 'dashboard-view.x.test.mjs');
    fs.writeFileSync(file, 'process.exit(0);\n');
    const { caseNames } = await import(HELP);
    await assert.rejects(caseNames(pathToFileURL(file).href), /exited \(0\) with no list/, `caseNames() of a file that is only ${JSON.stringify('process.exit(0);')}`);
  } finally {
    if (tz === undefined) delete process.env.TZ; else process.env.TZ = tz;
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

// Bug: the pool started 12 threads at least, each with a heap of up to 1 GB, so an 8-core, 16 GB machine swapped hard.
test('the pool sizes its threads by the cores and the memory, 2 to 16, and CONVEYOR_WORKER_THREADS sets the count', () => {
  const GB = 1024 ** 3;
  for (const [cores, mem, want, host] of [[8, 16 * GB, 8, '8 cores, 16 GB'], [8, 8 * GB, 4, '8 cores, 8 GB'], [4, 64 * GB, 4, '4 cores, 64 GB'],
    [12, 3 * GB, 2, '12 cores, 3 GB'], [1, 16 * GB, 1, '1 core'], [64, 256 * GB, 16, '64 cores, 256 GB'], [32, 20 * GB, 10, '32 cores, 20 GB']]) {
    assert.equal(poolSize(cores, mem, undefined), want, `poolSize(${cores}, ${mem}) on a host of ${host}`);
  }
  assert.equal(poolSize(8, 16 * GB, ''), 8, 'an empty CONVEYOR_WORKER_THREADS is not set');
  assert.equal(poolSize(8, 16 * GB, '3'), 3, 'CONVEYOR_WORKER_THREADS=3');
  assert.equal(poolSize(2, 2 * GB, '20'), 20, 'CONVEYOR_WORKER_THREADS=20 on 2 cores: the count given is kept');
  for (const bad of ['0', '-2', '2.5', 'four', ' 3', '3 4', '99999']) {
    assert.throws(() => poolSize(8, 16 * GB, bad), (e) => e.message.includes(`CONVEYOR_WORKER_THREADS is "${bad}", not a whole number`), `CONVEYOR_WORKER_THREADS="${bad}"`);
  }
});

// Bug: with no /proc (macOS) the pool kept a file whose cases start processes on its threads, and its time had none
// of their CPU (kids() reads 0 there). Such a file runs alone, where testtime.sh counts its children.
test('pooled(): a file of cases() that starts processes runs alone where there is no /proc', () => {
  const kept = 'const test = cases(import.meta.url);\n', kid = `import { execFileSync } from 'node:child_process';\n${kept}`;
  assert.equal(pooled(kept, false), true, 'a file of cases() with no child process, no /proc');
  assert.equal(pooled(kid, true), true, 'a file that starts processes, with /proc');
  assert.equal(pooled(kid, false), false, 'a file that starts processes, no /proc');
  assert.equal(pooled(`import { test } from 'node:test';\n${kept}`, true), false, 'a file that names node:test');
  assert.equal(pooled('', true), false, 'an empty file');
});
