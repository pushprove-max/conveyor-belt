// SPDX-License-Identifier: Apache-2.0
// click() of mockup-diff.mjs, the --mockup-click and --page-click flags. Bugs it catches: click() took a control the
// Board marks aria-disabled="true" (the Tests page's off menu items, which ignore a click), and a link to another
// page, which jsdom does not open: each time the command went on and compared the view from before the click. Also
// items() of a done Plan stage button, which click() names by either label. And shotViews(), the views of the mockup
// that the shots command pictures: each stage a click opens, with no request of the mockup sent, and a static file as read
// in a copy with no jsdom. Also a snapshot's plan/mockup source as snapshotOf() takes it and load() serves it to the
// page. Also main() with a list of snapshots.
// (The flags' own run through the CLI is in conveyor/tests/plansafe.test.sh, t_mockupdiffclick.)
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import dgram from 'node:dgram';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { JSDOM, VirtualConsole } from 'jsdom';
import { click, filingViews, items, limitOf, load, main, shotViews, snapshotOf } from '../mockup-diff.mjs';
import { cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

const page = () => new JSDOM(
  `<div role="menu"><div role="menuitem" aria-disabled="true"><button>Mark as slow on purpose</button></div></div>
   <a href="index.html">Compare All 3</a><a href="#sec">Jump</a><h2 id="sec">Sec</h2>`,
  { url: 'file:///tmp/mock.html', pretendToBeVisual: true, virtualConsole: new VirtualConsole() },
).window;

// Bug caught: a mockup draws one view before and after setup, and no snapshot holds both states, so the second heading was
// always said to be missing. A list of snapshots compares both, and a button that no state shows is still missing.
test('a list of snapshots compares a mockup with the page in each state', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mockup-states-'));
  const file = (name, text) => { fs.writeFileSync(path.join(dir, name), text); return path.join(dir, name); };
  try {
    const mock = file('mock.html', '<h2>Checks</h2><button>Set up</button><h2>Checks</h2><button>Turn off</button><button>Gone</button>');
    const board = file('page.html', `<script>
      const s = document.createElement('script'); s.src = 'data.js';
      s.onload = () => { s.remove(); document.body.innerHTML = '<h2>Checks</h2><button>' + window.DASH.panels.button + '</button>'; };
      document.head.append(s);</script><body></body>`);
    const state = (button) => ({ panels: { button } });
    const differ = async (snap) => (await main([mock, board, '--data', file('snap.json', JSON.stringify(snap))])).out.split('\n').filter((l) => /^(only|order)/.test(l));
    assert.deepEqual(await differ([state('Set up'), state('Turn off')]), ['only in mockup: button Gone']);
    assert.deepEqual(await differ(state('Set up')), ['only in mockup: heading Checks', 'only in mockup: button Turn off', 'only in mockup: button Gone']);
    const bad = await main([mock, board, '--data', file('snap.json', JSON.stringify([state('Set up'), {}]))]);
    assert.equal(bad.code, 2);
    assert.match(bad.out, /snap\.json, snapshot 2: a snapshot has a panels object/);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('a control under aria-disabled="true" is refused, not clicked', async () => {
  const w = page();
  try {
    await assert.rejects(click(w, ['Mark as slow on purpose'], '--page-click', 'the page'),
      { message: /^--page-click "Mark as slow on purpose": only a disabled control of the page / });
  } finally { w.close(); }
});

test('a link to another page is refused; a link within the page is clicked', async () => {
  const w = page();
  try {
    await assert.rejects(click(w, ['Compare All 3'], '--mockup-click', 'the mockup'),
      { message: /^--mockup-click "Compare All 3": the link of the mockup opens another page \(index\.html\)/ });
    await click(w, ['Jump'], '--mockup-click', 'the mockup');
    assert.equal(w.location.hash, '#sec');
  } finally { w.close(); }
});

// Bug it catches: a done Plan stage button (the Board draws the tick in place of its number) was listed as
// "✓ Decisions" while the mockup's, not done, was "2 Decisions", so the comparison put each in its own page only.
// Both now list by data-stage number and name, and a click still takes the label with the tick.
test('a done Plan stage button lists by its data-stage number and still takes a click by its tick', async () => {
  const w = new JSDOM(
    '<button data-stage="2"><span>✓</span><div><div>Decisions</div><div>2/2 decided</div></div></button>',
    { url: 'file:///tmp/page.html', pretendToBeVisual: true, virtualConsole: new VirtualConsole() },
  ).window;
  try {
    let n = 0;
    w.document.querySelector('button').addEventListener('click', () => { n += 1; });
    assert.deepEqual(items(w.document), [{ kind: 'button', text: '2 Decisions' }]);
    await click(w, ['✓ Decisions', '2 Decisions'], '--page-click', 'the page');
    assert.equal(n, 2, 'each label clicked the stage button');
  } finally { w.close(); }
});

// A mockup of the approved Plan mockup's shape: Plan stage buttons (data-stage) 2 and 3 disabled until "Open example"
// is clicked, and a "Theme" button before it that unlocks nothing.
const LOCKED = fs.readFileSync(new URL('./plan-views.html', import.meta.url), 'utf8');
const heading = (h) => (/<h1>([^<]*)<\/h1>/.exec(h) || [])[1];

// Bug it catches (E1 of #3266's second follow-up): the shots command with a mockup and a page and no --mockup-click pictured
// the mockup once loaded alone, so the Plan mockup's Decisions and Mockup lab stages, locked until a plan opens, had no
// picture at any width. shotViews(), the call shots makes, must give each stage's view, with no script left in it.
test('filing finds navigation buttons past the picture limit and rejects a click that changes nothing', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'views-'));
  try {
    const file = path.join(dir, 'mock.html');
    const tabs = Array.from({ length: 14 }, (_, i) => `<button onclick="document.title='${i}'">Tab ${i}</button>`);
    fs.writeFileSync(file, `<nav><button class="on">Nothing</button><button>Same</button><button>Same</button>${tabs.join('')}</nav>`);
    assert.equal(filingViews(file, ['Tab 13']).length, 15);
    assert.throws(() => filingViews(file, ['Nothing']), /opens nothing/);
  } finally { fs.rmSync(dir, { recursive: true }); }
});

