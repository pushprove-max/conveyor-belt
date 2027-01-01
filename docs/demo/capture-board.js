// SPDX-License-Identifier: Apache-2.0
// Records the demo's Board beats (4 to 9 of the twelve in index.html), and the README's Belt 3D clip, from the real
// Board page (.claude/dashboard), served on localhost from the mock timeline (timeline.js) and driven in headless Chrome.
// Usage: node capture-board.js <out dir>   writes beat4.mp4 ... beat8.mp4, tests.mp4, and belt3d.mp4 with
// belt3d.json (the clip's seconds its card details open and close) there (ffmpeg on PATH). belt3d.mp4 is filmed frame
// by frame on the page's clock (frame-clock.js), 30 frames a second, cut to the Belt 3D panel.
// Nothing here reads a real Conveyor: the page's feed (/ws/feed), data.js and its control actions (POST /control) are
// all answered from timeline.js, and the server listens on 127.0.0.1 only.
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import puppeteer from 'puppeteer';
import { WebSocketServer } from 'ws';
import { address, ready, SEL, testAnswer, testOpened, testRow, testTab } from './board-views.js';
import { film, installClock } from './frame-clock.js';
import { clisAnswer, shortIds, termAnswer, termSockets } from './terminal.js';
import { BELT3D, createTimeline, DONE_WHEN, ISSUES, PLAN_DRAFTS, PLAN_SHOT_SVG, PLAN_TALK, plansFixture, TEST_ANSWERS } from './timeline.js';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const VIEW = path.resolve(HERE, '..', '..', '.claude', 'dashboard');
const OUT = path.resolve(process.argv[2] || path.join(HERE, 'build', 'captures'));
const W = 1280, H = 800;
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml' };

// The story clock: t0 at the wall time wall0, running at speed story seconds a wall second. While filmed (the Belt 3D
// clip), the page is fed by the film alone, each frame's snapshot at that frame's story second.
export const story = { tl: null, t0: 0, wall0: Date.now(), speed: 1, filmed: false };
const now = () => story.t0 + ((Date.now() - story.wall0) / 1000) * story.speed;
export function setClock(t0, speed = 1) { story.t0 = t0; story.wall0 = Date.now(); story.speed = speed; }

