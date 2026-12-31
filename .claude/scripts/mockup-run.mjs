// SPDX-License-Identifier: Apache-2.0
// mockup-run.mjs items|html [<label>...]: the child process of mockup-diff.mjs's ran() (items) and drawn() (html). It reads a mockup's HTML on stdin, runs its scripts in
// jsdom with no resource loaded (no <script src>, style, frame or image is asked of disk or network), clicks each
// label in order (click(), the --mockup-click labels), and prints as JSON, once it loaded and drew its next frame:
// with items, the mockup's items() after the last click; with html, a list of views {clicks, html}, the drawn document
// (bare()) once it loaded and after each click, or with no labels the views walk() opens. A click click() refuses exits CLICK_EXIT with its message on stderr. A stored mockup is untrusted HTML: ran() starts
// this file under node's permission model (no file write, no child process, no worker, reads of this file, the
// code it imports and the folders of jsdom and its dependencies alone, and a SIGKILL at the timeout) with an empty environment, so its code reaches no other file.
// Node's permission model leaves the network open, so this process connects to no host (noNet below). ran() also
// starts it with --disallow-code-generation-from-strings, so a mockup reaches none of node's realm (syntaxOnly below).
import net from 'node:net';
import vm from 'node:vm';
import { items, controls, jsdom, frame, click, CLICK_EXIT } from './mockup-diff.mjs';

// noNet: every socket connect of this process fails, before its name lookup, as a refused connection does. jsdom's
// XMLHttpRequest, WebSocket and EventSource, and any fetch, connect through net.Socket (http, https and tls do too).
// Bug: a mockup's script sent a request to its author's server from the machine that ran shots or mockup-diff.mjs.
net.Socket.prototype.connect = function noNet() {
  process.nextTick(() => this.destroy(new Error('mockup-run.mjs: a mockup connects to no host')));
  return this;
};

// syntaxOnly: node's realm makes no code from a string here, as jsdom's timers and other functions are of that realm,
// and `setTimeout.constructor('return process')()` gave a mockup node's process and so a UDP socket noNet does not
// block. jsdom checks an on... attribute's syntax with this realm's Function(body), so Function only compiles its last
// argument (the body) and throws its SyntaxError, and gives back no function to run.
globalThis.Function = new Proxy(Function, {
  apply(target, self, args) { vm.compileFunction(String(args.at(-1) ?? '')); },
});

const [mode, ...labels] = process.argv.slice(2);
if (!['items', 'html', 'views'].includes(mode)) {
  process.stderr.write(`mockup-run.mjs: unknown mode ${JSON.stringify(mode ?? '')}\n`, () => process.exit(2));
  await new Promise(() => {});
}
// bare(doc): the drawn document's HTML with no <script> element and no on... attribute, so a browser that shows it
// has no code of the mockup to run, whatever its own script switch does. It reads a copy: the live page keeps its
// code for the next click.
function bare(doc) {
  const root = doc.documentElement.cloneNode(true);
  for (const el of root.querySelectorAll('script')) el.remove();
  for (const el of [root, ...root.querySelectorAll('*')]) for (const a of [...el.attributes]) if (/^on/i.test(a.name)) el.removeAttribute(a.name);
  return (doc.doctype ? `<!DOCTYPE ${doc.doctype.name}>\n` : '') + root.outerHTML;
}