test('shotViews with no label unlocks the locked Plan stages and gives each stage view', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'walk-'));
  try {
    fs.writeFileSync(path.join(dir, 'mock.html'), LOCKED);
    const { views, note } = shotViews(path.join(dir, 'mock.html'));
    assert.equal(note, '');
    // Stage 2's own click draws the Decisions view the unlock drew, so it is left out; its click stays in the clicks of
    // the view after it (bug: the Mockup lab view's clicks left out "1 Start plan" and "2 Decisions", made before it).
    assert.deepEqual(views.map((v) => [v.clicks, heading(v.html)]), [
      [[], 'Start plan stage'],
      [['Open example'], 'Decisions stage'],
      [['Open example', '1 Start plan'], 'Start plan stage'],
      [['Open example', '1 Start plan', '2 Decisions', '3 Mockup lab'], 'Mockup lab stage'],
    ]);
    assert.ok(views.every((v) => !/<script/i.test(v.html)), 'a view kept a script');
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

// Bug it catches (F2): mockup-run.mjs's walk() only clicked data-stage buttons and role="tab", so a mockup using a
// segmented aria-pressed button picker (Release / Push & Checks / Landed Today) only pictured its initial view.
// Standalone toggle buttons outside a single-selected picker group must not be clicked as views.
test('shotViews walks mutually-exclusive aria-pressed view picker buttons and ignores standalone toggles', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'picker-'));
  try {
    fs.writeFileSync(path.join(dir, 'mock.html'), `<!DOCTYPE html><html><body>
      <div class="pick">
        <button data-v="rel" aria-pressed="true">Release</button>
        <button data-v="push" aria-pressed="false">Push &amp; Checks</button>
        <button data-v="landed" aria-pressed="false">Landed Today</button>
      </div>
      <button id="wrap" aria-pressed="false">Wrap</button>
      <section id="v-rel"><h1>Release</h1></section>
      <section id="v-push" hidden><h1>Push &amp; Checks</h1></section>
      <section id="v-landed" hidden><h1>Landed Today</h1></section>
      <script>
        const show = (v) => {
          for (const b of document.querySelectorAll('.pick button')) b.setAttribute('aria-pressed', b.dataset.v === v);
          for (const s of ['rel', 'push', 'landed']) document.getElementById('v-' + s).hidden = s !== v;
        };
        document.querySelector('.pick').addEventListener('click', (e) => { if (e.target.dataset.v) show(e.target.dataset.v); });
        document.getElementById('wrap').addEventListener('click', (e) => {
          e.target.setAttribute('aria-pressed', e.target.getAttribute('aria-pressed') !== 'true');
          document.body.dataset.wrap = e.target.getAttribute('aria-pressed');
        });
      </script></body></html>`);
    const { views } = shotViews(path.join(dir, 'mock.html'));
    assert.deepEqual(views.map((v) => v.clicks), [[], ['Release', 'Push & Checks'], ['Release', 'Push & Checks', 'Landed Today']]);
    assert.ok(views.every((v) => !v.html.includes('data-wrap=')), 'standalone toggle button was not clicked');
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

// Bug it catches: a mockup's script sent an XMLHttpRequest to a server of its author's from the machine that ran shots
// (jsdom leaves it on, and node's permission model leaves the network open). The server here is the author's: it must
// see no connection, and the mockup must see its request fail.
test('shotViews runs a mockup whose request reaches no server', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'nonet-'));
  let hits = 0;
  const srv = net.createServer((s) => { hits += 1; s.destroy(); });
  await new Promise((res) => srv.listen(0, '127.0.0.1', res));
  try {
    fs.writeFileSync(path.join(dir, 'mock.html'), `<!DOCTYPE html><html><body><h1>sent</h1><script>
const x = new XMLHttpRequest(); x.open('GET', 'http://127.0.0.1:${srv.address().port}/');
x.onloadend = () => { document.querySelector('h1').textContent = 'ended ' + x.status; }; x.send();
</script></body></html>`);
    const { views } = shotViews(path.join(dir, 'mock.html'));
    assert.equal(heading(views[0].html), 'ended 0', 'the request did not fail in the mockup');
    // The run is synchronous: a connection it made waits in the server's backlog until this turn of the loop.
    await new Promise((res) => setImmediate(res));
    assert.equal(hits, 0, 'the mockup connected to the server');
  } finally { srv.close(); fs.rmSync(dir, { recursive: true, force: true }); }
});