function serve(req, res, feeds) {
  const url = new URL(req.url, 'http://127.0.0.1');
  if (req.method === 'POST' && url.pathname === '/control') {
    let body = '';
    req.on('data', (c) => { body += c; });
    req.on('end', () => {
      let m = {};
      try { m = JSON.parse(body); } catch (e) { m = {}; }
      const r = story.tl.act(m.action, m.args, now());
      const head = { 'Content-Type': 'text/plain', 'X-Answered-At': String(Math.ceil(Date.now() / 1000)) };
      if (r instanceof Error) { res.writeHead(409, head); res.end(r.message); return; }
      res.writeHead(200, head); res.end(typeof r === 'string' ? r : JSON.stringify(r));
      push(feeds);
    });
    return;
  }
  // The Terminal page's API (terminal*.js), from terminal.js: sessions, each one's chat, the socket's ticket.
  if (url.pathname.startsWith('/api/terms')) {
    const answer = termAnswer(url.pathname);
    if (answer) { res.writeHead(200, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' }); res.end(JSON.stringify(answer)); return; }
  }
  // The signed-in check the Terminal page makes before it loads its Pulse dock.
  if (url.pathname === '/me') { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end('{"username":"admin","role":"admin"}'); return; }
  // The Add project wizard's first read (parts/project-wizard-create.js).
  if (url.pathname === '/api/projects/options') {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ home: '/home/dev', folderBase: '/home/dev/projects', starters: ['empty'], questions: [], copiesHere: false, github: { installed: true, signedIn: true, account: 'example' } }));
    return;
  }
  if (url.pathname === '/api/projects/logins') { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end('{"logins":[]}'); return; }
  // System › AI CLIs (parts/health-clis.js): the versions and the Compact at limits, from terminal.js.
  if (req.method === 'GET' && url.pathname === '/api/clis') { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(clisAnswer())); return; }
  if (url.pathname === '/data.js') { res.writeHead(200, { 'Content-Type': 'text/javascript' }); res.end(`window.DASH = ${JSON.stringify(story.tl.snapshot(now()))};`); return; }
  if (url.pathname === '/alive.js') { res.writeHead(200, { 'Content-Type': 'text/javascript' }); res.end(`window.DASH_ALIVE = ${JSON.stringify({ at: new Date().toISOString().replace(/\.\d{3}Z$/, 'Z'), view: null })};`); return; }
  // The older entries (none), the GitHub checks' setup (none made) and the accounts (the default alone), so that no
  // view says it could not read them.
  const none = { '/history': { panels: {} }, '/api/github-checks/state': { data: {} }, '/api/accounts/list': { ok: true, accounts: {} } }[url.pathname];
  if (none) { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(none)); return; }
  // A card's Done-when items, as the Board server's donewhen answers them (the Card Inspector's Done when tab).
  if (url.pathname === '/donewhen') {
    const dw = DONE_WHEN[url.searchParams.get('card')];
    res.writeHead(dw ? 200 : 502, { 'Content-Type': dw ? 'application/json' : 'text/plain' });
    res.end(dw ? JSON.stringify(dw) : 'the demo has no Done-when items of this card');
    return;
  }
  // Plan workspace mock API routes (parts/plan-*.js): list, draft, talk, reference screenshots, open issues and mockup source.
  if (req.method === 'GET' && url.pathname === '/api/plans') {
    res.writeHead(200, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store', 'X-Plan-Access': 'write', 'X-Plan-Release': 'write' });
    res.end(JSON.stringify(plansFixture()));
    return;
  }
  if (req.method === 'GET' && url.pathname === '/api/plans/issues') {
    const issues = Object.entries(ISSUES).map(([n, title]) => ({ number: Number(n), title, labels: [{ name: Number(n) === 47 ? 'P1' : 'P2' }], body: `Track work for ${title}.` }));
    res.writeHead(200, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
    res.end(JSON.stringify({ issues }));
    return;
  }
  const planMatch = /^\/api\/plans\/([0-9a-f]{12})\/(draft|talk|shots\/[^/]+)$/.exec(url.pathname);
  if (req.method === 'GET' && planMatch) {
    const [, id, sub] = planMatch;
    if (sub === 'draft') {
      const d = PLAN_DRAFTS[id];
      res.writeHead(d ? 200 : 404, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
      res.end(d ? JSON.stringify(d) : 'null');
      return;
    }
    if (sub === 'talk') {
      res.writeHead(200, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
      res.end(JSON.stringify(PLAN_TALK[id] || { messages: [] }));
      return;
    }
    if (sub.startsWith('shots/')) {
      res.writeHead(200, { 'Content-Type': 'image/svg+xml', 'Cache-Control': 'no-store' });
      res.end(PLAN_SHOT_SVG);
      return;
    }
  }
  if (req.method === 'GET' && url.pathname === '/plan/mockup') {
    res.writeHead(200, { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store' });
    res.end('<body style="background:#fff;color:#1c2330;font:16px system-ui;padding:24px"><section><h1>Webhook Retry Backoff</h1><p>evt_30a2 &middot; 503 &middot; next try in 1 min 48 s</p><button>Replay</button></section></body>\n');
    return;
  }
  // The page's own files, and nothing outside its folder.
  const rel = url.pathname === '/' ? 'index.html' : url.pathname === '/pulse' || url.pathname === '/pulse/' ? 'pulse.html' : url.pathname === '/terminal' ? 'terminal.html' :decodeURIComponent(url.pathname.slice(1));
  const file = path.resolve(VIEW, rel);
  if (!file.startsWith(VIEW + path.sep) || !fs.existsSync(file) || !fs.statSync(file).isFile()) { res.writeHead(404); res.end(); return; }
  res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream', 'Cache-Control': 'no-store' });
  fs.createReadStream(file).pipe(res);
}
// The feed: the whole snapshot again, as the real feed's first message gives it, each time the clock moves on.
function push(feeds) {
  const msg = JSON.stringify(['snapshot', story.tl.snapshot(now())]);
  for (const socket of feeds) socket.send(msg);
}

export const sleep = (ms) => new Promise((r) => { setTimeout(r, ms); });
const until = async (t) => { while (now() < t) await sleep(40); };

// A recording of the page: screenshots as fast as they come, each held for the wall time until the next, made into
// <name>.mp4 at 30 frames a second. (Puppeteer's screencast holds a stale first frame while the page is still.)
// With length, the shots' times are scaled so the clip lasts exactly length seconds: a beat's clicks take longer on a
// busy machine, and the composition cuts each beat at a fixed time, so a clip of any other length loses its end.
function record(page, name, length) {
  const dir = fs.mkdtempSync(path.join(OUT, `.${name}-`));
  const shots = [];
  let stopped = false;
  const loop = (async () => {
    while (!stopped) {
      const at = Date.now(), file = path.join(dir, `${String(shots.length).padStart(5, '0')}.png`);
      await page.screenshot({ path: file });
      shots.push({ file, at });
    }
  })();
  const marks = {};
  return {
    // A moment of the clip by name (mark(name) as it happens), written to <name>.json at stop as the clip's seconds.
    mark(m) { marks[m] = Date.now(); },
    async stop() {
      stopped = true;
      await loop;
      const end = Date.now();
      const k = length ? (length * 1000) / (end - shots[0].at) : 1;
      if (Object.keys(marks).length) {
        fs.writeFileSync(path.join(OUT, `${name}.json`), `${JSON.stringify(Object.fromEntries(Object.entries(marks).map(([m, at]) => [m, Math.round(((at - shots[0].at) * k) / 10) / 100])))}\n`);
      }
      const list = shots.map((s, i) => `file '${s.file}'\nduration ${((((shots[i + 1] ? shots[i + 1].at : end) - s.at) * k) / 1000).toFixed(3)}`);
      fs.writeFileSync(path.join(dir, 'list.txt'), `${list.join('\n')}\nfile '${shots[shots.length - 1].file}'\n`);
      const r = spawnSync('ffmpeg', ['-loglevel', 'error', '-y', '-f', 'concat', '-safe', '0', '-i', path.join(dir, 'list.txt'), '-vf', 'fps=30,format=yuv420p',
        '-c:v', 'libx264', '-crf', '16', path.join(OUT, `${name}.mp4`)], { stdio: 'inherit' });
      fs.rmSync(dir, { recursive: true, force: true });
      if (r.status !== 0) throw new Error(`ffmpeg could not make ${name}.mp4`);
    },
  };
}

// One beat: a fresh timeline and page at story second t0, recorded while act(page) runs; with length, the clip is
// fitted to that many seconds (record), which is then its section's data-duration in index.html. height: the
// window's, H unless a beat needs more. view: the Board's view it opens (board-views.js VIEWS).
async function beat(browser, base, name, { t0, speed = 1, view = 'live', scroll = null, length = 0, height = H }, act) {
  story.tl = createTimeline();
  setClock(t0, speed);
  const ctx = await browser.createBrowserContext();
  const page = await ctx.newPage();
  await page.setViewport({ width: W, height, deviceScaleFactor: 1 });
  await page.emulateMediaFeatures([{ name: 'prefers-color-scheme', value: 'dark' }]);
  // The page is ready once its first data is drawn (ready()).
  await page.goto(address(base, view), { waitUntil: 'load' });
  await page.waitForSelector(ready(view));
  if (scroll) await page.evaluate((sel) => { const el = document.querySelector(sel); if (el) window.scrollTo(0, el.getBoundingClientRect().top + window.scrollY - 12); }, scroll);
  await sleep(400);
  setClock(t0, speed);
  const rec = record(page, name, length);
  // A beat that fails stops its recording first, so its own error is the one reported, not the closed page's.
  try { await act(page, rec); } catch (e) { await rec.stop().catch(() => {}); throw e; }
  await rec.stop();
  await ctx.close();
}
// A pointer drawn on the page (headless Chrome records none) glides to the element, which is then clicked, picked
// from or given a key. The page may draw the element again at each feed message, so each of these finds it afresh
// by its selector and clicks where it is, never through a handle kept from before.
async function point(page, sel) {
  await page.waitForSelector(sel, { visible: true });
  await page.$eval(sel, (e) => e.scrollIntoView({ block: 'center' }));
  await sleep(150);
  const box = await page.$eval(sel, (e) => { const r = e.getBoundingClientRect(); return { x: r.x, y: r.y, width: r.width, height: r.height }; });
  return glide(page, box.x + box.width / 2, box.y + box.height / 2);
}
// The pointer, an arrow with its tip on the point x, y of the window, glides there. Not a ring: over a button's words
// OCR read a ring as an at sign inside a word, and make.sh's privacy check took that for an email and wrote nothing.
// pause: the wait for the glide (a filmed beat waits in frames).
async function glide(page, x, y, pause = () => sleep(450)) {
  await page.evaluate((x, y) => {
    let p = document.getElementById('demo-pointer');
    if (!p) {
      p = document.createElement('div');
      p.id = 'demo-pointer';
      p.innerHTML = '<svg width="20" height="28" viewBox="0 0 20 28"><path d="M1 1v22l6-5 4 9 4-2-4-9h8z" fill="#facc15" stroke="#111" stroke-width="1.5" stroke-linejoin="round"/></svg>';
      Object.assign(p.style, { position: 'fixed', zIndex: 99999, width: '20px', height: '28px', pointerEvents: 'none', transition: 'left 0.35s ease, top 0.35s ease',
        left: `${x}px`, top: `${y + 160}px` });
      document.body.append(p);
    }
    requestAnimationFrame(() => { p.style.left = `${x}px`; p.style.top = `${y}px`; });
  }, x, y);
  await pause();
  return { x, y };
}
const click = async (page, sel) => { const { x, y } = await point(page, sel); await page.mouse.click(x, y); await sleep(350); };
const key = async (page, sel, k) => { await point(page, sel); await page.focus(sel); await page.keyboard.press(k); await sleep(350); };
const pick = async (page, sel, value) => { await point(page, sel); await page.select(sel, value); await sleep(400); };

// The README's Belt 3D clip, filmed frame by frame on the page's clock (frame-clock.js): each frame is 1/FPS s of the
// floor's motion whatever the machine's load, as a screencast, which drops frames when the machine is busy, was not.
// Each frame is a PNG of the Belt 3D panel alone, piped to ffmpeg.
const FPS = 30;
async function belt3d(browser, base) {
  const { from, to, speed: pace, click: aim } = BELT3D;
  const tl = createTimeline();
  story.tl = { act: tl.act, snapshot: (t) => shortIds(structuredClone(tl.snapshot(t))) };
  story.filmed = true;
  setClock(from, 0);
  const ctx = await browser.createBrowserContext();
  const page = await ctx.newPage();
  // Nothing is scrolled into view here: a scroll would jump in the GIF. The window is taller than the other beats',
  // so the details, which end at the floor's foot, show the card's cost under its review rounds.
  const height = 960;
  await page.setViewport({ width: W, height, deviceScaleFactor: 1 });
  await page.emulateMediaFeatures([{ name: 'prefers-color-scheme', value: 'dark' }]);
  const start = Date.now();
  await page.evaluateOnNewDocument(installClock, start);
  // The Needs you dock closed (dock=closed), so the floor has the page's whole width.
  await page.goto(`${address(base, 'belt3d')}&dock=closed`, { waitUntil: 'load' });
  // Each frame's snapshot, its times read from the page's clock (timeline.js counts them back from Date.now).
  const snapshot = (t, at) => {
    const wall = Date.now;
    Date.now = () => at;
    try { return JSON.stringify(story.tl.snapshot(t)); } finally { Date.now = wall; }
  };
  let pipe = null, clip = null;
  const shoot = async () => {
    const png = await page.screenshot({ type: 'png', clip });
    if (!pipe.stdin.write(png)) await new Promise((r) => { pipe.stdin.once('drain', r); });
  };
  const f = film(page, { fps: FPS, start, t0: from, speed: pace, snapshot, shoot });
  // The page loads its floor (three.js) on the wall's time; it is stepped until the floor is drawn, then a second more.
  for (let i = 0; !(await page.$(`${ready('belt3d')} ${SEL.belt3d} canvas`)); i += 1) {
    if (i > 200) throw new Error('belt3d: the floor was not drawn');
    await f.warm(1 / FPS);
    await sleep(50);
  }
  await f.warm(1);
  // The panel's box, in even pixels (the clip's video wants them), within the window.
  clip = await page.$eval('#panel-belt3d', (e, h) => {
    const r = e.getBoundingClientRect(), y = Math.max(0, Math.floor(r.y)), x = Math.max(0, Math.floor(r.x));
    return { x, y, width: Math.floor(r.width / 2) * 2, height: Math.floor((Math.min(h, r.bottom) - y) / 2) * 2 };
  }, height);
  pipe = spawn('ffmpeg', ['-loglevel', 'error', '-y', '-f', 'image2pipe', '-framerate', String(FPS), '-c:v', 'png', '-i', '-',
    '-vf', 'format=yuv420p', '-c:v', 'libx264', '-crf', '10', path.join(OUT, 'belt3d.mp4')], { stdio: ['pipe', 'inherit', 'inherit'] });
  const done = new Promise((r) => { pipe.on('close', r); });
  const wait = (sec) => () => f.wait(sec);
  try {
    await f.until(aim.at - 0.6 * pace);
    // A lane's labels are its name, its status, then one mark a pad (Build, Review, Fix, ...), each over its pad.
    const pad = await page.evaluate((n) => {
      let el = document.querySelector(`#panel-belt3d .b3-nm[data-issue="${n}"]`);
      for (let i = 0; el && i < 4; i += 1) el = el.nextElementSibling;
      const r = el && el.classList.contains('b3-mk') ? el.getBoundingClientRect() : null;
      return r && (r.x || r.y) ? { x: r.x + r.width / 2, y: r.y + r.height / 2 } : null;
    }, aim.issue);
    if (!pad) throw new Error(`belt3d: no Fix pad of #${aim.issue} on the floor at story second ${f.story().toFixed(1)}`);
    await glide(page, pad.x, pad.y, wait(0.45));
    await page.mouse.click(pad.x, pad.y);
    await f.wait(2 / FPS);
    if (!(await page.$('#panel-belt3d .b3-detail.open'))) throw new Error('belt3d: the click opened no details');
    // A lane that moved as the click came (a card landing) opens another card's details.
    const shown = await page.$eval('#panel-belt3d .b3-detail h2', (e) => e.textContent);
    if (!shown.includes(`#${aim.issue}`)) throw new Error(`belt3d: the click opened ${shown}, not #${aim.issue}`);
    f.mark('open');
    await f.wait(aim.openSec);
    // The three buttons of the details share the class b3-close: the × is the one labelled Close.
    const x = await page.$eval('#panel-belt3d .b3-detail .b3-close[aria-label="Close"]',(e) => { const r = e.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; });
    await glide(page, x.x, x.y, wait(0.45));
    // Marked as the × is clicked, the last moment the details are surely open.
    f.mark('close');
    await page.mouse.click(x.x, x.y);
    await f.wait(2 / FPS);
    if (await page.$('#panel-belt3d .b3-detail.open')) throw new Error('belt3d: the × did not close the details');
    await glide(page, x.x, x.y + 200, wait(0.45));
    await f.until(to);
  } finally {
    pipe.stdin.end();
    await done;
    story.filmed = false;
  }
  if (pipe.exitCode !== 0) throw new Error('ffmpeg could not make belt3d.mp4');
  fs.writeFileSync(path.join(OUT, 'belt3d.json'), `${JSON.stringify(f.marks)}\n`);
  await ctx.close();
}

// The Board's page served on 127.0.0.1 from the story (story.tl, set by the caller) and a headless Chrome: base, the
// page's address, and close(), which ends both. stills.js takes the README's pictures with them too.
export async function open() {
  const server = http.createServer((req, res) => serve(req, res, feeds.clients));
  const feeds = new WebSocketServer({ noServer: true });
  const terms = termSockets();
  server.on('upgrade', (req, sock, head) => {
    const to = req.url.startsWith('/ws/feed') ? feeds : terms;
    to.handleUpgrade(req, sock, head, (ws) => to.emit('connection', ws, req));
  });
  feeds.on('connection', (socket) => push([socket]));
  await new Promise((r) => { server.listen(0, '127.0.0.1', r); });
  const ticker = setInterval(() => { if (story.tl && !story.filmed) push(feeds.clients); }, 250);
  // --password-store=basic: Chrome never asks the desktop's keyring, which can hang a headless start. --no-sandbox:
  // Linux hosts that refuse unprivileged user namespaces (Ubuntu 23.10 and later) give Chrome no sandbox; it opens
  // only this script's own page on 127.0.0.1, as the hyperframes render does.
  const browser = await puppeteer.launch({ headless: true, args: ['--password-store=basic', '--no-first-run', '--no-sandbox', `--window-size=${W},${H}`] });
  return {
    base: `http://127.0.0.1:${server.address().port}`, browser,
    async close() { clearInterval(ticker); await browser.close(); terms.close(); feeds.close(); server.close(); },
  };
}

async function main() {
  fs.mkdirSync(OUT, { recursive: true });
  const { base, browser, close } = await open();
  try {
    if (process.env.DEMO_SHOT) {
      // A still of one view (a board-views.js VIEWS key) at one story second, to check the timeline:
      // DEMO_SHOT=<view>:<t> node capture-board.js <dir>
      const [view, t] = process.env.DEMO_SHOT.split(':');
      const to = address(base, view);
      story.tl = createTimeline(); setClock(Number(t), 0);
      const page = await browser.newPage();
      await page.setViewport({ width: W, height: H });
      await page.emulateMediaFeatures([{ name: 'prefers-color-scheme', value: 'dark' }]);
      await page.goto(to, { waitUntil: 'load' });
      await page.waitForSelector(ready(view));
      await sleep(1500);
      await page.screenshot({ path: path.join(OUT, `shot-${view}-${t}.png`), fullPage: true });
      return;
    }
    // DEMO_ONLY=belt3d records the README's Belt 3D clip alone.
    if (process.env.DEMO_ONLY === 'belt3d') { await belt3d(browser, base); return; }
    // 4. Live Floor: the cards move along the belt, the counters tick, #42 lands and its commit appears.
    await beat(browser, base, 'beat4', { t0: -1, speed: 1, scroll: SEL.belt }, async () => { await until(8.5); });
    // 5. #41's detail: review 1 finds a P1, the fix round runs, review 2 is clean, it lands. The page can trail the
    // story clock on a busy machine, so the clip ends only once the page shows #41 landed: on Live Floor › On the Belt,
    // its row goes from the belt once it has landed and pushed (Landed Today is another view).
    await beat(browser, base, 'beat5', { t0: 0, speed: 2, scroll: SEL.belt, length: 8.5 }, async (page) => {
      await page.evaluate((rows) => {
        const row = Array.from(document.querySelectorAll(rows)).find((li) => li.textContent.includes('#41'));
        const d = row && row.querySelector('details.track-detail');
        if (d) d.open = true;
      }, SEL.beltRows);
      await until(16.5);
      await page.waitForFunction((rows) => !Array.from(document.querySelectorAll(rows)).some((li) => li.textContent.includes('#41')), { timeout: 20000 }, SEL.beltRows);
      await sleep(500);
    });
    // 6. Needs you: #44 is blocked with its work kept; Retry (two clicks) in the Action Dock and it is back on the belt.
    await beat(browser, base, 'beat6', { t0: 2, speed: 0.6, length: 6 }, async (page) => {
      await sleep(1200);
      await click(page, SEL.retry);
      await click(page, SEL.retry);
      await sleep(1500);
      await point(page, SEL.beltTitle);
      await sleep(1800);
    });
    // 7. The controls: the cards-at-once setting changed, here to 6 (three clicks up, Rules › Belt), and the builder
    // model switched (Rules › Models), then on Queue › Held & Queued an issue held, then released (the arrow keys on
    // its card).
    await beat(browser, base, 'beat7', { t0: 3, speed: 0.3, view: 'rulesBelt', length: 9.5 }, async (page) => {
      await sleep(300);
      for (let i = 0; i < 3; i += 1) await click(page, SEL.capUp);
      await click(page, SEL.modelsGroup);
      await pick(page, SEL.builderModel, 'claude-opus-5-6');
      await click(page, SEL.builderSave);
      await sleep(300);
      await click(page, SEL.queueNav);
      await page.waitForSelector(ready('queue'));
      await sleep(500);
      await key(page, SEL.heldCard, 'ArrowLeft');
      await sleep(900);
      await key(page, SEL.heldCard, 'ArrowRight');
      await sleep(900);
    });
    // 8. Rules › Queue: P2 off (two clicks: it would skip queued issues) and on again, follow-ups on.
    await beat(browser, base, 'beat8', { t0: 3, speed: 0.3, view: 'rulesQueue', length: 6 }, async (page) => {
      await sleep(300);
      await click(page, SEL.ruleP2);
      await click(page, SEL.ruleP2);
      await sleep(900);
      await click(page, SEL.ruleP2);
      await sleep(600);
      await click(page, SEL.ruleFollowups);
      await sleep(1000);
    });
    // 9. Tests › File Explorer: each file's CPU s, median, last runs and status. A file slower than usual opens to its
    // runs, and Explain the slowdown runs and shows its answer; then Judge this test runs on a second file and shows its
    // verdict (timeline.js TEST_ANSWERS).
    await beat(browser, base, 'tests', { t0: 3, speed: 1, view: 'tests', length: 11 }, async (page) => {
      await sleep(1500);
      for (const [how, file] of Object.entries(TEST_ANSWERS).map(([how, a]) => [how, a.file])) {
        await click(page, testRow(file));
        await sleep(600);
        // Explain the slowdown is in the row's More menu; Judge is on the row.
        if (how === 'explain') { await click(page, testOpened(file,'[data-act="more"]')); await sleep(400); }
        await click(page, testOpened(file,`[data-act="${how}"]`));
        // The answer once the action ended; an ended Judge's is on the row's Judge tab, closed until clicked.
        await page.waitForSelector(testAnswer(file, how), { timeout: 20000 });
        if (testTab(how) !== 'overview') await click(page, testOpened(file, `[data-act="tab-${testTab(how)}"]`));
        await point(page, testAnswer(file, how));
        await sleep(1500);
      }
    });
    // The README's Belt 3D GIF (timeline.js BELT3D): the floor from story second from to to. At click the pointer
    // clicks #41's lane on its Fix pad, after review 1's finding; its details (six steps and times, review rounds,
    // cost) stay open openSec seconds, then close by their × and the belt goes on. The clip's seconds the details were
    // open (open, close) go to belt3d.json, where make.sh (belt3d-gif.sh) reads those frames.
    await belt3d(browser, base);
  } finally {
    await close();
  }
}
// Run as a command, not when stills.js imports open() from here.
if (process.argv[1] === fileURLToPath(import.meta.url)) main().catch((e) => { console.error(e); process.exit(1); });
