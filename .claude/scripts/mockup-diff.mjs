#!/usr/bin/env node
// SPDX-License-Identifier: Apache-2.0
// mockup-diff.mjs <mockup.html> <page.html>: the differences between an approved mockup and a Board page, read in
// jsdom with no browser. It loads both local files (each page's own scripts run, its local files only: a page asks
// nothing of the network) and prints, for each of the two in page order, the headings, the button and link labels,
// the tab names, the panel titles (<summary>) and the text of each chip; then each item that is in one page and not
// the other (`only in mockup: <kind> <text>`, `only in page: <kind> <text>`) and each item in both whose place in the
// page order differs (`order: <kind> <text>`). Exit 0 with no difference, 1 with any, 2 when a file cannot be read.
// Text in <script>, <style>, <template> and in an element with `hidden` or aria-hidden="true" is left out. jsdom has no
// layout: spacing, colours and wrapping are not compared.
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const { JSDOM, VirtualConsole, requestInterceptor } = createRequire(import.meta.url)('jsdom');

// The most a file may hold: the size a stored mockup may have, read from its one source, the line
// `MOCKUP_MAX=$((<n> * <n> ...))` (or `MOCKUP_MAX=<n>`) of conveyor/commands/mockup.sh.
export const MOCKUP_SH = fileURLToPath(new URL('../../conveyor/commands/mockup.sh', import.meta.url));
// limitOf(text): the byte limit the shell text sets. Any other shape of the line, or no line, is refused with an
// error that names the line.
export function limitOf(text) {
  const all = text.split('\n'), lines = all.filter((l) => l.startsWith('MOCKUP_MAX='));
  if (lines.length !== 1) throw new Error(`${MOCKUP_SH}: ${lines.length} lines set MOCKUP_MAX, not 1`);
  const m = /^MOCKUP_MAX=(?:\$\(\((\d+(?: \* \d+)*)\)\)|(\d+))$/.exec(lines[0]);
  if (!m) throw new Error(`${MOCKUP_SH}:${all.indexOf(lines[0]) + 1}: a MOCKUP_MAX line of an unknown shape: ${lines[0]}`);
  return (m[1] || m[2]).split(' * ').reduce((p, x) => p * Number(x), 1);
}
const LEFT_OUT = new Set(['SCRIPT', 'STYLE', 'TEMPLATE', 'NOSCRIPT']);

// A page's own files load; any other address (a CDN, a server) is not asked: its load fails as a 404 would.
const LOCAL_ONLY = { interceptors: [requestInterceptor((req) => (req.url.startsWith('file:') ? undefined : new Response('', { status: 404 })))] };

const flat = (s) => s.replace(/\s+/g, ' ').trim();
const shown = (el) => !(LEFT_OUT.has(el.tagName) || el.hasAttribute('hidden') || el.getAttribute('aria-hidden') === 'true');

// The text of a node with each left-out part taken out (textContent would keep them).
function textOf(node) {
  let s = '';
  for (const c of node.childNodes) {
    if (c.nodeType === 3) s += c.data;
    else if (c.nodeType === 1 && shown(c)) s += ` ${textOf(c)} `;
  }
  return s;
}

function kindOf(el) {
  const tag = el.tagName, role = el.getAttribute('role');
  if (role === 'tab') return 'tab';
  if (/^H[1-6]$/.test(tag) || role === 'heading') return 'heading';
  if (tag === 'BUTTON' || role === 'button' || (tag === 'INPUT' && /^(button|submit|reset)$/i.test(el.type))) return 'button';
  if (tag === 'A' && el.hasAttribute('href')) return 'link';
  if (tag === 'SUMMARY') return 'panel';
  if (el.classList.contains('chip')) return 'chip';
  return '';
}

// items(document): [{kind, text}] in page order, of the shown part of the body. An item with no text uses its
// aria-label; one with neither is left out.
export function items(doc) {
  const out = [];
  const walk = (el) => {
    if (!shown(el)) return;
    const kind = kindOf(el);
    if (kind) {
      const text = flat(el.tagName === 'INPUT' ? el.value : textOf(el)) || flat(el.getAttribute('aria-label') || '');
      if (text) out.push({ kind, text });
    }
    for (const c of el.children) walk(c);
  };
  if (doc.body) walk(doc.body);
  return out;
}

