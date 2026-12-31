// SPDX-License-Identifier: Apache-2.0
// jsdom tests for the in-pane page panel and framing probe cache on /terminal (#4570).
import assert from 'node:assert/strict';
import { cases, read, settle } from './dashboard-view.helpers.mjs';
import { bootTerminalPage, jsonResp } from './dashboard-view.terminal-helpers.mjs';

const test = cases(import.meta.url);
const SEVEN_DAYS_MS = 7 * 24 * 60 * 60 * 1000;

function sessionRow(overrides = {}) {
  return {
    id: 'ct-page1',
    name: 'conveyor-term-ct-page1',
    label: 'Foreman',
    cli: 'claude',
    role: 'foreman',
    repo: 'demo',
    chatSupported: true,
    dead: false,
    ...overrides,
  };
}

function bootPage({
  url = 'https://board.example/terminal',
  width = 390,
  mode = 'local',
  sessions = [sessionRow()],
  chatEvents = [],
  chatPrompt = null,
  frameCheckHandler = null,
  seedCache = null,
} = {}) {
  const ioList = [];
  const frameCalls = [];
  const winOpens = [];
  return {
    ioList,
    frameCalls,
    winOpens,
    ready: bootTerminalPage({
      url,
      width,
      setup(w) {
        const fakeCT = w.CT_TERM;
        for (const file of [
          'parts/ct-term-osc52.js',
          'parts/ct-term-search.js',
          'parts/ct-term-status.js',
          'parts/ct-term-links.js',
          'parts/ct-term-prefs.js',
          'parts/ct-term-webgl.js',
          'parts/ct-term-queue.js',
          'parts/ct-term.js',
        ]) {
          w.eval(read(file));
        }
        const realCT = w.CT_TERM;
        w.CT_TERM = Object.freeze({
          ...realCT,
          createTermAdapter: fakeCT.createTermAdapter,
        });
        w.open = (target, name, features) => {
          winOpens.push({ target, name, features });
          return null;
        };
        if (seedCache) {
          w.localStorage.setItem('conveyor-terminal-frame-check-1', JSON.stringify(seedCache));
        }
        w.IntersectionObserver = class FakeIntersectionObserver {
          constructor(cb) {
            this.cb = cb;
            this.targets = [];
            ioList.push(this);
          }
          observe(el) { this.targets.push(el); }
          unobserve(el) { this.targets = this.targets.filter((t) => t !== el); }
          disconnect() { this.targets = []; }
          revealAll() {
            const list = this.targets.slice();
            this.cb(list.map((target) => ({ target, isIntersecting: true })));
          }
        };
      },
      fetchHandler: (target, opts) => {
        const method = (opts && opts.method) || 'GET';
        if (target === '/api/terms' && method === 'GET') {
          return jsonResp({ mode, enrolled: true, unlocked: true, sessions, targets: [], foremen: [] });
        }
        if (target === '/api/terms/lock' && method === 'POST') {
          return jsonResp({ ok: true });
        }
        if (target === '/api/terms/unlock' && method === 'POST') {
          return jsonResp({ ok: true });
        }
        if (target.startsWith('/api/terms/') && method === 'DELETE') {
          return jsonResp({ ok: true });
        }
        if (target.startsWith('/api/terms/ct-page1/chat') && method === 'GET') {
          return jsonResp({ events: chatEvents, cursor: 'c1', reset: true, hasMore: false, beforeCursor: null, prompt: chatPrompt });
        }
        if (target.startsWith('/api/terms/ct-page2/chat') && method === 'GET') {
          return jsonResp({ events: [], cursor: 'c1', reset: true, hasMore: false, beforeCursor: null, prompt: null });
        }
        if (target.startsWith('/api/terms/frame-check?url=')) {
          frameCalls.push(target);
          if (frameCheckHandler) return frameCheckHandler(target);
          return jsonResp({ origin: 'https://allowed.example', allowed: true, reason: 'ok', checkedAt: Date.now() });
        }
        return jsonResp({});
      },
    }),
  };
}