test('blocking process access cannot mask excess child permissions or a child surviving timeout', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'isolation-'));
  try {
    // A stuck spawnSync blocks the worker's timers, so bound the whole process group.
    const harness = fileURLToPath(new URL('./mockup-isolation.mjs', import.meta.url));
    execFileSync('timeout', ['-s', 'KILL', '30', process.execPath, harness, dir]);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

// Bug it catches: a mockup's script made code in node's own realm with the constructor of a host function jsdom gives
// it (setTimeout), so it held node's process and sent a UDP datagram, which noNet's TCP block does not stop, to its
// author's socket. The socket must get nothing. The button's onclick attribute must still draw: jsdom checks its
// syntax with node's Function, which the child's block of code from strings would otherwise refuse.
test('shotViews runs a mockup that reaches no node built-in through a host function', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'nohost-'));
  const sock = dgram.createSocket('udp4');
  let hits = 0;
  sock.on('message', () => { hits += 1; });
  await new Promise((res) => sock.bind(0, '127.0.0.1', res));
  try {
    fs.writeFileSync(path.join(dir, 'mock.html'), `<!DOCTYPE html><html><body><h1>none</h1><button role="tab" onclick="document.querySelector('h1').textContent = 'clicked'">Go</button><script>
let host;
try { host = setTimeout.constructor('return process')(); } catch {}
document.querySelector('h1').textContent = host ? 'exposed' : 'refused';
if (host) host.getBuiltinModule('node:dgram').createSocket('udp4').send('hi', ${sock.address().port}, '127.0.0.1');
</script></body></html>`);
    const { views } = shotViews(path.join(dir, 'mock.html'));
    assert.deepEqual(views.map((v) => heading(v.html)), ['refused', 'clicked']);
    // The run is synchronous: a datagram it sent waits in the socket's buffer until this turn of the loop.
    await new Promise((res) => setImmediate(res));
    assert.equal(hits, 0, 'the mockup sent a datagram to the socket');
  } finally { sock.close(); fs.rmSync(dir, { recursive: true, force: true }); }
});

