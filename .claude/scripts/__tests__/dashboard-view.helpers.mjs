// SPDX-License-Identifier: Apache-2.0
// What the dashboard-view.*.test.mjs files share: the fake page (jsdom with the test's own timers, frames, clock and
// fetch), the snapshot builders and the lookups more than one panel's tests use.
// The Conveyor dashboard's page (.claude/dashboard). It is what the owner reads instead of asking, so: every panel shows
// its data, its empty state and its failed-to-load state, and never one for another; nothing a source wrote becomes
// markup; the layout the owner arranges is kept in their browser and restored; a refresh leaves a panel whose data did not
// change untouched; and nothing moves under reduced motion. Timers, frames and the clock are the test's own, so no
// case depends on elapsed wall time.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test as nodeTest } from 'node:test';
import { Worker, parentPort, threadId, workerData } from 'node:worker_threads';
import { createRequire, enableCompileCache, syncBuiltinESMExports } from 'node:module';
import { fileURLToPath } from 'node:url';

export function installNotifyStub(w, permission = 'default', onRequest = null) {
  const created = [];
  let requested = 0;
  function FakeNotification(title, opts) {
    this.title = title;
    this.opts = opts;
    this.closed = false;
    this.onclick = null;
    this.close = () => { this.closed = true; };
    created.push(this);
  }
  FakeNotification.permission = permission;
  FakeNotification.requestPermission = () => {
    requested += 1;
    if (onRequest) return onRequest(FakeNotification);
    FakeNotification.permission = 'granted';
    return Promise.resolve('granted');
  };
  w.Notification = FakeNotification;
  return { created, requested: () => requested, ctor: FakeNotification };
}

// cases(import.meta.url) -- the `test` a file registers its cases with. Each case runs in one of a few worker threads,
// side by side, each with its own jsdom; node:test still reports every case by name, in the file's order, and a case
// fails with the error its body threw. A case's body is found in the worker by its place in the file and checked by
// its name, so a file whose cases differ between loads fails rather than runs the wrong body.
const POOL = workerData && workerData.dashboardCases;
const registered = [];
// A worker thread of the persistent Board pool (run-board-pool.mjs) runs the cases of many files, one file after
// another: each file's cases are kept under its own URL here, for the pool to run, and none is given to node:test.
const BOARD = Boolean(workerData && workerData.boardPool);
export const poolCases = new Map();
// With CONVEYOR_TEST_FAILFAST=1 (a card's Test step with the rule Stop a card's tests at the first failure on:
// .conveyor/test-changed.sh), a file's first failed case stops it: no further case starts, each case still running is
// ended with its worker, and each of them and each case not begun is reported skipped, not run, never as passed. The
// mark is taken out of this process's environment, so no worker and nothing a case starts reads it.
const FAST = !POOL && process.env.CONVEYOR_TEST_FAILFAST === '1';
if (!POOL) delete process.env.CONVEYOR_TEST_FAILFAST;
const NOTRUN = Symbol('not run');
// The cases node runs of the file: its --test-name-pattern and --test-skip-pattern options (node --test gives them to
// the file's process; .conveyor/test-changed.sh nodecases() keeps off a flaky case with one), each read as node reads
// it. A case node does not run is not run in a worker either: under FAST its failure stopped the file, and node,
// which reports no failure of it, passed the file with the cases it selected not run.
const patterns = (flag) => process.execArgv.filter((a) => a.startsWith(`${flag}=`)).map((a) => {
  const p = a.slice(flag.length + 1);
  const m = /^\/(.*)\/([a-z]*)$/s.exec(p);
  return m ? new RegExp(m[1], m[2]) : new RegExp(p);
});
const NAMES = POOL ? [] : patterns('--test-name-pattern');
const SKIPS = POOL ? [] : patterns('--test-skip-pattern');
const selected = (name) => (NAMES.length === 0 || NAMES.some((r) => r.test(name))) && !SKIPS.some((r) => r.test(name));
export function cases(file) {
  if (POOL) return (name, fn) => { registered.push({ name, fn }); };
  if (BOARD) { const list = []; poolCases.set(String(file), list); return (name, fn) => { list.push({ name, fn }); }; }
  let pool = null;
  let count = 0;
  const queue = [];
  const start = () => {
    // The stop at the first failed case (FAST): it runs before the failed case's worker could take another.
    const halt = () => {
      for (const j of queue.splice(0)) j.done(NOTRUN);
      for (const x of pool) { const j = x.job; x.job = null; if (j) j.done(NOTRUN); x.terminate(); }
    };
    const take = (wk) => {
      const job = queue.shift();
      if (!job) { if (pool.every((x) => !x.job)) for (const x of pool) x.terminate(); return; }
      wk.job = job;
      wk.postMessage({ index: job.index, name: job.name });
    };
    // Four at most: each worker loads jsdom and warms its own compiled code, so on the loop's busy machine more than
    // four cost more CPU than they save (eight took about 40% more CPU than four and ran slower; conveyor/tests/speed/board-view.md).
    const size = Math.max(1, Math.min(queue.length, os.availableParallelism() - 1, 4));
    pool = Array.from({ length: size }, () => {
      // Not the test runner's flags: a worker given them never starts. Its heap is capped as the runner's is.
      const wk = new Worker(new URL(import.meta.url), { workerData: { dashboardCases: file }, execArgv: [], resourceLimits: { maxOldGenerationSizeMb: 1024 } });
      // A message of a worker the stop ended has no case left to settle.
      wk.on('message', (m) => {
        const { job } = wk; wk.job = null;
        if (!job) return;
        if (m.ok) job.done(); else { job.fail(Object.assign(new Error(m.message), m.vals || {}, { stack: m.stack })); if (FAST) { halt(); return; } }
        take(wk);
      });
      // A worker that dies (an uncaught error outside a case's promise) fails the case it ran and every one left.
      wk.on('error', (e) => { for (const j of [wk.job, ...queue.splice(0)]) if (j) j.fail(e); wk.job = null; if (FAST) halt(); });
      wk.on('exit', (code) => {
        wk.gone = true;
        const j = wk.job; wk.job = null; if (j) j.fail(new Error(`the case's worker exited (${code})`));
        // With the last worker gone, no worker is left to run the queued cases. Each one fails here; without this
        // its promise stays pending and node:test ends the file with "Promise resolution is still pending".
        if (pool.every((x) => x.gone)) for (const q of queue.splice(0)) q.fail(new Error(`no case worker is left to run it: the last one exited (${code})`));
      });
      wk.on('online', () => take(wk));
      return wk;
    });
  };
  return (name, fn) => {
    assert.equal(typeof fn, 'function', `${name}: a case is a name and a body`);
    if (count === 0) setImmediate(start);
    // Its place in the file is kept (the worker finds a body by it); node, which filters it out, never calls the body.
    if (!selected(name)) { count++; nodeTest(name, () => {}); return; }
    let done, fail;
    const result = new Promise((res, rej) => { done = res; fail = rej; });
    // A case can fail before node:test reaches it; its test still reports the failure.
    result.catch(() => {});
    queue.push({ index: count++, name, done, fail });
    nodeTest(name, (t) => result.then((v) => { if (v === NOTRUN) t.skip('not run: the file stopped at its first failed case'); }));
  };
}
// caseNames(file) -- the names of the cases a file registers, in its order, found by loading it as a case's worker
// does (no case is run).
export function caseNames(file) {
  const wk = new Worker(new URL(import.meta.url), { workerData: { dashboardCases: file, listCases: true }, execArgv: [] });
  // A worker that exits with no list and no error rejects too: a promise left pending ends node:test's file.
  return new Promise((res, rej) => {
    wk.once('message', res); wk.once('error', rej);
    wk.once('exit', (code) => rej(new Error(`the worker that lists the cases of ${file} exited (${code}) with no list`)));
  }).finally(() => wk.terminate());
}
// With CONVEYOR_TEST_LINES=<folder>, each worker tracks the lines its cases ran in page scripts under
// .claude/dashboard with eval. The worker keeps V8's block coverage on
// and, after each case, writes <folder>/<file>.<thread>.json, {<script>: {lines: [...], gaps: [...]}}: the lines with
// code that ran, and the lines whose end ran (a line added after one of these runs). A script is found by its text,
// so a case reads the same text with and without the record. A script the worker read more often than a page ran its
// text with eval (a case that reads the text as data, or runs it wrapped in a function) is null: a change to any line
// of it can reach the file. V8 keeps one script for the pages that run the same text, so the reads are counted
// against the eval calls, not the scripts. Each page a case makes is kept until its case ends (held): V8 drops what
// a script ran when the script is collected.
const LINES = (POOL && !workerData.listCases && process.env.CONVEYOR_TEST_LINES) || '';
const reads = new Map(), texts = new Map(), scripts = new Map(), ran = new Map(), held = [];
let session = null;
async function linesStart() {
  const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard') + path.sep;
  const note = (file, text) => {
    const at = typeof file === 'string' || file instanceof URL ? path.resolve(file instanceof URL ? fileURLToPath(file) : file) : '';
    if (!at.startsWith(root) || !at.endsWith('.js')) return;
    const name = at.slice(root.length).split(path.sep).join('/'), r = reads.get(name) || { text: null, n: 0, evals: 0 };
    r.n += 1; if (typeof text === 'string') { r.text = text; texts.set(text, name); }
    reads.set(name, r);
  };
  const sync = fs.readFileSync, later = fs.readFile, promised = fs.promises.readFile;
  fs.readFileSync = function readFileSync(file, ...rest) { const text = sync.call(this, file, ...rest); note(file, text); return text; };
  fs.readFile = function readFile(file, ...rest) { note(file); return later.call(this, file, ...rest); };
  fs.promises.readFile = function readFile(file, ...rest) { note(file); return promised.call(this, file, ...rest); };
  syncBuiltinESMExports();
  const lib = createRequire(import.meta.url)('jsdom'), Page = lib.JSDOM;
  lib.JSDOM = class JSDOM extends Page {
    constructor(...given) {
      super(...given); held.push(this);
      const run = this.window.eval;
      this.window.eval = (code) => { const name = texts.get(code); if (name) reads.get(name).evals += 1; return run(code); };
    }
  };
  const { Session } = await import('node:inspector/promises');
  session = new Session(); session.connect();
  await session.post('Profiler.enable');
  await session.post('Profiler.startPreciseCoverage', { callCount: false, detailed: true });
}
async function linesTake() {
  const { result } = await session.post('Profiler.takePreciseCoverage');
  const sizes = new Set(Array.from(reads.values(), (r) => (r.text || '').length));
  const fresh = result.filter((sc) => sc.url === '' && !scripts.has(sc.scriptId));
  // A script with no name is one a case ran with eval: its text says which file it is. The debugger is on only here.
  if (fresh.length) await session.post('Debugger.enable');
  for (const sc of fresh) {
    const top = sc.functions.find((f) => f.functionName === '' && f.ranges[0].startOffset === 0);
    let name = null;
    if (!top || sizes.has(top.ranges[0].endOffset)) {
      const got = await session.post('Debugger.getScriptSource', { scriptId: sc.scriptId }).catch(() => null);
      name = (got && texts.get(got.scriptSource)) || null;
    }
    scripts.set(sc.scriptId, name);
  }
  if (fresh.length) await session.post('Debugger.disable');
  for (const sc of result) {
    const name = scripts.get(sc.scriptId);
    if (!name) continue;
    const text = reads.get(name).text, at = ran.get(name) || { lines: new Set(), gaps: new Set() };
    ran.set(name, at);
    // The smallest range that holds a character says whether it ran: a wider range is written first. A function no
    // case called keeps its first line as the code around it ran: its name is that code's to use, so a test that
    // ran that code is listed when the name changes or the function goes.
    const on = new Uint8Array(text.length + 1);
    const body = (r) => { const nl = text.indexOf('\n', r.startOffset); return { ...r, startOffset: nl < 0 || nl >= r.endOffset ? r.endOffset : nl + 1 }; };
    const ranges = sc.functions.flatMap((f) => f.ranges.map((r, i) => (i === 0 && !r.count ? body(r) : r)))
      .sort((a, b) => (b.endOffset - b.startOffset) - (a.endOffset - a.startOffset));
    for (const r of ranges) on.fill(r.count ? 1 : 0, Math.min(r.startOffset, text.length), Math.min(r.endOffset, text.length + 1));
    let line = 1, code = false;
    for (let i = 0; i <= text.length; i++) {
      if (i < text.length && text[i] !== '\n') { if (on[i] && text[i] !== ' ' && text[i] !== '\t') code = true; continue; }
      if (code) at.lines.add(line);
      if (on[i]) at.gaps.add(line);
      line += 1; code = false;
    }
  }
  const out = {};
  for (const [name, r] of reads) {
    const at = ran.get(name), sorted = (set) => Array.from(set).sort((a, b) => a - b);
    out[name] = at && r.n <= r.evals ? { lines: sorted(at.lines), gaps: sorted(at.gaps) } : null;
  }
  fs.writeFileSync(path.join(LINES, `${path.basename(POOL)}.${threadId}.json`), JSON.stringify(out));
  held.length = 0;
}
if (POOL && workerData.listCases) {
  import(POOL).then(() => parentPort.postMessage(registered.map((c) => c.name)));
} else if (POOL) {
  if (LINES) await linesStart();
  // The worker loads the file, and jsdom with it, while the others start.
  const loaded = import(POOL).then(() => dom());
  loaded.catch(() => {});
  parentPort.on('message', async ({ index, name }) => {
    try {
      await loaded;
      const c = registered[index];
      assert.ok(c && c.name === name, `case ${index} of ${POOL} is "${name}" in the worker too`);
      await c.fn();
      if (LINES) await linesTake();
      parentPort.postMessage({ ok: true });
    } catch (e) {
      sendFailure(parentPort, e);
    }
  });
}
// sendFailure(port, error, more) -- a case's worker tells its runner the case failed: the error's message and stack,
// and `more` (fields of the runner's own). An assertion's values go with it, so node's reporter prints `expected:` and
// `actual:` for the case, as it does for a case run in its own process. A value that cannot be copied (a function, a
// DOM node) is left out.
export function sendFailure(port, e, more = {}) {
  const m = { ...more, ok: false, message: String(e && e.message), stack: String(e && e.stack) };
  const vals = {};
  for (const k of ['code', 'operator', 'expected', 'actual']) if (e && typeof e === 'object' && k in e) vals[k] = e[k];
  try { port.postMessage({ ...m, vals }); } catch { port.postMessage(m); }
}

