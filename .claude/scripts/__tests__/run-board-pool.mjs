// SPDX-License-Identifier: Apache-2.0
// The persistent Board test pool: one worker of the pack's test.poolCommand protocol (docs/configuration.md) for the
// Board's test files, which .conveyor/test-full.sh runs every .claude/scripts/__tests__/*.test.mjs file through. It
// reads a test file's path a line on its stdin (from the top of the checkout, its working folder) and, for each, prints
// `== <file>`, the file's output, `TESTRUN sec<TAB><file><TAB><clock s><TAB><CPU s>` and `-- ok <file>` or
// `-- FAIL <file>`, then reads the next path. It ends at the end of its stdin.
// A file with a line `const <name> = cases(import.meta.url);` of its own, and that names node:test nowhere, has
// its cases register with cases() (dashboard-view.helpers.mjs): it runs on the pool's worker
// threads, as many as poolSize() gives (below), side by side as cases() runs them in a file's own process. A thread starts
// when a file first has a case for it and is kept for the next files, so jsdom loads once a thread, not once a file.
// After each file every thread closes each page (a JSDOM) the file made and removes each global the file added, so no
// file sees the DOM state of another; a global that cannot be removed fails the file. Each case's result is printed
// as node's reporter prints it (`✔ <case> (<n>ms)`, `✖ <case> (<n>ms)` and its error), the case's own output before it.
// Any other file (one that calls node:test itself, or only names cases() in a text) runs alone,
// `node --max-old-space-size=4096 --test <file>` timed by conveyor/tools/testtime.sh, as a run of one file does: its
// cases would run in the pool's threads, outside node:test's runner.
// A file's CPU seconds are the pool's own while it ran and, on Linux, those of the processes its cases started
// (/proc/self/stat); where there is no /proc (macOS), a file that names node:child_process runs alone (pooled()), as
// the pool cannot read the CPU of the processes it starts there.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import util from 'node:util';
import { execFileSync, spawn } from 'node:child_process';
import { createRequire, syncBuiltinESMExports } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { Worker, isMainThread, parentPort } from 'node:worker_threads';

// poolSize(cores, mem, given) -- the pool's thread count: the machine's cores, and one thread for each 2 GB of its
// memory (a thread's heap is capped at 1 GB, and jsdom's pages need about as much again), 16 at most:
// the memory gives 2 at least, but a machine of one core gets 1.
// `given`, the value of CONVEYOR_WORKER_THREADS when it is set, is the count instead: a whole number from 1, or the
// pool does not start. The pool runs as a program; a test imports this file for this function only.
export const poolSize = (cores, mem, given) => {
  if (given !== undefined && given !== '') {
    if (!/^[1-9]\d{0,3}$/.test(given)) throw new Error(`run-board-pool: CONVEYOR_WORKER_THREADS is "${given}", not a whole number from 1 to 9999`);
    return Number(given);
  }
  return Math.min(16, cores, Math.max(2, Math.floor(mem / (2 * 1024 ** 3))));
};

// pooled(text, proc) -- whether a file of this text runs on the pool's threads: a line of its own that makes cases(),
// and node:test named nowhere, as its test() would throw here. With no /proc (`proc` false) a file that names
// node:child_process runs alone too: testtime.sh then counts the CPU of the processes its cases start, which the pool
// cannot read.
export const pooled = (text, proc) => /^const \w+ = cases\(import\.meta\.url\);$/m.test(text) && !text.includes('node:test')
  && (proc || !text.includes('node:child_process'));

// The URL a file's cases are kept under: its import.meta.url, the real path's.
const urlOf = (file) => pathToFileURL(fs.realpathSync(path.resolve(file))).href;

