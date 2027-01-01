#!/usr/bin/env node
// SPDX-License-Identifier: Apache-2.0
// mockup-diff.mjs <mockup.html> <page.html>: the differences between an approved mockup and a Board page, read in
// jsdom with no browser. It runs the mockup's scripts in a locked-down child process (ran(): its HTML is not trusted,
// so the child reads no host file but its own code and jsdom's, writes none and loads none) and loads the page (its own scripts run, its
// local files only: it asks nothing of the network); it prints, for each of the two in page order, the headings, the
// button and link labels (a Plan stage button's number and name, with no caption: stageName()), the tab names, the
// panel titles (<summary>) and the text of each chip; then each item that
// is in one page and not the other (`only in mockup: <kind> <text>`, `only in page: <kind> <text>`) and each item in
// both whose place in the page order differs (`order: <kind> <text>`). When the mockup has a <script src>, a last line
// (UNLOADED) says that a control that file draws is not in the mockup's list.
// Exit 0 with no difference, 1 with any, 2 when a file cannot be read.
// The page argument may carry an address part, which the page reads as a browser would, to show one view
// (`index.html?tab=rules&group=models`); --data <snapshot.json> gives the page that snapshot as its data.js, and the page
// is read once it drew it; the snapshot's api object answers the page's GET reads of the Board's host (snapshotOf(),
// as {"api/plans": [<a plan>]} for the Plan page with one plan). For a mockup that draws the page in several states, one
// after another, the file is a JSON array of a snapshot for each state, in the mockup's order: the page's list is then
// that of the page with each snapshot in turn (snapshotsOf()), its --page-click labels clicked in each. With no --data, the page is read as it loads, with
// the local files it asks for: a data.js beside it too, which it then draws. The Board's page (one that loads app.js, boardPage()) is then refused with
// exit 2 (load(); inert() with --inert), as with no snapshot it draws whatever data.js lies beside it, or the
// data-load error in each panel shown with none: not data the card chose. With --data, the Board's page is refused with
// exit 2 when neither its address nor a --page-click names the view (noView()).
// --mockup-click <label> and --page-click <label> (each any number of times, after the two pages, as --data is) click
// in that page, in their order, the button, link or tab whose text is label, as the list prints it after the kind
// (a done Plan stage button also by its tick: "✓ Review plan"), once the page drew and each after the last click drew (click()): a view that a page opens on a click alone (the
// Plan page's stage 4) is then compared. A label that names no shown control, two, a disabled one or a link to
// another page exits 2.
// Text in <script>, <style>, <template> and in an element with `hidden` or aria-hidden="true" is left out. jsdom has no
// layout: spacing, colours and wrapping are not compared.
// mockup-diff.mjs --inert <mockup.html> <page.html>: the same report with both pages read inert (inert()): no script of
// either page runs and no file or address is loaded, local files included. When the mockup has a script or an event
// attribute (scripted()), a last line (UNRUN) says that a control its scripts draw is not in the mockup's list. It
// takes no --data, as a page reads its data only through its scripts: --inert with --data is refused with the
// command with no --inert.
// mockup-diff.mjs --frames <mockup.html>: the mockup's <pre> frames (a terminal view drawn as fixed-width text) as
// text, each under its heading and width line, each styled run kept as a mark `{<class>}...{/}` and what each class
// means listed first under `## Styles` (frames()); nothing, and exit 0, for a mockup with no <pre>.
// mockup-diff.mjs --frames --plain <mockup.html>: the same frames with no marks and no `## Styles` section.
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import { spawnSync } from 'node:child_process';
// The terminal-cell width rule Pulse counts with (frames()): it sets CONVEYOR_CELLS.
import '../../hooks/cells.js';

// jsdom, loaded at its first use, not on import: conveyor.sh shots imports the snapshot and address helpers too,
// from a plugin copy that may have no jsdom it can resolve. Bug: the import itself failed there on `Cannot find module`.
let lib = null;
export const jsdom = () => lib || (lib = createRequire(import.meta.url)('jsdom'));

// The most a file may hold: the size a stored mockup may have, read from the shared JSON file
// conveyor/lib/mockup-max.json (`{"bytes": <positive integer>}`).
export const MOCKUP_MAX_JSON = fileURLToPath(new URL('../../conveyor/lib/mockup-max.json', import.meta.url));
// limitOf(text): the positive safe integer byte limit from mockup-max.json text. Any missing/invalid shape throws.
export function limitOf(text) {
  let data;
  try {
    data = JSON.parse(text);
  } catch (e) {
    throw new Error(`${MOCKUP_MAX_JSON}: invalid JSON: ${e.message}`);
  }
  const keys = data && typeof data === 'object' && !Array.isArray(data) ? Object.keys(data) : null;
  if (!keys || keys.length !== 1 || keys[0] !== 'bytes' || !Number.isSafeInteger(data.bytes) || data.bytes <= 0) {
    throw new Error(`${MOCKUP_MAX_JSON}: expected JSON object {"bytes": <positive integer>}`);
  }
  return data.bytes;
}
const LEFT_OUT = new Set(['SCRIPT', 'STYLE', 'TEMPLATE', 'NOSCRIPT']);

// A page's own files load; any other address (a CDN, a server) is not asked: its load fails as a 404 would.
const localOnly = () => ({ interceptors: [jsdom().requestInterceptor((req) => (req.url.startsWith('file:') ? undefined : new Response('', { status: 404 })))] });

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

// The shown text pieces of a node, each its own text node's text, in page order, the empty ones left out.
const piecesOf = (node) => [...node.childNodes].flatMap((c) => (c.nodeType === 3 ? [flat(c.data)]
  : c.nodeType === 1 && shown(c) ? piecesOf(c) : [])).filter(Boolean);