// The owner reads the board in Eastern time; the page formats in the process's local zone. Set in a worker thread,
// it changes only the thread's copy of the environment: the Board pool (run-board-pool.mjs) imports this file in its
// main thread too, for the zone of its threads.
process.env.TZ = 'America/New_York';
// jsdom is loaded at the first boot, not on import: a file that takes only the snapshots (fit) never needs it. Each
// worker loads it again, so its compiled code is kept on disk (Node's own cache, in the temp folder) for the next.
enableCompileCache();
let jsdom = null;
const dom = () => jsdom || (jsdom = createRequire(import.meta.url)('jsdom'));
export const VIEW = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard');
export const read = (name) => name === 'bundle/limits.js' ? 'window.DASH_LIMITS = {default: 100};' : fs.readFileSync(path.join(VIEW, name), 'utf8');
// The kinds of Needs you, as dashboard.sh sends them (needs.kinds): the list the Foreman watcher reads too.
export const KINDS = JSON.parse(fs.readFileSync(path.join(VIEW, '..', 'scripts', 'dashboard_needs.json'), 'utf8'));
// The Board's page, index.html (Control Tower v2), that boot() builds when given no other; and its own scripts, each
// it loads after panels/index.js and before boot.js starts the page (the shell), in its order.
export const html = read('index.html');
// The src of each script tag of a page's text src, in document order (V2_FILES, loadPage).
const scriptSrcs = (src) => Array.from(src.matchAll(/<script src="([^"]+)"><\/script>/g), (m) => m[1]);
const V2_FILES = (() => {
  const all = scriptSrcs(html);
  const from = all.indexOf('panels/index.js'), to = all.indexOf('boot.js');
  assert.ok(from >= 0 && to > from, `index.html loads panels/index.js and then boot.js: ${all.join(', ')}`);
  return all.slice(from + 1, to);
})();
// index.html's stylesheets, in document order: the Board's look (ct-base.css through ct-floor.css) first, then Control
// Tower v2's shell (ct-shell.css).
const cssHrefs = (src) => Array.from(src.matchAll(/<link rel="stylesheet" href="([^"]+)">/g), (m) => m[1]);
export const css = cssHrefs(html).map((href) => read(href)).join('\n');
// Its first part, the Board's look, before the section "Control Tower v2's shell": the rules its header comment states
// (the motion and the colour variables) hold there.
const SHELL_MARK = "/* ---- Control Tower v2's shell ---- */";
assert.ok(css.includes(SHELL_MARK), `index.html's stylesheets include ${SHELL_MARK}`);
export const lookCss = css.slice(0, css.indexOf(SHELL_MARK));
// jsdom lays nothing out and applies every @media rule as if it matched, so a case that reads the styles of a window
// of a given width uses cssAt(): each @media block of index.html's stylesheets (or of the sheet given) that matches a window `width` px wide, unwrapped, and
// none of the others. A media condition is a comma list of `(min-width: Npx)` and `(max-width: Npx)` joined by `and`;
// any other feature (prefers-color-scheme, prefers-reduced-motion) is false: the page is checked with the defaults.
// boot()'s and resizeTo()'s window.matchMedia answer by it too.
export const mediaMatches =(cond, width) => cond.split(',').some((one) => one.trim().split(/\s+and\s+/).every((f) => {
  const m = /^\((min|max)-width:\s*(\d+)px\)$/.exec(f.trim());
  if (!m) return false;
  return m[1] === 'min' ? width >= Number(m[2]) : width <= Number(m[2]);
}));
export function cssAt(width, sheet = css) {
  const src = sheet.replace(/\/\*[\s\S]*?\*\//g, '');
  let out = '', i = 0;
  for (let at = src.indexOf('@media', i); at >= 0; at = src.indexOf('@media', i)) {
    out += src.slice(i, at);
    const open = src.indexOf('{', at);
    let depth = 1, j = open + 1;
    for (; depth > 0; j++) { if (src[j] === '{') depth++; else if (src[j] === '}') depth--; }
    if (mediaMatches(src.slice(at + 6, open), width)) out += src.slice(open + 1, j - 1);
    i = j;
  }
  return out + src.slice(i);
}
// The declarations of the first rule of index.html's stylesheets whose selector list names sel, as { property: value }: for a
// stylesheet test, as jsdom lays nothing out. It fails the case when the stylesheets have no such rule.
export function cssRule(sel) {
  const plain = css.replace(/\/\*[\s\S]*?\*\//g, '');
  const block = plain.split('}').map((b) => b.split('{')).find((p) => p.length === 2 && p[0].split(',').map((s) => s.trim()).includes(sel));
  assert.ok(block, `index.html's stylesheets have a rule for ${sel}`);
  return Object.fromEntries(block[1].split(';').filter((d) => d.includes(':')).map((d) => [d.slice(0, d.indexOf(':')).trim(), d.slice(d.indexOf(':') + 1).trim()]));
}
// The text of the first block in index.html's stylesheets that starts with `start` (a theme's :root), and the --variables it sets, as
// { name: value }; and the WCAG contrast ratio of two #rrggbb colours, for the cases that check text against its ground.
export const cssBlock = (start) => { const i = css.indexOf(start); assert.ok(i >= 0, `no ${start}`); return css.slice(i, css.indexOf('}', i)); };
export const cssVars = (text) => Object.fromEntries(Array.from(text.matchAll(/--([a-z0-9-]+):\s*([^;]+);/g), (m) => [m[1], m[2].trim()]));
function luminance(hex) {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255).map((c) => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}
export const contrast = (a, b) => { const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x); return (hi + 0.05) / (lo + 0.05); };
const PAGE_LISTS = (() => { const window = {}; new Function('window', read('panels/index.js'))(window); return window; })();
export const LIST = PAGE_LISTS.DASH_PANELS;
export const PARTS = PAGE_LISTS.DASH_PARTS;
export const T0 = Date.parse('2026-11-09T17:00:00Z');
export const STORE = 'conveyor-board-layout-2';
export const SEEN = 'conveyor-board-seen';
export const iso = (ms) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
export const clone = (x) => JSON.parse(JSON.stringify(x));

// Overview is the live page: what reports and what changes the loop. Rules holds each thing set once; Belt 3D is a
// tab of its own, 3D View, and the Tests panel one of its own, Tests.
// The Board's part, the Rules part, the Tests part, the machine part and the Release part (its Diff Scan on the Tests
// tab) are each drawn as more than one panel, [id, title] in their part's order.
export const SPLIT = {
  release: [['release', 'Release'], ['release-diffscan', 'Diff Scan']],
  board: [['board-loop', 'Pause and stop'], ['board-push', 'Push & Checks'], ['board', 'Held and queued issues']],
  rules: [['rules-presets', 'Presets'], ['rules', 'Rules'],
    ['rules-produce', 'Queue forecast'], ['rules-prices', 'Model prices'], ['rules-issues', 'All open issues']],
  tests: [['tests', 'Tests'], ['tests-settings', 'Test settings']],
  machine: [['machine-all', 'All projects'], ['machine', 'Projects and Foremen']],
};
// The panels drawn from one part of the list: the part's own panel, or each one SPLIT names for it.
export const family = (id) => (SPLIT[id] ? SPLIT[id].map(([x]) => x) : [id]);
// A panel's heading: SAYS's for a part's own panel, SPLIT's for another panel drawn from a part.
export const titleOf = (id) => (SAYS[id] ? SAYS[id].title : Object.values(SPLIT).flat().find(([x]) => x === id)[1]);
// The Overview's 14 panels in their default order, and the 7 of them that start closed to their heading.
export const OVERVIEW_IDS = ['board-loop', 'needs', 'health', 'belt', 'lanes', 'board', 'rules-issues', 'board-push', 'metrics', 'cost', 'landed', 'release', 'declined', 'rules-produce'];
export const OVERVIEW_CLOSED = ['lanes', 'rules-issues', 'cost', 'landed', 'release', 'declined', 'rules-produce'];
// The Rules tab's panels in their default order: All projects first (the machine part's limit for every project),
// Presets above Rules (#1885), then Projects and Foremen, then the rest of the Rules part.
export const RULES_IDS = ['machine-all', 'rules-presets', 'rules', 'machine', 'rules-prices'];
// Their default widths.
export const OVERVIEW_SIZES = { 'board-loop': 'full', needs: 'wide', health: 'small', belt: 'wide', lanes: 'small', board: 'full', 'rules-issues': 'full', 'board-push': 'full',
  metrics: 'wide', cost: 'small', landed: 'wide', release: 'small', declined: 'wide', 'rules-produce': 'small' };
export const RULES_SIZES = { 'machine-all': 'full', 'rules-presets': 'full', rules: 'full', machine: 'full', 'rules-prices': 'full' };
export const BELT3D_IDS = ['belt3d'];
export const TESTS_IDS = [...family('tests'), 'release-diffscan'];
export const TESTS_SIZES = { tests: 'full', 'tests-settings': 'full', 'release-diffscan': 'full' };
export const BENCH_IDS = ['bench'];
// The Self-heals tab's page, drawn from the Declined part (not a file of the panel list).
export const SELFHEALS_IDS = ['selfheals'];
export const TAB = (id) => (RULES_IDS.includes(id) ? 'rules' : BELT3D_IDS.includes(id) ? 'belt3d' : TESTS_IDS.includes(id) ? 'tests'
  : BENCH_IDS.includes(id) ? 'bench' : SELFHEALS_IDS.includes(id) ? 'selfheals' : 'overview');
// The Overview's report parts: each a part of the list drawn as its own one panel on the Overview, in its order.
export const OVERVIEW = OVERVIEW_IDS.filter((id) => LIST.includes(id) && family(id).filter((x) => OVERVIEW_IDS.includes(x)).length === 1);

// boot.js in page `w`, as a browser runs it: each file it adds runs in its order and then has its load event, which
// starts the page after the last (one in `failing` fails to load: its error event). jsdom here runs no script file of
// its own. An error a file throws is kept in w.scriptErrors, and the next file runs, as in a browser.
export function bootFiles(w, failing = []) {
  w.scriptErrors = [];
  const had = new Set(w.document.querySelectorAll('script'));
  w.eval(read('boot.js'));
  for (const s of Array.from(w.document.querySelectorAll('script')).filter((x) => !had.has(x))) {
    const src = s.getAttribute('src'), ok = !failing.includes(src);
    if (ok) { try { w.eval(read(src)); } catch (e) { w.scriptErrors.push(e.message); } }
    s.dispatchEvent(new w.Event(ok ? 'load' : 'error'));
  }
}

// Page file `page` in page `w` (shared scripts ran): its body and root class, then each of its own script tags in
// its order, boot.js as bootFiles() runs it (its files, then the start).
function loadPage(w, page, failing) {
  const src = read(page);
  w.document.documentElement.className = (/<html[^>]*\sclass="([^"]*)"/.exec(src) || [])[1] || '';
  w.document.body.innerHTML = /<body>([\s\S]*)<\/body>/.exec(src)[1].replace(/<script\b[\s\S]*?<\/script>/g, '');
  for (const f of scriptSrcs(src)) {
    if (f === 'boot.js') bootFiles(w, failing);
    else if (!['focus.js', 'refusals.js', 'app-shared.js', 'app.js', 'head.js'].includes(f)) w.eval(read(f));
  }
  return w;
}

// jsdom has no ResizeObserver, and a panel asks for an arrange() round when one says its head or body resized. Given to boot() as `extra` (run before the page starts), this stub one keeps each observer in
// window.observers ({fn, on: the elements it watches}); a test fires one (o.fn([])) where a browser would.
export const STUB_RO = 'window.observers = []; window.ResizeObserver = class { constructor(fn) { this.fn = fn; this.on = []; window.observers.push(this); } observe(el) { this.on.push(el); } };';

// One page in jsdom. `store` is what an earlier visit left in localStorage; `list` and `extra` stand in for
// panels/index.js and for panel files of the test's own; `tab` is the tab the address opens (none: the page's own).
// `at`: the address's path after the host ('index.html'; '' for the Board's root address, /).
// `session`, when given, is the page's sessionStorage (one a test shares between two pages, or one that throws).
// `loader`: the page loads its files as a browser does, panels/index.js and boot.js (bootFiles; list and extra are
// not used); one in `failing` fails to load. `serverTime` is the Time the server keeps ({time}: its time.json, which
// a POST to time writes), null before any browser sent one. `serverOpen` is the Open at start choice it keeps
// ({openAtStart}: its open.json, which a POST to open-at-start writes), null for none. `patch`: a part's file (as
// parts/<name>.js) to the change a test makes to its text before the page runs it, as a later version of that part
// would be. `channel`: the page's BroadcastChannel (jsdom has none), one class two pages share as two tabs do.
// `open`: the panels the owner opens (expand) before any data, for a case that reads one that starts collapsed: a
// collapsed panel is not drawn (app-feed.js, draw()). `page` (with `loader`): the page file (index.html) whose body and
// root class the page takes and whose own scripts then run in its order (loadPage()). `doc`: the page file's text the
// document is built from (its head stays); none: `page`'s, or index.html's, whose own scripts (V2_FILES) then run before
// `extra`, as the browser loads them.
// A second HTTP stream per tab can exhaust the browser's six connections even with a working socket.
export function mockFeed(w, opened) {
  w.eventSources = [];
  w.EventSource = class { constructor(url) { w.eventSources.push(url); } };
  w.WebSocket = class extends w.EventTarget {
    constructor(url) {
      super();
      this.url = url;
      this.readyState = 0;
      this.closed = false;
      opened(this);
    }
    close() { this.closed = true; this.readyState = 2; }
    emit(type, data) {
      if (data === undefined) this.dispatchEvent(new w.Event(type));
      else this.dispatchEvent(new w.MessageEvent('message', { data: JSON.stringify([type, data]) }));
    }
  };
}