if (!isMainThread) {
  // jsdom, loaded once for this thread: each page made with it is kept, to be closed when its file ends.
  const lib = createRequire(import.meta.url)('jsdom'), Page = lib.JSDOM, pages = [];
  lib.JSDOM = class JSDOM extends Page { constructor(...given) { super(...given); pages.push(this); } };
  // A case that calls node:test itself would run outside the pool's report: it fails, and names why.
  const nodeTest = createRequire(import.meta.url)('node:test');
  for (const k of ['test', 'it', 'describe', 'suite']) {
    nodeTest[k] = () => { throw new Error(`a file of the Board pool registers its cases with cases(import.meta.url), not with node:test's ${k}()`); };
  }
  syncBuiltinESMExports();
  const { poolCases, sendFailure } = await import('./dashboard-view.helpers.mjs');
  // What a case prints goes with its result (taken: the output since the last result), so it is printed with its own
  // file, and in order: the thread's own stdout reaches the pool's apart from its messages.
  let said = '';
  for (const s of [process.stdout, process.stderr]) s.write = (chunk, enc, cb) => { said += String(chunk); if (typeof (cb || enc) === 'function') (cb || enc)(); return true; };
  const taken = () => { const s = said; said = ''; return s; };
  const base = new Set(Reflect.ownKeys(globalThis));
  const cases = async (file) => {
    const url = urlOf(file);
    await import(url);
    const list = poolCases.get(url);
    assert.ok(list, `${file} registers no case with cases(import.meta.url)`);
    return list;
  };
  parentPort.on('message', async (m) => {
    if (m.reset) {
      for (const p of pages.splice(0)) p.window.close();
      const stuck = Reflect.ownKeys(globalThis).filter((k) => !base.has(k) && !Reflect.deleteProperty(globalThis, k));
      parentPort.postMessage({ ok: stuck.length === 0, stuck: stuck.map(String) });
      return;
    }
    const t0 = performance.now();
    try {
      const list = await cases(m.file);
      if (m.list) { parentPort.postMessage({ ok: true, names: list.map((c) => c.name), said: taken() }); return; }
      const c = list[m.index];
      assert.ok(c && c.name === m.name, `case ${m.index} of ${m.file} is "${m.name}" in the pool's thread too`);
      await c.fn();
      parentPort.postMessage({ ok: true, ms: performance.now() - t0, said: taken() });
    } catch (e) {
      sendFailure(parentPort, e, { ms: performance.now() - t0, said: taken() });
    }
  });
} else if (process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  // The Board's time zone, which the helpers set in process.env.TZ on import: set here, in the process's main thread,
  // before any thread starts. A thread's process.env is its own copy, and TZ set there leaves the zone of the process,
  // and so of its threads, as it was.
  await import('./dashboard-view.helpers.mjs');
  const SIZE = poolSize(os.availableParallelism(), os.totalmem(), process.env.CONVEYOR_WORKER_THREADS);
  const out = (line) => process.stdout.write(`${line}\n`);
  const show = (said) => { if (said) process.stdout.write(said.endsWith('\n') ? said : `${said}\n`); };
  const threads = [];
  // A thread for the pool; one that died (an error outside a case's promise, or its exit) fails what it ran and
  // leaves the pool, and a new one takes its place when a case needs one.
  const spawnThread = () => {
    const w = new Worker(new URL(import.meta.url), { workerData: { boardPool: true }, execArgv: [], resourceLimits: { maxOldGenerationSizeMb: 1024 } });
    const x = { w, job: null, dead: false };
    const end = (why) => {
      x.dead = true;
      const i = threads.indexOf(x); if (i >= 0) threads.splice(i, 1);
      const j = x.job; x.job = null;
      if (j) j({ ok: false, message: why, stack: why, ms: 0, said: '' });
    };
    w.on('message', (m) => { const j = x.job; x.job = null; if (j) j(m); });
    w.on('error', (e) => end(`the pool's thread failed: ${e && e.stack ? e.stack : e}`));
    w.on('exit', (code) => end(`the pool's thread exited (${code})`));
    threads.push(x);
    return x;
  };
  const ask = (x, m) => new Promise((done) => { x.job = done; x.w.postMessage(m); });
  const failed = (r) => {
    const e = Object.assign(new Error(r.message), r.vals || {});
    e.stack = r.stack;
    return util.inspect(e).split('\n').map((l) => `  ${l}`).join('\n');
  };

  // A file of cases(): listed on one thread, its cases run on up to SIZE threads, each thread's next case taken as its
  // last one ends; then each thread is reset. True when every case passed and every thread was reset.
  const runCases = async (file) => {
    const first = threads[0] || spawnThread();
    const listed = await ask(first, { file, list: true });
    show(listed.said);
    if (!listed.ok) { out(`run-board-pool: ${file} could not be loaded:\n${failed(listed)}`); return false; }
    const names = listed.names, results = [];
    let next = 0;
    const lane = async (x) => {
      while (next < names.length) {
        const index = next++;
        if (x.dead) x = spawnThread();
        results[index] = await ask(x, { file, index, name: names[index] });
      }
    };
    const lanes = [];
    for (let n = 0; n < Math.min(SIZE, names.length); n++) lanes.push(lane(threads[n] || spawnThread()));
    await Promise.all(lanes);
    let ok = true;
    names.forEach((name, i) => {
      const r = results[i];
      show(r.said);
      out(`${r.ok ? '✔' : '✖'} ${name} (${r.ms.toFixed(3)}ms)`);
      if (!r.ok) { ok = false; out(failed(r)); }
    });
    out(`ℹ tests ${names.length}`);
    out(`ℹ pass ${results.filter((r) => r.ok).length}`);
    out(`ℹ fail ${results.filter((r) => !r.ok).length}`);
    for (const x of threads.slice()) {
      const r = await ask(x, { reset: true });
      if (!r.ok) { ok = false; out(`run-board-pool: ${file} left ${r.stuck ? `the globals ${r.stuck.join(', ')}, which could not be removed` : `its thread unable to reset: ${r.message}`}`); }
    }
    return ok;
  };

  // Any other file, alone, timed by the project's testtime.sh: its output passed on, and the CPU seconds of its
  // process and all it started taken from testtime's `TESTRUN sec` line (its last one), which is not passed on. Not
  // given the NODE_TEST_CONTEXT of a node:test run the pool is in: with it, node runs no file and passes.
  const TESTTIME = fileURLToPath(new URL('../../../conveyor/tools/testtime.sh', import.meta.url));
  const env = { ...process.env };
  delete env.NODE_TEST_CONTEXT;
  const runAlone = (file) => new Promise((done) => {
    const c = spawn('bash', [TESTTIME, file, '--', 'bash', '-c', 'exec node --max-old-space-size=4096 --test "$1" 2>&1', 'run-board-pool', file],
      { env, stdio: ['ignore', 'pipe', 'inherit'] });
    let rest = '', cpu = 0;
    const pass = (line) => { const m = /^TESTRUN sec\t[^\t]*\t[\d.]+\t([\d.]+)$/.exec(line); if (m) cpu = Number(m[1]); else out(line); };
    c.stdout.on('data', (d) => { const l = (rest + d).split('\n'); rest = l.pop(); l.forEach(pass); });
    c.on('error', (e) => { out(`run-board-pool: ${file} could not be started: ${e.message}`); done({ ok: false, cpu: 0 }); });
    c.on('close', (code) => { if (rest) pass(rest); done({ ok: code === 0, cpu }); });
  });
  // The CPU seconds of the pool's child processes that have ended (and been waited for), all that a pooled file's
  // cases started among them: cutime and cstime of /proc/self/stat, in clock ticks. 0 where there is no /proc, where
  // pooled() runs a file that starts processes alone.
  const TICK = fs.existsSync('/proc/self/stat') ? Number(execFileSync('getconf', ['CLK_TCK'], { encoding: 'utf8' })) || 100 : 0;
  const kids = () => {
    if (!TICK) return 0;
    const s = fs.readFileSync('/proc/self/stat', 'utf8'), f = s.slice(s.lastIndexOf(')') + 2).split(' ');
    return (Number(f[13]) + Number(f[14])) / TICK;
  };

  const lines = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
  for await (const file of lines) {
    if (file === '') continue;
    out(`== ${file}`);
    const t0 = performance.now(), c0 = process.cpuUsage(), k0 = kids();
    let ok = false, cpu = 0;
    try {
      if (pooled(fs.readFileSync(file, 'utf8'), TICK > 0)) { ok = await runCases(file); cpu = kids() - k0; }
      else ({ ok, cpu } = await runAlone(file));
    } catch (e) {
      out(`run-board-pool: ${file} did not run: ${e && e.message}`);
    }
    const c1 = process.cpuUsage(c0);
    out(`TESTRUN sec\t${file}\t${((performance.now() - t0) / 1000).toFixed(1)}\t${((c1.user + c1.system) / 1e6 + cpu).toFixed(1)}`);
    out(`-- ${ok ? 'ok' : 'FAIL'} ${file}`);
  }
  await Promise.all(threads.map((x) => x.w.terminate()));
}
