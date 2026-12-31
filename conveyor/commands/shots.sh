# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh shots <mockup.html> <page.html>[?<address>] [--data <snapshot.json>]`: pictures of a card's approved
# mockup and of the page it changes, in a real browser, so a card can see spacing, colour and wrapping, which the text
# compare (.claude/scripts/mockup-diff.mjs, in jsdom) cannot. It writes PNG files, the mockup (once loaded, and again
# in each view a click opens: each stage and tab) and the page, each at
# SHOTS_WIDTHS CSS pixels wide (660 is the Board's narrow layout, between the wide page and the phone), each the full
# page up to SHOTS_HIGH pixels high, to <worktree>.shots.d/shots/ beside the worktree it is run in (not in it), and prints their paths. The page argument takes an address part and --data as
# mockup-diff.mjs does (its address(), snapshotOf() and boardPage(), reused). Only the Board gets a default dock=closed. The folder and the run count go when the card ends
# (mutclear(), lib/push.sh).
# The mockup can be a generated page, so it is untrusted: the browser never opens it from disk. Read once, its scripts
# run only in mockup-diff.mjs's locked-down child (drawn()), which makes the clicks and gives each drawn view with no
# script and no on... attribute left (without jsdom, only a static file can be pictured:
# shotViews()). Those views alone are served over an ephemeral 127.0.0.1 port with a `script-src 'none'; sandbox` CSP, the tab's scripts are
# off (DevTools) and each request to another origin fails; a browser that refuses either takes no picture (exit 1).
# The page argument runs its scripts only when it is a file of the checkout shots runs in or a copy of a file the
# primary checkout's HEAD, the Board folder of the plugin the Board service runs, or the Board folder beside this
# engine holds, as the installed Board's page is (shotstrusted(), never by its text); any other page, such as a
# generated mockup given as the page, is shot as the mockup is.
# The owner's order of 2026-11-14 keeps every browser out of the tests: the Board's layout tests ran a Chromium a case,
# side by side across cards with no limit, and blocked cards for hours. The owner allowed this one browser step of a
# card on 2026-12-05. So it is limited, and it is one of two exact paths .conveyor/no-browser-tests.sh lets name a
# browser (the other is conveyor/browser/launch.py, allowed on 2026-12-30):
# - One browser on the machine: an flock on shots.lock in the machine's shared folder (beside the host file), held from
#   before the browser starts until its whole process group is gone. A second run waits SHOTS_WAIT seconds, then
#   ends 3 and starts no browser.
# - Its CPU counts: while it holds the lock it holds one test slot of the pool (lib/slots.sh), taken as a test run
#   takes one, and the browser is pinned to that slot's core. A slot is waited for SHOTS_WAIT seconds too, then the
#   run ends 1.
# - A time limit: at SHOTS_LIMIT seconds the browser's process group is ended (TERM, then KILL 5 s later); the run ends
#   4 and leaves no picture.
# - At most SHOTS_MAX runs for one card in one round (<worktree>.shots.d/count, read and raised under its own flock): the
#   next ends 5. The start of each fix round (began(), lib/card.sh) removes the count.
# - The browser is the newest Chromium that Playwright installed on the host (shotsbin); with none the run ends 6, and
#   `conveyor.sh doctor` names it as a note (shotsnote).
# A Board view that fails leaves the other pictures and exits 1. File and snapshot errors exit 2 before the run.
# A card never blocks on a failed run. Sourced by conveyor.sh, and by doctor() (lib/setup.sh) for shotsnote
# alone: only `conveyor.sh shots` takes pictures.
SHOTS_WAIT=300 SHOTS_LIMIT=120 SHOTS_MAX=3 SHOTS_HIGH=6000 SHOTS_WIDTHS=${SHOTS_WIDTHS:-'1280 660 390'}