export function boot({ doc = null, store = {}, reducedMotion = false, list = LIST, extra = '', rects = false, feed = false, tab = null, query = '', width = 1440, session = null, loader = false, failing = [], serverTime = null, serverOpen = null, patch = {}, channel = null, open = [], page = null, at = 'index.html', origin = 'https://dash.test' } = {}) {
  const { JSDOM, VirtualConsole } = dom();
  const virtualConsole = new VirtualConsole();
  const src = doc || (page ? read(page) : html);
  const w = new JSDOM(src, { url: `${origin}/${at}${tab ? `?tab=${tab}` : query}`, runScripts: 'outside-only', virtualConsole }).window;
  w.navigations = 0;
  // jsdom cannot navigate: a page that goes to the login, or reloads itself, is seen as this report.
  virtualConsole.on('jsdomError', (e) => { if (/navigation/.test(e.message)) w.navigations += 1; else throw e; });
  w.clock = T0;
  w.Date.now = () => w.clock;
  for (const [k, v] of Object.entries(store)) w.localStorage.setItem(k, v);
  if (session) Object.defineProperty(w, 'sessionStorage', { configurable: true, get: () => session });
  if (channel) w.BroadcastChannel = channel;
  // The viewport is `width` wide: a max-width query matches at or under it.
  w.matchMedia = (q) => ({ matches: (reducedMotion && /prefers-reduced-motion: reduce/.test(q)) || mediaMatches(q, width), addEventListener() {} });
  pageVisibility(w);
  w.intervals = [];
  w.setInterval =(fn, ms) => { w.intervals.push({ fn, ms }); return w.intervals.length; };
  // A timer runs when the test says so (`later`, `advance`), never on its own. at: the page's clock when it falls due.
  w.timeouts = [];
  w.setTimeout = (fn, ms) => { w.timeouts.push({ fn, ms, at: w.clock + (Number(ms) || 0) }); return w.timeouts.length; };
  w.frames = [];
  w.requestAnimationFrame = (fn) => { w.frames.push(fn); return w.frames.length; };
  w.posts = [];
  // The history (GET history): w.historyBody (never w.history: that is the window's own) is what the server gives ({panels}); with none, it answers 404 and the
  // panels keep their live parts. w.historyAsks counts the asks. w.historyTag is its ETag: an ask whose If-None-Match
  // names it is a 304, as the server's; w.historyIfNoneMatch lists each ask's If-None-Match (null with none).
  w.historyAsks = 0;
  w.historyIfNoneMatch = [];
  w.timeJson = serverTime;
  w.openJson = serverOpen;
  w.fetch = (url, opt) => {
    if (/^alive\.js\?\d+$/.test(url)) return Promise.resolve(w.aliveReply || { ok: true, status: 200, redirected: false, url: 'https://dash.test/alive.js' });
    if (url === 'history') {
      const inm = opt === undefined ? null : opt.headers['If-None-Match'];
      // X-History-Patch: 2 says the page reads a patch of the {r} form, which the server sends only then
      // (dashboard_server_history.py history_since()).
      assert.ok(opt === undefined || (Object.keys(opt).join() === 'headers' && Object.keys(opt.headers).join() === 'If-None-Match,X-History-Patch'
        && opt.headers['X-History-Patch'] === '2'),
        `the history is read with a plain GET, with If-None-Match and X-History-Patch: 2 at most: ${JSON.stringify(opt)}`);
      w.historyAsks += 1;
      w.historyIfNoneMatch.push(inm);
      if (w.historyBody && w.historyTag && inm === w.historyTag) return Promise.resolve({ ok: false, status: 304 });
      const headers = { get: (n) => (n.toLowerCase() === 'etag' ? w.historyTag || null : null) };
      return Promise.resolve(w.historyBody ? { ok: true, status: 200, headers, json: () => Promise.resolve(w.historyBody) } : { ok: false, status: 404 });
    }
    // The Health panel's Work now (GET work): w.workReply is the server's answer ({ok, status, json, text}); w.workAsks counts the asks.
    if (url === 'work') {
      assert.equal(opt, undefined, 'the work now is read with a plain GET');
      w.workAsks = (w.workAsks || 0) + 1;
      return Promise.resolve(w.workReply || { ok: false, status: 404, text: () => Promise.resolve('no work reading') });
    }
    // The Health panel's Machine tuning (GET tuning[?target=local]): w.tuningReplies[url] is the server's answer
    // ({ok, status, json, text}); w.tuningAsks lists the addresses asked.
    if (/^tuning(\?|$)/.test(url)) {
      assert.equal(opt, undefined, 'the machine tuning is read with a plain GET');
      (w.tuningAsks = w.tuningAsks || []).push(url);
      return Promise.resolve((w.tuningReplies && w.tuningReplies[url]) || { ok: false, status: 404, text: () => Promise.resolve('no tuning reading') });
    }
    // The Health panel's Performance tab (GET perf?range=…): w.perfReplies[url] is the server's answer; w.perfAsks lists
    // the addresses asked. The GET carries its AbortController's signal alone (health-perf.js stop() cancels it).
    if (/^perf(\?|$)/.test(url)) {
      assert.ok(opt && Object.keys(opt).join() === 'signal' && opt.signal instanceof w.AbortSignal, `${url} is read with a plain GET and its abort signal`);
      (w.perfAsks = w.perfAsks || []).push(url);
      return Promise.resolve((w.perfReplies && w.perfReplies[url]) || { ok: false, status: 502, text: () => Promise.resolve('no perf reading') });
    }
    // The Tests page's older runs of a file (GET older?repo=…&file=…): w.olderReply is the server's answer; with none,
    // a file with no older run or edit. w.olderAsks lists the addresses asked.
    if (/^older\?/.test(url)) {
      assert.equal(opt, undefined, 'the older runs are read with a plain GET');
      (w.olderAsks = w.olderAsks || []).push(url);
      return Promise.resolve(w.olderReply || { ok: true, status: 200, json: () => Promise.resolve({ olderRuns: [], olderEdits: [] }) });
    }
    // Landed Today's details of the rows in view (GET landed?repo=…&cards=…): w.landedReply is the server's answer; with
    // none, a 502. w.landedAsks lists the addresses asked.
    if (/^landed\?/.test(url)) {
      assert.equal(opt, undefined, 'the card details are read with a plain GET');
      (w.landedAsks = w.landedAsks || []).push(url);
      return Promise.resolve(w.landedReply || { ok: false, status: 502, text: () => Promise.resolve('no card details') });
    }
    // The Board's Done-when items of a card (GET donewhen?repo=…&card=…): w.donewhenReply is the server's answer; with
    // none, a 502. w.donewhenAsks lists the addresses asked.
    if (/^donewhen\?/.test(url)) {
      assert.equal(opt, undefined, 'the Done-when items are read with a plain GET');
      (w.donewhenAsks = w.donewhenAsks || []).push(url);
      return Promise.resolve(w.donewhenReply || { ok: false, status: 502, text: () => Promise.resolve('no Done-when detail') });
    }
    // A card's review findings and answers (GET reviews?repo=…&card=…): w.reviewsReply is the server's answer; with
    // none, a 502. w.reviewsAsks lists the addresses asked.
    if (/^reviews\?/.test(url)) {
      assert.equal(opt, undefined, 'the review findings are read with a plain GET');
      (w.reviewsAsks = w.reviewsAsks || []).push(url);
      return Promise.resolve(w.reviewsReply || { ok: false, status: 502, text: () => Promise.resolve('no review detail') });
    }
    // A card's unified diff (GET diff?repo=…&card=…): w.diffReply is the server's answer (or a function of url); with
    // none, a 502. w.diffAsks lists the addresses asked.
    if (/^diff\?/.test(url)) {
      assert.equal(opt, undefined, 'the card diff is read with a plain GET');
      (w.diffAsks = w.diffAsks || []).push(url);
      const reply = typeof w.diffReply === 'function' ? w.diffReply(url) : w.diffReply;
      return Promise.resolve(reply || { ok: false, status: 502, text: () => Promise.resolve('no diff detail') });
    }
    // A debug run of the Tests page (GET debug?repo=…&round=…): w.debugBody(url) is the server's JSON for that address
    // (null: it answers 502 with no debug run). w.debugAsks lists the addresses asked.
    if (/^debug\?/.test(url)) {
      assert.equal(opt, undefined, 'a debug run is read with a plain GET');
      (w.debugAsks = w.debugAsks || []).push(url);
      const b = w.debugBody ? w.debugBody(url) : null;
      return Promise.resolve(b ? { ok: true, status: 200, json: () => Promise.resolve(b) } : { ok: false, status: 502, text: () => Promise.resolve('no debug run') });
    }
    // The lines a card's review findings cite (GET excerpts?repo=…&card=…): w.excerptsReply is the server's answer; with
    // none, a 502. w.excerptsAsks lists the addresses asked.
    if (/^excerpts\?/.test(url)) {
      assert.equal(opt, undefined, 'the reviewed lines are read with a plain GET');
      (w.excerptsAsks = w.excerptsAsks || []).push(url);
      return Promise.resolve(w.excerptsReply || { ok: false, status: 502, text: () => Promise.resolve('no reviewed lines') });
    }
    // The Benchmarks tab's history and a run's tasks (GET bench?repo=…[&run=…]): w.benchBody(url) is the server's JSON
    // for that address (null: it answers 502 with w.benchError); w.benchAsks lists the addresses asked.
    if (/^bench\?/.test(url)) {
      assert.ok(opt && Object.keys(opt).join() === 'signal' && opt.signal instanceof w.AbortSignal, `${url} is read with a plain GET and its abort signal`);
      (w.benchAsks = w.benchAsks || []).push(url);
      const b = w.benchBody ? w.benchBody(url) : null;
      return Promise.resolve(b ? { ok: true, status: 200, json: () => Promise.resolve(b) } : { ok: false, status: 502, text: () => Promise.resolve(w.benchError || 'no benchmarks') });
    }
    // What the live feed's snapshot leaves out (GET part?repo=…&tab=…): w.partBody(url) is the server's JSON for that
    // address (null: it answers 502 with w.partError); w.partAsks lists the addresses asked.
    if (/^part\?/.test(url)) {
      assert.equal(opt, undefined, 'a part is read with a plain GET');
      (w.partAsks = w.partAsks || []).push(url);
      const b = w.partBody ? w.partBody(url) : null;
      return Promise.resolve(b ? { ok: true, status: 200, json: () => Promise.resolve(b) } : { ok: false, status: 502, text: () => Promise.resolve(w.partError || 'no part') });
    }
    // A version's release notes (GET release-notes?repo=…&version=…): w.notesBody(url) is the server's answer
    // ({source, text}); with none, a 502. w.notesAsks lists the addresses asked.
    if (/^release-notes\?/.test(url)) {
      assert.equal(opt, undefined, 'the release notes are read with a plain GET');
      (w.notesAsks = w.notesAsks || []).push(url);
      const b = w.notesBody ? w.notesBody(url) : null;
      return Promise.resolve(b ? { ok: true, status: 200, json: () => Promise.resolve(b) } : { ok: false, status: 502, text: () => Promise.resolve('no notes') });
    }
    if (url.startsWith('api/plans') && url.includes('?')) {
      assert.ok(opt && Object.keys(opt).join() === 'signal' && opt.signal instanceof w.AbortSignal, `${url} is read with a plain GET and its abort signal`);
    }
    // w.plansReply(url, signal) supplies the list. w.plansAsks lists the addresses asked.
    if (/^api\/plans\?/.test(url)) {
      (w.plansAsks = w.plansAsks || []).push(url);
      const reply = w.plansReply ? w.plansReply(url, opt.signal) : { ok: true, status: 200, json: () => Promise.resolve([]) };
      return Promise.resolve(reply).then((res) => res.headers ? res : { ...res, headers: new w.Headers({ 'X-Plan-Access': 'write', 'X-Plan-Release': 'write' }) });
    }
    // A plan run's log after its cursor (GET api/plans/<id>/log?repo=…&cursor=…, a planner turn's answer in Plan's chat):
    // w.logReply is the server's JSON ({events, cursor, more}); with none, no event. w.logAsks lists the addresses asked.
    if (/^api\/plans\/[0-9a-f]{12}\/log\?/.test(url)) {
      (w.logAsks = w.logAsks || []).push(url);
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(w.logReply || { events: [], cursor: 0, more: false }) });
    }
    // A plan's saved talk (GET api/plans/<id>/talk?repo=…, read when its chat is drawn and the plan record changed, or
    // the read before failed):
    // w.talkReply(url) is the server's JSON ({messages}); with none, no message. w.talkAsks lists the addresses asked.
    if (/^api\/plans\/[0-9a-f]{12}\/talk\?/.test(url)) {
      (w.talkAsks = w.talkAsks || []).push(url);
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(w.talkReply ? w.talkReply(url) : { messages: [] }) });
    }
    if (/^api\/plans\/[0-9a-f]{12}\/draft\?/.test(url)) {
      return Promise.resolve({ ok: Boolean(w.draftReply), json: async () => w.draftReply(url) });
    }
    if (/^api\/audit-preview\?/.test(url)) {
      assert.ok(opt && opt.cache === 'no-store' && opt.signal instanceof w.AbortSignal, `${url} is read with no-store and its abort signal`);
      (w.previewAsks = w.previewAsks || []).push(url);
      if (typeof w.previewReply === 'function') return Promise.resolve(w.previewReply(url, opt.signal));
      if (w.previewReply) return Promise.resolve(w.previewReply);
      const q = new URLSearchParams(url.slice(url.indexOf('?') + 1));
      const isPat = q.get('audit') === 'patterns';
      const spec = (q.get('model') || 'claude:Tests model:medium').split(':');
      const effort = spec.length >= 3 ? spec.pop() : 'medium';
      const cli = spec.length >= 2 ? spec.shift() : 'claude';
      const model = spec.join(':') || 'Tests model';
      return Promise.resolve({
        ok: true, status: 200,
        json: async () => ({
          previewId: null,
          action: isPat ? 'pattern-scan' : `${q.get('audit')}-audit`,
          commit: 'ce81341000000000000000000000000000000000',
          area: q.get('area') || null,
          source: q.get('source') || null,
          cli, model, effort, fallbacks: [], skeptic: null,
          coverage: isPat
            ? { range: q.get('diff') || q.get('since') || 'Incremental', scannedCommits: 4, batchCount: 1, totalWindows: 1 }
            : { scannedFiles: 12, handledGroups: 0, remainingCandidates: 2, remainingGroups: 2, batchCount: 1 },
          cost: { state: 'unknown', usd: null, reason: 'No comparable runs yet.', uncertainty: 'Retries and fallbacks can add extra calls.' },
          reused: false,
        }),
      });
    }
    // The Open at start choice the server keeps (GET open.json): w.openJson ({openAtStart}); with none, the server's
    // default, On, as dashboard_server_pages.py answers before any choice is set.
    if (url === 'open.json') {
      assert.equal(opt, undefined, 'open.json is read with a plain GET');
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(w.openJson || { openAtStart: true }) });
    }
    if (url === '/api/terms?state=1') {
      assert.equal(opt, undefined, 'terminal capability is read with a plain GET');
      return Promise.resolve(w.termsReply || { ok: true, status: 200, json: () => Promise.resolve({ mode: 'off', enrolled: false, unlocked: false }) });
    }
    if (url === '/api/remote') {
      assert.equal(opt, undefined, 'remote access status is read with a plain GET');
      return Promise.resolve(w.remoteReply || { ok: false, status: 404, json: () => Promise.resolve({}) });
    }
    if (url === 'me') {
      assert.equal(opt, undefined, 'current user role is read with a plain GET');
      return Promise.resolve(w.meReply || { ok: true, status: 200, json: () => Promise.resolve({ user: 'local', role: 'admin', local: true }) });
    }
    // The Rules panel's reads of the group GitHub checks (GET api/github-checks/<what>?…): w.ghReplies[what] is the data,
    // or an Error for the host's refusal; w.ghAsks lists the addresses asked.
    const gh = /^api\/github-checks\/([a-z]+)\?repo=/.exec(url);
    if (gh) {
      assert.equal(opt, undefined, 'the GitHub checks are read with a plain GET');
      (w.ghAsks = w.ghAsks || []).push(url);
      const data = w.ghReplies ? w.ghReplies[gh[1]] : gh[1] === 'state' ? { card: null, deploy: null, draft: null } : undefined;
      const bad = data === undefined ? 'no reading' : data instanceof Error ? data.message : null;
      return Promise.resolve({ ok: bad === null, status: bad === null ? 200 : 502, text: () => Promise.resolve(bad === null ? JSON.stringify({ data }) : bad) });
    }
    const isFeedback = /^api\/cards\/[^/]+\/feedback$/.test(url);
    assert.ok(isFeedback || ['answer', 'restart', 'control', 'machine', 'time', 'open-at-start', 'plugin-dismiss', 'plugin-preview', 'plugin-file', 'release-notes'].includes(url), `the page writes to nothing but its own answer, restart, control, machine, time, open-at-start, plugin-dismiss, plugin-preview, plugin-file, release-notes and card feedback addresses: ${url}`);
    assert.equal(opt.method, 'POST');
    assert.equal(opt.headers['Content-Type'], 'application/json');
    w.posts.push({ url, body: JSON.parse(opt.body) });
    if (isFeedback) {
      const fb = typeof w.feedbackReply === 'function' ? w.feedbackReply(url, JSON.parse(opt.body)) : w.feedbackReply;
      return Promise.resolve(fb || { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ ok: true, commentPosted: false, idempotent: false })) });
    }
    // The Time the server keeps (w.timeJson, its time.json), as set_time() keeps it: a send with first is refused
    // (409) when one is kept, and any other send replaces it.
    if (url === 'time' && !(w.replies && w.replies.time)) {
      const b = JSON.parse(opt.body);
      if (b.first && w.timeJson) return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('a Time is kept already') });
      w.timeJson = { time: b.time };
    }
    if (url === 'open-at-start') w.openJson = JSON.parse(opt.body);
    // w.replies: the server's answer by address, where a test needs one other than w.reply.
    return Promise.resolve((w.replies && w.replies[url]) || w.reply || { ok: true, status: 200, text: () => Promise.resolve('sent to main') });
  };
  // jsdom lays nothing out: with `rects` every panel is given a box by its place in the grid, so a move is a move.
  if (rects) {
    w.Element.prototype.getBoundingClientRect = function () {
      const i = this.parentNode ? Array.from(this.parentNode.children).indexOf(this) : 0;
      return { left: 0, top: i * 100, right: 300, bottom: i * 100 + 90, width: 300, height: 90 };
    };
  }
  w.sources = [];
  if (feed) mockFeed(w, (socket) => w.sources.push(socket));
  else w.WebSocket = undefined;
  w.eval(read('bundle/limits.js'));
  w.eval(read('focus.js'));
  w.eval(read('refusals.js'));
  w.eval(read('app-shared.js'));
  w.eval(read('app.js'));
  w.eval(read('head.js'));
  if (loader && page) return loadPage(w, page, failing);
  if (loader) {
    w.eval(read('panels/index.js'));
    bootFiles(w, failing);
    return w;
  }
  // The parts of app.js (DASH_APP.parts) and of the panel files (panels/index.js DASH_PARTS), before the panels, as
  // boot.js loads them.
  for (const f of Object.keys(patch)) assert.ok([...w.DASH_APP.parts, ...PARTS].includes(f), `the patch names a part the page loads: ${f}`);
  for (const f of [...w.DASH_APP.parts, ...PARTS]) {
    const src = read(f), run = patch[f] ? patch[f](src) : src;
    assert.ok(!patch[f] || run !== src, `the patch of ${f} changed its text`);
    w.eval(run);
  }
  w.DASH_PANELS = list.slice();
  w.DASH_BENCH_PAGES = PAGE_LISTS.DASH_BENCH_PAGES;  // panels/index.js's list of the Benchmarks pages
  w.DASH_CODE_AUDITS = PAGE_LISTS.DASH_CODE_AUDITS.map((e) => ({ ...e }));  // panels/index.js's list of Self-heals code audit scanners
  if (w.DASH_APP) w.DASH_APP.codeAudits = w.DASH_CODE_AUDITS;
  for (const id of list) if (fs.existsSync(path.join(VIEW, 'panels', `${id}.js`))) w.eval(read(`panels/${id}.js`));
  if (!doc && !page) for (const f of V2_FILES) w.eval(read(f));
  if (extra) w.eval(extra);
  w.DASH_APP.start();
  for (const id of open) expand(w, id);
  return w;
}
export const $ = (w, sel) => w.document.querySelector(sel);
export const panel = (w, id) => w.document.getElementById(`panel-${id}`);
// Opens panel id by its collapse control, as the owner does, when it is collapsed: a collapsed panel is not drawn
// until it opens (app-feed.js, draw()), so a case that reads one opens it first.
export function expand(w, id) {
  const p = panel(w, id);
  if (p.dataset.collapsed === 'true') p.querySelector('.tool.collapse').click();
  return p;
}
export const state = (w, id) => panel(w, id).dataset.state;
export const order = (w) => Array.from(w.document.getElementById('grid').children).filter((p) => !p.hidden).map((p) => p.dataset.panel);
export const saved = (w) => JSON.parse(w.localStorage.getItem(STORE));
// The layout kept for one tab (each tab keeps its own).
export const kept = (w, tab = 'overview') => saved(w).tabs[tab];
// A panel's width is set by the width control on its head (whether it shows, in Customize only).
export function setSize(w, id, size) { const s = w.document.getElementById(`size-${id}`); s.value = size; s.dispatchEvent(new w.Event('change')); }
export const hidePanel = (w, id) => w.document.getElementById(`show-${id}`).click();
// The one project picker is Show, in the machine head over every tab (issue 408, UX34): the Board and the Rules have
// none of their own, and their heading names the project they show. It is drawn when the machine part names more
// than one project.
export function pickProject(w, repo) { const s = w.document.querySelector('#machine-head [data-act="project"]'); s.value = repo; s.dispatchEvent(new w.Event('change')); }
export const heading = (el) => el.querySelector('.panel-title').textContent;
// An element's text as words, with its Board facts as parts (count tiles and measures, parts/app-facts.js) read as
// they would be said: the number or the label, then a space, then the word or value ("12 open", "Lanes 3 of 5").
// textContent alone runs them together ("12open"). null for no element.
export function factText(el) {
  if (!el) return null;
  const c = el.cloneNode(true);
  c.querySelectorAll('.fact-n, .fact-label').forEach((n) => n.append(' '));
  return c.textContent;
}
// The count tiles in an element, each as its words: ['4 failed cases', '1 flaky'].
export const countTiles = (el) => Array.from(el.querySelectorAll('.fact-count'), factText);
// The measures in an element, each as [label, value]: [['Cost', 'about $112'], ['Conveyor', '3 of 5']].
export const measures = (el) => Array.from(el.querySelectorAll('.fact-measure'), (m) => [m.querySelector('.fact-label').textContent, m.querySelector('.fact-value').textContent.trim()]);
export const settle = () => new Promise((r) => setImmediate(r));
export const lostBody = () => new Response(new ReadableStream({
  start(controller) { controller.error(new Error('connection lost')); },
}));
// Runs fn while recording each HTMLElement.prototype.focus call in w as [el, JSON.stringify(args)], then restores focus.
export function recordFocus(w, fn) {
  const calls = [], own = w.HTMLElement.prototype.focus;
  w.HTMLElement.prototype.focus = function (...a) { calls.push([this, JSON.stringify(a)]); return own.apply(this, a); };
  try { fn(); } finally { w.HTMLElement.prototype.focus = own; }
  return calls;
}
export const pending = (w, name) => w.document.head.querySelector(`script[src^="${name}"]`);
// The page reads data.js by adding a script tag; the test answers it, as the browser would once the file ran.
export function deliver(w, data) {
  w.DASH = data;
  pending(w, 'data.js').dispatchEvent(new w.Event('load'));
}
export function refresh(w) { w.intervals.find((t) => t.ms === 15000).fn(); }
export function next(w, data) { refresh(w); deliver(w, data); }
export function tick(w, ms) { w.clock += ms; w.intervals.find((t) => t.ms === 1000).fn(); }
// The frames asked for so far (w.frames), and those they ask for, up to 5 rounds.
export const frames = (w) => { for (let i = 0; i < 5 && w.frames.length; i += 1) w.frames.splice(0).forEach((f) => f()); };
// newCopy(w): the build machine serves a new copy of the page files: a heartbeat of view v1, a refresh, then one of v2.
export const newCopy = (w) => {
  const beat = (view) => { w.DASH_ALIVE = { at: iso(w.clock), view, snapshotAgeSec: 5, cycleStartedAt: iso(w.clock), lastCycleSec: 3 }; pending(w, 'alive.js').dispatchEvent(new w.Event('load')); };
  beat('v1');
  refresh(w);
  beat('v2');
};
// jsdom's page is hidden (it is not drawn): the fake page is in view unless the test hides it (seen(w, false)).
export function pageVisibility(w) {
  w.pageHidden = false;
  Object.defineProperty(w.document, 'hidden', { configurable: true, get: () => w.pageHidden });
}
// seen(w, on): the page's tab is put in view (true) or in the background (false), as the browser tells the page.
export function seen(w, on) { w.pageHidden = !on; w.document.dispatchEvent(new w.Event('visibilitychange')); }
// Stub window.visualViewport with controllable height, offsetTop, scale, listener counts, and emit(type).
export function makeFakeVisualViewport(w, { height = 844, offsetTop = 0, scale = 1 } = {}) {
  const target = new w.EventTarget();
  const counts = { resize: 0, scroll: 0, added: 0, removed: 0 };
  const vv = {
    height,
    offsetTop,
    scale,
    addEventListener(type, fn, opts) {
      counts.added += 1;
      if (type === 'resize' || type === 'scroll') counts[type] += 1;
      target.addEventListener(type, fn, opts);
    },
    removeEventListener(type, fn, opts) {
      counts.removed += 1;
      if (type === 'resize' || type === 'scroll') counts[type] -= 1;
      target.removeEventListener(type, fn, opts);
    },
    emit(type) { target.dispatchEvent(new w.Event(type)); },
    counts,
  };
  Object.defineProperty(w, 'visualViewport', { configurable: true, writable: true, value: vv });
  return vv;
}
// Stub requestAnimationFrame / cancelAnimationFrame with a manual monotonic clock for viewport settle tests.
export function makeFakeRaf(w) {
  let now = 0;
  let nextId = 1;
  const frames = new Map();
  w.performance.now = () => now;
  w.requestAnimationFrame = (fn) => {
    const id = nextId++;
    frames.set(id, fn);
    return id;
  };
  w.cancelAnimationFrame = (id) => { frames.delete(id); };
  return {
    get pending() { return frames.size; },
    step(ms = 16) {
      now += ms;
      const batch = [...frames.values()];
      frames.clear();
      for (const fn of batch) fn(now);
    },
    advance(totalMs, stepMs = 50) {
      const target = now + totalMs;
      while (now < target && frames.size > 0) this.step(Math.min(stepMs, target - now));
    },
  };
}
export function later(w) { for (const t of w.timeouts.splice(0)) t.fn(); }
// advance(w, ms) moves the page's clock on ms and runs each timer due by then (its `at`), also one a timer sets, in
// the order they fall due; a timer due later stays queued.
export function advance(w, ms) {
  w.clock += ms;
  for (;;) {
    const due = w.timeouts.filter((t) => t.at <= w.clock).sort((a, b) => a.at - b.at)[0];
    if (!due) return;
    w.timeouts = w.timeouts.filter((t) => t !== due);
    due.fn();
  }
}
// Opens an "Every step" as a reader does, with the toggle the browser fires then (jsdom fires it on a later turn): On
// the belt draws its steps only then (panels/belt.js), in a new element. Returns the element in its place now.
export function openEvery(w, det) {
  const at = det.parentNode, i = Array.from(at.children).indexOf(det);
  det.open = true;
  det.dispatchEvent(new w.Event('toggle'));
  return at.children[i];
}
export function key(w, el, k) { el.dispatchEvent(new w.KeyboardEvent('keydown', { key: k, bubbles: true, cancelable: true })); }