// A Plan stage button (a button with data-stage, in older Plan mockups): its
// data-stage number and its name, with no caption, when its shown text is exactly three pieces, the first its
// data-stage or the done tick. The caption is the live count on the Board and a fixed line in the mockup before a plan
// opens, and the tick shows on one page only once a stage is done, so the two are compared by number and name only
// (the owner's ruling). Returns [that text, the shown first piece and name] (the second is what click() also takes),
// or null for any other button, which keeps its whole text.
function stageName(el) {
  const n = el.getAttribute('data-stage');
  const p = n ? piecesOf(el) : [];
  return p.length === 3 && (p[0] === n || p[0] === '✓') ? [`${n} ${p[1]}`, `${p[0]} ${p[1]}`] : null;
}

// found(document): [{kind, text, shown, stage, el}] in page order, of the shown part of the body. An item with no text
// uses its aria-label; one with neither is left out. A Plan stage button's text is its data-stage number and name
// alone, its shown is its number or done tick and name (stageName()) and its stage is true; any other item's shown is
// its text.
function found(doc) {
  const out = [];
  const walk = (el) => {
    if (!shown(el)) return;
    const kind = kindOf(el);
    if (kind) {
      const stage = kind === 'button' && stageName(el);
      const text = stage ? stage[0]
        : flat(el.tagName === 'INPUT' ? el.value : textOf(el)) || flat(el.getAttribute('aria-label') || '');
      if (text) out.push({ kind, text, shown: stage ? stage[1] : text, stage: !!stage, el });
    }
    for (const c of el.children) walk(c);
  };
  if (doc.body) walk(doc.body);
  return out;
}

// items(document): found()'s [{kind, text}], the list main() prints and compares.
export const items = (doc) => found(doc).map(({ kind, text }) => ({ kind, text }));

// frame(w): resolves once window w drew its next frame and the draw's own promises ran.
export const frame = (w) => new Promise((res) => w.requestAnimationFrame(() => setImmediate(res)));