# The newest Chromium of Playwright's browsers folder (PLAYWRIGHT_BROWSERS_PATH, else the cache folder Playwright uses
# on this OS; SHOTS_BROWSERS, set by a test, in place of both), one whose install finished: prints its program. 1 with none.
shotsbin() {
  local d=${SHOTS_BROWSERS:-${PLAYWRIGHT_BROWSERS_PATH:-}} f k n=-1 best=''
  if [ -z "$d" ]; then if p_darwin; then d=$HOME/Library/Caches/ms-playwright; else d=${XDG_CACHE_HOME:-$HOME/.cache}/ms-playwright; fi; fi
  for f in "$d"/chromium-[0-9]*/chrome-linux*/chrome "$d"/chromium-[0-9]*/chrome-mac*/*.app/Contents/MacOS/*; do
    [ -f "$f" ] && [ -x "$f" ] || continue
    k=${f#"$d"/chromium-}; k=${k%%/*}
    [[ $k =~ ^[0-9]{1,9}$ ]] && [ -e "$d/chromium-$k/INSTALLATION_COMPLETE" ] && [ "$k" -gt "$n" ] && { n=$k; best=$f; }
  done
  [ -n "$best" ] && printf '%s\n' "$best"
}
# doctor()'s line for a host with no browser for shots: a note, as a card goes on without pictures.
shotsnote() {
  shotsbin >/dev/null || echo "note: no browser on this host, so conveyor.sh shots takes no pictures of a card's page; to add one, run npx playwright install chromium"
}

# The browser step: <program> started with no window, its DevTools protocol driven by node, one tab a picture. Writes
# mockup-<width>.png, mockup-<n>-<width>.png of the mockup's nth other view, and page-<width>.png (plus page-<n>-<width>.png
# for extra pages) to <out>, and the mockup's view names to <out>.views; <profile> is its own profile folder.
shotsbrowse() { # <program> <out> <profile> <mockup> <page[?address]> <snapshot or ''> <trust list> [extra page...]
  node --input-type=module -e "$SHOTS_JS" "$1" "$2" "$3" "$4" "$5" "$6" "$HERE/../.claude/scripts/mockup-diff.mjs" "$SHOTS_WIDTHS" "$SHOTS_HIGH" "$7" "${@:8}" < /dev/null
}
read -r -d '' SHOTS_JS <<'EOF' || : # read ends 1 at the text's end, which has no NUL
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const [bin, out, profile, mockup, page, data, diffjs, widths, high, trusted, ...morePages] = process.argv.slice(1);
const pages = [page, ...morePages];
const trustList = trusted.split(',');
const W = widths.split(' ').map(Number);
const H = Number(high);
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png' };
const { address, boardPage, snapshotOf, partKey, shotViews } = await import(pathToFileURL(diffjs).href);

// The DevTools address the browser prints on stderr once it listens.
function listening(child) {
  return new Promise((res, rej) => {
    let buf = '';
    child.stderr.on('data', (d) => { buf += d; const m = /DevTools listening on (ws:\/\/\S+)/.exec(buf); if (m) res(m[1]); });
    child.on('exit', (c) => rej(new Error(`the browser ended (exit ${c}) before it listened: ${buf.slice(0, 600)}`)));
  });
}
// One DevTools connection: send(method, params, session), once(event, session), and on(event, session, fn) for each
// time the event comes.
function connect(url) {
  const ws = new WebSocket(url);
  const asked = new Map(); const waits = []; const hears = []; let id = 0;
  ws.onmessage = (e) => {
    const m = JSON.parse(e.data);
    if (m.id && asked.has(m.id)) { const [res, rej] = asked.get(m.id); asked.delete(m.id); if (m.error) rej(new Error(m.error.message)); else res(m.result); return; }
    for (const h of hears) if (h.method === m.method && h.session === m.sessionId) h.fn(m.params);
    for (const w of waits.splice(0)) if (w.method === m.method && w.session === m.sessionId) w.res(m.params); else waits.push(w);
  };
  const send = (method, params = {}, sessionId) => new Promise((res, rej) => { id += 1; asked.set(id, [res, rej]); ws.send(JSON.stringify({ id, method, params, sessionId })); });
  const once = (method, session) => new Promise((res) => waits.push({ method, session, res }));
  const on = (method, session, fn) => hears.push({ method, session, fn });
  return new Promise((res, rej) => { ws.onopen = () => res({ send, once, on }); ws.onerror = () => rej(new Error('the browser refused its DevTools connection')); });
}
// The page's folder over 127.0.0.1, its data.js the snapshot's text: a file outside the folder is a 404.
async function serve(dir, { text, api }) {
  const srv = http.createServer((req, res) => {
    let rel = '';
    try { rel = decodeURIComponent(new URL(req.url, 'http://x').pathname).replace(/^\/+/, ''); } catch { rel = '\0'; }
    const f = path.resolve(dir, rel);
    if (rel === 'part' && req.method === 'GET') {
      const key = partKey(new URL(req.url, 'http://x'));
      if (!Object.hasOwn(api, key)) {
        res.writeHead(404);
        res.end(`Missing snapshot key api["${key}"]`);
        return;
      }
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify(api[key]));
      return;
    }
    if (rel === 'data.js') { res.writeHead(200, { 'content-type': 'text/javascript' }); res.end(text); return; }
    if (req.method === 'GET' && rel === 'me' && Object.hasOwn(api, 'api/me')) {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify(api['api/me']));
      return;
    }
    if (req.method === 'GET' && (rel === 'terminal' || rel === 'pulse')) {
      const hf = path.resolve(dir, `${rel}.html`);
      if (hf.startsWith(dir + path.sep) && fs.statSync(hf, { throwIfNoEntry: false })?.isFile()) {
        res.writeHead(200, { 'content-type': 'text/html' });
        fs.createReadStream(hf).pipe(res);
        return;
      }
    }
    if (req.method === 'GET' && rel.startsWith('api/') && Object.hasOwn(api, rel)) {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify(api[rel]));
      return;
    }
    if (!f.startsWith(dir + path.sep) || !fs.statSync(f, { throwIfNoEntry: false })?.isFile()) { res.writeHead(404); res.end(); return; }
    res.writeHead(200, { 'content-type': TYPES[path.extname(f)] || 'application/octet-stream' });
    fs.createReadStream(f).pipe(res);
  });
  await new Promise((r) => srv.listen(0, '127.0.0.1', r));
  return srv;
}
// An untrusted page (the mockup, or a page from outside the checkout and the Board): bodies, a map of each name to its
// bytes as read or drawn once before the browser started, each alone at /<name> over 127.0.0.1, under a CSP that runs
// no script and sandboxes the page. Any other path is a 404, so the page reads no other file of the host.
const INERT_CSP = "script-src 'none'; sandbox";
async function serveInert(bodies) {
  const srv = http.createServer((req, res) => {
    const name = req.url.slice(1);
    if (req.method !== 'GET' || !req.url.startsWith('/') || !Object.hasOwn(bodies, name)) { res.writeHead(404); res.end(); return; }
    res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'content-security-policy': INERT_CSP, 'x-content-type-options': 'nosniff', 'cache-control': 'no-store' });
    res.end(bodies[name]);
  });
  await new Promise((r) => srv.listen(0, '127.0.0.1', r));
  return srv;
}
// The Board draws the active panels after data.js, sometimes only after a second read of /part.
const NOFEED = 'delete window.WebSocket;';
const settle = (wait, broken) => `(async () => {
  const t = Date.now();
  const main = () => document.querySelector('main');
  const tab = () => new URL(location.href).searchParams.get('tab');
  const termReady = () => {
    if (tab() !== 'terminal') return false;
    const tv = document.getElementById?.('term-view'), fr = document.getElementById?.('term-frame');
    return Boolean(tv && !tv.hidden && fr && fr.contentDocument?.readyState === 'complete' && fr.contentDocument.getElementById('btn-pulse'));
  };
  const drawn = () => main()?.dataset.drawn || (termReady() ? 'terminal/default' : '');
  const missingRow = () => main()?.querySelector('.panel:not([data-ct-off]) [data-missing]')?.dataset.missing;
  while (${wait && !broken} && !drawn() && !missingRow() && !main()?.querySelector('[data-state="error"]:not([data-ct-off])') && Date.now() - t < 20000)
    await new Promise((r) => setTimeout(r, 50));
  await document.fonts.ready;
  await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  const height = Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0);
  if (!${wait}) return { height };
  const panels = window.DASH?.panels, curTab = tab();
  const tests = panels?.tests?.data, declined = panels?.declined?.data;
  const missing = missingRow() || (curTab === 'tests' && !tests?.testsRev && !Array.isArray(tests?.tests?.files) ? 'panels.tests.data.tests.files'
    : curTab === 'selfheals' && !declined?.healParts && !Array.isArray(declined?.heals) ? 'panels.declined.data.heals' : '');
  const drawError = !!main()?.querySelector('.panel:not([data-ct-off]) [data-draw-error]');
  return { height, drawn: drawn(), missing, drawError, text: (main()?.innerText || document.body.innerText).trim() };
})()`;
// One picture in a tab of its own. With inert (an untrusted page), scripts are off in the tab and each request to another
// origin than the page's own loopback one fails, both set before the page is asked for; a call the browser refuses
// throws before Page.navigate, so the mockup is never shown with less, and its height is read from the layout, so
// nothing runs in its page. Else (the page) its scripts run, and with wait it reads its snapshot as settle() says.
const clickSpec = process.env.SHOTS_CLICK || '';
const clickFor = (pi) => {
  if (!clickSpec) return '';
  const m = /^(\d+):([\s\S]+)$/.exec(clickSpec);
  if (!m) return clickSpec;
  return Number(m[1]) === pi ? m[2] : '';
};
const clickStep = (sel) => `(async () => {
  const parts = ${JSON.stringify(sel)}.split('>>').map((s) => s.trim());
  if (parts.length > 2 || parts.some((s) => !s)) throw new Error('invalid SHOTS_CLICK selector');
  const docOf = () => {
    if (parts.length === 1) return document;
    const fr = document.querySelector(parts[0]);
    return fr && fr.contentDocument?.readyState === 'complete' ? fr.contentDocument : null;
  };
  const btnSel = parts[parts.length - 1];
  const t = Date.now();
  let doc = null, btn = null;
  while (Date.now() - t < 10000) {
    doc = docOf();
    btn = doc ? doc.querySelector(btnSel) : null;
    if (btn) break;
    await new Promise((r) => setTimeout(r, 50));
  }
  if (!btn) throw new Error('SHOTS_CLICK target not found: ' + ${JSON.stringify(sel)});
  const prev = new Set(doc.querySelectorAll('iframe'));
  const noticeEl = doc.getElementById('pulse-notice'), authEl = doc.getElementById('pulse-auth');
  const noticeWasHidden = !noticeEl || noticeEl.hidden, authWasHidden = !authEl || authEl.hidden;
  const pulsePane = doc.getElementById('pulse-pane'), pulseWasHidden = !pulsePane || pulsePane.hidden;
  btn.click();
  const openedPulse = Boolean(pulsePane && pulseWasHidden && !pulsePane.hidden);
  const t2 = Date.now();
  let ready = false;
  while (Date.now() - t2 < 10000) {
    const added = [...doc.querySelectorAll('iframe')].filter((f) => !prev.has(f));
    const notice = doc.getElementById('pulse-notice'), auth = doc.getElementById('pulse-auth');
    if (notice && !notice.hidden && (openedPulse || noticeWasHidden))
      return { error: 'Pulse error: ' + (notice.innerText || notice.textContent || 'notice shown').trim() };
    if (auth && !auth.hidden && (openedPulse || authWasHidden))
      return { error: 'Pulse auth required: ' + (auth.innerText || auth.textContent || 'sign-in shown').trim() };
    if (added.length && added.every((f) => {
      const d = f.contentDocument;
      return d?.readyState === 'complete' && ((d.querySelector('main')?.innerText || d.body?.innerText || '').trim().length > 0);
    })) {
      await added[0].contentDocument.fonts.ready;
      ready = true;
      break;
    }
    if (!openedPulse && !added.length) {
      ready = true;
      break;
    }
    await new Promise((r) => setTimeout(r, 50));
  }
  if (!ready) return { error: 'SHOTS_CLICK timed out waiting for iframe after ' + ${JSON.stringify(sel)} };
  await document.fonts.ready;
  await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  return { height: Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0) };
})()`;
async function shoot(b, url, name, width, { wait = false, inert = false, click = '' } = {}) {
  const { targetId } = await b.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId: s } = await b.send('Target.attachToTarget', { targetId, flatten: true });
  await b.send('Page.enable', {}, s);
  const failures = new Set(), rows = new Set(), requests = new Map();
  let broken = false;
  if (wait) {
    const failed = (url, type, why) => {
      failures.add(`${url} (${why})`);
      // The live host alone supplies the heartbeat and control time limits. Neither draws a view.
      const at = new URL(url);
      if (type === 'Script' && !['/bundle/limits.js', '/alive.js'].includes(at.pathname)) broken = true;
    };
    b.on('Network.requestWillBeSent', s, ({ requestId, request }) => requests.set(requestId, request.url));
    b.on('Network.responseReceived', s, ({ response, type }) => {
      const at = new URL(response.url);
      if (at.pathname === '/part' && response.status >= 400) rows.add(partKey(at));
      if (response.status >= 400) failed(response.url, type, response.status);
    });
    b.on('Network.loadingFailed', s, ({ requestId, type, errorText }) => {
      if (requests.has(requestId)) failed(requests.get(requestId), type, errorText);
    });
    b.on('Runtime.exceptionThrown', s, ({ exceptionDetails: e }) => {
      broken = true;
      failures.add(`${e.url}:${e.lineNumber + 1} ${e.exception?.description || e.text}`);
    });
    await b.send('Network.enable', {}, s);
    await b.send('Runtime.enable', {}, s);
  }
  if (inert) {
    const own = new URL(url).origin;
    await b.send('Emulation.setScriptExecutionDisabled', { value: true }, s);
    b.on('Fetch.requestPaused', s, ({ requestId, request }) => {
      let ok = false;
      try { ok = new URL(request.url).origin === own; } catch { ok = false; }
      (ok ? b.send('Fetch.continueRequest', { requestId }, s) : b.send('Fetch.failRequest', { requestId, errorReason: 'BlockedByClient' }, s)).catch(() => {});
    });
    await b.send('Fetch.enable', { patterns: [{ urlPattern: '*' }] }, s);
  }
  if (wait) {
    await b.send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: 'reduce' }] }, s);
    await b.send('Page.addScriptToEvaluateOnNewDocument', { source: NOFEED }, s);
  }
  await b.send('Emulation.setDeviceMetricsOverride', { width, height: 900, deviceScaleFactor: 1, mobile: false }, s);
  const loaded = b.once('Page.loadEventFired', s);
  const nav = await b.send('Page.navigate', { url }, s);
  if (nav.errorText) throw new Error(`${url} did not load: ${nav.errorText}`);
  await loaded;
  let tall;
  if (inert) { const m = await b.send('Page.getLayoutMetrics', {}, s); tall = (m.cssContentSize || m.contentSize || {}).height; }
  else {
    const { result, exceptionDetails } = await b.send('Runtime.evaluate', { expression: settle(wait, broken), awaitPromise: true, returnByValue: true }, s);
    if (exceptionDetails) throw new Error(`${url}: ${result.description || exceptionDetails.text}`);
    const view = result.value;
    tall = view.height;
    if (view.drawError) broken = true;
    if (wait && (!view.drawn || view.missing || broken)) {
      const keys = [view.missing, ...rows].filter(Boolean);
      process.stderr.write(`shots: ${url} at ${width}px did not draw. ${keys.length ? 'Check snapshot keys ' + keys.join(', ') : ''}\n${view.text}\n${[...failures].join('\n')}\n`);
      await b.send('Target.closeTarget', { targetId });
      return broken ? 8 : 7;
    }
    if (click) {
      const cr = await b.send('Runtime.evaluate', { expression: clickStep(click), awaitPromise: true, returnByValue: true }, s);
      if (cr.exceptionDetails) throw new Error(`${url} click ${click}: ${cr.result.description || cr.exceptionDetails.text}`);
      const clicked = cr.result.value || {};
      if ((wait && broken) || clicked.error) {
        process.stderr.write(`shots: ${url} at ${width}px click ${click} failed.${clicked.error ? ' ' + clicked.error : ''}\n${[...failures].join('\n')}\n`);
        await b.send('Target.closeTarget', { targetId });
        return broken ? 8 : 7;
      }
      tall = clicked.height;
    }
  }
  const h = Math.max(1, Math.min(H, Math.ceil(Number(tall) || 1)));
  await b.send('Emulation.setDeviceMetricsOverride', { width, height: h, deviceScaleFactor: 1, mobile: false }, s);
  const shot = await b.send('Page.captureScreenshot', { format: 'png' }, s);
  fs.writeFileSync(path.join(out, `${name}-${width}.png`), Buffer.from(shot.data, 'base64'));
  await b.send('Target.closeTarget', { targetId });
}

// Playwright's own flags where they matter: --password-store=basic and --use-mock-keychain, or the first page over
// http waits about 25 s for the desktop's keyring; srgb, so a colour is the same on every host.
// Each page runs its scripts only when shots() found it trusted (shotstrusted()). Any other page, such as a generated
// mockup given as the page, is shot as the mockup is.
// The mockup's views as its scripts drew them (drawn(), in mockup-diff.mjs's locked-down child, as its compare runs
// it), with no code of the mockup left in them: once loaded, then in each
// view the child's walk opens (each stage and tab, a locked stage once a button unlocks it). They are mockup.html, then
// mockup-<n>.html, each named on stderr with its clicks; their names go, one a line, to <out>.views, which shots()
// reads to check and print the pictures. Bug: the browser shot the mockup's file with its scripts off, so a mockup its
// scripts draw showed empty, and a stage that only a click opens, as the Plan mockup's Decisions and Mockup lab, was
// never pictured. Only static mockups can use the fallback in shotViews().
let views;
try {
  const got = shotViews(mockup);
  views = got.views;
  if (got.note) process.stderr.write(`shots: note: ${got.note}\n`);
} catch (e) { process.stderr.write(`shots: the mockup: ${e.message}\n`); process.exit(1); }
const names = views.map((v, n) => (n ? `mockup-${n}` : 'mockup'));
const bodies = Object.fromEntries(views.map((v, n) => [names[n], v.html]));
for (const [n, v] of views.entries()) {
  if (n) process.stderr.write(`shots: ${names[n]} is the mockup after a click on ${v.clicks.map((c) => JSON.stringify(c)).join(', then ')}\n`);
}
fs.writeFileSync(`${out}.views`, `${names.join('\n')}\n`);
const child = spawn(bin, ['--headless', '--no-sandbox', '--remote-debugging-port=0', `--user-data-dir=${profile}`, '--no-first-run',
  '--no-default-browser-check', '--password-store=basic', '--use-mock-keychain', '--disable-background-networking',
  '--disable-component-update', '--disable-extensions', '--disable-dev-shm-usage', '--force-color-profile=srgb',
  '--disable-gpu', '--hide-scrollbars', '--mute-audio', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
let srv = null; let msrv = null; let connected = false;
try {
  const b = await connect(await listening(child));
  connected = true;
  msrv = await serveInert(Object.fromEntries(Object.entries(bodies).map(([k, v]) => [`${k}.html`, v])));
  for (const name of names) {
    for (const w of W) await shoot(b, `http://127.0.0.1:${msrv.address().port}/${name}.html`, name, w, { inert: true });
  }
  for (const [pi, pg] of pages.entries()) {
    const pRun = (trustList[pi] ?? '') === '1';
    const pname = pi ? `page-${pi}` : 'page';
    // The address part gets dock=closed when its query has no dock part, so the Board's pictures show the page, not the
    // Needs you dock drawn over it at 390 px (parts/ct-shell.js); a caller's dock part (dock=open to picture the dock) is
    // kept. Other pages keep their address. A #fragment stays after the query.
    const { file, at: given } = address(pg);
    const pageBody = fs.readFileSync(file);
    const board = boardPage(pageBody.toString());
    const source = data || (board && path.join(path.dirname(file), 'data.js'));
    const cut = given.indexOf('#');
    const query = cut < 0 ? given : given.slice(0, cut);
    const at = !board || /[?&]dock([=&]|$)/.test(query) ? given
      : (query === '' || query === '?' ? '?dock=closed' : `${query}&dock=closed`) + (cut < 0 ? '' : given.slice(cut));
    let url = pathToFileURL(file).href + at;
    srv?.close(); srv = null;
    if (!pRun) {
      srv = await serveInert({ 'page.html': pageBody });
      url = `http://127.0.0.1:${srv.address().port}/page.html`;
    } else if (source) {
      srv = await serve(path.dirname(file), snapshotOf(source));
      url = `http://127.0.0.1:${srv.address().port}/${encodeURIComponent(path.basename(file))}${at}`;
    }
    for (const w of W) {
      const failure = await shoot(b, url, pname, w, pRun ? { wait: board, click: clickFor(pi) } : { inert: true });
      if (failure) process.exitCode = Math.max(process.exitCode || 0, failure);
    }
  }
  await b.send('Browser.close').catch(() => {});
} catch (e) {
  process.stderr.write(`shots: ${e.message}\n`);
  process.exitCode = connected ? 1 : 9;
} finally {
  srv?.close(); msrv?.close();
  child.kill('SIGKILL');
}
process.exit(process.exitCode ?? 0);
EOF
# The checks before a run: <page file> <mockup-diff.mjs> <snapshot or ''> <1: refuse the Board's page, or ''>. Exit 11
# with the fault on stderr when snapshotOf() refuses the snapshot, 10 when boardPage() takes the page, 0 when neither,
# else 1.
SHOTS_CHECK='import fs from "node:fs"; import { pathToFileURL } from "node:url";
const [page, diffjs, data, board] = process.argv.slice(1);
const { boardPage, snapshotOf } = await import(pathToFileURL(diffjs).href);
if (data) try { snapshotOf(data, true); } catch (e) { process.stderr.write(e.message); process.exit(11); }
process.exit(board && boardPage(fs.readFileSync(page, "utf8")) ? 10 : 0);'

# 0 when <page file> may run its scripts in the browser: it is a file of the project, either by where it is (its real
# path, links followed, is in the checkout shots runs in, <worktree>, and outside the state folder) or by its bytes
# (they are a file that the primary checkout's HEAD holds, or a file of a Board folder that shotsboards names, as each
# page of the installed Board is, in whatever folder the Board was installed, whether the project carries the Board or
# not). Never by what its text says, which a generated page can make say anything. Any other page,
# such as a card's mockup copy (<worktree>.mockup.html) or a stored mockup ($MOCKUPS, in the state folder), may be
# generated, so it is shot as the mockup is. Else 1.
shotstrusted() { # <page file> <worktree>
  local f w s b d n g
  f=$(p_realpath "$1") && w=$(p_realpath "$2") && s=$(p_realpath "$ST") && [ -n "$f" ] && [ -n "$w" ] && [ -n "$s" ] || return 1
  [[ $f == "$w/"* ]] && [[ $f != "$s/"* ]] && return 0
  b=$(git -C "$MAIN" hash-object --no-filters -- "$f" 2>/dev/null) && [ -n "$b" ] || return 1
  git -C "$MAIN" ls-tree -r HEAD 2>/dev/null | awk -v b="$b" '$2 == "blob" && $3 == b { f = 1 } END { exit !f }' && return 0
  n=$(wc -c < "$f") || return 1
  while IFS= read -r d; do
    [ -d "$d" ] || continue
    while IFS= read -r -d '' g; do cmp -s -- "$f" "$g" && return 0; done < <(find "$d" -type f -size "${n// /}c" -print0 2>/dev/null)
  done < <(shotsboards)
  return 1
}
# The Board folders a project with no Board of its own installs its page from (dashboard.sh), one a line: the one of
# the plugin that the Board's user service runs, which may be another plugin version than this engine's (the
# dashboard.sh of this machine's service file: the Mac's launchd agent, else the systemd unit, read by board_service_
# in conveyor/guards/lib/board-open.sh, the reader board_dir_ uses), then the one beside this engine. A service file that
# is missing, names no dashboard.sh or names more than one line adds no line, and the other OS's service file is not
# read.
shotsboards() {
  local s
  s=$(bash -c '. "$1" && board_service_' shots "${BASH_SOURCE[0]%/*}/../guards/lib/board-open.sh" 2>/dev/null) || s=''
  [[ $s != /*/dashboard.sh ]] || printf '%s\n' "${s%/*/*}/dashboard"
  [ -z "${HERE:-}" ] || printf '%s\n' "$HERE/../.claude/dashboard"
}