export const P = 'https://github.com/example/sample-project/issues';
// A card's track as the snapshot gives it: the six steps, `marks` one character a step (+ done, > now,
// - skipped, ! failed, . todo), a done step 30 s plus its place; the step in progress began 5 minutes ago. Review and
// Fix carry their rounds (n), the detail every recorded step. No time is estimated.
export const STEPS = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
export const DETAIL = ['queued', 'picked', 'worktree ready', 'dependencies linked', 'brief written', 'building', 'review 1', 'fix 1', 'review 2', 'fix 2', 'review 3', 'tests', 'rebuild', 'landing', 'pushed', 'issue closed', 'follow-ups filed'];
const MARK = { '+': 'done', '>': 'now', '-': 'skipped', '!': 'failed', '.': 'todo' };
export function trackOf(marks, label, over = {}, now = T0) {
  const at = marks.search(/[>!]/);
  const steps = STEPS.map((name, i) => ({ name, state: MARK[marks[i]], sec: marks[i] === '+' ? 30 + i : null }));
  steps[1].n = 1; steps[1].of = 3; steps[2].n = 0;
  return { steps, at: at < 0 ? null : at, label, since: iso(now - 300000), reason: null, files: null,
    detail: DETAIL.map((name, i) => ({ name, state: i < 6 ? 'done' : 'todo', sec: i < 6 ? 60 : null })), detailAt: null, ...over };
}
// A card's start and overall time: picked up 40 minutes ago; resumed, a kept patch's 20 minutes before it.
export const timesOf = (now = T0, priorSec = 0) => ({ start: iso(now - 2400000 - priorSec * 1000), pickedAt: iso(now - 2400000), priorSec, totalSec: null });
export const counts = (P0, P1, P2, P3) => ({ P0, P1, P2, P3 });
// The CLIs installed on the loop's host, each with the models it lists (Claude Code lists none: its model is typed in)
// and the efforts it takes in a role (OpenCode's six in each role, the builder's too).
const EFF = { claude: ['low', 'medium', 'high', 'xhigh', 'max'], codex: ['minimal', 'low', 'medium', 'high', 'xhigh'], opencode: ['minimal', 'low', 'medium', 'high', 'xhigh', 'max'] };
export const CLIS = { claude: { models: null, efforts: EFF.claude }, codex: { models: ['gpt-6.1-sol', 'gpt-6-astra', 'gpt-6.1-terra'], efforts: EFF.codex },
  opencode: { models: ['openrouter/vendor/m-1', 'prov/m-2'], efforts: EFF.opencode } };
// Sample CLI reports for the model menus shared by all seats.
export const CLAUDE4 = ['claude-opus-5-5', 'claude-fable-5-2', 'claude-sonnet-5-5', 'claude-haiku-5-5'];
const CODEX_LIST = ['gpt-6.1-sol', 'gpt-6-astra', 'gpt-6.1-terra'];
const CAT_MODELS = { claude: CLAUDE4, codex: CODEX_LIST, opencode: ['openrouter/vendor/m-1', 'prov/m-2'] };
export const MODELS = {
  builder: { model: 'claude-opus-5-5', effort: 'high', agent: 'claude', modelFrom: 'control', effortFrom: 'control', choices: [...CLAUDE4, ...CAT_MODELS.opencode, ...CODEX_LIST], efforts: EFF.claude,
    models: CAT_MODELS, clis: CLIS, missing: null },
  reviewer: { model: 'gpt-6.1-sol', effort: 'medium', agent: 'codex', modelFrom: 'seed', effortFrom: 'seed', choices: [...CODEX_LIST, ...CLAUDE4, ...CAT_MODELS.opencode], efforts: EFF.codex,
    models: CAT_MODELS, clis: CLIS, missing: null },
  // The review's judge: its models are the full catalogue and its CLIs every one installed, the reviewer's too.
  judge: { model: 'claude-opus-5-5', effort: 'medium', agent: 'claude', modelFrom: 'seed', effortFrom: 'seed', choices: [...CODEX_LIST, ...CLAUDE4, ...CAT_MODELS.opencode], efforts: EFF.claude, default: 'claude-opus-5-5',
    models: CAT_MODELS, clis: CLIS, missing: null },
};
export const CONTROL = { mode: 'run', cap: null, guard: 90, held: [76], order: [], rules: { P0: true, P1: true, P2: true, followups: true, never: ['area:infra'] }, model: { cli: 'claude', model: 'claude-opus-5-5', effort: 'high' }, reviewer: null,
  judge: null, judgeOn: false, judgeAlways: [], start: 'queue', startHeld: [], startSeen: [], depGuard: true, forced: [] };
// What Conveyor measured: one record's totals, and one card's measurements as the snapshot gives them.
export const METRIC_TOTALS = { cards: 4, landed: 2, blocked: 2, leadSec: { p50: 7110, p90: 8460 }, cycleSec: { p50: 1710, p90: 2160 }, firstReviewPass: 0.667, findingsPerCard: 1,
  followupRate: 0.5, blockRate: 0.5, blocks: { timeout: 1, 'visible change': 1 }, rebuildRate: 0,
  perLanded: { usd: 4.5, tokens: 2250000, byModel: { 'claude-sonnet-5-5': { usd: 3, tokens: 1500000 } } }, waitMaxSec: null, limitPerCard: 2,
  loop: { samples: 4, utilisation: 0.438, slotsMax: 4, idleSec: 60, heldSec: 60 }, pushes: { ok: 1, failed: 1, sec: { p50: 30, p90: 30 }, failSec: { p50: 900, p90: 900 } },
  host: { loadMax: 4.5, memUsedMaxKb: 12582912, diskFreeMinKb: 8996 } };
// The 7 days before (8 landed, slower, fewer passed first review, dearer), each of the 7 days, and today's slots by hour.
export const METRIC_PREV = { ...METRIC_TOTALS, cards: 10, landed: 8, blocked: 2, cycleSec: { p50: 2000, p90: 2600 }, firstReviewPass: 0.5,
  perLanded: { usd: 5, tokens: 2500000, byModel: { 'claude-sonnet-5-5': { usd: 3.5, tokens: 1700000 } } } };
export const METRIC_DAYS = [[3, 1, 0, 1500, 1, 3], [4, 0, 0, null, null, null], [5, 2, 1, 1800, 0.5, 4], [6, 1, 0, 1600, 1, 5], [7, 1, 0, 1700, 0.5, 4.5], [8, 0, 1, null, null, null],
  [9, 2, 2, 1710, 0.667, 4.5]].map(([dd, landed, blocked, cycleSec, firstReviewPass, perLandedUsd]) => ({ day: `2026-11-0${dd}`, landed, blocked, cycleSec, firstReviewPass, perLandedUsd }));
export const METRIC_SLOTS = [{ hour: 0, slots: 3, cap: 4 }, { hour: 5, slots: 0.5, cap: 4 }, { hour: 9, slots: 2, cap: 4 }];
export const CARD_METRICS = { queueSec: 3600, slotSec: 60, waitWhy: { cap: 120, 'Depends on': 60 }, brokeMain: 'c4-6', buildSec: 600, reviewSec: 600, fixSec: 600, testSec: 300, rebuildSec: null, landSec: 60, pushSec: 240, waitMaxSec: null,
  leadSec: 5760, cycleSec: 2160, reviews: 2, firstReview: 'NO-GO', findings: counts(0, 2, 1, 0), rebuilds: 0, retries: 0, blockClass: null, depth: 0, followups: 0,
  diff: { files: 2, added: 30, removed: 4 }, limit: { before: 10, after: 12, used: 2 }, usd: 6, tokens: 3000000, unpriced: 0,
  timeline: [
    { step: 'build', result: 'ok', time: '2026-11-09T01:10:00Z', sec: 600, tokens: 1000000, usd: 2, model: 'claude-sonnet-5-5', effort: 'medium', counts: null, tests: null, stats: { turns: 12, apiSec: 420, tools: { Bash: 5, Edit: 2 }, refused: 1, cacheHit: 0.97, models: ['claude-opus-5-5'] }, unpriced: null },
    { step: 'review', result: 'NO-GO', time: '2026-11-09T01:15:00Z', sec: 300, tokens: 500000, usd: 1, model: 'gpt-6.1-sol', effort: null, counts: counts(0, 2, 1, 0), tests: null, stats: null, unpriced: null },
    { step: 'test', result: 'fail', time: '2026-11-09T01:35:00Z', sec: 300, tokens: 0, usd: 0, model: null, effort: null, counts: null, tests: { files: 3, total: 12, passed: 9, failed: 1, skipped: 2 }, stats: null, unpriced: null },
  ] };