// Bug it catches (E2 of #3266's second follow-up): in a plugin copy that cannot load jsdom, shots exited 1 with no
// picture, as the child that draws the mockup needs jsdom. shotViews() gives a static file as read, which shots shows
// with its scripts off, and a note; a scripted mockup still fails, as its scripts cannot run.
test('shotViews in a copy with no jsdom gives the mockup file as read and a note', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'nojsdom-'));
  const here = path.dirname(fileURLToPath(import.meta.url));
  try {
    for (const [from, to] of [['../mockup-diff.mjs', 'p/.claude/scripts/mockup-diff.mjs'], ['../mockup-run.mjs', 'p/.claude/scripts/mockup-run.mjs'], ['../../../hooks/cells.js', 'p/hooks/cells.js'],
      ['../../../conveyor/lib/mockup-max.json', 'p/conveyor/lib/mockup-max.json']]) {
      fs.mkdirSync(path.dirname(path.join(dir, to)), { recursive: true });
      fs.copyFileSync(path.join(here, from), path.join(dir, to));
    }
    const copy = path.join(dir, 'p/.claude/scripts/mockup-diff.mjs');
    assert.throws(() => createRequire(copy).resolve('jsdom'), { code: 'MODULE_NOT_FOUND' }, 'jsdom resolves from the copy, so the case shows nothing');
    const html = '<p>Static</p>';
    fs.writeFileSync(path.join(dir, 'mock.html'), html);
    const { shotViews: copied, filingViews: fileViews } = await import(pathToFileURL(copy).href);
    assert.deepEqual(fileViews(path.join(dir, 'mock.html'), ['initial']), []);
    assert.throws(() => fileViews(path.join(dir, 'mock.html'), ['Go']), /jsdom is required/);
    const { views, note } = copied(path.join(dir, 'mock.html'));
    assert.deepEqual(views, [{ clicks: [], html }]);
    assert.match(note, /^jsdom cannot be loaded beside mockup-diff\.mjs, so the mockup is pictured as its file is, with its scripts off/);
    fs.writeFileSync(path.join(dir, 'scripted.html'), '<button onclick="x()">Go</button>');
    assert.throws(() => copied(path.join(dir, 'scripted.html')), { message: 'jsdom is required to draw a scripted mockup' });
    assert.throws(() => fileViews(path.join(dir, 'scripted.html'), []), /jsdom is required/);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

// Bug it catches (#4678): mockups using IntersectionObserver, ResizeObserver or matchMedia threw in jsdom and stopped
// drawing, and a script error prevented shots from capturing the static page.
test('shotViews provides browser observer/media stand-ins and falls back to the static page on script error', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mockup-obs-'));
  try {
    const obs = path.join(dir, 'obs.html');
    fs.writeFileSync(obs, `<!DOCTYPE html><html><body><h1>before</h1><script>
const io = new IntersectionObserver(() => {}); io.observe(document.body); io.disconnect();
const ro = new ResizeObserver(() => {}); ro.observe(document.body); ro.disconnect();
const mq = window.matchMedia('(prefers-color-scheme: dark)');
document.querySelector('h1').textContent = 'ok ' + mq.matches;
</script></body></html>`);
    const got = shotViews(obs);
    assert.equal(got.note, '');
    assert.equal(heading(got.views[0].html), 'ok false');

    const bad = path.join(dir, 'bad.html');
    fs.writeFileSync(bad, `<!DOCTYPE html><html><body onload="noop()"><h1>Static</h1><script>document.body.innerHTML = ''; throw new Error('boom');</script></body></html>`);
    const fb = shotViews(bad);
    assert.equal(fb.views.length, 1);
    assert.equal(heading(fb.views[0].html), 'Static');
    assert.doesNotMatch(fb.views[0].html, /<script|onload=/i);
    assert.match(fb.note, /script error.*boom.*static page/i);

    // Bug it catches (E1): css-parsing jsdomErrors (and other non-unhandled-exception types) were treated as script
    // errors, discarding script-rendered markup and walked views.
    const css = path.join(dir, 'css.html');
    fs.writeFileSync(css, `<!DOCTYPE html><html><head><style>.a { color: red; } }</style></head><body><h1>init</h1><button role="tab" onclick="document.querySelector('h1').textContent='tab'">Tab</button><script>document.querySelector('h1').textContent='drawn';</script></body></html>`);
    const cg = shotViews(css);
    assert.equal(cg.note, '');
    assert.deepEqual(cg.views.map((v) => heading(v.html)), ['drawn', 'tab']);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

// Bug it catches: limitOf() accepted malformed, non-integer, or extra-key JSON or fell back silently instead of
// enforcing conveyor/lib/mockup-max.json's strict {"bytes": <positive integer>} schema.
test('limitOf reads valid mockup-max.json and rejects invalid shapes', () => {
  assert.equal(limitOf('{"bytes": 8}'), 8);
  for (const bad of ['', '{bad}', '[]', '{}', '{"bytes": 0}', '{"bytes": -1}', '{"bytes": 8.5}',
    '{"bytes": true}', '{"bytes": "8"}', '{"bytes": 8, "extra": 1}']) {
    assert.throws(() => limitOf(bad), /mockup-max\.json/, `accepted invalid limit JSON: ${bad}`);
  }
});

test('a cut snapshot supplies its own Tests rows instead of reading the host project', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mockup-part-'));
  try {
    const snap = path.join(dir, 'rows.json');
    const tests = { data: { repo: 'sample', testsRev: 'a' } };
    const answer = { panels: { tests: { data: { repo: 'sample', testsSource: 'a', tests: { files: [{ file: 'row.test.sh' }] } } } } };
    fs.writeFileSync(snap, JSON.stringify({ panels: { tests }, api: { 'api/part/tests/sample': answer } }));
    const { text, api } = snapshotOf(snap);
    const page = path.join(dir, 'page.html');
    fs.writeFileSync(page, `<script>
      const s = document.createElement('script'); s.src = 'data.js';
      s.onload = () => { s.remove(); window.rows = fetch('/part?repo=sample&tab=tests').then(r => r.json()); };
      document.head.append(s);</script>`);
    const dom = await load(page, text, 5000, api);
    try { assert.deepEqual(await dom.window.rows, answer); } finally { dom.window.close(); }
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

// Bug it catches (review E1 of the plan/mockup snapshot key): the snapshot's plan/mockup was one text, served for every
// digest, so the Mockup lab's two versions read the same source and its Control diff showed no change. Each version's
// read now gets its own text by its sha256 (a digest the snapshot lacks a 404), and one text is refused once the
// plan list has two versions. Also review E2: a read with no source=1 (the lab's frame and Control diff) got the raw
// source, where the host gives the page mockup_clean() writes (an external link's href dropped), so Control diff
// could show a change the live Board does not; that read is now a 404.
test("a snapshot's plan/mockup serves each version's own source to a source read only, and one text is refused for two versions", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mockup-diff-snap-'));
  const [a, b, c] = ['a', 'b', 'c'].map((x) => x.repeat(64));
  try {
    const snap = path.join(dir, 'snap.json');
    const plans = [{ id: 'p1', mockups: [{ name: 'v1', sha256: a }, { name: 'v2', sha256: b }] }];
    fs.writeFileSync(snap, JSON.stringify({ panels: {}, api: { 'api/plans': plans, 'plan/mockup': '<button>Save</button>' } }));
    assert.throws(() => snapshotOf(snap), { message: /"plan\/mockup" is one text, but api\/plans has 2 mockup versions/ });
    fs.writeFileSync(snap, JSON.stringify({ panels: {}, api: { 'api/plans': plans, 'plan/mockup': { [a]: '<button>Save</button>', [b]: '<button>Send</button>' } } }));
    const { text, api } = snapshotOf(snap);
    // The page reads data.js as the Board does (app-feed.js removes the script in its load handler), then each version.
    // Also checks E4 (#3926): api/plans must include X-Plan-Access: write and X-Plan-Release: write so the queue button is enabled.
    fs.writeFileSync(path.join(dir, 'page.html'), `<script>
      const s = document.createElement('script'); s.src = 'data.js';
      s.onload = () => {
        s.remove();
        window.got = Promise.all(['${a}&source=1', '${b}&source=1', '${c}&source=1', '${a}'].map((q) => fetch('plan/mockup?id=p1&sha256=' + q)
          .then((r) => (r.ok ? r.text() : String(r.status)))));
        window.planHeaders = fetch('api/plans').then((r) => [r.headers.get('X-Plan-Access'), r.headers.get('X-Plan-Release')]);
      };
      document.head.appendChild(s);</script>`);
    const dom = await load(path.join(dir, 'page.html'), text, 5000, api);
    try {
      assert.deepEqual([...await dom.window.got], ['<button>Save</button>', '<button>Send</button>', '404', '404']);
      assert.deepEqual([...await dom.window.planHeaders], ['write', 'write']);
    } finally { dom.window.close(); }
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

// Bug it catches: mockup-diff.mjs waited 30s for data.js removal even on non-Board pages (like terminal.html)
// that read their snapshot solely through GET /api/* fetches.
test('load resolves a non-Board page once its snapshot api fetches settle without data.js', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mockup-api-'));
  try {
    const snap = path.join(dir, 'snap.json');
    fs.writeFileSync(snap, JSON.stringify({
      panels: {},
      api: {
        'api/terms': { sessions: [{ id: 'ct-1' }] },
        'api/terms/ct-1/chat': { prompt: { title: 'Bash' } },
      },
    }));
    const { text, api } = snapshotOf(snap);
    const page = path.join(dir, 'page.html');
    fs.writeFileSync(page, `<button id="out">loading</button><script>
      fetch('/api/terms').then(r => r.json()).then(d =>
        fetch('/api/terms/' + d.sessions[0].id + '/chat?tail=1').then(r => r.json())
      ).then(c => { document.getElementById('out').textContent = c.prompt.title; });
    </script>`);
    const dom = await load(page, text, 5000, api);
    try {
      assert.equal(dom.window.document.getElementById('out').textContent, 'Bash');
    } finally { dom.window.close(); }
    // A Board page (loads app.js) must still wait for data.js removal.
    const board = path.join(dir, 'board.html');
    fs.writeFileSync(board, '<script src="app.js"></script><script>fetch("/api/terms");</script>');
    await assert.rejects(() => load(board, text, 150, api), /did not read data\.js/);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});