shotsdue() { [ "$SECONDS" -ge "$SHOTS_DUE" ]; } # slot_take's stop (SLOT_STOP): the slot's wait has passed
shotsusage() { echo "usage: conveyor.sh shots <mockup.html> <page.html>[?<address>]... [--data <snapshot.json>]" >&2; }
shotsend() { # <pg> <w> <tmp>
  local n
  if [ -n "$1" ]; then
    kill -KILL -- -"$1" 2>/dev/null
    for ((n = 0; n < 50; n++)); do kill -0 -- -"$1" 2>/dev/null || break; sleep 0.1; done
  fi
  [ -z "$2" ] || kill -KILL -- -"$2" 2>/dev/null
  [ -z "$3" ] || rm -rf "$3"
}
# Check before waiting and again at start. The subshell releases the count lock on every return.
shotscount() ( # <dir> <check|start|refund>
  local dir=$1 cfd n=0
  { mkdir -p "$dir" && exec {cfd}>>"$dir/count" && flock "$cfd"; } 2>/dev/null || { echo "shots: $dir/count cannot be written; no pictures taken" >&2; return 1; }
  # An empty file (including one just created) means no runs.
  [ ! -s "$dir/count" ] || { n=$(head -n 1 "$dir/count") && [[ $n =~ ^[0-9]{1,6}$ ]]; } \
    || { echo "shots: $dir/count, line 1, is '${n:0:40}', not a count of runs; no pictures taken" >&2; return 5; }
  if [ "$2" = refund ]; then
    [ "$n" -gt 0 ] && echo $((10#$n - 1)) > "$dir/count" || { echo "shots: cannot refund the run in $dir/count" >&2; return 1; }
    return 0
  fi
  [ "$n" -lt "$SHOTS_MAX" ] || { echo "shots: this card has run shots $n times, the most a card may; no pictures taken" >&2; return 5; }
  [ "$2" != check ] || return 0
  # Clear in place only for an admitted run. The folder may be a bind mount inside buildersandbox().
  if [ -d "$dir/shots" ]; then
    find "$dir/shots" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null \
      || { echo "shots: $dir/shots cannot be cleared; no pictures taken" >&2; return 1; }
  fi
  echo $((10#$n + 1)) > "$dir/count" || { echo "shots: $dir/count cannot be written; no pictures taken" >&2; return 1; }
)
# Run the browser step inside a scratch folder that shots()'s trap removes if killed.
shotsrun() { # <lfd> <bin> <tmp> <mockup> <data> <run> <dir> <page...>
  local lfd=$1 bin=$2 tmp=$3 m=$4 data=$5 run=$6 dir=$7 out=$3/new prof=$3/profile sm='' rc f n wd i names=() pages=("${@:8}")
  if ! mkdir -p "$out" "$prof"; then
    exec {lfd}>&-; echo "shots: $out cannot be made; no pictures taken" >&2; return 1
  fi
  # A slot waited for SHOTS_WAIT seconds at most, as the lock is: a full pool never holds the lock with no end.
  SHOTS_DUE=$((SECONDS + SHOTS_WAIT))
  if ! { slot_pool && { [ -n "$SLOT_HOME" ] || { SLOT_STOP=shotsdue slot_take && sm=1; }; }; }; then
    exec {lfd}>&-; echo "shots: no test slot came free in $SHOTS_WAIT s; no pictures taken" >&2; return 1
  fi
  # The browser step and its time limit's watcher, each a process group of its own (set -m), so the watcher ends the
  # step's whole group, and the watcher, holding neither the lock nor the slot, goes with its own.
  set -m
  ( { [ -z "$sm" ] || slot_mine; } && shotscount "$dir" start &&
    shotsbrowse "$bin" "$out" "$prof" "$m" "${pages[0]}" "$data" "$run" "${pages[@]:1}" ) & pg=$!
  ( exec {lfd}>&- </dev/null >/dev/null 2>&1; [ -z "${SLOT_FD:-}" ] || exec {SLOT_FD}>&-; [ -z "${SLOT_CAPFD:-}" ] || exec {SLOT_CAPFD}>&-
    sleep "$SHOTS_LIMIT"; : > "$out.late"; kill -TERM -- -"$pg"; sleep 5; kill -KILL -- -"$pg" ) & w=$!
  set +m
  wait "$pg"; rc=$?
  # The lock goes only once nothing of the step is left: a process of its group outlives it otherwise.
  kill -KILL -- -"$pg" 2>/dev/null; for ((n = 0; n < 50; n++)); do kill -0 -- -"$pg" 2>/dev/null || break; sleep 0.1; done
  kill -KILL -- -"$w" 2>/dev/null; wait "$w" 2>/dev/null
  pg='' w=''
  # The browser returns 7 for missing rows or a readiness timeout, 8 for a script failure, 9 if it never started.
  local partial=0
  if [ "$rc" = 7 ] || [ "$rc" = 9 ]; then shotscount "$dir" refund || echo 'shots: the failed run still counts' >&2; fi
  if [ "$rc" = 7 ] || [ "$rc" = 8 ]; then
    partial=1
    rc=0
  fi
  rm -rf "$prof"; exec {lfd}>&-
  [ -z "$sm" ] || slot_free
  if [ -e "$out.late" ]; then echo "shots: the browser passed $SHOTS_LIMIT s; no pictures taken" >&2; return 4; fi
  [ "$rc" != 5 ] || return 5
  # The mockup's views, as the browser step named them in <out>.views: mockup first, then mockup-<n>, one a line. Any
  # other line, or no file, is a failed step.
  [ "$rc" != 0 ] || { mapfile -t names < "$out.views"; } 2>/dev/null || rc=1
  [ "$rc" != 0 ] || [ "${names[0]-}" = mockup ] || rc=1
  for f in "${names[@]}"; do [[ $f =~ ^mockup(-[0-9]{1,3})?$ ]] || rc=1; done
  rm -f "$out.views"
  names+=(page)
  for ((i = 1; i < ${#pages[@]}; i++)); do names+=("page-$i"); done
  for wd in $SHOTS_WIDTHS; do for f in "${names[@]}"; do
    [ -s "$out/$f-$wd.png" ] || [[ $partial == 1 && $f =~ ^page(-[0-9]{1,3})?$ ]] || rc=1
  done; done
  if [ "$rc" != 0 ]; then echo "shots: the browser took no pictures (exit $rc); no pictures taken" >&2; return 1; fi
  if ! mkdir -p "$dir/shots"; then
    echo "shots: $dir/shots cannot be written; no pictures taken" >&2; return 1
  fi
  for f in "${names[@]}"; do for wd in $SHOTS_WIDTHS; do
    [ -s "$out/$f-$wd.png" ] || continue
    mv -f "$out/$f-$wd.png" "$dir/shots/$f-$wd.png" \
      || { find "$dir/shots" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null; echo "shots: $dir/shots cannot be written; no pictures taken" >&2; return 1; }
  done; done
  for f in "${names[@]}"; do for wd in $SHOTS_WIDTHS; do
    if [ -s "$dir/shots/$f-$wd.png" ]; then echo "$dir/shots/$f-$wd.png"; fi
  done; done
  return "$partial"
}
# The run: see the head of this file. Exit 0 with the paths printed (the mockup's, those of each other view of it in
# order, then the page's), else 1 to 6. A partial run prints the paths it kept.
shots() { # <mockup> <page[?address]>... [--data <snapshot>]
  local m p data='' wt dir bin f lk lfd='' rc pg='' w='' tmp='' nb why run='' pages=() runs=()
  if [ $# -ge 2 ] && [ "${@: -2:1}" = --data ]; then
    data=${@: -1}; set -- "${@:1:$#-2}"
  fi
  [ $# -ge 2 ] || { shotsusage; return 2; }
  m=$1; shift
  # conveyor.sh has moved to the main checkout by now: a relative path is of the folder it was called from (CALLED).
  [[ $m == /* ]] || m=$CALLED/$m; [ -z "$data" ] || [[ $data == /* ]] || data=$CALLED/$data
  for p in "$@"; do
    [ "$p" != --data ] || { shotsusage; return 2; }
    [[ $p == /* ]] || p=$CALLED/$p
    pages+=("$p")
  done
  for f in "$m" ${data:+"$data"}; do
    [ -f "$f" ] && [ -r "$f" ] || { echo "shots: $f is not a file that can be read; no pictures taken" >&2; return 2; }
  done
  # The Board's page (it loads app.js, which reads data.js) opened from disk has no data.js: its pictures would show
  # the loading page or "could not read" and not the change, so it is refused before it uses a run. The rule is
  # mockup-diff.mjs's boardPage(), which its compare refuses by too: exit 10 is the Board's page, 0 another page. A page
  # with a data.js beside it (the installed Board, which the Board publishes with its data) reads that file from disk,
  # so it is not refused. Bug: the installed Board was refused though it shows its data. A snapshot is read with
  # snapshotOf() whatever the page is (exit 11). Bug: a page shot with no scripts took a snapshot with no panels object.
  for p in "${pages[@]}"; do
    f=${p%%[?#]*}
    [ -f "$f" ] && [ -r "$f" ] || { echo "shots: $f is not a file that can be read; no pictures taken" >&2; return 2; }
    nb=''; [ -n "$data" ] || [ -f "$(dirname "$f")/data.js" ] || nb=1
    if [ -n "$data$nb" ]; then
      rc=0; why=$(node --input-type=module -e "$SHOTS_CHECK" "$f" "$HERE/../.claude/scripts/mockup-diff.mjs" "$data" "$nb" 2>&1 >/dev/null < /dev/null) || rc=$?
      case $rc in
        0) ;;
        11) echo "shots: ${why:0:300}; no pictures taken" >&2; return 2 ;;
        10) echo "shots: $f is the Board's page, which shows no data with no --data <snapshot.json>; no pictures taken" >&2; return 2 ;;
        *) echo "shots: $f cannot be read as a page (exit $rc); no pictures taken" >&2; return 2 ;;
      esac
    fi
  done
  wt=$(git -C "$CALLED" rev-parse --show-toplevel 2>/dev/null) && [ -n "$wt" ] || { echo "shots: $CALLED is in no worktree; no pictures taken" >&2; return 2; }
  for p in "${pages[@]}"; do
    if shotstrusted "${p%%[?#]*}" "$wt"; then runs+=(1); else runs+=(0); fi
  done
  run=$(IFS=,; printf '%s' "${runs[*]}")
  bin=$(shotsbin) || { echo "shots: no browser on this host" >&2; return 6; }
  dir=$wt.shots.d
  shotscount "$dir" check || return $?
  lk=${HOST%/*}/machine/shots.lock
  # buildersandbox creates the lock before Codex starts. flock only needs an open descriptor.
  { if [ -f "$lk" ]; then exec {lfd}<"$lk"; else mkdir -p "${lk%/*}" && exec {lfd}>>"$lk"; fi; } 2>/dev/null || {
    echo "shots: the lock $lk cannot be opened; no pictures taken" >&2; return 1; }
  if ! flock -w "$SHOTS_WAIT" "$lfd"; then
    exec {lfd}>&-; echo "shots: another card holds the browser; no pictures taken" >&2; return 3
  fi
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-shots.XXXXXX") \
    || { exec {lfd}>&-; echo "shots: a temporary folder cannot be made; no pictures taken" >&2; return 1; }
  # Remove the scratch folder and stop the browser group if killed (e.g. a card command timeout).
  trap 'shotsend "$pg" "$w" "$tmp"' EXIT; trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP
  rc=0; shotsrun "$lfd" "$bin" "$tmp" "$m" "$data" "$run" "$dir" "${pages[@]}" || rc=$?
  shotsend "$pg" "$w" "$tmp"; trap - EXIT TERM INT HUP
  return "$rc"
}
[ "${1-}" != shots ] || { . "$HERE/lib/slots.sh" || exit 1; shots "${@:2}"; exit; }