// The snapshot's tests part (conveyor/lib/testfiles.sh testspart(), as dashboard.sh tags its runs): three files. e2e is
// slow on purpose; merge is slower than usual, waits (2.5 times its CPU on the clock),
// flaky, failed in 2 steps (from before verdicts were kept: both count for Fails often) and has an issue; the Board
// one is faster than its median. 39 test steps in 7 days.
const run = (cpu, sec, n, h) => ({ cpu, sec, card: `c${h}-${n}`, time: iso(T0 - h * 3600000), issue: n, repo: 'sample', url: `${P}/${n}` });
// A failed test step of a file (#188), as the snapshot's failures has it: its card's issue n, h hours ago, its verdict.
export const fail = (n, h, verdict, cases = ['mergeclean'], tail = null) => ({ card: `c${h}-${n}`, issue: n, time: iso(T0 - h * 3600000), verdict, cases, tail, repo: 'sample', url: `${P}/${n}` });
const file = (o) => ({ runs: [], timedRuns: 6, failedSteps: 0, flaky: 0, issue: null, slowOnPurpose: null, slower: false, ...o });
export const TESTS = {
  settings: { slowIssues: false, slower: { share: 0.25, runs: 3, minRuns: 5 }, files: { 'conveyor/tests/e2e.test.sh': { slowOnPurpose: 'runs the whole loop' } },
    survey: { on: 'off', hour: 3, last: null, next: null, hours: Array.from({ length: 24 }, (_, i) => Date.UTC(2026, 10, 10, i)) } },
  files: [
    file({ file: 'conveyor/tests/e2e.test.sh', cpu: 40, median: 39, change: 0.026, runs: [run(40, 30, 509, 1)], lastRun: { sec: 30, cpu: 40, clockPerCpu: 0.75 },
      slowOnPurpose: 'runs the whole loop', usual: 39 }),
    file({ file: 'conveyor/tests/merge.test.sh', cpu: 12, median: 6, change: 1, runs: [run(12, 30, 509, 1), run(11.5, 14, 451, 2), run(11, null, 435, 3)],
      lastRun: { sec: 30, cpu: 12, clockPerCpu: 2.5 }, timedRuns: 7, failedSteps: 2, flaky: 1, issue: 480, usual: 6, slower: true,
      failures: [fail(451, 2, null), fail(435, 3, null)] }),
    file({ file: '.claude/scripts/__tests__/x.test.mjs', cpu: 2, median: 4, change: -0.5, runs: [run(2, 2.2, 509, 1)], lastRun: { sec: 2.2, cpu: 2, clockPerCpu: 1.1 },
      usual: 4 }),
  ],
  slower: ['conveyor/tests/merge.test.sh'],
  totals: { files: 3, slower: 1, steps: { count: 39, waitSec: 120, runSec: 3600 } },
};

// Puts a queued test-fix card with no GitHub issue in the Board's snapshot (d) for each card id of order, titled
// "Card <id>": the Queue draws a pinned card id only while its card is queued (pinLive, parts/board-followups.js).
export function queueCards(d, order) {
  d.panels.board.data.cards = order.filter((x) => typeof x === 'string').map((card) => ({ card, title: `Card ${card}`, kind: 'Test fix', cardKind: 'test',
    priority: 'P2', created: '2026-11-01T00:00:00Z', held: false, waitsFor: [], rule: null }));
  return d;
}