async function openChat(page, id = 'ct-page1') {
  const doc = page.doc;
  const tab = [...doc.querySelectorAll('.gtab, [data-session-id]')].find((el) => el.dataset.sessionId === id);
  if (tab) tab.click();
  await settle();
  const chatBtn = doc.querySelector('#mobile-view-toggle button[data-view-mode="chat"], #view-toggle button[data-view-mode="chat"]');
  if (chatBtn) chatBtn.click();
  await settle();
  await settle();
}

test('classifyUrl handles files, board pages, http:, allowed/denied/unknown/expired https:', () => {
  // Bug (#4570, D1/D2/D3): classifyUrl must open files/Board/allowed https: in panel and send http:/denied/unknown/expired to new tab.
  const src = read('terminal-page.js');
  const mod = {};
  const fn = new Function('window', src);
  fn(mod);
  const api = mod.DASH_TERM_PAGE;
  const base = 'https://board.example';
  const now = 1_700_000_000_000;
  const cache = {
    'https://ok.example': { allowed: true, at: now - 1000 },
    'https://no.example': { allowed: false, at: now - 1000 },
    'https://old.example': { allowed: true, at: now - SEVEN_DAYS_MS - 1 },
  };
  assert.deepEqual(api.classifyUrl('/api/terms/ct-1/file?path=%2Ftmp%2Fa.ts&line=42#L42', base, cache, now), {
    kind: 'file',
    url: 'https://board.example/api/terms/ct-1/file?path=%2Ftmp%2Fa.ts&line=42#L42',
    origin: base,
    title: 'a.ts:42',
  });
  assert.equal(api.classifyUrl('/pulse', base, cache, now).kind, 'board');
  assert.equal(api.classifyUrl('/pulse/', base, cache, now).kind, 'board');
  assert.equal(api.classifyUrl('/PULSE/', base, cache, now).kind, 'board');
  assert.equal(api.classifyUrl('/pulse.html', base, cache, now).kind, 'board');
  assert.equal(api.classifyUrl('/terminal', base, cache, now).kind, 'board');
  assert.equal(api.classifyUrl('/terminal/', base, cache, now).kind, 'board');
  assert.equal(api.classifyUrl('/terminal.html', base, cache, now).kind, 'board');
  assert.equal(api.classifyUrl('/plan/mockup?repo=r&id=p', base, cache, now).kind, 'board');
  assert.equal(api.classifyUrl('/plan/mockup-live?repo=r&id=p&run=1&seq=1', base, cache, now).kind, 'board');
  // E2 (#4570): non-frameable Board routes and case/slash variants of /login must open in a new tab.
  assert.equal(api.classifyUrl('/', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('/guide.html', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('/index.html', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('/setup', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('/login?next=%2Fterminal', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('/login/', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('/LOGIN/', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('/login.html', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('/pulse/%2e%2e/index.html', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('http://plain.example/page', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('https://ok.example/doc', base, cache, now, 'Docs').kind, 'external');
  assert.equal(api.classifyUrl('https://ok.example/doc', base, cache, now, 'Docs').title, 'ok.example · Docs');
  assert.equal(api.classifyUrl('https://no.example/doc', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('https://unknown.example/doc', base, cache, now).kind, 'new-tab');
  assert.equal(api.classifyUrl('https://old.example/doc', base, cache, now).kind, 'new-tab');
  assert.equal(api.EXTERNAL_SANDBOX.includes('allow-top-navigation'), false);
  assert.equal(api.EXTERNAL_SANDBOX.includes('allow-scripts'), true);
  assert.equal(api.EXTERNAL_SANDBOX.includes('allow-same-origin'), true);
  assert.equal(api.EXTERNAL_SANDBOX.includes('allow-forms'), true);
  assert.equal(api.EXTERNAL_SANDBOX.includes('allow-popups'), true);
  assert.equal(api.EXTERNAL_SANDBOX.includes('allow-downloads'), true);
});

test('chat file link opens page panel and Close/Escape preserve scroll, typed text, and socket', async () => {
  // Bug (#4570, D1): clicking a file link in Chat must open .pane-page, and Close/Escape must restore exact state.
  const now = Date.now();
  const run = bootPage({
    chatEvents: [
      { id: 'e1', kind: 'assistant', text: 'See /tmp/report.md for details.', ts: new Date(now).toISOString(), rev: 1 },
    ],
  });
  const page = await run.ready;
  try {
    await openChat(page);
    const doc = page.doc;
    const pane = doc.querySelector('.pane[data-session-id="ct-page1"]');
    assert.ok(pane, 'pane should exist');
    const stream = pane.querySelector('.chat-stream');
    const composer = pane.querySelector('.chat-input');
    stream.scrollTop = 123;
    composer.value = 'draft reply';
    const wsBefore = page.sockets[0];
    const socketsCountBefore = page.sockets.length;

    const link = pane.querySelector('a.chat-file-link');
    assert.ok(link, 'file link should render in Chat');
    const ev = new page.w.MouseEvent('click', { bubbles: true, cancelable: true, button: 0 });
    link.dispatchEvent(ev);
    await settle();

    assert.equal(ev.defaultPrevented, true, 'plain click on file link opens panel instead of navigating');
    const panel = pane.querySelector('.pane-page');
    assert.ok(panel && !panel.hidden, 'page panel should be visible');
    assert.equal(panel.querySelector('.pane-page-title').textContent, 'report.md');
    const iframe = panel.querySelector('iframe.pane-page-iframe');
    assert.ok(iframe, 'iframe should be mounted');
    assert.equal(iframe.getAttribute('sandbox'), null, 'file route relies on server CSP sandbox');
    assert.equal(panel.querySelector('.pane-page-newtab').getAttribute('href'), iframe.getAttribute('src'));
    assert.equal(pane.querySelector('.pane-chat').inert, true, 'chat behind panel should be inert');

    // Close via Close button.
    panel.querySelector('.pane-page-close').click();
    await settle();
    assert.equal(panel.hidden, true, 'panel hides on Close');
    assert.equal(panel.querySelector('iframe'), null, 'iframe unmounts on Close');
    assert.equal(pane.querySelector('.pane-chat').inert, false, 'chat is interactive again');
    assert.equal(stream.scrollTop, 123, 'chat scroll position preserved');
    assert.equal(composer.value, 'draft reply', 'composer text preserved');
    assert.equal(page.sockets[0], wsBefore, 'session websocket kept');
    assert.equal(page.sockets.length, socketsCountBefore, 'no reconnect started');

    // Reopen and close via Escape.
    link.dispatchEvent(new page.w.MouseEvent('click', { bubbles: true, cancelable: true, button: 0 }));
    await settle();
    assert.equal(panel.hidden, false);
    doc.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    await settle();
    assert.equal(panel.hidden, true, 'Escape closes page panel');
  } finally {
    page.close();
  }
});

test('terminal links, modified clicks, external site verdicts, and IntersectionObserver probe cache', async () => {
  // Bug (#4570, D1/D2/D3): terminal file links open panel, denied/unknown/http:/modified go to new tab, probes cache 7d (not errors).
  const now = Date.now();
  let failProbe = false;
  const run = bootPage({
    width: 1280,
    seedCache: {
      'https://allowed.example': { allowed: true, at: now },
      'https://denied.example': { allowed: false, at: now },
    },
    chatEvents: [
      {
        id: 'e1',
        kind: 'assistant',
        text: '[Ok](https://allowed.example/p) [No](https://denied.example/p) [Unk](https://fresh.example/p) [Http](http://plain.example/p)',
        ts: new Date(now).toISOString(),
        rev: 1,
      },
    ],
    frameCheckHandler: () => {
      if (failProbe) return { ok: false, status: 502, json: async () => ({ allowed: false }) };
      return jsonResp({ origin: 'https://fresh.example', allowed: true, reason: 'ok', checkedAt: now });
    },
  });
  const page = await run.ready;
  try {
    await openChat(page);
    const pane = page.doc.querySelector('.pane[data-session-id="ct-page1"]');
    const links = [...pane.querySelectorAll('a.chat-link')];
    assert.equal(links.length, 4);
    const [okLink, noLink, unkLink, httpLink] = links;

    // Modified click keeps native browser behavior.
    const ctrlEv = new page.w.MouseEvent('click', { bubbles: true, cancelable: true, button: 0, ctrlKey: true });
    okLink.dispatchEvent(ctrlEv);
    assert.equal(ctrlEv.defaultPrevented, false, 'Ctrl-click must not be intercepted');

    // Allowed external site opens in sandboxed panel without allow-top-navigation.
    const okEv = new page.w.MouseEvent('click', { bubbles: true, cancelable: true, button: 0 });
    okLink.dispatchEvent(okEv);
    await settle();
    assert.equal(okEv.defaultPrevented, true);
    const panel = pane.querySelector('.pane-page');
    const iframe = panel.querySelector('iframe.pane-page-iframe');
    assert.equal(panel.hidden, false);
    assert.equal(iframe.getAttribute('referrerpolicy'), 'no-referrer');
    assert.equal(iframe.getAttribute('sandbox').includes('allow-top-navigation'), false);
    assert.equal(iframe.getAttribute('sandbox').includes('allow-scripts'), true);
    panel.querySelector('.pane-page-close').click();
    await settle();

    // Denied and unknown https: links are NOT prevented (open in new tab with no panel).
    for (const a of [noLink, unkLink]) {
      const ev = new page.w.MouseEvent('click', { bubbles: true, cancelable: true, button: 0 });
      a.dispatchEvent(ev);
      assert.equal(ev.defaultPrevented, false, `${a.href} must open in new tab`);
      assert.equal(panel.hidden, true, `panel must stay hidden for ${a.href}`);
    }
    // http: links route into the per-terminal Virtual Browser (#4666) without opening the page panel or frame-check.
    const httpEv = new page.w.MouseEvent('click', { bubbles: true, cancelable: true, button: 0 });
    httpLink.dispatchEvent(httpEv);
    assert.equal(httpEv.defaultPrevented, true, `${httpLink.href} must route to Virtual Browser`);
    assert.equal(panel.hidden, true, `page panel must stay hidden for ${httpLink.href}`);
    assert.equal(pane.querySelector('.pane-browser').hidden, false, `Virtual Browser must open for ${httpLink.href}`);
    pane.querySelector('.pane-browser .browser-tabs-right button:last-child').click();
    await settle();

    // IntersectionObserver probes only the uncached https: origin (fresh.example), once.
    assert.ok(run.ioList.length >= 1, 'IntersectionObserver should be created');
    for (const io of run.ioList) io.revealAll();
    await settle();
    assert.equal(run.frameCalls.length, 1, 'should probe only uncached https: site');
    assert.ok(run.frameCalls[0].includes(encodeURIComponent('https://fresh.example/p')));
    const saved = JSON.parse(page.w.localStorage.getItem('conveyor-terminal-frame-check-1'));
    assert.equal(saved['https://fresh.example'].allowed, true);

    // Terminal file link opens panel (including defaultPrevented mousedown from ct-term-links.js); denied/modified open window.open().
    assert.equal(page.w.DASH_TERM_PAGE.openFromTerminal('ct-page1', '/api/terms/ct-page1/file?path=%2Ftmp%2Fx.md', { button: 0, defaultPrevented: true }), true);
    assert.equal(panel.hidden, false);
    panel.querySelector('.pane-page-close').click();
    assert.equal(page.w.DASH_TERM_PAGE.openFromTerminal('ct-page1', 'https://denied.example/doc', { button: 0, defaultPrevented: true }), false);
    assert.equal(panel.hidden, true);
    assert.equal(page.w.DASH_TERM_PAGE.openFromTerminal('ct-page1', '/api/terms/ct-page1/file?path=%2Ftmp%2Fx.md', { button: 0, defaultPrevented: true, metaKey: true }), false);

    // Failed probe is NOT persisted in 7-day localStorage cache.
    failProbe = true;
    await page.w.DASH_TERM_PAGE.probeUrl('https://flaky.example/page');
    const saved2 = JSON.parse(page.w.localStorage.getItem('conveyor-terminal-frame-check-1'));
    assert.equal(saved2['https://flaky.example'], undefined, 'failed probe must not be cached for 7 days');
  } finally {
    page.close();
  }
});

test('terminal links probe visible wrapped and OSC 8 https: links and open on prevented mousedown', async () => {
  // Bug (#4570, E1/E3): terminal left-click passes defaultPrevented mousedown to openFromTerminal,
  // and visible https: links in the terminal must be probed without mousemove (for phones and unhovered clicks).
  const src = read('parts/ct-term-links.js');
  const pageSrc = read('terminal-page.js');
  const probed = [];
  const opened = [];
  const timers = [];
  const renderListeners = [];
  const scrollListeners = [];
  const winListeners = new Map();
  const doc = {
    createElement: () => ({ className: '', hidden: true, style: {}, setAttribute() {}, remove() {} }),
    body: { appendChild() {} },
    addEventListener() {},
    removeEventListener() {},
  };
  const win = {
    location: { origin: 'https://board.example' },
    URL,
    MouseEvent: class MouseEvent { constructor(type, init) { Object.assign(this, init, { type }); } },
    setTimeout: (fn) => { timers.push(fn); return timers.length; },
    clearTimeout: () => {},
    addEventListener: (t, fn) => winListeners.set(t, fn),
    removeEventListener: () => {},
    DASH_TERM_PAGE: {
      probeUrl: (href, sid) => probed.push({ href, sid }),
      openFromTerminal: null,
    },
  };
  // Load real terminal-page.js to verify isModifiedClick accepts ct-term-links's defaultPrevented mousedown.
  new Function('window', pageSrc)(win);
  const pageMod = win.DASH_TERM_PAGE;
  win.DASH_TERM_PAGE = {
    probeUrl: (href, sid) => probed.push({ href, sid }),
    isModifiedClick: pageMod.isModifiedClick,
  };
  new Function('window', src)(win);

  const lines = [
    { text: 'Check https://wrapped.example/path/', isWrapped: false, cells: [] },
    { text: 'continue here', isWrapped: true, cells: [] },
    { text: 'Also http://plain.example/no and https://board.example/pulse', isWrapped: false, cells: [] },
    { text: 'OSC', isWrapped: false, cells: [{ extended: { urlId: 7 } }, { extended: {} }] },
  ];
  const screenHandlers = new Map();
  const screen = {
    contains: () => true,
    addEventListener: (t, fn) => screenHandlers.set(t, fn),
    removeEventListener: () => {},
  };
  const oscLink = {
    text: 'https://osc.example/doc',
    range: { start: { x: 1, y: 4 }, end: { x: 3, y: 4 } },
    id: 7,
  };
  const term = {
    rows: 4,
    cols: 40,
    buffer: {
      active: {
        viewportY: 0,
        length: lines.length,
        getLine: (i) => {
          const l = lines[i];
          if (!l) return null;
          return {
            isWrapped: l.isWrapped,
            translateToString: (trim) => (trim ? l.text.trimEnd() : l.text),
            getCell: (x) => l.cells[x] || { extended: {} },
          };
        },
      },
    },
    _core: {
      screenElement: screen,
      _linkProviderService: { linkProviders: [] },
      _linkifier: {
        value: {
          _isMouseOut: true,
          _lastMouseEvent: null,
          _lastBufferCell: { x: 1, y: 4 },
          _currentLink: { link: oscLink },
          _handleMouseMove() { this._lastBufferCell = { x: 1, y: 4 }; },
        },
      },
      _selectionService: { shouldForceSelection: () => false },
      _oscLinkService: { getLinkData: (id) => (id === 7 ? { uri: 'https://osc.example/doc' } : null) },
    },
    clearSelection() {},
    onRender: (fn) => { renderListeners.push(fn); return { dispose() {} }; },
    onScroll: (fn) => { scrollListeners.push(fn); return { dispose() {} }; },
  };
  const state = { sessionId: 'ct-t1', disposed: false, win, doc, disposables: [] };
  const listen = (_s, target, type, fn) => {
    if (target === screen) screenHandlers.set(type, fn);
    if (target === doc && type === 'mouseup') doc._mouseup = fn;
  };
  const safeLinkUrl = (raw) => (/^https?:\/\//i.test(raw) ? raw : null);
  const linkUrlRegex = /(https?|HTTPS?|file|FILE):[/]{2}[^\s"'!*(){}|\\^<>`]*[^\s"':,.!?{}|\\^~[\]`()<>]/;
  win.CT_TERM_LINKS.install(
    state,
    term,
    listen,
    (_s, ev, uri) => {
      // Simulate ct-term.js calling openFromTerminal with the down event from ct-term-links.js.
      opened.push({ uri, defaultPrevented: ev.defaultPrevented, isModified: pageMod.isModifiedClick(ev) });
    },
    () => {},
    safeLinkUrl,
    (sid, p) => `/api/terms/${sid}/file?path=${encodeURIComponent(p)}`,
    linkUrlRegex,
  );
  // Flush scheduled viewport scan with zero mousemove events.
  while (timers.length) timers.shift()();
  assert.deepEqual(
    probed.map((p) => p.href),
    ['https://wrapped.example/path/continue', 'https://osc.example/doc'],
    'visible wrapped plain-text and OSC 8 https: links must be probed without mousemove',
  );
  assert.equal(probed[0].sid, 'ct-t1');
  assert.equal(probed[1].sid, 'ct-t1');

  // Simulate desktop mousedown -> mouseup on the link: defaultPrevented must NOT make isModifiedClick true.
  const down = {
    button: 0,
    type: 'mousedown',
    target: screen,
    defaultPrevented: false,
    stopImmediatePropagation() {},
    preventDefault() { this.defaultPrevented = true; },
  };
  screenHandlers.get('mousedown')(down);
  assert.equal(down.defaultPrevented, true, 'ct-term-links prevents default on mousedown');
  doc._mouseup({ button: 0, type: 'mouseup', target: screen, stopImmediatePropagation() {} });
  assert.deepEqual(opened, [{ uri: 'https://osc.example/doc', defaultPrevented: true, isModified: false }]);
});

test('page panel blocks Question card keyboard shortcuts while open and still closes on Escape', async () => {
  // Bug (#4570, E6): pressing 1 while .pane-page is open over a Chat Question card must not toggle choice 1 behind it.
  const now = Date.now();
  const run = bootPage({
    width: 1280,
    chatEvents: [
      { id: 'e1', kind: 'assistant', text: 'Open /tmp/report.md', ts: new Date(now).toISOString(), rev: 1 },
    ],
    chatPrompt: {
      id: 'pick:p1',
      rev: 1,
      kind: 'pick',
      cli: 'foreman',
      title: 'Pick one',
      command: '',
      body: 'Choose option',
      choices: [
        { id: '1', label: 'Alpha', description: '' },
        { id: '2', label: 'Beta', description: '' },
      ],
      multiSelect: true,
      allowOther: false,
    },
  });
  const page = await run.ready;
  try {
    await openChat(page);
    const pane = page.doc.querySelector('.pane[data-session-id="ct-page1"]');
    const firstOpt = pane.querySelector('.chat-prompt-opt .chat-prompt-opt-hit');
    assert.ok(firstOpt, 'Question card option should render');
    assert.equal(firstOpt.getAttribute('aria-checked'), 'false');

    const link = pane.querySelector('a.chat-file-link');
    link.dispatchEvent(new page.w.MouseEvent('click', { bubbles: true, cancelable: true, button: 0 }));
    await settle();
    const panel = pane.querySelector('.pane-page');
    assert.equal(panel.hidden, false);

    panel.querySelector('.pane-page-close').dispatchEvent(
      new page.w.KeyboardEvent('keydown', { key: '1', bubbles: true, cancelable: true }),
    );
    assert.equal(firstOpt.getAttribute('aria-checked'), 'false', 'key 1 behind open page panel must not toggle option');

    panel.querySelector('.pane-page-close').dispatchEvent(
      new page.w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }),
    );
    await settle();
    assert.equal(panel.hidden, true, 'Escape still closes page panel');
  } finally {
    page.close();
  }
});

test('probeUrl drops answers after lock, 403, or tab close and retries after unlock', async () => {
  // Bug (#4570, E7): probeUrl must ignore stale answers after lock/close and never permanently suppress origins on 401/403/lock.
  const now = Date.now();
  const pending = new Map();
  let mode = 'defer';
  const run = bootPage({
    width: 1280,
    mode: 'admin-mfa',
    sessions: [sessionRow({ id: 'ct-page1', label: 'One' }), sessionRow({ id: 'ct-page2', label: 'Two' })],
    frameCheckHandler: (target) => {
      const url = decodeURIComponent(target.split('url=')[1]);
      if (mode === '403') {
        return { ok: false, status: 403, json: async () => ({ allowed: false }) };
      }
      if (mode === 'ok') {
        return jsonResp({ origin: new URL(url).origin, allowed: true, reason: 'ok', checkedAt: now });
      }
      return new Promise((resolve) => { pending.set(url, resolve); });
    },
  });
  const page = await run.ready;
  try {
    // 1. Open ct-page1 so it is in state.tabs.
    await openChat(page, 'ct-page1');

    // 2. Probe fails with 403 before lock -> NOT cached and NOT permanently added to failed.
    mode = '403';
    await page.w.DASH_TERM_PAGE.probeUrl('https://retry.example/a');
    assert.equal(JSON.parse(page.w.localStorage.getItem('conveyor-terminal-frame-check-1') || '{}')['https://retry.example'], undefined);
    mode = 'ok';
    await page.w.DASH_TERM_PAGE.probeUrl('https://retry.example/a');
    assert.equal(JSON.parse(page.w.localStorage.getItem('conveyor-terminal-frame-check-1'))['https://retry.example'].allowed, true);

    // 3. Probe in flight during tab switch (tab 1 stays open) completes cleanly.
    mode = 'defer';
    const switchP = page.w.DASH_TERM_PAGE.probeUrl('https://switch.example/a', 'ct-page1');
    assert.ok(switchP, 'switch probe should start');
    const tab2 = [...page.doc.querySelectorAll('.gtab, [data-session-id]')].find((el) => el.dataset.sessionId === 'ct-page2');
    assert.ok(tab2, 'second tab should exist');
    tab2.click();
    await settle();
    pending.get('https://switch.example/a')(jsonResp({ origin: 'https://switch.example', allowed: true, reason: 'ok', checkedAt: now }));
    await switchP;
    assert.equal(JSON.parse(page.w.localStorage.getItem('conveyor-terminal-frame-check-1'))['https://switch.example'].allowed, true);

    // 4. Probe in flight during tab close (End session) drops its answer.
    const tab1 = [...page.doc.querySelectorAll('.gtab, [data-session-id]')].find((el) => el.dataset.sessionId === 'ct-page1');
    tab1.click();
    await settle();
    const closeP = page.w.DASH_TERM_PAGE.probeUrl('https://closed.example/a', 'ct-page1');
    assert.ok(closeP, 'close probe should start');
    const endBtn = page.doc.querySelector('#btn-sbar-end');
    assert.ok(endBtn, 'end session button should exist');
    endBtn.click();
    await settle();
    const confirmEnd = page.doc.querySelector('#end-confirm');
    assert.ok(confirmEnd, 'end confirm button should exist');
    confirmEnd.click();
    await settle();
    pending.get('https://closed.example/a')(jsonResp({ origin: 'https://closed.example', allowed: true, reason: 'ok', checkedAt: now }));
    await closeP;
    assert.equal(JSON.parse(page.w.localStorage.getItem('conveyor-terminal-frame-check-1'))['https://closed.example'], undefined, 'closed tab probe must be ignored');

    // 5. Probe in flight during Lock drops its answer and does not permanently suppress origin.
    const lockP = page.w.DASH_TERM_PAGE.probeUrl('https://lock.example/a');
    assert.ok(lockP, 'lock probe should start');
    const lockBtn = page.doc.querySelector('#btn-lock-toggle');
    assert.ok(lockBtn && !lockBtn.hidden, 'lock button should be visible');
    lockBtn.click();
    await settle();
    pending.get('https://lock.example/a')(jsonResp({ origin: 'https://lock.example', allowed: true, reason: 'ok', checkedAt: now }));
    await lockP;
    assert.equal(JSON.parse(page.w.localStorage.getItem('conveyor-terminal-frame-check-1'))['https://lock.example'], undefined, 'locked probe must not cache');

    // Unlock and verify lock.example can be probed again.
    mode = 'ok';
    lockBtn.click();
    await settle();
    const form = page.doc.querySelector('#form-unlock');
    form.dispatchEvent(new page.w.Event('submit', { bubbles: true, cancelable: true }));
    await settle();
    await page.w.DASH_TERM_PAGE.probeUrl('https://lock.example/a');
    assert.equal(JSON.parse(page.w.localStorage.getItem('conveyor-terminal-frame-check-1'))['https://lock.example'].allowed, true, 'origin must be probeable again after unlock');
  } finally {
    page.close();
  }
});