// The kinds of item a click (click()) may name.
const CLICKED = new Set(['button', 'link', 'tab']);
// offOf(el): el is disabled, in a disabled fieldset, or under aria-disabled="true", which the Board uses for a control
// that ignores a click.
const offOf = (el) => el.matches(':disabled') || !!el.closest('[aria-disabled="true"]');
// controls(document): found()'s shown buttons, links and tabs, the items a click may name, each {kind, text, shown,
// stage, off, el}, off when offOf() says click() refuses it.
export const controls = (doc) => found(doc).filter((x) => CLICKED.has(x.kind)).map((x) => ({ ...x, off: offOf(x.el) }));
// click(w, labels, flag, name): clicks in window w, in order, the control (found(): a button, link or tab) whose text
// or shown text is each label (a done Plan stage button answers to "4 Review plan" and "✓ Review plan"), and waits for the frame() after each. Throws, naming flag, the label and page name, when a label
// names no shown control of those kinds, two or more, or a disabled one (disabled, in a disabled fieldset, or under
// aria-disabled="true", which the Board uses for a control that ignores a click): the click would open no view, or
// one not chosen. Throws too when the click follows a link to another document, which jsdom does not open: the list
// would be the old page's.
export async function click(w, labels, flag, name) {
  const noDoc = (u) => u.split('#')[0];
  for (const label of labels) {
    const hit = controls(w.document).filter((x) => x.text === label || x.shown === label);
    const why = !hit.length ? 'no shown button, link or tab' : hit.length > 1 ? `${hit.length} controls` : hit[0].off ? 'only a disabled control' : '';
    if (why) {
      throw new Error(`${flag} ${JSON.stringify(label)}: ${why} of ${name} has that text once the clicks before it ran: give a button, link or tab text as the list prints it after the kind`);
    }
    const el = hit[0].el, from = w.location.href;
    const go = el.dispatchEvent(new w.MouseEvent('click', { bubbles: true, cancelable: true, view: w }));
    const a = el.closest('a[href]');
    if (go && a && !/^javascript:/i.test(a.href) && noDoc(a.href) !== noDoc(from)) {
      throw new Error(`${flag} ${JSON.stringify(label)}: the link of ${name} opens another page (${a.getAttribute('href')}), which this command does not follow: give that page as the argument, or click a control that draws its view in place`);
    }
    await frame(w);
  }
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
// stages are the page's Plan stage button texts (found()'s stage items): a mockup button with no data-stage whose
// text is one of them and then a caption (`2 Decisions Choose options`) is matched as that stage button, as
// stageName() leaves out the caption of one with data-stage.
export function compare(mock, page, stages = []) {
  const lines = [];
  mock = mock.map((x) => {
    const s = x.kind === 'button' && stages.find((t) => x.text.startsWith(`${t} `));
    return s ? { kind: x.kind, text: s } : x;
  });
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

// The most time a page given a snapshot has to read its data.js once it loaded.
const DATA_WAIT_MS = 30000;

// address(arg): {file, at}: the file of a page argument and the address part after it (`?tab=rules&group=models`,
// `#x`), which the page reads as a browser would, to show one view of the Board.
export function address(arg) {
  const i = arg.search(/[?#]/);
  return i < 0 ? { file: arg, at: '' } : { file: arg.slice(0, i), at: arg.slice(i) };
}

// boardPage(html): true when the page is the Board's page: it loads app.js (`<script src="app.js">`, or `./app.js`),
// which reads data.js. Opened from disk with no snapshot, that page draws whatever data.js lies beside it, or the
// data-load error in each panel shown with none, so main() (its page's load() or inert(), noBoard()) refuses it with
// no --data, and conveyor.sh shots refuses it with no --data and no data.js beside it.
export function boardPage(html) {
  return /<script[^>]*src=["']?(\.\/)?app\.js["' >]/.test(html);
}

// snapshot(file): the text of the data.js that sets the Board's data to the JSON object in file (a snapshot, as the
// host's data.js holds it), with no api object (snapshotOf()). Throws as snapshotOf() does.
export function snapshot(file) {
  return snapshotOf(file).text;
}
// The shape of a key of a snapshot's api object: a path of the Board's host, with no query (`api/plans`).
const API_KEY = /^api(\/[\w.-]+)+$/;
// The one key of a snapshot's api object outside api/: the plan's stored mockup (parts/plan-file.js readDoc, GET
// plan/mockup?…&sha256=<digest>&source=1), its value an object of each version's digest to that version's source, as
// stored, which the host serves as text/plain, or one text, served for any digest, only while api/plans has one mockup
// version at most: one text for two versions would give each version the same source. A read with no source=1 (the
// lab's frame and Control diff) gets the page the host cleans (mockup_clean()), which the snapshot does not hold.
const MOCKUP_KEY = 'plan/mockup';
const SHA = /^[0-9a-f]{64}$/;  // a version's digest, as parts/plan-file.js takes it
// snapshotOf(file): {text: snapshot()'s, api: the snapshot's api object, or {}}. The api object holds the replies of
// the Board's host to the page's GET reads (served()): each key a path (API_KEY), each value the JSON the host answers,
// as `{"api/plans": [<a plan record>]}` for the Plan page's plan list, or MOCKUP_KEY with each mockup version's text by its
// digest (`{"<sha256>": "<text>"}`), or one text, for the plan's mockup source. Throws when the file cannot be read, is not JSON,
// is not an object, or has no panels object (the page refuses such data, app-feed.js apply(), and draws nothing from
// it, so a report would compare its empty view), or when its api is not an object or has a key of another shape.
export function snapshotOf(file, validateOnly = false) {
  return checked(file, readSnapshot(file), validateOnly);
}
// snapshotsOf(file): snapshotOf() of each snapshot in file: one, or a JSON array with one for each state of the page.
function snapshotsOf(file) {
  const { d, published } = readSnapshot(file);
  return Array.isArray(d) && d.length ? d.map((x, i) => checked(`${file}, snapshot ${i + 1}`, { d: x, published })) : [checked(file, { d, published })];
}
function readSnapshot(file) {
  try {
    const raw = fs.readFileSync(file, 'utf8').trim();
    const published = /^window\.DASH = ([\s\S]+);$/.exec(raw);
    return { d: JSON.parse(published ? published[1] : raw), published };
  } catch (e) { throw new Error(`${file}: not a JSON snapshot: ${e.message}`); }
}
function checked(file, { d, published }, validateOnly = false) {
  if (!d || typeof d !== 'object' || Array.isArray(d)) throw new Error(`${file}: a snapshot is a JSON object`);
  if (!d.panels || typeof d.panels !== 'object' || Array.isArray(d.panels)) {
    throw new Error(`${file}: a snapshot has a panels object, as the Board's data.js does (the JSON of conveyor.sh snapshot has none)`);
  }
  const { api = {}, ...dash } = d;
  if (!api || typeof api !== 'object' || Array.isArray(api)) throw new Error(`${file}: the snapshot's api is an object of host paths, as {"api/plans": []}`);
  for (const k of Object.keys(api)) {
    if (k === MOCKUP_KEY) {
      const m = api[k], plans = Array.isArray(api['api/plans']) ? api['api/plans'] : [];
      const shape = `as {"<sha256>": "<text>"}`;
      if (typeof m === 'string') {
        const n = plans.reduce((s, p) => s + (p && Array.isArray(p.mockups) ? p.mockups.length : 0), 0);
        if (n > 1) throw new Error(`${file}: the snapshot's api key "${MOCKUP_KEY}" is one text, but api/plans has ${n} mockup versions: give each version's text by its sha256, ${shape}`);
      } else if (!m || typeof m !== 'object' || Array.isArray(m) || Object.entries(m).some(([s, t]) => !SHA.test(s) || typeof t !== 'string')) {
        throw new Error(`${file}: the snapshot's api key "${MOCKUP_KEY}" holds each mockup version's text by its sha256, ${shape}, or one text`);
      }
    } else if (!API_KEY.test(k)) {
      throw new Error(`${file}: the snapshot's api key ${JSON.stringify(k)} is not a host path with no query, as api/plans or ${MOCKUP_KEY}`);
    }
  }
  // Only the installed data.js can refer to rows on this host. JSON fixtures travel with their replies.
  if (published && !validateOnly) exportParts(dash.panels);
  return { text: `window.DASH = ${JSON.stringify(dash)};`, api };
}

// The snapshot's api keys have no query. Keep replies for different tabs and projects distinct.
export function partKey(url) {
  return `api/part/${url.searchParams.get('tab')}/${url.searchParams.get('repo')}`;
}

// One full snapshot per installed project also supplies logs and tails.
function exportParts(panels) {
  const tests = panels.tests?.data, declined = panels.declined?.data;
  const parts = new Map();
  function project({ repo, repoUrl, readAt }) {
    if (!parts.has(repo)) {
      const script = fileURLToPath(new URL('dashboard.sh', import.meta.url));
      const meta = JSON.stringify({ repo, repoUrl, readAt });
      const r = spawnSync('bash', [script, '--part', repo, 'export', meta], { encoding: 'utf8', maxBuffer: 128 * 1024 * 1024 });
      if (r.status !== 0) throw new Error(`Cannot export ${repo}: ${r.error || r.stderr || r.signal || r.status}`);
      parts.set(repo, JSON.parse(r.stdout));
    }
    return parts.get(repo);
  }
  if (declined?.healParts) {
    declined.heals = declined.healParts.map((source) => project(source).heals);
    delete declined.healParts;
  }
  for (const t of [tests, ...Object.values(tests?.others || {})]) {
    if (!t?.testsRev) continue;
    Object.assign(t, project(t).tests);
    delete t.testsRev;
  }
}

// A page given a snapshot is read at this address, as its host serves it (jsdom asks no interceptor for a file:
// address, so a file: page would read the data.js on disk). The .invalid name is never asked of the network.
const HOST = 'http://board.invalid/';
// served(file, data, opts, at, api, requireData): sets opts to read page file at HOST: each file of the page's folder from disk, data.js
// as data, any other address (outside the folder, another host) a 404; window.fetch, which jsdom lacks and the Board
// reads its host with, answers a GET of a path of api (snapshotOf()'s, at HOST, any query) with its JSON (MOCKUP_KEY:
// only a source=1 read, with the text of the version its sha256 names, or its one text, as text/plain; a digest it
// lacks, or a read of the cleaned page, a 404), and any
// other read or a write a 404. Returns a promise that ends once the page drew its data.js (the Board's load handler
// removes that script, app-feed.js), or, for a non-Board page that reads no data.js, once its snapshot api GET burst settles.
function served(file, data, opts, at, api = {}, requireData = true) {
  const dir = path.dirname(path.resolve(file));
  const reply = (body, status = 200) => new Response(body, { status, headers: { 'content-type': 'text/javascript' } });
  opts.url = HOST + encodeURIComponent(path.basename(file)) + at;
  opts.resources = { interceptors: [jsdom().requestInterceptor((req) => {
    const u = new URL(req.url);
    if (u.origin !== new URL(HOST).origin) return reply('', 404);
    let rel;
    try { rel = decodeURIComponent(u.pathname.slice(1)); } catch { return reply('', 404); }
    if (rel === 'data.js') return reply(data);
    const f = path.resolve(dir, rel);
    if (!f.startsWith(dir + path.sep) || !fs.existsSync(f) || !fs.statSync(f).isFile()) return reply('', 404);
    return reply(fs.readFileSync(f));
  })] };
  let read = null;
  let done = false;
  let sawDataScript = false;
  let apiHits = 0;
  let pageLoaded = false;
  let settleTimer = null;
  const finish = () => {
    if (done) return;
    done = true;
    if (settleTimer) { clearTimeout(settleTimer); settleTimer = null; }
    read();
  };
  const scheduleApiFinish = () => {
    if (done || requireData || sawDataScript || !pageLoaded || !apiHits) return;
    if (settleTimer) clearTimeout(settleTimer);
    settleTimer = setTimeout(finish, 50);
  };
  const drawn = new Promise((res) => { read = res; });
  const isDataScript = (n) => n.tagName === 'SCRIPT' && (n.getAttribute('src') || '').split(/[?#]/)[0] === 'data.js';
  opts.beforeParse = (win) => {
    win.addEventListener('load', () => {
      pageLoaded = true;
      scheduleApiFinish();
    });
    win.fetch = (url, opt) => {
      let u = null;
      try { u = new URL(String(url), win.location.href); } catch { /* an address that does not parse: a 404 */ }
      const raw = u && u.origin === new URL(HOST).origin ? (u.pathname === '/part' ? partKey(u) : u.pathname.slice(1)) : '';
      const k = (raw === 'me' || raw === 'users') && Object.hasOwn(api, `api/${raw}`) ? `api/${raw}` : raw;
      const get = !opt || !opt.method || String(opt.method).toUpperCase() === 'GET';
      const plain = k === MOCKUP_KEY, one = plain && typeof api[k] === 'string', sha = plain ? u.searchParams.get('sha256') || '' : '';
      // A snapshot answers a read only with the reply the host gives it: it holds the source, which the host gives
      // only to a source=1 read; any other plan/mockup read is of the cleaned page, so a 404, never the raw source.
      const held = !plain || (u.searchParams.get('source') === '1' && (one || (api[k] && Object.hasOwn(api[k], sha))));
      if (!get || !Object.hasOwn(api, k) || !held) {
        return Promise.resolve({ ok: false, status: 404, url: '', json: () => Promise.resolve(null), text: () => Promise.resolve('') });
      }
      apiHits += 1;
      scheduleApiFinish();
      const body = one ? api[k] : plain ? api[k][sha] : JSON.stringify(api[k]);
      const headers = new Headers({ 'Content-Type': plain ? 'text/plain; charset=utf-8' : 'application/json' });
      if (k === 'api/plans') {
        headers.set('X-Plan-Access', 'write');
        headers.set('X-Plan-Release', 'write');
      }
      return Promise.resolve({ ok: true, status: 200, url: u.href, headers, json: () => Promise.resolve(JSON.parse(body)), text: () => Promise.resolve(body) });
    };
    new win.MutationObserver((recs) => {
      if (recs.some((r) => Array.from(r.addedNodes).some(isDataScript))) {
        sawDataScript = true;
        if (settleTimer) { clearTimeout(settleTimer); settleTimer = null; }
      }
      if (recs.some((r) => Array.from(r.removedNodes).some(isDataScript))) {
        sawDataScript = true;
        finish();
      }
    }).observe(win.document, { childList: true, subtree: true });
  };
  return drawn;
}

// readCapped(file): the text of file. Throws when it is missing, not a file or over the stored-mockup limit.
function readCapped(file) {
  const st = fs.statSync(file);
  if (!st.isFile()) throw new Error(`${file} is not a file`);
  const max = limitOf(fs.readFileSync(MOCKUP_MAX_JSON, 'utf8'));
  if (st.size > max) throw new Error(`${file} is over ${max} bytes`);
  return fs.readFileSync(file, 'utf8');
}

// The CSS properties of a mark's look that the `## Styles` section lists (styles()).
const LOOK = new Set(['color', 'background', 'font-weight', 'font-style', 'text-decoration']);
// marked(node, classes): the text of node with each element that has a class written `{<class>}<its text>{/}` (nested
// elements nest their marks; one with no class adds none) and each `{` or `}` of the text doubled; each class token
// is added to the Set classes, in order of first use.
function marked(node, classes) {
  let s = '';
  for (const c of node.childNodes) {
    if (c.nodeType === 3) s += c.data.replace(/[{}]/g, '$&$&');
    else if (c.nodeType === 1) {
      const cls = flat(c.getAttribute('class') || '');
      for (const x of cls ? cls.split(' ') : []) classes.add(x);
      s += cls ? `{${cls}}${marked(c, classes)}{/}` : marked(c, classes);
    }
  }
  return s;
}
// rules(css): [selectors, declarations] of each rule of css with no block inside it, comments taken out (a rule in an
// @media block is read as one at the top); each declaration [property, value], white space collapsed.
function rules(css) {
  const out = [];
  for (const m of css.replace(/\/\*[\s\S]*?\*\//g, '').matchAll(/([^{}]*)\{([^{}]*)\}/g)) {
    const decls = m[2].split(';').map((d) => /^([^:]*):([\s\S]*)$/.exec(d)).filter(Boolean).map((d) => [flat(d[1]), flat(d[2])]);
    out.push([m[1].split(',').map(flat), decls]);
  }
  return out;
}
// styles(css, classes): a line `<class>: <declarations>` for each class: the LOOK declarations of each rule whose
// selector ends with `.<class>`, in file order, joined with `; `, each `var(--name)` followed by ` (<value>)`, the
// value the last `:root` rule sets for --name (nothing after it when none does); `<class>: no rule` when no rule has one.
export function styles(css, classes) {
  const all = rules(css), root = new Map();
  for (const [sels, decls] of all) if (sels.includes(':root')) for (const [p, v] of decls) if (p.startsWith('--')) root.set(p, v);
  const value = (v) => v.replace(/var\(\s*(--[\w-]+)[^)]*\)/g, (x, n) => (root.has(n) ? `${x} (${root.get(n)})` : x));
  return [...classes].map((c) => {
    const got = all.filter(([sels]) => sels.some((s) => s.endsWith(`.${c}`)))
      .flatMap(([, decls]) => decls.filter(([p]) => LOOK.has(p.toLowerCase())).map(([p, v]) => `${p}: ${value(v)}`));
    return `${c}: ${got.length ? got.join('; ') : 'no rule'}`;
  });
}

// frames(html, plain): the text of each <pre> element of a mockup (its fixed-width frames of a terminal view), each led
// by `## <the text of the nearest heading before it>` (`##` when none is; a heading as kindOf() reads it) and
// `width <the longest line's columns>`, a blank line between two frames; '' when there is no <pre>. The HTML is parsed
// with no script run: the tags go and the entities are decoded. Columns are terminal cells as the terminal views count
// them (cols() of hooks/cells.js), of the text with no marks; trailing newlines of a frame are dropped. Unless plain,
// each styled run is a mark (marked()), and when a frame has one the text opens with `## Styles` and a line for each
// class the frames use (styles(), of the mockup's <style> elements), a blank line after it.
export function frames(html, plain = false) {
  const { cols } = globalThis.CONVEYOR_CELLS;
  const dom = new (jsdom().JSDOM)(html);
  try {
    const doc = dom.window.document;
    const out = [], classes = new Set();
    let heading = '';
    for (const el of doc.body ? doc.body.querySelectorAll('*') : []) {
      if (el.tagName !== 'PRE') {
        if (kindOf(el) === 'heading') heading = flat(textOf(el));
        continue;
      }
      if (el.parentElement && el.parentElement.closest('pre')) continue;
      const text = el.textContent.replace(/\n+$/, '');
      const width = Math.max(0, ...text.split('\n').map(cols));
      // Trailing newlines inside a run are dropped too, so no last line holds only `{/}`.
      const body = plain ? text : marked(el, classes).replace(/\n+((?:\{\/\})*)$/, '$1');
      out.push(`${`## ${heading}`.trimEnd()}\nwidth ${width}\n${body}`);
    }
    if (classes.size) out.unshift(['## Styles', ...styles([...doc.querySelectorAll('style')].map((s) => s.textContent).join('\n'), classes)].join('\n'));
    return out.join('\n\n');
  } finally { dom.window.close(); }
}

// load(arg, data): the document of page argument arg (a file, with an address part: address()) once its scripts ran;
// with data (snapshot() text), once the page read it as its data.js and drew it, its GET reads of the host answered
// from api (snapshotOf()'s, served()). Throws when the file is missing, not a file or too big, when a page given data
// does not read its data.js in wait ms, or as noBoard() does with no data.
export async function load(arg, data = null, wait = DATA_WAIT_MS, api = {}) {
  const { file, at } = address(arg);
  const html = readCapped(file);
  if (data === null) noBoard(arg, html);
  const { JSDOM, VirtualConsole } = jsdom();
  const opts = { runScripts: 'dangerously', pretendToBeVisual: true, virtualConsole: new VirtualConsole() };
  let drawn = null;
  if (data === null) Object.assign(opts, { url: pathToFileURL(path.resolve(file)).href + at, resources: localOnly() });
  else drawn = served(file, data, opts, at, api, boardPage(html));
  const dom = new JSDOM(html, opts);
  const w = dom.window;
  // The load event waits for the scripts a page adds while it starts too (the Board's boot.js adds its parts and panels).
  if (w.document.readyState !== 'complete') await new Promise((res) => w.addEventListener('load', res));
  if (data !== null) {
    let timer;
    const late = new Promise((res) => { timer = setTimeout(res, wait, 'late'); });
    const got = await Promise.race([drawn, late]);
    clearTimeout(timer);
    if (got === 'late') { w.close(); throw new Error(`${file} did not read data.js in ${wait} ms`); }
    // The draw's own promises and the next frame run before the page is read.
    await frame(w);
  }
  return dom;
}

// inert(arg): the document of page argument arg (address(): the address part is left out, as no script reads it) as
// its HTML is, parsed with no script run (no runScripts, so no <script> and no on* attribute runs) and no resource
// loaded (no resources option: no script, style, frame or image is asked of disk or network). The page has no file:
// address, so nothing it names resolves to the host's files. Throws as readCapped() does, and with page (the page
// compared, not the mockup) as noBoard() does.
export function inert(arg, page = false) {
  const { JSDOM, VirtualConsole } = jsdom();
  const html = readCapped(address(arg).file);
  if (page) noBoard(arg, html);
  return new JSDOM(html, { virtualConsole: new VirtualConsole() });
}

// The child that runs a mockup's scripts (ran()), and the files it may read: itself, this module and the cell rule it
// imports. The folders of jsdom and its dependencies (pkgs()) are added at the call, as they are resolved.
const RUN = fileURLToPath(new URL('mockup-run.mjs', import.meta.url));
// The child's exit when click() refused a --mockup-click label: its last stderr line is click()'s message.
export const CLICK_EXIT = 3;
const RUN_READS = [RUN, fileURLToPath(import.meta.url), fileURLToPath(new URL('../../hooks/cells.js', import.meta.url))];

// pkgs(name, from): the real folders of package name, as node finds it from folder from (each node_modules folder
// up to the root), and of each of its dependencies and optional and peer dependencies that is installed, each once.
// Bug: the child was granted the whole node_modules folder, so a mockup's code read any other package's files.
function pkgs(name, from, seen = new Map()) {
  for (let dir = from; ; dir = path.dirname(dir)) {
    const at = path.join(dir, 'node_modules', name);
    if (fs.existsSync(path.join(at, 'package.json'))) {
      const real = fs.realpathSync(at);
      if (seen.has(real)) return seen;
      seen.set(real, at);
      const pkg = JSON.parse(fs.readFileSync(path.join(real, 'package.json'), 'utf8'));
      for (const dep of new Set(['dependencies', 'optionalDependencies', 'peerDependencies'].flatMap((k) => Object.keys(pkg[k] || {})))) {
        pkgs(dep, real, seen);
      }
      return seen;
    }
    if (path.dirname(dir) === dir) return seen;
  }
}

// ran(arg, wait, clicks): the items() of mockup argument arg (address(): the address part is left out) once its scripts
// ran and the child made clicks, the labels of --mockup-click (click(), with the labels as its arguments), so a control
// they draw is in the list. A stored mockup is untrusted HTML, so its scripts run only in a child node
// (RUN) under the permission model: it may read RUN_READS and the folders of jsdom and its dependencies (pkgs()) alone,
// write no file, start no process and no worker; its environment is empty, the HTML comes on stdin and it loads no
// resource. Node's permission model does not limit the network, so the child fails each socket connect itself
// (mockup-run.mjs's noNet). The child's own realm makes no code from a string (--disallow-code-generation-from-strings),
// so a mockup that takes the constructor of a host function jsdom gives it (setTimeout) gets no code run beside the
// child's, and no node built-in (a UDP socket) that noNet does not cover. Throws as readCapped() does, when the child fails or
// takes over wait ms (it is then killed with SIGKILL, which its code cannot catch), and when its output is not a list
// of {kind, text} strings. A click the child refuses (its exit CLICK_EXIT) throws its message, with click set.
export function ran(arg, wait = DATA_WAIT_MS, clicks = []) {
  const list = runChild(arg, wait, 'items', clicks);
  if (!Array.isArray(list) || !list.every((x) => x && typeof x.kind === 'string' && typeof x.text === 'string' && Object.keys(x).length === 2)) {
    throw new Error('its run gave no list of controls');
  }
  return list;
}
// drawn(arg, wait, clicks): the views of mockup argument arg as its scripts drew them, run as ran() runs it, each
// {clicks, html}: the labels clicked to open it, in order, and its HTML with no <script> element and no on...
// attribute (mockup-run.mjs's bare()), so conveyor.sh shots can picture a view that only a click opens with no code of
// the mockup in the browser. The first is the view once loaded (no clicks). With clicks, the others are the view after
// each label; with none, they are the views the child's walk opens (mockup-run.mjs's walk(): each stage and tab).
// Throws as ran() does, and when the run gave no such list (with clicks, not one view more than the clicks).
function checkDrawn(list, clicks) {
  const ok = Array.isArray(list) && list.length >= 1 && (!clicks.length || list.length === clicks.length + 1)
    && list.every((x) => x && typeof x.html === 'string' && Array.isArray(x.clicks) && x.clicks.every((c) => typeof c === 'string'))
    && list[0].clicks.length === 0;
  if (!ok) throw new Error('its run gave no drawn page for each view');
  return list;
}
export function drawn(arg, wait = DATA_WAIT_MS, clicks = []) {
  return checkDrawn(runChild(arg, wait, 'html', clicks), clicks);
}

// Lane filing needs all navigation paths, including pages past the picture limit.
export function filingViews(arg, paths) {
  if (staticWithoutJsdom(arg) !== undefined) {
    if (paths.some(p => p !== 'initial')) throw new Error('jsdom is required to check --view-click');
    return [];
  }
  return runChild(arg, DATA_WAIT_MS, 'views', paths);
}
function staticWithoutJsdom(arg) {
  try { createRequire(import.meta.url).resolve('jsdom'); return undefined; }
  catch (error) { if (error.code !== 'MODULE_NOT_FOUND') throw error; }
  const html = readCapped(address(arg).file);
  if (/<script[\s/>]|<[a-z][^<>]*[\s/]on\w+\s*=/i.test(html)) throw new Error('jsdom is required to draw a scripted mockup');
  return html;
}
// Without jsdom only a static mockup can use the file as read.
export function shotViews(arg) {
  const html = staticWithoutJsdom(arg);
  if (html !== undefined) {
    return {
      views: [{ clicks: [], html }],
      note: 'jsdom cannot be loaded beside mockup-diff.mjs, so the mockup is pictured as its file is, with its scripts off, and no view that a click opens is pictured',
    };
  }
  const { data, stderr } = runChildRaw(arg, DATA_WAIT_MS, 'html', []);
  const views = checkDrawn(data, []);
  const loadErr = /^mockup-run-script-error: (.+)$/m.exec(stderr);
  const walkErr = /^mockup-run-walk-error: (.+)$/m.exec(stderr);
  const note = loadErr ? `the mockup had a script error (${loadErr[1]}), so its static page is pictured`
    : walkErr ? `the mockup had a script error while changing views (${walkErr[1]}), so the drawn views before it are pictured` : '';
  return { views, note };
}
// runChildRaw(arg, wait, mode, clicks): { data, stderr } from RUN in mode (items, html or views) for mockup argument arg.
function runChildRaw(arg, wait, mode, clicks) {
  const html = readCapped(address(arg).file);
  const mods = [...pkgs('jsdom', path.dirname(RUN))].flat();
  const reads = [...RUN_READS.flatMap((f) => [f, fs.realpathSync(f)]), ...mods];
  const r = spawnSync(process.execPath, ['--permission', '--disallow-code-generation-from-strings', ...reads.map((f) => `--allow-fs-read=${f}`), RUN, mode, ...clicks],
    { input: html, env: {}, timeout: wait, killSignal: 'SIGKILL', maxBuffer: 64 * 1024 * 1024, encoding: 'utf8' });
  if (r.error && r.error.code === 'ETIMEDOUT') throw new Error(`its scripts did not finish in ${wait} ms`);
  if (r.error) throw r.error;
  if (r.status === CLICK_EXIT) throw Object.assign(new Error((r.stderr || '').trim().split('\n').slice(-1)[0]), { click: true });
  if (r.status !== 0) throw new Error(`its scripts failed: ${(r.stderr || '').trim().split('\n').slice(-1)[0] || `exit ${r.status ?? r.signal}`}`);
  let data = null;
  try { data = JSON.parse(r.stdout); } catch { data = null; }
  return { data, stderr: r.stderr || '' };
}
// runChild(arg, wait, mode, clicks): the parsed JSON that RUN prints in mode (items or html) for mockup argument arg,
// run as ran() says; null when its output is not JSON.
function runChild(arg, wait, mode, clicks) {
  return runChildRaw(arg, wait, mode, clicks).data;
}

// noBoard(arg, html): throws, with board set on the error, when html (of page argument arg) is the Board's page
// (boardPage()), which with no snapshot draws whatever data.js lies beside it, or the data-load error in each panel
// shown with none.
function noBoard(arg, html) {
  if (boardPage(html)) {
    throw Object.assign(new Error(`${arg} is the Board's page, which with no --data <snapshot.json> draws whatever data.js lies beside it, or none`), { board: true });
  }
}

// noView(arg, w): why page argument arg, drawn in window w, is refused, or '': it is the Board's page (boardPage()) at
// what the Board itself calls a bare address (CT_SHELL.shouldAutoOpenTerm()), one that names no view. No list of
// tabs or views is kept here: what an address opens is the Board's own rule. ?dock= names no view, as it only sets how
// the dock starts, so it is left out first.
function noView(arg, w) {
  const { file, at } = address(arg);
  if (!boardPage(readCapped(file))) return '';
  const u = new URL(at, 'http://localhost/');
  u.searchParams.delete('dock');
  if (!w.CT_SHELL.shouldAutoOpenTerm(u.href)) return '';
  return `${arg} is the Board's page with no view in its address, so it opens on Live Floor or Terminal: add the address of the view the mockup shows, such as '${file}?tab=selfheals&view=audits&audit=perf' for Performance (Live Floor itself is ?tab=overview), or open the view with --page-click <label>`;
}

// scripted(doc): true when the document has code that an inert read does not run: a <script> element or an `on...`
// event attribute. A control such code draws is not in the inert list.
export function scripted(doc) {
  return !!doc.querySelector('script') || [...doc.querySelectorAll('*')].some((el) => [...el.attributes].some((a) => /^on/i.test(a.name)));
}

// The line main() adds with --inert when the mockup is scripted(): a control its scripts draw is not in the mockup's
// list (nor in the page's, whose scripts do not run either).
export const UNRUN = "note: the mockup's scripts did not run; a control they draw is not in the mockup's list: compare it with the mockup's source";
// The line main() adds with no --inert when the mockup has a <script src>: ran() loads no file, so a control that
// file draws is not in the mockup's list (it shows as `only in page` when the page draws it).
export const UNLOADED = "note: the mockup's <script src> files did not load; a control they draw is not in the mockup's list: compare it with the mockup's source";

// shQuote(s): a shell-safe token for Bash/POSIX sh so a printed command runs as shown even with `?`, `&` or spaces.
const shQuote = (s) => (/^[A-Za-z0-9_./:@%+=,-]+$/.test(s) ? s : `'${s.replace(/'/g, "'\\''")}'`);

// main(args, script): {code, out}; the command prints out and ends with code.
export async function main(args, script = '.claude/scripts/mockup-diff.mjs') {
  const usage = { code: 2, out: 'usage: mockup-diff.mjs <mockup.html> <page.html>[?<address>] [--data <snapshot.json>] [--mockup-click <label>]... [--page-click <label>]... | --inert <mockup.html> <page.html> | --frames [--plain] <mockup.html>' };
  // --inert comes first and takes the two pages alone: no --data, --frames or --plain with it.
  const isInert = args[0] === '--inert';
  if (isInert) {
    // A page read with --inert runs no script, so it never reads a snapshot: name the command that does.
    if (args.length === 5 && args[3] === '--data' && !args.slice(1, 3).some((a) => a.startsWith('--'))) {
      return { code: 2, out: `mockup-diff: --inert runs no script of the page, so the page reads no --data snapshot: to compare the page drawn from it, run node ${shQuote(script)} ${args.slice(1).map(shQuote).join(' ')} (with no --inert)` };
    }
    if (args.length !== 3 || args.slice(1).some((a) => a.startsWith('--'))) return usage;
    args = args.slice(1);
  } else if (args.includes('--inert')) return usage;
  if (args.includes('--frames')) {
    const plain = args[1] === '--plain';
    if (args.length !== (plain ? 3 : 2) || args[0] !== '--frames') return usage;
    const file = args.at(-1);
    let html;
    try { html = readCapped(file); } catch (e) { return { code: 2, out: `mockup-diff: cannot read ${file}: ${e.message}` }; }
    return { code: 0, out: frames(html, plain) };
  }
  if (args.includes('--plain')) return usage;
  // After the two pages, flag and value pairs alone: --data once, --mockup-click and --page-click any number of times.
  // With --inert there are none (its args are the two pages alone).
  if (args.length < 2 || args.slice(0, 2).some((a) => a.startsWith('--')) || args.length % 2) return usage;
  let snap = null;
  const clicks = { '--mockup-click': [], '--page-click': [] };
  for (let i = 2; i < args.length; i += 2) {
    if (args[i] === '--data' && snap === null) snap = args[i + 1];
    else if (Object.hasOwn(clicks, args[i])) clicks[args[i]].push(args[i + 1]);
    else return usage;
  }
  let states = [{ text: null, api: {} }];
  if (snap !== null) { try { states = snapshotsOf(snap); } catch (e) { return { code: 2, out: `mockup-diff: cannot read ${e.message}` }; } }
  args = args.slice(0, 2);
  const mock = [], page = [];
  let note = '', stages = [];
  for (const [n, file, { text: data, api } = {}] of [[0, args[0]], ...states.map((s) => [1, args[1], s])]) {
    let dom;
    // The mockup (n 0) is read inert, for its notes, and with no --inert its list is that of ran(): a stored mockup is
    // HTML from outside the repository, so its code runs only in ran()'s locked-down child.
    // The page (n 1) with no --data is refused when it is the Board's page (noBoard(), in load() and inert()).
    // One with --data is refused when no address and no click names its view (noView()).
    try {
      dom = n === 0 ? inert(file) : isInert ? inert(file, true) : await load(file, data, DATA_WAIT_MS, api);
    } catch (e) {
      return { code: 2, out: e.board ? `mockup-diff: ${e.message}` : `mockup-diff: cannot read ${file}: ${e.message}` };
    }
    try {
      const doc = dom.window.document;
      const unnamed = n === 1 && data !== null && !clicks['--page-click'].length ? noView(file, dom.window) : '';
      if (unnamed) return { code: 2, out: `mockup-diff: ${unnamed}` };
      if (n === 0 && isInert) note = scripted(doc) ? UNRUN : '';
      else if (n === 0) note = doc.querySelector('script[src]') ? UNLOADED : '';
      if (n === 0 && !isInert) {
        try { mock.push(...ran(file, DATA_WAIT_MS, clicks['--mockup-click'])); } catch (e) {
          return { code: 2, out: e.click ? `mockup-diff: ${e.message}` : `mockup-diff: cannot read ${file}: ${e.message}` };
        }
      } else {
        if (!isInert) {
          try { await click(dom.window, clicks['--page-click'], '--page-click', file); } catch (e) { return { code: 2, out: `mockup-diff: ${e.message}` }; }
        }
        (n === 0 ? mock : page).push(...items(doc));
        if (n === 1) stages = stages.concat(found(doc).filter((x) => x.stage).map((x) => x.text));
      }
    } finally { dom.window.close(); }
  }
  const diff = compare(mock, page, stages);
  const out = [`mockup ${args[0]}:`, ...mock.map((x) => `  ${key(x)}`), `page ${args[1]}:`, ...page.map((x) => `  ${key(x)}`), ...diff];
  if (note) out.push(note);
  return { code: diff.length ? 1 : 0, out: out.join('\n') };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const { code, out } = await main(process.argv.slice(2), process.argv[1]);
  // No output (--frames of a mockup with no <pre>) prints nothing, not an empty line.
  // The exit waits for the write to finish: to a pipe Node writes in parts, and an exit before the last part cuts the output.
  if (out) (code === 2 ? process.stderr : process.stdout).write(`${out}\n`, () => process.exit(code));
  else process.exit(code);
}