// full() with each project's tracker named, as health's trackerType names it in the collector's own data.
export function fullOn(trackerType, now = T0) {
  const d = full(now);
  d.panels.health.data.records.forEach((r) => { r.trackerType = trackerType; });
  return d;
}
export function full(now = T0) {
  return {
    updatedAt: iso(now - 20000),
    panels: {
      // The machine's one Conveyor: one project on it, with its own Foreman, and no machine cap set.
      machine: { error: null, data: {
        host: 'buildhost', state: 'running', cap: null, used: 2, todayUsd: 4.25, todayLeftOut: 0, repos: ['sample'],
        projects: [{ repo: 'sample', state: 'running', reason: null, loop: true, mode: 'run', cap: 3, used: 2,
          needs: [{ repo: 'sample', card: 'c3-12', issue: 12, title: 'Button copy', url: `${P}/12` }],
          belt: [{ repo: 'sample', card: 'c1-57', issue: 57, title: 'Rebuild the dashboard', url: `${P}/57`, step: 'review' }],
          queue: [{ repo: 'sample', card: null, issue: 20, title: 'Next up', url: `${P}/20` }], held: [{ repo: 'sample', card: null, issue: 76, title: 'Split the PROD stack', url: `${P}/76` }],
          order: [21], rules: clone(CONTROL.rules), models: { builder: { cli: 'claude', model: 'claude-opus-5-5', effort: 'high' }, reviewer: { cli: 'codex', model: 'gpt-6.1-sol', effort: 'medium' } },
          landedToday: 2, todayUsd: 4.25 }],
        foremen: [{ projects: ['sample'], group: false, held: true, since: iso(now - 7200000), lastWakeAt: iso(now - 600000), waiting: ['Conveyor: sample: blocked: #13'] }],
        foremenError: null,
      } },
      // The Board: the loop on the host's main, as dashboard.sh cuts it from that record's snapshot.
      board: { error: null, data: {
        repo: 'sample', state: 'running', loop: true, commit: 'abc1234def5678abc1234def5678abc1234def56', control: { ...clone(CONTROL), handHeld: [76] }, cap: 3,
        guard: { at: 90, reading: 44, readAt: iso(now - 60000), missing: false }, modelSettings: clone(MODELS), limit: { pct: 44, from: 'loop' },
        held: [{ repo: 'sample', card: null, issue: 76, title: 'Split the PROD stack', url: `${P}/76` }],
        queue: [
          { repo: 'sample', card: null, issue: 20, title: 'Next up', url: `${P}/20`, priority: 'P1', followup: true, retried: false },
          { repo: 'sample', card: null, issue: 21, title: 'Later', url: `${P}/21`, priority: 'P2', followup: false, retried: true },
          { repo: 'sample', card: null, issue: 22, title: 'Last', url: `${P}/22`, priority: 'P2', followup: false, retried: false },
        ],
        skipped: [{ repo: 'sample', card: null, issue: 23, title: 'Infra thing', url: `${P}/23`, rule: 'area:infra' }],
        issuesError: null,
        building: [{ repo: 'widgetshop', card: 'c4-5', issue: 5, title: 'Plugin thing', url: null, step: 'build', stepAt: iso(now - 60000), usd: null, reading: false }],
        review: [{ repo: 'sample', card: 'c3-63', issue: 63, title: 'Rebuild the dashboard', url: `${P}/63`, review: 2, of: 3, stepAt: iso(now - 300000), usd: 1.25, reading: true }],
        waiting: [{ repo: 'sample', card: 'c1-12', issue: 12, title: 'Button copy', url: `${P}/12`, sentence: 'Staff see a new button.', since: iso(now - 600000) }],
        blocked: [{ repo: 'sample', card: 'c2-13', issue: 13, title: 'Broken build', url: `${P}/13`, reason: 'tests failed twice', since: iso(now - 900000) }],
        landed: [
          { repo: 'sample', card: 'c5-7', issue: 7, title: 'Landed one', url: `${P}/7`, step: 'landed', time: iso(now - 3600000), usd: 2.5, reviews: 2 },
          { repo: 'sample', card: 'c6-8', issue: 8, title: 'Fixed before', url: `${P}/8`, step: 'closed', time: iso(now - 7200000), usd: 0.5, reviews: 1 },
        ],
        today: { landed: 2, usd: 3 },
      } },
      // The Rules panel: the same record's rules, and what they produce as the snapshot's forecast says.
      // With the loop's state, the models, the limit reading, the waits and every held issue with its labels.
      rules: { error: null, data: {
        repo: 'sample', state: 'running', control: { ...clone(CONTROL), order: [21] }, cap: 3, areaPrefix: 'area:',
        guard: { at: 90, reading: 44, readAt: iso(now - 60000), missing: false }, modelSettings: clone(MODELS), limit: { pct: 44, from: 'loop' },
        held: [{ repo: 'sample', card: null, issue: 76, title: 'Split the PROD stack', url: `${P}/76` }],
        queue: [
          { repo: 'sample', card: null, issue: 21, title: 'Later', url: `${P}/21`, priority: 'P2', followup: false, retried: true, areas: [] },
          { repo: 'sample', card: null, issue: 20, title: 'Next up', url: `${P}/20`, priority: 'P1', followup: true, retried: false, areas: ['area:web'] },
          { repo: 'sample', card: null, issue: 22, title: 'Last', url: `${P}/22`, priority: 'P2', followup: false, retried: false, areas: ['area:web'] },
        ],
        skipped: [{ repo: 'sample', card: null, issue: 23, title: 'Infra thing', url: `${P}/23`, rule: 'area:infra' }],
        waits: [{ repo: 'sample', card: null, issue: 24, title: 'Second half', url: `${P}/24`, priority: 'P2', followup: false, retried: false, waitsFor: [20] }],
        cards: [], issuesError: null, building: 2,
        forecast: { cards: 3, usd: 2.85, perCard: { usd: 0.95, pct: 0.5 }, guard: 90, reading: 44, pausesAt: null },
        open: { count: 9, split: { queued: 3, you: 1, labelOrRule: 3, belt: 2 }, held: [
          { repo: 'sample', card: null, issue: 76, title: 'Split the PROD stack', url: `${P}/76`, priority: 'P1', labels: ['P1', 'area:infra'], reasons: [{ kind: 'you' }] },
          { repo: 'sample', card: null, issue: 35, title: 'Copy tweak', url: `${P}/35`, priority: 'P2', labels: ['P2', 'area:web', 'ux-change'], reasons: [{ kind: 'label', label: 'ux-change' }] },
          { repo: 'sample', card: null, issue: 23, title: 'Infra thing', url: `${P}/23`, priority: 'P2', labels: ['area:infra'], reasons: [{ kind: 'rule', rule: 'area:infra' }] },
          { repo: 'sample', card: null, issue: 24, title: 'Second half', url: `${P}/24`, priority: 'P2', labels: [], reasons: [{ kind: 'waits', waitsFor: [20] }] },
        ] },
      } },
      needs: { error: null, data: {
        cards: {
          waiting: [{ repo: 'sample', card: 'c1-12', issue: 12, title: 'Button copy', sentence: 'Staff see a new button.', since: iso(now - 600000), url: `${P}/12` }],
          blocked: [{ repo: 'sample', card: 'c2-13', issue: 13, title: 'Broken build', reason: 'tests failed twice', since: iso(now - 900000), url: `${P}/13` }],
        },
        cardsError: null,
        decisions: [{ repo: 'bookshop', id: 'q-ship', askedAt: '2026-11-09T10:00:00Z', question: 'Ship it?', options: ['Yes', 'No'], proposedDefault: 'Yes', source: 'main' }],
        decisionsError: null,
        kinds: KINDS, entries: {},
      } },
      belt: { error: null, data: { cap: 3, cards: [
        { repo: 'sample', card: 'c3-63', issue: 63, title: 'Rebuild the dashboard', url: `${P}/63`, parent: 58, step: 'review', review: 2, of: 3, stepAt: iso(now - 300000), model: 'gpt-x', tokens: { claude: 400000, codex: 12300 }, usd: 1.25, reading: true,
          reviews: [{ round: 1, verdict: 'NO-GO', counts: counts(0, 1, 2, 0), sec: 200, fixed: true }], ...timesOf(now),
          track: (() => { const t = trackOf('++>...', 'review 2 of 3', {}, now); t.steps[1].n = 2; t.steps[2].n = 1; t.steps[2].state = 'done'; t.steps[2].sec = 32; t.steps[1].state = 'now'; t.at = 1; return t; })() },
        { repo: 'widgetshop', card: 'c4-5', issue: 5, title: 'Plugin thing', url: null, parent: null, step: 'build', review: null, of: 3, stepAt: iso(now - 60000), model: 'claude-x', tokens: { claude: 0, codex: 0 }, usd: null, reading: false,
          reviews: [], ...timesOf(now), track: (() => { const t = trackOf('>.....', 'building', { since: iso(now - 60000) }, now); t.steps[1].n = 0; return t; })() },
      ] } },
      // Belt 3D: the same belt, Needs you, queue and landed cards, cut for it: a card in Review, one in Build and one
      // in Test, a card waiting for the owner's yes and a blocked one, two queued, one held, one waiting on #20 and two landed.
      belt3d: { error: null, data: { repos: ['sample', 'widgetshop'], byRepo: {},
        belt: [
          { repo: 'sample', card: 'c3-63', issue: 63, title: 'Rebuild the dashboard', url: `${P}/63`, step: 'review', stepAt: iso(now - 300000), landed: false, waitsOn: null, usd: 1.25, turns: 4,
            reviews: [{ round: 1, verdict: 'NO-GO', counts: counts(0, 1, 2, 0) }],
            // Its records (name and at, as dashboard.sh cuts them): Review 1, Fix 1, then back to Review 2 (issue 423).
            track: (() => { const t = trackOf('++>...', 'review 2 of 3', {}, now); t.steps[1].n = 2; t.steps[1].state = 'now'; t.steps[2].state = 'done'; t.at = 1;
              const records = [{ name: 'queued', at: iso(now - 2400000) }, { name: 'building', at: iso(now - 1800000) }, { name: 'review 1 (NO-GO)', at: iso(now - 900000) },
                { name: 'fix 1', at: iso(now - 300000) }, { name: 'review 2 of 3', at: null }];
              return { steps: t.steps, at: 1, since: t.since, tests: null, files: null, records }; })() },
          { repo: 'widgetshop', card: 'c4-5', issue: 5, title: 'Plugin thing', url: null, step: 'build', stepAt: iso(now - 60000), landed: false, waitsOn: null, usd: null, turns: null, reviews: [],
            track: { steps: trackOf('>.....', 'building').steps, at: 0, since: iso(now - 60000), tests: null, files: null } },
          { repo: 'sample', card: 'c7-9', issue: 9, title: 'Same file', url: `${P}/9`, step: 'tests', stepAt: iso(now - 120000), landed: false, waitsOn: null, usd: 0.5, turns: 0,
            reviews: [{ round: 1, verdict: 'GO', counts: counts(0, 0, 0, 0) }],
            track: { steps: trackOf('++->..', 'tests').steps, at: 3, since: iso(now - 120000), tests: { done: 142, of: 205, failed: 0 }, files: { run: 1, of: 2 } } },
        ],
        queue: {
          next: [{ repo: 'sample', issue: 20, title: 'Next up', url: `${P}/20` }, { repo: 'sample', issue: 21, title: 'Later', url: `${P}/21` }],
          held: [{ repo: 'sample', issue: 76, title: 'Split the PROD stack', url: `${P}/76` }],
          waiting: [{ repo: 'sample', issue: 24, title: 'Second half', url: `${P}/24`, waitsFor: [20] }],
        },
        needs: [
          { repo: 'sample', card: 'c1-12', issue: 12, title: 'Button copy', url: `${P}/12`, kind: 'waiting', reason: 'Visible change: Staff see a new button.', since: iso(now - 600000), reviews: [], usd: null, track: null },
          { repo: 'sample', card: 'c2-13', issue: 13, title: 'Broken build', url: `${P}/13`, kind: 'blocked', reason: 'tests failed twice', since: iso(now - 900000),
            reviews: [{ round: 1, verdict: 'GO', counts: null }], usd: 0.75, track: { steps: trackOf('++-!..', null).steps, at: null, since: null, tests: { done: 40, of: 40, failed: 3 }, files: null } },
        ],
        landed: [
          { repo: 'sample', card: 'c5-7', issue: 7, title: 'Landed one', url: `${P}/7`, time: iso(now - 3600000), usd: 2.5, reviews: [{ round: 1, verdict: 'NO-GO', counts: counts(0, 1, 0, 0) }, { round: 2, verdict: 'GO', counts: null }] },
          { repo: 'sample', card: 'c6-8', issue: 8, title: 'Fixed before', url: `${P}/8`, time: iso(now - 7200000), usd: 0.5, reviews: [] },
        ],
        // What the deck behind the floor reads out: the host, the machine's state and the slots in use of those in
        // force (here the same 2 of 3 as the belt part above). The collector gives the machine bar the same count; the
        // machine part above is not filled to match (its cap is null, so its bar shows 2).
        deck: { host: 'buildhost', state: 'running', used: 2, cap: 3 } } },
      // The landed card has a rollout action: a row that does not show it beside its push hides the step a deploy needs.
      landed: { error: null, data: { day: '2026-11-09', count: 2, cards: [
        { repo: 'sample', card: 'c5-7', issue: 7, title: 'Landed one', url: `${P}/7`, step: 'landed', time: iso(now - 3600000), start: iso(now - 5400000), tookSec: 1800, usd: 2.5, reviews: 2, followups: [31], sha: 'abc', pushed: true,
          rollout: [{ action: 'Run migration 0004', fails: 'the new column is missing', place: 'db/0004.sql:1' }] },
        { repo: 'sample', card: 'c6-8', issue: 8, title: 'Fixed before', url: `${P}/8`, step: 'closed', time: iso(now - 7200000), start: iso(now - 7800000), tookSec: 600, usd: 0.5, reviews: 1, followups: [], sha: '', pushed: null },
      ] } },
      // Release: a project that releases with Conveyor, main two commits past v1.2.0, the next version's notes not on
      // main, and no run yet.
      release: { error: null, data: { records: [{ repo: 'sample', url: 'https://github.com/example/sample-project', suites: [], release: { tag: 'v1.2.0', count: 2, next: '1.3.0', notes: false,
        head: 'b'.repeat(40), releases: true, commits: [{ sha: 'b'.repeat(40), subject: 'feat: Board panel (#12)' }, { sha: 'a'.repeat(40), subject: 'fix: A fix' }] } }] } },
      // Declined: the collector gives them newest first; the older one was filed as #90 by "File as issue", so it is in
      // the rest the panel shows under "Show every line".
      declined: { error: null, data: { lines: [
        { repo: 'sample', id: 'd0123456789ab', time: iso(now - 1800000), card: 'c3-63', issue: 63, url: `${P}/63`, finding: '[P1] b.txt:2 no mark here', by: 'judge', why: 'its proof needs a stub built to misbehave', built: null, dismissed: null },
      ], rest: [
        { repo: 'sample', id: 'dba9876543210', time: iso(now - 7200000), card: 'c5-7', issue: 7, url: `${P}/7`, finding: '[P2] a.txt:1 wrong word', by: 'code', why: 'follow-up of a follow-up', built: 90, dismissed: null },
      ] } },
      health: { error: null, data: {
        host: { name: 'buildhost', reachable: true, error: null },
        records: [{ repo: 'sample', loop: true, newest: iso(now - 30000), stuck: [], unpushed: [], pushError: null, pushFailingSince: null, lastPushAt: iso(now - 7200000), gh: true, diskFreeKb: 500000000, builderCap: 3, models: {} }],
        limit: { usedPct: 44, goalPct: 57, underPts: 13, paceSec: 1, timeLeftSec: 259200, resetsAt: iso(now + 259200000), fiveHour: { usedPct: 15 }, codex: { usedPct: 20 }, account: { email: 'noreply-a@example.com' }, reading: 'fresh' },
        limitError: null,
        limits: [{ repo: 'sample', account: null, uses: ['build', 'review'], pct: 44, readAt: iso(now - 60000), email: 'noreply-a@example.com' }],
      } },
      lanes: { error: null, data: { records: [{
        repo: 'sample',
        fast: { present: true, branch: 'fix-123-fast', ahead: 2, subject: 'Second lane commit', first: 'First lane commit', dirty: 1, run: null, landing: { state: 'belt', card: 'c9-123', step: 'review', review: 1, of: 3, since: iso(now - 120000) } },
        research: { present: true, branch: 'research-notes', ahead: 0, subject: null, first: null, dirty: 0, run: { startedAt: iso(now - 3600000), lastAt: iso(now - 60000), active: true, cli: 'codex', topic: 'Compare OCR vendors' } },
      }], cardsError: null } },
      cost: { error: null, data: {
        cards: { day: '2026-11-09', todayUsd: 4.25, weekUsd: 14, perLandedUsd: 1, landedAfter: { 1: 3, 2: 1, 3: 0, more: 0 }, unpricedSteps: 0, perCard: [
          { repo: 'sample', card: 'c3-63', issue: 63, title: 'Rebuild the dashboard', url: `${P}/63`, todayUsd: 1.25, weekUsd: 1.25, state: 'on the belt' },
          { repo: 'sample', card: 'c5-7', issue: 7, title: 'Landed one', url: `${P}/7`, todayUsd: 2.5, weekUsd: 2.5, state: 'landed' },
          { repo: 'sample', card: 'c0-6', issue: 6, title: 'Landed days ago', url: `${P}/6`, todayUsd: 0, weekUsd: 6.25, state: 'landed' },
          { repo: 'sample', card: 'c2-13', issue: 13, title: 'Broken build', url: `${P}/13`, todayUsd: 0.75, weekUsd: 3.5, state: 'blocked' },
        ] },
        cardsError: null, sessions: { machine: 'board-01', todayRequests: 2, todayUsd: 12.5, todayComplete: true, weekUsd: 80 }, sessionsError: null,
      } },
      // The Tests page: the same record's test files and test settings.
      tests: { error: null, data: { repo: 'sample', tests: clone(TESTS) } },
      // The Benchmarks tab: the same record's run in progress (none) and versions; its runs are read when shown (GET bench).
      bench: { error: null, data: { repo: 'sample', bench: { live: null, presets: [1, 5, 20, 50], max: 500, versions: [{ name: 'main', commit: 'b'.repeat(40) }, { name: 'v1.2.0', commit: 'a'.repeat(40) }] }, drift: null } },
      metrics: { error: null, data: {
        records: [{ repo: 'sample', today: METRIC_TOTALS, week: { ...METRIC_TOTALS, cards: 9, landed: 7, blocked: 2 }, prev: METRIC_PREV, days: clone(METRIC_DAYS), slots: clone(METRIC_SLOTS) }],
        cards: [
          { repo: 'sample', card: 'c5-7', issue: 7, title: 'Landed one', url: `${P}/7`, state: 'landed', at: iso(now - 3600000), metrics: CARD_METRICS },
          { repo: 'sample', card: 'c0-9', issue: 9, title: 'Old record', url: `${P}/9`, state: 'blocked', at: iso(now - 7200000),
            metrics: { ...CARD_METRICS, leadSec: null, cycleSec: null, diff: null, depth: null, limit: { before: null, after: null, used: null }, findings: null, blockClass: 'timeout', timeline: [] } },
        ],
      } },
    },
  };
}
export const EMPTY = {
  machine: { host: 'buildhost', state: 'stopped', cap: null, used: 0, todayUsd: 0, todayLeftOut: 0, repos: [], projects: [], foremen: [], foremenError: null },
  board: { repo: null },
  rules: { repo: null },
  tests: { repo: null },
  bench: { repo: null },
  needs: { cards: { waiting: [], blocked: [] }, cardsError: null, decisions: [], decisionsError: null, kinds: KINDS, entries: {} },
  belt: { cap: 3, cards: [] },
  belt3d: { repos: ['sample'], byRepo: {}, belt: [], queue: { next: [], held: [], waiting: [] }, needs: [], landed: [] },
  landed: { day: '2026-11-09', count: 0, cards: [] },
  release: { records: [] },
  declined: { lines: [], rest: [] },
  health: { host: { name: null, reachable: null, error: 'this checkout has no conveyor/host.json' }, records: null, limit: null, limitError: 'no reading' },
  lanes: { records: [], cardsError: null },
  cost: { cards: { day: '2026-11-09', todayUsd: 0, weekUsd: 0, perLandedUsd: null, landedAfter: { 1: 0, 2: 0, 3: 0, more: 0 }, unpricedSteps: 0, perCard: [] }, cardsError: null, sessions: { machine: 'board-01', todayRequests: 0, todayUsd: 0, todayComplete: true, weekUsd: 0 }, sessionsError: null },
  metrics: { records: [{ repo: 'sample', today: null, week: { ...METRIC_TOTALS, cards: 0 } }], cards: [] },
};
// What each panel must say in each of its three states. Cost's per-card table reads as its cells run together: a
// card's Today then its 7 days ('$0.00$6.25').
export const SAYS = {
  machine: { title: 'Projects & Foremen', count: '1', data: ['sample', 'Running', 'Cards at once2/3', 'Landed today2', 'Cost today$4.25',
    'Rules: buildsP0, P1, P2, P3Follow-upsNeverarea:infra', 'Builderopus-5-5highReviewergpt-6.1-solmedium', 'Open its Board', 'Open its rules',
    'Foremen', 'Foreman of sample', 'A session holds the role', 'claimed 2 h 00 min ago', 'last woken 10 min ago', '1 waiting on it', 'Conveyor: sample: blocked: #13'],
  empty: 'No project on the build machine', failed: 'The Board could not read the projects' },
  board: { title: 'Held and queued issues', count: '', data: ['This project', 'Running', 'Pause after current', 'Stop now and requeue 2 cards', 'Claude weekly limit used', '44%',
    'Up Next, Build Order', 'Held Back', 'Split the PROD stack', 'Held by you', 'Next up', 'Next in queue', 'Follow-up', 'Later', 'Retried', 'Infra thing', 'Skipped by a rule: area:infra'],
  empty: 'Nothing to steer here', failed: 'The Board could not read the Board panel' },
  rules: { title: 'Rules', count: '', data: ['The Board saves a rule when you change it.','Rules',
    'Queue & intake', 'Models & AI', 'Belt & lanes', 'Testing & checks', 'Landing & push', 'Spend & limits', 'Automation & Foreman', 'Issue filtering', 'Build issues', 'which issues Conveyor may pick', 'P0', 'P1', 'P2', 'P3', 'Follow-ups',
    'Turning P2 off would skip 2 of the 3 queued issues. Turning Follow-ups off would skip 1 of the 3 queued issues.',
    'Never build', 'labels Conveyor skips', 'area:infra', 'Cards at once', 'cards on the belt at once, in any step; a card that lands or pushes does not count', 'the default', 'Pause at the weekly Claude limit', 'Conveyor starts no new card when your weekly Claude use reaches this percent.', 'Off', '90%', '95%', '98%', 'Used44%',
    'Builder', 'Builds the card and fixes findings.', 'Reviewer', 'Reviews each round of changes.',
    'Queue Forecast', 'Ready to build', 'Waiting on another card', 'Held', 'Skipped by rules', 'Next up', '#21', 'Later', 'Last', 'Second half', 'waits on #20', 'ready',
    'Forecast for the queue: about $2.85.', 'Skipped', 'Infra thing', 'Conveyor never builds area:infra'],
  empty: 'No rules to show', failed: 'The Board could not read the rules' },
  needs: { title: 'Needs you', count: '3', data: ['Button copy', 'Staff see a new button.', 'Waiting for your yes', 'Broken build', 'tests failed twice', 'Blocked', 'Ship it?', 'Start the Foreman on this card', 'Why it blocked', 'Retry starts the card again with the same instructions.'], empty: 'Nothing needs you', failed: 'The Board could not read Needs you' },
  belt: { title: 'On the belt', count: '2 of 3', data: ['Rebuild the dashboard', '↳ #58', 'Review 2 of 3', '⏱ 5 min', 'Latest pick here: 11:20 AM', 'overall 40 min', 'gpt-x', '$1.25412ktokens', 'Plugin thing', 'Building', 'no reading yet',
    'Build', 'Fix', 'Test', 'Land'], empty: 'The belt is empty', failed: 'The Board could not read the belt' },
  belt3d: { title: 'Belt 3D', count: '', data: ['Running3', 'Build1', 'Review1', 'Test1', 'Stuck2', 'Waiting1', 'Held1', 'Queued2', 'Just landed2', '#63', 'Rebuild the dashboard', 'Review 2 · 5 min',
    'Test 142/205', 'Stuck at Test', 'tests failed twice', 'Waiting for your yes', 'Visible change: Staff see a new button.', 'Next up', 'next up', 'Second half', 'waits on #20, queued',
    'Split the PROD stack', 'held on the Board', 'Landed one', 'Landed 1 h 00 min ago'],
    empty: 'The floor is empty', failed: 'The Board could not read Belt 3D' },
  tests: { title: 'Tests', count: '', data: ['Timed Files', 'conveyor/tests/merge.test.sh', 'Slower than usual',
    'Pack Test Settings & Survey', 'Slow on purpose', 'conveyor/tests/e2e.test.sh · runs the whole loop'],
    empty: 'No tests to show', failed: 'The Board could not read the tests' },
  // With no run going the tab opens on the Scoreboard (#1177), which reads the runs when it is shown.
  bench: { title: 'Benchmarks', count: '', data: ['Scoreboard', 'Plan a Run','This page answers: Which way of building a change resolves the most real issues', 'Reading the runs…'],
    empty: 'No benchmarks to show', failed: 'The Board could not read the benchmarks' },
  landed: { title: 'Landed Today', count: '2', data: ['Landed one', '2 reviews', 'started 10:30 AM', '30 min overall', 'landed 11:00 AM', '$2.50', 'Landed and pushed', 'follow-ups #31', 'Before deploy · Rollout action', 'Run migration 0004', 'Without it', 'the new column is missing', 'db/0004.sql:1', 'Fixed before', 'Already fixed', '2 cards, $3.00 at list prices'], empty: 'No card landed today', failed: 'The Board could not read the landed cards' },
  release: { title: 'Release', count: '', data: ['sample', 'Current tag: v1.2.0', '2 commits since v1.2.0', 'Notes missing', '1.3.0.md in the state folder: missing: Draft notes writes it',
    'Draft notes', 'Show 2 changes'], empty: 'No project releases with Conveyor.', failed: 'The Board could not read the release state' },
  declined: { title: 'Declined Findings', count: '1', data: ['#63', 'P1', 'sample · b.txt:2', 'no mark here', 'declined by the judge', '30 min ago', 'Why it was declined', 'its proof needs a stub built to misbehave', 'Build this finding (costs a build)',
    'Dismiss (do not build)', 'Dismiss all shown (1)', 'Show every line'], empty: 'No declined finding', failed: 'The Board could not read the declined findings' },
  health: { title: 'Health Status', count: '', data: ['buildhost', 'Reachable', 'Conveyor', 'Running', 'Last push', 'All pushed', 'checks fine', 'Claude limit', 'noreply-a@example.com', 'cards of sample: build and fix', 'cards of sample: reviews', '7d: 44%'], empty: 'No health reading yet', failed: 'The Board could not read Health' },
  lanes: { title: 'Lanes', count: '', data: ['Fast lane', 'Not committed', '1 file changed, not committed', 'Branch:fix-123-fast', 'Landing: on the belt', 'Review1 of 3', 'Research lane', 'Working: Compare OCR vendors, last activity 1 min ago', 'Branch:research-notes', 'codex'], empty: 'No lanes set up', failed: 'The Board could not read the lanes' },
  cost: { title: 'Cost & Judge Replay', count: '', data: ['$4.25', 'Cost of cards today', '$14.00', 'Cost of cards, last 7 days', '$1.00', 'Landed in the last 7 days (by review count)3After 1 review1After 2 reviews', 'Per card, last 7 days', 'Landed days ago', '$0.00$6.25', 'Broken build', 'Blocked', '$0.75$3.50','Every session on board-01 today: $12.50', 'Limit week: $80.00'], empty: 'No spend in the last 7 days', failed: 'The Board could not read Cost' },
  metrics: { title: 'Metrics & Projections', count: '', data: ['Lead time (opened to landed)', 'Median1 h 58 min90th2 h 21 min', 'Passed first review', '66.7%', 'Findings per card', 'Block rate', 'Block rate50% 1timeout1visible change',
    'Per landed card', 'Cost$4.50Tokens2.3M', 'claude-sonnet-5-5Cost$3.00Tokens1.5M', 'Waiting on the owner', 'Of the most, on average43.8% At most4','Load at most4.5Disk free at least0 GBMemory used at most12 GB', '1pushed', '1failed', '9cards ended7landed2blocked',
    'Landed one', 'Lead1 h 36 min', 'Waiting for room1 min', 'waited oncap2 minDepends on1 min', 'main broken by c4-6', 'Diff2filesAdded+30Removed−4','Weekly limit2 pts', 'Findings2P11P2', 'Old record', 'Lead—', 'Diff—', 'blocked: timeout',
    'Landed, today / 7 days', 'Card picked to landed (median)','Passed first review', 'Cost per landed card', 'All numbers', 'Recent cards',
    'buildTime10 minTokens1.0MCost$2.00Modelclaude-sonnet-5-5EffortmediumModel replies12API7 minTool calls5Bash2Edit1refusedCache hits97% Ranclaude-opus-5-5',
    'reviewchanges askedTime5 minTokens500kCost$1.00Modelgpt-6.1-solFindings2P11P2', 'Tests passed9 of 12 1failed2skippedFiles3'],empty: 'Nothing measured in the last 7 days', failed: 'The Board could not read Metrics' },
};