const chunks = [];
for await (const c of process.stdin) chunks.push(c);
const html = Buffer.concat(chunks).toString('utf8');
const { JSDOM, VirtualConsole } = jsdom();
const scriptErrors = [];
const recordErr = (err) => {
  const msg = String((err && err.message) || err || 'script error').replace(/\s+/g, ' ').trim();
  if (msg && !scriptErrors.includes(msg)) scriptErrors.push(msg);
};
// Stand-ins for browser observers and media queries that jsdom lacks, installed only where missing.
function stubDom(win) {
  if (typeof win.IntersectionObserver !== 'function') {
    win.IntersectionObserver = class IntersectionObserver {
      constructor() {}
      observe() {}
      unobserve() {}
      disconnect() {}
      takeRecords() { return []; }
    };
  }
  if (typeof win.ResizeObserver !== 'function') {
    win.ResizeObserver = class ResizeObserver {
      constructor() {}
      observe() {}
      unobserve() {}
      disconnect() {}
    };
  }
  if (typeof win.matchMedia !== 'function') {
    win.matchMedia = (media) => ({
      matches: false,
      media: String(media),
      onchange: null,
      addListener() {},
      removeListener() {},
      addEventListener() {},
      removeEventListener() {},
      dispatchEvent() { return false; },
    });
  }
}
function bareStatic() {
  const dom = new JSDOM(html, { virtualConsole: new VirtualConsole() });
  try { return bare(dom.window.document); } finally { dom.window.close(); }
}
// open(): a new window of the mockup, once it loaded and drew its next frame. An address of the .invalid name, never
// asked of the network: with none (about:blank) the page has an opaque origin, and a mockup that reads localStorage
// would throw there and draw nothing.
async function open() {
  const vc = new VirtualConsole();
  vc.on('jsdomError', (e) => { if (e?.type === 'unhandled-exception') recordErr(e); });
  const w = new JSDOM(html, {
    url: 'http://mockup.invalid/', runScripts: 'dangerously', pretendToBeVisual: true, virtualConsole: vc,
    beforeParse: stubDom,
  }).window;
  if (w.document.readyState !== 'complete') await new Promise((res) => w.addEventListener('load', res));
  // The draw's own promises and the next frame run before the mockup is read, as load() waits for a page.
  await frame(w);
  return w;
}

// The walk's limits: the views it keeps, and the buttons it tries, each in a new window, to unlock a locked stage.
const MOST_VIEWS = 12, MOST_TRIES = 40;
// A view control: a Plan stage button (data-stage), a tab, or a button in a single-selected aria-pressed picker group.
function isPicker(x) {
  if (x.kind !== 'button' || !x.el.hasAttribute('aria-pressed')) return false;
  const parent = x.el.parentElement;
  if (!parent) return false;
  const group = [...parent.children].filter((el) => el.tagName === 'BUTTON' && el.hasAttribute('aria-pressed'));
  return group.length >= 2 && group.filter((el) => el.getAttribute('aria-pressed') === 'true').length === 1;
}
const isView = (x) => x.stage || x.kind === 'tab' || isPicker(x);
// walk(w, views): with no labels, the views a click opens, added to views ({clicks, html}, a view whose HTML is
// already there left out). It clicks each enabled view control of window w, in page order, read again after each
// click, each text once. When a view control is still disabled (the approved Plan mockup locks stages 2 to 5 until a
// plan opens), it tries each other enabled button of the view once loaded, in page order, in a new window, and walks
// from the first whose click enables a view control that was disabled. A click click() refuses is left out. Bug: the
// default `conveyor.sh shots <mockup> <page>` pictured the first stage alone, so a stage only a click opens, as the
// Decisions and Mockup lab stages, had no picture.
async function walk(w, views) {
  const add = (win, clicks) => {
    const h = bare(win.document);
    if (views.length < MOST_VIEWS && !views.some((v) => v.html === h)) views.push({ clicks, html: h });
  };
  // A view's clicks are every click made in its window, in order, a click whose view was already there included: the
  // view of a later click may depend on it. Bug: each view named only the unlock and its own click, so a view drawn
  // after "1 Start plan" and "2 Decisions" was named by "Open example", "3 Mockup lab" alone.
  const stages = async (win, before) => {
    const done = new Set(), made = [...before];
    for (let next; (next = controls(win.document).find((x) => isView(x) && !x.off && !done.has(x.text)));) {
      done.add(next.text);
      try { await click(win, [next.text], 'the walk', 'the mockup'); } catch { continue; }
      made.push(next.text);
      add(win, [...made]);
    }
  };
  const locked = new Set(controls(w.document).filter((x) => isView(x) && x.off).map((x) => x.text));
  const tries = controls(w.document).filter((x) => x.kind === 'button' && !isView(x) && !x.off).map((x) => x.text);
  await stages(w, []);
  if (!locked.size) return;
  for (const t of tries.slice(0, MOST_TRIES)) {
    const u = await open();
    try { await click(u, [t], 'the walk', 'the mockup'); } catch { u.close(); continue; }
    if (controls(u.document).some((x) => isView(x) && !x.off && locked.has(x.text))) {
      add(u, [t]);
      await stages(u, [t]);
      return;
    }
    u.close();
  }
}