const key = (x) => `${x.kind} ${x.text}`;

// The positions of `b` that are not on a longest common subsequence of `a` and `b` (string lists).
function outOfOrder(a, b) {
  const n = a.length, m = b.length, w = m + 1, t = new Uint32Array((n + 1) * w);
  for (let i = n - 1; i >= 0; i -= 1) {
    for (let j = m - 1; j >= 0; j -= 1) t[i * w + j] = a[i] === b[j] ? t[(i + 1) * w + j + 1] + 1 : Math.max(t[(i + 1) * w + j], t[i * w + j + 1]);
  }
  const kept = new Set();
  for (let i = 0, j = 0; i < n && j < m;) {
    if (a[i] === b[j]) { kept.add(j); i += 1; j += 1; } else if (t[(i + 1) * w + j] >= t[i * w + j + 1]) i += 1; else j += 1;
  }
  return b.map((_, j) => j).filter((j) => !kept.has(j));
}

// compare(mockup, page): the difference lines. Items are matched by kind and text, the n-th of one with the n-th of
// the other; the matched items are then compared in page order, and those off the longest common order are named.
export function compare(mock, page) {
  const lines = [];
  const count = (list) => list.reduce((m, x) => m.set(key(x), (m.get(key(x)) || 0) + 1), new Map());
  const cm = count(mock), cp = count(page);
  const only = (list, theirs, side) => {
    const seen = new Map();
    const both = [];
    for (const x of list) {
      const k = key(x), n = (seen.get(k) || 0) + 1;
      seen.set(k, n);
      if (n > (theirs.get(k) || 0)) lines.push(`only in ${side}: ${k}`); else both.push(x);
    }
    return both;
  };
  const bm = only(mock, cp, 'mockup'), bp = only(page, cm, 'page');
  // One order over all kinds: a link moved ahead of a button changes neither the link list nor the button list.
  const a = bm.map(key), b = bp.map(key);
  for (const j of outOfOrder(a, b)) lines.push(`order: ${b[j]}`);
  return lines;
}

// load(file): the file's document once its scripts ran. Throws when the file is missing, not a file or too big.
export async function load(file) {
  const st = fs.statSync(file);
  if (!st.isFile()) throw new Error(`${file} is not a file`);
  const max = limitOf(fs.readFileSync(MOCKUP_SH, 'utf8'));
  if (st.size > max) throw new Error(`${file} is over ${max} bytes`);
  const html = fs.readFileSync(file, 'utf8');
  const dom = new JSDOM(html, {
    url: pathToFileURL(path.resolve(file)).href, runScripts: 'dangerously', resources: LOCAL_ONLY,
    pretendToBeVisual: true, virtualConsole: new VirtualConsole(),
  });
  const w = dom.window;
  // The load event waits for the scripts a page adds while it starts too (the Board's boot.js adds its parts and panels).
  if (w.document.readyState !== 'complete') await new Promise((res) => w.addEventListener('load', res));
  return dom;
}

// main(args): {code, out}; the command prints out and ends with code.
export async function main(args) {
  if (args.length !== 2) return { code: 2, out: 'usage: mockup-diff.mjs <mockup.html> <page.html>' };
  const lists = [];
  for (const file of args) {
    let dom;
    try { dom = await load(file); } catch (e) { return { code: 2, out: `mockup-diff: cannot read ${file}: ${e.message}` }; }
    try { lists.push(items(dom.window.document)); } finally { dom.window.close(); }
  }
  const [mock, page] = lists;
  const diff = compare(mock, page);
  const out = [`mockup ${args[0]}:`, ...mock.map((x) => `  ${key(x)}`), `page ${args[1]}:`, ...page.map((x) => `  ${key(x)}`), ...diff];
  return { code: diff.length ? 1 : 0, out: out.join('\n') };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const { code, out } = await main(process.argv.slice(2));
  (code === 2 ? process.stderr : process.stdout).write(`${out}\n`);
  process.exit(code);
}