// ---- lookups more than one file's cases use ----
// index.html's top nav button of destination d (ct-shell-rules.js DESTS): live (Live Floor, app.js tab overview), belt3d (3D View).
export const navBtn = (w, d) => w.document.getElementById(`nav-${d}`);

// The Board: the loop steered from the page, one POST control a change.
export const board = (w) => panel(w, 'board');
// The Board part's other two panels: Loop (the bar: state, Pause, Stop now, the weekly limit, today) and Push landed
// and full test suite (the two actions and the check runs).
export const loopP = (w) => panel(w, 'board-loop');
export const pushP = (w) => panel(w, 'board-push');
export const bcard = (w, n) => board(w).querySelector(`.bcard[data-issue="${n}"]`);
export const column = (w, k) => board(w).querySelector(`.board-col[data-col="${k}"]`);
export const inCol = (w, k) => Array.from(column(w, k).querySelectorAll('.bcard'), (c) => Number(c.dataset.issue));
export const act = (el, a) => el.querySelector(`[data-act="${a}"]`);
// The pages that one click on button opens, each as window.open's arguments: jsdom itself opens none.
export function openedBy(w, button) {
  const was = w.open, opened = [];
  w.open = (...args) => { opened.push(args); return null; };
  try { button.click(); } finally { w.open = was; }
  return opened;
}
// The setup's Step 0 (Starting preset or project, parts/rules-setup.js): Back from the step shown up to Step 0, the
// starter card of `from` pressed ('' Factory defaults, 'preset:<id>' a preset, else a project's name), then Next to
// the first step. Step 0 sends nothing.
export function startFrom(w, from) {
  const box = w.document.getElementById('onboard'), at = () => box.querySelector('.onboard-start-step[aria-current="step"]');
  for (let i = 0; i < 9 && !at(); i += 1) act(box, 'onboard-back').click();
  assert.ok(at(), 'Back reaches Step 0');
  const card = act(box, from === '' ? 'onboard-start-default' : from.startsWith('preset:') ? `onboard-start-preset-${from.slice(7)}` : `onboard-start-project-${from}`);
  assert.ok(card, `Step 0 has a card for ${from || 'Factory defaults'}`);
  card.click();
  act(box, 'onboard-next').click();
}
export const note = (w) => board(w).querySelector('.board-note').textContent;
// The host's answer to a control action: the control record as it now stands, and when the page's host had it
// (X-Answered-At, whole seconds; `at` null for an answer with no time).
export const record = (over, at = T0) => ({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ ...CONTROL, ...over })),
  headers: { get: (k) => (k.toLowerCase() === 'x-answered-at' && at !== null ? String(Math.ceil(at / 1000)) : null) } });
export function dragTo(w, from, to) {
  from.dispatchEvent(new w.Event('dragstart', { bubbles: true }));
  const over = new w.Event('dragover', { bubbles: true, cancelable: true });
  to.dispatchEvent(over);
  to.dispatchEvent(new w.Event('drop', { bubbles: true, cancelable: true }));
  from.dispatchEvent(new w.Event('dragend', { bubbles: true }));
  return over.defaultPrevented;
}
// The Board shows every open issue.
export const OPEN = {
  count: 9, split: { queued: 3, you: 1, labelOrRule: 3, belt: 2 },
  held: [
    { repo: 'sample', issue: 76, title: 'Split the PROD stack', url: `${P}/76`, priority: 'P2', labels: [], reasons: [{ kind: 'you' }] },
    { repo: 'sample', issue: 40, title: 'Backlog thing', url: `${P}/40`, priority: 'P3', labels: ['backlog'], reasons: [{ kind: 'label', label: 'backlog' }] },
    { repo: 'sample', issue: 41, title: 'Two labels', url: `${P}/41`, priority: 'P1', labels: ['backlog', 'ux-change'], reasons: [{ kind: 'label', label: 'backlog' }, { kind: 'label', label: 'ux-change' }] },
    { repo: 'sample', issue: 42, title: 'Prism integrity', url: `${P}/42`, priority: 'P1', labels: ['area:prism', 'verification-integrity'], reasons: [{ kind: 'standing', rule: 'area:prism verification-integrity issues are never built by the loop' }] },
  ],
};
export const withOpen = (over = {}) => { const d = full(); d.panels.board.data.open = { ...clone(OPEN), ...over }; return d; };

// The Rules part: the Rules panel and Model prices on the Rules tab, Queue forecast and All open issues on Overview.
export const rulesP = (w) => panel(w, 'rules');
// Every panel drawn from the Rules part, in its order (null for one on another tab than the one in view).
export const rulesAll = (w) => family('rules').map((id) => panel(w, id));
export const ruled = (w) => rulesP(w).querySelectorAll('.rules-side')[0];
// Queue forecast and All open issues start collapsed: their accessors open them first (expand), as a collapsed panel is
// not drawn.
export const produced = (w) => expand(w, 'rules-produce').querySelector('.rules-side');
export const figure = (w, k) => produced(w).querySelector(`[data-figure="${k}"] .rules-big`).textContent;
export const nextUp = (w) => Array.from(produced(w).querySelectorAll('.rules-next'), (x) => [Number(x.dataset.issue), x.querySelector('.rules-marks').textContent]);
export const issuesP = (w) => expand(w, 'rules-issues').querySelector('.rules-issues');
export const pricesP = (w) => panel(w, 'rules-prices').querySelector('.rules-prices');
// The rules under each part heading among el's children, in order: [[heading text, [data-rule, ...]], ...]. A heading
// (a child that matches head) starts a part; each .rules-row after it is in that part. A row before any heading throws.
export const rulesByPart = (el, head) => Array.from(el.children).reduce((out, c) => {
  if (c.matches(head)) out.push([c.textContent, []]);
  else if (c.matches('.rules-row')) {
    if (!out.length) throw new Error(`the row ${c.dataset.rule} comes before any heading ${head}`);
    out[out.length - 1][1].push(c.dataset.rule);
  }
  return out;
}, []);

// A long list: the first five, then "Show 5 more" and "Show all (N)".
// The lines of the output box in el, each a row (output() in parts/app-text.js draws no raw text block), joined as
// Copy the raw text gives them (each row's data-line: a label row draws its label apart from its value); '' when el has no rows.
export const outText = (el) => Array.from(el.querySelectorAll('ol.output-rows > li.output-line'), (x) => x.dataset.line).join('\n');
export const moreOf = (el) => el.querySelector('.show-more');
export const moreText = (el) => (moreOf(el) && !moreOf(el).hidden ? Array.from(moreOf(el).querySelectorAll('button'), (b) => b.textContent) : []);

// The head line's tiles.
export const tiles = (w) => Array.from(w.document.querySelectorAll('#stats > .stat'));
export const tile = (w, k) => $(w, `#stats > .stat[data-stat="${k}"]`);
export const fig = (w, k) => tile(w, k).querySelector('.stat-fig').textContent.replace(/\s+/g, ' ').trim();
export const shownTiles = (w) => tiles(w).filter((t) => !t.hidden).map((t) => t.dataset.stat);

// The Tests page's actions (#521; dashboard-view.ct2-tests-actions and ct2-tests-autofile): TA.snap() is full() with the Tests
// model in force (claude-sonnet-5-5, medium), the host's CLIs, a flaky case of merge.test.sh as the runner names it (issue #490), the test
// rules (one rule, off by the switch; the last run matched merge.test.sh, stopped by the switch, and x.test.mjs; two
// log lines), the actions given (TA.rec(): a judge of merge.test.sh, running for 100 s, with its text so far) and the
// engine's limits of a debug run (3 debuggers of 2700 s each, 3 test actions at once).
export const TA = (() => {
  const MERGE = 'conveyor/tests/merge.test.sh', X = '.claude/scripts/__tests__/x.test.mjs', ID1 = '0123456789ab', ID2 = 'abcdef012345';
  const MODEL = { cli: 'claude', model: 'claude-sonnet-5-5', effort: 'medium' };
  const RULES = { on: false, perDay: 3, maxOpen: 5, quietDays: 14, burst: true,
    list: [{ name: 'over usual', on: true, measure: 'usual', limit: 1, runs: 3, minRuns: 3 }],
    last: { time: iso(T0), on: false, burst: null, matches: [
      { rule: 'over usual', measure: 'usual', limit: 1, file: MERGE, values: { cpu: [11, 11.5, 12], usual: 6 }, cards: ['c1-1'], result: 'stopped', guard: 'off', why: 'the switch is off' },
      { rule: 'over usual', measure: 'usual', limit: 1, file: X, values: { cpu: [9, 9, 9], usual: 4 }, cards: ['c1-1'], result: 'would file' }] },
    log: [{ time: iso(T0 - 3600000), event: 'filed', rule: 'over usual', measure: 'usual', file: MERGE, values: {}, cards: [], issue: 480 },
      { time: iso(T0 - 7200000), event: 'stopped', rule: 'over usual', measure: 'usual', file: X, values: {}, cards: [], guard: 'perDay', why: '3 issues filed today' }] };
  const NO_RULES = { on: false, perDay: 3, maxOpen: 5, quietDays: 14, burst: true, list: [], last: null, log: [] };
  const rec = (o = {}) => ({ id: ID1, action: 'judge', file: MERGE, project: 'sample', start: iso(Date.now() - 100000), end: null, state: 'running',
    cli: 'claude', model: 'claude-sonnet-5-5', effort: 'medium', limit: 900, verdict: null, text: 'first words\n', textCut: false, ...o });
  function snap({ model = MODEL, acts = [], rules = RULES, at = T0 } = {}) {
    const d = full(at), t = d.panels.tests.data;
    t.tests.rules = clone(rules);
    t.testActions = { limit: 900, actions: clone(acts), debug: { max: 3, limit: 2700, places: 3 } };
    t.control = model ? { tests: model } : {};
    t.clis = { claude: { models: ['claude-sonnet-5-5', 'claude-opus-5-5'], efforts: ['low', 'medium', 'high'] }, codex: { models: ['gpt-6.1-sol'], efforts: ['high'] } };
    // The engine's runner names the case as its own; the snapshot's files name merge.test.sh, which defines it, too.
    t.flaky = [{ case: 'conveyor/conveyor.test.sh: mergeclean', count: 2, issue: 490, files: ['conveyor/conveyor.test.sh', MERGE], off: true }];
    return d;
  }
  const tp = (w) => panel(w, 'tests'), sp = (w) => panel(w, 'tests-settings');  // the Tests panel; Test settings (#1088)
  const rowOf = (w, f) => Array.from(tp(w).querySelectorAll('.tests-row')).find((r) => r.dataset.file === f);
  const opened = (w, f) => Array.from(tp(w).querySelectorAll('.tests-open')).find((r) => r.dataset.file === f);
  const results = (w) => tp(w).querySelector('.tests-results');
  return { MERGE, X, ID1, ID2, RULES, NO_RULES, rec, snap, tp, sp, rowOf, opened,
    open: (w, f) => { if (!opened(w, f)) act(rowOf(w, f), 'open').click(); return opened(w, f); },
    type: (el, v) => { el.value = v; el.dispatchEvent(new el.ownerDocument.defaultView.Event('input')); },
    pick: (el, v) => { el.value = v; el.dispatchEvent(new el.ownerDocument.defaultView.Event('change')); },
    said: (w) => tp(w).querySelector('.tests-note').textContent,
    setSaid: (w) => sp(w).querySelector('.tests-note').textContent,
    auto: (w) => sp(w).querySelector('.tests-auto'),
    model: (w) => sp(w).querySelector('.tests-actions'),
    results,
    resultRow: (w, id) => Array.from(results(w).querySelectorAll('.tests-result-row')).find((r) => r.dataset.id === id),
    reply: (text) => ({ ok: true, status: 200, text: () => Promise.resolve(text) }) };
})();