// A page switch can replace every tab. Visit the current page's tabs before switching pages.
async function filingViews(win, requested) {
  const views = new Set();
  const choices = () => controls(win.document).filter(x => !x.off && (isView(x) ||
    x.el.closest('nav, [role="navigation"], [role="tablist"]')));
  const selected = x => x.el.matches('.active, [aria-selected="true"], [aria-current="page"]');
  const groups = new Set(choices().map(x => x.el.closest('nav, [role="navigation"]')).filter(Boolean));
  const primary = groups.size > 1 ? [...groups][0] : null;
  const top = x => primary && primary.contains(x.el);
  const visit = async (target, label, path, required = false) => {
    const before = bare(target.document);
    try { await click(target, [label], '--view-click', 'the mockup'); }
    catch (error) {
      if (required || !error.message.startsWith('--view-click ')) throw error;
      return false;
    }
    if (before !== bare(target.document)) return true;
    if (required) throw new Error(`Click opens nothing: ${path}`);
    return false;
  };
  const tabs = async prefix => {
    for (const x of choices().filter(x => !top(x) && !selected(x))) {
      if (await visit(win, x.text, prefix + x.text)) views.add(prefix + x.text);
    }
  };
  const pages = choices().filter(x => top(x) && !selected(x));
  await tabs('');
  for (const x of pages) {
    if (!await visit(win, x.text, x.text)) continue;
    views.add(x.text);
    await tabs(x.text + ' > ');
  }
  if (views.size) views.add('initial');
  for (const path of requested) {
    if (path === 'initial') continue;
    const fresh = await open();
    try {
      for (const label of path.split(' > ')) await visit(fresh, label, path, true);
    } finally { fresh.close(); }
  }
  return [...views];
}

const fallback = mode === 'html' && !labels.length;
let finished = false;
const finishStatic = () => {
  if (finished) return;
  finished = true;
  const msg = scriptErrors[0].slice(0, 200);
  const out = JSON.stringify([{ clicks: [], html: bareStatic() }]);
  process.stderr.write(`mockup-run-script-error: ${msg}\n`, () => {
    process.stdout.write(`${out}\n`, () => process.exit(0));
  });
};
if (fallback) {
  process.on('uncaughtException', (e) => { recordErr(e); finishStatic(); });
  process.on('unhandledRejection', (e) => { recordErr(e); finishStatic(); });
}
const w = await open();
if (fallback && scriptErrors.length) {
  finishStatic();
  await new Promise(() => {});
}
const pages = mode === 'html' ? [{ clicks: [], html: bare(w.document) }] : [];
try {
  if (mode === 'views') pages.push(...await filingViews(w, labels));
  else for (const [n, label] of labels.entries()) {
    await click(w, [label], '--mockup-click', 'the mockup');
    if (mode === 'html') pages.push({ clicks: labels.slice(0, n + 1), html: bare(w.document) });
  }
} catch (e) {
  process.stderr.write(`${e.message}\n`, () => process.exit(CLICK_EXIT));
  await new Promise(() => {});
}
const loadErrCount = scriptErrors.length;
if (mode === 'html' && !labels.length) await walk(w, pages);
const out = JSON.stringify(mode === 'items' ? items(w.document) : pages);
if (fallback && scriptErrors.length > loadErrCount) {
  const msg = scriptErrors[loadErrCount].slice(0, 200);
  process.stderr.write(`mockup-run-walk-error: ${msg}\n`, () => process.stdout.write(`${out}\n`, () => process.exit(0)));
} else {
  // The exit waits for the write: a mockup's timers would keep the process up.
  process.stdout.write(`${out}\n`, () => process.exit(0));
}
