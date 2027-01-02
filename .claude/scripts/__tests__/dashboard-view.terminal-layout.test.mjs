// SPDX-License-Identifier: Apache-2.0
// jsdom tests for /terminal 2-pane horizontal Split layout (>= 1100px) and phone rail sheet +
// sticky touch accessory bar (<= 700px) (#3714).
import assert from 'node:assert/strict';
import { JSDOM } from 'jsdom';
import { cases, cssAt, makeFakeRaf, makeFakeVisualViewport, read, settle } from './dashboard-view.helpers.mjs';
import { bootTerminalPage, installFakeTimers, jsonResp, makeFakeTermAdapter, resizeWindow, setViewportWidth } from './dashboard-view.terminal-helpers.mjs';

const test = cases(import.meta.url);

function bootLayoutPage({ width = 1280, sessions = [], clipboard = null, setup, saveOrder } = {}) {
  return bootTerminalPage({
    width,
    clipboard,
    setup,
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms/order' && method === 'POST') return saveOrder(JSON.parse(opts.body));
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (target === '/api/terms/ticket' && method === 'POST') {
        const body = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${body.sessionId}`, sessionId: body.sessionId, expiresIn: 15 });
      }
      if (target === '/api/terms/kill' && method === 'POST') {
        const body = JSON.parse(opts.body);
        return jsonResp({ killed: true, sessionId: body.sessionId });
      }
      if (target === '/api/terms/lock' && method === 'POST') {
        return jsonResp({ locked: true });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
  });
}

test('WebGL skips a coarse primary pointer but still loads with a mouse on a touch laptop', async () => {
  let coarse = true;
  let activations = 0;
  const page = await bootLayoutPage({
    sessions: ['first', 'second'].map(id => ({ id, kind: 'shell-local', label: id })),
    setup(w) {
      w.matchMedia = query => ({
        matches: query === '(any-pointer: coarse)' || (query === '(pointer: coarse)' && coarse),
        addListener() {}, removeListener() {}, addEventListener() {}, removeEventListener() {},
      });
      w.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
      w.requestAnimationFrame = () => 1;
      w.cancelAnimationFrame = () => {};
      w.eval(read('vendor/xterm/xterm.js'));
      w.WebglAddon = { WebglAddon: class {
        activate() { activations++; }
        dispose() {}
      } };
      w.eval(read('parts/ct-term-osc52.js'));
      w.eval(read('parts/ct-term-search.js'));
      w.eval(read('parts/ct-term-links.js'));
      w.eval(read('parts/ct-term-prefs.js'));
      w.eval(read('parts/ct-term-webgl.js'));
      w.eval(read('parts/ct-term-queue.js'));
      w.eval(read('parts/ct-term.js'));
    },
  });
  try {
    page.doc.querySelector('#srail-list [data-session-id="first"]').click();
    await settle();
    await settle();
    assert.equal(page.sockets.length, 1, 'coarse pointer must still connect');
    assert.equal(activations, 0);
    coarse = false;
    page.doc.querySelector('#srail-list [data-session-id="second"]').click();
    await settle();
    await settle();
    assert.equal(activations, 1);
  } finally {
    page.close();
  }
});

// Bug it catches (#4504): switching desktop tabs failed to notify the adapter of visibility changes,
// preventing idle WebGL disposal and reveal reattachment, or closed the WebSocket when recycling WebGL.
test('switching desktop tabs recycles hidden WebGL after 30 s and reattaches on reveal without closing WebSocket', async () => {
  let timers;
  let activations = 0;
  let disposals = 0;
  const page = await bootLayoutPage({
    sessions: ['first', 'second'].map(id => ({ id, kind: 'shell-local', label: id })),
    setup(w) {
      timers = installFakeTimers(w);
      w.matchMedia = () => ({ matches: false, addListener() {}, removeListener() {}, addEventListener() {}, removeEventListener() {} });
      w.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
      w.requestAnimationFrame = () => 1;
      w.cancelAnimationFrame = () => {};
      w.eval(read('vendor/xterm/xterm.js'));
      w.WebglAddon = { WebglAddon: class {
        activate() { activations += 1; }
        dispose() { disposals += 1; }
      } };
      w.eval(read('parts/ct-term-osc52.js'));
      w.eval(read('parts/ct-term-search.js'));
      w.eval(read('parts/ct-term-links.js'));
      w.eval(read('parts/ct-term-prefs.js'));
      w.eval(read('parts/ct-term-webgl.js'));
      w.eval(read('parts/ct-term-queue.js'));
      w.eval(read('parts/ct-term.js'));
    },
  });
  try {
    page.doc.querySelector('#srail-list [data-session-id="first"]').click();
    await settle();
    await settle();
    page.sockets[0].open();
    assert.equal(activations, 1);
    assert.equal(disposals, 0);

    page.doc.querySelector('#srail-list [data-session-id="second"]').click();
    await settle();
    await settle();
    assert.equal(activations, 2);
    assert.equal(disposals, 0);

    timers.flush(30_000);
    assert.equal(disposals, 1, 'hidden first tab must release WebGL after 30 s');
    assert.equal(page.sockets[0].readyState, 1, 'WebSocket must stay open after WebGL disposal');

    page.doc.querySelector('#srail-list [data-session-id="first"]').click();
    await settle();
    await settle();
    assert.equal(activations, 3, 'revealing first tab must reattach WebGL');
    assert.equal(page.sockets[0].readyState, 1);
    assert.equal(page.sockets.length, 2, 'reveal must not reopen a new WebSocket');
  } finally {
    page.close();
  }
});

test('orientation reports only slow visible turns and never sends terminal text or session names', async () => {
  let now = 0;
  let frame;
  let hidden = false;
  const page = await bootLayoutPage({
    width: 390,
    sessions: [{ id: 'private-id', kind: 'shell-local', repo: 'ops', label: 'private-name' }],
    setup(w) {
      Object.defineProperty(w.document, 'hidden', { get: () => hidden });
      Object.defineProperty(w.navigator, 'userAgent', { value: 'private-device Version/18.2 Mobile Safari/605.1' });
      w.performance.now = () => now;
      w.requestAnimationFrame = (fn) => { frame = fn; return 1; };
      w.cancelAnimationFrame = () => { frame = null; };
    },
  });
  try {
    const { doc, w, sockets, calls } = page;
    doc.querySelector('#srail-list [data-session-id="private-id"]').click();
    await settle();
    await settle();
    sockets[0].open();
    const timers = installFakeTimers(w);
    const posts = () => calls.filter((c) => c.url === '/api/terms/perf');
    const turn = () => w.dispatchEvent(new w.Event('orientationchange'));
    hidden = true;
    turn();
    assert.ok(!frame);
    hidden = false;
    const height = w.innerHeight;
    turn();
    resizeWindow(w, 844, timers);
    const text = 'private terminal text';
    sockets[0].receive(new w.Uint8Array(new TextEncoder().encode(text)).buffer);
    now = 2000;
    frame();
    function advance(end) {
      while (now < end) {
        now += 200;
        frame();
      }
    }
    advance(14800);
    assert.equal(posts().length, 0);
    advance(15000);
    assert.equal(posts().length, 1);
    assert.equal(posts()[0].opts.method, 'POST');
    assert.deepEqual(JSON.parse(posts()[0].opts.body), {
      oldWidth: 390, oldHeight: height, width: 844, height, renderer: 'dom', embedded: 0,
      browser: 'Safari/18.2', gapMs: 2000, fits: 1, resizes: 0, bytes: text.length,
    });
    turn();
    advance(30000);
    assert.equal(posts().length, 1);
  } finally {
    page.close();
  }
});

// Bug it catches (#3714, D1): toggling Split failed to mount two independent adapters side by side, left the
// rail visible, failed to refit both panes on resize, or leaked unfocused pane keyboard input to the wrong WS.
test('Split mounts two independent adapters side by side, refits both on resize, and routes focus/input to active pane only', async () => {
  const sessions = [
    { id: 's-1', kind: 'foreman', cli: 'claude', repo: 'api', label: 'Foreman · api' },
    { id: 's-2', kind: 'foreman', cli: 'codex', repo: 'web', label: 'Fast · web' },
    { id: 's-3', kind: 'shell-local', repo: 'ops', label: 'buildbox' },
  ];
  const page = await bootLayoutPage({ width: 1280, sessions });
  try {
    const { w, doc, sockets, adapters } = page;
    const shell = doc.getElementById('term-shell');
    const splitBtn = doc.getElementById('btn-split');
    assert.equal(splitBtn.disabled, false);
    assert.equal(splitBtn.getAttribute('aria-pressed'), 'false');

    // Open first session, then toggle Split -> mounts second adapter side by side and hides rail via .split-mode.
    // Bug it catches (self-heal): session rail sub line printed raw session.kind instead of CLI label.
    assert.equal(doc.querySelector('#srail-list .sitem[data-session-id="s-1"] .sitem-sub').textContent, 'Claude Code');
    assert.equal(doc.querySelector('#srail-list .sitem[data-session-id="s-2"] .sitem-sub').textContent, 'Codex');
    assert.equal(doc.querySelector('#srail-list .sitem[data-session-id="s-3"] .sitem-sub').textContent, 'Login shell');
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();

    splitBtn.click();
    await settle();
    await settle();
    sockets[1].open();

    assert.equal(shell.classList.contains('split-mode'), true);
    assert.equal(splitBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters.length, 2);
    assert.equal(sockets.length, 2);
    assert.notEqual(adapters[0].el, adapters[1].el);

    const pane1 = doc.querySelector('.pane[data-session-id="s-1"]');
    const pane2 = doc.querySelector('.pane[data-session-id="s-2"]');
    const pane3 = doc.querySelector('.pane[data-session-id="s-3"]');
    assert.equal(pane1.hidden, false);
    assert.equal(pane2.hidden, false);
    assert.equal(pane3, null);
    assert.ok(pane1.classList.contains('pane-first'));
    assert.ok(pane2.classList.contains('pane-second'));
    assert.ok(pane1.classList.contains('pane-focused'));
    assert.equal(pane2.classList.contains('pane-focused'), false);
    assert.match(pane1.querySelector('.pane-head').textContent, /Foreman · api/);
    assert.match(pane2.querySelector('.pane-head').textContent, /Fast · web/);
    // Bug it catches (#3714 F3): Split pane header right side printed raw session.kind instead of CLI label.
    assert.equal(pane1.querySelectorAll('.pane-head span')[1].textContent, 'Claude Code · 120×36');
    assert.equal(pane2.querySelectorAll('.pane-head span')[1].textContent, 'Codex · 120×36');

    // Both panes refit, but unchanged grids need no duplicate frames.
    const timers = installFakeTimers(w);
    const fit1Before = adapters[0].fitCalls;
    const fit2Before = adapters[1].fitCalls;
    const s1Before = sockets[0].sent.length;
    const s2Before = sockets[1].sent.length;
    resizeWindow(w, 1440, timers);
    assert.equal(adapters[0].fitCalls, fit1Before + 1);
    assert.equal(adapters[1].fitCalls, fit2Before + 1);
    assert.equal(sockets[0].sent.length, s1Before);
    assert.equal(sockets[1].sent.length, s2Before);

    // Input from focused pane 1 forwards; stray input from unfocused pane 2 is dropped; VT replies still pass.
    const sent1 = sockets[0].sent.length;
    const sent2 = sockets[1].sent.length;
    adapters[0].emitInput('echo one\r');
    adapters[1].emitInput('should-not-send\r');
    adapters[1].emitReply('\x1b[?1;2c');
    assert.equal(sockets[0].sent.length, sent1 + 1);
    assert.deepEqual(JSON.parse(sockets[0].sent[sent1]), { type: 'userInput', data: 'echo one\r' });
    assert.equal(sockets[1].sent.length, sent2 + 1);
    assert.ok(sockets[1].sent[sent2] instanceof w.Uint8Array);

    // Clicking pane 2 switches focus and active input routing strictly to pane 2.
    const focus2Before = adapters[1].focusCalls;
    pane2.click();
    assert.ok(pane2.classList.contains('pane-focused'));
    assert.equal(pane1.classList.contains('pane-focused'), false);
    assert.equal(adapters[1].focusCalls, focus2Before + 1);

    const sent1b = sockets[0].sent.length;
    const sent2b = sockets[1].sent.length;
    adapters[0].emitInput('blocked-from-1\r');
    adapters[1].emitInput('echo two\r');
    assert.equal(sockets[0].sent.length, sent1b);
    assert.equal(sockets[1].sent.length, sent2b + 1);
    assert.deepEqual(JSON.parse(sockets[1].sent[sent2b]), { type: 'userInput', data: 'echo two\r' });

    // Shrinking viewport below 1100 px exits split mode while keeping surviving tab connected.
    resizeWindow(w, 1024, timers);
    assert.equal(shell.classList.contains('split-mode'), false);
    assert.equal(splitBtn.disabled, true);
    assert.equal(pane2.hidden, false);
    assert.equal(pane1.hidden, true);
    assert.equal(sockets[0].readyState, 1);
    assert.equal(sockets[1].readyState, 1);

    // Widening back >= 1100 px re-enables Split; toggling Split on then off restores single pane.
    resizeWindow(w, 1280, timers);
    assert.equal(splitBtn.disabled, false);
    const railBtn = doc.getElementById('btn-rail');
    splitBtn.click();
    assert.equal(shell.classList.contains('split-mode'), true);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'false');
    assert.equal(railBtn.classList.contains('on'), false);
    splitBtn.click();
    assert.equal(shell.classList.contains('split-mode'), false);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'true');
    assert.equal(railBtn.classList.contains('on'), true);

    // Ending a split pane exits Split and restores btn-rail aria-expanded and .on (E3).
    splitBtn.click();
    assert.equal(shell.classList.contains('split-mode'), true);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'false');
    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    await settle();
    await settle();
    assert.equal(shell.classList.contains('split-mode'), false);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'true');
    assert.equal(railBtn.classList.contains('on'), true);

    // Locking while Split is active exits Split via closeAllTabs() and restores btn-rail state (E3).
    splitBtn.click();
    await settle();
    await settle();
    assert.equal(shell.classList.contains('split-mode'), true);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'false');
    doc.getElementById('btn-lock-toggle').click();
    await settle();
    await settle();
    assert.equal(shell.classList.contains('split-mode'), false);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'true');
    assert.equal(railBtn.classList.contains('on'), true);
  } finally {
    page.close();
  }
});

test('a connection that opens during a phone pick keeps the focused row and updates its state', async () => {
  const sessions = [{ id: 'a', repo: 'api', kind: 'shell-local', label: 'api shell' }];
  const page = await bootLayoutPage({ width: 390, sessions });
  try {
    const { doc, w, sockets } = page;
    const button = doc.getElementById('term-switch');
    button.click();
    doc.querySelector('.sitem-sel').click();
    await settle();
    button.click();
    const row = doc.querySelector('.sitem-sel');
    w.DASH_FOCUS.focusQuiet(row);
    assert.equal(row.querySelector('small').textContent, 'Connecting…');
    sockets[0].open();
    assert.equal(doc.activeElement, row);
    assert.equal(row.querySelector('small').textContent, 'Connected');
    assert.equal(button.querySelector('small').textContent, 'Shell · local · Connected');
  } finally {
    page.close();
  }
});

test('empty phone switcher opens the list without a false position or enabled arrows', async () => {
  const page = await bootLayoutPage({ width: 700 });
  try {
    const { doc } = page;
    const button = doc.getElementById('term-switch');
    assert.equal(button.textContent.trim(), 'No open terminals');
    assert.equal(doc.querySelectorAll('.tab-list button:disabled').length, 2);
    button.click();
    assert.equal(doc.querySelector('.srail-title strong').textContent, 'Terminals (0)');
    doc.getElementById('rail-close').click();
    assert.equal(doc.activeElement, button);
  } finally {
    page.close();
  }
});

test('phone rail distinguishes the side panel from the sheet and restores the right opener', async () => {
  const page = await bootLayoutPage({ width: 390 });
  try {
    const { doc, w } = page;
    const rail = doc.getElementById('srail');
    const side = doc.getElementById('btn-rail');
    const sheet = doc.getElementById('term-switch');
    for (const opener of [side, sheet]) {
      for (const close of [opener, doc.getElementById('rail-close'), doc.getElementById('srail-backdrop'), null]) {
        opener.click();
        assert.equal(rail.classList.contains('rail-side'), opener === side);
        assert.equal(rail.classList.contains('rail-bottom'), opener === sheet);
        for (const button of [side, sheet]) assert.equal(button.getAttribute('aria-expanded'), String(opener === button));
        if (close) close.click();
        else doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape' }));
        assert.equal(opener.getAttribute('aria-expanded'), 'false');
        assert.equal(doc.activeElement, opener);
      }
    }
  } finally { page.close(); }
});

function orderPage(saveOrder, width = 1200) {
  const sessions = ['a', 'b', 'c'].map(id => ({ id, label: id, repo: id === 'b' ? 'web' : 'api', kind: 'shell-local' }));
  return bootLayoutPage({ width, sessions, saveOrder }).then(page => ({
    ...page, sessions,
    ids: (selector = '.sitem') => [...page.doc.querySelectorAll(selector)].map(el => el.dataset.sessionId),
    arrow: (selector, key) => {
      const grip = page.doc.querySelector(selector + ' .rail-grip');
      grip.focus();
      grip.dispatchEvent(new page.w.KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }));
    },
  }));
}

function touchGrip(w, grip) {
  grip.setPointerCapture = id => assert.equal(id, 9);
  return (type, clientY) => grip.dispatchEvent(new w.PointerEvent(type, { pointerType: 'touch', pointerId: 9, clientY, bubbles: true }));
}

test('touch drag survives a session refresh and saves one order for rail, arrows, place and tabs', async () => {
  const saves = [];
  const page = await orderPage(body => { saves.push(body); return jsonResp(body); }, 390);
  try {
    const { doc, w, ids, sessions } = page;
    const click = id => doc.getElementById(id).click();
    click('btn-rail');
    doc.querySelector('.sitem-sel').click();
    await settle();
    assert.equal(doc.activeElement.id, 'btn-rail');
    click('term-switch');
    const grip = doc.querySelector('.sitem .rail-grip');
    const touch = touchGrip(w, grip);
    touch('pointerdown', 20);
    sessions[2].label = 'updated';
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    assert.ok(grip.isConnected);
    touch('pointermove', 90);
    touch('pointerup', 90);
    const order = ['c', 'a', 'b'];
    assert.deepEqual(ids(), order);
    assert.equal(doc.querySelector('.term-place').textContent, '2/3 ▾');
    await settle();
    assert.deepEqual(saves, [{ order }]);
    click('rail-close');
    click('term-prev');
    assert.deepEqual(ids('.sitem.active'), ['c']);
    click('term-next');
    assert.deepEqual(ids('.sitem.active'), ['a']);
    resizeWindow(w, 1200, installFakeTimers(w));
    assert.deepEqual(ids('.gtab'), order);
  } finally { page.close(); }
});

test('arrow grips move a row and a whole project without activating a session', async () => {
  const page = await orderPage(jsonResp);
  try {
    const { arrow, ids, doc } = page;
    assert.equal(doc.querySelectorAll('.sitem .rail-grip').length, 2);
    arrow('.sitem', 'ArrowDown');
    await settle();
    assert.deepEqual(ids(), ['c', 'a', 'b']);
    assert.equal(doc.activeElement.getAttribute('aria-label'), 'Move a: drag it, or press an arrow key');
    arrow('.srail-sec:last-child .srail-head', 'ArrowUp');
    await settle();
    assert.deepEqual(ids('.gtab'), ['b', 'c', 'a']);
    assert.match(doc.getElementById('rail-result').textContent, /web.*1 of 2/);
    assert.deepEqual(ids('.sitem.active'), []);
  } finally { page.close(); }
});

test('slow save preserves later arrow and drag moves and rolls back only the refused order', async () => {
  const first = Promise.withResolvers();
  const saves = [];
  const page = await orderPage(({ order }) => {
    saves.push(order);
    return saves.length === 1 ? first.promise : jsonResp('Disk full', 500);
  });
  try {
    page.arrow('.sitem', 'ArrowDown');
    page.arrow('.srail-head', 'ArrowDown');
    assert.deepEqual(page.ids(), ['b', 'c', 'a']);
    const touch = touchGrip(page.w, page.doc.querySelector('.sitem .rail-grip'));
    touch('pointerdown', 10);
    touch('pointermove', 80);
    touch('pointerup', 80);
    assert.deepEqual(page.ids(), ['b', 'a', 'c']);
    assert.deepEqual(saves, [['c', 'a', 'b']]);
    first.resolve(jsonResp({}));
    await settle();
    assert.deepEqual(saves, [['c', 'a', 'b'], ['b', 'a', 'c']]);
    assert.deepEqual(page.ids(), ['c', 'a', 'b']);
    assert.match(page.doc.getElementById('rail-result').textContent, /Disk full/);
  } finally { page.close(); }
});

test('late order failure after a tab switch, close and lock cannot expose the old sessions', async () => {
  const pending = Promise.withResolvers();
  const page = await orderPage(() => pending.promise);
  try {
    const { doc } = page;
    page.arrow('.sitem', 'ArrowDown');
    doc.querySelector('.sitem-sel').click();
    await settle();
    doc.querySelector('.sitem-close').click();
    doc.getElementById('end-confirm').click();
    await settle();
    assert.deepEqual(page.ids(), ['a', 'b']);
    doc.getElementById('btn-lock-toggle').click();
    await settle();
    pending.resolve(jsonResp('Old order', 500));
    await settle();
    assert.deepEqual(page.ids(), []);
    assert.equal(doc.getElementById('rail-result').textContent, '');
    assert.doesNotMatch(doc.getElementById('term-notice-text').textContent, /Old order/);
  } finally { page.close(); }
});

test('refused terminal order rolls back the visible move and explains why', async () => {
  const page = await orderPage(() => jsonResp('Disk full', 500));
  try {
    page.arrow('.sitem', 'ArrowDown');
    assert.deepEqual(page.ids(), ['c', 'a', 'b']);
    await settle();
    assert.deepEqual(page.ids(), ['a', 'c', 'b']);
    assert.match(page.doc.getElementById('rail-result').textContent, /Disk full/);
  } finally { page.close(); }
});

// Mixed projects used server order for the phone position, arrows and desktop tabs.
test('phone switcher keeps waiting sessions reachable and preserves the open terminal across turns', async () => {
  const sessions = [
    { id: 'a', repo: 'api', kind: 'foreman', cli: 'claude', label: 'api foreman (claude)', agentState: 'working' },
    { id: 'b', repo: 'web', kind: 'lane-fast', cli: 'codex', label: 'web fast lane (codex)', agentState: 'waiting' },
    { id: 'c', repo: 'api', kind: 'shell-local', label: 'api shell', agentState: 'idle' },
    { id: 'd', repo: 'web', kind: 'shell-local', label: 'web shell', agentState: 'idle' },
  ];
  const page = await bootLayoutPage({ width: 390, sessions });
  try {
    const { doc, w, calls, sockets, adapters } = page;
    const get = id => doc.getElementById(id);
    const active = () => doc.querySelector('.sitem.active').dataset.sessionId;
    const button = get('term-switch');
    button.click();
    doc.querySelector('.sitem-sel').click();
    await settle();
    sockets[0].open();
    assert.equal(adapters[0].focusCalls, 0);
    assert.equal(doc.activeElement, button);
    assert.equal(doc.querySelector('.gtab'), null);
    const controls = [...get('tab-strip').querySelectorAll('button')];
    assert.deepEqual(controls.map(el => el === button ? el.querySelector('b').textContent : el.textContent), ['‹', 'api', '›', '+']);
    assert.equal(button.querySelector('small').textContent, 'Foreman · claude · Working');
    assert.equal(button.querySelector('.term-wait').textContent, '1 waiting');
    assert.equal(button.querySelector('.term-place').textContent, '1/4 ▾');
    assert.equal(button.getAttribute('aria-label'), 'api foreman (claude), Working, 1/4, 1 waiting');
    button.click();
    assert.equal(get('srail').getAttribute('role'), 'dialog');
    assert.equal(doc.querySelector('.srail-title strong').textContent, 'Terminals (4)');
    assert.deepEqual([...doc.querySelectorAll('.srail-head .srail-name')].map(el => el.textContent), ['api', 'web']);
    assert.deepEqual([...doc.querySelectorAll('.sitem-sub')].map(el => el.textContent), ['Working', 'Idle', 'Waiting for input', 'Idle']);
    const ids = selector => [...doc.querySelectorAll(selector)].map(el => el.dataset.sessionId);
    const rows = ids('.sitem');
    assert.deepEqual(rows, ['a', 'c', 'b', 'd']);
    assert.equal(doc.querySelector('.sitem.active .term-open').textContent, 'Open');
    const key = (key, shiftKey = false) => doc.dispatchEvent(new w.KeyboardEvent('keydown', { key, shiftKey, cancelable: true }));
    key('Tab', true);
    assert.equal(doc.activeElement, get('btn-rail-new'));
    key('Tab');
    assert.equal(doc.activeElement, get('rail-close'));
    const first = doc.querySelector('.sitem-sel');
    w.DASH_FOCUS.focusQuiet(first);
    adapters[0].emitProgramStatus({ state: 'idle' });
    assert.equal(doc.activeElement, first);
    assert.ok(first.querySelector('.dot-idle'));
    assert.equal(first.querySelector('small').textContent, 'Idle');
    assert.match(button.querySelector('small').textContent, /Idle$/);
    key('Escape');
    assert.equal(get('srail-backdrop').hidden, true);
    assert.equal(doc.activeElement, button);
    for (const id of [...rows.slice(1), rows[0]]) {
      get('term-next').click();
      assert.equal(active(), id);
      assert.equal(button.querySelector('.term-place').textContent, `${rows.indexOf(id) + 1}/4 ▾`);
      assert.equal(button.querySelector('.term-wait').hidden, id === 'b');
      await settle();
      if (id !== 'a') sockets.at(-1).open();
    }
    for (const id of [...rows].reverse()) {
      get('term-prev').click();
      assert.equal(active(), id);
    }
    button.click();
    doc.querySelector('.sitem.is-waiting .sitem-sel').click();
    assert.equal(active(), 'b');
    assert.equal(get('srail-backdrop').hidden, true);
    assert.equal(doc.activeElement, button);
    const timers = installFakeTimers(w);
    resizeWindow(w, 1200, timers);
    assert.equal(get('term-switch'), null);
    assert.deepEqual(ids('.gtab'), ids('.sitem'));
    assert.equal(doc.querySelector('.gtab.active').dataset.sessionId, 'b');
    resizeWindow(w, 390, timers);
    assert.equal(doc.querySelector('.gtab'), null);
    assert.equal(get('term-switch').querySelector('.term-place').textContent, '3/4 ▾');
    assert.equal(active(), 'b');
    get('term-switch').click();
    const end = doc.querySelector('.sitem-close');
    assert.equal(end.textContent, 'End');
    end.click();
    assert.equal(get('modal-end').hidden, false);
    assert.equal(get('end-title').textContent, 'End api foreman (claude)?');
    const kills = () => calls.filter(c => c.url === '/api/terms/kill').map(c => [c.opts.method, JSON.parse(c.opts.body)]);
    assert.deepEqual(kills(), []);
    get('end-confirm').click();
    await settle();
    assert.deepEqual(kills(), [['POST', { sessionId: 'a' }]]);
    assert.equal(active(), 'b');
  } finally {
    page.close();
  }
});

// Bug it catches (#3714, D2): phone touch accessory keys emitted wrong ANSI bytes, failed to disarm
// one-shot sticky Ctrl after one key, or skipped userInput JSON framing; or rail sheet failed to toggle/close.
test('phone viewport collapses rail into toggleable sheet and touch keys emit ANSI bytes and one-shot Ctrl+<key>', async () => {
  const sessions = [
    { id: 's-p1', kind: 'shell-local', repo: 'api', label: 'Foreman · api' },
    { id: 's-p2', kind: 'shell-local', repo: 'web', label: 'Fast · web' },
  ];
  const page = await bootLayoutPage({ width: 390, sessions });
  try {
    const { w, doc, sockets, adapters } = page;
    const shell = doc.getElementById('term-shell');
    const railBtn = doc.getElementById('btn-rail');
    const backdrop = doc.getElementById('srail-backdrop');

    // Rail sheet starts closed on phone <= 700 px; toggles open with button and closes on backdrop/Escape/pick.
    assert.equal(shell.classList.contains('rail-sheet-open'), false);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'false');
    assert.equal(backdrop.hidden, true);
    railBtn.click();
    assert.equal(shell.classList.contains('rail-sheet-open'), true);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'true');
    assert.equal(backdrop.hidden, false);
    backdrop.click();
    assert.equal(shell.classList.contains('rail-sheet-open'), false);
    assert.equal(doc.activeElement, railBtn);
    assert.equal(backdrop.hidden, true);

    railBtn.click();
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(shell.classList.contains('rail-sheet-open'), false);

    // Picking a session from the sheet closes it automatically and connects the session.
    railBtn.click();
    doc.querySelector('#srail-list .sitem[data-session-id="s-p1"]').click();
    assert.equal(shell.classList.contains('rail-sheet-open'), false);
    await settle();
    await settle();
    sockets[0].open();

    const keyBtn = (id) => doc.querySelector(`.touch-key[data-touch-key="${id}"]`);
    const sent = () => sockets[0].sent.map((x) => JSON.parse(x));
    const start = sockets[0].sent.length;

    // Touch bar order: Row 1 (Keyboard icon, Esc, Ctrl, ^C, Tab, Paste, More), Row 2 (←, ↓, ↑, →, ⌫, Upload, Enter).
    const touchBtns = [...doc.querySelectorAll('#touch-bar .touch-key')];
    assert.deepEqual(
      touchBtns.map((b) => b.dataset.touchKey),
      ['Keyboard', 'Esc', 'Ctrl', 'CtrlC', 'Tab', 'Paste', 'More', 'Left', 'Down', 'Up', 'Right', 'Backspace', 'Upload', 'Enter'],
    );
    const kbBtn = keyBtn('Keyboard');
    assert.equal(kbBtn.textContent.trim(), '');
    assert.equal(kbBtn.getAttribute('aria-label'), 'Toggle keyboard');
    assert.equal(kbBtn.getAttribute('aria-pressed'), 'false');
    const kbSvg = kbBtn.querySelector('svg');
    assert.ok(kbSvg, 'Keyboard button must render an inline SVG icon');
    assert.equal(kbSvg.getAttribute('aria-hidden'), 'true');
    assert.equal(keyBtn('CtrlC').textContent.trim(), '^C');
    assert.equal(keyBtn('Backspace').textContent.trim(), '⌫');
    assert.equal(keyBtn('Right').textContent.trim(), '→');
    assert.equal(keyBtn('Enter').textContent.trim(), 'Enter');

    // Esc, Tab, CtrlC, arrows, Backspace, and Enter emit standard bytes as userInput JSON frames.
    keyBtn('Esc').click();
    keyBtn('Tab').click();
    keyBtn('CtrlC').click();
    keyBtn('Up').click();
    keyBtn('Down').click();
    keyBtn('Left').click();
    keyBtn('Right').click();
    keyBtn('Backspace').click();
    keyBtn('Enter').click();
    assert.deepEqual(sent().slice(start), [
      { type: 'userInput', data: '\x1b' },
      { type: 'userInput', data: '\t' },
      { type: 'userInput', data: '\x03' },
      { type: 'userInput', data: '\x1b[A' },
      { type: 'userInput', data: '\x1b[B' },
      { type: 'userInput', data: '\x1b[D' },
      { type: 'userInput', data: '\x1b[C' },
      { type: 'userInput', data: '\x7f' },
      { type: 'userInput', data: '\r' },
    ]);

    // Sticky one-shot Ctrl via adapter onUserInput converts 'c' -> '\x03' then disarms for the next 'c'.
    const ctrlBtn = keyBtn('Ctrl');
    ctrlBtn.click();
    assert.equal(ctrlBtn.getAttribute('aria-pressed'), 'true');
    assert.ok(ctrlBtn.classList.contains('on'));
    adapters[0].emitInput('c');
    assert.equal(ctrlBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(ctrlBtn.classList.contains('on'), false);
    adapters[0].emitInput('c');
    assert.deepEqual(sent().slice(start + 9), [
      { type: 'userInput', data: '\x03' },
      { type: 'userInput', data: 'c' },
    ]);

    // Sticky one-shot Ctrl via physical keydown converts 'l' -> '\x0c' and prevents default once.
    ctrlBtn.click();
    const kd = new w.KeyboardEvent('keydown', { key: 'l', bubbles: true, cancelable: true });
    doc.dispatchEvent(kd);
    assert.equal(kd.defaultPrevented, true);
    assert.equal(ctrlBtn.getAttribute('aria-pressed'), 'false');
    assert.deepEqual(sent().at(-1), { type: 'userInput', data: '\x0c' });
  } finally {
    page.close();
  }
});

// Bug it catches (#3732, D1; updated #3969): touch Paste sends directly via adapter.paste() without a modal when
// clipboard read works, and opens #modal-paste with the error reason when clipboard read is refused.
test('touch Paste sends multiline and single-line text via adapter.paste() without a modal and opens paste box on denial', async () => {
  const sessions = [{ id: 's-clip', kind: 'shell-local', repo: 'api', label: 'Foreman · api' }];
  let nextClip = 'echo first\necho second\necho third';
  let rejectClip = false;
  const clipboard = {
    readText: async () => {
      if (rejectClip) throw new Error('denied');
      return nextClip;
    },
  };
  const page = await bootLayoutPage({ width: 390, sessions, clipboard });
  try {
    const { doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-clip"]').click();
    await settle();
    await settle();
    sockets[0].open();
    const sentBefore = sockets[0].sent.length;
    const pasteBtn = doc.querySelector('.touch-key[data-touch-key="Paste"]');

    // Multiline clipboard routes straight through adapter.paste() with bracketed paste and no modal.
    pasteBtn.click();
    await settle();
    assert.equal(doc.getElementById('modal-paste').hidden, true);
    assert.deepEqual(adapters[0].pasteCalls, [nextClip]);
    assert.deepEqual(JSON.parse(sockets[0].sent[sentBefore]), {
      type: 'userInput',
      data: `\x1b[200~${nextClip}\x1b[201~`,
    });

    // Single-line clipboard also skips any modal and pastes immediately.
    nextClip = 'ls -la';
    pasteBtn.click();
    await settle();
    assert.equal(doc.getElementById('modal-paste').hidden, true);
    assert.equal(adapters[0].pasteCalls.at(-1), 'ls -la');

    // Clipboard read failure opens the paste box with the refusal reason rather than swallowing silently.
    rejectClip = true;
    pasteBtn.click();
    await settle();
    assert.equal(doc.getElementById('modal-paste').hidden, false);
    assert.equal(doc.getElementById('paste-reason').textContent, 'Reason: Error: denied');
  } finally {
    page.close();
  }
});

// Bug it catches (#3714 F1, #3757): switching tabs must clear the launch-time external Foreman notice,
// while transient clipboard error notices must persist across tab switches and background WS events.
test('tab switch clears external Foreman notice while clipboard error notice persists across tab switches and WS events', async () => {
  const existing = { id: 's-shell', kind: 'shell-local', repo: 'web', label: 'web shell', attachCommand: "tmux attach -t '=s-shell'" };
  const foremen = [
    { repo: 'api', projects: ['api'], group: false, external: true, managed: false, sessionId: null },
  ];
  const created = { id: 's-ext', kind: 'foreman', cli: 'codex', repo: 'api', external: true, label: 'api foreman (codex)' };
  const clipboard = {
    writeText: async () => { throw new Error('denied'); },
  };
  const page = await bootTerminalPage({
    width: 1280,
    clipboard,
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [existing], targets: [], foremen });
      }
      if (target === '/api/terms' && method === 'POST') return jsonResp(created, 201);
      if (target === '/api/terms/ticket' && method === 'POST') {
        const body = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${body.sessionId}`, sessionId: body.sessionId, expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
  });
  try {
    const { doc, sockets } = page;
    const notice = doc.getElementById('term-notice');
    const otherProject = () => doc.querySelector('#project-tabs .project-tab[aria-selected="false"]');
    const shellTab = () => doc.querySelector('#tab-list .gtab[data-session-id="s-shell"]');

    // Connect shell tab first so switching back later hits connectSession's early return.
    shellTab().click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(notice.hidden, true);
    assert.equal(notice.textContent, '');

    // Launch external Foreman via New terminal modal -> stays connecting so EXTERNAL_NOTICE displays.
    doc.getElementById('btn-rail-new').click();
    doc.getElementById('new-cli').value = 'codex';
    doc.getElementById('new-submit').click();
    await settle();
    await settle();
    assert.equal(notice.hidden, false);
    assert.match(notice.textContent, /Running in another terminal/);

    // Switch back to already-connected shell tab -> connectSession returns early, notice must clear.
    otherProject().click();
    await settle();
    assert.equal(notice.hidden, true);
    assert.equal(notice.textContent, '');

    // Connect s-ext while s-shell stays active, then trigger clipboard error on s-shell.
    sockets[1].open();
    doc.getElementById('btn-sbar-attach').click();
    await settle();
    assert.equal(notice.hidden, false);
    assert.match(notice.textContent, /Clipboard write is unavailable/);

    // Switch to already-connected Foreman tab -> clipboard error notice persists instead of being wiped.
    otherProject().click();
    await settle();
    assert.equal(notice.hidden, false);
    assert.match(notice.textContent, /Clipboard write is unavailable/);
    assert.equal(sockets.length, 2, 'switching between already-connected tabs must not open new sockets');
  } finally {
    page.close();
  }
});

// Stylesheet media-rule check: jsdom performs no layout, so assert the CSS breakpoints directly.
// Bug it catches (#3714 F2, #3757): wrong media thresholds hid Split at 1100px, hid both rail and rail button
// on tablets (701-820px), left touch bar visible above 700px, or left dead position: sticky on .touch-bar.
test('terminal.css keeps Split in the tablet bar, makes rail toggleable at 701-820px, and keeps touch bar at <= 700px without sticky', () => {
  const sheet = read('terminal.css');
  const html = read('terminal.html');
  const wide = cssAt(1100, sheet);
  const mid = cssAt(1099, sheet);
  const tabletWide = cssAt(821, sheet);
  const tablet = cssAt(768, sheet);
  const phone = cssAt(700, sheet);
  const abovePhone = cssAt(701, sheet);

  const btnRailTag = html.match(/<button[^>]*id="btn-rail"[^>]*>/)?.[0] || '';
  assert.doesNotMatch(btnRailTag, /\bhide-phone\b/);
  assert.doesNotMatch(wide, /\.btn-split\s*\{\s*display:\s*none;/);
  assert.doesNotMatch(mid, /\.btn-split\s*\{\s*display:\s*none;/);
  assert.doesNotMatch(wide, /\.shell-app\.split-mode\s+\.srail\s*\{\s*display:\s*none;/);
  assert.match(tablet, /\.srail\s*\{[^}]*display:\s*none;/);
  assert.match(abovePhone, /\.srail\s*\{[^}]*display:\s*none;/);
  assert.match(cssAt(820, sheet), /\.srail\s*\{[^}]*display:\s*none;/);
  assert.match(tablet, /\.shell-app\.rail-sheet-open\s+\.srail\s*\{\s*display:\s*flex;/);
  assert.match(abovePhone, /\.shell-app\.rail-sheet-open\s+\.srail\s*\{\s*display:\s*flex;/);
  assert.match(cssAt(820, sheet), /\.shell-app\.rail-sheet-open\s+\.srail\s*\{\s*display:\s*flex;/);
  assert.match(tablet, /\.btn-rail\s*\{\s*display:\s*inline-flex;/);
  assert.doesNotMatch(tabletWide, /\.shell-app\.rail-sheet-open\s+\.srail\s*\{\s*display:\s*flex;/);
  assert.match(phone, /\.touch-bar\s*\{[^}]*display:\s*grid;/);
  assert.match(phone, /\.shell-app\.rail-sheet-open\s+\.srail\s*\{\s*display:\s*flex;/);
  assert.doesNotMatch(abovePhone, /\.touch-bar\s*\{[^}]*display:\s*(?:flex|grid);/);
  assert.doesNotMatch(sheet, /\.touch-bar\s*\{[^}]*position:\s*sticky;/);
});

// Bug it catches (#3757): at 701-820px (tablet), rail was hidden with no sheet toggle, so clicking #btn-rail
// toggled rail-collapsed while .srail stayed display: none.
test('tablet viewport (768px) toggles rail as an overlay sheet and closes on backdrop, Escape, or pick', async () => {
  const sessions = [
    { id: 's-tab1', kind: 'shell-local', repo: 'api', label: 'api shell' },
  ];
  const page = await bootLayoutPage({ width: 768, sessions });
  try {
    const { w, doc } = page;
    const shell = doc.getElementById('term-shell');
    const railBtn = doc.getElementById('btn-rail');
    const backdrop = doc.getElementById('srail-backdrop');

    assert.equal(shell.classList.contains('rail-sheet-open'), false);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'false');
    assert.equal(backdrop.hidden, true);
    railBtn.click();
    assert.equal(shell.classList.contains('rail-sheet-open'), true);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'true');
    assert.equal(backdrop.hidden, false);
    backdrop.click();
    assert.equal(shell.classList.contains('rail-sheet-open'), false);
    assert.equal(backdrop.hidden, true);

    railBtn.click();
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(shell.classList.contains('rail-sheet-open'), false);

    railBtn.click();
    doc.querySelector('#srail-list .sitem[data-session-id="s-tab1"]').click();
    assert.equal(shell.classList.contains('rail-sheet-open'), false);
    await settle();
  } finally {
    page.close();
  }
});

// Bug it catches (#3744 slice 1): Ghostty mounted with default #1e1e1e background and fixed 15px font,
// did not update mounted tabs when data-theme toggled, did not refit on mount or resize across 700px,
// or left .gcanvas unpositioned/scrollable so row 1 clipped and embedded mobile chrome stayed desktop-sized.
test('terminal mounts with active CSS theme and responsive fontSize, syncs on theme toggle and resize, and keeps row-1/embedded mobile CSS intact', async () => {
  const sessions = [{ id: 's-t1', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const sheet = read('terminal.css');
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (target === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-s-t1', sessionId: 's-t1', expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
    setup: (w) => {
      const style = w.document.createElement('style');
      style.textContent = sheet;
      w.document.head.appendChild(style);
      w.localStorage.setItem('conveyor-board-layout-2', JSON.stringify({ theme: 'dark' }));
    },
  });
  try {
    const { w, doc, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-t1"]').click();
    await settle();
    await settle();

    assert.equal(adapters.length, 1);
    const mountOpts = JSON.parse(JSON.stringify(adapters[0].mountOpts.terminalOptions));
    assert.equal(mountOpts.fontSize, 12);
    assert.equal(mountOpts.fontFamily, 'ui-monospace, SFMono-Regular, Menlo, Consolas, monospace');
    assert.deepEqual(mountOpts.theme, JSON.parse(JSON.stringify(w.CT_TERM_PREFS.buildTheme('', '', 'dark'))));
    assert.ok(adapters[0].fitCalls >= 1, 'adapter refits immediately after mount even before WS open');

    // Board theme toggle via conveyor-board-layout-2 storage event updates data-theme and pushes light CSS tokens.
    w.localStorage.setItem('conveyor-board-layout-2', JSON.stringify({ theme: 'light' }));
    w.dispatchEvent(new w.StorageEvent('storage', { key: 'conveyor-board-layout-2', storageArea: w.localStorage }));
    await settle();
    assert.equal(doc.documentElement.dataset.theme, 'light');
    assert.deepEqual(
      JSON.parse(JSON.stringify(adapters[0].themeCalls.at(-1))),
      JSON.parse(JSON.stringify(w.CT_TERM_PREFS.buildTheme('', '', 'light'))),
    );

    // Resizing from phone (390px) to desktop (1280px) switches fontSize to 15 and refits.
    const fitsBefore = adapters[0].fitCalls;
    const timers = installFakeTimers(w);
    resizeWindow(w, 1280, timers);
    assert.equal(adapters[0].fontSizeCalls.at(-1), 15);
    assert.ok(adapters[0].fitCalls > fitsBefore);

    // Resizing back to phone (700px) switches fontSize back to 12 and refits.
    const fitsBeforePhone = adapters[0].fitCalls;
    resizeWindow(w, 700, timers);
    assert.equal(doc.querySelectorAll('.tab-list button:disabled').length, 2);
    assert.equal(adapters[0].fontSizeCalls.at(-1), 12);
    assert.ok(adapters[0].fitCalls > fitsBeforePhone);
  } finally {
    page.close();
  }

  // Stylesheet check: jsdom performs no layout, so assert .gcanvas clipping/positioning and embedded mobile chrome rules directly.
  const desktop = cssAt(1280, sheet);
  const phone = cssAt(700, sheet);
  assert.match(desktop, /\.gcanvas\s*\{[^}]*position:\s*relative;/);
  assert.match(desktop, /\.gcanvas\s*\{[^}]*overflow:\s*clip;/);
  assert.match(desktop, /\.gcanvas\s*>\s*\.xterm\s*\{[^}]*touch-action:\s*none;/);
  assert.match(phone, /\.shell-app\.embedded\s+\.tbar\s*\{[^}]*height:\s*auto;/);
  assert.match(phone, /\.tab-strip\s*\{[^}]*width:\s*100%;/);
  assert.match(phone, /\.shell-app\.embedded\s+\.sbar\s*\{[^}]*height:\s*22px;/);
  assert.match(phone, /\.shell-app\.embedded\s+\.touch-bar\s*\{[^}]*padding:\s*4px\s+6px;/);
});

// Bug it catches (#3748): fonts loading after mount never triggered remeasureFont() before refitting,
// and showing/hiding the disconnected/exited/ended banner or notice banner never refit visible entries.
test('document.fonts.ready remeasures fonts before refitting and banner visibility changes trigger refit', async () => {
  const sessions = [{
    id: 's-b1',
    kind: 'shell-local',
    repo: 'api',
    label: 'api shell',
    attachCommand: 'tmux attach -t s-b1',
  }];
  let resolveFonts;
  const fontsReady = new Promise((r) => { resolveFonts = r; });
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (target === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-s-b1', sessionId: 's-b1', expiresIn: 15 });
      }
      if (target.startsWith('/api/terms/s-b1/history')) {
        return jsonResp({ lines: ['done'] });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
    setup: (w) => {
      Object.defineProperty(w.document, 'fonts', { configurable: true, value: { ready: fontsReady } });
    },
  });
  try {
    const { doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-b1"]').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(adapters.length, 1);

    // document.fonts.ready triggers remeasureFont() BEFORE fit().
    adapters[0].fontCalls.length = 0;
    const fitsBeforeFonts = adapters[0].fitCalls;
    resolveFonts();
    await settle();
    assert.equal(adapters[0].remeasureFontCalls, 1);
    assert.equal(adapters[0].fitCalls, fitsBeforeFonts + 1);
    assert.deepEqual(adapters[0].fontCalls, ['remeasureFont', 'fit']);
    // Opening and refitting the same grid send once, but reconnect needs its own size.
    const size = { type: 'resize', cols: 120, rows: 36 };
    assert.deepEqual(sockets[0].sent.map(frame => JSON.parse(frame)), [size]);

    // Disconnecting shows #banner-disc -> must refit.
    const fitsBeforeDisc = adapters[0].fitCalls;
    doc.getElementById('btn-sbar-disconnect').click();
    await settle();
    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.ok(adapters[0].fitCalls > fitsBeforeDisc, 'showing disconnected banner must refit');

    // Reconnecting flips status to connecting and hides #banner-disc before socket open -> must refit.
    const fitsBeforeHide = adapters[0].fitCalls;
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('banner-disc').hidden, true);
    assert.ok(adapters[0].fitCalls > fitsBeforeHide, 'hiding disconnected banner must refit');
    sockets[1].open();
    await settle();
    assert.deepEqual(sockets[1].sent.map(frame => JSON.parse(frame)), [size]);

    // WS exited control message calls openExitedSession and shows exited banner -> must refit.
    const fitsBeforeWsExit = adapters[0].fitCalls;
    sockets[1].receive(JSON.stringify({ type: 'exited', exitStatus: 0 }));
    await settle();
    await settle();
    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.ok(adapters[0].fitCalls > fitsBeforeWsExit, 'openExitedSession showing exited banner must refit');

    // Triggering #term-notice via unavailable clipboard on copy-attach must refit.
    const fitsBeforeNotice = adapters[0].fitCalls;
    doc.getElementById('btn-sbar-attach').click();
    await settle();
    assert.equal(doc.getElementById('term-notice').hidden, false);
    assert.ok(adapters[0].fitCalls > fitsBeforeNotice, 'showing notice banner must refit');
  } finally {
    page.close();
  }

  // Late document.fonts.ready resolution after pagehide must skip remeasureFont and fit.
  let resolveLateFonts;
  const lateFonts = new Promise((r) => { resolveLateFonts = r; });
  const page2 = await bootTerminalPage({
    width: 390,
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (target === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-s-b1', sessionId: 's-b1', expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
    setup: (w) => {
      Object.defineProperty(w.document, 'fonts', { configurable: true, value: { ready: lateFonts } });
    },
  });
  try {
    const { w, doc, adapters } = page2;
    doc.querySelector('#srail-list .sitem[data-session-id="s-b1"]').click();
    await settle();
    await settle();
    const fitsBeforeHide = adapters[0].fitCalls;
    w.dispatchEvent(new w.Event('pagehide'));
    resolveLateFonts();
    await settle();
    assert.equal(adapters[0].remeasureFontCalls, 0);
    assert.equal(adapters[0].fitCalls, fitsBeforeHide);
  } finally {
    page2.close();
  }
});

// Stylesheet and markup check: jsdom has no layout engine, viewport handler, or screen reader, so check
// terminal.html attributes and terminal.css rules directly.
// Bug it catches (#3765 slice 4): narrow phone .tbar clipped controls at <=420px, .tab-strip clipped
// .gtab.active's -1px bottom border bridge, light mode kept hardcoded dark shadows/backdrops, viewport meta
// lacked viewport-fit=cover / interactive-widget=resizes-content, or required ARIA/skip-link markup was missing.
test('terminal.html and terminal.css cover narrow phone header, tab bridge, light-mode shadows, viewport meta, and a11y markup', () => {
  const html = read('terminal.html');
  const sheet = read('terminal.css');
  const plain = sheet.replace(/\/\*[\s\S]*?\*\//g, '');
  const narrow = cssAt(420, sheet);
  const wide = cssAt(1280, sheet);

  assert.match(narrow, /\.tbar\s*\{[^}]*flex-wrap:\s*wrap;/);
  assert.match(narrow, /\.tbar\s*\{[^}]*height:\s*auto;/);
  assert.match(narrow, /\.tab-strip\s*\{[^}]*width:\s*100%;/);
  assert.match(wide, /\.tab-strip\s*\{[^}]*margin-bottom:\s*-1px;/);
  assert.match(wide, /\.tab-strip\s*\{[^}]*padding-bottom:\s*1px;/);
  assert.match(wide, /\.skip\s*\{/);
  assert.match(wide, /\.skip:focus\s*\{/);

  // No hardcoded dark rgba() shadows or backdrops outside :root theme variable definitions.
  for (const sel of ['\\.sendkey-menu', '\\.modal', '\\.srail-backdrop', '\\.ov-bg']) {
    const rule = wide.match(new RegExp(`${sel}\\s*\\{[^}]*\\}`))?.[0] || '';
    assert.ok(rule, `missing rule for ${sel}`);
    assert.doesNotMatch(rule, /rgba\(/);
  }
  const lightBlock = plain.match(/:root\[data-theme="light"\]\s*\{([^}]*)\}/)?.[1] || '';
  const mediaLightBlock = plain.match(/@media\s*\(prefers-color-scheme:\s*light\)\s*\{\s*:root:not\(\[data-theme\]\)\s*\{([^}]*)\}/)?.[1] || '';
  for (const token of ['--shadow-menu', '--shadow-modal', '--shadow-dock-left', '--shadow-dock-right', '--backdrop-rail', '--backdrop-modal']) {
    assert.match(lightBlock, new RegExp(`${token}:`));
    assert.match(mediaLightBlock, new RegExp(`${token}:`));
  }
  assert.doesNotMatch(lightBlock, /rgba\(0,\s*0,\s*0/);
  assert.doesNotMatch(mediaLightBlock, /rgba\(0,\s*0,\s*0/);

  const vp = html.match(/<meta\s+name="viewport"\s+content="([^"]+)"/)?.[1] || '';
  assert.match(vp, /\bviewport-fit=cover\b/);
  assert.match(vp, /\binteractive-widget=resizes-content\b/);

  const headerInner = html.match(/<header\s+class="tbar">([\s\S]*?)<\/header>/)?.[1] || '';
  assert.match(headerInner, /^\s*<a\s+class="skip"\s+href="#panes">/);
  assert.match(html, /<main[^>]*id="panes"[^>]*tabindex="-1"/);
  assert.match(html, /<button[^>]*id="btn-rail"[^>]*aria-label="[^"]+"/);
  // Bug it catches (#4960): #btn-rail used the ◧ glyph with a duplicate title and sat outside .tbar-right rules,
  // so it rendered as a tiny square, hid its icon on phones, or lost the open blue look at >= 600px.
  const dom = new JSDOM(html);
  try {
    const { document: doc, getComputedStyle } = dom.window;
    const rail = doc.getElementById('btn-rail');
    const find = doc.getElementById('btn-find');
    const pulse = doc.getElementById('btn-pulse');
    const railIcon = rail.querySelector('svg.tool-icon');
    const findIcon = find.querySelector('svg.tool-icon');
    assert.equal(rail.hasAttribute('title'), false);
    assert.equal(rail.getAttribute('aria-label'), 'Toggle session rail');
    assert.equal(rail.textContent.trim(), '');
    assert.ok(railIcon);
    assert.equal(railIcon.getAttribute('viewBox'), '0 0 24 24');
    assert.equal(railIcon.getAttribute('aria-hidden'), 'true');
    assert.ok(railIcon.querySelector('path[d="M3.5 5h17v14h-17zM9 5v14"]'));
    assert.ok(railIcon.querySelector('[fill="currentColor"][fill-opacity]'));
    const style = doc.createElement('style');
    doc.head.append(style);
    const props = ['width', 'height', 'stroke-width', 'stroke-linecap', 'stroke-linejoin', 'stroke', 'fill'];
    rail.classList.remove('on');
    pulse.setAttribute('aria-expanded', 'true');
    for (const width of [1440, 1024, 669, 600]) {
      style.textContent = cssAt(width, sheet);
      const rs = getComputedStyle(railIcon);
      const fs = getComputedStyle(findIcon);
      assert.equal(rs.display, 'block', `rail icon visible at ${width}px`);
      for (const p of props) assert.equal(rs.getPropertyValue(p), fs.getPropertyValue(p), `${p} at ${width}px`);
      assert.equal(getComputedStyle(rail).width, getComputedStyle(find).width, `button width at ${width}px`);
      assert.equal(getComputedStyle(rail).height, getComputedStyle(find).height, `button height at ${width}px`);
      rail.setAttribute('aria-expanded', 'true');
      const rOpen = getComputedStyle(rail);
      const pOpen = getComputedStyle(pulse);
      const openColor = rOpen.color;
      assert.equal(openColor, pOpen.color, `open color at ${width}px`);
      assert.equal(rOpen.backgroundColor, pOpen.backgroundColor, `open background at ${width}px`);
      assert.equal(rOpen.borderTopColor, pOpen.borderTopColor, `open border at ${width}px`);
      rail.setAttribute('aria-expanded', 'false');
      const rClosed = getComputedStyle(rail);
      const fClosed = getComputedStyle(find);
      assert.equal(rClosed.color, fClosed.color, `closed color at ${width}px`);
      assert.equal(rClosed.backgroundColor, fClosed.backgroundColor, `closed background at ${width}px`);
      assert.equal(rClosed.borderTopColor, fClosed.borderTopColor, `closed border at ${width}px`);
      assert.notEqual(openColor, rClosed.color, `open differs from closed at ${width}px`);
    }
    style.textContent = cssAt(669, sheet.replaceAll('(pointer: coarse)', '(min-width: 0px)'));
    assert.equal(getComputedStyle(railIcon).width, '21px');
    assert.equal(getComputedStyle(rail).width, '44px');
    assert.equal(getComputedStyle(rail).height, '44px');
    // E1 (#4960, #4967): at 600 px on touch screens, #btn-browser stays visible and #btn-split/#btn-upload/#btn-history/#btn-popout move off the bar so an unlocked Chat session fits on one row.
    const browserSheet = read('terminal-browser.css');
    style.textContent = cssAt(600, `${sheet}\n${browserSheet}`.replaceAll('(pointer: coarse)', '(min-width: 0px)'));
    const rightGroup = doc.querySelector('.tbar-right');
    doc.getElementById('view-toggle').hidden = false;
    doc.getElementById('btn-browser').hidden = false;
    doc.getElementById('btn-popout').hidden = false;
    assert.equal(getComputedStyle(doc.getElementById('btn-split')).display, 'none');
    assert.notEqual(getComputedStyle(doc.getElementById('btn-browser')).display, 'none');
    assert.equal(getComputedStyle(doc.getElementById('btn-upload')).display, 'none');
    assert.equal(getComputedStyle(doc.getElementById('btn-history')).display, 'none');
    assert.equal(getComputedStyle(doc.getElementById('btn-popout')).display, 'none');
    assert.equal(getComputedStyle(doc.getElementById('more-phone-tools')).display, 'contents');
    const visibleRight = [...rightGroup.querySelectorAll(':scope > .tbtn, :scope > details > summary, #view-toggle > [data-view-mode]')]
      .filter((el) => getComputedStyle(el).display !== 'none');
    assert.equal(visibleRight.length, 9);
    const rightWidth = visibleRight.reduce((sum, el) => sum + parseFloat(getComputedStyle(el).width), 0)
      + 4 + parseFloat(getComputedStyle(pulse).marginLeft || '0');
    assert.ok(18 + 5 + parseFloat(getComputedStyle(rail).width) + rightWidth <= 600 - 12, `600px row overflows: ${rightWidth}`);
    // At 640 px touch, all 12 buttons (including #btn-browser and #btn-upload) fit on one row.
    style.textContent = cssAt(640, `${sheet}\n${browserSheet}`.replaceAll('(pointer: coarse)', '(min-width: 0px)'));
    assert.notEqual(getComputedStyle(doc.getElementById('btn-browser')).display, 'none');
    assert.notEqual(getComputedStyle(doc.getElementById('btn-upload')).display, 'none');
    const visible640 = [...rightGroup.querySelectorAll(':scope > .tbtn, :scope > details > summary, #view-toggle > [data-view-mode]')]
      .filter((el) => getComputedStyle(el).display !== 'none');
    assert.equal(visible640.length, 12);
    const rightWidth640 = visible640.reduce((sum, el) => sum + parseFloat(getComputedStyle(el).width), 0)
      + 4 + 6 + 4 + parseFloat(getComputedStyle(pulse).marginLeft || '0');
    assert.ok(18 + 5 + parseFloat(getComputedStyle(rail).width) + rightWidth640 <= 640 - 12, `640px row overflows: ${rightWidth640}`);
    // E2: at 390 px touch (tall >= 500 px or short portrait .upright), #btn-rail is 44 px with a 21 px icon inside .tbar
    // while .tbar-right text buttons keep their phone heights (32/26 px, or 30/24 px under 500 px high);
    // narrow landscape (568 x 320 px, not .upright) keeps the compact 32 px bar, 30 px button and 18 px icon.
    const shell = doc.getElementById('term-shell');
    const tbar = doc.querySelector('.tbar');
    const displayBtn = doc.getElementById('btn-display');
    const mobileViewBtn = doc.querySelector('#mobile-view-toggle [data-view-mode="chat"]');
    for (const [label, width, h, upright, tbtnH, segH] of [
      ['390x844', 390, '(min-height: 500px)', false, '32px', '26px'],
      ['390x480 portrait', 390, '(max-height: 499px)', true, '30px', '24px'],
    ]) {
      shell.classList.toggle('upright', upright);
      style.textContent = cssAt(width, sheet.replaceAll('(pointer: coarse)', '(min-width: 0px)').replaceAll(h, '(min-width: 0px)'));
      assert.equal(getComputedStyle(railIcon).display, 'block', `rail icon visible at ${label}`);
      assert.equal(getComputedStyle(railIcon).width, '21px', `rail icon width at ${label}`);
      assert.equal(getComputedStyle(rail).width, '44px', `rail width at ${label}`);
      assert.equal(getComputedStyle(rail).height, '44px', `rail height at ${label}`);
      assert.equal(getComputedStyle(displayBtn).width, 'auto', `display width at ${label}`);
      assert.equal(getComputedStyle(displayBtn).height, tbtnH, `display height at ${label}`);
      assert.equal(getComputedStyle(mobileViewBtn).width, 'auto', `mobile view width at ${label}`);
      assert.equal(getComputedStyle(mobileViewBtn).height, segH, `mobile view height at ${label}`);
      assert.equal(getComputedStyle(tbar).minHeight, '45px', `tbar min-height at ${label}`);
      assert.equal(getComputedStyle(tbar).maxHeight, 'none', `tbar max-height at ${label}`);
      assert.equal(getComputedStyle(findIcon).display, 'none', `find icon hidden at ${label}`);
    }
    shell.classList.remove('upright');
    style.textContent = cssAt(568, sheet.replaceAll('(pointer: coarse)', '(min-width: 0px)').replaceAll('(max-height: 499px)', '(min-width: 0px)'));
    assert.equal(getComputedStyle(tbar).height, '32px', 'tbar height at 568x320 landscape');
    assert.equal(getComputedStyle(tbar).minHeight, '0px', 'tbar min-height at 568x320 landscape');
    assert.equal(getComputedStyle(tbar).maxHeight, '32px', 'tbar max-height at 568x320 landscape');
    assert.equal(getComputedStyle(rail).width, 'auto', 'rail width at 568x320 landscape');
    assert.equal(getComputedStyle(rail).height, '30px', 'rail height at 568x320 landscape');
    assert.equal(getComputedStyle(railIcon).width, '18px', 'rail icon width at 568x320 landscape');
    assert.equal(getComputedStyle(displayBtn).height, '30px', 'display height at 568x320 landscape');
    assert.equal(getComputedStyle(mobileViewBtn).height, '24px', 'mobile view height at 568x320 landscape');
    assert.equal(getComputedStyle(findIcon).display, 'none', 'find icon hidden at 568x320 landscape');
    // Verify #btn-rail and #btn-find share one 44 px button rule and one 21 px icon rule across the whole
    // stylesheet (no duplicate behind any other @media cutoff), the < 600 px phone overrides copy no literal
    // px sizes, and base phone rules read the same --tbar-* custom properties as those overrides.
    const parsed = parseTerminalSheet(sheet);
    try {
      const all = parsed.allRules();
      const sizeRules44 = all.filter(({ rule: r }) => (r.selectorText.includes('.btn-rail') || r.selectorText.includes('.tbar-right'))
        && (r.style.getPropertyValue('--touch-btn-size').trim() === '44px'
          || r.style.getPropertyValue('width').trim() === '44px'
          || r.style.getPropertyValue('height').trim() === '44px'));
      assert.equal(sizeRules44.length, 1, `expected one shared 44px button rule, got: ${sizeRules44.map((x) => `${x.cond} ${x.rule.selectorText}`).join('; ')}`);
      assert.equal(sizeRules44[0].cond, '(pointer: coarse)');
      assert.match(sizeRules44[0].rule.selectorText, /\.btn-rail/);
      assert.match(sizeRules44[0].rule.selectorText, /\.tbar-right/);
      const iconRules21 = all.filter(({ rule: r }) => r.selectorText.includes('.tool-icon')
        && (r.selectorText.includes('.btn-rail') || r.selectorText.includes('.tbar-right'))
        && (r.style.getPropertyValue('--tool-icon-size').trim() === '21px'
          || r.style.getPropertyValue('width').trim() === '21px'
          || r.style.getPropertyValue('height').trim() === '21px'));
      assert.equal(iconRules21.length, 1, `expected one shared 21px icon rule, got: ${iconRules21.map((x) => `${x.cond} ${x.rule.selectorText}`).join('; ')}`);
      assert.equal(iconRules21[0].cond, '(pointer: coarse)');
      assert.match(iconRules21[0].rule.selectorText, /\.btn-rail/);
      assert.match(iconRules21[0].rule.selectorText, /\.tbar-right/);
      for (const cond of ['(pointer: coarse) and (max-width: 599px)', '(pointer: coarse) and (max-width: 599px) and (max-height: 499px)']) {
        for (const r of parsed.rulesIn(cond)) {
          if (!r.selectorText.includes('#term-shell')) continue;
          assert.doesNotMatch(r.style.cssText, /\d+px/, `phone override ${cond} (${r.selectorText}) repeats a px size`);
        }
      }
      assert.equal(parsed.decl('(pointer: coarse)', '.tbar .tbtn', 'height'), 'var(--tbar-tbtn-h)');
      assert.equal(parsed.decl('(pointer: coarse)', '.tbar .tbtn', 'min-height'), 'var(--tbar-tbtn-h)');
      const landCond = '(pointer: coarse) and (max-height: 499px)';
      assert.equal(parsed.decl(landCond, '.tbar', 'height'), 'var(--tbar-h)');
      assert.equal(parsed.decl(landCond, '.tbar', 'min-height'), 'var(--tbar-min-h)');
      assert.equal(parsed.decl(landCond, '.tbar', 'max-height'), 'var(--tbar-max-h)');
      assert.equal(parsed.decl(landCond, '.tbar .tbtn', 'height'), 'var(--tbar-tbtn-h)');
      assert.equal(parsed.decl(landCond, '.tbar .tbtn', 'min-height'), 'var(--tbar-tbtn-h)');
    } finally {
      parsed.close();
    }
    // E3: at 500 px desktop (hover: hover), #btn-rail keeps its ::after tooltip on both hover and keyboard focus.
    const hover500 = cssAt(500, sheet.replaceAll('(hover: hover)', '(min-width: 0px)'));
    style.textContent = hover500;
    assert.equal(getComputedStyle(rail).position, 'relative');
    assert.match(hover500, /\.btn-rail:focus-visible::after\s*\{\s*content:\s*attr\(aria-label\);/);
    assert.match(hover500, /\.btn-rail:hover::after\s*\{\s*content:\s*attr\(aria-label\);/);
    assert.match(hover500, /#btn-rail::after\s*\{\s*left:\s*0;\s*transform:\s*none;/);
    assert.match(hover500, /:is\(\.btn-rail,\s*\.tbar-right\s*:is\(\.tbtn,\s*\[data-view-mode\]\)\)::after\s*\{[^}]*position:\s*absolute;/);
  } finally {
    dom.window.close();
  }
  assert.match(html, /<div[^>]*id="tab-list"[^>]*role="tablist"/);
  assert.match(html, /<summary[^>]*id="sendkey-summary"[^>]*aria-controls="sendkey-list"[^>]*aria-expanded="false"/);
  for (const id of ['sbar-session', 'sbar-state', 'sbar-lock']) {
    assert.match(html, new RegExp(`<span[^>]*id="${id}"[^>]*role="status"`), `${id} needs role="status"`);
  }
  for (const id of ['unlock-code', 'policy-mode', 'policy-owner', 'policy-origin', 'policy-code']) {
    const tag = html.match(new RegExp(`<(?:input|select)[^>]*id="${id}"[^>]*>`))?.[0] || '';
    const desc = tag.match(/\baria-describedby="([^"]+)"/)?.[1] || '';
    assert.ok(desc, `${id} needs aria-describedby`);
    for (const ref of desc.split(/\s+/)) {
      assert.match(html, new RegExp(`id="${ref}"`), `${id} aria-describedby references missing #${ref}`);
    }
  }
});

// Bug it catches (#3765 slice 4): tablist buttons lacked role="tab" / aria-selected, and #sendkey-summary
// left aria-expanded stale when opening or closing the Send key menu.
test('tabs expose role="tab" with synced aria-selected and #sendkey-summary tracks menu open state', async () => {
  const sessions = [
    { id: 's-a', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-b', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const page = await bootLayoutPage({ width: 1200, sessions });
  try {
    const { w, doc, sockets } = page;
    assert.equal(doc.getElementById('term-switch'), null);
    assert.equal(doc.querySelectorAll('.sitem').length, 2);
    assert.equal(doc.querySelector('.sitem-close').textContent, '×');
    doc.querySelector('#srail-list .sitem[data-session-id="s-a"]').click();
    await settle();
    await settle();
    sockets[0].open();
    await settle();

    const tabBtns = () => [...doc.querySelectorAll('#project-tabs .project-tab')];
    assert.equal(tabBtns().length, 2);
    assert.equal(tabBtns()[0].getAttribute('role'), 'tab');
    assert.equal(tabBtns()[0].getAttribute('aria-selected'), 'true');
    assert.equal(tabBtns()[1].getAttribute('role'), 'tab');
    assert.equal(tabBtns()[1].getAttribute('aria-selected'), 'false');

    tabBtns()[1].click();
    await settle();
    await settle();
    assert.equal(tabBtns()[0].getAttribute('aria-selected'), 'false');
    assert.equal(tabBtns()[1].getAttribute('aria-selected'), 'true');

    const menu = doc.getElementById('sendkey-menu');
    const summary = doc.getElementById('sendkey-summary');
    assert.equal(summary.getAttribute('aria-controls'), 'sendkey-list');
    assert.equal(summary.getAttribute('aria-expanded'), 'false');

    sockets[1].open();
    await settle();
    menu.open = true;
    menu.dispatchEvent(new w.Event('toggle'));
    assert.equal(summary.getAttribute('aria-expanded'), 'true');

    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(menu.open, false);
    assert.equal(summary.getAttribute('aria-expanded'), 'false');
  } finally {
    page.close();
  }
});

// Bug it catches (#3779 slice 1): hiding the embedded Terminal tab shrank #term-frame to 0x0,
// which cleared Split mode, dropped font size to 12, and sent 2x1 resize frames via window.resize,
// ResizeObserver, or openExitedSession on a hidden pane.
test('hiding the terminal viewport to 0x0 preserves Split and a mixed resize burst fits both panes only at the last size', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const observers = [];
  const rawAdapters = [];
  const baseFactory = makeFakeTermAdapter(rawAdapters);
  let vv;
  let forceNullFit = false;
  const termAdapter = {
    ...baseFactory,
    createTermAdapter() {
      const a = baseFactory.createTermAdapter();
      const realFit = a.fit.bind(a);
      a.fit = () => (forceNullFit ? null : { ...realFit(), rows: vv.height / 20 });
      return a;
    },
  };
  const page = await bootTerminalPage({
    width: 1280,
    termAdapter,
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (target === '/api/terms/ticket' && method === 'POST') {
        const body = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${body.sessionId}`, sessionId: body.sessionId, expiresIn: 15 });
      }
      if (target.includes('/history')) {
        return jsonResp({ lines: ['done'] });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
    setup: (w) => {
      Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 800 });
      vv = makeFakeVisualViewport(w, { height: 800 });
      w.ResizeObserver = class FakeResizeObserver {
        constructor(cb) {
          this.cb = cb;
          this.targets = [];
          observers.push(this);
        }
        observe(el) { this.targets.push(el); }
        disconnect() {}
        trigger(entries) { this.cb(entries); }
      };
    },
  });
  try {
    const { w, doc, sockets } = page;
    const adapters = rawAdapters;
    const shell = doc.getElementById('term-shell');
    const splitBtn = doc.getElementById('btn-split');
    const paneHost = doc.getElementById('pane-host');
    const obs = observers.find((o) => o.targets.includes(paneHost));
    assert.ok(obs, 'expected ResizeObserver on #pane-host');

    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();

    splitBtn.click();
    await settle();
    await settle();
    sockets[1].open();

    assert.equal(shell.classList.contains('split-mode'), true);
    assert.equal(splitBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].mountOpts.terminalOptions.fontSize, 15);
    assert.equal(adapters[1].mountOpts.terminalOptions.fontSize, 15);

    const timers = installFakeTimers(w);
    const resizeAtZero = (width, height) => {
      setViewportWidth(w, width);
      Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: height });
      w.dispatchEvent(new w.Event('resize'));
    };

    const fits0Before = adapters[0].fitCalls;
    const fits1Before = adapters[1].fitCalls;
    const sent0Before = sockets[0].sent.length;
    const sent1Before = sockets[1].sent.length;
    const font0Before = adapters[0].fontSizeCalls.length;
    const font1Before = adapters[1].fontSizeCalls.length;

    // Switching tabs during a pending resize must not apply the narrow font at 0x0.
    w.dispatchEvent(new w.Event('resize'));
    resizeAtZero(0, 0);
    obs.trigger([{ target: paneHost, contentRect: { width: 0, height: 0 } }]);
    timers.flush(150);

    assert.equal(shell.classList.contains('split-mode'), true, 'Split mode must survive 0x0 resize');
    assert.equal(splitBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].fontSizeCalls.length, font0Before, 'font size must not change on 0x0 resize');
    assert.equal(adapters[1].fontSizeCalls.length, font1Before, 'font size must not change on 0x0 resize');
    assert.equal(adapters[0].fitCalls, fits0Before, 'pane 1 must not refit while 0x0');
    assert.equal(adapters[1].fitCalls, fits1Before, 'pane 2 must not refit while 0x0');
    assert.equal(sockets[0].sent.length, sent0Before, 'pane 1 must not send resize while 0x0');
    assert.equal(sockets[1].sent.length, sent1Before, 'pane 2 must not send resize while 0x0');

    // Ten events on restore must pin immediately and share one trailing fit per pane.
    resizeAtZero(1280, 800);
    for (const height of [700, 600, 500]) {
      vv.height = height;
      vv.emit('resize');
      resizeAtZero(1280, 800);
      const previous = timers.timers.at(-1);
      obs.trigger([{ target: paneHost, contentRect: { width: 1280, height } }]);
      assert.equal(previous.cleared, true, 'pane resize must restart the delay');
      assert.equal(shell.classList.contains('vv-pin'), true);
      assert.equal(shell.style.getPropertyValue('--term-vvh'), `${height}px`);
    }
    timers.flush(149);
    assert.equal(adapters[0].fitCalls, fits0Before);
    assert.equal(adapters[1].fitCalls, fits1Before);
    timers.flush(150);
    assert.equal(shell.classList.contains('split-mode'), true);
    assert.equal(splitBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].fontSizeCalls.at(-1), 15);
    assert.equal(adapters[1].fontSizeCalls.at(-1), 15);
    assert.equal(adapters[0].fitCalls, fits0Before + 1);
    assert.equal(adapters[1].fitCalls, fits1Before + 1);
    for (const [i, before] of [sent0Before, sent1Before].entries()) {
      assert.equal(sockets[i].sent.length, before + 1);
      assert.deepEqual(JSON.parse(sockets[i].sent[before]), { type: 'resize', cols: 120, rows: 25 });
    }

    // ResizeObserver firing with a 0x0 or 800x0 contentRect while viewport is non-zero must still no-op.
    const fitsAfterRestore = adapters[0].fitCalls;
    const sentAfterRestore = sockets[0].sent.length;
    obs.trigger([{ target: paneHost, contentRect: { width: 0, height: 0 } }]);
    obs.trigger([{ target: paneHost, contentRect: { width: 800, height: 0 } }]);
    timers.flush(150);
    assert.equal(adapters[0].fitCalls, fitsAfterRestore);
    assert.equal(sockets[0].sent.length, sentAfterRestore);

    // openExitedSession on a hidden pane must not refit or send resize even when banner visibility is unchanged.
    const pane2 = doc.querySelector('.pane[data-session-id="s-2"]');
    pane2.hidden = true;
    const fits2Hidden = adapters[1].fitCalls;
    const sent2Hidden = sockets[1].sent.length;
    sockets[1].receive(JSON.stringify({ type: 'exited', exitStatus: 0 }));
    await settle();
    await settle();
    assert.equal(adapters[1].fitCalls, fits2Hidden, 'hidden exited pane must not refit');
    assert.equal(sockets[1].sent.length, sent2Hidden, 'hidden exited pane must not send resize');

    // If adapter.fit() returns null (hidden/0x0 container), fitAndResize must not send a stale resize frame.
    const sent0Null = sockets[0].sent.length;
    forceNullFit = true;
    resizeAtZero(1280, 800);
    timers.flush(150);
    assert.equal(sockets[0].sent.length, sent0Null, 'null fit() must not send resize frame');

    // Closing tabs alone masks a leaked fit callback, so check cancellation too.
    forceNullFit = false;
    const beforeHide = adapters.map(a => a.fitCalls);
    resizeAtZero(1440, 800);
    const pending = timers.timers.at(-1);
    w.dispatchEvent(new w.Event('pagehide'));
    timers.flush(150);
    assert.equal(pending.cleared, true);
    assert.deepEqual(adapters.map(a => a.fitCalls), beforeHide);
  } finally {
    page.close();
  }
});

const NOTICE_TEST_SESSION = { id: 's-clip', kind: 'shell-local', repo: 'api', label: 'api shell', attachCommand: "tmux attach -t '=s-clip'" };
const NOTICE_CLIP_ERR = "Clipboard write is unavailable. Attach command: tmux attach -t '=s-clip'";

function bootNoticePage(width, extraTerms = {}) {
  return bootTerminalPage({
    width,
    clipboard: { writeText: async () => { throw new Error('denied'); } },
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [NOTICE_TEST_SESSION], targets: [], ...extraTerms });
      }
      if (target === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-s-clip', sessionId: 's-clip', expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
  });
}

// Bug it catches (#3932): sticky clipboard error notices in #term-notice had no dismiss button, so they stayed
// pinned until page reload; on touch viewports, dismissing must not pop the soft keyboard by focusing the terminal.
test('dismiss button clears sticky clipboard notice and refits terminal on touch without focusing', async () => {
  const page = await bootNoticePage(390);
  try {
    const { doc, sockets, adapters } = page;
    const notice = doc.getElementById('term-notice');
    const noticeText = doc.getElementById('term-notice-text');
    const dismissBtn = doc.getElementById('btn-notice-dismiss');
    assert.ok(noticeText, 'expected #term-notice-text inside #term-notice');
    assert.ok(dismissBtn, 'expected #btn-notice-dismiss inside #term-notice');
    assert.equal(dismissBtn.getAttribute('aria-label'), 'Dismiss notice');
    assert.equal(notice.hidden, true);
    assert.equal(dismissBtn.hidden, true);

    doc.querySelector('#srail-list .sitem[data-session-id="s-clip"]').click();
    await settle();
    await settle();
    sockets[0].open();

    doc.getElementById('btn-sbar-attach').click();
    await settle();
    assert.equal(notice.hidden, false);
    assert.equal(dismissBtn.hidden, false);
    assert.equal(notice.textContent, NOTICE_CLIP_ERR);
    assert.equal(noticeText.textContent, NOTICE_CLIP_ERR);

    const fitsBeforeDismiss = adapters[0].fitCalls;
    const focusBeforeDismiss = adapters[0].focusCalls;
    dismissBtn.click();
    await settle();
    assert.equal(notice.hidden, true);
    assert.equal(dismissBtn.hidden, true);
    assert.equal(notice.textContent, '');
    assert.equal(noticeText.textContent, '');
    assert.ok(adapters[0].fitCalls > fitsBeforeDismiss, 'dismissing notice banner must refit active terminal');
    assert.equal(adapters[0].focusCalls, focusBeforeDismiss, 'dismissing notice must not focus terminal on touch');
  } finally {
    page.close();
  }
});

// Bug it catches (#3932, E1): dismissing a notice on desktop hid the clicked button and dropped keyboard focus
// instead of returning it to the active terminal.
test('dismiss button returns focus to active terminal on desktop', async () => {
  const page = await bootNoticePage(1200);
  try {
    const { doc, sockets, adapters } = page;
    const notice = doc.getElementById('term-notice');
    const dismissBtn = doc.getElementById('btn-notice-dismiss');

    doc.querySelector('#srail-list .sitem[data-session-id="s-clip"]').click();
    await settle();
    await settle();
    sockets[0].open();

    doc.getElementById('btn-sbar-attach').click();
    await settle();
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, NOTICE_CLIP_ERR);
    assert.equal(dismissBtn.hidden, false);

    const fitsBeforeDismiss = adapters[0].fitCalls;
    const focusBeforeDismiss = adapters[0].focusCalls;
    dismissBtn.click();
    await settle();
    assert.equal(notice.hidden, true);
    assert.equal(dismissBtn.hidden, true);
    assert.ok(adapters[0].fitCalls > fitsBeforeDismiss, 'dismissing notice banner must refit active terminal');
    assert.equal(adapters[0].focusCalls, focusBeforeDismiss + 1, 'dismissing notice must return focus to terminal on desktop');
  } finally {
    page.close();
  }
});

// Bug it catches (#3932): lasting hostError banners must not show the dismiss button and must reappear
// when a sticky notice shown on top of them is dismissed.
test('dismiss button stays hidden for lasting hostError and reveals it after dismissing a notice', async () => {
  const hostErr = 'build host unreachable';
  const page = await bootNoticePage(390, { hostError: hostErr });
  try {
    const { doc, sockets } = page;
    const notice = doc.getElementById('term-notice');
    const dismissBtn = doc.getElementById('btn-notice-dismiss');
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, hostErr);
    assert.equal(dismissBtn.hidden, true);

    doc.querySelector('#srail-list .sitem[data-session-id="s-clip"]').click();
    await settle();
    await settle();
    sockets[0].open();

    doc.getElementById('btn-sbar-attach').click();
    await settle();
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, NOTICE_CLIP_ERR);
    assert.equal(dismissBtn.hidden, false);

    dismissBtn.click();
    await settle();
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, hostErr);
    assert.equal(dismissBtn.hidden, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#3932, E4): dismissing a notice on desktop when no terminal tab is open hid the focused
// dismiss button and dropped keyboard focus instead of falling back to the visible new-terminal button.
test('dismiss button falls back to empty-state New button on desktop when no terminal is open', async () => {
  const page = await bootTerminalPage({
    width: 1200,
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: true, sessions: [], targets: [] });
      }
      if (target === '/api/terms/lock' && method === 'POST') {
        return jsonResp('lock failed', 500);
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
  });
  try {
    const { doc } = page;
    const notice = doc.getElementById('term-notice');
    const dismissBtn = doc.getElementById('btn-notice-dismiss');
    const emptyNew = doc.getElementById('btn-empty-new');

    doc.getElementById('btn-lock-toggle').click();
    await settle();
    await settle();
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, 'lock failed');
    assert.equal(dismissBtn.hidden, false);

    dismissBtn.focus();
    assert.equal(doc.activeElement, dismissBtn);
    dismissBtn.click();
    await settle();
    assert.equal(notice.hidden, true);
    assert.equal(dismissBtn.hidden, true);
    assert.equal(doc.activeElement, emptyNew, 'dismissing notice with no open terminal must focus fallback New button');
  } finally {
    page.close();
  }
});

function bootVvPage({ width = 390, innerHeight = 844, embedded = false, vvOpts = {}, setup = null } = {}) {
  let vv = null;
  const scrollCalls = [];
  const session = { id: 's-vv', kind: 'shell-local', repo: 'api', label: 'api shell' };
  const p = bootTerminalPage({
    width,
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: true, sessions: [session], targets: [] });
      }
      if (target === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-vv', sessionId: session.id, expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
    setup: (w) => {
      Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: innerHeight });
      w.scrollTo = (x, y) => { scrollCalls.push([x, y]); };
      Object.defineProperty(w, 'scrollY', { configurable: true, writable: true, value: 0 });
      if (embedded) {
        Object.defineProperty(w, 'self', { configurable: true, value: {} });
      }
      vv = makeFakeVisualViewport(w, { height: innerHeight, ...vvOpts });
      if (typeof setup === 'function') setup(w);
    },
  });
  return p.then((page) => ({ ...page, vv, scrollCalls }));
}

// Stylesheet check: jsdom performs no layout, so verify .shell-app.embedded and .shell-app.vv-pin rules directly.
// Bug it catches (#3930 D2): embedded terminal lagged behind #term-frame using 100dvh, or standalone .vv-pin
// lacked fixed positioning and CSS custom property height/top bindings above the mobile soft keyboard.
test('terminal.css sets height: 100% on .shell-app.embedded and fixed vv-pin bindings', () => {
  const sheet = read('terminal.css');
  assert.match(sheet, /\.shell-app\.embedded\s*\{\s*height:\s*100%;\s*\}/);
  const pinBlock = sheet.match(/\.shell-app\.vv-pin\s*\{([^}]*)\}/)?.[1] || '';
  assert.match(pinBlock, /position:\s*fixed;/);
  assert.match(pinBlock, /top:\s*var\(--term-vv-top,\s*0px\);/);
  assert.match(pinBlock, /left:\s*0;/);
  assert.match(pinBlock, /right:\s*0;/);
  assert.match(pinBlock, /height:\s*var\(--term-vvh,\s*100dvh\);/);
  // Safe-area check: jsdom performs no layout or env() resolution, so verify top/bottom inset rules directly.
  // Bug it catches (#4627): standalone /terminal omitted top/bottom safe areas or padded above the open keyboard.
  assert.match(sheet, /\.shell-app:not\(\.embedded\)\s*\{[^}]*padding-top:\s*env\(safe-area-inset-top\);/);
  assert.match(sheet, /\.shell-app:not\(\.embedded\)\s*\{[^}]*padding-bottom:\s*env\(safe-area-inset-bottom\);/);
  assert.match(sheet, /\.shell-app\.keyboard-open:not\(\.embedded\),\s*\.shell-app\.vv-pin:not\(\.embedded\)\s*\{\s*padding-bottom:\s*0;\s*\}/);
});

// Bug it catches (#3930 D2): standalone /terminal failed to pin #term-shell above the mobile soft keyboard,
// refit on height change, skip pinch-zoom/zero heights, restore styles/scroll, or dismiss keyboardOpen after >= 100px shrink.
test('standalone visualViewport resize/scroll pins #term-shell, refits, ignores pinch-zoom and zero height, and restores with keyboard dismissal', async () => {
  const page = await bootVvPage({ width: 390, innerHeight: 844 });
  try {
    const { w, doc, sockets, adapters, vv, scrollCalls } = page;
    const shell = doc.getElementById('term-shell');
    const kbdBtn = doc.querySelector('.touch-key[data-touch-key="Keyboard"]');

    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // Open soft keyboard via Keyboard button so we can verify recovery resets keyboardOpen and inputMode.
    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');
    assert.equal(shell.classList.contains('vv-pin'), false);

    // Shrink by 364px (>= 100px) with offsetTop 24 -> pins, sets vars, refits once.
    const fitsBeforeShrink = adapters[0].fitCalls;
    const timers = installFakeTimers(w);
    vv.height = 480;
    vv.offsetTop = 24;
    vv.emit('resize');
    assert.equal(shell.classList.contains('vv-pin'), true);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '480px');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '24px');
    timers.flush(150);
    assert.equal(adapters[0].fitCalls, fitsBeforeShrink + 1);

    // Scroll changes offsetTop only -> updates --term-vv-top without redundant refit.
    vv.offsetTop = 40;
    vv.emit('scroll');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '40px');
    timers.flush(150);
    assert.equal(adapters[0].fitCalls, fitsBeforeShrink + 1);

    // Pinch-zoom (scale > 1.01) and zero height are ignored without mutating styles or fitting.
    vv.scale = 1.5;
    vv.height = 300;
    vv.offsetTop = 100;
    vv.emit('resize');
    timers.flush(150);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '480px');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '40px');
    assert.equal(adapters[0].fitCalls, fitsBeforeShrink + 1);

    vv.scale = 1;
    vv.height = 0;
    vv.emit('resize');
    timers.flush(150);
    assert.equal(shell.classList.contains('vv-pin'), true);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '480px');
    assert.equal(adapters[0].fitCalls, fitsBeforeShrink + 1);

    // Returning to full height clears .vv-pin and vars, scrolls back to (0,0), refits, and dismisses keyboardOpen.
    Object.defineProperty(w, 'scrollY', { configurable: true, writable: true, value: 40 });
    vv.height = 844;
    vv.offsetTop = 0;
    vv.emit('resize');
    assert.equal(shell.classList.contains('vv-pin'), false);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '');
    assert.deepEqual(scrollCalls, [[0, 0]]);
    timers.flush(150);
    assert.equal(adapters[0].fitCalls, fitsBeforeShrink + 2);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(kbdBtn.classList.contains('on'), false);
    assert.equal(adapters[0].inputMode, 'none');
  } finally {
    page.close();
  }
});

// Bug it catches (#3930 D2): sub-100px visualViewport shrinks (e.g. browser chrome) wrongly reset keyboardOpen,
// or an exact 100px shrink failed to trigger handleKeyboardDismissed() on restore.
test('visualViewport dismisses keyboardOpen only after recovering from a >= 100px shrink', async () => {
  const page = await bootVvPage({ width: 390, innerHeight: 844 });
  try {
    const { doc, sockets, adapters, vv } = page;
    const shell = doc.getElementById('term-shell');
    const kbdBtn = doc.querySelector('.touch-key[data-touch-key="Keyboard"]');

    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');

    // 99px shrink pins and restores without dismissing keyboardOpen.
    vv.height = 745;
    vv.emit('resize');
    assert.equal(shell.classList.contains('vv-pin'), true);
    vv.height = 844;
    vv.emit('resize');
    assert.equal(shell.classList.contains('vv-pin'), false);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');

    // Exact 100px shrink triggers handleKeyboardDismissed() on restore.
    vv.height = 744;
    vv.emit('resize');
    assert.equal(shell.classList.contains('vv-pin'), true);
    vv.height = 844;
    vv.emit('resize');
    assert.equal(shell.classList.contains('vv-pin'), false);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(adapters[0].inputMode, 'none');
  } finally {
    page.close();
  }
});

// Bug it catches (#3930 E1): with interactive-widget=resizes-content on Android Chrome, innerHeight shrinks
// together with visualViewport.height, so innerHeight - vv.height stayed 0 and Android Back never called
// handleKeyboardDismissed(); also ensures stepped animations wait for full height and rotation does not dismiss.
test('resizes-content shrink dismisses keyboardOpen on Android Chrome recovery, not on < 100px or rotation', async () => {
  const page = await bootVvPage({ width: 390, innerHeight: 844 });
  try {
    const { w, doc, sockets, adapters, vv } = page;
    const shell = doc.getElementById('term-shell');
    const kbdBtn = doc.querySelector('.touch-key[data-touch-key="Keyboard"]');
    const setSize = (width, height) => {
      setViewportWidth(w, width);
      Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: height });
      vv.height = height;
      vv.emit('resize');
    };

    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // 99px shrink with innerHeight following vv.height does not pin or dismiss.
    kbdBtn.click();
    setSize(390, 745);
    assert.equal(shell.classList.contains('vv-pin'), false);
    setSize(390, 844);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');

    // Stepped shrink (each step < 100px, total >= 100px) does not pin or dismiss mid-animation, then dismisses at 844.
    setSize(390, 790);
    setSize(390, 740);
    setSize(390, 480);
    assert.equal(shell.classList.contains('vv-pin'), false);
    setSize(390, 580);
    setSize(390, 780);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');
    setSize(390, 844);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(kbdBtn.classList.contains('on'), false);
    assert.equal(adapters[0].inputMode, 'none');

    // Device rotation (width changes) resets the baseline height so rotating back does not dismiss keyboardOpen.
    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    setSize(844, 390);
    setSize(390, 844);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');
  } finally {
    page.close();
  }
});

// Bug it catches (#3930 D2): pagehide leaked visualViewport listeners or left stale vv-pin inline styles.
test('pagehide removes visualViewport listeners and ignores later resize/scroll events', async () => {
  const page = await bootVvPage({ width: 390, innerHeight: 844 });
  try {
    const { w, doc, sockets, adapters, vv } = page;
    const shell = doc.getElementById('term-shell');

    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    assert.equal(vv.counts.resize, 1);
    assert.equal(vv.counts.scroll, 1);

    vv.height = 500;
    vv.emit('resize');
    assert.equal(shell.classList.contains('vv-pin'), true);

    const fitsAtHide = adapters[0].fitCalls;
    w.dispatchEvent(new w.Event('pagehide'));
    assert.equal(vv.counts.resize, 0);
    assert.equal(vv.counts.scroll, 0);
    assert.equal(shell.classList.contains('vv-pin'), false);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '');

    vv.height = 420;
    vv.offsetTop = 18;
    vv.emit('resize');
    vv.emit('scroll');
    assert.equal(shell.classList.contains('vv-pin'), false);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '');
    assert.equal(adapters[0].fitCalls, fitsAtHide);
  } finally {
    page.close();
  }
});

function setVvSize(w, vv, width, height) {
  setViewportWidth(w, width);
  Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: height });
  vv.height = height;
  w.dispatchEvent(new w.Event('resize'));
  vv.emit('resize');
}

// Bug it catches (#3930 E3a): rotating a phone while Keyboard is on saved the short keyboard height as the
// landscape baseHeight, so Android Back returning to full landscape height never called handleKeyboardDismissed().
test('rotating with Keyboard open still dismisses keyboardOpen when Android Back restores landscape height', async () => {
  const page = await bootVvPage({ width: 390, innerHeight: 844 });
  try {
    const { w, doc, sockets, adapters, vv } = page;
    const kbdBtn = doc.querySelector('.touch-key[data-touch-key="Keyboard"]');
    w.matchMedia = (q) => ({
      matches: q === '(pointer: coarse)',
      media: q,
      addEventListener() {},
      removeEventListener() {},
    });

    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    kbdBtn.click();
    setVvSize(w, vv, 390, 480);
    setVvSize(w, vv, 844, 150);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');

    setVvSize(w, vv, 844, 330);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(kbdBtn.classList.contains('on'), false);
    assert.equal(adapters[0].inputMode, 'none');
  } finally {
    page.close();
  }
});

// Bug it catches (#3930 E3b): baseHeight never lowered when a same-width split-screen resize shortened the
// window while Keyboard was off, so Android Back returning to the split-screen height never dismissed keyboardOpen.
test('split-screen shrink at the same width updates baseHeight so Android Back dismisses keyboardOpen', async () => {
  const page = await bootVvPage({ width: 390, innerHeight: 844 });
  try {
    const { w, doc, sockets, adapters, vv } = page;
    const kbdBtn = doc.querySelector('.touch-key[data-touch-key="Keyboard"]');

    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    setVvSize(w, vv, 390, 420);
    kbdBtn.click();
    setVvSize(w, vv, 390, 200);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');

    setVvSize(w, vv, 390, 420);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(kbdBtn.classList.contains('on'), false);
    assert.equal(adapters[0].inputMode, 'none');
  } finally {
    page.close();
  }
});

// Bug it catches (#3930 F1): while #find-input's soft keyboard was open on Android Chrome (resizes-content),
// the !kbdOpen branch overwrote baseHeight with the shortened height (480), so tapping Keyboard and pressing
// Back (844) never called handleKeyboardDismissed(), leaving Keyboard on and Esc focusing the editable textarea.
test('Find soft keyboard shrink before Keyboard on does not block Android Back dismissal', async () => {
  const page = await bootVvPage({ width: 390, innerHeight: 844 });
  try {
    const { w, doc, sockets, adapters, vv } = page;
    const findBtn = doc.getElementById('btn-find');
    const findInput = doc.getElementById('find-input');
    const kbdBtn = doc.querySelector('.touch-key[data-touch-key="Keyboard"]');
    const escBtn = doc.querySelector('.touch-key[data-touch-key="Esc"]');

    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // Tap Find -> #find-input gets focus and Android Chrome resizes-content shrinks 844 -> 480 while keyboardOpen is false.
    findBtn.click();
    assert.equal(doc.activeElement, findInput);
    setVvSize(w, vv, 390, 480);

    // Tap Keyboard (enabled because isInputBlocked() does not include Find), then press Back (480 -> 844).
    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');
    setVvSize(w, vv, 390, 844);

    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(kbdBtn.classList.contains('on'), false);
    assert.equal(adapters[0].inputMode, 'none');

    // A following tap on Esc must not call focusEntry (which would reopen the soft keyboard).
    const focusBeforeEsc = adapters[0].focusCalls;
    escBtn.click();
    assert.equal(adapters[0].focusCalls, focusBeforeEsc);
  } finally {
    page.close();
  }
});

// Bug it catches (#3930 F1, non-resizes-content): when innerHeight stayed 844 while #find-input shrank
// visualViewport.height to 480 before Keyboard was tapped, shrunkForKeyboard stayed false on Back (480 -> 844).
test('Find visualViewport-only shrink before Keyboard on still dismisses on Back', async () => {
  const page = await bootVvPage({ width: 390, innerHeight: 844 });
  try {
    const { doc, sockets, adapters, vv } = page;
    const findBtn = doc.getElementById('btn-find');
    const findInput = doc.getElementById('find-input');
    const kbdBtn = doc.querySelector('.touch-key[data-touch-key="Keyboard"]');

    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    findBtn.click();
    assert.equal(doc.activeElement, findInput);
    vv.height = 480;
    vv.emit('resize');

    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');

    vv.height = 844;
    vv.emit('resize');
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(kbdBtn.classList.contains('on'), false);
    assert.equal(adapters[0].inputMode, 'none');
  } finally {
    page.close();
  }
});

// Bug it catches (#3930 F1, rotation): rotating while #find-input's soft keyboard is open saved the shortened
// landscape height as baseHeight, so tapping Keyboard and pressing Back never called handleKeyboardDismissed().
test('rotating with Find soft keyboard open before Keyboard on still dismisses on Back', async () => {
  const page = await bootVvPage({ width: 390, innerHeight: 844 });
  try {
    const { w, doc, sockets, adapters, vv } = page;
    const findBtn = doc.getElementById('btn-find');
    const findInput = doc.getElementById('find-input');
    const kbdBtn = doc.querySelector('.touch-key[data-touch-key="Keyboard"]');
    w.matchMedia = (q) => ({
      matches: q === '(pointer: coarse)',
      media: q,
      addEventListener() {},
      removeEventListener() {},
    });

    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    findBtn.click();
    assert.equal(doc.activeElement, findInput);
    setVvSize(w, vv, 390, 480);
    setVvSize(w, vv, 844, 150);

    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');

    setVvSize(w, vv, 844, 330);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(kbdBtn.classList.contains('on'), false);
    assert.equal(adapters[0].inputMode, 'none');
  } finally {
    page.close();
  }
});

// Bug it catches (#3930 D2): embedded /terminal attached visualViewport listeners inside the iframe
// instead of letting the parent Board shell size #term-frame.
test('embedded /terminal skips visualViewport listeners and never pins #term-shell', async () => {
  const page = await bootVvPage({ width: 390, innerHeight: 844, embedded: true });
  try {
    const { doc, vv } = page;
    const shell = doc.getElementById('term-shell');
    assert.equal(shell.classList.contains('embedded'), true);
    assert.equal(vv.counts.added, 0);
    vv.height = 480;
    vv.offsetTop = 20;
    vv.emit('resize');
    vv.emit('scroll');
    assert.equal(shell.classList.contains('vv-pin'), false);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '');
  } finally {
    page.close();
  }
});

// Bug it catches (#4627 D1): after a phone turn whose first values carried a stale offsetTop and old height,
// settled values arriving with no event left /terminal shifted down and cut off at the bottom, or failed to
// re-measure on pageshow/visibilitychange while preserving pinch zoom.
test('standalone turn settles stale offset and old height to top 0 with no event, caps at 2s, and re-measures on front return', async () => {
  const page = await bootVvPage({ width: 844, innerHeight: 390 });
  try {
    const { w, doc, sockets, adapters, vv, scrollCalls } = page;
    const shell = doc.getElementById('term-shell');
    const raf = makeFakeRaf(w);
    const timers = installFakeTimers(w);

    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // Rotate landscape -> portrait via orientationchange; first values carry old height (390) and offsetTop (24).
    const fitsBefore = adapters[0].fitCalls;
    setViewportWidth(w, 390);
    Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 844 });
    Object.defineProperty(w, 'scrollY', { configurable: true, writable: true, value: 24 });
    vv.height = 390;
    vv.offsetTop = 24;
    w.dispatchEvent(new w.Event('orientationchange'));
    // Intermediate visualViewport event during settle must not flash stale pin values.
    vv.emit('resize');
    assert.equal(shell.classList.contains('vv-pin'), false);

    // First frame records stale values; settled values arrive with no event.
    raf.step(16);
    assert.equal(shell.classList.contains('vv-pin'), false);
    vv.height = 844;
    vv.offsetTop = 24;
    raf.step(50);
    assert.equal(shell.classList.contains('vv-pin'), false);
    raf.advance(250);
    assert.deepEqual(scrollCalls, [], 'must wait 300ms of stability before applying');
    raf.step(50);
    assert.equal(shell.classList.contains('vv-pin'), false);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '');
    assert.deepEqual(scrollCalls, [[0, 0]]);
    timers.flush(150);
    assert.equal(adapters[0].fitCalls, fitsBefore + 1);

    // Non-turn syncs with stale offsetTop and no keyboard must stay unpinned at top 0.
    vv.emit('scroll');
    vv.emit('resize');
    w.dispatchEvent(new w.Event('resize'));
    assert.equal(shell.classList.contains('vv-pin'), false);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '');

    // Stale toolbar height (800 < 844) with stale offsetTop and no keyboard ends with top 0px and settled height 800px.
    // Continuous changes stop at the 2s cap and apply the last values once.
    scrollCalls.length = 0;
    vv.height = 500;
    vv.offsetTop = 30;
    w.dispatchEvent(new w.Event('orientationchange'));
    for (let i = 0; i < 19; i += 1) {
      vv.height = 600 + i * 10;
      raf.step(100);
    }
    assert.deepEqual(scrollCalls, [], 'must not apply before the 2s cap while values keep changing');
    vv.height = 800;
    vv.offsetTop = 24;
    raf.step(100);
    assert.equal(shell.classList.contains('vv-pin'), true);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '800px');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '0px');
    assert.deepEqual(scrollCalls, [[0, 0]]);

    // Non-turn visualViewport/window events with no keyboard keep top at 0px.
    vv.emit('scroll');
    vv.emit('resize');
    w.dispatchEvent(new w.Event('resize'));
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '800px');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '0px');

    // Returning to front via pageshow clears stale offset and scrollY when no keyboard is open.
    scrollCalls.length = 0;
    vv.height = 844;
    vv.offsetTop = 18;
    w.dispatchEvent(new w.Event('pageshow'));
    assert.equal(shell.classList.contains('vv-pin'), false);
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '');
    assert.deepEqual(scrollCalls, [[0, 0]]);

    // visibilitychange back to visible re-measures; pinch zoom is untouched.
    scrollCalls.length = 0;
    vv.height = 800;
    vv.offsetTop = 20;
    doc.dispatchEvent(new w.Event('visibilitychange'));
    assert.equal(shell.classList.contains('vv-pin'), true);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '800px');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '0px');

    vv.scale = 1.5;
    vv.height = 844;
    vv.offsetTop = 0;
    w.dispatchEvent(new w.Event('pageshow'));
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '800px');
  } finally {
    page.close();
  }
});

// Bug it catches (#4627 D2): turning the phone while Keyboard was open lost the offset above the keyboard
// or failed to fill the viewport and dismiss keyboardOpen when the keyboard closed.
test('standalone turn with keyboard open stays above the keyboard and fills the area on close', async () => {
  let orient = null;
  const page = await bootVvPage({
    width: 844,
    innerHeight: 390,
    setup(w) {
      orient = new w.EventTarget();
      Object.defineProperty(w.screen, 'orientation', { configurable: true, value: orient });
      w.matchMedia = (q) => ({
        matches: q === '(pointer: coarse)',
        media: q,
        addEventListener() {},
        removeEventListener() {},
      });
    },
  });
  try {
    const { w, doc, sockets, adapters, vv, scrollCalls } = page;
    const shell = doc.getElementById('term-shell');
    const kbdBtn = doc.querySelector('.touch-key[data-touch-key="Keyboard"]');
    const raf = makeFakeRaf(w);

    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // Open soft keyboard via Keyboard button, then rotate via screen.orientation change.
    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    setViewportWidth(w, 390);
    Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 844 });
    vv.height = 150;
    vv.offsetTop = 12;
    orient.dispatchEvent(new w.Event('change'));
    raf.step(16);
    vv.height = 480;
    vv.offsetTop = 24;
    raf.advance(350);
    assert.equal(shell.classList.contains('vv-pin'), true);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '480px');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '24px');
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');

    // Closing the keyboard clears the pin, resets scroll to (0,0), and dismisses keyboardOpen.
    Object.defineProperty(w, 'scrollY', { configurable: true, writable: true, value: 24 });
    vv.height = 844;
    vv.offsetTop = 0;
    vv.emit('resize');
    assert.equal(shell.classList.contains('vv-pin'), false);
    assert.equal(shell.style.getPropertyValue('--term-vvh'), '');
    assert.equal(shell.style.getPropertyValue('--term-vv-top'), '');
    assert.deepEqual(scrollCalls, [[0, 0]]);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(adapters[0].inputMode, 'none');
  } finally {
    page.close();
  }
});

// Bug it catches (#3969): paste box dialog failed to open on refused/missing clipboard reads, failed to send pasted
// text/images after closing, leaked text on Cancel/Escape, or sent to a disconnected/switched session.
function bootPasteBoxPage({ clipboard = null, sessions = [{ id: 's-pb', kind: 'shell-local', repo: 'api', label: 'api shell' }], savedPath = '/tmp/conveyor-term-images/s-pb/shot.png' } = {}) {
  return bootTerminalPage({
    width: 390,
    clipboard,
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const body = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${body.sessionId}`, sessionId: body.sessionId, expiresIn: 15 });
      }
      if (url === '/api/terms/s-pb/image' && method === 'POST') {
        return jsonResp({ path: savedPath });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
}

function makeDeniedError() {
  const err = new Error('Read permission denied.');
  err.name = 'NotAllowedError';
  return err;
}

// Bug it catches (#3969, D1, D2, D5): rejected read() did not open #modal-paste with name/message and focus,
// multiline paste event did not send both lines once and close, or Cancel/Escape left stale text.
test('paste box opens on NotAllowedError, sends pasted multiline text once, and clears on Cancel and Escape', async () => {
  let mode = 'deny';
  let readCalls = 0;
  const page = await bootPasteBoxPage({
    clipboard: {
      read: async () => {
        readCalls += 1;
        if (mode === 'deny') throw makeDeniedError();
        return [{ types: ['text/plain'], getType: async () => new Blob(['from-clipboard'], { type: 'text/plain' }) }];
      },
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-pb"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const modal = doc.getElementById('modal-paste');
    const reason = doc.getElementById('paste-reason');
    const input = doc.getElementById('paste-input');
    const submit = doc.getElementById('paste-submit');
    const pasteBtn = doc.querySelector('.touch-key[data-touch-key="Paste"]');

    // D1: read() rejects with NotAllowedError -> dialog opens with reason and focused textarea.
    pasteBtn.click();
    await settle();
    assert.equal(modal.hidden, false);
    assert.equal(doc.getElementById('term-shell').hasAttribute('inert'), true);
    assert.equal(reason.textContent, 'Reason: NotAllowedError: Read permission denied.');
    assert.equal(doc.activeElement, input);
    assert.equal(submit.disabled, true);
    assert.equal(readCalls, 1);

    // D2: paste event with two lines sends both lines once through adapter.paste() and closes dialog.
    const twoLines = 'echo line one\necho line two';
    const ev = new w.Event('paste', { bubbles: true, cancelable: true });
    ev.clipboardData = { getData: (t) => (t === 'text/plain' ? twoLines : '') };
    input.dispatchEvent(ev);
    assert.equal(ev.defaultPrevented, true);
    assert.equal(modal.hidden, true);
    assert.equal(doc.getElementById('term-shell').hasAttribute('inert'), false);
    assert.deepEqual(adapters[0].pasteCalls, [twoLines]);

    // D5: Cancel closes without sending and clears the field for the next open.
    pasteBtn.click();
    await settle();
    input.value = 'secret draft';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.equal(submit.disabled, false);
    doc.getElementById('paste-cancel').click();
    assert.equal(modal.hidden, true);
    assert.deepEqual(adapters[0].pasteCalls, [twoLines]);

    pasteBtn.click();
    await settle();
    assert.equal(modal.hidden, false);
    assert.equal(input.value, '');
    assert.equal(submit.disabled, true);

    // D5: Escape also closes without sending and clears the field.
    input.value = 'escape draft';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(modal.hidden, true);
    assert.deepEqual(adapters[0].pasteCalls, [twoLines]);

    // D7: successful read() pastes directly in one read and keeps dialog closed.
    mode = 'ok';
    const readsBefore = readCalls;
    pasteBtn.click();
    await settle();
    await settle();
    assert.equal(readCalls, readsBefore + 1);
    assert.equal(modal.hidden, true);
    assert.deepEqual(adapters[0].pasteCalls, [twoLines, 'from-clipboard']);
  } finally {
    page.close();
  }
});

// Bug it catches (#3969, D3, D4, D6): image paste inside #modal-paste failed to upload/paste after closing,
// input events sent prematurely, or Send to terminal cleared/sent when the session disconnected.
test('paste box uploads pasted image, holds typed input until Send, and keeps text when disconnected', async () => {
  const savedPath = '/tmp/conveyor-term-images/s-pb/shot.png';
  const pngBlob = new Blob([new Uint8Array([137, 80, 78, 71])], { type: 'image/png' });
  const page = await bootPasteBoxPage({
    savedPath,
    clipboard: { read: async () => { throw makeDeniedError(); } },
  });
  try {
    const { w, doc, calls, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-pb"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const modal = doc.getElementById('modal-paste');
    const input = doc.getElementById('paste-input');
    const submit = doc.getElementById('paste-submit');
    const errEl = doc.getElementById('paste-error');
    const pasteBtn = doc.querySelector('.touch-key[data-touch-key="Paste"]');

    // D3: paste event with image closes dialog, uploads to /api/terms/s-pb/image, and pastes path + space.
    pasteBtn.click();
    await settle();
    const imgEv = new w.Event('paste', { bubbles: true, cancelable: true });
    imgEv.clipboardData = {
      items: [{ type: 'image/png', getAsFile: () => pngBlob }],
      getData: () => '',
    };
    input.dispatchEvent(imgEv);
    assert.equal(imgEv.defaultPrevented, true);
    assert.equal(modal.hidden, true);
    await settle();
    await settle();
    assert.equal(calls.filter((c) => c.url === '/api/terms/s-pb/image').length, 1);
    assert.deepEqual(adapters[0].pasteCalls, [`${savedPath} `]);

    // D4: input event alone sends nothing; clicking Send to terminal sends it and closes the dialog.
    pasteBtn.click();
    await settle();
    input.value = 'typed from strip';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.equal(submit.disabled, false);
    assert.deepEqual(adapters[0].pasteCalls, [`${savedPath} `]);
    submit.click();
    assert.equal(modal.hidden, true);
    assert.deepEqual(adapters[0].pasteCalls, [`${savedPath} `, 'typed from strip']);

    // D6: when the session is no longer connected, Send sends nothing, keeps text, and shows the error.
    pasteBtn.click();
    await settle();
    input.value = 'keep me';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    sockets[0].close(1006, 'lost');
    submit.click();
    assert.equal(modal.hidden, false);
    assert.equal(input.value, 'keep me');
    assert.equal(errEl.hidden, false);
    assert.equal(errEl.textContent, 'The session is not connected.');
    assert.deepEqual(adapters[0].pasteCalls, [`${savedPath} `, 'typed from strip']);

    // E2 (#3969): pasting new text while disconnected replaces existing field text instead of dropping it.
    const discPaste = new w.Event('paste', { bubbles: true, cancelable: true });
    discPaste.clipboardData = { getData: (t) => (t === 'text/plain' ? 'replacement' : '') };
    input.dispatchEvent(discPaste);
    assert.equal(discPaste.defaultPrevented, true);
    assert.equal(modal.hidden, false);
    assert.equal(input.value, 'replacement');
    assert.equal(submit.disabled, false);
    assert.equal(errEl.hidden, false);
    assert.equal(errEl.textContent, 'The session is not connected.');
    assert.deepEqual(adapters[0].pasteCalls, [`${savedPath} `, 'typed from strip']);
  } finally {
    page.close();
  }
});

// Bug it catches (#3969): missing clipboard API did not show the required reason text, or a late clipboard
// rejection after tab switch, lock, or close popped the paste box unexpectedly.
test('paste box shows missing-clipboard reason and ignores stale rejections after tab switch, lock, and close', async () => {
  let rejectPending = null;
  let locked = false;
  const page = await bootTerminalPage({
    width: 390,
    clipboard: {
      read: () => new Promise((_resolve, reject) => { rejectPending = reject; }),
    },
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({
          mode: 'admin-mfa',
          enrolled: true,
          unlocked: !locked,
          sessions: locked ? [] : [
            { id: 's-pb', kind: 'shell-local', repo: 'api', label: 'api shell' },
            { id: 's-other', kind: 'shell-local', repo: 'web', label: 'web shell' },
          ],
          targets: [],
        });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const body = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${body.sessionId}`, sessionId: body.sessionId, expiresIn: 15 });
      }
      if (url === '/api/terms/lock' && method === 'POST') {
        locked = true;
        return jsonResp({ ok: true });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-pb"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const modal = doc.getElementById('modal-paste');
    const pasteBtn = doc.querySelector('.touch-key[data-touch-key="Paste"]');

    // Rejecting after a tab switch must not open the paste box.
    pasteBtn.click();
    const staleAfterSwitch = rejectPending;
    doc.querySelector('#srail-list .sitem[data-session-id="s-other"]').click();
    await settle();
    await settle();
    sockets[1].open();
    staleAfterSwitch(makeDeniedError());
    await settle();
    assert.equal(modal.hidden, true);

    // Rejecting after the active socket closes must not open the paste box.
    pasteBtn.click();
    const staleAfterClose = rejectPending;
    sockets[1].close(1000, 'closed');
    await settle();
    staleAfterClose(makeDeniedError());
    await settle();
    assert.equal(modal.hidden, true);

    // Missing navigator.clipboard opens the paste box with the fallback reason text.
    const savedClip = w.navigator.clipboard;
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    sockets[2].open();
    Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: undefined });
    pasteBtn.click();
    await settle();
    assert.equal(modal.hidden, false);
    assert.equal(doc.getElementById('paste-reason').textContent, 'Reason: this browser gives no clipboard access');
    doc.getElementById('paste-cancel').click();
    assert.equal(modal.hidden, true);

    // Rejecting after locking the page must not open the paste box.
    Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: savedClip });
    pasteBtn.click();
    const staleAfterLock = rejectPending;
    doc.getElementById('btn-lock-toggle').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('btn-lock-toggle').textContent, 'Unlock');
    staleAfterLock(makeDeniedError());
    await settle();
    assert.equal(modal.hidden, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#4504 D3): divider pointer drag flooded tmux with SIGWINCH instead of coalescing layout
// updates per animation frame and sending one resize per affected WebSocket on release; or arrow/Home/dblclick
// failed to update split ratio and persist under conveyor-terminal-prefs-1.
test('split divider coalesces drag via rAF, sends one resize on release, and supports arrow keys, Home, and dblclick', async () => {
  const sessions = [
    { id: 's-1', kind: 'foreman', cli: 'claude', repo: 'api', label: 'Foreman · api' },
    { id: 's-2', kind: 'lane-research', cli: 'codex', repo: 'web', label: 'Research · web' },
  ];
  let fitDelta = 0;
  const page = await bootLayoutPage({
    width: 1280,
    sessions,
    setup(w) {
      const base = w.CT_TERM;
      w.CT_TERM = {
        ...base,
        createTermAdapter(deps) {
          const ad = base.createTermAdapter(deps);
          const origFit = ad.fit.bind(ad);
          ad.fit = () => {
            origFit();
            return { cols: 120 + fitDelta, rows: 36 };
          };
          return ad;
        },
      };
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    const rafQueue = [];
    let rafSeq = 1;
    w.requestAnimationFrame = (cb) => {
      const id = rafSeq++;
      rafQueue.push({ id, cb, cancelled: false });
      return id;
    };
    w.cancelAnimationFrame = (id) => {
      const rec = rafQueue.find((r) => r.id === id);
      if (rec) rec.cancelled = true;
    };
    const flushRaf = () => {
      const batch = rafQueue.splice(0, rafQueue.length);
      for (const r of batch) if (!r.cancelled) r.cb(0);
    };

    const paneHost = doc.getElementById('pane-host');
    paneHost.getBoundingClientRect = () => ({ left: 0, top: 0, right: 1000, bottom: 600, width: 1000, height: 600 });

    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();
    doc.getElementById('btn-split').click();
    await settle();
    await settle();
    sockets[1].open();

    const divider = doc.getElementById('split-divider');
    assert.equal(divider.hidden, false);
    assert.equal(divider.getAttribute('role'), 'separator');
    assert.equal(divider.getAttribute('aria-orientation'), 'vertical');
    assert.equal(divider.getAttribute('aria-valuenow'), '50');

    const countResizes = (ws) => ws.sent.filter((m) => typeof m === 'string' && m.includes('"type":"resize"')).length;
    const r0Before = countResizes(sockets[0]);
    const r1Before = countResizes(sockets[1]);
    const f0Before = adapters[0].fitCalls;
    const f1Before = adapters[1].fitCalls;

    // Three pointermove events schedule only one rAF and send zero resizes before pointerup.
    divider.dispatchEvent(new w.MouseEvent('pointerdown', { button: 0, clientX: 500, clientY: 100, bubbles: true, cancelable: true }));
    fitDelta = 5;
    w.dispatchEvent(new w.MouseEvent('pointermove', { clientX: 550, clientY: 100, bubbles: true }));
    w.dispatchEvent(new w.MouseEvent('pointermove', { clientX: 600, clientY: 100, bubbles: true }));
    w.dispatchEvent(new w.MouseEvent('pointermove', { clientX: 650, clientY: 100, bubbles: true }));
    assert.equal(rafQueue.length, 1);
    assert.equal(adapters[0].fitCalls, f0Before);
    assert.equal(adapters[1].fitCalls, f1Before);
    assert.equal(countResizes(sockets[0]), r0Before);
    assert.equal(countResizes(sockets[1]), r1Before);

    // Flushing rAF updates flex CSS vars and aria-valuenow without fitting or sending resize.
    flushRaf();
    assert.equal(paneHost.style.getPropertyValue('--split-ratio'), '65');
    assert.equal(paneHost.style.getPropertyValue('--split-rest'), '35');
    assert.equal(divider.getAttribute('aria-valuenow'), '65');
    assert.equal(doc.getElementById('sbar-split-hint').textContent, '65% / 35% · Double-click divider to equalize');
    assert.equal(countResizes(sockets[0]), r0Before);
    assert.equal(countResizes(sockets[1]), r1Before);

    // Release triggers exactly one fit and one resize per affected WebSocket.
    w.dispatchEvent(new w.MouseEvent('pointerup', { clientX: 650, clientY: 100, bubbles: true }));
    assert.equal(adapters[0].fitCalls, f0Before + 1);
    assert.equal(adapters[1].fitCalls, f1Before + 1);
    assert.equal(countResizes(sockets[0]), r0Before + 1);
    assert.equal(countResizes(sockets[1]), r1Before + 1);
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).splitRatio, 65);

    // ArrowRight moves +5%, ArrowLeft moves -5%, Home and double-click reset to 50%.
    divider.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
    assert.equal(divider.getAttribute('aria-valuenow'), '70');
    divider.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true, cancelable: true }));
    assert.equal(divider.getAttribute('aria-valuenow'), '65');
    divider.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }));
    assert.equal(divider.getAttribute('aria-valuenow'), '50');
    divider.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
    assert.equal(divider.getAttribute('aria-valuenow'), '55');
    divider.dispatchEvent(new w.MouseEvent('dblclick', { bubbles: true, cancelable: true }));
    assert.equal(divider.getAttribute('aria-valuenow'), '50');
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).splitRatio, 50);
  } finally {
    page.close();
  }
});

// Bug it catches (#4504 D3): Rows/Cols toggle failed to switch layout/aria-orientation/arrow axis or
// Display prefs write wiped splitOrientation/splitRatio in conveyor-terminal-prefs-1.
test('Rows/Cols toggles stacked vs side-by-side layout and persists alongside Display prefs', async () => {
  const sessions = [
    { id: 's-1', kind: 'foreman', cli: 'claude', repo: 'api', label: 'Foreman · api' },
    { id: 's-2', kind: 'lane-research', cli: 'codex', repo: 'web', label: 'Research · web' },
  ];
  const page = await bootLayoutPage({
    width: 1280,
    sessions,
    setup(w) {
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ fontSize: 16, splitRatio: 60, splitOrientation: 'horizontal' }));
    },
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();
    doc.getElementById('btn-split').click();
    await settle();
    await settle();
    sockets[1].open();

    const shell = doc.getElementById('term-shell');
    const divider = doc.getElementById('split-divider');
    const pane1 = doc.querySelector('.pane[data-session-id="s-1"]');
    const orientBtn = pane1.querySelector('.pane-act-orient');
    assert.equal(orientBtn.textContent, 'Rows ⇅');
    assert.equal(shell.classList.contains('split-vertical'), false);
    assert.equal(divider.getAttribute('aria-orientation'), 'vertical');
    assert.equal(divider.getAttribute('aria-valuenow'), '60');

    orientBtn.click();
    assert.equal(orientBtn.textContent, 'Cols ⇄');
    assert.equal(shell.classList.contains('split-vertical'), true);
    assert.equal(divider.getAttribute('aria-orientation'), 'horizontal');

    // In vertical (stacked) mode, ArrowDown moves +5% and ArrowUp moves -5%.
    divider.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true, cancelable: true }));
    assert.equal(divider.getAttribute('aria-valuenow'), '65');
    divider.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true, cancelable: true }));
    assert.equal(divider.getAttribute('aria-valuenow'), '60');

    // Updating a Display pref must preserve splitRatio and splitOrientation.
    doc.getElementById('btn-display').click();
    doc.getElementById('btn-display-font-inc').click();
    const saved = JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1'));
    assert.equal(saved.fontSize, 17);
    assert.equal(saved.splitRatio, 60);
    assert.equal(saved.splitOrientation, 'vertical');

    orientBtn.click();
    assert.equal(orientBtn.textContent, 'Rows ⇅');
    assert.equal(shell.classList.contains('split-vertical'), false);
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).splitOrientation, 'horizontal');
  } finally {
    page.close();
  }
});

// Bug it catches (#4504 D3): Zoom tore down split mode or hid the wrong pane; Replace/Remove killed the
// former session instead of leaving it running; or #btn-rail exited split mode instead of reopening the rail.
test('split mode collapses rail by default, toggles rail without exiting split, zooms/restores, and replaces/removes panes non-destructively', async () => {
  const sessions = [
    { id: 's-1', kind: 'foreman', cli: 'claude', repo: 'api', label: 'Foreman · api' },
    { id: 's-2', kind: 'lane-research', cli: 'codex', repo: 'web', label: 'Research · web' },
    { id: 's-3', kind: 'shell-local', repo: 'ops', label: 'ops shell' },
  ];
  const page = await bootLayoutPage({ width: 1280, sessions });
  try {
    const { w, doc, sockets, adapters, calls } = page;
    const style = doc.createElement('style');
    style.textContent = read('terminal.css');
    doc.head.append(style);
    const shell = doc.getElementById('term-shell');
    const railBtn = doc.getElementById('btn-rail');
    const divider = doc.getElementById('split-divider');

    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(shell.classList.contains('rail-collapsed'), false);

    doc.getElementById('btn-split').click();
    await settle();
    await settle();
    sockets[1].open();

    // Rail starts collapsed on split entry; #btn-rail reopens it while keeping split active.
    assert.equal(shell.classList.contains('split-mode'), true);
    assert.equal(shell.classList.contains('rail-collapsed'), true);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'false');
    railBtn.click();
    assert.equal(shell.classList.contains('split-mode'), true);
    assert.equal(shell.classList.contains('rail-collapsed'), false);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'true');
    railBtn.click();
    assert.equal(shell.classList.contains('split-mode'), true);
    assert.equal(shell.classList.contains('rail-collapsed'), true);

    // Zoom hides the sibling pane and divider while preserving split-mode; Restore shows both.
    const pane1 = doc.querySelector('.pane[data-session-id="s-1"]');
    const pane2 = doc.querySelector('.pane[data-session-id="s-2"]');
    const zoom2 = pane2.querySelector('.pane-act-zoom');
    zoom2.click();
    assert.equal(shell.classList.contains('split-mode'), true);
    assert.equal(shell.classList.contains('split-zoomed'), true);
    assert.equal(pane1.hidden, true);
    assert.equal(pane2.hidden, false);
    assert.equal(divider.hidden, true);
    assert.equal(zoom2.textContent, 'Restore');
    assert.equal(zoom2.getAttribute('aria-pressed'), 'true');
    assert.ok(pane2.classList.contains('pane-focused'));

    // E2 regression: clicking the hidden sibling split pane in the tab bar or rail clears zoom
    // so the active pane is visible, receives typed input, and keeps toolbar/replace state aligned.
    doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').click();
    assert.equal(shell.classList.contains('split-zoomed'), false);
    assert.equal(pane1.hidden, false);
    assert.equal(pane2.hidden, false);
    assert.equal(divider.hidden, false);
    assert.equal(zoom2.textContent, 'Zoom');
    assert.ok(pane1.classList.contains('pane-focused'));
    const s0Before = sockets[0].sent.length;
    const s1Before = sockets[1].sent.length;
    adapters[0].emitInput('echo one\r');
    adapters[1].emitInput('blocked\r');
    assert.deepEqual(JSON.parse(sockets[0].sent[s0Before]), { type: 'userInput', data: 'echo one\r' });
    assert.equal(sockets[1].sent.length, s1Before);

    // Zoom s-2 again and verify clicking s-1 in the session rail also clears zoom.
    zoom2.click();
    assert.equal(shell.classList.contains('split-zoomed'), true);
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"] .sitem-sel').click();
    assert.equal(shell.classList.contains('split-zoomed'), false);
    assert.equal(pane1.hidden, false);
    assert.equal(pane2.hidden, false);
    assert.equal(divider.hidden, false);
    assert.ok(pane1.classList.contains('pane-focused'));

    zoom2.click();
    zoom2.click();
    assert.equal(shell.classList.contains('split-zoomed'), false);
    assert.equal(pane1.hidden, false);
    assert.equal(pane2.hidden, false);
    assert.equal(divider.hidden, false);
    assert.equal(zoom2.textContent, 'Zoom');

    // Pane menu Replace session… swaps s-2 with s-3 and never calls kill.
    pane2.querySelector('.pane-act-menu').click();
    const menu = doc.getElementById('pane-menu');
    assert.equal(menu.hidden, false);
    // E1 regression: .pane-menu must override .term-pop so #panes-relative offsets use position: absolute.
    assert.equal(w.getComputedStyle(menu).position, 'absolute');
    assert.equal(w.getComputedStyle(menu).zIndex, '24');
    doc.getElementById('pane-menu-replace').click();
    const replaceItems = [...menu.querySelectorAll('button[data-replace-session-id]')];
    assert.deepEqual(replaceItems.map((b) => b.dataset.replaceSessionId), ['s-3']);
    replaceItems[0].click();
    await settle();
    await settle();
    assert.equal(shell.classList.contains('split-mode'), true);
    const pane3 = doc.querySelector('.pane[data-session-id="s-3"]');
    assert.equal(pane1.hidden, false);
    assert.equal(pane3.hidden, false);
    assert.equal(pane2.hidden, true);
    assert.equal(sockets[0].readyState, 1);
    assert.equal(sockets[1].readyState, 3);
    assert.ok(doc.querySelector('#srail-list .sitem[data-session-id="s-2"]'));

    // Pane menu Remove from split exits split while leaving s-3 running in the rail and never calling kill.
    pane3.querySelector('.pane-act-menu').click();
    doc.getElementById('pane-menu-remove').click();
    await settle();
    assert.equal(shell.classList.contains('split-mode'), false);
    assert.equal(pane1.hidden, false);
    assert.equal(pane3.hidden, true);
    assert.ok(doc.querySelector('#srail-list .sitem[data-session-id="s-3"]'));
    assert.equal(calls.some((c) => c.url === '/api/terms/kill'), false);
  } finally {
    page.close();
  }
});

// Bug it catches (#4546 D7, D8): touch bar stays at 44px keys, scrolls sideways, misses the 600px
// 7x2 -> 14x1 switch, loses key colors/borders/radius, or drops currentColor 18px SVG styling.
test('terminal.css configures .touch-bar as 7x2 below 600px and 14x1 from 600px with 32px keys and 18px SVG icon', () => {
  const sheet = read('terminal.css');
  const phone = cssAt(390, sheet);
  const belowBreak = cssAt(599, sheet);
  const atBreak = cssAt(600, sheet);
  const wide660 = cssAt(660, sheet);
  const wide676 = cssAt(676, sheet);
  assert.match(phone, /\.touch-bar\s*\{[^}]*grid-template-columns:\s*repeat\(7,\s*minmax\(0,\s*1fr\)\);/);
  assert.doesNotMatch(phone, /\.touch-bar\s*\{[^}]*grid-template-columns:\s*repeat\(14,\s*minmax\(0,\s*1fr\)\);/);
  assert.doesNotMatch(belowBreak, /\.touch-bar\s*\{[^}]*grid-template-columns:\s*repeat\(14,\s*minmax\(0,\s*1fr\)\);/);
  for (const s of [atBreak, wide660, wide676]) {
    assert.match(s, /\.touch-bar\s*\{[^}]*grid-template-columns:\s*repeat\(14,\s*minmax\(0,\s*1fr\)\);/);
    assert.match(s, /\.touch-bar\s*\{[^}]*overflow-x:\s*hidden;/);
  }
  assert.match(phone, /\.touch-bar\s*\{[^}]*overflow-x:\s*hidden;/);
  assert.match(phone, /\.touch-key\s*\{[^}]*height:\s*32px;[^}]*min-height:\s*32px;/);
  assert.match(phone, /\.shell-app\.embedded\s+\.touch-key\s*\{[^}]*height:\s*32px;\s*min-height:\s*32px;/);
  assert.match(phone, /\.touch-key\s*\{[^}]*border-radius:\s*8px;/);
  assert.match(phone, /\.touch-key\s*\{[^}]*background:\s*var\(--chrome-2\);/);
  assert.match(phone, /\.touch-key\s*\{[^}]*border:\s*1px solid var\(--chrome-border\);/);
  assert.match(phone, /\.touch-key\s*\{[^}]*color:\s*var\(--chrome-text\);/);
  assert.match(phone, /\.touch-key\s+svg\s*\{[^}]*width:\s*18px;[^}]*stroke:\s*currentColor;/);
  assert.match(phone, /\.mod-strip\s*\{[^}]*display:\s*flex;/);
});

// Bug it catches (#4503 D2, D3): More sheet raised the soft keyboard, omitted controls, lost Alt/Ctrl badges on close,
// or failed to arm/lock/clear sticky Ctrl and Alt on double-tap, badge dismiss, session switch, and disconnect.
test('More sheet opens without soft keyboard, wires all 10 controls, and keeps sticky Ctrl/Alt badges across close', async () => {
  const sessions = [
    { id: 's-m1', kind: 'shell-local', repo: 'api', label: 'api shell', attachCommand: "tmux attach -t '=s-m1'" },
    { id: 's-m2', kind: 'shell-local', repo: 'web', label: 'web shell', attachCommand: "tmux attach -t '=s-m2'" },
  ];
  const writes = [];
  const page = await bootTerminalPage({
    width: 390,
    clipboard: { writeText: async (text) => { writes.push(text); } },
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (target === '/api/terms/ticket' && method === 'POST') {
        const { sessionId } = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${sessionId}`, sessionId, expiresIn: 15 });
      }
      if (target.endsWith('/history?lines=2000') && method === 'GET') {
        return jsonResp({ lines: ['hist-1'], alternateOn: false });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-m1"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const moreBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="More"]');
    const ctrlBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="Ctrl"]');
    const sheet = doc.getElementById('touch-more-sheet');
    const modStrip = doc.getElementById('touch-mod-strip');
    const moreKey = (id) => sheet.querySelector(`.touch-more-btn[data-touch-key="${id}"]`);
    const sent = () => sockets[0].sent.map((x) => JSON.parse(x)).filter((m) => m.type === 'userInput').map((m) => m.data);

    // Opening More must not focus textarea or raise the soft keyboard.
    const focusBefore = adapters[0].focusCalls;
    moreBtn.click();
    assert.equal(sheet.hidden, false);
    assert.equal(moreBtn.getAttribute('aria-expanded'), 'true');
    assert.equal(adapters[0].inputMode, 'none');
    assert.equal(adapters[0].focusCalls, focusBefore);
    assert.deepEqual(
      [...sheet.querySelectorAll('.touch-more-btn[data-touch-key]')].map((b) => b.dataset.touchKey),
      ['Alt', 'ShiftTab', 'CtrlD', 'Copy', 'Find', 'History', 'Display', 'Clear', 'Reset', 'Attach'],
    );

    // Alt arms on 1 tap, locks on 2nd tap within 400ms, and its badge remains visible after closing More.
    const origNow = w.Date.now;
    let fakeNow = 1000;
    w.Date.now = () => fakeNow;
    try {
      moreKey('Alt').click();
      assert.equal(moreKey('Alt').classList.contains('armed'), true);
      assert.equal(modStrip.hidden, false);
      assert.match(modStrip.textContent, /Alt · armed/);
      fakeNow = 1250;
      moreKey('Alt').click();
      assert.equal(moreKey('Alt').classList.contains('locked'), true);
      assert.match(modStrip.textContent, /Alt · locked/);
      doc.getElementById('touch-more-done').click();
      assert.equal(sheet.hidden, true);
      assert.equal(modStrip.hidden, false);
      assert.match(modStrip.textContent, /Alt · locked/);
      assert.equal(adapters[0].focusCalls, focusBefore);

      // Locked Alt prefixes repeated characters until badge dismiss clears it.
      adapters[0].emitInput('f');
      adapters[0].emitInput('b');
      assert.deepEqual(sent().slice(-2), ['\x1bf', '\x1bb']);
      modStrip.querySelector('[data-mod-clear="Alt"]').click();
      assert.equal(modStrip.hidden, true);

      // Ctrl: arm, wait >400ms -> tap clears; arm + double-tap <=400ms -> lock; tap when locked -> clear.
      fakeNow = 2000;
      ctrlBtn.click();
      assert.equal(ctrlBtn.classList.contains('armed'), true);
      fakeNow = 2500;
      ctrlBtn.click();
      assert.equal(ctrlBtn.classList.contains('on'), false);
      assert.equal(modStrip.hidden, true);

      fakeNow = 3000;
      ctrlBtn.click();
      fakeNow = 3300;
      ctrlBtn.click();
      assert.equal(ctrlBtn.classList.contains('locked'), true);
      adapters[0].emitInput('c');
      adapters[0].emitInput('d');
      assert.deepEqual(sent().slice(-2), ['\x03', '\x04']);
      assert.equal(ctrlBtn.classList.contains('locked'), true);
      ctrlBtn.click();
      assert.equal(ctrlBtn.classList.contains('on'), false);
      assert.equal(modStrip.hidden, true);

      // A shell has no conversation to clear.
      assert.ok(moreKey('Clear').disabled);
      moreBtn.click();
      moreKey('ShiftTab').click();
      assert.equal(sheet.hidden, true);
      moreBtn.click();
      moreKey('CtrlD').click();
      assert.deepEqual(sent().slice(-2), ['\x1b[Z', '\x04']);

      adapters[0].selectedText = 'picked';
      moreBtn.click();
      moreKey('Copy').click();
      await settle();
      assert.equal(writes.at(-1), 'picked');

      moreBtn.click();
      moreKey('Attach').click();
      await settle();
      assert.equal(writes.at(-1), "tmux attach -t '=s-m1'");

      moreBtn.click();
      moreKey('Reset').click();
      assert.equal(adapters[0].resetModesCalls, 1);

      moreBtn.click();
      moreKey('Display').click();
      assert.equal(doc.getElementById('display-popover').hidden, false);
      doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
      assert.equal(doc.getElementById('display-popover').hidden, true);

      moreBtn.click();
      moreKey('Find').click();
      assert.equal(doc.getElementById('find-bar').hidden, false);
      doc.getElementById('btn-find-close').click();

      moreBtn.click();
      moreKey('History').click();
      await settle();
      assert.equal(doc.getElementById('history-ov').hidden, false);
      doc.getElementById('btn-history-close').click();

      // Session switch clears armed/locked modifiers.
      fakeNow = 4000;
      ctrlBtn.click();
      assert.equal(modStrip.hidden, false);
      doc.getElementById('term-next').click();
      await settle();
      await settle();
      sockets[1].open();
      assert.equal(modStrip.hidden, true);
      assert.equal(ctrlBtn.classList.contains('on'), false);

      // Disconnect clears armed/locked modifiers.
      fakeNow = 5000;
      ctrlBtn.click();
      fakeNow = 5200;
      ctrlBtn.click();
      assert.equal(modStrip.hidden, false);
      doc.getElementById('btn-sbar-disconnect').click();
      assert.equal(modStrip.hidden, true);
      assert.equal(ctrlBtn.classList.contains('on'), false);
    } finally {
      w.Date.now = origNow;
    }
  } finally {
    page.close();
  }
});

// Bug it catches (#4503 D4): arrows/Backspace failed to repeat at 400ms/45ms or leaked timers after >8px move,
// pointerup, pointercancel, blur, or opening More.
test('arrows and Backspace repeat after 400ms every 45ms and cancel cleanly on slop, release, cancel, blur, or More open', async () => {
  const sessions = [{ id: 's-rep', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const page = await bootLayoutPage({ width: 390, sessions });
  try {
    const { w, doc, sockets } = page;
    const timers = installFakeTimers(w);
    const origSetInterval = w.setInterval;
    const origClearInterval = w.clearInterval;
    const intervals = [];
    let nextIntId = 1000;
    w.setInterval = (fn, ms) => {
      const rec = { id: nextIntId++, fn, ms, cleared: false };
      intervals.push(rec);
      return rec.id;
    };
    w.clearInterval = (id) => {
      const rec = intervals.find((t) => t.id === id);
      if (rec) rec.cleared = true;
    };
    const fireTimeout = (ms) => {
      const active = [...timers.timers].filter((t) => !t.cleared && t.ms === ms);
      for (const t of active) {
        t.cleared = true;
        t.fn();
      }
    };
    const fireInterval = () => {
      for (const rec of [...intervals]) {
        if (!rec.cleared) rec.fn();
      }
    };
    const mkPointer = (type, extra = {}) => new w.MouseEvent(type, { bubbles: true, cancelable: true, button: 0, ...extra });
    try {
      doc.querySelector('#srail-list .sitem[data-session-id="s-rep"]').click();
      await settle();
      await settle();
      sockets[0].open();

      const keyBtn = (id) => doc.querySelector(`.touch-key[data-touch-key="${id}"]`);
      const sent = () => sockets[0].sent.map((x) => JSON.parse(x)).filter((m) => m.type === 'userInput').map((m) => m.data);

      // Hold Backspace: 400ms delay, 45ms repeat, cancels on pointerup, trailing click suppressed.
      const bs = keyBtn('Backspace');
      bs.dispatchEvent(mkPointer('pointerdown', { clientX: 10, clientY: 10 }));
      assert.equal(sent().length, 0);
      fireTimeout(400);
      assert.deepEqual(sent(), ['\x7f']);
      assert.equal(intervals.at(-1).ms, 45);
      fireInterval();
      fireInterval();
      assert.deepEqual(sent(), ['\x7f', '\x7f', '\x7f']);
      w.dispatchEvent(mkPointer('pointerup', { clientX: 10, clientY: 10 }));
      fireInterval();
      assert.equal(sent().length, 3);
      bs.click();
      assert.equal(sent().length, 3, 'trailing click after hold-repeat must be suppressed');

      // Movement beyond 8px cancels pending repeat.
      const left = keyBtn('Left');
      left.dispatchEvent(mkPointer('pointerdown', { clientX: 10, clientY: 10 }));
      w.dispatchEvent(mkPointer('pointermove', { clientX: 19, clientY: 10 }));
      fireTimeout(400);
      assert.equal(sent().length, 3);

      // pointercancel cancels pending repeat.
      left.dispatchEvent(mkPointer('pointerdown', { clientX: 10, clientY: 10 }));
      w.dispatchEvent(mkPointer('pointercancel'));
      fireTimeout(400);
      assert.equal(sent().length, 3);

      // window blur cancels active repeat.
      const right = keyBtn('Right');
      right.dispatchEvent(mkPointer('pointerdown', { clientX: 10, clientY: 10 }));
      fireTimeout(400);
      assert.equal(sent().length, 4);
      w.dispatchEvent(new w.Event('blur'));
      fireInterval();
      assert.equal(sent().length, 4);

      // Opening More cancels active repeat.
      const up = keyBtn('Up');
      up.dispatchEvent(mkPointer('pointerdown', { clientX: 10, clientY: 10 }));
      fireTimeout(400);
      assert.equal(sent().length, 5);
      keyBtn('More').click();
      fireInterval();
      assert.equal(sent().length, 5);

      // Subsequent normal tap after repeat still works.
      doc.getElementById('touch-more-done').click();
      bs.click();
      assert.equal(sent().length, 6);
    } finally {
      w.setInterval = origSetInterval;
      w.clearInterval = origClearInterval;
    }
  } finally {
    page.close();
  }
});

// Bug it catches (E1): mousedown on #touch-more-sheet, #touch-mod-badges, or #touch-more-backdrop blurred
// term.textarea while keyboardOpen was true, closing the soft keyboard before click ran.
test('More sheet, modifier badges, and backdrop prevent mousedown blur while keyboardOpen is true', async () => {
  const sessions = [{ id: 's-md1', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const page = await bootLayoutPage({ width: 390, sessions });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-md1"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const kbdBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="Keyboard"]');
    const moreBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="More"]');
    const sheet = doc.getElementById('touch-more-sheet');
    const backdrop = doc.getElementById('touch-more-backdrop');
    const doneBtn = doc.getElementById('touch-more-done');
    const moreKey = (id) => sheet.querySelector(`.touch-more-btn[data-touch-key="${id}"]`);
    const fireMouseDown = (el) => {
      const ev = new w.MouseEvent('mousedown', { bubbles: true, cancelable: true });
      el.dispatchEvent(ev);
      return ev.defaultPrevented;
    };

    const origNow = w.Date.now;
    let fakeNow = 1000;
    w.Date.now = () => fakeNow;
    try {
      // Open More and arm Alt to render a modifier badge.
      moreBtn.click();
      moreKey('Alt').click();
      const badge = doc.querySelector('#touch-mod-badges [data-mod-clear="Alt"]');
      assert.ok(badge);

      // With keyboardOpen=false, mousedown is not prevented.
      assert.equal(fireMouseDown(moreKey('Alt')), false);
      assert.equal(fireMouseDown(moreKey('ShiftTab')), false);
      assert.equal(fireMouseDown(moreKey('CtrlD')), false);
      assert.equal(fireMouseDown(doneBtn), false);
      assert.equal(fireMouseDown(badge), false);
      assert.equal(fireMouseDown(backdrop), false);

      // With keyboardOpen=true, enabled sheet buttons, badges, and backdrop prevent default;
      // sheet background and disabled buttons do not.
      kbdBtn.click();
      assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
      assert.equal(adapters[0].inputMode, 'text');
      assert.equal(fireMouseDown(moreKey('Alt')), true);
      assert.equal(fireMouseDown(moreKey('ShiftTab')), true);
      assert.equal(fireMouseDown(moreKey('CtrlD')), true);
      assert.equal(fireMouseDown(doneBtn), true);
      assert.equal(fireMouseDown(badge), true);
      assert.equal(fireMouseDown(backdrop), true);
      assert.equal(fireMouseDown(sheet), false);
      moreKey('ShiftTab').disabled = true;
      assert.equal(fireMouseDown(moreKey('ShiftTab')), false);
      moreKey('ShiftTab').disabled = false;

      // Clicking Alt (locks within 400ms) and dismissing the badge after prevented mousedown
      // keeps keyboardOpen true and focuses the terminal entry on Alt.
      fakeNow = 1200;
      const focusBefore = adapters[0].focusCalls;
      moreKey('Alt').click();
      assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
      assert.equal(adapters[0].inputMode, 'text');
      assert.equal(adapters[0].focusCalls > focusBefore, true);
      const activeBadge = doc.querySelector('#touch-mod-badges [data-mod-clear="Alt"]');
      assert.ok(activeBadge);
      activeBadge.click();
      assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
      assert.equal(adapters[0].inputMode, 'text');
    } finally {
      w.Date.now = origNow;
    }
  } finally {
    page.close();
  }
});

// Bug it catches (#4503): Auto sizing on touch viewports failed to choose Fit for attachedCount===0
// and passive Wide (?passive=1) for attachedCount>0, Wide failed to show col count / Fit phone /
// preserve desktop grid, More sizing selector failed to persist conveyor-terminal-prefs-1, or
// passive/hidden states emitted resize frames.
test('touch Auto/Fit/Wide sizing selects passive Wide when desktop is attached, persists prefs, and gates resizes', async () => {
  const sessions = [
    { id: 'solo', kind: 'shell-local', repo: 'api', label: 'solo', attachedCount: 0, cols: 80, rows: 24 },
    { id: 'desk', kind: 'shell-local', repo: 'api', label: 'desk', attachedCount: 2, cols: 128, rows: 38 },
  ];
  const adapters = [];
  const customTerm = {
    createTermAdapter() {
      const rec = {
        inputMode: '',
        fitCalls: 0,
        focusCalls: 0,
        dims: { cols: 80, rows: 24 },
      };
      adapters.push(rec);
      return {
        renderer: 'dom',
        async mount(_el, opts) {
          if (opts && opts.cols && opts.rows) rec.dims = { cols: opts.cols, rows: opts.rows };
          if (opts && typeof opts.inputMode === 'string') rec.inputMode = opts.inputMode;
          return { ...rec.dims };
        },
        setInputMode(mode) { rec.inputMode = mode; return true; },
        blur() { return true; },
        setTheme() {},
        setFontSize() {},
        remeasureFont() { return true; },
        write(_b, done) { if (done) done(); return true; },
        onUserInput() { return () => {}; },
        onTermReply() { return () => {}; },
        onProgressChange() { return () => {}; },
        onProgramStatusChange() { return () => {}; },
        onBlur() { return () => {}; },
        resize(c, r) { rec.dims = { cols: c, rows: r }; return { cols: c, rows: r }; },
        fit() { rec.fitCalls += 1; return { cols: 46, rows: 30 }; },
        focusQuiet() { rec.focusCalls += 1; },
        dispose() {},
      };
    },
  };
  let hidden = false;
  const page = await bootTerminalPage({
    width: 390,
    termAdapter: customTerm,
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const body = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${body.sessionId}` });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup(w) {
      Object.defineProperty(w.document, 'hidden', { get: () => hidden });
      Object.defineProperty(w.document, 'visibilityState', { get: () => (hidden ? 'hidden' : 'visible') });
    },
  });
  try {
    const { w, doc, sockets } = page;
    const wideStrip = doc.getElementById('wide-strip');
    const wideCols = doc.getElementById('wide-strip-cols');
    const fitPhoneBtn = doc.getElementById('btn-wide-fit');
    const segBtn = (mode) => doc.querySelector(`#touch-sizing-seg [data-sizing="${mode}"]`);
    const sbarDims = doc.getElementById('sbar-dims');

    // Solo session (attachedCount=0) opens in Fit mode under Auto.
    doc.querySelector('#srail-list [data-session-id="solo"]').click();
    await settle();
    await settle();
    assert.equal(sockets.length, 1);
    assert.equal(sockets[0].url, 'wss://localhost:8443/ws/term/solo?cols=46&rows=30');
    sockets[0].open();
    assert.equal(wideStrip.hidden, true);
    assert.equal(sbarDims.textContent, '46×30');
    assert.deepEqual(sockets[0].sent.map((m) => JSON.parse(m)), [{ type: 'resize', cols: 46, rows: 30 }]);

    // Desktop-active session (attachedCount=2) opens in passive Wide mode preserving 128x38.
    doc.querySelector('#srail-list [data-session-id="desk"]').click();
    await settle();
    await settle();
    assert.equal(sockets.length, 2);
    assert.equal(sockets[1].url, 'wss://localhost:8443/ws/term/desk?passive=1');
    sockets[1].open();
    assert.equal(wideStrip.hidden, false);
    assert.equal(wideCols.textContent, 'Wide · 128 cols');
    assert.equal(doc.querySelector('.pane[data-session-id="desk"]').classList.contains('is-wide'), true);
    assert.equal(sbarDims.textContent, 'Wide · 128×38 (passive)');
    assert.deepEqual(sockets[1].sent, [], 'passive connection must send no resize frames');
    assert.equal(adapters[1].fitCalls, 0, 'passive Wide must not fit to phone width');

    // One-tap Fit phone persists mobileSizing='fit', hides Wide strip, and reconnects non-passive.
    fitPhoneBtn.click();
    await settle();
    await settle();
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).mobileSizing, 'fit');
    assert.equal(wideStrip.hidden, true);
    assert.equal(sockets.length, 3);
    assert.equal(sockets[2].url, 'wss://localhost:8443/ws/term/desk?cols=46&rows=30');
    assert.equal(doc.getElementById('touch-bar').querySelector('[data-touch-key="Keyboard"]').getAttribute('aria-pressed'), 'false');

    // More sizing selector persists Wide and Auto without raising keyboard; switching back to Wide restores
    // the desktop grid on the adapter, Wide strip, and status bar (E3).
    doc.getElementById('touch-bar').querySelector('[data-touch-key="More"]').click();
    assert.equal(segBtn('fit').classList.contains('active'), true);
    segBtn('wide').click();
    await settle();
    await settle();
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).mobileSizing, 'wide');
    assert.equal(segBtn('wide').classList.contains('active'), true);
    assert.equal(wideStrip.hidden, false);
    assert.equal(wideCols.textContent, 'Wide · 128 cols');
    assert.equal(sbarDims.textContent, 'Wide · 128×38 (passive)');
    assert.deepEqual(adapters[1].dims, { cols: 128, rows: 38 });
    assert.equal(sockets.length, 4);
    assert.equal(sockets[3].url, 'wss://localhost:8443/ws/term/desk?passive=1');
    segBtn('auto').click();
    await settle();
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).mobileSizing, 'auto');
    assert.equal(segBtn('auto').classList.contains('active'), true);

    // E4: Changing sizing while a desktop-active tab is in the background updates it so switching back
    // reconnects passively at the desktop grid instead of shrinking the tmux window.
    segBtn('fit').click();
    await settle();
    await settle();
    assert.equal(sockets.at(-1).url, 'wss://localhost:8443/ws/term/desk?cols=46&rows=30');
    const deskFitWs = sockets.at(-1);
    doc.querySelector('#srail-list [data-session-id="solo"]').click();
    await settle();
    await settle();
    segBtn('auto').click();
    await settle();
    await settle();
    assert.equal(deskFitWs.readyState, 3, 'background desktop-active Fit socket must close when switching to Auto');
    const beforeReturn = sockets.length;
    doc.querySelector('#srail-list [data-session-id="desk"]').click();
    await settle();
    await settle();
    assert.equal(sockets.length, beforeReturn + 1);
    assert.equal(sockets.at(-1).url, 'wss://localhost:8443/ws/term/desk?passive=1');
    sockets.at(-1).open();
    assert.equal(wideStrip.hidden, false);
    assert.equal(wideCols.textContent, 'Wide · 128 cols');
    assert.equal(sbarDims.textContent, 'Wide · 128×38 (passive)');
    assert.deepEqual(adapters[1].dims, { cols: 128, rows: 38 });
    assert.deepEqual(sockets.at(-1).sent, [], 'reactivated passive tab must send no resize frames');

    // Hidden document sends no resize frames even on a non-passive Fit session.
    hidden = true;
    doc.querySelector('#srail-list [data-session-id="solo"]').click();
    await settle();
    const sentBefore = sockets[0].sent.length;
    w.dispatchEvent(new w.Event('resize'));
    await settle();
    assert.equal(sockets[0].sent.length, sentBefore);
  } finally {
    page.close();
  }
});

// Bug it catches (#4503): iPad hardware keyboard users had to tap KB before typing because physical keydown
// left inputMode locked to 'none', or auto-unlock fired on modifier/shortcut/button keys or broke touch-only lock.
test('physical keydown on touch viewport unlocks typing and forwards first key while keeping touch-only lock intact', async () => {
  const page = await bootVvPage({ width: 1024, innerHeight: 768 });
  try {
    const { w, doc, sockets, adapters } = page;
    w.matchMedia = (q) => ({
      matches: q === '(pointer: coarse)',
      media: q,
      addEventListener() {},
      removeEventListener() {},
    });
    doc.querySelector('#srail-list .sitem[data-session-id="s-vv"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // Touch-only state starts locked with 3-layer lock (inputMode === 'none').
    const kbdBtn = doc.querySelector('.touch-key[data-touch-key="Keyboard"]');
    assert.equal(adapters[0].inputMode, 'none');
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');

    // Touch-only tap on pane keeps keyboard locked.
    doc.getElementById('pane-host').click();
    assert.equal(adapters[0].inputMode, 'none');

    const sentInputs = () => sockets[0].sent.map((m) => JSON.parse(m)).filter((m) => m.type === 'userInput').map((m) => m.data);
    const press = (key, opts = {}, target = doc.body) => {
      const ev = new w.KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...opts });
      target.dispatchEvent(ev);
      return ev;
    };

    // Modifiers, shortcuts (including Ctrl+Shift+C/V copy/paste), navigation/escape keys, and interactive buttons outside #panes must NOT unlock.
    for (const [key, opts, target] of [
      ['Shift', {}, doc.body],
      ['Control', {}, doc.body],
      ['Tab', {}, doc.body],
      ['Escape', {}, doc.body],
      ['F6', {}, doc.body],
      ['k', { metaKey: true }, doc.body],
      ['Enter', {}, doc.getElementById('btn-rail')],
    ]) {
      press(key, opts, target);
      assert.equal(adapters[0].inputMode, 'none', `key ${key} must not unlock`);
    }
    for (const key of ['C', 'V']) {
      const ev = press(key, { ctrlKey: true, shiftKey: true });
      assert.equal(ev.defaultPrevented, false, `Ctrl+Shift+${key} must not be swallowed`);
      assert.equal(adapters[0].inputMode, 'none', `Ctrl+Shift+${key} must not unlock`);
      assert.equal(w.DASH_TERM_TOUCHBAR.hardwareKeyBytes({ ctrlKey: true, shiftKey: true, key }, w.DASH_TERM_UI.ctrlByteForChar), null);
    }
    assert.equal(w.DASH_TERM_TOUCHBAR.hardwareKeyBytes({ ctrlKey: true, shiftKey: true, key: '_' }, w.DASH_TERM_UI.ctrlByteForChar), '\x1f');
    assert.deepEqual(sentInputs(), []);

    // Modal open (Find bar input) must NOT unlock.
    doc.getElementById('btn-find').click();
    press('a', {}, doc.getElementById('find-input'));
    assert.equal(adapters[0].inputMode, 'none');
    doc.getElementById('btn-find-close').click();

    // Physical keydown on a connected touch viewport unlocks without tapping KB and forwards the first key.
    const evG = press('g');
    assert.equal(evG.defaultPrevented, true);
    assert.equal(adapters[0].inputMode, 'text');
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.deepEqual(sentInputs(), ['g']);

    // Blur re-locks to 'none', then Ctrl+c unlocks and sends 0x03.
    adapters[0].emitBlur();
    assert.equal(adapters[0].inputMode, 'none');
    press('c', { ctrlKey: true });
    assert.equal(adapters[0].inputMode, 'text');
    assert.deepEqual(sentInputs(), ['g', '\x03']);

    // Enter also unlocks and sends CR.
    adapters[0].emitBlur();
    assert.equal(adapters[0].inputMode, 'none');
    press('Enter');
    assert.equal(adapters[0].inputMode, 'text');
    assert.deepEqual(sentInputs(), ['g', '\x03', '\r']);
  } finally {
    page.close();
  }
});

// Bug it catches (#4503 F1): gating fitAndResize() on document.hidden without refitting on visibilitychange
// left a non-passive terminal opened in a background tab or resized while hidden stuck at stale dimensions.
test('visibilitychange refits visible non-passive terminals opened or resized while hidden without resizing passive ones', async () => {
  const sessions = [
    { id: 'bg', kind: 'shell-local', repo: 'api', label: 'bg', attachedCount: 0, cols: 80, rows: 24 },
    { id: 'desk', kind: 'shell-local', repo: 'api', label: 'desk', attachedCount: 2, cols: 128, rows: 38 },
  ];
  const adapters = [];
  const baseFactory = makeFakeTermAdapter(adapters);
  let fitDims = { cols: 120, rows: 36 };
  const termAdapter = {
    ...baseFactory,
    createTermAdapter(deps) {
      const ad = baseFactory.createTermAdapter(deps);
      const origFit = ad.fit.bind(ad);
      ad.fit = () => { origFit(); return { ...fitDims }; };
      return ad;
    },
  };
  let hidden = true;
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal?session=bg',
    width: 1280,
    termAdapter,
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const body = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${body.sessionId}` });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup(w) {
      Object.defineProperty(w.document, 'hidden', { configurable: true, get: () => hidden });
      Object.defineProperty(w.document, 'visibilityState', { configurable: true, get: () => (hidden ? 'hidden' : 'visible') });
    },
  });
  try {
    const { w, doc, sockets } = page;
    const timers = installFakeTimers(w);
    const resizeFrames = (ws) => ws.sent.map((m) => JSON.parse(m)).filter((m) => m.type === 'resize');
    const setHidden = (next) => {
      hidden = next;
      doc.dispatchEvent(new w.Event('visibilitychange'));
    };

    // Opened in a background tab: no fit and no resize while hidden.
    await settle();
    await settle();
    assert.equal(sockets.length, 1);
    sockets[0].open();
    assert.equal(adapters[0].fitCalls, 0);
    assert.deepEqual(resizeFrames(sockets[0]), []);

    // Switching to the tab fits and sends the real viewport size.
    setHidden(false);
    assert.equal(adapters[0].fitCalls, 1);
    assert.deepEqual(resizeFrames(sockets[0]), [{ type: 'resize', cols: 120, rows: 36 }]);

    // Resizing while hidden skips fitting; returning to the tab sends the new size.
    setHidden(true);
    fitDims = { cols: 90, rows: 28 };
    resizeWindow(w, 960, timers);
    assert.equal(adapters[0].fitCalls, 1);
    assert.deepEqual(resizeFrames(sockets[0]), [{ type: 'resize', cols: 120, rows: 36 }]);
    setHidden(false);
    assert.equal(adapters[0].fitCalls, 2);
    assert.deepEqual(resizeFrames(sockets[0]), [
      { type: 'resize', cols: 120, rows: 36 },
      { type: 'resize', cols: 90, rows: 28 },
    ]);

    // Passive Wide session on a touch viewport must still not fit or resize on visibilitychange.
    setViewportWidth(w, 390);
    doc.querySelector('#srail-list [data-session-id="desk"]').click();
    await settle();
    await settle();
    assert.equal(sockets.length, 2);
    assert.equal(sockets[1].url, 'wss://localhost:8443/ws/term/desk?passive=1');
    sockets[1].open();
    setHidden(true);
    setHidden(false);
    assert.equal(adapters[1].fitCalls, 0);
    assert.deepEqual(resizeFrames(sockets[1]), []);
  } finally {
    page.close();
  }
});

test('session tabs keep full titles and reveal the last active tab when a project reopens', async () => {
  const sessions = [
    { id: 's-1', kind: 'foreman', cli: 'claude', repo: 'conveyor-belt', label: 'conveyor-belt foreman' },
    { id: 's-2', kind: 'lane-fast', cli: 'codex', repo: 'conveyor-belt', label: 'conveyor-belt fast lane' },
    { id: 's-3', kind: 'shell-local', repo: 'api', label: 'api shell long name' },
    { id: 'host-ct-4', kind: 'shell-host', cli: 'shell-host', host: 'buildbox', repo: 'api', label: 'api (buildbox shell)' },
  ];
  const page = await bootLayoutPage({ width: 1280, sessions });
  try {
    const { doc } = page;
    const list = doc.querySelector('#session-row #tab-list');
    const names = ['Foreman', 'Fast lane', 'api shell long name', 'Shell'];
    for (const [index, session] of sessions.entries()) {
      const button = list.querySelector(`[data-session-id="${session.id}"] .gtab-sel`);
      assert.ok(button.title.includes(session.label));
      assert.equal(button.querySelector('.gtab-label').textContent, names[index]);
    }
    list.querySelector('[data-session-id="s-2"]').click();
    await settle();
    doc.getElementById('btn-rail').click();
    for (const [index, expected] of [[1, 's-3'], [0, 's-2']]) {
      doc.querySelectorAll('#project-tabs .project-tab')[index].click();
      await settle();
      const active = list.querySelector('.gtab.active');
      assert.equal(active.dataset.sessionId, expected);
      assert.equal(active.hidden, false);
      assert.equal(active.querySelector('.gtab-sel').getAttribute('aria-selected'), 'true');
    }
    assert.equal(list.contains(doc.getElementById('btn-new')), false);
  } finally {
    page.close();
  }
});

// Bug it catches (#4546 D3/D5): .pane.is-wide .gcanvas clipped vertical overflow with overflow-y: hidden,
// .xterm stayed height: 100%, and keyboard-open did not hide #sbar or #wide-strip on touch screens.
test('terminal.css allows vertical scroll in Wide panes and hides status/Wide bars while keyboard is open on touch', () => {
  // Stylesheet check: jsdom performs no layout or media-query scrolling.
  const css = read('terminal.css');
  const wideCanvas = css.match(/\.pane\.is-wide\s+\.gcanvas\s*\{([^}]*)\}/)?.[1] || '';
  assert.match(wideCanvas, /overflow-x:\s*auto;/);
  assert.match(wideCanvas, /overflow-y:\s*auto;/);
  assert.match(wideCanvas, /touch-action:\s*pan-x pan-y;/);
  const wideXterm = css.match(/\.pane\.is-wide\s+\.gcanvas\s*>\s*\.xterm\s*\{([^}]*)\}/)?.[1] || '';
  assert.match(wideXterm, /height:\s*max-content;/);
  assert.match(wideXterm, /min-height:\s*100%;/);
  const mediaMatch = css.match(/@media\s*\(pointer:\s*coarse\),\s*\(max-width:\s*700px\)\s*\{([^}]*\{[^}]*\}[^}]*)\}/)?.[1] || '';
  assert.match(mediaMatch, /\.shell-app\.keyboard-open\s+\.sbar,\s*\.shell-app\.keyboard-open\s+\.wide-strip\s*\{\s*display:\s*none;\s*\}/);
});

// Bug it catches (#4546 D3/D4/D5): opening the keyboard in passive Wide left the cursor row clipped, sent no
// parent tab-hide message, failed to follow row/column updates, let mouse wheel resume following, or failed
// to restore #sbar/#wide-strip and scroll/refresh on close.
test('passive Wide keeps cursor row/col in view during keyboard open, pauses on manual scroll, and restores on close', async () => {
  const sessions = [
    { id: 'desk', label: 'Desktop', kind: 'shell-local', cli: 'claude', active: true, dead: false, cols: 135, rows: 50, attachedCount: 2 },
  ];
  const posted = [];
  const parentWin = { postMessage: (msg, origin) => posted.push({ msg, origin }) };
  const adapters = [];
  const baseFactory = makeFakeTermAdapter(adapters);
  const page = await bootTerminalPage({
    width: 390,
    termAdapter: baseFactory,
    fetchHandler(url, opts) {
      const method = (opts.method || 'GET').toUpperCase();
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: true, sessions, targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-desk' });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup(w) {
      Object.defineProperty(w, 'self', { configurable: true, value: {} });
      Object.defineProperty(w, 'parent', { configurable: true, value: parentWin });
    },
  });
  try {
    const { w, doc, sockets } = page;
    const shell = doc.getElementById('term-shell');
    const sbar = doc.getElementById('sbar');
    const wideStrip = doc.getElementById('wide-strip');
    const kbdBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="Keyboard"]');
    const resizeFrames = (ws) => ws.sent.map((m) => JSON.parse(m)).filter((m) => m.type === 'resize');

    doc.querySelector('#srail-list [data-session-id="desk"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const ad = adapters[0];
    const canvas = doc.querySelector('.pane[data-session-id="desk"] .gcanvas');
    // 50 rows x 16px = 800px, 12 visible rows x 16px = 192px; 135 cols x 8px = 1080px, 390px wide.
    Object.defineProperties(canvas, {
      clientWidth: { configurable: true, value: 390 },
      clientHeight: { configurable: true, value: 192 },
      scrollWidth: { configurable: true, value: 1080 },
      scrollHeight: { configurable: true, value: 800 },
    });
    ad.cellWidth = 8;
    ad.cellHeight = 16;
    ad.cursor = { col: 10, row: 48, viewportY: 0, baseY: 0 };
    assert.equal(wideStrip.hidden, false);
    assert.equal(sbar.hidden, false);

    // Bug E1: with keyboard closed, key presses and non-wheel mouse events must not jump scrollTop or refresh.
    canvas.scrollTop = 0;
    const closedRefresh = ad.refreshCalls;
    ad.emitInput('\x1b[A');
    ad.emitInput('\x1b[<0;10;5M');
    assert.equal(canvas.scrollTop, 0);
    assert.equal(ad.refreshCalls, closedRefresh);

    // Open keyboard: hides chrome, notifies parent, sends no resize, brings row 48 to bottom ((48+1)*16 - 192 = 592).
    kbdBtn.click();
    assert.equal(shell.classList.contains('keyboard-open'), true);
    assert.equal(sbar.hidden, true);
    assert.equal(wideStrip.hidden, true);
    assert.deepEqual(JSON.parse(JSON.stringify(posted.at(-1))), { msg: { type: 'conveyor-term-keyboard-state', open: true }, origin: w.location.origin });
    assert.equal(canvas.scrollTop, 592);
    assert.equal(canvas.scrollLeft, 0);
    assert.deepEqual(resizeFrames(sockets[0]), []);
    assert.equal(ad.fitCalls, 0);

    // Async scroll event matching programmatic scrollTop must NOT pause following.
    canvas.dispatchEvent(new w.Event('scroll'));
    assert.equal(ad.followPaused, false);

    // Cursor moves to row 45 on redraw -> view moves to (45+1)*16 - 192 = 544.
    ad.cursor.row = 45;
    ad.emitCursorChange();
    assert.equal(canvas.scrollTop, 544);

    // Cursor column moves out of view (col 60 -> right = 61*8 = 488 > 390) -> pans scrollLeft to 98.
    ad.cursor.col = 60;
    ad.emitCursorChange();
    assert.equal(canvas.scrollLeft, 98);

    // Cursor column moves back left of viewport (col 2 -> left = 16 < 98) -> pans scrollLeft back to 16.
    ad.cursor.col = 2;
    ad.emitCursorChange();
    assert.equal(canvas.scrollLeft, 16);

    // Manual scroll pauses following: redraw moving cursor to row 48 leaves scrollTop at 120.
    canvas.scrollTop = 120;
    canvas.dispatchEvent(new w.Event('scroll'));
    assert.equal(ad.followPaused, true);
    ad.cursor.row = 48;
    ad.emitCursorChange();
    assert.equal(canvas.scrollTop, 120);

    // Mouse wheel escape sequence as userInput must NOT resume following.
    ad.emitInput('\x1b[<64;10;5M');
    assert.equal(ad.followPaused, true);
    assert.equal(canvas.scrollTop, 120);

    // A real key press resumes following and returns to row 48 (592).
    ad.emitInput('a');
    assert.equal(ad.followPaused, false);
    assert.equal(canvas.scrollTop, 592);

    // Manual scroll + ↓ Latest resumes following and returns to cursor row 45 (544).
    canvas.scrollTop = 80;
    canvas.dispatchEvent(new w.Event('scroll'));
    assert.equal(ad.followPaused, true);
    ad.cursor.row = 45;
    ad.emitCursorChange();
    assert.equal(canvas.scrollTop, 80);
    ad.emitLatest();
    assert.equal(ad.followPaused, false);
    assert.equal(canvas.scrollTop, 544);

    // Closing keyboard restores #sbar and #wide-strip, notifies parent, puts last row at bottom (800-192=608), and refreshes.
    const refreshBefore = ad.refreshCalls;
    kbdBtn.click();
    assert.equal(shell.classList.contains('keyboard-open'), false);
    assert.equal(sbar.hidden, false);
    assert.equal(wideStrip.hidden, false);
    assert.deepEqual(JSON.parse(JSON.stringify(posted.at(-1))), { msg: { type: 'conveyor-term-keyboard-state', open: false }, origin: w.location.origin });
    assert.equal(canvas.scrollTop, 608);
    assert.ok(ad.refreshCalls > refreshBefore);
    assert.deepEqual(resizeFrames(sockets[0]), []);
  } finally {
    page.close();
  }
});

// Bug it catches (#4546 D3/D5): Fit/Auto sessions scrolled up in scrollback did not jump to the cursor row
// when opening the keyboard, or did not refit/refresh when closing it.
test('Fit mode scrolls to bottom on keyboard open and refits and refreshes on keyboard close', async () => {
  const sessions = [
    { id: 'solo', label: 'Solo', kind: 'shell-local', cli: 'claude', active: true, dead: false, cols: 80, rows: 30, attachedCount: 0 },
  ];
  const adapters = [];
  const baseFactory = makeFakeTermAdapter(adapters);
  const page = await bootTerminalPage({
    width: 390,
    termAdapter: baseFactory,
    fetchHandler(url, opts) {
      const method = (opts.method || 'GET').toUpperCase();
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: true, sessions, targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-solo' });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets } = page;
    const kbdBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="Keyboard"]');
    doc.querySelector('#srail-list [data-session-id="solo"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const ad = adapters[0];
    ad.cursor = { col: 0, row: 11, viewportY: 5, baseY: 20 };
    const fitBefore = ad.fitCalls;
    const refreshBefore = ad.refreshCalls;

    // Bug E1: with keyboard closed, non-wheel mouse events and key presses must not jump scrollback or refresh.
    const closedSbCalls = ad.scrollToBottomCalls;
    ad.emitInput('\x1b[<0;10;5M');
    ad.emitInput('\x1b[A');
    assert.equal(ad.cursor.viewportY, 5);
    assert.equal(ad.scrollToBottomCalls, closedSbCalls);
    assert.equal(ad.refreshCalls, refreshBefore);

    kbdBtn.click();
    assert.equal(doc.getElementById('sbar').hidden, true);
    assert.ok(ad.fitCalls > fitBefore);
    assert.ok(ad.scrollToBottomCalls >= 1);
    assert.equal(ad.cursor.viewportY, 20);

    // Manual scroll up in xterm scrollback pauses following until next key press.
    ad.cursor.viewportY = 12;
    ad.emitScroll();
    assert.equal(ad.followPaused, true);
    const sbCalls = ad.scrollToBottomCalls;
    ad.emitCursorChange();
    assert.equal(ad.scrollToBottomCalls, sbCalls);
    ad.emitInput('x');
    assert.equal(ad.followPaused, false);
    assert.ok(ad.scrollToBottomCalls > sbCalls);

    kbdBtn.click();
    assert.equal(doc.getElementById('sbar').hidden, false);
    assert.ok(ad.refreshCalls > refreshBefore);
  } finally {
    page.close();
  }
});

// Helper: parse terminal.css into CSSOM rules and read declarations matching a condition and selector.
function parseTerminalSheet(sheet) {
  const win = new JSDOM('').window;
  const style = win.document.createElement('style');
  style.textContent = sheet;
  win.document.head.append(style);
  return {
    close: () => win.close(),
    rulesIn(condText) {
      const want = condText ? condText.replace(/\s+/g, ' ').trim() : '';
      const out = [];
      for (const rule of style.sheet.cssRules) {
        if (!want && rule.type === 1) out.push(rule);
        if (want && rule.type === 4 && rule.conditionText.replace(/\s+/g, ' ').trim() === want) {
          for (const inner of rule.cssRules) if (inner.type === 1) out.push(inner);
        }
      }
      return out;
    },
    allRules() {
      const out = [];
      const walk = (list, cond) => {
        for (const rule of list) {
          if (rule.type === 1) out.push({ cond, rule });
          else if (rule.type === 4) {
            const next = rule.conditionText.replace(/\s+/g, ' ').trim();
            walk(rule.cssRules, cond ? `${cond} and ${next}` : next);
          }
        }
      };
      walk(style.sheet.cssRules, '');
      return out;
    },
    decl(condText, selector, prop) {
      let val = '';
      for (const rule of this.rulesIn(condText)) {
        if (rule.selectorText.split(',').some((s) => s.trim() === selector)) {
          const got = rule.style.getPropertyValue(prop);
          if (got) val = got.trim();
        }
      }
      return val;
    },
    resolvedDecl(condText, selector, prop, varScope = '.tbar') {
      let val = this.decl(condText, selector, prop);
      const m = /^var\(\s*(--[^,\s)]+)\s*\)$/.exec(val);
      if (m) val = this.decl(condText, selector, m[1]) || this.decl(condText, varScope, m[1]) || val;
      return val;
    },
  };
}

// jsdom cannot hit-test. Check which box the touch rule enlarges in the parsed stylesheet.
test('the Chat Plan touch target grows without stretching the file box', () => {
  const css = parseTerminalSheet(read('terminal.css'));
  try {
    const touch = '(pointer: coarse)';
    assert.equal(css.decl(touch, '.chat-spec-plan', 'min-height'), '', 'the visible button stretches the file box');
    const target = '.chat-spec-plan::after';
    assert.equal(css.decl(touch, target, 'position'), 'absolute');
    assert.equal(css.decl(touch, target, 'inset-inline'), '0px');
    assert.equal(css.decl(touch, target, 'inset-block'), 'min(-5px, 50% - 22px)');
    for (const link of ['.chat-link', '.chat-file-link']) {
      assert.equal(css.decl(touch, link, 'position'), 'relative', `an inline ${link} ignores z-index when static`);
      assert.ok(Number(css.decl(touch, link, 'z-index')) > 0, `the Plan target intercepts taps on ${link} in the preceding row`);
    }
    assert.equal(css.decl(touch, '.plan-seg button', 'min-height'), '44px');
  } finally {
    css.close();
  }
});

// Bug it catches (#4550 D3/D6): landscape touch screens under 500 px high kept the 38 px top bar,
// the 26 px status row, and 32 px touch keys (leaving only ~5 terminal rows at 844x390), and
// narrow landscape wrapped the tab strip onto a second line.
test('touch landscape (< 500 px high) uses a 32 px top bar, hides .sbar, puts 14 keys in one 28 px row, and fits >= 12 rows at 844x390', () => {
  // Stylesheet CSSOM check: jsdom performs no layout or media-query evaluation.
  const css = parseTerminalSheet(read('terminal.css'));
  try {
    const land = '(pointer: coarse) and (max-height: 499px)';
    assert.equal(css.resolvedDecl(land, '.tbar', 'height'), '32px');
    assert.equal(css.resolvedDecl(land, '.tbar', 'max-height'), '32px');
    assert.equal(css.decl(land, '.tbar', 'flex-wrap'), 'nowrap');
    assert.equal(css.resolvedDecl(land, '.shell-app.embedded .tbar', 'height'), '32px');
    assert.equal(css.resolvedDecl(land, '.tbar .tbtn', 'height'), '30px');
    assert.equal(css.decl(land, '.sbar', 'display'), 'none');
    assert.equal(css.decl(land, '.touch-bar', 'grid-template-columns'), 'repeat(14, minmax(0px, 1fr))');
    assert.equal(css.decl(land, '.touch-key', 'height'), '28px');
    assert.equal(css.decl(land, '.shell-app.embedded .touch-key', 'height'), '28px');
    assert.equal(css.decl(land, '.touch-bar', 'padding'), '2px 4px');
    assert.equal(css.decl(land, '.gcanvas', 'padding'), '4px 8px');

    const narrowLand = '(pointer: coarse) and (max-height: 499px) and (max-width: 700px)';
    assert.equal(css.decl(narrowLand, '.tab-strip', 'order'), '0');
    assert.equal(css.decl(narrowLand, '.tab-strip', 'width'), 'auto');
    assert.equal(css.decl(narrowLand, '.tab-strip button', 'height'), '28px');

    // Arithmetic row check at 844x390 with the existing landscape font size (15 px, > 700 px wide) and keyboard closed.
    const viewportH = 390;
    const tbarH = parseInt(css.resolvedDecl(land, '.tbar', 'height'), 10);
    const touchKeyH = parseInt(css.decl(land, '.touch-key', 'height'), 10);
    const touchPadV = 2 * 2 + 1; // 2px top + 2px bottom + 1px border-top
    const canvasPadV = 4 * 2; // 4px top + 4px bottom
    const availH = viewportH - tbarH - (touchKeyH + touchPadV) - canvasPadV;
    // xterm.js default lineHeight 1.0 at 15 px font size produces ~18-20 px rows; assert >= 12 even at 22 px.
    const rowsAt22px = Math.floor(availH / 22);
    assert.ok(rowsAt22px >= 12, `expected >= 12 rows at 844x390 (avail ${availH}px -> ${rowsAt22px} rows at 22px)`);
  } finally {
    css.close();
  }
});

// Bug it catches (#4550 D4): below 600 px on a remote session, #sbar-session lacked ellipsis truncation,
// #sbar-state and the right group could shrink/overlap, and #sbar-lock ("Board session") stayed visible at 390 px.
test('status bar hides #sbar-lock below 600 px, truncates long names, and prevents overlap while keeping #sbar-lock at >= 600 px', () => {
  // Stylesheet CSSOM check: jsdom performs no layout or media-query evaluation.
  const sheet = read('terminal.css');
  const css = parseTerminalSheet(sheet);
  try {
    assert.equal(css.decl('', '.sbar-group', 'overflow'), 'hidden');
    assert.equal(css.decl('', '.sbar-group:last-child', 'flex-shrink'), '0');
    assert.equal(css.decl('', '#sbar-state', 'flex-shrink'), '0');
    assert.equal(css.decl('', '#btn-sbar-end', 'flex-shrink'), '0');
    assert.equal(css.decl('', '#sbar-dot', 'flex-shrink'), '0');
    assert.equal(css.decl('', '#sbar-session', 'min-width'), '0px');
    assert.equal(css.decl('', '#sbar-session', 'overflow'), 'hidden');
    assert.equal(css.decl('', '#sbar-session', 'text-overflow'), 'ellipsis');
    assert.equal(css.decl('', '#sbar-session', 'white-space'), 'nowrap');

    for (const width of [390, 599]) {
      const below = cssAt(width, sheet);
      assert.match(below, /#sbar-lock\s*\{[^}]*display:\s*none;/, `width ${width} must hide #sbar-lock`);
    }
    for (const width of [600, 1280]) {
      const atOrAbove = cssAt(width, sheet);
      assert.doesNotMatch(atOrAbove, /#sbar-lock\s*\{[^}]*display:\s*none;/, `width ${width} must keep #sbar-lock`);
    }
  } finally {
    css.close();
  }
});

// Bug it catches (#4550 D5): at 390 px the logo stayed visible and .tbar-right wrapped buttons onto a second row,
// while hiding buttons without overflow entries in #more-list would make tools unreachable on a phone.
test('below 600 px the top bar hides logo and overflows extra tools into #more-list with synced state and delegation', async () => {
  const sheet = read('terminal.css');
  const at390 = cssAt(390, sheet);
  assert.match(at390, /\.tbar\s+\.brand-mini[^{]*\{[^}]*display:\s*none;/);
  assert.match(at390, /\.tbar-right\s*\{[^}]*flex-wrap:\s*nowrap;/);
  assert.match(at390, /\.more-phone-tools\s*\{[^}]*display:\s*block;/);
  for (const id of ['btn-find', 'btn-upload', 'btn-history', 'btn-pulse', 'btn-popout']) {
    assert.match(at390, new RegExp(`#${id}[^{]*\\{[^}]*display:\\s*none;`), `#${id} should move to More below 600 px`);
  }
  const at600 = cssAt(600, sheet);
  assert.doesNotMatch(at600, /\.more-phone-tools\s*\{[^}]*display:\s*block;/);
  assert.doesNotMatch(at600, /\.tbar\s+\.brand-mini[^{]*\{[^}]*display:\s*none;/);

  const sessions = [{ id: 's-mob', kind: 'shell-local', repo: 'api', label: 'api shell', host: 'build-host' }];
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (target === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-mob', sessionId: 's-mob', expiresIn: 15 });
      }
      if (target.startsWith('/api/terms/s-mob/history')) {
        return jsonResp({ lines: ['hello'] });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
  });
  try {
    const { doc, sockets } = page;
    const more = doc.getElementById('more-menu');
    // Remote session label renders Connected and End while #sbar-lock holds Board session (hidden by CSS below 600 px).
    doc.querySelector('#srail-list .sitem[data-session-id="s-mob"]').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
    assert.equal(doc.getElementById('sbar-lock').textContent, 'Board session');
    assert.equal(doc.getElementById('btn-sbar-end').hidden, false);

    // Opening #more-menu syncs disabled/hidden/href state onto overflow mirror items.
    const btnPopout = doc.getElementById('btn-popout');
    const btnPulse = doc.getElementById('btn-pulse');
    btnPopout.hidden = false;
    btnPopout.setAttribute('href', '/terminal?session=s-mob');
    btnPulse.hidden = true;
    more.open = true;
    more.dispatchEvent(new page.w.Event('toggle'));
    assert.equal(doc.getElementById('btn-more-find').disabled, false);
    assert.equal(doc.getElementById('btn-more-upload').disabled, false);
    assert.equal(doc.getElementById('btn-more-history').disabled, false);
    assert.equal(doc.getElementById('btn-more-pulse').hidden, true);
    assert.equal(doc.getElementById('btn-more-popout').hidden, false);
    assert.equal(doc.getElementById('btn-more-popout').getAttribute('href'), '/terminal?session=s-mob');

    // Clicking overflow Find closes More and opens the real Find bar.
    doc.getElementById('btn-more-find').click();
    assert.equal(more.open, false);
    assert.equal(doc.getElementById('find-bar').hidden, false);

    // Clicking overflow History closes More and opens the real History overlay.
    doc.getElementById('btn-find-close').click();
    more.open = true;
    more.dispatchEvent(new page.w.Event('toggle'));
    doc.getElementById('btn-more-history').click();
    await settle();
    assert.equal(more.open, false);
    assert.equal(doc.getElementById('history-ov').hidden, false);

    // Clicking overflow Pulse delegates when visible.
    doc.getElementById('btn-history-close').click();
    btnPulse.hidden = false;
    more.open = true;
    more.dispatchEvent(new page.w.Event('toggle'));
    assert.equal(doc.getElementById('btn-more-pulse').hidden, false);
    doc.getElementById('btn-more-pulse').click();
    assert.equal(more.open, false);
    assert.equal(doc.getElementById('pulse-pane').hidden, false);

    // A badge arriving with Pulse open must move the live Send key menu with the other tools.
    const style = doc.createElement('style');
    style.textContent = cssAt(669, sheet.replaceAll('(pointer: coarse)', '(min-width: 0px)'));
    doc.head.append(style);
    resizeWindow(page.w, 669, installFakeTimers(page.w));
    const keys = doc.getElementById('sendkey-menu');
    const badge = doc.getElementById('needs-badge');
    badge.hidden = false;
    await settle();
    assert.equal(keys.parentElement.id, 'more-phone-tools');
    assert.equal(page.w.getComputedStyle(doc.getElementById('btn-history')).display, 'none');
    badge.hidden = true;
    await settle();
    assert.equal(keys.nextElementSibling, more);
    assert.equal(page.w.getComputedStyle(doc.getElementById('more-phone-tools')).display, 'none');
  } finally {
    page.close();
  }
});

// Bug it catches (#4550): touch targets stayed 26 px / 27 px on phones, or touch rules could leak onto desktop
// or regress the #4546 portrait touch-key sizing, colors, borders, or border radii.
test('touch screens use 32 px top-bar buttons and 40 px menu rows while preserving desktop sizing, #4546 touch keys, colors, borders, and radii', () => {
  const sheet = read('terminal.css');
  const css = parseTerminalSheet(sheet);
  try {
    // Touch sizes
    assert.equal(css.resolvedDecl('(pointer: coarse)', '.tbar .tbtn', 'height'), '32px');
    assert.equal(css.resolvedDecl('(pointer: coarse)', '.shell-app.embedded .tbar .tbtn', 'height'), '32px');
    assert.equal(css.decl('(pointer: coarse)', '.mitem', 'min-height'), '40px');
    assert.equal(css.decl('(pointer: coarse)', '.more-popover', 'overflow-y'), 'auto');

    // Desktop sizing unchanged
    assert.equal(css.decl('', '.tbar', 'height'), '38px');
    assert.equal(css.decl('', '.tbtn', 'height'), '26px');
    assert.equal(css.decl('', '.mitem', 'min-height'), '');
    assert.equal(css.decl('', '.sbar', 'height'), '26px');
    assert.equal(css.decl('', '.more-phone-tools', 'display'), 'none');

    // Portrait touch keys from #4546 unchanged (32 px, 7x2 below 600 px, 14x1 from 600 px)
    assert.equal(css.decl('', '.touch-key', 'height'), '32px');
    assert.equal(css.decl('', '.touch-bar', 'grid-template-columns'), 'repeat(7, minmax(0px, 1fr))');
    assert.equal(css.decl('(min-width: 600px)', '.touch-bar', 'grid-template-columns'), 'repeat(14, minmax(0px, 1fr))');

    // Existing colors, borders, and corner sizes preserved
    assert.equal(css.decl('', '.touch-key', 'border-radius'), '8px');
    assert.equal(css.decl('', '.touch-key', 'background'), 'var(--chrome-2)');
    assert.equal(css.decl('', '.touch-key', 'border'), '1px solid var(--chrome-border)');
    assert.equal(css.decl('', '.tbtn', 'border-radius'), '6px');
    assert.equal(css.decl('', '.mitem', 'border-radius'), '5px');
    assert.equal(css.decl('', '.sbar', 'border-top'), '1px solid var(--chrome-border)');
    assert.equal(css.decl('', '.tbar', 'border-bottom'), '1px solid var(--chrome-border)');
  } finally {
    css.close();
  }
});