// The Benchmarks tab (#1177; the dashboard-view.ct2-bench files): what GET bench gives, in three sets.
// BH.study(): the mockup's Sample view, a 50-task study of 7 arms in one run (STUDY), resolving 37, 35, 31, 30, 29, 25
// and 22 of the 50 (task i resolved by an arm when i is under its count), with each result's grade, measures and a
// Conveyor arm's steps; the Conveyor arm's older versions v1.4.0 to v1.8.0 each in a run of its own (v1.8.0 resolves
// tasks 0 to 33 and 37, so 34, 35 and 36 flip to resolved on v1.9.0 and 37 flips back); an archived run; the drift watch
// (Minutes waited moved, better: every card of each group waited); and the set's 500 tasks in their pinned order (order), the study's first.
// BH.live(): the study with a run of the same 7 arms going (LIVE): 10 tasks finished, the 11th done by 3 arms, the 4th
// on it. BH.few(): the mockup's "Your data now", the 2 runs of 1 task the build machine had, from before the grade's
// report was kept (no class, tests, measures or reference fix). BH.open(w, set) boots the tab with the set served.
export const BH = (() => {
  const E = (c) => c.repeat(40), H = 3600000, D = 24 * H, SET = { dataset: 'princeton-nlp/SWE-bench_Verified', revision: 'c104f840cc67f8b6eec6f759ebc8b2693d585d4a', seed: 'conveyor' };
  const REPOS = [['django', 'django', 231], ['sympy', 'sympy', 75], ['sphinx-doc', 'sphinx', 44], ['matplotlib', 'matplotlib', 34], ['scikit-learn', 'scikit-learn', 32], ['astropy', 'astropy', 22],
    ['pydata', 'xarray', 22], ['pytest-dev', 'pytest', 19], ['pylint-dev', 'pylint', 10], ['psf', 'requests', 8], ['mwaskom', 'seaborn', 2], ['pallets', 'flask', 1]];
  const ALL = REPOS.flatMap(([o, r, c]) => Array.from({ length: c }, (_, j) => `${o}__${r}-${10000 + j}`));
  // The pinned order: every tenth task of the set first (50 tasks across the repositories), then the rest.
  const ORDER = ALL.filter((_, i) => i % 10 === 0).concat(ALL.filter((_, i) => i % 10 !== 0)), TASKS = ORDER.slice(0, 50);
  const TITLE = 'Missing call make_hashable on through_fields in ManyToManyRel';
  // Each arm: name, label, kind, resolved of the 50, dollars, minutes, tokens and sessions a task, same twice.
  const ARMS = [['conveyor', 'Conveyor', 'conveyor', 37, 1.92, 21, 410000, 4, 0.9], ['conveyor-codex-claude', 'Conveyor, Codex builds', 'conveyor', 35, 1.38, 18, 360000, 4, 0.88],
    ['solo-review', 'Claude, then a review', 'agent', 31, 0.61, 6, 95000, 2, 0.8], ['codex-sol', 'Codex alone', 'agent', 30, 0.44, 5, 120000, 1, 0.78],
    ['superpowers', 'Claude + Superpowers', 'agent', 29, 0.93, 9, 160000, 1, 0.74], ['solo', 'Claude alone', 'agent', 25, 0.31, 3, 48000, 1, 0.76], ['caveman', 'Claude + Caveman', 'agent', 22, 0.27, 3, 31000, 2, 0.7]];
  const col = ([arm, label, kind], v = 'v1.9.0') => ({ arm, key: kind === 'conveyor' ? `${arm}-${E(v[3])}` : arm, label, kind, engine: kind === 'conveyor' ? E(v[3]) : null, version: kind === 'conveyor' ? v : null, model: null });
  // A Conveyor arm's card: resolved, or lost at blocked, build, test step, fix round or review (task i % 5).
  const LOSS = ['blocked', 'build', 'test', 'fix', 'review'];
  const STEPS = { yes: ['build', 'review:NO-GO', 'fix', 'review:GO', 'test', 'landed'], blocked: ['build', 'review:NO-GO', 'fix', 'review:NO-GO', 'blocked'], build: ['build'],
    test: ['build', 'review:GO', 'test:fail', 'fix', 'test', 'landed'], fix: ['build', 'review:NO-GO', 'fix', 'review:GO', 'test', 'landed'], review: ['build', 'review:GO', 'test', 'landed'] };
  function steps(kind, t0) {
    return STEPS[kind].map((x, j) => { const [step, result = 'ok'] = x.split(':');
      return { step, result, time: iso(t0 + (11 + 2 * j) * 60000), tokens: step === 'build' ? { claude: 0, codex: 300000 } : { claude: 20000, codex: 0 },
        ...(step === 'review' && result === 'NO-GO' ? { tail: '[P1] reverse_related.py:310 through_fields is not made hashable' } : {}), ...(step === 'blocked' ? { reason: 'review: the second review found the same defect' } : {}) }; });
  }
  const KINDS = ['broke', 'partial', 'nofix', 'nopatch'];
  const TESTS = { resolved: [2, 0, 40, 0], broke: [2, 0, 38, 2], partial: [1, 1, 40, 0], nofix: [0, 2, 40, 0] };
  function cell(a, i, yes, t0) {
    const [arm, , kind, , usd, min, tok, ses] = a, fired = !(arm === 'caveman' && !yes && i % 7 === 0), loss = kind === 'conveyor' && !yes ? LOSS[i % 5] : null;
    const cls = yes ? 'resolved' : !fired || loss === 'blocked' ? 'nopatch' : KINDS[i % 4], t = TESTS[cls], st = kind === 'conveyor' ? steps(yes ? 'yes' : loss, t0) : [];
    const measures = cls === 'nopatch' ? null : yes ? { files: 2, codeAdded: 9, codeRemoved: 3, testAdded: kind === 'conveyor' ? 14 : 0, size: 1.3, strays: i % 5 === 4, lintClean: true, provesFix: kind === 'conveyor', clean: i % 5 !== 4 }
      : { files: 1, codeAdded: 5, codeRemoved: 1, testAdded: 0, size: 0.8, strays: false, lintClean: true, provesFix: false, clean: false };
    return { arm, result: yes ? 'resolved' : 'unresolved', reused: false, state: 'finished', resolved: yes, fired, why: fired ? null : 'it did not fire: its output shows no use of its method', ended: null,
      timedOut: arm === 'superpowers' && (i === 45 || i === 47), sessions: ses, tokens: tok, minutes: min, cost: { usd, state: kind === 'conveyor' ? 'known' : 'estimate' },
      findingsFixed: kind === 'conveyor' ? st.filter((s, j) => s.result === 'NO-GO' && st[j + 1] && st[j + 1].step === 'fix').length : null, fixRounds: kind === 'conveyor' ? st.filter((s) => s.step === 'fix').length : null,
      steps: st, patch: [{ path: 'pkg/models.py', added: 9, removed: 3 }].concat(kind === 'conveyor' ? [{ path: 'tests/test_models.py', added: 14, removed: 0 }] : []), class: cls,
      tests: t ? { failToPass: { passed: t[0], failed: t[1], failedTests: [] }, passToPass: { passed: t[2], failed: t[3], failedTests: [] } } : null,
      ref: { code: { files: 1, added: 7, removed: 3 }, test: { files: 1, added: 12, removed: 0 } }, measures };
  }
  // A run of arms (each [arm, its resolved test, its version]) on the tasks given, its history line and its tasks.
  function runOf(id, started, arms, ids, more = {}) {
    const lines = arms.map(([a, yes, v]) => ({ a, c: col(a, v), cells: ids.map((t, i) => cell(a, i, yes(i), started + i * H / 2)) }));
    const cols = lines.map(({ c, cells }) => ({ ...c, done: ids.length, resolved: cells.filter((x) => x.resolved).length, notRun: 0, sessions: cells.reduce((s, x) => s + x.sessions, 0),
      tokens: cells.reduce((s, x) => s + x.tokens, 0), minutes: cells.reduce((s, x) => s + x.minutes, 0), classes: null, wall: 0,
      cost: { usd: Math.round(cells.reduce((s, x) => s + x.cost.usd, 0) * 100) / 100, state: x0(cells) } }));
    const line = { id, state: 'done', started: iso(started), ended: iso(started + 14 * H), n: ids.length, set: SET, arms: arms.map(([a]) => a[0]), current: null, cols, shared: {},
      cost: { usd: Math.round(cols.reduce((s, c) => s + c.cost.usd, 0) * 100) / 100, state: cols.some((c) => c.cost.state === 'estimate') ? 'estimate' : 'known' }, ...more };
    return { line, show: { run: line, tasks: ids.map((t, i) => ({ id: t, title: i === 0 ? TITLE : `Task ${i + 1} of the study`, cells: lines.map((l) => l.cells[i]) })), tail: [] } };
  }
  const x0 = (cells) => (cells.some((x) => x.cost.state === 'estimate') ? 'estimate' : 'known');
  const STUDY = 'r20261109T020000-7', OLDS = [['v1.8.0', 'r20261107T221000-5', 35], ['v1.7.0', 'r20261106T093000-4', 34], ['v1.6.0', 'r20261105T180000-3', 29], ['v1.5.0', 'r20261104T110000-2', 31], ['v1.4.0', 'r20261103T150000-1', 12]];
  const ARCHIVED = 'r20261102T120000-9', LIVE = 'r20261109T150000-8';
  function study() {
    const runs = [runOf(STUDY, T0 - 15 * H, ARMS.map((a) => [a, (i) => i < a[3]]), TASKS),
      ...OLDS.map(([v, id, k], j) => runOf(id, T0 - (2 + j) * D, [[ARMS[0], v === 'v1.8.0' ? (i) => i < 34 || i === 37 : (i) => i < k, v]], TASKS.slice(0, v === 'v1.4.0' ? 20 : 50))),
      runOf(ARCHIVED, T0 - 7 * D, [[ARMS[5], () => true]], TASKS.slice(0, 5), { archived: iso(T0 - 6 * D) })];
    const arms = ARMS.map(([name, label, kind, , usd, min, , ses], i) => ({ name, label, kind, state: i === 6 ? 'changed' : i === 4 ? 'expired' : 'ready', why: null, guard: kind === 'conveyor' ? 'conveyor' : /^codex/.test(name) ? null : 'agent',
      perTask: { usual: ses, worst: ses * 2, minutes: min, session: usd / ses }, key: kind === 'conveyor' ? null : name, keyPrefix: kind === 'conveyor' ? `${name}-` : null }));
    const keys = runs.flatMap((r) => r.line.cols.map((c) => ({ key: c.key, at: Array.from({ length: r.line.n }, (_, i) => i), live: Array.from({ length: r.line.n }, (_, i) => i), figures: { sameTwice: (ARMS.find((a) => a[0] === c.arm) || [])[8] ?? null } })));
    return { hist: { set: SET, limits: { cpus: 4, memory: '8g', taskTimeout: 3600 }, guard: { conveyor: false, agent: false }, arms, runs: runs.map((r) => r.line), keys, order: ORDER },
      shows: Object.fromEntries(runs.map((r) => [r.line.id, r.show])), live: null,
      versions: [{ name: 'main', commit: E('9') }, ...OLDS.map(([v]) => ({ name: v, commit: E(v[3]) })).reverse(), { name: 'v1.9.0', commit: E('9') }],
      drift: { before: { engine: E('8'), cards: 61, landed: 49, blocked: 6, tokens: 412000, minutes: 38, reviews: 1.9, fixes: 1.4, waits: 12, waited: 61, spread: { tokens: 120000, minutes: 20, reviews: 0.8, fixes: 1, waits: 8 } },
        after: { engine: E('9'), cards: 54, landed: 46, blocked: 4, tokens: 455000, minutes: 33, reviews: 1.6, fixes: 1.3, waits: 4, waited: 54, spread: { tokens: 120000, minutes: 20, reviews: 0.8, fixes: 1, waits: 8 } }, small: [] } };
  }
  // The study with a run of the 7 arms going on the next 50 tasks of the pinned order (LIVE_TASKS, which no result kept
  // covers: the run reuses none): tasks 0 to 9 finished, task 10 by the first 3 arms, the 4th (Codex alone) on it for 4
  // minutes, the rest waiting.
  const LIVE_TASKS = ORDER.slice(50, 100);
  function live() {
    const s = study(), r = runOf(LIVE, T0 - 2 * H, ARMS.map((a) => [a, (i) => i < a[3]]), LIVE_TASKS), active = { arm: 'codex-sol', task: LIVE_TASKS[10], phase: 'Running agent', since: iso(T0 - 2 * 60000), start: iso(T0 - 4 * 60000) };
    r.show.tasks.forEach((t, i) => t.cells.forEach((c, j) => { if (i < 10 || (i === 10 && j < 3)) return; Object.keys(c).forEach((k) => { if (!['arm', 'state'].includes(k)) delete c[k]; }); c.result = null; c.reused = false; c.state = i === 10 && j === 3 ? 'active' : 'waiting'; if (c.state === 'active') c.phase = 'Running agent'; }));
    const done = (j) => (j < 3 ? 11 : 10);
    const line = { ...r.line, state: 'running', ended: null, active, updated: iso(T0 - 60000), cost: { usd: 61.24, state: 'estimate' },
      cols: r.line.cols.map((c, j) => ({ ...c, done: done(j), resolved: r.show.tasks.slice(0, done(j)).filter((t) => t.cells[j].resolved === true).length })) };
    r.show.run = line;
    r.show.tail = [{ at: iso(T0 - 9 * 60000), arm: 'conveyor', task: LIVE_TASKS[10], event: 'Resolved' }, { at: iso(T0 - 6 * 60000), arm: 'solo-review', task: LIVE_TASKS[10], event: 'Unresolved' },
      { at: iso(T0 - 4 * 60000), arm: 'codex-sol', task: LIVE_TASKS[10], event: 'Running agent' }];
    s.hist.runs.unshift(line); s.shows[LIVE] = r.show;
    s.live = { id: LIVE, state: 'running', pid: 1, arms: ARMS.map((a) => a[0]), n: 350, done: 73, resolved: 60, current: LIVE_TASKS[10], seq: 4 };
    return s;
  }
  // The 2 runs of 1 task on the build machine, kept before the grade's report was: each arm resolved it.
  const FEW_TASK = 'django__django-14672', FEW1 = 'r20261108T195505-1961448', FEW2 = 'r20261108T153632-2395797';
  function oldCell(arm, tokens, minutes, sessions, cost, patch, conv, t0) {
    return { arm, result: 'resolved', reused: false, state: 'finished', resolved: true, fired: true, why: null, ended: null, timedOut: null, sessions, tokens, minutes, cost,
      findingsFixed: null, fixRounds: null, steps: conv ? steps('review', t0).slice(0, 2).concat(steps('review', t0).slice(3)) : [], patch, class: null, tests: null, ref: null, measures: null };
  }
  function few() {
    const fix = { path: 'django/db/models/fields/reverse_related.py', added: 1, removed: 1 }, test = { path: 'tests/model_fields/test_manytomanyfield.py', added: 7, removed: 0 }, t1 = T0 - 21 * H - 5 * 60000, t2 = T0 - 25 * H;
    const C1 = [['conveyor-codex-claude', 'Conveyor, Codex builds', 'conveyor', 81308, 3.2, 3, { usd: 0.5048, state: 'known' }, [fix, test], 'v1.7.0'], ['ponytail', 'Claude + Ponytail', 'agent', 64488, 0.9, 2, null, [fix]],
      ['solo-review', 'Claude, then a review', 'agent', 13201, 0.8, 2, null, [fix]], ['solo', 'Claude alone', 'agent', 1789, 0.5, 1, null, [fix]]];
    const C2 = [['conveyor', 'Conveyor', 'conveyor', 76876, 2.9, 3, { usd: 0.493, state: 'known' }, [fix, test], 'v1.7.0']];
    const lineOf = (id, started, mins, cs) => ({ id, state: 'done', started: iso(started), ended: iso(started + mins * 60000), n: 1, set: SET, arms: cs.map((c) => c[0]), current: null, shared: {}, cost: null,
      cols: cs.map(([arm, label, kind, tokens, minutes, sessions, cost, , v]) => ({ arm, key: kind === 'conveyor' ? `${arm}-${E('7')}` : arm, label, kind, engine: kind === 'conveyor' ? E('7') : null, version: v || null, model: null,
        done: 1, resolved: 1, notRun: 0, sessions, tokens, minutes, classes: null, cost, wall: minutes })) });
    const showOf = (line, cs, t0) => ({ run: line, tasks: [{ id: FEW_TASK, title: TITLE, cells: cs.map(([arm, , kind, tokens, minutes, sessions, cost, patch]) => oldCell(arm, tokens, minutes, sessions, cost, patch, kind === 'conveyor', t0)) }], tail: [] });
    const l1 = lineOf(FEW1, t1, 9, C1), l2 = lineOf(FEW2, t2, 6, C2);
    const names = ['conveyor', 'conveyor-codex-claude', 'solo-review', 'solo', 'ponytail', 'codex-sol', 'superpowers', 'caveman', 'chisle', 'gstack', 'aider', 'opencode-kimi', 'codex-review', 'solo-sonnet', 'superpowers-codex'];
    const arms = names.map((name, i) => ({ name, label: name, kind: i < 2 ? 'conveyor' : 'agent', state: i < 4 ? 'ready' : i === 4 ? 'expired' : 'unchecked', why: null, guard: i < 2 ? 'conveyor' : 'agent',
      perTask: { usual: i < 2 ? 4 : 1, worst: i < 2 ? 8 : 1, minutes: i < 2 ? 21 : 3, session: i < 2 ? 0.48 : 0.31 }, key: i < 2 ? null : name, keyPrefix: i < 2 ? `${name}-` : null }));
    return { hist: { set: SET, limits: { cpus: 4, memory: '8g', taskTimeout: 3600 }, guard: { conveyor: false, agent: false }, arms, runs: [l1, l2],
      keys: [...l1.cols, ...l2.cols].map((c) => ({ key: c.key, at: [0], live: [0], figures: { sameTwice: null } })), order: [FEW_TASK, ...ORDER.slice(1)] },
    shows: { [FEW1]: showOf(l1, C1, t1), [FEW2]: showOf(l2, C2, t2) }, live: null, versions: [{ name: 'main', commit: E('9') }, { name: 'v1.7.0', commit: E('7') }], drift: null };
  }
  // The tab booted with a set served: GET bench gives its history, GET bench&run=<id> that run's tasks.
  function open(w, set) {
    w.benchBody = (url) => { const m = /&run=([^&]+)$/.exec(url); return m ? set.shows[decodeURIComponent(m[1])] || null : set.hist; };
    const d = full();
    Object.assign(d.panels.bench.data.bench, { live: set.live, versions: set.versions });
    d.panels.bench.data.drift = set.drift;
    deliver(w, d);
    return d;
  }
  const bp = (w) => panel(w, 'bench');
  const page = (w) => bp(w).querySelector('.bench-page');
  // Each heading of the page shown, in its order: the verdict's line, then each card's and each fold's.
  const heads = (w) => Array.from(page(w).querySelectorAll('.bench-vk, .bench-h, details > summary'), (x) => x.textContent);
  const pages = (w) => Array.from(bp(w).querySelectorAll('.bench-pnav button'), (b) => [b.textContent, b.getAttribute('aria-selected')]);
  const go = (w, p) => act(bp(w), `page-${p}`).click();
  return { ARMS, TASKS, ORDER, STUDY, OLDS, ARCHIVED, LIVE, LIVE_TASKS, FEW_TASK, FEW1, FEW2, TITLE, study, live, few, open, bp, page, heads, pages, go, reply: TA.reply };
})();
